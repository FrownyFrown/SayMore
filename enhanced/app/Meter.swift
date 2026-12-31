import Foundation

// Main-thread visualisation only. Use exactly the mono PCM sent to the recognizer.
// The recorder drains about every 50 ms, independently of tap buffer duration.
final class Meter {
  private var sum = 0.0
  private var count = 0
  private var floorDB = -56.0
  private var noiseWindow = [Double]()
  private var envelope = 0.0
  private var history = [Double](repeating: 0, count: 16)
  private var latest = 0.0
  private let clock: () -> Double

  init(clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
    self.clock = clock
  }

  func update(_ pcm: Data) {
    let now = clock()
    pcm.withUnsafeBytes { bytes in
      for offset in stride(from: 0, to: bytes.count - 1, by: 2) {
        let value = Double(bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)) / 32768
        sum += value * value
        count += 1
        if count == 320 {  // 20 ms at 16 kHz, including frames split across drains.
          let db = 10 * log10(max(1e-10, sum / 320))
          advance(db)
          count = 0
          sum = 0
          latest = now - Double(bytes.count - offset - 2) / 32000
        }
      }
    }
  }

  private func advance(_ db: Double) {
    // Track the quietest tenth of the last 1.5 s. Learn steady noise faster
    // than changing speech. Never let a long utterance close the gate entirely.
    noiseWindow.append(db)
    if noiseWindow.count > 75 { noiseWindow.removeFirst() }
    if noiseWindow.count >= 15 {
      let sorted = noiseWindow.sorted()
      let low = sorted[sorted.count / 10]
      let steady = sorted[sorted.count * 9 / 10] - low < 4
      let target = max(-60, min(-36, low))
      floorDB += (target - floorDB) * (target < floorDB ? 0.22 : steady ? 0.14 : 0.002)
    }
    let gate = max(-50, floorDB + 5)
    let target = min(1, max(0, (db - gate) / (-10 - gate)))
    let tau = target > envelope ? 0.016 : 0.105
    envelope += (target - envelope) * (1 - exp(-0.020 / tau))
    history.removeLast()
    history.insert(envelope, at: 0)
  }

  func heights() -> [Double] {
    let now = clock()
    let breath = 0.14 * (1 + sin(now * 2.6))
    // Play the buffered envelope 80 ms behind input, one frame later per pair.
    let age = max(0, now - latest)
    return (0..<10).map { index in
      let distance = Double(index < 5 ? 4 - index : index - 5)
      let frame = max(0, 4 + distance - age / 0.020)
      let a = Int(frame)
      let sample = history[a] + (history[a + 1] - history[a]) * (frame - Double(a))
      let level = sample * (1 - distance * 0.14) * exp(-max(0, age - 0.16) / 0.105)
      return 2 + breath + (16 - breath) * level
    }
  }
}
