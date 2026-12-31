import AVFoundation
import Foundation

enum Chime {
  // Generate the same PCM for playback and the documented waveform.
  static func wav(rising: Bool) -> Data {
    let rate = 48000
    let frames = 21120
    var data = Data()
    func put<T: FixedWidthInteger>(_ x: T) {
      var value = x.littleEndian
      withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
    data.append(contentsOf: "RIFF".utf8)
    put(UInt32(frames * 4 + 36))
    data.append(contentsOf: "WAVEfmt ".utf8)
    put(UInt32(16))
    put(UInt16(1))
    put(UInt16(2))
    put(UInt32(rate))
    put(UInt32(rate * 4))
    put(UInt16(4))
    put(UInt16(16))
    data.append(contentsOf: "data".utf8)
    put(UInt32(frames * 4))
    var samples = [Double]()
    for i in 0..<frames {
      let t = Double(i) / Double(rate)
      for phase in [-0.23, 0.23] {
        func note(_ offset: Double, _ frequency: Double, _ decay: Double) -> Double {
          let age = t - offset
          if age <= 0 { return 0 }
          let a = age * 2 * Double.pi * frequency + phase
          let envelope = min(1, age / 0.004) * exp(-age * decay)
          return envelope * (sin(a) + 0.017 * sin(3 * a))
        }
        let first = note(0.023, 392, rising ? 18 : 22)
        let last = note(0.155, rising ? 523.25 : 293.66, 15)
        samples.append((first + last) * min(1, (0.44 - t) / 0.014))
      }
    }
    let gain = 32767 * pow(10.0, -12.0 / 20) / (samples.map(abs).max() ?? 1)
    for x in samples { put(Int16((x * gain).rounded())) }
    return data
  }
}

final class Sounds: NSObject, AVAudioPlayerDelegate {
  private let start = Chime.wav(rising: true)
  private let end = Chime.wav(rising: false)
  private var current: AVAudioPlayer?
  private let failure: () -> Void
  private(set) var completed = 0

  init(failure: @escaping () -> Void) { self.failure = failure }

  func play(_ rising: Bool) {
    current?.stop()
    current = nil
    do {
      // Resolve the default output after the microphone route has changed.
      let player = try AVAudioPlayer(
        data: rising ? start : end, fileTypeHint: AVFileType.wav.rawValue)
      player.delegate = self
      player.volume = 1
      current = player
      guard player.prepareToPlay(), player.play() else {
        failed()
        return
      }
      NSLog("SayMore chime: %@", rising ? "start" : "stop")
    } catch { failed() }
  }

  private func failed() {
    NSLog("SayMore chime failed")
    current = nil
    failure()
  }
  func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
    if current === player { failed() }
  }
  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    guard current === player else { return }
    guard flag else {
      failed()
      return
    }
    completed += 1
    NSLog("SayMore chime completed")
    current = nil
  }
}
