import AVFoundation
import AppKit
import SwiftUI

enum MainTab: Int, CaseIterable {
  case home, context, settings
  var title: String {
    switch self {
    case .home: return "홈"
    case .context: return "맥락·사전"
    case .settings: return "설정"
    }
  }
  var icon: String {
    switch self {
    case .home: return "house"
    case .context: return "books.vertical"
    case .settings: return "gearshape"
    }
  }
}

enum Editor: String, CaseIterable {
  case meeting = "이번 회의", defaults = "기본 맥락", dictionary = "사전"
}

enum Phase { case idle, permission, short, meeting, pausing, paused, finishing }
private struct Destination {
  let pid: pid_t
  let focus: AXUIElement?
  static func focused() -> AXUIElement? {
    var element: CFTypeRef?
    guard AXIsProcessTrusted(),
      AXUIElementCopyAttributeValue(
        AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &element)
        == .success, let element, CFGetTypeID(element) == AXUIElementGetTypeID()
    else { return nil }
    return (element as! AXUIElement)
  }
  init() {
    pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    focus = Self.focused()
  }
  func paste(_ string: String) -> Bool {
    guard pid > 0, pid != getpid(),
      pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
      AXIsProcessTrusted(), let focus, let current = Self.focused(), CFEqual(focus, current),
      let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
    else { return false }
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.setString(string, forType: .string) else { return false }
    down.flags = .maskCommand
    up.flags = .maskCommand
    down.postToPid(pid)
    up.postToPid(pid)
    return true
  }
}

// All recorder transitions, including workspace notifications, run on main.
final class Recorder: ObservableObject {
  let library: Library
  @Published var prefs: Preferences {
    didSet {
      if oldValue.diagnosticsEnabled && !prefs.diagnosticsEnabled {
        mic?.detachDiagnostics()
        closeLog(nil)
        clearLogs()
      }
      savePreferences()
      if prefs.previewEnabled != oldValue.previewEnabled { resetPreview() }
      if prefs.always != oldValue.always || prefs.minutes != oldValue.minutes { scheduleIdle() }
    }
  }
  @Published var phase = Phase.idle
  @Published var hover = false
  @Published var draft = ""
  @Published var tab = MainTab.home
  @Published var editor = Editor.meeting
  var didSave: (() -> Void)?
  var showMeetingContext: (() -> Void)?
  @Published var expanded = false {
    didSet { if expanded != oldValue { resetPreview() } }
  }
  @Published var handsFree = false
  var meter = Meter()
  @Published var seconds = 0
  @Published var message = ""
  @Published var notice: RecordingNotice?
  private(set) var lastIssue: RecordingNotice?
  @Published var soundError = ""
  @Published var shortcutArmed = false
  @Published private(set) var microphoneAccess = PermissionState.needed
  @Published private(set) var listening = false
  var micBlocked: Bool { microphoneAccess == .denied }
  var canMonitor: Bool { listening || !pasteBlocked }
  @Published private(set) var pasteBlocked = false
  var showDetails: ((MainTab) -> Void)?
  private var noticeTimer: Timer?
  @Published var transcript = ""
  @Published private(set) var partial = ""
  private var previewSince = 0.0
  private var liveStart = 0
  private var previewActive: Bool { phase == .meeting && expanded && prefs.previewEnabled }
  private func resetPreview() {
    previewSince = ProcessInfo.processInfo.systemUptime
    partial = ""
  }
  @Published var last = ""
  @Published var location: URL?
  @Published var progress: Double?
  @Published var status = "준비 중…"
  @Published var recovery = [URL]()
  private(set) var bridge: Bridge?
  private var generation = UUID()
  private var timer: Timer?
  private(set) var mic: Microphone?
  // Test recordings enter through the same tap receiver without opening an input device.
  var simulatedFormat: AVAudioFormat?
  private var diagnostics: DictationLog?
  private func closeLog(_ trace: RecognitionTrace?) {
    defer { diagnostics = nil }
    do { try diagnostics?.close(trace) }
    catch { message = "진단 기록 처리 실패 · " + error.localizedDescription }
  }
  private func clearLogs() {
    do { try library.clearDiagnostics() }
    catch { message = "진단 기록 삭제 실패 · " + error.localizedDescription }
  }
  private var journal: Journal?
  private var replay: FileHandle?
  private var base = 0, sent = 0
  private var finishPending = false
  private var destination: Destination?
  private var shortText = ""
  private var lastBuffer = Date()
  private var installed = false, loaded = false
  @Published private(set) var suspended = false
  private var sleepReasons = Set<String>()
  private var watchdog: Timer?
  private var permissionID = UUID()
  private var released = false
  private var pressed: Double?
  private lazy var sounds = Sounds { [weak self] in
    self?.soundError = "효과음 재생 실패 · 사운드 출력 장치를 확인하세요."
  }
  func refreshAccess() {
    guard !simulation else { return }
    updateAccess(
      AVCaptureDevice.authorizationStatus(for: .audio), trusted: AXIsProcessTrusted(),
      listening: CGPreflightListenEventAccess())
  }
  func updateAccess(_ auth: AVAuthorizationStatus, trusted: Bool, listening: Bool = false) {
    let mic = PermissionState.microphone(auth)
    if microphoneAccess != mic { microphoneAccess = mic }
    if pasteBlocked != !trusted { pasteBlocked = !trusted }
    if self.listening != listening { self.listening = listening }
    if (mic == .allowed && lastIssue == .microphone) || (trusted && lastIssue == .paste) {
      lastIssue = nil
      notice = nil
      message = ""
    }
  }

