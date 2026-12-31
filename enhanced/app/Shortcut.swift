import AppKit
import Carbon.HIToolbox
import Combine

struct Shortcut: Codable, Equatable {
  let code: UInt32
  let modifiers: UInt32
  init(code: UInt32, modifiers: UInt32) {
    self.code = code
    self.modifiers = modifiers
  }

  // A broken or empty shortcut must not reset the dictionary or other preferences.
  init(from decoder: Decoder) throws {
    guard let fields = try? decoder.container(keyedBy: CodingKeys.self),
      let code = try? fields.decode(UInt32.self, forKey: .code),
      let modifiers = try? fields.decode(UInt32.self, forKey: .modifiers)
    else {
      self = .standard
      return
    }
    self.init(code: code, modifiers: modifiers)
    if !valid { self = .standard }
  }

  // UInt32.max cannot be a virtual key. Keep the legacy two-field JSON format.
  static func chord(_ bits: UInt32) -> Shortcut { Shortcut(code: .max, modifiers: bits) }
  var isChord: Bool { code == .max }
  static let standard = chord(PhysicalKeys.standard)
  static let windowDefault = Shortcut(code: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey))
  var validForWindow: Bool { valid && !isChord && modifiers.nonzeroBitCount == 1 }
  static let legacy = Shortcut(code: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey))

  // Physical ANSI keys keep the same labels when switching between Korean and English.
  private static let names: [UInt32: String] = [
    0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B",
    12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4",
    22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "−", 28: "8", 29: "0", 30: "]", 31: "O",
    32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\",
    43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 49: "Space", 50: "`",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
    101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14",
    113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    123: "←", 124: "→", 125: "↓", 126: "↑",
  ]
  private static let flags: [(NSEvent.ModifierFlags, Int, String)] = [
    (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"),
    (.command, cmdKey, "⌘"),
  ]

  static func read(_ event: NSEvent) -> Shortcut {
    let mask = flags.reduce(UInt32(0)) { value, part in
      event.modifierFlags.contains(part.0) ? value | UInt32(part.1) : value
    }
    return Shortcut(code: UInt32(event.keyCode), modifiers: mask)
  }

  var label: String {
    if isChord { return PhysicalKeys.label(modifiers) }
    return Self.flags.filter { modifiers & UInt32($0.1) != 0 }.map { $0.2 }.joined()
      + (Self.names[code] ?? "?")
  }
  var valid: Bool {
    if isChord { return modifiers != 0 && modifiers & ~PhysicalKeys.mask == 0 }
    let required = UInt32(controlKey | optionKey | cmdKey)
    guard let name = Self.names[code] else { return false }
    let functionKey = name.first == "F" && name.count > 1
    return (functionKey || modifiers & required != 0)
      && modifiers & ~(required | UInt32(shiftKey)) == 0
  }
  var reserved: Bool {
    if isChord { return false }
    // Include the edit menu and the paste command sent by the recorder.
    if ["⌘Q", "⌘,", "⌘W", "⌘V", "⌘A", "⌘X", "⌘C", "⌘Z", "⇧⌘Z", "⌘H", "⌘M", "⌘Space"].contains(label)
    {
      return true
    }
    var result: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&result) == noErr,
      let items = result?.takeRetainedValue() as? [[String: NSNumber]]
    else { return false }
    return items.contains {
      $0[kHISymbolicHotKeyEnabled]?.boolValue == true
        && $0[kHISymbolicHotKeyCode]?.uint32Value == code
        && $0[kHISymbolicHotKeyModifiers]?.uint32Value == modifiers
    }
  }
}

final class ShortcutController: ObservableObject {
  typealias Register = (Shortcut, UInt32) -> (() -> Void)?
  private static let signature: OSType = 0x534D_4531
  private let recorder: Recorder
  private let register: Register?
  private var handler: EventHandlerRef?
  private var unregister: (() -> Void)?
  private var id: UInt32 = 0
  private var windowID: UInt32 = 0
  private var sequence: UInt32 = 0
  private var releaseWindow: (() -> Void)?
  private var windowDown = false
  var toggleWindow: (() -> Void)?
  @Published private(set) var windowKey: Shortcut
  @Published private(set) var windowWarning: String?
  @Published private(set) var windowError = ""
  @Published private(set) var capturingWindow = false
  private var monitor: Any?
  private var timeout: Timer?
  @Published private(set) var capturing = false
  @Published private(set) var error = ""
  @Published private(set) var current: Shortcut
  @Published private(set) var preview = ""
  @Published private(set) var warning: String?
  var needsAccess: Bool { current.isChord && !recorder.canMonitor }
  private var waitingForAccess = false
  private weak var tap: ModifierMonitor?
  private var captureGesture = ModifierGesture()
  private var gesture = ModifierGesture()
  private var hold: Timer?
  private var holding = false
  private var armedAt = 0.0
  private var releasedAt: Double?  // 처음 손을 뗀 시각
  private var stopping = false
  private var suspended: AnyCancellable?
  var sharedLegacy: Bool { current == .legacy && current.reserved }

