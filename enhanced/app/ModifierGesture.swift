import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem

// Keep physical sides separate. Carbon's modifier bits use a different layout.
enum PhysicalKeys {
  static let keys: [(Int32, String)] = [
    (NX_DEVICELCMDKEYMASK, "왼쪽 ⌘"), (NX_DEVICERCMDKEYMASK, "오른쪽 ⌘"),
    (NX_DEVICELALTKEYMASK, "왼쪽 ⌥"), (NX_DEVICERALTKEYMASK, "오른쪽 ⌥"),
    (NX_DEVICELCTLKEYMASK, "왼쪽 ⌃"), (NX_DEVICERCTLKEYMASK, "오른쪽 ⌃"),
    (NX_DEVICELSHIFTKEYMASK, "왼쪽 ⇧"), (NX_DEVICERSHIFTKEYMASK, "오른쪽 ⇧"),
    (NX_SECONDARYFNMASK, "Fn / 🌐"),
  ]
  static let mask = keys.reduce(UInt32(0)) { $0 | UInt32($1.0) }
  static let standard = UInt32(NX_DEVICERCMDKEYMASK | NX_DEVICERALTKEYMASK)
  static func label(_ bits: UInt32) -> String {
    keys.filter { bits & UInt32($0.0) != 0 }.map { $0.1 }.joined(separator: " + ")
  }
}

// A single chord runs from the first modifier down to the last one up.
// Disqualify the entire gesture on an extra key, even during staggered release.
struct ModifierGesture {
  enum Action: Equatable {
    case arm, disarm, cancel
    case complete(UInt32)
  }
  private var peak: UInt32 = 0
  private var previous: UInt32 = 0
  private var releasing = false
  private var blocked = false

  mutating func update(_ flags: UInt32, otherKey: Bool, target: UInt32?) -> Action? {
    let bits = flags & PhysicalKeys.mask
    if bits == 0 {
      defer { self = Self() }
      guard peak != 0, !blocked, !otherKey, target == nil || peak == target else {
        return .cancel
      }
      return .complete(peak)
    }
    defer { previous = bits }
    let added = bits & ~previous
    if previous & ~bits != 0 { releasing = true }
    if otherKey || (releasing && added != 0) || bits & ~(target ?? PhysicalKeys.mask) != 0 {
      blocked = true
      return .cancel
    }
    guard !blocked else { return nil }
    peak |= bits
    if releasing { return .disarm }
    return added != 0 && bits == target ? .arm : nil
  }
}

// Read-only session tap. Do not consume keyboard events or read typed text.
final class ModifierMonitor {
  private var port: CFMachPort?
  // A non-modifier may already be down when the chord starts (including
  // when switching shortcuts). Query only the current state, never characters.
  private static func otherKeyDown() -> Bool {
    (0...127).contains { code in
      !(kVK_RightCommand...kVK_Function).contains(code)
        && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(code))
    }
  }
  var enabled: Bool {
    guard let port, CFMachPortIsValid(port) else { return false }
    return CGEvent.tapIsEnabled(tap: port)
  }
  private let target: UInt32
  private let handle: (UInt32, Bool, TimeInterval) -> Void
  init?(target: UInt32, _ handle: @escaping (UInt32, Bool, TimeInterval) -> Void) {
    self.handle = handle
    self.target = target
    let mask = [CGEventType.flagsChanged, .keyDown, .keyUp].reduce(CGEventMask(0)) {
      $0 | (1 << $1.rawValue)
    }
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: mask,
        callback: { _, type, event, ptr in
          let monitor = Unmanaged<ModifierMonitor>.fromOpaque(ptr!).takeUnretainedValue()
          if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            monitor.handle(0, true, ProcessInfo.processInfo.systemUptime)
            if let port = monitor.port { CGEvent.tapEnable(tap: port, enable: true) }
          } else {
            let flags = UInt32(truncatingIfNeeded: event.flags.rawValue)
            let extra =
              type != .flagsChanged
              || event.getIntegerValueField(.keyboardEventKeycode) == kVK_CapsLock
              || (flags & PhysicalKeys.mask == monitor.target && ModifierMonitor.otherKeyDown())
            // NSEvent의 시각은 systemUptime과 같은 초 단위다. 시각 없는 이벤트는 지금으로 본다.
            let time = NSEvent(cgEvent: event)?.timestamp ?? 0
            monitor.handle(flags, extra, time > 0 ? time : ProcessInfo.processInfo.systemUptime)
          }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
      let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
    else { return nil }
    port = tap
    CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    guard enabled else { stop(); return nil }
  }

  func stop() {
    if let port { CFMachPortInvalidate(port) }
    port = nil
  }
  deinit { stop() }
}