  func notify(_ issue: RecordingNotice, _ detail: String) {
    message = detail
    lastIssue = issue
    notice = issue
    if isLong && issue == .microphone { expanded = true }
    noticeTimer?.invalidate()
    noticeTimer = Timer.scheduledTimer(withTimeInterval: 9, repeats: false) { [weak self] _ in
      self?.notice = nil
    }
  }

  func startDictation() {
    guard phase == .idle, !suspended else { return }
    request(false)
    handsFree = phase == .short || phase == .permission
  }

  func deliver(_ text: String, trusted: Bool, paste: () -> Bool) {
    last = text
    if !trusted {
      notify(.paste, "전사 완료 · 자동 입력에는 손쉬운 사용 권한이 필요합니다. 맥락·사전 → 사전에서 복사하세요.")
    } else if !paste() {
      notify(.focus, "입력 위치를 확인할 수 없습니다. 맥락·사전 → 사전에서 복사하세요.")
    }
  }

  let simulation: Bool
  private let checkChimes: Bool
  var completedChimes: Int { sounds.completed }
  var idleOverride: TimeInterval?
  var isLong: Bool { journal != nil }
  var recording: Bool { phase == .short || phase == .meeting }

  init(_ library: Library, simulation: Bool = false, checkChimes: Bool = false) {
    self.library = library
    self.simulation = simulation
    self.checkChimes = checkChimes
    var loadedPrefs =
      (try? JSONDecoder().decode(Preferences.self, from: Data(contentsOf: library.config)))
      ?? Preferences()
    let migrated = loadedPrefs.migratePreviewDefault()
    prefs = loadedPrefs
    if migrated { savePreferences() }
    if !simulation && !prefs.diagnosticsEnabled { clearLogs() }
  }

  private func savePreferences() {
    do { try JSONEncoder().encode(prefs).write(to: library.config, options: .atomic) } catch {
      message = "설정 저장 실패 · " + error.localizedDescription
    }
  }