  init(_ recorder: Recorder, register: Register? = nil) {
    self.recorder = recorder
    self.register = register
    current = recorder.prefs.dictation ?? .standard
    windowKey = recorder.prefs.openWindow.flatMap { $0.validForWindow ? $0 : nil } ?? .windowDefault
    suspended = recorder.$suspended.filter { $0 }.sink { [weak self] _ in
      self?.windowDown = false
      self?.resetGesture()
    }
  }

  private func bind(_ key: Shortcut, _ id: UInt32) -> (() -> Void)? {
    if let register { return register(key, id) }
    if key.isChord {
      guard
        let monitor = ModifierMonitor(
          target: key.modifiers,
          { [weak self] flags, extra, time in
            guard let self, self.id == id else { return }
            self.modifiers(flags, extra: extra, at: time)
          })
      else { return nil }
      tap = monitor
      return { monitor.stop() }
    }
    // Some Macs list the original shortcut under Input Sources even when Carbon
    // grants exclusive registration. Keep it available and flag the overlap in Settings.
    guard handler != nil, key == .legacy || !key.reserved else { return nil }
    var handle: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        key.code, key.modifiers, EventHotKeyID(signature: Self.signature, id: id),
        GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &handle) == noErr,
      let handle
    else { return nil }
    return { UnregisterEventHotKey(handle) }
  }

  func start() {
    var events = [kEventHotKeyPressed, kEventHotKeyReleased].map {
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
    }
    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, ptr in
        var key = EventHotKeyID()
        guard let event, let ptr,
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
            nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
          key.signature == ShortcutController.signature
        else { return OSStatus(eventNotHandledErr) }
        let controller = Unmanaged<ShortcutController>.fromOpaque(ptr).takeUnretainedValue()
        controller.receive(
          key.id, down: GetEventKind(event) == UInt32(kEventHotKeyPressed), at: GetEventTime(event))
        return noErr
      }, 2, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
    if status != noErr { NSLog("SayMore Carbon handler failed: %d", status) }
    apply(current)
    applyWindow(windowKey)
  }

  deinit {
    hold?.invalidate()
    timeout?.invalidate()
    if let monitor { NSEvent.removeMonitor(monitor) }
    unregister?()
    releaseWindow?()
    if let handler { RemoveEventHandler(handler) }
  }

  func receive(
    _ eventID: UInt32, down: Bool, at time: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) {
    guard eventID != 0, eventID == id || eventID == windowID else { return }
    if eventID == windowID && !down { windowDown = false }
    if capturing {
      guard down else { return }
      let key = eventID == windowID ? windowKey : current
      if capturingWindow { applyWindow(key) } else { apply(key) }
    } else if eventID == windowID {
      guard down, !windowDown, !recorder.suspended else { return }
      windowDown = true
      // Carbon can consume the non-modifier before the session tap sees it.
      if current.isChord { resetGesture() }
      toggleWindow?()
    } else {
      recorder.key(down, at: time)
    }
  }

  func applyWindow(_ key: Shortcut) {
    cancel()
    guard key.validForWindow else {
      windowError = "⌃, ⌥, ⌘ 중 하나와 글자나 기능키를 함께 누르세요."
      return
    }
    if key == windowKey && releaseWindow != nil { return }
    let next = sequence &+ 1
    guard key != current, let release = bind(key, next) else {
      let message = key == current ? "받아쓰기와 다른 조합을 선택하세요."
        : handler == nil && register == nil ? "단축키 처리기를 시작할 수 없습니다."
        : "\(key.label) 사용 불가 · 시스템 또는 다른 앱과 겹치지 않는 조합을 선택하세요."
      if key == windowKey { windowWarning = message } else { windowError = message }
      return
    }
    releaseWindow?()
    releaseWindow = release
    sequence = next
    windowID = next
    windowDown = false
    windowWarning = nil
    if key != windowKey {
      windowKey = key
      recorder.prefs.openWindow = key
    }
  }

  private func resetGesture() {
    cancelHold()
    gesture = ModifierGesture()
  }

  private func cancelHold() {
    if recorder.shortcutArmed { recorder.shortcutArmed = false }
    hold?.invalidate()
    if holding && (recorder.phase == .permission || recorder.phase == .short) { recorder.cancel() }
    holding = false
    stopping = false
  }

  func modifiers(
    _ flags: UInt32, extra: Bool, at time: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) {
    guard current.isChord, !capturing, !recorder.suspended else { return }
    let action = gesture.update(flags, otherKey: extra, target: current.modifiers)
    switch action {
    case .arm:
      armedAt = time
      releasedAt = nil
      stopping = recorder.phase == .short && recorder.handsFree
      guard recorder.phase == .idle else { return }
      recorder.shortcutArmed = true
      // Single modifiers are release-only. Even a late key must veto the tap.
      guard current.modifiers.nonzeroBitCount > 1 else { return }
      // A normal ⌘⌥ shortcut must never start a recording. Defer the microphone
      // until the hold threshold, or until a clean tap has fully released.
      let timer = Timer(timeInterval: Recorder.holdInterval, repeats: false) { [weak self] _ in
        guard let self, self.recorder.phase == .idle else { return }
        self.recorder.shortcutArmed = false
        self.holding = true
        self.recorder.request(false)
      }
      hold = timer
      RunLoop.main.add(timer, forMode: .common)
    case .disarm:
      releasedAt = releasedAt ?? time
      hold?.invalidate()
    case .cancel:
      cancelHold()
    case .complete:
      recorder.shortcutArmed = false
      hold?.invalidate()
      if holding {
        // 떼는 이벤트가 밀려 타이머가 먼저 돌았어도 실제로 짧게 눌렀으면 손을 뗀 녹음으로 둔다.
        if (releasedAt ?? time) - armedAt < Recorder.holdInterval {
          recorder.handsFree = true
        } else {
          recorder.endHold()
        }
      } else if stopping {
        if recorder.phase == .short && recorder.handsFree { recorder.stop() }
      } else if recorder.phase == .idle {
        recorder.startDictation()
      }
      holding = false
      stopping = false
    case nil: break
    }
  }

  func refreshBinding() {
    guard current.isChord, !capturing else { return }
    if unregister != nil && (!recorder.canMonitor || (register == nil && tap?.enabled != true)) {
      resetGesture()
      unregister?()
      unregister = nil
    }
    if unregister == nil && (recorder.canMonitor || !waitingForAccess) {
      apply(current)
    }
  }

  func begin(window: Bool = false) {
    guard !capturing, recorder.phase == .idle else { return }
    resetGesture()
    captureGesture = ModifierGesture()
    preview = ""
    capturingWindow = window
    capturing = true
    error = ""
    windowError = ""
    timeout = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
      self?.cancel()
      let message = "입력을 받지 못했습니다. 시스템이나 다른 앱에서 쓰지 않는 조합을 눌러 보세요."
      if window { self?.windowError = message } else { self?.error = message }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
      [weak self] event in
      guard let self, self.capturing else { return event }
      if event.type == .flagsChanged {
        let flags = UInt32(truncatingIfNeeded: event.modifierFlags.rawValue)
        let extra = event.keyCode == kVK_CapsLock
        if case .complete(let bits) = self.captureGesture.update(
          flags, otherKey: extra, target: nil)
        {
          if window { self.applyWindow(.chord(bits)) } else { self.apply(.chord(bits)) }
        } else {
          self.preview = PhysicalKeys.label(flags)
        }
      } else if !event.isARepeat {
        if event.keyCode == kVK_Escape { self.cancel() }
        else if window { self.applyWindow(.read(event)) }
        else { self.apply(.read(event)) }
      }
      return nil
    }
  }

  func cancel() {
    timeout?.invalidate()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    capturing = false
    capturingWindow = false
    error = ""
    windowError = ""
  }

  func apply(_ key: Shortcut) {
    if capturing || !error.isEmpty || !windowError.isEmpty { cancel() }
    guard recorder.phase == .idle || key == current else { return }
    guard key.valid else {
      error = "수식키, F1~F20 또는 ⌃, ⌥, ⌘와 일반 키 조합을 누르세요."
      return
    }
    if key == current && unregister != nil { return }
    if key == windowKey && releaseWindow != nil {
      error = "앱 열기와 다른 조합을 선택하세요."
      return
    }
    let next = sequence &+ 1
    // A modifier can be saved before consent. Carbon conflicts and unexpected
    // registration failures must leave the last working shortcut untouched.
    let blocked = key.isChord && !recorder.canMonitor
    let release = blocked ? nil : bind(key, next)
    if !blocked && release == nil {
      let reason = key.isChord ? "수식키 감지기를 시작할 수 없습니다. 기능키나 일반 조합을 선택하세요."
        : handler == nil && register == nil ? "단축키 처리기를 시작할 수 없습니다."
        : "\(key.label) 단축키를 사용할 수 없습니다. 다른 조합을 선택하세요."
      if key == current {
        waitingForAccess = false
        if warning != reason { warning = reason }
      } else { error = reason }
      return
    }
    resetGesture()
    sequence = next
    id = next
    unregister?()
    unregister = release
    error = ""
    if key != current {
      current = key
      recorder.prefs.dictation = key
    }
    if !blocked && recorder.notice == .shortcut { recorder.notice = nil }
    waitingForAccess = blocked
    let reason = blocked ? "입력 모니터링 허용 필요" : nil
    if warning != reason { warning = reason }
    if releaseWindow == nil && windowWarning != nil && key != windowKey { applyWindow(windowKey) }
  }
}
