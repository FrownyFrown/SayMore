import AppKit
import ScreenCaptureKit
import SwiftUI

// Capture only our own windows. Keep them behind normal apps, never activate,
// and remove them before encoding or writing a screenshot.
@MainActor private func capture(
  _ background: some View, size: CGSize, front: NSWindow,
  dark: Bool, to url: URL
) throws {
  let screen = NSScreen.screens[0]
  let rect = CGRect(x: 40, y: 40, width: size.width, height: size.height)
  let back = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
  let view = NSHostingView(
    rootView: background.frame(width: size.width, height: size.height).clipped())
  view.sizingOptions = []
  back.contentView = view
  back.hasShadow = false
  let windows = [back, front] + (front.attachedSheet.map { [$0] } ?? [])
  defer { for w in windows { w.close() } }
  for (i, w) in windows.prefix(2).enumerated() {
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.isReleasedWhenClosed = false
    w.ignoresMouseEvents = true
    w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1 + i)
    w.setFrameOrigin(
      NSPoint(
        x: rect.midX - w.frame.width / 2,
        y: rect.midY - (w is NSPanel ? (size.height > 300 ? 160 : 25) : w.frame.height / 2)))
    w.orderBack(nil)
    w.contentView?.layoutSubtreeIfNeeded()
  }
  RunLoop.current.run(until: Date().addingTimeInterval(0.42))
  let ids = windows.map { CGWindowID($0.windowNumber) }
  var finished = false
  var image: CGImage?
  Task { @MainActor in
    defer { finished = true }
    do {
      let targets = try await SCShareableContent.currentProcess
      let pair = targets.windows.filter { ids.contains($0.windowID) }
      guard pair.count == ids.count,
        let display = targets.displays.first(where: { $0.displayID == CGMainDisplayID() })
      else {
        print("Missing capture targets", pair.count, targets.displays.count)
        return
      }
      let config = SCStreamConfiguration()
      config.width = Int(size.width * 2)
      config.height = Int(size.height * 2)
      config.showsCursor = false
      config.sourceRect = CGRect(
        x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height)
      let filter = SCContentFilter(display: display, including: pair)
      filter.includeMenuBar = false
      image = try await SCScreenshotManager.captureImage(
        contentFilter: filter, configuration: config)
    } catch { print(error) }
  }
  let limit = uptime + 2
  while !finished && uptime < limit {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
  for w in windows { w.orderOut(nil) }
  guard let image else { throw CocoaError(.fileReadUnknown) }
  try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
}

private struct Desktop: View {
  let photo: NSImage
  let dark: Bool
  var body: some View {
    (dark ? Color.black : Color.white).opacity(dark ? 0.55 : 0.48)
      .background { Image(nsImage: photo).resizable().scaledToFill() }
      .overlay {
        VStack(alignment: .leading) {
          Text("DESIGN    /    WEEKLY     19 DEC")
            .font(.system(size: 19, weight: .semibold, design: .monospaced))
          Spacer()
          Text("Field notes     04").font(.system(size: 36, weight: .bold, design: .serif))
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      }.foregroundStyle(dark ? Color.white : Color.black)
  }
}

private struct Notes: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("RECORDING   /   03").font(.system(size: 10, weight: .bold, design: .monospaced))
        .foregroundStyle(.blue)
      Text("음성 인식 품질 점검").font(.system(size: 19, weight: .bold))
      HStack(spacing: 3) {
        Text("오늘 회의에서는")
        Text("SwiftUI").bold().padding(.horizontal, 3).background(.cyan)
        Text("컴포넌트").bold().padding(.horizontal, 3).background(.pink.opacity(0.7))
        Text("변경 사항과")
      }
      HStack(spacing: 3) {
        Text("회의록에 쓰이는")
        Text("키워드").bold().padding(.horizontal, 3).background(.yellow)
        Text("인식률을 점검합니다.")
      }
      Text("환경별 지연 시간은 다음 주에 공유합니다.")
    }.font(.system(size: 14)).foregroundStyle(.black)
      .frame(width: 360, height: 152).background(Color(white: 0.98))
  }
}