  func launch() {
    refreshAccess()
    do {
      try library.prepare()
      recovery = library.unfinished()
    } catch { message = "문서 폴더 권한 확인 · " + error.localizedDescription }
    let clock = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(clock, forMode: .common)
    watchdog = clock
    prepare()
  }
  func prepare() {
    guard !suspended else { return }
    do {
      try boot()
      if prefs.always { bridge?.send("load") }
    } catch { fail(error.localizedDescription) }
  }
  private func boot() throws {
    guard bridge == nil else { return }
    let token = UUID()
    generation = token
    let worker = Bridge { [weak self] event in
      DispatchQueue.main.async {
        guard let self, self.generation == token else { return }
        self.receive(event)
      }
    }
    status = "모델 확인 중…"
    try worker.boot(library.support)
    bridge = worker
  }
  private func unload(graceful: Bool = false) {
    timer?.invalidate()
    generation = UUID()
    bridge?.shutdown(graceful: graceful)
    bridge = nil
    loaded = false
    progress = nil
    status = "쓸 때 로드"
  }
  private func scheduleIdle() {
    timer?.invalidate()
    guard !suspended, phase == .idle || phase == .paused else { return }
    if prefs.always {
      if !loaded { prepare() }
      return
    }
    guard bridge != nil else { return }
    timer = Timer.scheduledTimer(
      withTimeInterval: idleOverride ?? Double(max(1, prefs.minutes)) * 60, repeats: false
    ) { [weak self] _ in
      self?.unload(graceful: true)
    }
  }
  private func receive(_ event: Event) {
    if let error = event.error {
      fail(error)
      return
    }
    if let f = event.progress {
      progress = f
      status = "모델 다운로드 및 확인"
    }
    if let s = event.status { status = s }
    if event.installed == true {
      installed = true
      progress = nil
      status = "쓸 때 로드"
      if (phase == .idle || phase == .paused) && !prefs.always && replay == nil {
        unload(graceful: true)
        return
      }
    }
    if let ready = event.ready {
      guard ready else {
        fail("엔진이 종료됐습니다. 설치와 연결을 확인하세요.")
        return
      }
      loaded = true
      status = "모델 로드됨"
      scheduleIdle()
    }
    if let draft = event.partial, previewActive,
      draft.isEmpty || (event.liveAt ?? 0) >= previewSince
    {
      partial = draft
    }
    do {
      if let text = event.text {
        if let journal, let frames = event.frames {
          partial = ""
          try journal.commit(text, through: base + frames)
          transcript = journal.state.text
        } else {
          shortText += (shortText.isEmpty ? "" : " ") + text
        }
      }
      if event.done == true {
        closeLog(event.trace)
        replay = nil
        if let journal { try journal.commit("", through: sent / 2) }
        if phase == .pausing {
          phase = .paused
          try journal?.checkpoint()
        } else if phase == .finishing {
          let savedMeeting = isLong
          if let journal {
            try journal.finish()
            location = journal.folder
            message =
              transcript.isEmpty
              ? "녹음을 저장했습니다. 인식한 말이 없습니다."
              : "녹음과 전사록을 저장했습니다."
            self.journal = nil
            draft = ""
            recovery = library.unfinished()
          } else if !shortText.isEmpty {
            if simulation {
              last = shortText
            } else {
              refreshAccess()
              deliver(shortText, trusted: !pasteBlocked) { destination?.paste(shortText) == true }
            }
          } else {
            notify(.empty, "인식한 말이 없습니다. 마이크 입력과 음량을 확인하세요.")
          }
          destination = nil
          phase = .idle
          if savedMeeting { didSave?() }
        }
        scheduleIdle()
      }
    } catch { fail(error.localizedDescription) }
  }

