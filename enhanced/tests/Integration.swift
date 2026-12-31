import AVFoundation
import AppKit
import SwiftUI

// test.sh가 만들고 지우는 폴더. FileManager의 temporaryDirectory는 TMPDIR을 따르지 않아 강제 종료 뒤에 남는다.
let temporary = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)

@main struct Tests {
  @MainActor static func main() throws {
    signal(SIGPIPE, SIG_IGN)
    setvbuf(stdout, nil, _IOLBF, 0)  // 파일로 받을 때도 중단되기 전까지의 결과를 남긴다
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
    let args = CommandLine.arguments
    if args[1] == "render" {
      try render(URL(fileURLWithPath: args[2]))
      return
    }
    if args[1] == "screens" {
      try renderScreens(URL(fileURLWithPath: args[2]), root: temporary)
      return
    }
    if args[1] == "cloud" { exit(runCloudTests(args[2], keyFile: args[3]) == 0 ? 0 : 1) }
    if args[1] == "recorder" {
      exit(runRecorderTests(args[2], root: temporary, keyFile: args[3]) == 0 ? 0 : 1)
    }
    if args[1] == "polish" {
      exit(runPolishTests(root: temporary, keyFile: args[2]) == 0 ? 0 : 1)
    }
    let meterRoot = temporary.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: meterRoot) }
    if args.count > 2 {
      let library = Library(support: meterRoot, docs: meterRoot)
      try library.prepare()
      try testMeter(URL(fileURLWithPath: args[2]), library: library)
      if args[1] == "meter" { return }
    }
    try testTerms()
    if args[1] == "terms" { return }
    if args[1] != "shortcuts" { try testMigration() }
    if args[1] == "migration" { return }
    try testShortcuts()
    if args[1] == "shortcuts" { return }
    testMeetingScroll()
    let access = Recorder(
      Library(support: temporary, docs: temporary), simulation: true)
    for status in [AVAuthorizationStatus.denied, .restricted] {
      access.updateAccess(status, trusted: false)
      for meeting in [false, true] {
        access.request(meeting)
        precondition(access.notice == .microphone && access.phase == .idle && access.bridge == nil)
      }
    }
    access.updateAccess(.authorized, trusted: false)
    precondition(!access.micBlocked && access.pasteBlocked && access.notice == nil)
    access.deliver("테스트", trusted: false) { fatalError("paste without access") }
    precondition(access.last == "테스트" && access.notice == .paste)
    access.deliver("둘째", trusted: true) { false }
    precondition(access.last == "둘째" && access.notice == .focus)
    access.notice = nil
    access.deliver("셋째", trusted: true) { true }
    precondition(access.last == "셋째" && access.notice == nil)
    print("microphone denial, accessibility fallback and focus change passed")
    let mic = Microphone()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800)!
    block.frameLength = 4800
    for c in 0..<2 {
      for n in 0..<4800 {
        block.floatChannelData![c][n] = 0.25 * sin(Float(n) * 0.05)
      }
    }
    try mic.configure(format)
    for _ in 0..<10 { mic.receive(block) }
    mic.flushConverter()
    let (samples, failed) = mic.drain()
    let meter = Meter()
    meter.update(samples)
    precondition(
      !failed && abs(samples.count - 32000) < 128 && meter.heights()[4] > 10
        && samples.contains(where: { $0 != 0 }))
    print("48 kHz stereo to 16 kHz mono + meter passed")
    let root = URL(fileURLWithPath: args[1])
    let lib = Library(support: root, docs: root.appending(path: "Documents"))
    try lib.prepare()
    var config = Preferences()
    precondition(!config.always && config.minutes == 30 && !config.previewEnabled)
    config.previewEnabled = true
    let savedConfig = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(config))
    precondition(savedConfig.previewEnabled)
    config.keywords = false
    try "SDK".write(to: lib.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8)
    let short = try lib.parts(config, meeting: false)
    let long = try lib.parts(config, meeting: true)
    precondition(short == ["SDK"] && long.isEmpty)
    precondition(correction("오늘 유아이 수정", "오늘 UI 수정")?.1 == "UI")
    let folder = lib.meetings.appending(path: "crash")
    do {
      let j = try Journal(folder: folder, new: .init(parts: [], rules: [:]))
      try j.append(Data(count: 32000))
      try j.commit("first", through: 16000)
      try j.append(Data(count: 30 * 32000))
      let bytes = try Data(contentsOf: j.wav)
      precondition(
        bytes[40..<44].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } == 31 * 32000)
      try j.append(Data(count: 3000))
    }
    precondition(lib.recentMeetings().isEmpty)
    let saved = try Journal(folder: folder)
    precondition(saved.state.text == "first\n" && saved.bytes == 31 * 32000 + 3000)
    try saved.finish()
    precondition(lib.recentMeetings().map(\.lastPathComponent) == ["crash"])
    print("checkpoint + recovery after stale WAV header passed")
    let workspace = NotificationCenter()
    let locks = NotificationCenter()
    let r = Recorder(lib, simulation: true)
    r.prefs.useCloud = false  // 로컬 모델 시험. 저장되어 아래의 recovered도 로컬로 시작한다.
    let observer = PowerEvents(r, workspace: workspace, distributed: locks)
    defer { withExtendedLifetime(observer) {} }
    func wait(_ name: String, _ predicate: () -> Bool) {
      let limit = uptime + 60
      while !predicate() && uptime < limit {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
      }
      precondition(predicate(), "\(name) timeout: \(r.status) \(r.phase) \(r.message)")
      print(name, "passed")
    }
    let data = try Data(contentsOf: URL(fileURLWithPath: args[2]))
    guard let marker = data.range(of: Data("data".utf8)) else { fatalError("expected WAV") }
    let pcm = Data(data.dropFirst(marker.upperBound + 4))
    r.idleOverride = 1
    r.launch()
    wait("on demand") { r.bridge == nil && r.message.isEmpty }
    let keys = ShortcutController(r, register: { _, _ in {} })
    keys.start()
    let both = PhysicalKeys.standard
    keys.modifiers(both, extra: false)
    keys.modifiers(both, extra: true)
    keys.modifiers(0, extra: false)
    precondition(r.phase == .idle && r.bridge == nil)
    keys.modifiers(both, extra: false)
    precondition(r.phase == .idle && r.shortcutArmed && !Pill(r: r).idle)
    keys.modifiers(0, extra: false)
    precondition(r.phase == .short && r.handsFree && !r.shortcutArmed)
    let compact = Pill(r: r).size
    precondition(compact == CGSize(width: 70, height: 34))
    try r.ingest(pcm)
    keys.modifiers(both, extra: false)
    keys.modifiers(0, extra: false)
    wait("tap and cold buffer") { r.phase == .idle && !r.last.isEmpty }
    let pid = r.bridge!.pid
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-o", "pid=,rss=", "-p", String(pid)]
    try ps.run()
    ps.waitUntilExit()
    keys.modifiers(both, extra: false)
    wait("modifier hold") { r.phase == .short }
    precondition(!r.handsFree && r.bridge?.pid == pid && Pill(r: r).size == compact)
    try r.ingest(pcm)
    keys.modifiers(0, extra: false)
    wait("release and shared process") { r.phase == .idle && r.bridge?.pid == pid }
    wait("idle unload PID gone") { r.bridge == nil && kill(pid, 0) == -1 && errno == ESRCH }
    let previous = r.last
    keys.modifiers(both, extra: false)
    wait("second hold") { r.phase == .short }
    try r.ingest(pcm)
    keys.modifiers(both, extra: true)
    keys.modifiers(0, extra: false)
    precondition(r.phase == .idle && r.last == previous && r.bridge == nil)
    print("late conflicting key discarded hold")
    keys.apply(.chord(0x40))
    keys.modifiers(0x40, extra: false)
    precondition(r.phase == .idle && r.shortcutArmed)
    keys.modifiers(0, extra: false)
    precondition(r.phase == .short && r.handsFree && !r.shortcutArmed)
    r.cancel()
    keys.apply(.standard)
    r.prefs.always = true
    wait("always on") { r.status == "모델 로드됨" }
    let active = r.bridge!.pid
    r.request(false)
    try r.ingest(pcm)
    workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
    wait("cancel short on sleep") { r.phase == .idle && r.bridge == nil && kill(active, 0) == -1 }
    locks.post(name: .init("com.apple.screenIsLocked"), object: nil)
    workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    r.request(false)
    precondition(r.phase == .idle && r.bridge == nil)
    locks.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
    wait("wake once unlocked") { r.status == "모델 로드됨" }
    r.prefs.always = false
    r.draft = "참석자: 개발팀"
    r.request(true)
    try r.ingest(pcm)
    precondition(r.expanded && Pill(r: r).open)
    r.draft = "안건: SDK 업데이트"
    r.updateContext()
    workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
    precondition(r.phase == .paused && lib.unfinished().count == 1)
    let dir = lib.unfinished()[0]
    let context = try String(contentsOf: dir.appending(path: "이번 회의 맥락.txt"), encoding: .utf8)
    precondition(context == r.draft)
    let recovered = Recorder(lib, simulation: true)
    recovered.recover(dir)
    precondition(recovered.phase == .paused && recovered.draft == context)
    recovered.launch()
    recovered.request(true)
    try recovered.ingest(pcm)
    recovered.stop(pause: true)
    wait("replay and pause") { recovered.phase == .paused && !recovered.transcript.isEmpty }
    recovered.request(true)
    recovered.deviceChanged()
    precondition(recovered.phase == .paused)
    recovered.stop()
    wait("device stop + finish") { recovered.phase == .idle && lib.unfinished().isEmpty }
    let text = try String(contentsOf: dir.appending(path: "전사록.txt"), encoding: .utf8)
    precondition(!text.isEmpty && text == recovered.transcript)
    recovered.startDictation()
    try recovered.ingest(Data(count: 32000))
    recovered.stop()
    wait("silent dictation notice") { recovered.phase == .idle && recovered.notice == .empty }
    if let input = ProcessInfo.processInfo.environment["SAYMORE_MEETING_TEST"] {
      let fixtures = URL(fileURLWithPath: input, isDirectory: true)
      let wav = try Data(contentsOf: fixtures.appending(path: "normal/l01.wav"))
      let hint = try String(contentsOf: fixtures.appending(path: "context.txt"), encoding: .utf8)
      try hint.write(to: lib.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8)
      guard let header = wav.range(of: Data("data".utf8)) else { fatalError("expected WAV") }
      let audio = Data(wav.dropFirst(header.upperBound + 4))
      recovered.sleep("cold")
      recovered.wake("cold")
      precondition(recovered.bridge == nil)
      precondition(!recovered.prefs.previewEnabled && recovered.partial.isEmpty)
      recovered.prefs.previewEnabled = true
      let started = Date()
      recovered.request(true)
      let meeting = recovered.location!
      let output = meeting.appending(path: "전사록.txt")
      var captured = false, toggled = false, collapsed = false
      for i in stride(from: 0, to: audio.count - 1600, by: 1600) {
        let due = started.addingTimeInterval(Double(i + 1600) / 32000)
        RunLoop.current.run(until: due)
        try recovered.ingest(audio.subdata(in: i..<i+1600))
        guard !recovered.partial.isEmpty else { continue }
        let disk = try String(contentsOf: output, encoding: .utf8)
        let checkpoint = try JSONDecoder().decode(
          Journal.State.self, from: Data(contentsOf: meeting.appending(path: Journal.marker)))
        precondition(disk == recovered.transcript && checkpoint.text == disk)
        if !toggled {
          print("first cold Recorder preview", Date().timeIntervalSince(started))
          precondition(disk.isEmpty)
          recovered.prefs.previewEnabled = false
          precondition(recovered.partial.isEmpty)
          recovered.prefs.previewEnabled = true
          toggled = true
        } else if !collapsed {
          recovered.expanded = false
          precondition(recovered.partial.isEmpty)
          recovered.expanded = true
          collapsed = true
        } else if !disk.isEmpty && recovered.seconds >= 27 && recovered.partial.count >= 24 {
          if let path = ProcessInfo.processInfo.environment["SAYMORE_CAPTURE"] {
            try capturePreview(recovered, to: URL(fileURLWithPath: path))
          }
          captured = true
          break
        }
      }
      precondition(toggled && collapsed && captured && !recovered.partial.isEmpty)
      try recovered.ingest(Data(count: 32000))
      let first = recovered.transcript
      wait("VAD clears preview") { recovered.partial.isEmpty }
      precondition(recovered.transcript != first)
      recovered.stop()
      wait("live meeting saved") { recovered.phase == .idle }
      let final = try String(contentsOf: output, encoding: .utf8)
      precondition(final == recovered.transcript && final.hasPrefix(first))
    }
    try testCapture(recovered, url: URL(fileURLWithPath: args[2]))
    recovered.sleep("quit")
    print("integration passed")
  }
}
