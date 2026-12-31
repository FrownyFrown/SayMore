import AVFoundation

// AVCaptureSession이 주는 것과 같은 CMSampleBuffer를 만들어 표본율과 채널이 다른 형식을 변환한다.
func micSample(_ rate: Double, _ channels: UInt32, _ value: Float) -> CMSampleBuffer {
  var stream = AudioStreamBasicDescription(
    mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
    mBytesPerPacket: 4 * channels, mFramesPerPacket: 1, mBytesPerFrame: 4 * channels,
    mChannelsPerFrame: channels, mBitsPerChannel: 32, mReserved: 0)
  var format: CMAudioFormatDescription?
  CMAudioFormatDescriptionCreate(
    allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0,
    magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
  let frames = Int(rate / 10)
  let values = [Float](repeating: value, count: frames * Int(channels))
  var block: CMBlockBuffer?
  CMBlockBufferCreateWithMemoryBlock(
    allocator: nil, memoryBlock: nil, blockLength: values.count * 4, blockAllocator: nil,
    customBlockSource: nil, offsetToData: 0, dataLength: values.count * 4,
    flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
  _ = values.withUnsafeBytes {
    CMBlockBufferReplaceDataBytes(
      with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: $0.count)
  }
  var result: CMSampleBuffer?
  CMAudioSampleBufferCreateReadyWithPacketDescriptions(
    allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: frames,
    presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &result)
  return result!
}

// 실제 장치를 열지 않는다. 장치 고르기, 실패 시 대체, 소리 변환, 설정 파일만 검사한다.
func testMicrophoneChoice() throws {
  var failed = [String]()
  func check(_ passed: Bool, _ name: String) { if !passed { failed.append(name) } }
  let imic: UInt32 = 0x696D_6963, emic: UInt32 = 0x656D_6963
  func device(_ id: String, builtIn: Bool = true, source: UInt32? = nil, suspended: Bool = false)
    -> InputCandidate
  { InputCandidate(id: id, builtIn: builtIn, source: source, suspended: suspended) }
  func pick(_ list: [InputCandidate], enabled: Bool = true, lidClosed: Bool = false) -> String? {
    InputCandidate.pick(list, enabled: enabled, lidClosed: lidClosed)
  }
  let earphone = device("bt", builtIn: false)
  let inside = device("in", source: imic)
  let jack = device("jack", source: emic)
  check(pick([earphone, inside]) == "in", "내장 있음")
  check(pick([jack, inside]) == "in", "헤드폰 단자 마이크는 건너뜀")
  check(pick([earphone, device("plain")]) == "plain", "데이터 소스 없는 내장")
  check(pick([]) == nil && pick([earphone]) == nil && pick([jack]) == nil, "내장 없음")
  check(pick([device("in", source: imic, suspended: true)]) == nil, "중지된 장치")
  check(pick([inside], lidClosed: true) == nil, "덮개 닫음")
  check(pick([inside], enabled: false) == nil, "스위치 끔")

  struct Refused: Error {}
  var opened = [String]()
  func open(_ id: String?, refuse: Bool = false) throws -> MicKind {
    opened = []
    return try Microphone.open(
      id,
      builtIn: {
        opened.append($0)
        if refuse { throw Refused() }
      }, system: { opened.append("system") })
  }
  check(try open("in") == .builtIn && opened == ["in"], "내장 열기")
  check(try open("in", refuse: true) == .system && opened == ["in", "system"], "열기 실패")
  check(try open(nil) == .system && opened == ["system"], "내장 없이 열기")
  check(MicKind.builtIn.rawValue == "built_in" && MicKind.system.rawValue == "default", "진단 값")

  for (rate, channels) in [(48000.0, UInt32(1)), (44100, 2), (24000, 1)] {
    let mic = Microphone()
    mic.kind = .builtIn
    let start = ProcessInfo.processInfo.systemUptime
    check(!mic.silent(at: start) && mic.silent(at: start + 5), "\(rate) 소리 없음")
    for _ in 0..<5 { mic.receive(micSample(rate, channels, 0)) }
    check(mic.silent(at: start + 5), "\(rate) 0만 들어옴")
    for _ in 0..<5 { mic.receive(micSample(rate, channels, 0.25)) }
    mic.flushConverter()
    let (pcm, broken) = mic.drain()
    check(!broken && abs(pcm.count - 32000) <= 640, "\(rate)/\(channels) 변환 \(pcm.count)")
    check(!mic.silent(at: start + 5), "\(rate) 소리 들어옴")
    check(!Microphone().silent(at: start + 5), "기본 입력은 다시 열지 않음")
  }

  for channels in [UInt32(3), 4] {  // 죽지 않고 기본 입력으로 넘길 대상이 된다
    let mic = Microphone()
    mic.kind = .builtIn
    mic.receive(micSample(48000, channels, 0.25))
    let (pcm, broken) = mic.drain()
    check(broken && pcm.isEmpty && mic.silent() && mic.unheard, "\(channels)채널")
  }

  var looked = 0
  func choose(_ enabled: Bool, _ lid: Bool, _ list: [InputCandidate]) -> String {
    let choice = InputCandidate.choose(
      enabled: enabled, lidClosed: { lid }, devices: { looked += 1; return list })
    return choice.id ?? choice.reason ?? "?"
  }
  check(choose(false, false, [inside]) == "off" && choose(true, true, [inside]) == "lid", "이유")
  check(looked == 0, "쓰지 않을 때는 장치를 찾지 않음")
  check(choose(true, false, []) == "no_device" && choose(true, false, [inside]) == "in", "장치")

  var prefs = Preferences()
  prefs.minutes = 42
  let old = try JSONEncoder().encode(prefs)
  check(!String(decoding: old, as: UTF8.self).contains("builtInMic"), "옛 설정에 항목 없음")
  var read = try JSONDecoder().decode(Preferences.self, from: old)
  check(read.useBuiltInMic && read.minutes == 42, "옛 설정은 켜짐")
  read.useBuiltInMic = false
  let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(read))
  check(!saved.useBuiltInMic && saved.minutes == 42, "끔 저장")

  precondition(failed.isEmpty, "마이크 선택 실패: \(failed)")
  print("built-in microphone choice, fallback, sample conversion and old preferences passed")
}
