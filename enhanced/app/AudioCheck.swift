import AVFoundation
import AppKit

// Run from the signed executable without showing windows or touching the clipboard.
// Use a prepared test runtime. All documents, including the meeting, are temporary.
@MainActor
func checkAudio(_ args: [String]) throws {
  guard args.count == 4 || (args.count == 5 && args[4] == "--chimes") else {
    throw CocoaError(.fileReadInvalidFileName)
  }
  let support = URL(fileURLWithPath: args[2], isDirectory: true)
  let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[3]))
  guard file.length > 0, Double(file.length) <= 60 * file.processingFormat.sampleRate,
    let block = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)
  else { throw CocoaError(.fileReadCorruptFile) }

  let docs = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: docs) }
  let chimes = args.count == 5
  let recorder = Recorder(
    Library(support: support, docs: docs), simulation: true,
    checkChimes: chimes)
  recorder.launch()
  defer { recorder.sleep("check") }
  func wait(_ ready: () -> Bool) throws {
    let deadline = Date().addingTimeInterval(60)
    while !ready() {
      guard Date() < deadline, recorder.notice == nil, recorder.soundError.isEmpty else {
        throw CocoaError(.executableRuntimeMismatch)
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
  }

  for meeting in [false, true] {
    let mic = Microphone()
    try mic.configure(file.processingFormat)
    file.framePosition = 0
    recorder.request(meeting)
    guard recorder.recording else { throw CocoaError(.fileReadUnknown) }
    while file.framePosition < file.length {
      try file.read(into: block)
      guard block.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
      mic.receive(block)
      let (bytes, failed) = mic.drain()
      guard !failed else { throw CocoaError(.fileReadCorruptFile) }
      if !bytes.isEmpty { try recorder.ingest(bytes) }
    }
    mic.flushConverter()
    let (tail, failed) = mic.drain()
    guard !failed else { throw CocoaError(.fileReadCorruptFile) }
    if !tail.isEmpty { try recorder.ingest(tail) }
    if chimes && !meeting { try wait { recorder.completedChimes == 1 } }
    recorder.stop()
    try wait { recorder.phase == .idle }
    let result = meeting ? recorder.transcript : recorder.last
    guard !result.isEmpty else { throw CocoaError(.fileReadUnknown) }
    print(meeting ? "meeting" : "dictation", result.trimmingCharacters(in: .newlines))
    if chimes && !meeting {
      try wait { recorder.completedChimes == 2 }
      print("start and stop playback completed")
    }
  }
}
