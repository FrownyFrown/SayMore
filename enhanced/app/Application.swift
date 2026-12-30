import AVFoundation
import AppKit
import Combine
import SwiftUI

final class PowerEvents {
  private var subscriptions = Set<AnyCancellable>()
  init(
    _ r: Recorder, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
    distributed: NotificationCenter = DistributedNotificationCenter.default()
  ) {
    func bind(
      _ center: NotificationCenter, _ off: Notification.Name, _ on: Notification.Name?,
      _ key: String
    ) {
      center.publisher(for: off).sink { [weak r] _ in r?.sleep(key) }.store(in: &subscriptions)
      if let on {
        center.publisher(for: on).sink { [weak r] _ in r?.wake(key) }.store(in: &subscriptions)
      }
    }
    bind(workspace, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, "sleep")
    bind(
      workspace, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
      "screen")
    bind(
      workspace, NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.sessionDidBecomeActiveNotification, "session")
    bind(workspace, NSWorkspace.willPowerOffNotification, nil, "power")
    bind(
      distributed, .init("com.apple.screenIsLocked"), .init("com.apple.screenIsUnlocked"), "lock")
  }
}

final class Delegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
  private var r: Recorder!
  private var keys: ShortcutController!
  private var power: PowerEvents?
  private var settings: NSWindow?
  private var item: NSStatusItem!
  private var panel: NSPanel!
  private var tracking: Timer?
  private var accessTimer: Timer?
  private var subscriptions = Set<AnyCancellable>()
  private var hoverStart: Date?

  func applicationDidFinishLaunching(_ notification: Notification) {
    signal(SIGPIPE, SIG_IGN)
    if CommandLine.arguments.contains("--smoke") {
      let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      r = Recorder(Library(support: root, docs: root), simulation: true)
      setupViews()
      panel.contentView?.layoutSubtreeIfNeeded()
      settings?.contentView?.layoutSubtreeIfNeeded()
      print("smoke: AppKit + SwiftUI ready, no visible windows")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
      return
    }
    do {
      guard let id = Bundle.main.bundleIdentifier else { throw CocoaError(.fileReadCorruptFile) }
      try Upgrade.run(support: Library.live.support, bundleID: id)
    } catch let failure as Upgrade.PasswordFailure {
      let alert = NSAlert(error: failure.cause)
      alert.messageText = "다음 실행 때 키체인 항목을 다시 옮깁니다"
      alert.runModal()
    } catch {
      let alert = NSAlert(error: error)
      alert.messageText = "기존 앱 데이터를 옮기지 못했습니다"
      alert.informativeText = error.localizedDescription + "\n이전 앱을 종료하고 다시 실행하세요."
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    r = Recorder(.live)
    power = PowerEvents(r)
    setupViews()
    r.showMeetingContext = { [weak self] in
      self?.r.expanded = false
      self?.r.editor = .meeting
      self?.show(.context)
    }
    r.showDetails = { [weak self] tab in self?.show(tab) }
    r.didSave = { [weak self] in self?.show(.home) }
    r.$suspended.dropFirst().sink { [weak self] asleep in
      if asleep { self?.panel.orderOut(nil) } else { self?.panel.orderFrontRegardless() }
    }.store(in: &subscriptions)
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = NSImage(
      systemSymbolName: "waveform", accessibilityDescription: "SayMore Enhanced")
    let menu = NSMenu()
    func command(_ label: String, _ action: Selector, key: String = "") {
      let entry = menu.addItem(withTitle: label, action: action, keyEquivalent: key)
      entry.target = self
    }
    menu.delegate = self
    command("받아쓰기 시작", #selector(dictate))
    command("받아쓰기 취소", #selector(cancel))
    command("회의 시작", #selector(meeting))
    menu.addItem(.separator())
    command("창 열기…", #selector(openSettings), key: ",")
    command("SayMore Enhanced 종료", #selector(quit), key: "q")
    item.menu = menu
    r.$progress.sink { [weak self] p in
      self?.item.button?.title = p.map { " \(Int($0 * 100))%" } ?? ""
    }.store(in: &subscriptions)
    r.$phase.dropFirst().sink { [weak self] phase in
      guard let self else { return }
      if phase == .meeting { settings?.orderOut(nil) }
    }.store(in: &subscriptions)
    keys.$warning.combineLatest(keys.$windowWarning, r.$message).sink { [weak self] dictation, window, message in
      let warning = dictation ?? window
      guard let button = self?.item.button else { return }
      button.image = NSImage(
        systemSymbolName: warning == nil ? "waveform" : "exclamationmark.triangle.fill",
        accessibilityDescription: warning ?? "SayMore Enhanced")
      button.toolTip = warning ?? (message.isEmpty ? "SayMore Enhanced" : message)
    }.store(in: &subscriptions)
    let first = !FileManager.default.fileExists(atPath: r.library.config.path)
    r.launch()
    keys.start()
    if r.message.isEmpty {
      if r.micBlocked {
        r.notify(.microphone, "마이크 접근이 차단되어 녹음할 수 없습니다.")
      } else if keys.needsAccess {
        r.notify(.shortcut, "")
      }
    }
    NSLog(
      "SayMore access: microphoneStatus=%d listen=%d shortcutUnavailable=%d pasteBlocked=%d",
      AVCaptureDevice.authorizationStatus(for: .audio).rawValue, r.listening, keys.warning != nil, r.pasteBlocked)
    if !CommandLine.arguments.contains("--background"),
      first || r.micBlocked || r.pasteBlocked || keys.warning != nil || keys.windowWarning != nil || !r.recovery.isEmpty
        || !r.message.isEmpty
    {
      show(.home)
    }
    if first { r.prefs = Preferences() }
    place()
    panel.orderFrontRegardless()
    let clock = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.place() }
    }
    // The menu bar app may stay inactive after System Settings closes.
    accessTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      self?.refreshAccess()
    }
    tracking = clock
    RunLoop.main.add(clock, forMode: .common)
  }

  private func setupViews() {
    panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 750, height: 500),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.level = .screenSaver
    panel.collectionBehavior = [
      .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
    ]
    panel.contentView = NSHostingView(rootView: Pill(r: r))
    keys = ShortcutController(r)
    settings = SettingsWindow(r, keys: keys)
    keys.toggleWindow = { [weak self] in
      guard let self, let window = self.settings else { return }
      if NSApp.isActive && window.isKeyWindow && window.isVisible {
        window.performClose(nil)
      } else {
        if window.isMiniaturized { window.deminiaturize(nil) }
        self.show(self.r.tab)
      }
    }
    let menu = NSMenu()
    let edit = NSMenu(title: "편집")
    menu.addItem(withTitle: "SayMore Enhanced", action: nil, keyEquivalent: "").submenu = NSMenu(
      title: "SayMore Enhanced")
    menu.addItem(withTitle: "편집", action: nil, keyEquivalent: "").submenu = edit
    for (label, action, key) in [
      ("실행 취소", "undo:", "z"), ("잘라내기", "cut:", "x"), ("복사", "copy:", "c"), ("붙여넣기", "paste:", "v"),
      ("전체 선택", "selectAll:", "a"),
    ] {
      edit.addItem(withTitle: label, action: NSSelectorFromString(action), keyEquivalent: key)
    }
    NSApp.mainMenu = menu
  }

  private func place() {
    let mouse = NSEvent.mouseLocation
    guard
      let frame = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?
        .visibleFrame
    else { return }
    let origin = NSPoint(x: floor(frame.midX - 375), y: frame.minY)
    if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    let size = Pill(r: r).size
    let over = NSRect(
      x: frame.midX - size.width / 2, y: frame.minY + 8, width: size.width, height: size.height
    ).contains(mouse)
    if over && r.phase == .idle && r.notice == nil {
      if hoverStart == nil { hoverStart = Date() }
      if let start = hoverStart, Date().timeIntervalSince(start) >= 0.25 && !r.hover {
        r.hover = true
      }
    } else {
      hoverStart = nil
      if r.hover { r.hover = false }
    }
    panel.ignoresMouseEvents =
      !(over && (r.isLong || r.hover || r.notice != nil || (r.phase == .short && r.handsFree)))
  }
  private func refreshAccess() {
    r.refreshAccess()
    keys.refreshBinding()
    if r.notice == .shortcut && !keys.needsAccess { r.notice = nil }
  }
  func applicationDidBecomeActive(_ notification: Notification) {
    if keys != nil { refreshAccess() }
  }
  func validateMenuItem(_ entry: NSMenuItem) -> Bool {
    switch entry.action {
    case #selector(dictate): return r.phase == .short || (r.phase == .idle && !r.micBlocked)
    case #selector(meeting): return r.isLong || (r.phase == .idle && !r.micBlocked)
    default: return true
    }
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    refreshAccess()
    for entry in menu.items {
      switch entry.action {
      case #selector(dictate):
        entry.title =
          r.phase == .short
          ? "받아쓰기 완료"
          : r.phase == .finishing && !r.isLong
            ? "받아쓰기 인식 중…" : "받아쓰기 시작"
      case #selector(cancel): entry.isHidden = r.phase != .short
      case #selector(meeting):
        entry.title = r.isLong ? (r.phase == .paused ? "회의 이어서" : "회의 패널 보기") : "회의 시작"
      default: break
      }
    }
  }
  @objc func dictate() {
    if r.phase == .short { r.stop() } else { r.startDictation() }
  }
  private func show(_ tab: MainTab) {
    r.tab = tab
    settings?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func openSettings() { show(.home) }
  @objc func meeting() {
    if r.phase == .idle || r.phase == .paused {
      r.request(true)
    } else if r.isLong {
      r.expanded = true
    }
  }
  @objc func cancel() { if r.phase == .short || r.phase == .finishing { r.cancel() } }
  @objc func quit() { NSApp.terminate(nil) }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    openSettings()
    return true
  }
  func applicationWillTerminate(_ notification: Notification) { r?.sleep("quit") }
}

#if !TESTS
  @main
  struct SayMoreEnhanced {
    @MainActor static func main() {
      let app = NSApplication.shared
      if CommandLine.arguments.dropFirst().first == "--check-audio" {
        signal(SIGPIPE, SIG_IGN)
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        do { try checkAudio(CommandLine.arguments) } catch {
          NSLog("Audio check failed: %@", error.localizedDescription)
          exit(1)
        }
        return
      }
      let delegate = Delegate()
      app.setActivationPolicy(.accessory)
      app.delegate = delegate
      withExtendedLifetime(delegate) { app.run() }
    }
  }
#endif
