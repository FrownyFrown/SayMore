import AVFoundation
import Foundation
import IOKit

struct Event: Decodable {
  var progress: Double?
  var status, text, partial, error: String?
  var liveAt: Double?
  var ready, done, installed: Bool?
  var frames: Int?
  var trace: RecognitionTrace?
}

final class Bridge: @unchecked Sendable {
  private let process = Process()
  private let input = Pipe(), output = Pipe()
  private let queue = DispatchQueue(label: "SayMoreEnhanced.send")
  private let receive: (Event) -> Void

  init(receive: @escaping (Event) -> Void) { self.receive = receive }

  func boot(_ root: URL) throws {
    let script = Bundle.main.resourceURL!.appendingPathComponent("engine/bootstrap.sh")
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [script.path, root.path]
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      var pending = Data()
      let reader = output.fileHandleForReading
      while true {
        let data = reader.availableData
        if data.isEmpty { break }
        pending.append(data)
        while let i = pending.firstIndex(of: 10) {
          if let event = try? JSONDecoder().decode(Event.self, from: pending[..<i]) {
            receive(event)
          }
          pending.removeSubrange(...i)
        }
      }
      receive(Event(ready: false))
    }
  }

  func send(_ op: String, _ fields: [String: Any] = [:]) {
    queue.async { [self] in
      do {
        var object = fields
        object["op"] = op
        var bytes = try JSONSerialization.data(withJSONObject: object)
        bytes.append(10)
        try input.fileHandleForWriting.write(contentsOf: bytes)
      } catch {
        receive(Event(error: "엔진 연결 끊김", ready: false))
      }
    }
  }

  var pid: Int32 { process.processIdentifier }
  func shutdown(graceful: Bool) {
    // Closing stdin lets Python finalize MLX and its resource tracker at idle.
    // Interrupt in-flight inference immediately on cancellation / device loss.
    if !graceful && process.isRunning { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in
      if process.isRunning { process.terminate() }
    }
    // 추론 도중 멈춘 엔진은 SIGTERM을 처리하지 못한다.
    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [self] in
      if process.isRunning { kill(pid, SIGKILL) }
    }
    queue.async { [self] in try? input.fileHandleForWriting.close() }
  }
}

// AVAudioConverter의 동기 pull 콜백에 입력을 한 번만 공급한다.
// 버퍼는 convert가 반환되기 전까지만 접근하며, 상태는 잠금으로 보호한다.
private final class ConverterInput: @unchecked Sendable {
  private let buffer: AVAudioPCMBuffer
  private let lock = NSLock()
  private var supplied = false
  init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
  func take(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
    lock.lock()
    defer { lock.unlock() }
    guard !supplied else {
      status.pointee = .noDataNow
      return nil
    }
    supplied = true
    status.pointee = .haveData
    return buffer
  }
}

// 진단 기록에는 이 종류만 남긴다. 장치 이름이나 고유 번호는 남기지 않는다.
enum MicKind: String {
  case builtIn = "built_in", system = "default"
}

struct InputCandidate {
  let id: String
  let builtIn: Bool
  let source: UInt32?  // CoreAudio 입력 데이터 소스
  let suspended: Bool

  // MacBook의 헤드폰 단자에 꽂은 마이크도 transport type이 built-in이라 데이터 소스로 거른다.
  private static let internalSource: UInt32 = 0x696D_6963  // 'imic'
  private static let externalSource: UInt32 = 0x656D_6963  // 'emic'

  // nil이면 기본 입력 장치로 녹음한다.
  static func pick(_ list: [InputCandidate], enabled: Bool, lidClosed: Bool) -> String? {
    guard enabled, !lidClosed else { return nil }
    let usable = list.filter { $0.builtIn && !$0.suspended && $0.source != externalSource }
    return (usable.first { $0.source == internalSource } ?? usable.first)?.id
  }

  // id가 nil이면 reason은 기본 입력을 쓰는 까닭이다. 스위치가 꺼져 있으면 장치를 찾지 않는다.
  static func choose(enabled: Bool, lidClosed: () -> Bool, devices: () -> [InputCandidate])
    -> (id: String?, reason: String?)
  {
    guard enabled else { return (nil, "off") }
    if lidClosed() { return (nil, "lid") }
    let id = pick(devices(), enabled: true, lidClosed: false)
    return (id, id == nil ? "no_device" : nil)
  }

