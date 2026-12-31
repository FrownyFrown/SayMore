import AVFoundation
import Foundation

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

// The tap owns the converter. Drain synchronously at pause, including any
// buffers that arrived between display ticks.
final class Microphone {
  private let engine = AVAudioEngine()
  private let lock = NSLock()
  private var data = Data()
  private var failed = false
  private let target = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private var converter: AVAudioConverter?
  private var observer: NSObjectProtocol?

  private var diagnostics: DictationLog?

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

  private func deviceName(_ node: AVAudioInputNode) -> String {
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout.size(ofValue: id))
    guard let unit = node.audioUnit,
      AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                           kAudioUnitScope_Global, 0, &id, &size) == noErr else { return "unknown" }
    var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var name: Unmanaged<CFString>?
    size = UInt32(MemoryLayout.size(ofValue: name))
    guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
      let name else { return "unknown" }
    return name.takeRetainedValue() as String
  }

  func start(diagnostics: DictationLog?, _ changed: @escaping () -> Void) throws {
    let node = engine.inputNode
    let source = node.outputFormat(forBus: 0)
    try configure(source, diagnostics: diagnostics, device: deviceName(node))
    node.installTap(onBus: 0, bufferSize: 1024, format: source) { [weak self] input, time in
      self?.receive(input, time: time.isSampleTimeValid ? time.sampleTime : nil)
    }
    try engine.start()
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { _ in changed() }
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
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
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
