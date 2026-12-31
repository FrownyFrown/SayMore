import AppKit
import AVFoundation

enum PermissionState {
  case allowed, needed, denied

  static func microphone(_ status: AVAuthorizationStatus) -> Self {
    switch status {
    case .authorized: return .allowed
    case .denied, .restricted: return .denied
    default: return .needed
    }
  }

  var title: String {
    switch self {
    case .allowed: return "허용됨"
    case .needed: return "허용 필요"
    case .denied: return "거부됨"
    }
  }
}

enum Access: String {
  case microphone = "Microphone"
  case shortcut = "ListenEvent"
  case paste = "Accessibility"

  func open() {
    switch self {
    case .shortcut: _ = CGRequestListenEventAccess()
    case .paste:
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    case .microphone:
      if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
          guard !granted else { return }
          DispatchQueue.main.async { self.openSettings() }
        }
        return
      }
    }
    openSettings()
  }

  private func openSettings() {
    let path = "x-apple.systempreferences:com.apple.preference.security?Privacy_" + rawValue
    if let url = URL(string: path) { NSWorkspace.shared.open(url) }
  }
}

enum RecordingNotice: Equatable {
  case microphone, shortcut, paste, focus, empty, failure, cloud, retried, polish
  var label: String {
    switch self {
    case .microphone: return "녹음 불가 · 마이크 허용 필요"
    case .shortcut: return "단축키 감지 불가 · 입력 모니터링 필요"
    case .paste: return "전사 완료 · 자동 입력 권한 필요"
    case .focus: return "전사 완료 · 입력 위치 변경됨"
    case .empty: return "인식한 말이 없습니다"
    case .failure: return "녹음·전사 중단 · 상태 확인"
    case .cloud: return "ElevenLabs 사용 불가 · 로컬로 인식"
    case .retried: return "다시 인식 완료"
    case .polish: return "정돈 실패 · 원문 입력"
    }
  }
  var result: Bool { self == .paste || self == .focus || self == .retried }
}