  static func devices() -> [InputCandidate] {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.microphone], mediaType: .audio, position: .unspecified
    ).devices.map {
      InputCandidate(
        id: $0.uniqueID,
        builtIn: $0.transportType == Int32(bitPattern: kAudioDeviceTransportTypeBuiltIn),
        source: dataSource($0.uniqueID), suspended: $0.isSuspended || !$0.isConnected)
    }
  }

  // 덮개를 닫으면 내장 마이크는 장치 목록에 남은 채 무음만 낼 수 있다. 데스크톱 맥에는 이 값이 없다.
  static var lidClosed: Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    defer { IOObjectRelease(root) }
    return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?
      .takeRetainedValue() as? Bool ?? false
  }

  private static func dataSource(_ uid: String) -> UInt32? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var name = uid as CFString
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout.size(ofValue: id))
    let found = withUnsafeMutablePointer(to: &name) {
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address,
        UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
    }
    guard found == noErr, id != 0 else { return nil }
    address.mSelector = kAudioDevicePropertyDataSource
    address.mScope = kAudioObjectPropertyScopeInput
    var source = UInt32(0)
    size = UInt32(MemoryLayout.size(ofValue: source))
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &source) == noErr
    else { return nil }
    return source
  }
}

// 시험은 이 값만 바꿔 실제 장치 없이 Recorder의 마이크 처리를 통과한다.
struct MicSeam {
  var devices = InputCandidate.devices
  var lidClosed = { InputCandidate.lidClosed }
  // 있으면 장치를 열지 않는다. 내장 마이크는 형식 대신 nil을 돌려준다.
  var open: ((String?, _ changed: @escaping () -> Void) throws -> AVAudioFormat?)?
  var close: ((Microphone) -> Void)?
}

