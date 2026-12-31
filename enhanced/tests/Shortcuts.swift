import AppKit
import Carbon.HIToolbox

@MainActor func testShortcuts() throws {
  let root = temporary.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let library = Library(support: root, docs: root)
  try library.prepare()
  var prefs = Preferences()
  prefs.minutes = 17
  let legacy = try JSONEncoder().encode(prefs)
  var json = try JSONSerialization.jsonObject(with: legacy) as! [String: Any]
  for invalid: Any in ["", [:], ["code": 49, "modifiers": 0], ["code": 999, "modifiers": 256]] {
    json["dictation"] = invalid
    try JSONSerialization.data(withJSONObject: json).write(to: library.config)
    let r = Recorder(library, simulation: true)
    precondition(r.prefs.minutes == 17 && !r.prefs.previewEnabled && ShortcutController(r).current == .standard)
  }
  try legacy.write(to: library.config)
  let r = Recorder(library, simulation: true)
  var active = Set<UInt32>()
  var conflict: Shortcut?
  func register(_ key: Shortcut, _ id: UInt32) -> (() -> Void)? {
    if key == conflict { return nil }
    active.insert(id)
    return { active.remove(id) }
  }
  func press(_ code: Int, _ flags: NSEvent.ModifierFlags = []) {
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
      isARepeat: false, keyCode: UInt16(code))!
    NSApp.sendEvent(event)
  }

  let cmd: UInt32 = 0x10
  let opt: UInt32 = 0x40
  let both = cmd | opt
  precondition(Shortcut.standard == .chord(both) && Shortcut.standard.valid)
  precondition(Shortcut.chord(cmd).valid && !Shortcut.chord(both | 0x80).valid)
  for first in [cmd, opt] {
    var g = ModifierGesture()
    precondition(g.update(first, otherKey: false, target: both) == nil)
    precondition(g.update(both, otherKey: false, target: both) == .arm)
    precondition(g.update(both, otherKey: false, target: both) == nil)
    precondition(g.update(both ^ first, otherKey: false, target: both) == .disarm)
    precondition(g.update(0, otherKey: false, target: both) == .complete(both))
  }
  for sequence: [UInt32] in [
    [8, 40], [8, 72], [32, 48], [8, 88, both], [cmd, both, both | 2, both],
    [cmd, both, opt, both], [cmd, both, both | 0x2000, cmd],
  ] {
    var g = ModifierGesture()
    for bits in sequence { _ = g.update(bits, otherKey: false, target: both) }
    precondition(g.update(0, otherKey: false, target: both) == .cancel)
  }
  for position in 0..<3 {
    var g = ModifierGesture()
    for (n, bits) in [cmd, both, opt].enumerated() {
      _ = g.update(bits, otherKey: false, target: both)
      if n == position { _ = g.update(bits, otherKey: true, target: both) }
    }
    precondition(g.update(0, otherKey: false, target: both) == .cancel)
  }

  func flags(_ code: Int, _ mask: UInt32) {
    let event = NSEvent.keyEvent(
      with: .flagsChanged, location: .zero,
      modifierFlags: .init(rawValue: UInt(mask)), timestamp: 0, windowNumber: 0, context: nil,
      characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
    NSApp.sendEvent(event)
  }
  do {
    prefs.dictation = .legacy
    try JSONEncoder().encode(prefs).write(to: library.config)
    let old = Recorder(library, simulation: true)
    let keys = ShortcutController(old, register: register)
    keys.start()
    precondition(keys.current.label == "⌃⌥Space" && old.prefs.dictation == .legacy)
    keys.begin()
    flags(kVK_Command, 8)
    flags(kVK_RightOption, 8 | opt)
    precondition(keys.preview == "왼쪽 ⌘ + 오른쪽 ⌥")
    flags(kVK_Command, opt)
    precondition(keys.capturing)
    flags(kVK_RightOption, 0)
    precondition(!keys.capturing && keys.current == .chord(8 | opt))
    precondition(Recorder(library, simulation: true).prefs.dictation == keys.current)
    keys.begin()
    flags(kVK_RightCommand, cmd)
    flags(kVK_RightCommand, 0)
    precondition(keys.error.isEmpty && keys.current == .chord(cmd))
    for (code, bits) in [(kVK_RightOption, opt), (kVK_Function, UInt32(1 << 23))] {
      keys.begin()
      flags(code, bits)
      flags(code, 0)
      precondition(keys.current == .chord(bits))
      precondition(Recorder(library, simulation: true).prefs.dictation == keys.current)
      keys.modifiers(bits, extra: false)
      precondition(old.shortcutArmed && old.phase == .idle)
      RunLoop.current.run(until: Date().addingTimeInterval(Recorder.holdInterval + 0.05))
      precondition(old.phase == .idle && old.shortcutArmed)
      keys.modifiers(bits, extra: true)
      keys.modifiers(0, extra: false)
      precondition(old.phase == .idle && !old.shortcutArmed)
      old.phase = .short
      old.handsFree = true
      keys.modifiers(bits, extra: false)
      precondition(old.phase == .short)
      keys.modifiers(0, extra: false)
      precondition(old.phase == .finishing)
      old.cancel()
    }
    // 누른 길이는 처리한 때가 아니라 이벤트 시각으로 잰다. 수식키 둘: 타이머가 먼저 돌아도 같다.
    keys.apply(.chord(8 | opt))
    for (held, phase) in [(0.1, Phase.short), (0.7, .finishing)] {
      keys.modifiers(8 | opt, extra: false, at: 100)
      RunLoop.current.run(until: Date().addingTimeInterval(Recorder.holdInterval + 0.05))
      precondition(old.phase == .short)
      keys.modifiers(opt, extra: false, at: 100 + held)  // 한 키를 먼저 뗌
      keys.modifiers(0, extra: false, at: 101)
      precondition(old.phase == phase && old.handsFree == (held < 0.6))
      old.cancel()
    }
    // 일반 조합키와 F키
    keys.apply(Shortcut(code: UInt32(kVK_F5), modifiers: 0))
    let dictation = active.max()!  // 마지막에 등록한 것
    for held in [0.1, 0.7] {
      keys.receive(dictation, down: true, at: 100)
      keys.receive(dictation, down: false, at: 100 + held)
      precondition(old.phase == (held < 0.6 ? .short : .finishing))
      old.cancel()
    }
    keys.begin()
    press(kVK_F5, .function)
    precondition(keys.current.label == "F5" && Recorder(library, simulation: true).prefs.dictation == keys.current)
    keys.begin()
    flags(kVK_RightOption, opt)
    flags(kVK_RightCommand, both)
    flags(kVK_RightOption, cmd)
    flags(kVK_RightCommand, 0)
    precondition(keys.current == .standard && old.phase == .idle)
    old.phase = .short
    old.handsFree = true
    keys.modifiers(both, extra: false)
    keys.modifiers(both, extra: true)
    keys.modifiers(0, extra: false)
    precondition(old.phase == .short)
    keys.modifiers(both, extra: false)
    keys.modifiers(0, extra: false)
    precondition(old.phase == .finishing)
  }
  try legacy.write(to: library.config)
  do {
    let keys = ShortcutController(r, register: register)
    keys.start()
    precondition(keys.current.label == "오른쪽 ⌘ + 오른쪽 ⌥" && active == [1, 2])
    keys.begin()
    press(kVK_Escape)
    precondition(!keys.capturing && keys.error.isEmpty)
    keys.begin()
    keys.receive(1, down: true)
    keys.receive(1, down: false)
    precondition(!keys.capturing && r.phase == .idle)
    for (code, flags) in [
      (kVK_Space, NSEvent.ModifierFlags()), (kVK_ANSI_A, .shift), (kVK_Control, .control),
    ] {
      keys.begin()
      press(code, flags)
      precondition(
        !keys.capturing && !keys.error.isEmpty && active == [1, 2] && r.prefs.dictation == nil)
    }
    precondition(Shortcut(code: UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey)).reserved)
    keys.begin()
    press(kVK_ANSI_K, [.control, .shift, .option, .capsLock])
    precondition(keys.current.label == "⌃⌥⇧K" && active == [2, 3] && keys.error.isEmpty)
    keys.apply(keys.current)
    keys.receive(1, down: true)
    precondition(active == [2, 3] && r.phase == .idle)
    conflict = .standard
    keys.apply(.standard)
    precondition(active == [2, 3] && !keys.error.isEmpty && r.prefs.dictation == keys.current)
    r.phase = .short
    keys.begin()
    precondition(!keys.capturing)
  }
  precondition(active.isEmpty)
  let restarted = Recorder(library, simulation: true)
  let keys = ShortcutController(restarted, register: register)
  conflict = keys.current
  keys.start()
  precondition(keys.current.label == "⌃⌥⇧K" && restarted.prefs.minutes == 17)
  precondition(keys.warning != nil && active == [1])
  conflict = nil
  keys.apply(.standard)
  let saved = Recorder(library, simulation: true)
  precondition(saved.prefs.dictation == .standard && keys.error.isEmpty && active == [1, 2])
  precondition(keys.windowKey.label == "⌥S" && keys.windowWarning == nil)
  var toggles = 0
  keys.toggleWindow = { toggles += 1 }
  for down in [true, true, false, true, false] { keys.receive(1, down: down) }
  precondition(toggles == 2 && restarted.phase == .idle)
  keys.begin(window: true)
  press(kVK_ANSI_J, [.control, .option])
  precondition(!keys.windowError.isEmpty && keys.windowKey == .windowDefault)
  keys.begin(window: true)
  press(kVK_ANSI_J, .option)
  precondition(keys.windowKey.label == "⌥J" && active == [2, 3])
  precondition(Recorder(library, simulation: true).prefs.openWindow == keys.windowKey)
  keys.apply(keys.windowKey)
  precondition(!keys.error.isEmpty && keys.current == .standard)
  conflict = .windowDefault
  keys.applyWindow(.windowDefault)
  precondition(!keys.windowError.isEmpty && keys.windowKey.label == "⌥J" && active == [2, 3])
  keys.receive(1, down: true)
  precondition(toggles == 2)
  restarted.updateAccess(.authorized, trusted: false)
  keys.refreshBinding()
  precondition(keys.needsAccess && keys.warning != nil && active == [3])
  keys.apply(.chord(cmd))
  precondition(keys.needsAccess && Recorder(library, simulation: true).prefs.dictation == .chord(cmd))
  restarted.updateAccess(.authorized, trusted: false, listening: true)
  keys.refreshBinding()
  precondition(!keys.needsAccess && keys.warning == nil && active.count == 2)
  restarted.updateAccess(.notDetermined, trusted: false)
  keys.refreshBinding()
  precondition(restarted.microphoneAccess == .needed && keys.warning != nil)
  keys.apply(Shortcut(code: UInt32(kVK_F5), modifiers: 0))
  precondition(keys.warning == nil && !keys.needsAccess && active.count == 2)
  keys.applyWindow(Shortcut(code: UInt32(kVK_F5), modifiers: UInt32(optionKey)))
  precondition(keys.windowKey.label == "⌥F5")
  keys.applyWindow(keys.current)
  precondition(!keys.windowError.isEmpty && keys.windowKey.label == "⌥F5")
  print("shortcut input, validation, conflict rollback, restart and reset passed")
}