  static let holdInterval: TimeInterval = 0.6
  func key(_ down: Bool) {
    let now = ProcessInfo.processInfo.systemUptime
    if down {
      guard pressed == nil else { return }
      if phase == .short && handsFree {
        stop()
        return
      }
      guard phase == .idle else { return }
      pressed = now
      request(false)
    } else if let start = pressed {
      pressed = nil
      if now - start < Self.holdInterval {
        handsFree = true
      } else {
        endHold()
      }
    }
  }
  func endHold() {
    if phase == .short { stop() } else if phase == .permission { released = true }
  }
  func request(_ meeting: Bool) {
    guard !suspended, phase == .idle || (meeting && phase == .paused) else { return }
    timer?.invalidate()
    released = false
    handsFree = false
    lastIssue = nil
    notice = nil
    message = ""
    soundError = ""
    refreshAccess()
    if micBlocked {
      notify(.microphone, "마이크 접근이 차단돼 녹음을 시작하지 못했습니다.")
      scheduleIdle()
      return
    }
    if !meeting && !simulation { destination = Destination() }
    phase = .permission
    let token = UUID()
    permissionID = token
    if simulation || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      begin(meeting)
      return
    }
    AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.permissionID == token, self.phase == .permission else { return }
        self.refreshAccess()
        if !granted || self.released {
          self.phase = self.isLong ? .paused : .idle
          if granted {
            self.message = "다시 눌러 시작하세요."
          } else {
            self.notify(.microphone, "마이크 접근이 차단돼 녹음을 시작하지 못했습니다.")
          }
          self.scheduleIdle()
        } else {
          self.begin(meeting)
        }
      }
    }
  }
  private func begin(_ meeting: Bool) {
    do {
      if !simulation || simulatedFormat != nil {
        let capture = Microphone()
        if !meeting && prefs.diagnosticsEnabled {
          do { diagnostics = try DictationLog(library) }
          catch { message = "진단 기록 준비 실패 · " + error.localizedDescription }
        }
        if simulation, let format = simulatedFormat {
          try capture.configure(format, diagnostics: diagnostics)
        } else {
          try capture.start(diagnostics: diagnostics) { [weak self, weak capture] in
            guard let self, let capture, self.mic === capture else { return }
            self.deviceChanged()
          }
        }
        mic = capture
      }
      lastBuffer = Date()
      try boot()
      bridge?.send("load")
      var parts = [String]()
      if journal == nil {
        try library.prepare()
        parts = try library.parts(prefs, meeting: meeting)
        if meeting {
          let formatter = DateFormatter()
          formatter.dateFormat = "yyyy-MM-dd HH-mm-ss-SSS"
          let folder = library.meetings.appending(path: formatter.string(from: Date()))
          journal = try Journal(folder: folder, new: .init(parts: parts, rules: prefs.rules))
          try journal?.apply(PastedContext(text: draft))
          expanded = true
          transcript = ""
          seconds = 0
          location = folder
        }
      }
      phase = meeting ? .meeting : .short
      shortText = ""
      try stream(parts)
      playChime(true)
    } catch { fail(error.localizedDescription) }
  }
  private func stream(_ parts: [String]) throws {
    finishPending = false
    if let journal {
      liveStart = journal.bytes
      base = journal.state.frames
      sent = base * 2
      replay = try FileHandle(forReadingFrom: journal.wav)
      try replay?.seek(toOffset: UInt64(44 + sent))
    }
    let extra = journal?.state.changes.last(where: { $0.frame <= base })?.text ?? ""
    let input = journal.map { [extra] + $0.state.parts } ?? parts
    bridge?.send(
      "start", ["meeting": isLong, "parts": input, "rules": journal?.state.rules ?? prefs.rules,
                "diagnostics": diagnostics != nil])
    if let journal {
      for change in journal.state.changes where change.frame > base {
        bridge?.send(
          "context", ["at": change.frame - base, "parts": [change.text] + journal.state.parts])
      }
    }
  }
  func updateContext() {
    guard let journal, phase == .meeting || phase == .paused else { return }
    do {
      try journal.apply(PastedContext(text: draft))
      if phase == .meeting {
        bridge?.send(
          "context",
          ["at": journal.bytes / 2 - base, "parts": [journal.state.extra] + journal.state.parts])
      }
      message = "다음 발화부터 회의 맥락을 적용합니다."
    } catch { fail(error.localizedDescription) }
  }
  func saveContext() {
    let text = PastedContext(text: draft).content()
    guard !text.isEmpty else { return }
    let name = "회의/저장 " + Date().ISO8601Format().replacingOccurrences(of: ":", with: "-") + ".md"
    do {
      try Data(text.utf8).write(
        to: library.context.appending(path: name), options: .withoutOverwriting)
      message = "회의 맥락을 저장했습니다."
    } catch { message = error.localizedDescription }
  }
  func ingest(_ bytes: Data) throws {
    meter.update(bytes)
    if let journal {
      try journal.append(bytes)
      if seconds != journal.seconds { seconds = journal.seconds }
    } else {
      bridge?.send("audio", ["pcm": bytes.base64EncodedString()])
    }
  }
  private func pump() throws {
    if let journal, let replay {
      guard loaded else { return }
      if sent < journal.bytes {
        guard let bytes = try replay.read(upToCount: min(64000, journal.bytes - sent)),
          !bytes.isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        sent += bytes.count
        var fields: [String: Any] = ["pcm": bytes.base64EncodedString()]
        if previewActive, sent == journal.bytes, sent > liveStart {
          // Both processes use macOS uptime. Never ask for previews of recovery backlog.
          fields["liveAt"] = ProcessInfo.processInfo.systemUptime
        }
        bridge?.send("audio", fields)
      }
      if sent < journal.bytes { return }
    }
    if finishPending {
      finishPending = false
      bridge?.send("finish")
    }
  }
  private func tick() {
    do {
      if let mic {
        let (bytes, failed) = mic.drain()
        if !bytes.isEmpty {
          try ingest(bytes)
          lastBuffer = Date()
        }
        if failed || Date().timeIntervalSince(lastBuffer) > 3 {
          deviceChanged()
          return
        }
      }
      if replay != nil { try pump() }
    } catch { fail(error.localizedDescription) }
  }
  private func closeMic() throws {
    partial = ""
    if let mic {
      self.mic = nil
      if simulation { mic.flushConverter() } else { mic.stop() }
      let (bytes, failed) = mic.drain()
      if failed { throw CocoaError(.fileReadCorruptFile) }
      if !bytes.isEmpty { try ingest(bytes) }
    }
    meter = Meter()
    try journal?.checkpoint()
  }
  private func playChime(_ rising: Bool) {
    if prefs.sounds && (!simulation || (checkChimes && !isLong)) { sounds.play(rising) }
  }

  func stop(pause: Bool = false) {
    guard recording || (phase == .paused && !pause && !suspended) else { return }
    timer?.invalidate()
    do {
      if phase == .paused {
        try boot()
        try stream([])
      } else {
        try closeMic()
        playChime(false)
      }
      phase = pause && isLong ? .pausing : .finishing
      finishPending = true
      try pump()
    } catch { fail(error.localizedDescription) }
  }
  func cancel() {
    guard !isLong else { return }
    if phase == .short { playChime(false) }
    interrupt()
    scheduleIdle()
  }
  func recover(_ folder: URL) {
    guard phase == .idle else { return }
    do {
      let file = try Journal(folder: folder)
      journal = file
      location = folder
      draft = file.state.extra
      seconds = file.seconds
      transcript = file.state.text
      phase = .paused
      expanded = true
      message = "미완 녹음을 열었습니다. 이어서 또는 종료를 선택하세요."
    } catch { message = "복구 실패 · " + error.localizedDescription }
  }
  private func interrupt() {
    permissionID = UUID()
    pressed = nil
    destination = nil
    shortText = ""
    do { try closeMic() } catch { message = "저장 실패 · " + error.localizedDescription }
    closeLog(nil)
    unload(graceful: loaded && (phase == .idle || phase == .paused))
    replay = nil
    finishPending = false
    phase = isLong ? .paused : .idle
    expanded = isLong
  }
  private func fail(_ error: String) {
    notify(.failure, error)
    interrupt()
    status = "다시 준비 필요"
  }
  func deviceChanged() {
    notify(.failure, "마이크가 변경되거나 끊겨 안전하게 정지했습니다.")
    interrupt()
    scheduleIdle()
  }
  func sleep(_ reason: String) {
    sleepReasons.insert(reason)
    suspended = true
    interrupt()
  }
  func wake(_ reason: String) {
    sleepReasons.remove(reason)
    guard sleepReasons.isEmpty else { return }
    suspended = false
    if prefs.always || !installed { prepare() }
  }
}
