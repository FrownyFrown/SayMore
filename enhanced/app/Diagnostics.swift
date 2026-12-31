import AVFoundation

struct RecognitionTrace: Codable {
  // Half-open sample offsets in the 16 kHz WAV, before padding for Silero.
  let vad: [[Int]]
  let window: [Int]
  let context, raw: String
  var output: String
  // 로컬 엔진의 응답에는 없는 값이다. Optional이 아니면 그 응답 전체를 읽지 못한다.
  var engine: String? = nil
  var fallback: String? = nil
  var polished: Bool? = nil
  var polishMs: Int? = nil
  var polishFailure: String? = nil
  var cloudError: String? = nil
}

extension Library {
  var diagnostics: URL { support.appending(path: "diagnostics") }

  func clearDiagnostics() throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: diagnostics.path) { try fm.removeItem(at: diagnostics) }
  }
}

// Copy tap buffers before they are reused. Only the private serial queue touches
// audio files. Closing the session is a barrier for cancellation and opt-out.
final class DictationLog: @unchecked Sendable {
  private struct Block: Encodable {
    let time: Int64?
    let frames: UInt32
  }
  private struct Level: Encodable {
    var peak = 0.0
    var clipped = 0
    var count = 0
    var sumSquares = 0.0
    var rms = 0.0
    mutating func add(_ x: Double) {
      peak = max(peak, abs(x))
      if abs(x) >= 1 - 1.0 / 32768 { clipped += 1 }
      sumSquares += x * x
      count += 1
    }
  }
  private struct Record: Encodable {
    var device = ""
    var reason: String?  // 기본 입력을 쓴 까닭
    var openMs = [Int]()  // 마이크를 열 때마다 걸린 시간
    var rate = 0.0
    var channels: UInt32 = 0
    var format = ""
    var interleaved = false
    var blocks = [Block]()
    var input = Level()
    var mono16k = Level()
    var recognition: RecognitionTrace?
  }

  private let io = DispatchQueue(label: "SayMoreEnhanced.diagnostics")
  private let folder: URL
  private let library: Library
  private var record = Record()
  private var original, mono: AVAudioFile?
  private var failure: Error?

  init(_ library: Library) throws {
    self.library = library
    let fm = FileManager.default
    let root = library.diagnostics
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
      throw CocoaError(.fileWriteNoPermission)
    }
    for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    where url.lastPathComponent.hasPrefix(".pending-") {
      try fm.removeItem(at: url)
    }
    folder = root.appending(path: ".pending-" + UUID().uuidString)
    try fm.createDirectory(
      at: folder, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
  }

  func configure(_ format: AVAudioFormat, device: String) {
    io.async { [self] in
      record.device = device
      record.rate = format.sampleRate
      record.channels = format.channelCount
      record.format = String(describing: format)
      record.interleaved = format.isInterleaved
      do {
        original = try AVAudioFile(
          forWriting: folder.appending(path: "original.caf"),
          settings: format.settings, commonFormat: format.commonFormat,
          interleaved: format.isInterleaved)
        let target = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1,
          interleaved: true)!
        mono = try AVAudioFile(
          forWriting: folder.appending(path: "mono16k.wav"),
          settings: target.settings, commonFormat: .pcmFormatInt16, interleaved: true)
      } catch { failure = error }
    }
  }

  func opened(reason: String?, ms: Int) {
    io.async { [self] in
      record.reason = reason
      record.openMs.append(ms)
    }
  }

  func append(_ source: AVAudioPCMBuffer, time: Int64?, originalInput: Bool) {
    guard source.frameLength > 0 else { return }
    guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength)
    else {
      io.async { self.failure = CocoaError(.fileWriteUnknown) }
      return
    }
    copy.frameLength = source.frameLength
    for (src, dst) in zip(
      UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList),
      UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList))
    {
      memcpy(dst.mData!, src.mData!, Int(dst.mDataByteSize))
    }
    io.async { [self] in
      guard failure == nil else { return }
      do {
        if originalInput {
          record.blocks.append(Block(time: time, frames: copy.frameLength))
          try original?.write(from: copy)
        } else {
          try mono?.write(from: copy)
        }
        var level = originalInput ? record.input : record.mono16k
        for b in UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList) {
          let bytes = UnsafeRawBufferPointer(start: b.mData, count: Int(b.mDataByteSize))
          switch copy.format.commonFormat {
          case .pcmFormatFloat32: for x in bytes.bindMemory(to: Float.self) { level.add(Double(x)) }
          case .pcmFormatInt16:
            for x in bytes.bindMemory(to: Int16.self) { level.add(Double(x) / 32768) }
          default: break
          }
        }
        if originalInput { record.input = level } else { record.mono16k = level }
      } catch { failure = error }
    }
  }

  func close(_ trace: RecognitionTrace?) throws {
    try io.sync {
      original?.close()
      mono?.close()
      original = nil
      mono = nil
      let fm = FileManager.default
      guard let trace else {
        try fm.removeItem(at: folder)
        return
      }
      do {
        if let failure { throw failure }
        record.input.rms = sqrt(record.input.sumSquares / Double(max(1, record.input.count)))
        record.mono16k.rms = sqrt(record.mono16k.sumSquares / Double(max(1, record.mono16k.count)))
        record.recognition = trace
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: folder.appending(path: "trace.json"))
        let root = library.diagnostics
        let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
          .filter { $0.lastPathComponent.hasPrefix("dictation-") }
          .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in entries.dropFirst(9) { try fm.removeItem(at: old) }
        let name = "dictation-\(Int64(Date().timeIntervalSince1970 * 1_000_000))-\(UUID())"
        try fm.moveItem(at: folder, to: root.appending(path: name))
      } catch {
        try? fm.removeItem(at: folder)
        throw error
      }
    }
  }
}