// The tap owns the converter. Drain synchronously at pause, including any
// buffers that arrived between display ticks.
// 내장 마이크는 AVCaptureSession으로 그 장치만 연다. 기본 입력·출력 장치를 건드리지 않아
// 블루투스 이어폰이 통화 음질로 바뀌지 않고, 이어폰을 연결하거나 빼도 영향을 받지 않는다.
// 기본 입력 장치는 AVAudioEngine으로 연다.
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
  private let engine = AVAudioEngine()
  private var session: AVCaptureSession?
  private let samples = DispatchQueue(label: "SayMoreEnhanced.capture")
  var kind = MicKind.system
  private var heard = false  // 0이 아닌 소리를 받은 적이 있음
  private var opened = ProcessInfo.processInfo.systemUptime
  static let silenceLimit = 1.5
  private let lock = NSLock()
  private var data = Data()
  private var failed = false
  private let target = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private var converter: AVAudioConverter?
  private var observer: NSObjectProtocol?

  private var diagnostics: DictationLog?
  private let seam: MicSeam

  init(seam: MicSeam = MicSeam()) {
    self.seam = seam
    super.init()
  }

  func detachDiagnostics() {
    lock.lock()
    diagnostics = nil
    lock.unlock()
  }

  func configure(_ source: AVAudioFormat, diagnostics: DictationLog? = nil,
                 device: String = "fixture") throws {
    guard source.sampleRate > 0, source.channelCount > 0,
      let converter = AVAudioConverter(from: source, to: target)
    else { throw CocoaError(.fileReadUnknown) }
    converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
    converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
    converter.downmix = source.channelCount > 1
    converter.dither = false
    self.converter = converter
    self.diagnostics = diagnostics
    diagnostics?.configure(source, device: device)
  }

  // 내장 마이크를 열지 못하면 기본 입력 장치로 연다.
  static func open<Device>(
    _ builtIn: Device?, builtIn openBuiltIn: (Device) throws -> Void, system: () throws -> Void
  ) rethrows -> MicKind {
    if let builtIn {
      do {
        try openBuiltIn(builtIn)
        return .builtIn
      } catch {
        NSLog("SayMore built-in microphone failed: %@", error.localizedDescription)
      }
    }
    try system()
    return .system
  }

  func start(
    builtIn: String?, diagnostics: DictationLog?, _ changed: @escaping () -> Void
  ) throws {
    func fake(
      _ id: String?, _ open: (String?, @escaping () -> Void) throws -> AVAudioFormat?
    ) throws {
      kind = id == nil ? .system : .builtIn
      self.diagnostics = diagnostics
      if let format = try open(id, changed) {
        try configure(format, diagnostics: diagnostics, device: kind.rawValue)
      }
    }
    kind = try Self.open(
      builtIn,
      builtIn: {
        if let open = seam.open { return try fake($0, open) }
        try startBuiltIn($0, diagnostics: diagnostics, changed)
      },
      system: {
        if let open = seam.open { return try fake(nil, open) }
        try startSystem(diagnostics: diagnostics, changed)
      })
    opened = ProcessInfo.processInfo.systemUptime
  }

  private func startBuiltIn(
    _ id: String, diagnostics: DictationLog?, _ changed: @escaping () -> Void
  ) throws {
    guard let device = AVCaptureDevice(uniqueID: id) else { throw CocoaError(.fileReadUnknown) }
    let session = AVCaptureSession()
    let input = try AVCaptureDeviceInput(device: device)
    let output = AVCaptureAudioDataOutput()
    guard session.canAddInput(input), session.canAddOutput(output)
    else { throw CocoaError(.fileReadUnknown) }
    session.addInput(input)
    session.addOutput(output)
    // 채널이 여럿인 마이크도 1채널로 받는다. 표본율은 장치 값 그대로다.
    output.audioSettings = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
      AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ]
    output.setSampleBufferDelegate(self, queue: samples)
    kind = .builtIn  // 첫 소리가 오면 진단 기록에 적으므로 시작 전에 정한다
    self.diagnostics = diagnostics
    session.startRunning()
    guard session.isRunning else { throw CocoaError(.fileReadUnknown) }
    self.session = session
    observer = NotificationCenter.default.addObserver(
      forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main
    ) { _ in changed() }
  }

  private func startSystem(diagnostics: DictationLog?, _ changed: @escaping () -> Void) throws {
    kind = .system
    let node = engine.inputNode
    let source = node.outputFormat(forBus: 0)
    try configure(source, diagnostics: diagnostics, device: kind.rawValue)
    node.installTap(onBus: 0, bufferSize: 1024, format: source) { [weak self] input, time in
      self?.receive(input, time: time.isSampleTimeValid ? time.sampleTime : nil)
    }
    try engine.start()
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { _ in changed() }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) { receive(sample) }

  // 내장 마이크의 형식은 첫 소리가 와야 알 수 있다.
  func receive(_ sample: CMSampleBuffer) {
    let frames = CMSampleBufferGetNumSamples(sample)
    guard frames > 0, let description = CMSampleBufferGetFormatDescription(sample) else { return }
    // 3채널 이상은 AVAudioFormat을 만들 수 없다. cmAudioFormatDescription 쪽은 그때 앱이 죽는다.
    guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description),
      let format = AVAudioFormat(streamDescription: stream)
    else {
      lock.lock()
      failed = true
      lock.unlock()
      return
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
    else { return }
    buffer.frameLength = buffer.frameCapacity
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr
    else { return }
    lock.lock()
    // 실패하면 converter가 없어 아래 receive가 failed를 세운다.
    if converter == nil { try? configure(format, diagnostics: diagnostics, device: kind.rawValue) }
    lock.unlock()
    receive(buffer)
  }

  // 내장 마이크에서 아직 소리를 받지 못했다.
  var unheard: Bool {
    lock.lock()
    defer { lock.unlock() }
    return kind == .builtIn && !heard
  }

  // 내장 마이크를 열었는데 한동안 소리가 없거나 0만 들어오면 쓸 수 없는 것으로 본다.
  func silent(at now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return kind == .builtIn && !heard && (failed || now - opened > Self.silenceLimit)
  }

  func receive(_ input: AVAudioPCMBuffer, time: Int64? = nil) {
    lock.lock()
    defer { lock.unlock() }
    guard let converter, converter.inputFormat == input.format else {
      failed = true
      return
    }
    diagnostics?.append(input, time: time, originalInput: true)
    let pull = ConverterInput(input)
    convert(converter) { _, status in pull.take(status) }
  }
  private func convert(_ converter: AVAudioConverter, _ block: @escaping AVAudioConverterInputBlock)
  {
    while let buffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) {
      var error: NSError?
      let result = converter.convert(to: buffer, error: &error, withInputFrom: block)
      if result == .error {
        failed = true
        break
      }
      if buffer.frameLength > 0, let p = buffer.int16ChannelData?[0] {
        diagnostics?.append(buffer, time: nil, originalInput: false)
        if !heard { heard = (0..<Int(buffer.frameLength)).contains { p[$0] != 0 } }
        data.append(
          UnsafeRawPointer(p).assumingMemoryBound(to: UInt8.self),
          count: Int(buffer.frameLength) * 2)
      }
      if result != .haveData || buffer.frameLength == 0 { break }
    }
  }
  func drain() -> (Data, Bool) {
    lock.lock()
    defer { lock.unlock() }
    defer { data = Data() }
    return (data, failed)
  }
  func stop() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    if seam.open != nil {
      seam.close?(self)
    } else if let session {
      session.stopRunning()
      samples.sync {}  // 전달 중인 소리까지 받는다
    } else {
      // inputNode는 읽기만 해도 기본 입력 장치를 잡으므로 내장 마이크 때는 건드리지 않는다.
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
    }
    flushConverter()
  }
  func flushConverter() {
    lock.lock()
    defer { lock.unlock() }
    if let converter {
      convert(converter) { _, status in
        status.pointee = .endOfStream
        return nil
      }
    }
    converter = nil
  }
}
