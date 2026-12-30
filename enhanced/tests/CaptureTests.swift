import AVFoundation

private final class FixtureInput: @unchecked Sendable {
  var sent = false
  let source: AVAudioPCMBuffer
  init(_ source: AVAudioPCMBuffer) { self.source = source }
  func pull(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
    status.pointee = sent ? .endOfStream : .haveData
    defer { sent = true }
    return sent ? nil : source
  }
}

private func upsample(_ source: AVAudioPCMBuffer, rate: Double) -> AVAudioPCMBuffer {
  let target = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
  let block = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 3 * source.frameLength + 512)!
  let up = AVAudioConverter(from: source.format, to: target)!
  up.sampleRateConverterQuality = AVAudioQuality.max.rawValue
  let input = FixtureInput(source)
  var error: NSError?
  let status = up.convert(to: block, error: &error) { _, status in input.pull(status) }
  precondition(error == nil && status != .error)
  return block
}

private func feed(_ mic: Microphone, _ raised: AVAudioPCMBuffer) {
  let chunk = AVAudioPCMBuffer(pcmFormat: raised.format, frameCapacity: 1024)!
  var start = 0
  while start < raised.frameLength {
    chunk.frameLength = min(1024, raised.frameLength - UInt32(start))
    chunk.floatChannelData![0].update(
      from: raised.floatChannelData![0] + start,
      count: Int(chunk.frameLength))
    mic.receive(chunk, time: Int64(start))
    start += Int(chunk.frameLength)
  }
}

@MainActor func testCapture(_ r: Recorder, url: URL) throws {
  let lib = r.library
  let fm = FileManager.default
  let file = try AVAudioFile(forReading: url)
  let source = AVAudioPCMBuffer(
    pcmFormat: file.processingFormat, frameCapacity: UInt32(file.length))!
  try file.read(into: source)
  func saved() throws -> [URL] {
    try fm.contentsOfDirectory(at: lib.diagnostics, includingPropertiesForKeys: nil)
      .sorted { $0.path > $1.path }
  }
  func finish() {
    r.stop()
    let limit = Date().addingTimeInterval(60)
    while r.phase != .idle && Date() < limit {
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    precondition(r.phase == .idle && !r.last.isEmpty && r.notice == nil, r.message)
  }
  precondition(r.prefs.diagnosticsEnabled)
  let keyword = lib.context.appending(path: "키워드.txt")
  try "UI, API".write(to: keyword, atomically: true, encoding: .utf8)
  let reference = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
  let directBuffer = AVAudioPCMBuffer(pcmFormat: reference.processingFormat, frameCapacity: 4096)!
  r.request(false)
  while reference.framePosition < reference.length {
    try reference.read(into: directBuffer)
    precondition(directBuffer.frameLength > 0)
    try r.ingest(
      Data(bytes: directBuffer.int16ChannelData![0], count: Int(directBuffer.frameLength) * 2))
  }
  finish()
  let originalText = r.last
  for rate in [48000.0, 44100, 24000] {
    let raised = upsample(source, rate: rate)
    let whole = Microphone()
    try whole.configure(raised.format)
    whole.receive(raised)
    whole.flushConverter()
    let (pcm, failed) = whole.drain()
    precondition(!failed && pcm.count == 2 * Int(source.frameLength))
    r.simulatedFormat = nil
    r.request(false)
    try r.ingest(pcm)
    finish()
    let direct = r.last
    r.simulatedFormat = raised.format
    r.request(false)
    feed(r.mic!, raised)
    finish()
    precondition(r.last == direct)
    if rate == 48000 && url.lastPathComponent == "s01.wav" {
      precondition(r.last == originalText, "16 kHz original: \(originalText) 48 kHz: \(r.last)")
    }
    let entry = try saved()[0]
    let trace =
      try JSONSerialization.jsonObject(with: Data(contentsOf: entry.appending(path: "trace.json")))
      as! [String: Any]
    let recognition = trace["recognition"] as! [String: Any]
    precondition(trace["rate"] as? Double == rate && trace["device"] as? String == "fixture")
    precondition((recognition["context"] as! String).contains("UI"))
    precondition(
      !(recognition["raw"] as! String).isEmpty && recognition["output"] as? String == direct)
    precondition(
      !(recognition["vad"] as! [[Int]]).isEmpty && (recognition["window"] as! [Int]).count == 2)
    let original = try AVAudioFile(forReading: entry.appending(path: "original.caf"))
    func contents(_ file: AVAudioFile) throws -> Data {
      let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
      var result = Data()
      while file.framePosition < file.length {
        try file.read(into: b)
        precondition(b.frameLength > 0)
        let plane = b.audioBufferList.pointee.mBuffers
        result.append(
          plane.mData!.assumingMemoryBound(to: UInt8.self), count: Int(plane.mDataByteSize))
      }
      return result
    }
    let copy = try contents(original)
    precondition(
      copy == Data(bytes: raised.floatChannelData![0], count: Int(raised.frameLength) * 4),
      "rate \(rate) bytes \(copy.count) expected \(raised.frameLength*4)")
    let wav = try AVAudioFile(
      forReading: entry.appending(path: "mono16k.wav"),
      commonFormat: .pcmFormatInt16, interleaved: true)
    let restored = try contents(wav)
    precondition(restored == pcm, "rate \(rate) bytes \(restored.count) expected \(pcm.count)")
    print("capture", rate, "Hz: exact PCM and transcript vs whole file", direct)
  }
  let oldest = try saved().last!
  let stereo = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 2, interleaved: true)!
  let input = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 4800)!
  input.frameLength = 4800
  for i in 0..<4800 {
    input.int16ChannelData![0][2 * i] = 0
    input.int16ChannelData![0][2 * i + 1] = 12000
  }
  for _ in 0..<8 {
    let log = try DictationLog(lib)
    let mic = Microphone()
    try mic.configure(stereo, diagnostics: log)
    mic.receive(input)
    mic.flushConverter()
    let (mono, failed) = mic.drain()
    let level = mono.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 1600, as: Int16.self) }
    precondition(!failed && (5900...6100).contains(level), "stereo right channel: \(level)")
    try log.close(RecognitionTrace(vad: [], window: [], context: "", raw: "", output: ""))
  }
  let retained = try saved()
  precondition(retained.count == 10 && !retained.contains(oldest))
  r.request(false)
  r.mic!.receive(upsample(source, rate: 24000))
  r.prefs.diagnosticsEnabled = false
  precondition(!fm.fileExists(atPath: lib.diagnostics.path))
  finish()
  precondition(!fm.fileExists(atPath: lib.diagnostics.path))
  precondition(!Recorder(lib, simulation: true).prefs.diagnosticsEnabled)
  r.prefs.diagnosticsEnabled = true
  r.request(false)
  r.cancel()
  let cancelled = try saved()
  precondition(cancelled.isEmpty)
  r.simulatedFormat = nil
  print("stereo Int16, diagnostics 10, opt-out during capture, deletion and cancellation passed")
}
