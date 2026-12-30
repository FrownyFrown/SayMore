import AVFoundation

// Reuse a speech fixture at three gains, normalized by the loudest 20 ms
// window. Drive the actual converter, Recorder and both Pill configurations.
@MainActor func testMeter(_ url: URL, library: Library) throws {
  let file = try AVAudioFile(forReading: url)
  let format = file.processingFormat
  precondition(format.sampleRate == 16000 && format.channelCount == 1)
  let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
  try file.read(into: audio)
  let source = audio.floatChannelData![0]
  let length = Int(audio.frameLength)
  var peak = 0.0
  for start in stride(from: 0, to: length - 319, by: 320) {
    var sum = 0.0
    for i in start..<start + 320 { sum += pow(Double(source[i]), 2) }
    peak = max(peak, sqrt(sum / 320))
  }
  precondition(peak > 0)
  let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800)!
  block.frameLength = 800
  var log = "mode,peak_window_dBFS,time_ms,bar0,bar1,bar2,bar3,bar4,bar5,bar6,bar7,bar8,bar9\n"
  for meeting in [false, true] {
    let mode = meeting ? "meeting" : "short"
    let recorder = Recorder(library, simulation: true)
    if meeting {
      let dir = library.meetings.appending(path: "meter")
      _ = try Journal(folder: dir, new: .init(parts: [], rules: [:]))
      recorder.recover(dir)
    }
    recorder.phase = meeting ? .meeting : .short
    let pill = Pill(r: recorder)
    precondition(pill.open == meeting)
    var previous = 0.0
    for db in [-100, -40, -25, -10] {
      let gain = db == -100 ? 0 : pow(10, Double(db) / 20) / peak
      let mic = Microphone()
      try mic.configure(format)
      var time = 0.0
      recorder.meter = Meter(clock: { time })
      let bars = pill.bars
      var centers = [Double]()
      var all = [Double]()
      let label = db == -100 ? "silence" : String(db)
      for start in stride(from: 0, to: length + 3200, by: 800) {
        for i in 0..<800 {
          let sample = start + i < length ? Double(source[start + i]) * gain : 0
          block.floatChannelData![0][i] = Float(min(1, max(-1, sample)))
        }
        mic.receive(block)
        let (bytes, failed) = mic.drain()
        precondition(!failed && !bytes.isEmpty)
        time = Double(start + 800) / 16000
        try recorder.ingest(bytes)
        let heights = bars.meter.heights()
        precondition(
          heights == Array(heights.reversed()) && heights.allSatisfy { (2...18).contains($0) })
        centers.append(heights[4])
        all.append(contentsOf: heights)
        log +=
          "\(mode),\(label),\((start + 800) / 16),"
          + heights.map {
            String(format: "%.3f", $0)
          }.joined(separator: ",") + "\n"
      }
      let maxHeight = centers.max()!
      let mean = all.reduce(0, +) / Double(all.count)
      print(mode, label, String(format: "mean %.2f center max %.2f pt", mean, maxHeight))
      if gain == 0 {
        precondition(maxHeight <= 2.28)
      } else {
        precondition(maxHeight > previous + 2)
      }
      previous = maxHeight
    }
  }
  if let path = ProcessInfo.processInfo.environment["SAYMORE_METER_LOG"] {
    try log.write(toFile: path, atomically: true, encoding: .utf8)
  }
  // Fixed background at -42 dBFS should settle. A burst must reach the
  // center before the edges and disappear after release.
  var time = 0.0
  let meter = Meter(clock: { time })
  func feed(_ sample: Int16, _ frames: Int) {
    for _ in 0..<frames {
      time += 0.02
      meter.update([Int16](repeating: sample, count: 320).withUnsafeBytes { Data($0) })
    }
  }
  feed(260, 100)
  precondition(meter.heights().max()! < 2.3)
  feed(10362, 1)
  feed(0, 4)
  precondition(meter.heights()[4] > 12 && meter.heights()[0] < 2.3)
  feed(0, 4)
  precondition(meter.heights()[0] > 6 && meter.heights()[4] > 6)
  feed(0, 40)
  precondition(meter.heights().max()! < 2.3)
  print("noise, attack, outward propagation and release passed")
}