@MainActor private func popup(_ r: Recorder) -> NSWindow {
  let w = NSPanel(
    contentRect: NSRect(x: 0, y: 0, width: 750, height: 500),
    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
  w.backgroundColor = .clear
  w.hasShadow = false
  w.isOpaque = false
  w.hidesOnDeactivate = false
  w.contentView = NSHostingView(rootView: Pill(r: r))
  return w
}

@MainActor func capturePreview(_ r: Recorder, to url: URL) throws {
  precondition(Pill(r: r).open && !r.transcript.isEmpty && !r.partial.isEmpty)
  let wallpaper = NSImage(contentsOfFile: "/Library/User Pictures/Flowers/Lotus.heic")!
  try capture(
    Desktop(photo: wallpaper, dark: true), size: CGSize(width: 572, height: 416),
    front: popup(r), dark: true, to: url)
}

// Same deterministic room noise for both presentations, approximately -48 dBFS.
private func roomNoise() -> [Int16] {
  var seed: UInt32 = 42
  return (0..<32000).map { _ in
    seed = seed &* 1664525 &+ 1013904223
    return Int16(Int(seed >> 16) % 451 - 225)
  }
}

// 설정 화면에서 가장 긴 스크롤을 받아쓰기 엔진까지 내린다.
@MainActor private func scroll(_ window: NSWindow, to y: CGFloat) {
  func scrolls(_ view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
  }
  window.contentView!.layoutSubtreeIfNeeded()
  RunLoop.current.run(until: Date().addingTimeInterval(0.12))
  let scroll = scrolls(window.contentView!).max {
    ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
  }!
  scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
  scroll.reflectScrolledClipView(scroll.contentView)
}

@MainActor func render(_ dir: URL) throws {
  let root = temporary.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let lib = Library(support: root, docs: root)
  try lib.prepare()
  try """
  프로젝트
  SayMore Enhanced, SwiftUI, Liquid Glass

  음성 인식
  Qwen3-ASR, MLX, Silero VAD
  샘플링 주파수 16 kHz, 모노 PCM

  이번 주 안건
  한국어와 영어가 섞인 회의에서 고유명사 인식률 점검
  단축키 변경 후 받아쓰기 시작과 종료 확인
  """.write(to: lib.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8)
  for file in ["인물/개발팀.md", "회의/주간 리뷰.md", "회의/디자인 검토.md"] {
    try Data().write(to: lib.context.appending(path: file))
  }
  let r = Recorder(lib, simulation: true)
  r.prefs.selected = ["인물/개발팀.md", "회의/주간 리뷰.md"]
  r.status = "쓸 때 로드"
  r.last = "오늘 회의에서는 SwiftUI 컴포넌트와 음성 인식 결과를 검토했습니다."
  r.prefs.rules["스위프트 유아이"] = "SwiftUI"
  r.prefs.rules["세이모어"] = "SayMore"
  r.draft = """
    주간 디자인 리뷰
    참석자   기획팀, 개발팀, 디자인팀

    1. 녹음 상태별 음량 막대와 애니메이션 확인
    2. 맥락 문서에 등록한 프로젝트 이름 인식률 점검
    3. 다음 주 인터뷰 일정 논의

    주요 용어
    SwiftUI, Liquid Glass, Qwen3-ASR, Silero VAD
    """
  for stamp in ["2026-12-19 10-20-00-000", "2026-12-18 15-30-00-000", "2026-12-16 09-00-00-000"] {
    let journal = try Journal(folder: lib.meetings.appending(path: stamp), new: .init(parts: [], rules: [:]))
    try journal.finish()
  }
  let keys = ShortcutController(r, register: { _, _ in {} })
  r.updateAccess(.authorized, trusted: true, listening: true)
  keys.start()
  let settings = CGSize(width: 976, height: 764)
  let pill = CGSize(width: 360, height: 152)
  let photo = NSImage(contentsOfFile: "/Library/User Pictures/Nature/Leaf.heic")!
  let wallpaper = NSImage(contentsOfFile: "/Library/User Pictures/Flowers/Lotus.heic")!
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  for dark in [false, true] {
    for (tab, editor, name) in [
      (MainTab.home, Editor.meeting, "home"), (.context, .meeting, "meeting-editor"),
      (.context, .defaults, "context-editor"), (.context, .dictionary, "dictionary"),
      (.settings, .meeting, "shortcut-settings"), (.settings, .meeting, "shortcut-capture"),
    ] {
      if dark && name == "shortcut-capture" { continue }
      r.tab = tab
      r.editor = editor
      if name == "shortcut-capture" { keys.begin() }
      try capture(
        Desktop(photo: wallpaper, dark: dark), size: settings, front: SettingsWindow(r, keys: keys),
        dark: dark, to: dir.appending(path: name + (dark ? "-dark" : "") + ".png"))
      keys.cancel()
    }
  }
  r.tab = .settings
  r.updateAccess(.authorized, trusted: false)
  keys.refreshBinding()
  for dark in [false, true] {
    try capture(
      Desktop(photo: wallpaper, dark: dark), size: settings, front: SettingsWindow(r, keys: keys),
      dark: dark, to: dir.appending(path: dark ? "access-dark.png" : "access.png"))
  }
  r.shortcutArmed = true
  try capture(Color.white, size: pill, front: popup(r), dark: false, to: dir.appending(path: "armed.png"))
  r.shortcutArmed = false
  r.updateAccess(.denied, trusted: false)
  try capture(
    Desktop(photo: wallpaper, dark: true), size: settings, front: SettingsWindow(r, keys: keys),
    dark: true, to: dir.appending(path: "denied.png"))
  r.tab = .home
  try capture(
    VStack {
      ForEach(0..<20, id: \.self) { _ in
        Text("뒤쪽 문서의 글자 대비 확인 · SayMore Enhanced").font(.largeTitle)
      }
    }.foregroundStyle(.white).frame(width: settings.width, height: settings.height).background(
      .black),
    size: settings, front: SettingsWindow(r, keys: keys), dark: true,
    to: dir.appending(path: "permissions.png"))
  r.updateAccess(.authorized, trusted: false)
  r.notice = .paste
  try capture(
    Color.white, size: pill, front: popup(r), dark: false,
    to: dir.appending(path: "paste-notice.png"))
  r.notice = nil
  r.meter = Meter(clock: { 1 })
  r.phase = .short
  try capture(Color.white, size: pill, front: popup(r), dark: false,
              to: dir.appending(path: "short-silence.png"))
  r.meter.update(roomNoise().withUnsafeBytes { Data($0) })
  try capture(Color.white, size: pill, front: popup(r), dark: false,
              to: dir.appending(path: "short-quiet.png"))
  let pulse = (0..<3200).map { i in
    Int16((i < 1440 ? 120 : 7000) * sin(Double(i) * 0.09))
  }
  r.meter.update(pulse.withUnsafeBytes { Data($0) })
  r.phase = .short
  r.handsFree = true
  try capture(
    Notes(), size: pill, front: popup(r), dark: false,
    to: dir.appending(path: "detail-recording.png"))
  try capture(
    Text("GLASS").font(.system(size: 77, weight: .heavy, design: .rounded))
      .foregroundStyle(.indigo).frame(width: pill.width, height: pill.height).background(.white),
    size: pill, front: popup(r), dark: false, to: dir.appending(path: "type-recording.png"))
  try capture(
    Image(nsImage: photo).resizable().scaledToFill(), size: pill, front: popup(r), dark: false,
    to: dir.appending(path: "photo-recording.png"))
  for dark in [false, true] {
    let theme = dark ? "dark" : "light"
    for (name, phase) in [("idle", Phase.idle), ("recording", .short), ("processing", .finishing)] {
      r.phase = phase
      try capture(
        dark ? Color.black : Color.white, size: pill, front: popup(r), dark: dark,
        to: dir.appending(path: theme + "-" + name + ".png"))
    }
  }
  r.phase = .short
  try capture(
    Desktop(photo: wallpaper, dark: true), size: pill, front: popup(r), dark: true,
    to: dir.appending(path: "hands-free.png"))
  r.phase = .idle
  let folder = lib.meetings.appending(path: "sample")
  _ = try Journal(folder: folder, new: .init(parts: [], rules: [:]))
  r.recover(folder)
  r.phase = .meeting
  r.seconds = 743
  r.status = "모델 로드됨"
  r.transcript = """
    지난주에 이야기한 녹음 화면부터 볼게요. 먼저 밝은 배경에서 흰색 음량 막대가 잘 보이는지 확인해 주세요.

    이번에는 SwiftUI로 만든 맥락 편집기입니다. 프로젝트 이름을 키워드에 추가하면 다음 녹음부터 반영됩니다.

    오늘 검토한 내용은 다음 주 인터뷰 전에 공유하겠습니다.
    """
  for dark in [false, true] {
    try capture(
      Desktop(photo: wallpaper, dark: dark), size: CGSize(width: 572, height: 416),
      front: popup(r), dark: dark,
      to: dir.appending(path: dark ? "meeting-panel-dark.png" : "meeting-panel.png"))
  }
  r.meter = Meter(clock: { 1 })
  try capture(Desktop(photo: wallpaper, dark: false), size: CGSize(width: 572, height: 416),
              front: popup(r), dark: false, to: dir.appending(path: "meeting-silence.png"))
  r.meter.update(roomNoise().withUnsafeBytes { Data($0) })
  try capture(Desktop(photo: wallpaper, dark: false), size: CGSize(width: 572, height: 416),
              front: popup(r), dark: false, to: dir.appending(path: "meeting-quiet.png"))
  for rising in [true, false] {
    let wav = Chime.wav(rising: rising)
    precondition(wav.count == 44 + 21120 * 4)
    let png = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 380, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: png)
    NSColor(calibratedRed: 0.055, green: 0.08, blue: 0.13, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 1200, height: 380).fill()
    func label(_ s: String, _ x: Double, _ y: Double, _ size: Double) {
      (s as NSString).draw(
        at: NSPoint(x: x, y: y),
        withAttributes: [
          .font: NSFont.monospacedSystemFont(ofSize: size, weight: .medium),
          .foregroundColor: NSColor.white,
        ])
    }
    label(rising ? "START    G4  →  C5" : "STOP     G4  →  D4", 48, 326, 25)
    label("48 kHz   /   Stereo   /   -12.0 dBFS", 735, 329, 18)
    NSColor.white.withAlphaComponent(0.16).setFill()
    for i in 0...11 {
      let x = Double(60 + i * 98)
      NSRect(x: x, y: 48, width: 1, height: 248).fill()
      label("\(i*40)", x - 10, 22, 14)
    }
    label("ms", 1160, 22, 14)
    for channel in 0...1 {
      let path = NSBezierPath()
      let y = channel == 0 ? 235.0 : 108.0
      label(channel == 0 ? "L" : "R", 25, y - 8, 16)
      for n in 0..<21120 {
        let idx = 44 + 4 * n + 2 * channel
        let value = Int16(bitPattern: UInt16(wav[idx]) | UInt16(wav[idx + 1]) << 8)
        let pt = NSPoint(x: 60 + Double(n) * 1078 / 21120, y: y + Double(value) / 79)
        if n == 0 { path.move(to: pt) } else { path.line(to: pt) }
      }
      (channel == 0 ? NSColor.systemMint : NSColor.systemCyan).setStroke()
      path.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    try png.representation(using: .png, properties: [:])!.write(
      to: dir.appending(path: rising ? "start.png" : "end.png"))
  }
}

// 받아쓰기 엔진 설정, 단어, 다시 인식 화면. 상태 문구는 직접 적지 않고 가짜 서버와 가짜 엔진으로 만든다.
@MainActor func renderScreens(_ dir: URL, root: URL) throws {
  let wallpaper = NSImage(contentsOfFile: "/Library/User Pictures/Flowers/Lotus.heic")!
  let size = CGSize(width: 976, height: 764)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  // 어두운 화면은 창의 최소 크기로 찍는다.
  func shot(_ r: Recorder, _ name: String, pressing button: String? = nil) throws {
    for dark in [false, true] {
      let screen = Screen(r)
      let window = screen.window
      if dark { window.setFrame(NSRect(origin: .zero, size: window.minSize), display: false) }
      if r.tab == .settings { scroll(window, to: 300) }
      if let button {
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        precondition(screen.press(button), "\(button) 버튼이 없음")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        precondition(window.attachedSheet != nil, "확인 창이 없음")
      }
      try capture(
        Desktop(photo: wallpaper, dark: dark), size: size, front: window, dark: dark,
        to: dir.appending(path: name + (dark ? "-min-dark.png" : ".png")))
    }
  }
  func settings(_ rig: Rig, _ name: String, _ status: String) throws {
    precondition(rig.wait { rig.r.cloudStatus.contains(status) }, "\(name): \(rig.r.cloudStatus)")
    rig.r.tab = .settings
    try shot(rig.r, "settings-" + name)
  }
  func words(_ rig: Rig, _ name: String, _ text: String) throws {
    try text.write(
      to: rig.library.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8)
    rig.r.tab = .context
    rig.r.editor = .dictionary
    try shot(rig.r, "words" + name)
  }
  func allow(_ r: Recorder) { r.updateAccess(.authorized, trusted: true, listening: true) }
  let take = sound(1)

  let cloud = Rig(root.appending(path: "cloud"), adjust: allow)
  try settings(cloud, "saved", "저장됨, 첫 받아쓰기 때 확인")
  for (name, status, open) in [
    ("ready", "사용 가능", { $0.start() }),
    ("terms", "거절되어", { $0.start(); $0.send(["message_type": "keyterms_update_rejected"]) }),
    ("temporary", "연결 문제로", { $0.http(503) }),
    ("quota", "한도를 모두 써서", { $0.http(402) }),
    ("key", "키를 확인하세요", { $0.http(401) }),
  ] as [(String, String, (Peer) -> Void)] {
    cloud.server.queue.sync { cloud.server.onOpen = open }
    cloud.r.reconnectCloud()
    cloud.dictate(take)
    try settings(cloud, name, status)
    if name == "key" {
      precondition(cloud.r.notice == .cloud)
      try capture(
        Color.white, size: CGSize(width: 360, height: 152), front: popup(cloud.r), dark: false,
        to: dir.appending(path: "notice-cloud.png"))
    }
  }
  cloud.r.message = ""
  cloud.r.prefs.useCloud = false
  try settings(cloud, "local", "로컬로 인식합니다. API")
  cloud.close()

  var reading = KeyStore.Reading.missing
  let keys = KeyStore(
    read: { reading }, save: { _ in Thread.sleep(forTimeInterval: 3); return false }, delete: { false })
  let local = Rig(root.appending(path: "local"), key: nil, adjust: { allow($0); $0.keyStore = keys })
  try settings(local, "engine", "키가 없어")
  _ = local.r.saveCloudKey(fakeKey)
  try settings(local, "saving", "저장하고 있습니다")
  try settings(local, "save-failed", "저장하지 못했습니다")
  local.r.message = ""
  reading = .failed
  local.r.reconnectCloud()
  try settings(local, "unread", "읽지 못해")

  let list = "SayMore, SwiftUI, 파이썬\nQwen3-ASR\n도서관\n"
  local.r.last = "오늘 회의에서는 SwiftUI 컴포넌트와 음성 인식 결과를 검토했습니다."
  try words(local, "", list)
  try words(local, "-10200", (1...10_200).map { "단어 \($0)" }.joined(separator: "\n"))
  try words(local, "-empty", "")
  local.r.message = DictionaryEditor.cannotMove
  try words(local, "-cannot-move", "SwiftUI\n세이모어, Yahoo!, 도서관\n")
  for seconds in [65.0, 2] {
    local.begin()
    local.feed(sound(seconds))
    local.r.deviceChanged()
  }
  local.wait(2)  // 긴 녹음을 멈춘 직후에 캡처하면 혼자 실행해도 -3811로 자주 실패한다
  precondition(local.r.canRetry && local.r.message.contains("녹음은 남아 있습니다"))
  try words(local, "-retry", list)
  try shot(local.r, "words-retry-confirm", pressing: "버리기")
  local.r.discardFailed()
  try words(local, "-retry-discarded", list)
  local.close()
}

// Drive the actual AppKit scroll view without moving the user's pointer.
@MainActor func testMeetingScroll() {
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 380, height: 120), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let line = "회의록 문장입니다.\n"
  var text = String(repeating: line, count: 24)
  let host = NSHostingView(rootView: MeetingTranscript(text: text, partial: "", preview: true))
  host.sizingOptions = []
  window.contentView = host
  func layout() {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.12))
  }
  func findScroll(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    for child in view.subviews {
      if let scroll = findScroll(child) { return scroll }
    }
    return nil
  }
  layout()
  guard let scroll = findScroll(host), let document = scroll.documentView else {
    fatalError("Missing transcript scroll view")
  }
  func gap() -> CGFloat { document.bounds.height - scroll.documentVisibleRect.maxY }
  func move(_ y: CGFloat) {
    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
    scroll.reflectScrolledClipView(scroll.contentView)
    layout()
  }
  precondition(document.bounds.height > 240 && gap() < 3, "initial gap \(gap())")
  move(50)
  let offset = scroll.documentVisibleRect.minY
  precondition(gap() > 100)
  host.rootView = MeetingTranscript(text: text, partial: line, preview: true)
  layout()
  text += line + line
  host.rootView = MeetingTranscript(text: text, partial: "", preview: true)
  layout()
  precondition(abs(scroll.documentVisibleRect.minY - offset) < 2, "reader position lost")
  move(document.bounds.height)
  host.rootView = MeetingTranscript(text: text, partial: line + line, preview: true)
  layout()
  precondition(gap() < 3, "following failed")
  print("initial scroll, reading position and resume passed")
}
