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
  let bundleID: String?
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
    let app = NSWorkspace.shared.frontmostApplication
    pid = app?.processIdentifier ?? -1
    bundleID = app?.bundleIdentifier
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
      if prefs.engine != oldValue.engine {
        announcedCloudReason = nil
        updateCloudStatus()
        if !prefs.useCloud { stopCloud() }
      }
      if prefs.polish != oldValue.polish { updatePolishStatus() }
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
  @Published private(set) var lastRaw = ""
  @Published private(set) var lastPolished = false
  @Published private(set) var polishing = false
  @Published var location: URL?
  @Published var progress: Double?
  @Published var status = "준비 중…"
  @Published var recovery = [URL]()
  private(set) var bridge: Bridge?
  private var generation = UUID()
  private var timer: Timer?
  private(set) var mic: Microphone?
  var micSeam = MicSeam()
  // Test recordings enter through the same tap receiver without opening an input device.
  var simulatedFormat: AVAudioFormat?
  // 시험은 실제 주소 대신 이 값만 쓴다. 없으면 로컬로 동작한다.
  var simulatedCloud: (key: String, endpoint: URL)? {
    didSet {
      cloudKey = simulatedCloud?.key
      updateCloudStatus()
    }
  }
  var keyStore: KeyStore?  // simulation에서는 nil이고, 키체인 경로의 시험만 대체품을 넣는다
  @Published private(set) var cloudStatus = ""
  @Published private(set) var hasCloudKey = false
  @Published private(set) var canRetry = false
  private var cloud: Cloud?
  private var cloudKey: String?
  private let keyQueue = DispatchQueue(label: "SayMoreEnhanced.keychain", qos: .userInitiated)
  private var keyRequest: UUID?  // 끝나지 않은 키체인 작업
  private var keyNote: String?  // 키체인 작업의 진행이나 실패. 있으면 cloudStatus에 먼저 적는다
  private var keyLeft = false  // 쓸 수는 없지만 키체인에 키가 남아 있음
  private var cloudVerified = false  // 지금 키로 결과를 받은 적이 있음
  private var termsRejected = false
  static var quotaPause: TimeInterval = 3600
  private var cloudPause: (reason: CloudFailure, until: Date)?
  var simulatedPolish: (key: String, endpoint: URL)? {
    didSet {
      polishKey = simulatedPolish?.key
      updatePolishStatus()
    }
  }
  var polishKeyStore: KeyStore?
  @Published private(set) var polishStatus = ""
  @Published private(set) var hasPolishKey = false
  private var polisher: Polisher?
  private var polishKey: String?
  private var polishRequest: UUID?
  private var polishKeyNote: String?
  private var polishKeyLeft = false
  private var polishVerified = false
  private var polishPause: (reason: PolishFailure, until: Date)?
  private var polishGeneration = UUID()
  private var fallback: String?  // 이번 받아쓰기를 로컬로 넘긴 이유. empty는 빈 결과, user는 사용자의 선택
  private var cloudError: String?
  private var announcedCloudReason: String?
  // 받아쓰기 녹음 전체. 결과가 나오거나 취소할 때까지 메모리에만 둔다.
  private var take = Data()
  private var takeParts = [String]()
  // 인식하지 못한 녹음. 앞에서부터 다시 인식한다. 실패하면 뒤로 가므로 오래된 순서는 at으로 찾는다.
  private var failedTakes = [(at: Date, sound: Data)]() {
    didSet { canRetry = !failedTakes.isEmpty }
  }
  private var oldestTake: Int? {
    failedTakes.indices.min { failedTakes[$0].at < failedTakes[$1].at }
  }
  var oldestFailed: (at: Date, seconds: Int)? {
    oldestTake.map { (failedTakes[$0].at, failedTakes[$0].sound.count / 32_000) }
  }
  static var keepLimit = 115_200_000  // 합계 60분. 방금 끝난 녹음은 넘더라도 남긴다
  static let keepMinimum = 9_600  // 0.3초. 이보다 짧으면 실패해도 남기지 않는다
  private var retrying = false
  private var lastIsRetry = false  // last가 다시 인식한 결과이면 다음 결과를 이어 붙인다
  // 받아쓰기의 로컬 인식 제한 시간. 모델을 처음 읽는 시간을 넉넉히 잡고 녹음 길이만큼 더한다.
  static var localLimit: TimeInterval = 180
  private var localDeadline: Double?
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
  var simulatedDestinationBundleID: String?
  private static let terminalBundleIDs: Set<String> = [
    "com.apple.terminal",
    "com.googlecode.iterm2",
    "com.mitchellh.ghostty",
    "org.alacritty",
    "net.kovidgoyal.kitty",
    "com.github.wez.wezterm",
    "dev.warp.warp-stable",
    "co.zeit.hyper",
    "org.tabby",
    "com.panic.prompt",
    "com.termius-dmg.mac",
  ]
  static func isTerminalApp(_ bundleID: String?) -> Bool {
    guard let id = bundleID?.lowercased() else { return false }
    return terminalBundleIDs.contains(id)
  }
  private var shortText = ""
  private var lastBuffer = Date()
  private var installed = false, loaded = false
  @Published private(set) var suspended = false
  private var sleepReasons = Set<String>()
  private var sleepMessage: String?
  private var watchdog: Timer?
  private var permissionID = UUID()
  private var released = false
  private var pressed: Double?
  private lazy var sounds = Sounds { [weak self] in
    self?.soundError = "효과음 재생 실패 · 사운드 출력 장치를 확인하세요."
  }
  func refreshAccess() {
    updateCloudStatus()
    updatePolishStatus()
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

  // MARK: ElevenLabs

  private var cloudAccess: (key: String, endpoint: URL)? {
    guard let cloudKey, let endpoint = simulation ? simulatedCloud?.endpoint : Cloud.official
    else { return nil }
    return (cloudKey, endpoint)
  }
  private var cloudPaused: Bool { cloudPause.map { $0.until > Date() } ?? false }

  private func updateCloudStatus() {
    let hasKey = cloudKey != nil || keyLeft
    if hasCloudKey != hasKey { hasCloudKey = hasKey }
    var status: String
    if let keyNote {
      status = keyNote
    } else if !prefs.useCloud {
      status = "로컬로 인식합니다." + (cloudKey == nil ? "" : " API 키는 저장되어 있습니다.")
    } else if cloudKey == nil {
      status = keyLeft
        ? "저장된 API 키를 읽지 못해 로컬로 인식합니다. ‘다시 연결’을 누르세요."
        : "API 키가 없어 로컬로 인식합니다."
    } else if cloudPaused, case .blocked(let guide) = cloudPause?.reason {
      status = guide + " 지금은 로컬로 인식합니다."
    } else if cloudPaused {
      status = "ElevenLabs 사용 한도를 모두 써서 로컬로 인식합니다."
    } else {
      status = cloudVerified ? "사용 가능" : "저장됨"
      if fallback == "temporary" {
        status += " · 지난 받아쓰기는 연결 문제로 로컬에서 인식했습니다."
      } else if !cloudVerified {
        status += ", 첫 받아쓰기 때 확인"
      } else if termsRejected {
        status += " · 단어 목록이 거절되어 적용되지 않았습니다."
      }
    }
    if cloudStatus != status { cloudStatus = status }
  }

  // 키체인은 확인 창이나 잠김 때문에 오래 걸릴 수 있어 메인 스레드에서 부르지 않는다.
  // 차례로 실행하고, 그사이 새 요청이 있었으면 앞선 결과는 버린다.
  private func useKeyStore<T>(
    _ note: String, _ work: @escaping (KeyStore) -> T, then: @escaping (T) -> Void
  ) {
    guard let keyStore else { return }
    let token = UUID()
    keyRequest = token
    keyNote = note
    updateCloudStatus()
    keyQueue.async {
      let result = work(keyStore)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.keyRequest == token else { return }
        self.keyRequest = nil
        self.keyNote = nil
        then(result)
        self.updateCloudStatus()
      }
    }
  }
  private func loadCloudKey() {
    useKeyStore("API 키를 확인하고 있습니다.", { $0.read() }) { [weak self] reading in
      guard let self else { return }
      cloudKey = nil
      keyLeft = false
      switch reading {
      case .key(let key): cloudKey = key
      case .missing: break
      case .failed: keyLeft = true
      }
    }
  }
  /// 저장을 시작하면 true. 완료와 실패는 cloudStatus에 적고, 실패는 message로도 알린다.
  func saveCloudKey(_ key: String, saved done: @escaping () -> Void = {}) -> Bool {
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty, keyStore != nil else { return false }
    message = ""
    useKeyStore("API 키를 저장하고 있습니다.", { $0.save(key) }) { [weak self] saved in
      guard let self else { return }
      if saved {
        cloudKey = key
        keyLeft = false
        cloudVerified = false
        cloudPause = nil
        announcedCloudReason = nil
        done()
      } else {
        message = "API 키를 저장하지 못했습니다. 다시 시도하세요."
        keyNote = message + (cloudKey == nil ? "" : " 이전 키를 계속 씁니다.")
      }
    }
    return true
  }
  func deleteCloudKey() {
    cloudKey = nil
    keyLeft = false
    cloudVerified = false
    cloudPause = nil
    announcedCloudReason = nil
    useKeyStore("API 키를 삭제하고 있습니다.", { $0.delete() }) { [weak self] deleted in
      guard let self, !deleted else { return }
      keyLeft = true
      message = "API 키를 삭제하지 못했습니다. ‘삭제’를 다시 누르세요."
      keyNote = message
    }
    updateCloudStatus()
    stopCloud()
  }
  func reconnectCloud() {
    cloudPause = nil
    announcedCloudReason = nil
    // 저장이나 삭제가 진행 중이면 그 결과를 기다린다.
    if keyRequest == nil {
      keyNote = nil
      if cloudKey == nil { loadCloudKey() }
    }
    updateCloudStatus()
  }

  /// key는 접속할 때 쓴 키. 그사이 키를 바꿨으면 이 결과로 새 키의 상태를 바꾸지 않는다.
  private func finishCloud(_ result: Result<String, CloudFailure>, key: String) {
    let current = key == cloudKey
    switch result {
    case .failure(.temporary):
      cloudError = cloud?.errorType
      switchToLocal("temporary")
    case .failure(.quota):
      cloudError = cloud?.errorType
      if current { cloudPause = (.quota, Date().addingTimeInterval(Self.quotaPause)) }
      switchToLocal("quota")
    case .failure(.blocked(let guide)):
      cloudError = cloud?.errorType
      if current {
        cloudPause = (.blocked(guide), .distantFuture)
        cloudVerified = false
      }
      switchToLocal("blocked")
    case .success(let raw):
      if current {
        cloudVerified = true
        termsRejected = cloud?.termsRejected == true
        if !raw.isEmpty { announcedCloudReason = nil }
      }
      guard !raw.isEmpty else {
        switchToLocal("empty")
        return
      }
      cloud = nil
      finishDictation(
        raw,
        trace: RecognitionTrace(
          vad: [], window: [], context: "", raw: raw, output: "", engine: "elevenlabs"))
      updateCloudStatus()
      scheduleIdle()
    }
  }

  /// 사용자가 로컬을 고르거나 키를 지우면 그 뒤의 소리는 보내지 않는다.
  private func stopCloud() {
    if cloud != nil { switchToLocal("user") }
  }

  /// 녹음 전체를 로컬에서 처음부터 다시 인식한다.
  private func switchToLocal(_ reason: String) {
    // 먼저 끊어야 늦게 온 ElevenLabs 결과가 로컬 결과와 함께 입력되지 않는다.
    cloud?.close()
    cloud = nil
    fallback = reason
    updateCloudStatus()
    do { try recognizeTake() } catch { fail(error.localizedDescription) }
  }

  private func recognizeTake() throws {
    try boot()
    try stream(takeParts)
    for start in stride(from: 0, to: take.count, by: 64000) {
      let bytes = take[start..<min(start + 64000, take.count)]
      bridge?.send("audio", ["pcm": bytes.base64EncodedString()])
    }
    if phase == .finishing { finishLocal() }
  }

  private func finishLocal() {
    bridge?.send("finish")
    if !isLong { extendLocal() }
  }
  private func extendLocal() {
    // 첫 설치는 진행을 알리지 않는 단계가 길어 30분을 더 준다.
    localDeadline = ProcessInfo.processInfo.systemUptime + Self.localLimit
      + Double(take.count) / 32_000 + (installed ? 0 : 1800)
  }

  /// 로컬까지 실패해 남겨 둔 녹음을 로컬에서 다시 인식한다. 결과는 입력하지 않고 복사할 수 있게 둔다.
  func retryFailed() {
    guard let next = failedTakes.first, phase == .idle, !suspended else { return }
    timer?.invalidate()
    lastIssue = nil
    notice = nil
    message = ""
    shortText = ""
    fallback = nil
    cloudError = nil
    take = next.sound
    retrying = true
    phase = .finishing
    do {
      takeParts = try library.parts(prefs, meeting: false)
      try recognizeTake()
    } catch { fail(error.localizedDescription) }
  }

  /// 가장 오래된 녹음 하나만 버린다.
  func discardFailed() {
    guard !retrying, let oldestTake else { return }
    failedTakes.remove(at: oldestTake)
    message = "녹음 1건을 버렸습니다."
      + (failedTakes.isEmpty ? "" : " 남은 녹음은 \(failedTakes.count)건입니다.")
  }

  // MARK: 문장 정돈 (Gemini)

  private var polishAccess: (key: String, endpoint: URL)? {
    guard let polishKey, let endpoint = simulation ? simulatedPolish?.endpoint : Polisher.official
    else { return nil }
    return (polishKey, endpoint)
  }
  private var polishPaused: Bool { polishPause.map { $0.until > Date() } ?? false }

  private func updatePolishStatus() {
    let hasKey = polishKey != nil || polishKeyLeft
    if hasPolishKey != hasKey { hasPolishKey = hasKey }
    var status: String
    if let polishKeyNote {
      status = polishKeyNote
    } else if !prefs.polish {
      status = "꺼져 있습니다." + (polishKey == nil ? "" : " API 키는 저장되어 있습니다.")
    } else if polishKey == nil {
      status = polishKeyLeft
        ? "저장된 API 키를 읽지 못해 원문만 입력합니다. ‘다시 연결’을 누르세요."
        : "API 키가 없어 원문만 입력합니다."
    } else if polishPaused, case .blocked(let guide) = polishPause?.reason {
      status = guide + " 지금은 원문만 입력합니다."
    } else if polishPaused, case .quotaMinute = polishPause?.reason {
      status = "Gemini 요청이 제한돼 잠시 원문만 입력합니다."
    } else if polishPaused {
      status = "Gemini 일일 사용 한도를 모두 써서 원문만 입력합니다."
    } else {
      status = polishVerified ? "사용 가능" : "저장됨, 첫 정돈 때 확인"
    }
    if polishStatus != status { polishStatus = status }
  }

  private func usePolishKeyStore<T>(
    _ note: String, _ work: @escaping (KeyStore) -> T, then: @escaping (T) -> Void
  ) {
    guard let polishKeyStore else { return }
    let token = UUID()
    polishRequest = token
    polishKeyNote = note
    updatePolishStatus()
    keyQueue.async {
      let result = work(polishKeyStore)
      DispatchQueue.main.async { [weak self] in
        guard let self, self.polishRequest == token else { return }
        self.polishRequest = nil
        self.polishKeyNote = nil
        then(result)
        self.updatePolishStatus()
      }
    }
  }

  private func loadPolishKey() {
    usePolishKeyStore("API 키를 확인하고 있습니다.", { $0.read() }) { [weak self] reading in
      guard let self else { return }
      polishKey = nil
      polishKeyLeft = false
      switch reading {
      case .key(let key): polishKey = key
      case .missing: break
      case .failed: polishKeyLeft = true
      }
    }
  }

  func savePolishKey(_ key: String, saved done: @escaping () -> Void = {}) -> Bool {
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty, polishKeyStore != nil else { return false }
    message = ""
    usePolishKeyStore("API 키를 저장하고 있습니다.", { $0.save(key) }) { [weak self] saved in
      guard let self else { return }
      if saved {
        polishKey = key
        polishKeyLeft = false
        polishVerified = false
        polishPause = nil
        prefs.polish = true
        done()
      } else {
        message = "Gemini API 키를 저장하지 못했습니다. 다시 시도하세요."
        polishKeyNote = message + (polishKey == nil ? "" : " 이전 키를 계속 씁니다.")
      }
    }
    return true
  }

  func deletePolishKey() {
    polishKey = nil
    polishKeyLeft = false
    polishVerified = false
    polishPause = nil
    usePolishKeyStore("API 키를 삭제하고 있습니다.", { $0.delete() }) { [weak self] deleted in
      guard let self, !deleted else { return }
      polishKeyLeft = true
      message = "Gemini API 키를 삭제하지 못했습니다. ‘삭제’를 다시 누르세요."
      polishKeyNote = message
    }
    updatePolishStatus()
  }

  func reconnectPolish() {
    polishPause = nil
    if polishRequest == nil {
      polishKeyNote = nil
      if polishKey == nil { loadPolishKey() }
    }
    updatePolishStatus()
  }

  func revertLastToRaw() {
    guard lastPolished else { return }
    last = lastRaw
    lastPolished = false
  }

  private func finishDictation(_ raw: String, trace: RecognitionTrace?) {
    let applied = applyRules(raw, prefs.rules).trimmingCharacters(in: .whitespacesAndNewlines)
    func finishWith(
      _ output: String, polished: Bool?, ms: Int?, failure: String?, polishNotice: String? = nil
    ) {
      polishing = false
      if var t = trace {
        t.output = output
        t.polished = polished
        t.polishMs = ms
        t.polishFailure = failure
        closeLog(t)
      } else {
        closeLog(nil)
      }
      if polished == true {
        lastRaw = applied
        lastPolished = true
      } else {
        lastPolished = false
      }
      completeShort(output)
      if let polishNotice, notice == nil {
        notify(.polish, polishNotice)
      }
    }

    guard !applied.isEmpty else {
      finishWith("", polished: nil, ms: nil, failure: nil)
      return
    }
    guard prefs.polish, !retrying else {
      finishWith(applied, polished: nil, ms: nil, failure: nil)
      return
    }
    if Polisher.isTooShort(applied) {
      finishWith(applied, polished: false, ms: 0, failure: "short")
      return
    }
    if polishPaused {
      let noticeMsg: String?
      if case .blocked(let guide) = polishPause?.reason {
        noticeMsg = guide
      } else {
        noticeMsg = polishPause?.reason.userMessage
      }
      finishWith(
        applied, polished: false, ms: 0,
        failure: polishPause?.reason.diagnosticCode ?? "paused", polishNotice: noticeMsg)
      return
    }
    guard let access = polishAccess else {
      finishWith(
        applied, polished: false, ms: 0, failure: "missingKey",
        polishNotice: "정돈 API 키가 없어 원문을 입력했습니다.")
      return
    }

    let token = UUID()
    polishGeneration = token
    shortText = applied
    polishing = true
    let dictTerms = terms(in: (try? library.read("키워드.txt")) ?? "")
    let client = Polisher()
    polisher = client
    client.polish(applied, terms: dictTerms, key: access.key, endpoint: access.endpoint) {
      [weak self] result, ms in
      guard let self, self.polishGeneration == token, self.phase == .finishing else { return }
      self.polisher = nil
      let current = access.key == self.polishKey
      switch result {
      case .success(let text):
        if current {
          self.polishVerified = true
          self.polishPause = nil
        }
        // 치환은 정돈 전에 끝냈다. 모델이 바꾼 표기는 원문으로 되돌릴 수 있다.
        finishWith(text, polished: true, ms: ms, failure: nil)
        self.updatePolishStatus()
        self.scheduleIdle()
      case .failure(let failure):
        switch failure {
        case .quotaMinute(let retryAfter):
          if current {
            let delay = Polisher.pauseDuration(server: retryAfter, previous: self.polishPause?.reason)
            self.polishPause = (.quotaMinute(retryAfter: delay), Date().addingTimeInterval(delay))
          }
        case .quotaDay:
          if current { self.polishPause = (failure, Polisher.nextQuotaReset()) }
        case .blocked(let guide):
          if current {
            self.polishPause = (.blocked(guide), .distantFuture)
            self.polishVerified = false
          }
        case .temporary: if current { self.polishPause = nil }
        }
        finishWith(
          applied, polished: false, ms: ms, failure: failure.diagnosticCode,
          polishNotice: failure.userMessage)
        self.updatePolishStatus()
        self.scheduleIdle()
      }
    }
  }

  // 받아쓰기 결과는 두 엔진 모두 여기서 한 번만 내보낸다.
  private func completeShort(_ result: String) {
    guard phase == .finishing, !isLong else { return }
    let terminal = !retrying && Self.isTerminalApp(destination?.bundleID ?? simulatedDestinationBundleID)
    let text = terminal ? Polisher.flattenNewlines(result) : result
    if text.isEmpty {
      if retrying { postponeRetry() }
      notify(
        .empty,
        "인식한 말이 없습니다. " + (retrying ? "녹음은 남아 있습니다." : "마이크 입력과 음량을 확인하세요."))
    } else if retrying {
      last = lastIsRetry ? last + "\n" + text : text
      lastIsRetry = true
      failedTakes.removeFirst()
      let rest = failedTakes.isEmpty ? "" : " 남은 녹음은 \(failedTakes.count)건입니다."
      notify(.retried, "다시 인식했습니다. 맥락·사전 → 사전에서 복사하세요." + rest)
    } else if simulation {
      last = text
      lastIsRetry = false
    } else {
      refreshAccess()
      deliver(text, trusted: !pasteBlocked) { destination?.paste(text) == true }
    }
    if notice == nil {
      if let reason = fallback,
        ((reason == "quota" || reason == "blocked") && cloudPaused)
          || reason == "no_key" || reason == "key_failed"
      {
        if announcedCloudReason != reason {
          announcedCloudReason = reason
          notify(.cloud, cloudStatus)
        }
      } else if fallback == "temporary", message.isEmpty {
        message = "ElevenLabs 연결 문제로 로컬에서 인식했습니다."
      }
    }
    retrying = false
    localDeadline = nil
    take = Data()
    destination = nil
    phase = .idle
  }

  /// 하나가 계속 실패해도 뒤의 녹음을 다시 인식할 수 있게 맨 뒤로 보낸다.
  private func postponeRetry() { failedTakes.append(failedTakes.removeFirst()) }

  private func keepFailedTake() {
    // 다시 인식하던 녹음은 이미 목록에 있다.
    if !retrying { failedTakes.append((Date(), take)) }
    message += (message.hasSuffix(".") ? " " : " · ") + "녹음은 남아 있습니다. ‘다시 인식’을 누르세요."
    var dropped = 0
    while failedTakes.count > 1, let oldestTake,
      failedTakes.reduce(0, { $0 + $1.sound.count }) > Self.keepLimit
    {
      failedTakes.remove(at: oldestTake)
      dropped += 1
    }
    if dropped > 0 { message += " 보관 한도를 넘어 오래된 녹음 \(dropped)건은 지웠습니다." }
  }

  func startDictation() {
    guard phase == .idle, !suspended else { return }
    request(false)
    handsFree = phase == .short || phase == .permission
  }

  func deliver(_ text: String, trusted: Bool, paste: () -> Bool) {
    last = text
    lastIsRetry = false
    if !trusted {
      notify(.paste, "전사 완료 · 자동 입력에는 손쉬운 사용 권한이 필요합니다. 맥락·사전 → 사전에서 복사하세요.")
    } else if !paste() {
      notify(.focus, "입력 위치를 확인할 수 없습니다. 맥락·사전 → 사전에서 복사하세요.")
    }
  }

  let simulation: Bool
  private let checkChimes: Bool
  private var damagedConfig = false
  var completedChimes: Int { sounds.completed }
  var idleOverride: TimeInterval?
  var isLong: Bool { journal != nil }
  var recording: Bool { phase == .short || phase == .meeting }
  var canCancel: Bool { !isLong && (phase == .short || phase == .finishing) }

  init(_ library: Library, simulation: Bool = false, checkChimes: Bool = false) {
    self.library = library
    self.simulation = simulation
    self.checkChimes = checkChimes
    var loadedPrefs = Preferences()
    do {
      loadedPrefs = try JSONDecoder().decode(
        Preferences.self, from: Data(contentsOf: library.config))
    } catch {
      damagedConfig = FileManager.default.fileExists(atPath: library.config.path)
    }
    // 원본만 옮기고 새 설정을 저장하지 못한 채 끝났으면 첫 실행이 아니다.
    let files = try? FileManager.default.contentsOfDirectory(atPath: library.support.path)
    let lostConfig = damagedConfig || files?.contains("preferences.json") == false
      && files?.contains { $0.hasPrefix(Self.damagedName) } == true
    // 로컬을 골랐던 사용자의 소리가 외부로 나가지 않게 한다.
    if lostConfig {
      loadedPrefs.useCloud = false
      loadedPrefs.polish = false
    }
    let migrated = loadedPrefs.migratePreviewDefault()
    prefs = loadedPrefs
    keyStore = simulation ? nil : .keychain
    polishKeyStore = simulation ? nil : .keychain(account: "gemini-api-key")
    if lostConfig {
      message = "설정 파일을 읽지 못해 기본 설정과 로컬 인식으로 시작했습니다. 원래 파일은 같은 폴더에 따로 보관했습니다."
    }
    if migrated || lostConfig { savePreferences() }
    if !simulation && !prefs.diagnosticsEnabled { clearLogs() }
  }

  private static let damagedName = "preferences 손상 "
  func savePreferences() {
    do {
      let data = try JSONEncoder().encode(prefs)
      guard damagedConfig else {
        try data.write(to: library.config, options: .atomic)
        return
      }
      // 읽지 못한 원본은 덮어쓰지 않는다. 새 설정을 다 쓴 뒤에 옮겨야 저장 공간이 없어도 원본이 제자리에 남는다.
      let fresh = library.support.appending(path: "preferences.new.json")
      defer { try? FileManager.default.removeItem(at: fresh) }
      try data.write(to: fresh, options: .atomic)
      let time = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
      try FileManager.default.moveItem(
        at: library.config, to: library.support.appending(path: "\(Self.damagedName)\(time).json"))
      damagedConfig = false
      try FileManager.default.moveItem(at: fresh, to: library.config)
    } catch {
      message = "설정 저장 실패 · " + error.localizedDescription
    }
  }

  func launch() {
    refreshAccess()
    loadCloudKey()
    loadPolishKey()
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
    if localDeadline != nil { extendLocal() }  // 설치나 모델 로드가 진행 중이다
    if cloud != nil, event.error != nil || event.ready == false {
      unload()  // ElevenLabs로 녹음하는 동안에는 로컬 엔진이 죽어도 계속한다.
      return
    }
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
        var trace = event.trace
        trace?.engine = "local"
        trace?.fallback = fallback
        trace?.cloudError = cloudError
        replay = nil
        if let journal { try journal.commit("", through: sent / 2) }
        if phase == .pausing {
          closeLog(trace)
          phase = .paused
          try journal?.checkpoint()
        } else if phase == .finishing {
          if let journal {
            closeLog(trace)
            try journal.finish()
            location = journal.folder
            message =
              transcript.isEmpty
              ? "녹음을 저장했습니다. 인식한 말이 없습니다."
              : "녹음과 전사록을 저장했습니다."
            self.journal = nil
            draft = ""
            recovery = library.unfinished()
            destination = nil
            phase = .idle
            didSave?()
          } else {
            finishDictation(shortText, trace: trace)
          }
        } else {
          closeLog(trace)
        }
        scheduleIdle()
      }
    } catch { fail(error.localizedDescription) }
  }

  static let holdInterval: TimeInterval = 0.6
  // time은 키 이벤트가 생긴 시각이다. 마이크를 여는 동안 늦게 처리해도 누른 길이가 늘지 않는다.
  func key(_ down: Bool, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    if down {
      guard pressed == nil else { return }
      if phase == .short && handsFree {
        stop()
        return
      }
      guard phase == .idle else { return }
      pressed = time
      request(false)
    } else if let start = pressed {
      pressed = nil
      if time - start < Self.holdInterval {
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
      if !simulation || simulatedFormat != nil || micSeam.open != nil {
        let capture = Microphone(seam: micSeam)
        if !meeting && prefs.diagnosticsEnabled {
          do { diagnostics = try DictationLog(library) }
          catch { message = "진단 기록 준비 실패 · " + error.localizedDescription }
        }
        if simulation, micSeam.open == nil, let format = simulatedFormat {
          try capture.configure(format, diagnostics: diagnostics)
        } else {
          try start(capture)
        }
        mic = capture
      }
      lastBuffer = Date()
      // 녹음 중에 ElevenLabs를 고르면 다음 녹음부터, 로컬을 고르면 바로 적용된다.
      let access = meeting || !prefs.useCloud || cloudPaused ? nil : cloudAccess
      if access == nil {
        try boot()
        bridge?.send("load")
      }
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
      take = Data()
      takeParts = parts
      fallback = nil
      cloudError = nil
      if !meeting, access == nil, prefs.useCloud {
        if cloudPaused {
          if case .blocked = cloudPause?.reason { fallback = "blocked" }
          else { fallback = "quota" }
        } else {
          fallback = keyLeft ? "key_failed" : "no_key"
        }
      }
      if let access {
        cloud = Cloud(
          key: access.key, terms: cloudTerms(try library.read("키워드.txt")),
          endpoint: access.endpoint
        ) { [weak self] in self?.finishCloud($0, key: access.key) }
      } else {
        try stream(parts)
      }
      playChime(true)
    } catch { fail(error.localizedDescription) }
  }
  // reason이 있으면 그 까닭으로 기본 입력 장치를 연다.
  private func start(_ capture: Microphone, reason: String? = nil) throws {
    let began = ProcessInfo.processInfo.systemUptime
    let choice: (id: String?, reason: String?) =
      reason.map { (nil, $0) }
      ?? InputCandidate.choose(
        enabled: prefs.useBuiltInMic, lidClosed: micSeam.lidClosed, devices: micSeam.devices)
    try capture.start(builtIn: choice.id, diagnostics: diagnostics) {
      [weak self, weak capture] in
      guard let self, let capture, self.mic === capture else { return }
      // 기본 입력은 unheard가 아니므로 다시 연 뒤의 오류는 멈춘다.
      if capture.unheard { self.useSystemMic("session_error") } else { self.deviceChanged() }
    }
    diagnostics?.opened(
      reason: capture.kind == .builtIn ? nil : choice.reason ?? "open_failed",
      ms: Int((ProcessInfo.processInfo.systemUptime - began) * 1000))
  }
  // 내장 마이크에서 소리가 오지 않으면 녹음을 멈추지 않고 기본 입력 장치로 다시 연다.
  private func useSystemMic(_ reason: String) {
    let old = mic
    mic = nil
    old?.stop()
    do {
      if let (bytes, _) = old?.drain(), !bytes.isEmpty { try ingest(bytes) }
      let capture = Microphone(seam: micSeam)
      try start(capture, reason: reason)
      mic = capture
      lastBuffer = Date()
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
      "start", ["meeting": isLong, "parts": input, "rules": journal?.state.rules ?? [:],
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
      take.append(bytes)
      if cloud == nil { bridge?.send("audio", ["pcm": bytes.base64EncodedString()]) }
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
      if let cloud { cloud.finish() } else { finishLocal() }
    }
  }
  private func tick() {
    if let localDeadline, ProcessInfo.processInfo.systemUptime > localDeadline {
      fail("로컬 인식이 너무 오래 걸려 멈췄습니다.")
      return
    }
    do {
      if let mic {
        let (bytes, failed) = mic.drain()
        if !bytes.isEmpty {
          try ingest(bytes)
          lastBuffer = Date()
        }
        if mic.silent() {
          useSystemMic(failed ? "format" : "silent")
          return
        }
        // 녹음 중에 덮개를 닫으면 내장 마이크는 오류 없이 무음이 된다.
        if failed || Date().timeIntervalSince(lastBuffer) > 3
          || (mic.kind == .builtIn && micSeam.lidClosed())
        {
          deviceChanged()
          return
        }
      }
      cloud?.tick(take)  // 마이크를 닫은 뒤에도 결과가 올 때까지 부른다.
      if replay != nil { try pump() }
    } catch { fail(error.localizedDescription) }
  }
  private func closeMic() throws {
    partial = ""
    if let mic {
      self.mic = nil
      if simulation && micSeam.open == nil { mic.flushConverter() } else { mic.stop() }
      let (bytes, failed) = mic.drain()
      // 받아쓰기는 마이크가 바뀌어도 그 전까지의 소리를 남긴다.
      if !bytes.isEmpty, !failed || !isLong { try ingest(bytes) }
      if failed { throw CocoaError(.fileReadCorruptFile) }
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
      if !isLong, take.isEmpty {  // 인식할 소리가 없으면 모델을 기다리지 않는다
        closeLog(
          RecognitionTrace(
            vad: [], window: [], context: "", raw: "", output: "",
            engine: cloud == nil ? "local" : "elevenlabs", fallback: fallback, cloudError: cloudError))
        cloud?.close()
        cloud = nil
        let token = permissionID  // 취소하거나 다시 녹음하면 바뀐다
        DispatchQueue.main.async { [weak self] in
          guard let self, self.permissionID == token else { return }
          self.completeShort("")
          self.scheduleIdle()
        }
        return
      }
      finishPending = true
      try pump()
    } catch { fail(error.localizedDescription) }
  }
  func cancel() {
    guard !isLong else { return }
    if phase == .short { playChime(false) }
    let recognized = polishing ? shortText : nil
    interrupt(keepEngine: cloud != nil)
    if let recognized {
      lastIsRetry = false
      lastPolished = false
      last = recognized
    }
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
  /// keepEngine은 ElevenLabs로 녹음해 로컬 엔진이 하던 일이 없을 때만 쓴다.
  private func interrupt(keepTake: Bool = false, keepEngine: Bool = false) {
    permissionID = UUID()
    pressed = nil
    destination = nil
    shortText = ""
    do { try closeMic() } catch {
      if isLong { message = "저장 실패 · " + error.localizedDescription }
    }
    cloud?.close()
    cloud = nil
    polishGeneration = UUID()
    polisher?.close()
    polisher = nil
    polishing = false
    if keepTake, take.count >= Self.keepMinimum { keepFailedTake() }
    localDeadline = nil
    take = Data()
    retrying = false
    closeLog(nil)
    if !keepEngine { unload(graceful: loaded && (phase == .idle || phase == .paused)) }
    replay = nil
    finishPending = false
    phase = isLong ? .paused : .idle
    expanded = isLong
  }
  private func fail(_ error: String) {
    notify(.failure, error)
    if retrying { postponeRetry() }
    interrupt(keepTake: true)
    status = "다시 준비 필요"
  }
  func deviceChanged() {
    notify(.failure, "마이크가 변경되거나 끊겨 안전하게 정지했습니다.")
    interrupt(keepTake: true, keepEngine: cloud != nil)
    scheduleIdle()
  }
  func sleep(_ reason: String) {
    sleepReasons.insert(reason)
    suspended = true
    let keep = reason != "quit" && !take.isEmpty
    if keep { message = "잠자기나 화면 잠금으로 받아쓰기를 멈췄습니다." }
    interrupt(keepTake: keep)
    if keep { sleepMessage = message }
  }
  func wake(_ reason: String) {
    sleepReasons.remove(reason)
    guard sleepReasons.isEmpty else { return }
    suspended = false
    if let sleepMessage { notify(.failure, sleepMessage) }  // 화면이 꺼진 동안에는 알림이 보이지 않는다
    sleepMessage = nil
    if prefs.always || !installed { prepare() }
  }
}
