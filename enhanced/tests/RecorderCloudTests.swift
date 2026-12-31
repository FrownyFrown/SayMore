// Recorder를 통과하는 ElevenLabs 통합 시험. 가짜 서버는 CloudTests.swift의 것을 쓰고
// 로컬 인식은 tests/fake_engine이 대신한다. 연결 모듈만의 시험은 CloudTests.swift에 있다.
// 실행: scripts/test.sh recorder-<묶음>
import AVFoundation
import AppKit
import Combine
import CryptoKit
import Foundation
import SwiftUI

private let cloudText = "유아이 클라우드"  // 치환 뒤 "UI 클라우드"

@MainActor private var problems: [String] = []
@MainActor private var failed = 0
@MainActor private var base = URL(fileURLWithPath: "/")

@MainActor private func check(_ good: Bool, _ message: @autoclosure () -> String) {
  if !good { problems.append(message()) }
}

/// 가짜 엔진이 받은 받아쓰기 한 번. start부터 finish까지. 소리는 바이트 수와 해시로 비교한다.
struct Heard {
  var meeting = false
  var bytes = 0
  var hash = ""
  var finished = false
  func matches(_ sound: Data) -> Bool {
    bytes == sound.count && hash == SHA256.hash(data: sound).map { String(format: "%02x", $0) }.joined()
  }
}

// Render.swift도 실제 상태 문구를 만들 때 쓴다.
@MainActor final class Rig {
  let server = FakeServer()
  let library: Library
  let r: Recorder
  private(set) var pasted: [String] = []  // simulation에서는 last에 넣는 것이 글자 입력이다
  private var watch: AnyCancellable?
  private var skip = 0

  /// endpoint와 key를 따로 주지 않으면 가짜 서버와 가짜 키를 쓴다.
  init(
    _ root: URL, endpoint: URL? = nil, key: String? = fakeKey,
    before: (Library) throws -> Void = { _ in }, adjust: (Recorder) -> Void = { _ in }
  ) {
    setenv("SAYMORE_FAKE_KEY", fakeKey, 1)  // 가짜 엔진이 받은 줄에서 찾는다. 파일에는 남기지 않는다.
    library = Library(support: root.appending(path: "support"), docs: root.appending(path: "docs"))
    try! library.prepare()
    try! before(library)
    server.onCommit = { peer, _ in peer.text(cloudText) }
    r = Recorder(library, simulation: true)
    r.simulatedCloud = key.map { ($0, endpoint ?? server.url) }
    adjust(r)
    watch = r.$last.dropFirst().sink { [weak self] text in
      // 취소 후 idle에서 복사용으로만 보관한 원문은 입력으로 세지 않는다.
      if self?.r.phase == .finishing { self?.pasted.append(text) }
    }
    r.launch()
    check(
      wait { r.prefs.always ? r.status == "모델 로드됨" : r.bridge == nil && r.status == "쓸 때 로드" },
      "준비되지 않음: \(r.status) \(r.message)")
    mark()
  }

  @discardableResult func wait(_ seconds: Double = 5, _ ready: () -> Bool = { false }) -> Bool {
    let end = uptime + seconds
    while !ready() && uptime < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    return ready()
  }

  private var lines: [[String: Any]] {
    let text = (try? String(contentsOf: library.support.appending(path: "engine.jsonl"), encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap {
      try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
  }
  /// 이후 확인은 여기서부터 일어난 일만 본다.
  func mark() {
    pasted = []
    skip = lines.count
  }
  var ops: [String] { lines.dropFirst(skip).compactMap { $0["op"] as? String } }
  var heard: [Heard] {
    var result: [Heard] = []
    for line in lines.dropFirst(skip) {
      switch line["op"] as? String {
      case "start": result.append(Heard(meeting: line["meeting"] as? Bool ?? false))
      case "audio" where !result.isEmpty:
        result[result.count - 1].bytes = line["bytes"] as? Int ?? 0
        result[result.count - 1].hash = line["sha256"] as? String ?? ""
      case "finish" where !result.isEmpty: result[result.count - 1].finished = true
      default: break
      }
    }
    return result
  }

  func feed(_ sound: Data) {
    for start in stride(from: 0, to: sound.count, by: 1_600) {
      do { try r.ingest(sound.subdata(in: start..<min(sound.count, start + 1_600))) } catch {
        return check(false, "ingest 실패 \(error)")
      }
    }
  }
  func begin(_ meeting: Bool = false) {
    r.request(meeting)
    check(r.phase == (meeting ? .meeting : .short), "녹음이 시작되지 않음: \(r.phase) \(r.message)")
  }
  /// 종료하고 끝까지 기다린 뒤, 두 번째 입력이 없는지 조금 더 본다.
  func end(_ extra: Double = 0.2) {
    r.stop()
    check(wait { r.phase == .idle }, "끝나지 않음: \(r.phase) \(r.status) \(r.message)")
    wait(extra)
  }
  func dictate(_ take: Data) {
    mark()
    begin()
    feed(take)
    end()
  }

  /// earlier는 앞서 다시 인식해 화면에 남아 있는 녹음.
  func expectLocal(_ take: Data, after earlier: [Data] = []) {
    let done = heard.filter(\.finished)
    check(done.count == 1, "로컬 인식 \(done.count)회 (기대 1회)")
    let got = done.last ?? Heard()
    check(got.bytes == take.count, "로컬이 받은 소리 \(got.bytes)바이트 (기대 \(take.count))")
    check(got.matches(take), "로컬이 받은 소리의 내용이 녹음과 다름")
    let text = (earlier + [take]).map { "UI 로컬 \($0.count)바이트" }.joined(separator: "\n")
    check(pasted == [text], "입력 \(pasted) (기대: 로컬 결과 1회)")
  }
  func expectCloud(_ text: String = "UI 클라우드") {
    check(pasted == [text], "입력 \(pasted) (기대: \(text) 1회)")
    check(!ops.contains("start") && !ops.contains("load"), "ElevenLabs로 끝났는데 로컬 엔진을 씀 (명령 \(ops.count)개)")
  }
  func expectConnections(_ count: Int) {
    let actual = server.connections
    check(actual == count, "접속 \(actual)회 (기대 \(count)회)")
  }
  func flag(_ name: String, _ on: Bool = true) {
    let file = library.support.appending(path: name)
    if on { try! Data().write(to: file) } else { try? FileManager.default.removeItem(at: file) }
  }
  func close() {
    for text in [r.message, r.status, r.cloudStatus, r.last] {
      check(!text.contains(fakeKey) && !text.contains("SERVER_DETAIL_"), "화면 문구에 키나 서버 문자열이 있음")
    }
    r.sleep("quit")
    server.stop()
  }
}

/// 실제 설정 창. 포인터를 움직이지 않고 버튼과 입력칸을 쓴다.
@MainActor final class Screen {
  let window: SettingsWindow
  init(_ r: Recorder) {
    // 이 값이 없으면 SwiftUI가 버튼 목록을 만들지 않는다.
    NSApp.perform(
      NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true,
      with: "AXEnhancedUserInterface")
    window = SettingsWindow(r, keys: ShortcutController(r, register: { _, _ in {} }))
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
    window.orderBack(nil)
    window.contentView!.layoutSubtreeIfNeeded()
  }
  /// 확인 창이 떠 있으면 그 안에서 찾는다. SwiftUI 요소는 NSAccessibilityProtocol로 변환되지 않아 이름으로 부른다.
  func press(_ title: String) -> Bool {
    func get(_ item: NSObject, _ name: String) -> Any? {
      let call = NSSelectorFromString(name)
      return item.responds(to: call) ? item.perform(call)?.takeUnretainedValue() : nil
    }
    func find(_ item: NSObject) -> NSObject? {
      if get(item, "accessibilityRole") as? String == "AXButton",
        get(item, "accessibilityLabel") as? String == title
      { return item }
      return (get(item, "accessibilityChildren") as? [NSObject] ?? []).lazy.compactMap(find).first
    }
    guard let button = find(window.attachedSheet ?? window) else { return false }
    button.perform(NSSelectorFromString("accessibilityPerformPress"))
    return true
  }
  var keyField: NSSecureTextField? {
    func find(_ view: NSView) -> NSSecureTextField? {
      view as? NSSecureTextField ?? view.subviews.lazy.compactMap(find).first
    }
    return find(window.contentView!)
  }
  func enterKey(_ key: String) -> Bool {
    guard let field = keyField, window.makeFirstResponder(field),
      let editor = field.currentEditor() as? NSTextView
    else { return false }
    editor.insertText(key, replacementRange: editor.selectedRange())
    editor.insertNewline(nil)
    return true
  }
}

@MainActor private func test(_ name: String, _ body: (URL) -> Void) {
  Cloud.connectTimeout = 3
  Cloud.commitTimeout = 3
  problems = []
  let begun = Date()
  body(base.appending(path: UUID().uuidString))
  print("\(problems.isEmpty ? "통과" : "실패") \(name) (\(String(format: "%.2f초", Date().timeIntervalSince(begun))))")
  problems.forEach { print("  - \($0)") }
  if !problems.isEmpty { failed += 1 }
}

// MARK: - 끊김과 지연

@MainActor private func disconnects() {
  let take = sound(3)
  test("성공하면 로컬 엔진을 켜지 않고 한 번만 입력") { root in
    let rig = Rig(root)
    rig.dictate(take)
    rig.expectCloud()
    rig.expectConnections(1)
    check(rig.server.peek { $0.audio == take } == true, "서버가 받은 소리가 녹음과 다름")
    rig.close()
  }
  test("녹음 도중 끊김, 다음 받아쓰기는 다시 접속") { root in
    let rig = Rig(root)
    rig.server.onAudio = { if $0.audio.count > second { $0.drop() } }
    rig.begin()
    rig.feed(take.prefix(2 * second))
    check(rig.wait { rig.server.peek { $0.ended } == true }, "서버가 끊지 않음")
    rig.wait(0.3)
    check(rig.r.phase == .short, "끊긴 뒤 녹음이 멈춤: \(rig.r.phase)")
    rig.feed(take.subdata(in: 2 * second..<take.count))
    rig.end()
    rig.expectLocal(take)
    rig.expectConnections(1)
    rig.server.queue.sync { rig.server.onAudio = { _ in } }
    rig.dictate(take)
    rig.expectCloud()
    rig.expectConnections(2)
    rig.close()
  }
  test("종료 직후 끊김") { root in
    let rig = Rig(root)
    rig.server.onCommit = { peer, _ in peer.drop() }
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(1)
    rig.close()
  }
  test("접속 거부") { root in
    let closed = FakeServer()
    closed.stop()
    let rig = Rig(root, endpoint: closed.url)
    let begun = Date()
    rig.dictate(take)
    print("  접속 거부부터 입력까지 \(String(format: "%.2f초", Date().timeIntervalSince(begun)))")
    rig.expectLocal(take)
    rig.close()
  }
  test("접속 응답 없음") { root in
    Cloud.connectTimeout = 0.3
    let rig = Rig(root)
    rig.server.onOpen = { _ in }
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(1)
    rig.close()
  }
  test("확정 응답 초과, 전환 뒤 늦은 확정은 무시") { root in
    Cloud.commitTimeout = 0.3
    let rig = Rig(root)
    let server = rig.server
    server.onCommit = { peer, _ in
      // 앞은 로컬이 인식하는 동안, 뒤는 로컬 결과를 입력한 뒤에 도착한다.
      for delay in [0.9, 1.8] { server.later(delay) { peer.text("늦은 문장") } }
    }
    rig.flag("engine-slow")
    rig.begin()
    rig.feed(take)
    rig.end(1)
    rig.expectLocal(take)
    rig.expectConnections(1)
    rig.close()
  }
  test("ElevenLabs 결과가 비면 로컬로 한 번 더, 로컬도 비면 알림") { root in
    let rig = Rig(root)
    rig.server.onCommit = { peer, _ in peer.text("") }
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(1)
    rig.flag("engine-empty")
    rig.dictate(take)
    rig.expectConnections(2)
    check(rig.pasted.isEmpty && rig.r.notice == .empty, "입력 \(rig.pasted), 알림 \(String(describing: rig.r.notice))")
    rig.close()
  }
}

// MARK: - 거절

@MainActor private func rejections() {
  let take = sound(1)
  let refusals: [(String, (Peer) -> Void)] = [
    ("quota_exceeded", { $0.start(); $0.fail("quota_exceeded"); $0.shut(1008) }),
    ("HTTP 402", { $0.http(402) }),
    ("auth_error", { $0.start(); $0.fail("auth_error"); $0.shut(1008) }),
    ("HTTP 401", { $0.http(401) }),
  ]
  for (name, refuse) in refusals {
    test("\(name) 뒤 접속 0회, reconnectCloud 뒤 다시 접속") { root in
      let rig = Rig(root)
      rig.server.onOpen = refuse
      rig.dictate(take)
      rig.expectLocal(take)
      rig.expectConnections(1)
      check(rig.r.notice == .cloud, "알약 알림이 없음: \(String(describing: rig.r.notice))")
      let guide = name == "quota_exceeded" || name == "HTTP 402" ? "한도" : "키를 확인"
      check(rig.r.cloudStatus.contains(guide), "상태 문구 \(rig.r.cloudStatus)")
      check(rig.r.prefs.useCloud, "사용자가 고른 엔진이 바뀜")
      rig.server.queue.sync { rig.server.onOpen = { $0.start() } }
      rig.dictate(take)
      rig.expectLocal(take)
      rig.expectConnections(1)
      rig.r.reconnectCloud()
      rig.dictate(take)
      rig.expectCloud()
      rig.expectConnections(2)
      rig.close()
    }
  }
  test("한도 소진은 정한 시간이 지나면 스스로 다시 접속") { root in
    check(Recorder.quotaPause == 3600, "기본값 \(Recorder.quotaPause)초")
    defer { Recorder.quotaPause = 3600 }
    Recorder.quotaPause = 1.5
    let rig = Rig(root)
    rig.server.onOpen = { $0.http(402) }
    rig.dictate(take)
    rig.server.queue.sync { rig.server.onOpen = { $0.start() } }
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(1)
    rig.wait(1.5)
    rig.dictate(take)
    rig.expectCloud()
    rig.expectConnections(2)
    rig.close()
  }
}

// MARK: - 취소

@MainActor private func cancels() {
  let take = sound(2)
  test("ElevenLabs 녹음을 취소해도 켜 둔 로컬 엔진은 그대로") { root in
    let rig = Rig(root, adjust: { $0.prefs.always = true })
    let pid = rig.r.bridge?.pid
    rig.begin()
    rig.feed(take)
    rig.r.cancel()
    rig.wait(0.5)
    check(pid != nil && rig.r.bridge?.pid == pid && rig.r.status == "모델 로드됨", "엔진이 다시 시작됨")
    check(!rig.r.canRetry && rig.pasted.isEmpty, "취소한 녹음이 남음")
    rig.close()
  }
  test("로컬 인식 중에도 메뉴로 취소, 회의에는 취소가 없음") { root in
    let rig = Rig(root, key: nil)
    let delegate = Delegate()
    delegate.r = rig.r
    delegate.keys = ShortcutController(rig.r, register: { _, _ in {} })
    let menu = NSMenu()
    menu.addItem(withTitle: "", action: #selector(Delegate.cancel), keyEquivalent: "")
    @MainActor func shown() -> Bool {
      delegate.menuNeedsUpdate(menu)
      return !menu.items[0].isHidden
    }
    rig.flag("engine-slow")
    check(!shown(), "쉬는 동안 취소가 보임")
    rig.begin()
    check(shown(), "녹음 중 취소가 숨겨짐")
    rig.feed(take)
    rig.r.stop()
    check(rig.wait { rig.ops.contains("finish") } && rig.r.phase == .finishing, "인식 중이 아님")
    check(shown(), "인식 중 취소가 숨겨짐")
    delegate.cancel()
    rig.wait(1.3)
    check(rig.r.phase == .idle && rig.pasted.isEmpty && !rig.r.canRetry, "취소 뒤 \(rig.r.phase), 입력 \(rig.pasted)")
    rig.begin(true)
    check(!shown(), "회의 중 취소가 보임")
    rig.feed(take)
    rig.r.stop()
    check(rig.r.phase == .finishing && !shown(), "회의를 마치는 중 취소가 보임")
    check(rig.wait { rig.r.phase == .idle }, "회의가 끝나지 않음")
    rig.close()
  }
  for finishing in [false, true] {
    test(finishing ? "확정을 기다리다 취소" : "녹음 중 취소") { root in
      let rig = Rig(root)
      let server = rig.server
      server.onCommit = { peer, _ in server.later(0.3) { peer.text("늦은 문장") } }
      rig.begin()
      rig.feed(take)
      if finishing { rig.r.stop() }
      let ready = rig.wait { server.peek { finishing ? $0.commits.count == 1 : $0.audio.count > 0 } == true }
      check(ready, "서버가 소리나 확정 요청을 받지 못함")
      rig.r.cancel()
      rig.wait(0.8)
      check(rig.r.phase == .idle && rig.pasted.isEmpty, "취소 뒤 \(rig.r.phase), 입력 \(rig.pasted)")
      check(!rig.r.canRetry, "취소한 녹음을 다시 인식할 수 있음")
      check(!rig.ops.contains("start"), "취소했는데 로컬 인식을 시작함")
      check(server.peek { $0.ended } == true, "취소 뒤에도 연결이 남아 있음")
      // 취소한 소리가 다음 받아쓰기에 섞이지 않는다.
      server.queue.sync { server.onOpen = { $0.http(503) } }
      let next = sound(1.3)
      rig.dictate(next)
      rig.expectLocal(next)
      rig.expectConnections(2)
      rig.close()
    }
  }
}

// MARK: - 녹음 중 로컬로 변경

@MainActor private func switches() {
  let take = sound(2)
  let actions: [(String, String, (Recorder) -> Void)] = [
    ("로컬로 변경", "로컬로 인식합니다. API 키는 저장되어 있습니다.", { $0.prefs.useCloud = false }),
    ("키 삭제", "API 키가 없어 로컬로 인식합니다.", { $0.deleteCloudKey() }),
  ]
  for (name, status, act) in actions {
    for finishing in [false, true] {
      test("\(finishing ? "확정을 기다리다" : "녹음 중") \(name): 전송을 멈추고 전체를 로컬로") { root in
        let rig = Rig(root)
        let server = rig.server
        server.onCommit = { peer, _ in server.later(0.3) { peer.text("늦은 문장") } }
        rig.begin()
        rig.feed(take)
        if finishing { rig.r.stop() }
        check(
          rig.wait { server.peek { finishing ? $0.commits.count == 1 : $0.audio == take } == true },
          "서버가 소리나 확정 요청을 받지 못함")
        act(rig.r)
        check(rig.r.cloudStatus == status, "상태 문구 \(rig.r.cloudStatus)")
        check(rig.wait(1) { server.peek { $0.ended } == true }, "연결이 남아 있음")
        if !finishing { rig.feed(take) }
        rig.end(0.5)
        check(server.peek { $0.audio.count } == take.count, "바꾼 뒤에도 소리를 보냄")
        rig.expectLocal(finishing ? take : take + take)
        rig.expectConnections(1)
        check(rig.r.notice == nil && rig.r.message.isEmpty, "알림이 뜸: \(rig.r.message)")
        rig.close()
      }
    }
  }
}

// MARK: - 잠자기와 마이크 변경

@MainActor private func interruptions() {
  let take = sound(2)
  let causes: [(String, String, (Recorder) -> Void, (Recorder) -> Void)] = [
    ("잠자기", "잠자기나 화면 잠금", { $0.sleep("lock") }, { $0.wake("lock") }),
    ("마이크 변경", "마이크가 변경", { $0.deviceChanged() }, { _ in }),
  ]
  for (name, guide, act, back) in causes {
    for stage in ["녹음 중", "확정 대기 중", "로컬 인식 중"] {
      test("\(stage) \(name): 녹음을 남겨 다시 인식") { root in
        let rig = Rig(root)
        let server = rig.server
        server.onCommit = { peer, _ in
          if stage == "로컬 인식 중" { peer.drop() } else { server.later(0.3) { peer.text("늦은 문장") } }
        }
        rig.flag("engine-slow", stage == "로컬 인식 중")
        rig.begin()
        rig.feed(take)
        if stage != "녹음 중" { rig.r.stop() }
        check(
          rig.wait {
            stage == "로컬 인식 중" ? rig.ops.contains("finish")
              : server.peek { stage == "녹음 중" ? $0.audio == take : $0.commits.count == 1 } == true
          }, "\(stage) 상태가 되지 않음")
        act(rig.r)
        check(rig.r.message.contains(guide) && rig.r.message.contains("다시 인식"), "안내 \(rig.r.message)")
        back(rig.r)
        check(rig.r.notice == .failure, "돌아온 뒤 알림이 없음")
        rig.wait(1.2)
        check(rig.r.phase == .idle && rig.pasted.isEmpty && rig.r.canRetry, "멈춘 뒤 \(rig.r.phase), 입력 \(rig.pasted), canRetry \(rig.r.canRetry)")
        rig.flag("engine-slow", false)
        rig.mark()
        rig.r.retryFailed()
        check(rig.wait { rig.r.phase == .idle && !rig.pasted.isEmpty }, "다시 인식이 끝나지 않음: \(rig.r.message)")
        rig.expectLocal(take)
        check(!rig.r.canRetry, "성공한 녹음이 남음")
        rig.close()
      }
    }
  }
  test("다시 인식하는 중 잠자기: 녹음은 한 건만 남음") { root in
    let rig = Rig(root, key: nil)
    rig.begin()
    rig.feed(take)
    rig.r.deviceChanged()
    rig.flag("engine-slow")
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { rig.ops.contains("finish") }, "다시 인식을 시작하지 않음")
    rig.r.sleep("lock")
    rig.r.wake("lock")
    rig.flag("engine-slow", false)
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { rig.r.phase == .idle && !rig.pasted.isEmpty }, "다시 인식이 끝나지 않음")
    rig.expectLocal(take)
    check(!rig.r.canRetry, "같은 녹음이 두 번 보관됨")
    rig.close()
  }
  test("마이크 형식이 바뀐 실제 경로: 그 전의 소리를 남기고 안내") { root in
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let changed = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let rig = Rig(root, key: nil, adjust: { $0.simulatedFormat = format })
    rig.begin()
    for source in [format, format, format, format, changed] {
      let block = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4_800)!
      block.frameLength = 4_800
      rig.r.mic?.receive(block)
    }
    check(rig.wait { rig.r.phase == .idle }, "멈추지 않음")
    check(rig.r.message.contains("마이크가 변경"), "안내 \(rig.r.message)")
    check(rig.r.canRetry, "녹음을 잃음")
    rig.close()
  }
  test("0.3초보다 짧은 녹음은 실패해도 남기지 않음") { root in
    let rig = Rig(root, key: nil)
    let brief = sound(0.3)
    check(brief.count == Recorder.keepMinimum, "기준 \(Recorder.keepMinimum)바이트")
    for (keep, take) in [(false, brief.dropLast(2)), (true, brief)] {
      for act in [{ $0.deviceChanged() }, { $0.sleep("lock"); $0.wake("lock") }] as [(Recorder) -> Void] {
        rig.begin()
        rig.feed(Data(take))
        act(rig.r)
        check(rig.r.canRetry == keep, "\(take.count)바이트: canRetry \(rig.r.canRetry)")
        check(rig.r.message.contains("녹음은 남아") == keep, "안내 \(rig.r.message)")
        rig.r.discardFailed()
      }
      rig.flag("engine-fail")
      rig.dictate(Data(take))
      rig.flag("engine-fail", false)
      check(rig.r.canRetry == keep && rig.r.notice == .failure, "엔진 실패 뒤 canRetry \(rig.r.canRetry)")
    }
    rig.close()
  }
  test("앱 종료와 회의 중 잠자기는 받아쓰기 녹음을 남기지 않음") { root in
    let rig = Rig(root, key: nil)
    rig.begin(true)
    rig.feed(take)
    rig.r.sleep("lock")
    check(rig.r.phase == .paused && !rig.r.canRetry && rig.r.message.isEmpty, "회의 \(rig.r.phase) \(rig.r.message)")
    rig.r.wake("lock")
    check(rig.r.notice == nil, "회의에 받아쓰기 알림이 뜸")
    rig.r.stop()
    check(rig.wait { rig.r.phase == .idle }, "회의가 끝나지 않음")
    rig.begin()
    rig.feed(take)
    rig.r.sleep("quit")
    check(!rig.r.canRetry, "종료할 때 녹음을 남김")
    rig.close()
  }
}

// MARK: - 실패한 녹음 여러 건

@MainActor private func retries() {
  @MainActor func failing(_ root: URL, _ takes: [Data]) -> Rig {
    let rig = Rig(root, key: nil)
    rig.flag("engine-fail")
    for take in takes { rig.dictate(take) }
    rig.flag("engine-fail", false)
    return rig
  }
  @MainActor func retry(_ rig: Rig) {
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { rig.r.phase == .idle }, "다시 인식이 끝나지 않음")
  }
  let long = sound(3), short = sound(1)
  test("재시도에도 사전을 한 번만 적용") { root in
    let rig = failing(root, [short])
    rig.flag("engine-rules")
    rig.r.prefs.rules = ["유아이": "유아이X", "A": "B", "B": "C"]
    retry(rig)
    check(rig.r.last == "유아이X B 32000바이트", "재시도 치환 횟수")
    rig.close()
  }
  test("두 번 연속 실패하면 오래된 것부터 하나씩") { root in
    let rig = failing(root, [long, short])
    retry(rig)
    rig.expectLocal(long)
    check(rig.r.canRetry && rig.r.message.contains("1건"), "남은 녹음 안내 \(rig.r.message)")
    retry(rig)
    rig.expectLocal(short, after: [long])
    check(!rig.r.canRetry, "모두 성공했는데 canRetry가 켜져 있음")
    rig.close()
  }
  test("다시 인식한 결과는 이어 붙이고, 새 받아쓰기는 새 결과로 바꿈") { root in
    let rig = failing(root, [long, short, long])
    retry(rig)
    rig.flag("engine-empty")
    retry(rig)  // 빈 결과가 끼어도 앞의 결과는 남는다
    rig.flag("engine-empty", false)
    retry(rig)
    rig.expectLocal(long, after: [long])
    rig.dictate(short)
    rig.expectLocal(short)
    retry(rig)
    rig.expectLocal(short)
    rig.r.deliver("새 받아쓰기", trusted: true) { true }
    check(rig.r.last == "새 받아쓰기", "실제 입력 경로의 결과 \(rig.r.last)")
    rig.close()
  }
  for marker in ["engine-empty", "engine-fail"] {
    test("다시 인식이 \(marker == "engine-empty" ? "비어도" : "실패해도") 버리지 않고 다음 녹음으로") { root in
      let rig = failing(root, [long, short])
      rig.flag(marker)
      retry(rig)
      check(rig.pasted.isEmpty && rig.r.canRetry, "입력 \(rig.pasted), canRetry \(rig.r.canRetry)")
      check(rig.r.message.contains("녹음은 남아 있습니다"), "안내 \(rig.r.message)")
      rig.flag(marker, false)
      retry(rig)
      rig.expectLocal(short)
      retry(rig)
      rig.expectLocal(long, after: [short])
      check(!rig.r.canRetry, "모두 성공했는데 canRetry가 켜져 있음")
      rig.close()
    }
  }
  test("보관 한도를 넘으면 오래된 것을 지우고 알림") { root in
    check(Recorder.keepLimit == 60 * 60 * second, "기본 한도 \(Recorder.keepLimit)")
    let limit = Recorder.keepLimit
    defer { Recorder.keepLimit = limit }
    Recorder.keepLimit = long.count + short.count
    let rig = failing(root, [long, short])
    check(!rig.r.message.contains("지웠습니다"), "한도 안인데 지움: \(rig.r.message)")
    rig.flag("engine-fail")
    rig.dictate(short)
    rig.flag("engine-fail", false)
    check(rig.r.message.contains("오래된 녹음 1건은 지웠습니다"), "안내 \(rig.r.message)")
    for earlier in [[], [short]] {
      retry(rig)
      rig.expectLocal(short, after: earlier)
    }
    check(!rig.r.canRetry, "지운 녹음이 남음")
    rig.close()
  }
  test("버리기는 다시 인식한 순서와 관계없이 가장 오래된 하나만") { root in
    let rig = failing(root, [long, short])
    let first = rig.r.oldestFailed
    check(first?.seconds == 3, "가장 오래된 녹음 \(String(describing: first))")
    // 다시 인식이 실패하면 가장 오래된 녹음이 목록 맨 뒤로 간다.
    rig.flag("engine-fail")
    retry(rig)
    rig.flag("engine-fail", false)
    check(rig.r.oldestFailed?.at == first?.at, "오래된 순서가 바뀜")
    rig.mark()
    rig.r.discardFailed()
    check(rig.r.canRetry && rig.r.oldestFailed?.seconds == 1, "다른 녹음을 버림")
    check(rig.r.message == "녹음 1건을 버렸습니다. 남은 녹음은 1건입니다.", "안내 \(rig.r.message)")
    check(rig.pasted.isEmpty && !rig.ops.contains("start"), "버리면서 인식함")
    retry(rig)
    rig.expectLocal(short)
    rig.r.discardFailed()  // 남은 녹음이 없으면 아무 일도 없다
    check(!rig.r.canRetry && !rig.r.message.contains("버렸습니다"), "안내 \(rig.r.message)")
    rig.close()
  }
  test("한도를 넘으면 다시 인식에 실패한 것이라도 가장 오래된 녹음을 지움") { root in
    let limit = Recorder.keepLimit
    defer { Recorder.keepLimit = limit }
    Recorder.keepLimit = long.count + short.count
    let rig = failing(root, [long, short])
    rig.flag("engine-fail")
    retry(rig)
    rig.dictate(short)
    rig.flag("engine-fail", false)
    for earlier in [[], [short]] {
      retry(rig)
      rig.expectLocal(short, after: earlier)
    }
    check(!rig.r.canRetry, "가장 오래된 녹음이 남음")
    rig.close()
  }
  test("다시 인식하는 중에는 버리지 않음") { root in
    let rig = failing(root, [short])
    rig.flag("engine-slow")
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { rig.ops.contains("finish") }, "다시 인식을 시작하지 않음")
    rig.r.discardFailed()
    check(rig.r.canRetry, "인식 중인 녹음을 버림")
    check(rig.wait { rig.r.phase == .idle }, "끝나지 않음")
    rig.expectLocal(short)
    rig.close()
  }
  test("화면의 버리기는 확인한 뒤에만 버림") { root in
    let rig = failing(root, [long, short])
    let screen = Screen(rig.r)
    defer { screen.window.close() }
    rig.wait(0.3)
    for (answer, seconds) in [("취소", 3), ("버리기", 1)] {
      check(screen.press("버리기"), "버리기 버튼이 없음")
      check(rig.wait { screen.window.attachedSheet != nil }, "확인 창이 뜨지 않음")
      check(rig.r.oldestFailed?.seconds == 3, "확인하기 전에 버림")
      check(screen.press(answer), "확인 창에 \(answer) 버튼이 없음")
      check(rig.wait { screen.window.attachedSheet == nil }, "확인 창이 닫히지 않음")
      rig.wait(0.1)
      check(rig.r.canRetry && rig.r.oldestFailed?.seconds == seconds, "\(answer) 뒤 \(String(describing: rig.r.oldestFailed))")
    }
    rig.close()
  }
  for cloud in [true, false] {
    test("소리 없이 끝내면 \(cloud ? "ElevenLabs" : "로컬")에서 바로 빈 결과") { root in
      let rig = Rig(root, key: cloud ? fakeKey : nil)
      rig.server.onOpen = { _ in }
      rig.begin()
      rig.r.stop()
      check(rig.wait(0.1) { rig.r.phase == .idle } && rig.r.notice == .empty, "바로 끝나지 않음: \(rig.r.phase)")
      rig.wait(0.3)
      check(!rig.ops.contains("finish") && (!cloud || !rig.ops.contains("start")), "로컬 인식을 실행함 \(rig.ops)")
      check(!rig.r.canRetry && rig.pasted.isEmpty, "빈 녹음을 남김")
      rig.server.queue.sync { rig.server.onOpen = { $0.start() } }
      rig.dictate(short)
      if cloud { rig.expectCloud() } else { rig.expectLocal(short) }
      rig.close()
    }
  }
}

// MARK: - 로컬 엔진 실패

@MainActor private func engineFailures() {
  let take = sound(3)
  test("로컬까지 실패한 뒤 retryFailed로 전체 복구") { root in
    let rig = Rig(root)
    rig.server.onOpen = { $0.http(503) }
    rig.flag("engine-fail")
    rig.dictate(take)
    check(rig.pasted.isEmpty && rig.r.canRetry, "실패 뒤 입력 \(rig.pasted), canRetry \(rig.r.canRetry)")
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { rig.ops.contains("finish") }, "다시 인식을 시작하지 않음")
    check(rig.wait { rig.r.phase == .idle && rig.r.canRetry }, "다시 실패한 녹음을 잃음")
    rig.flag("engine-fail", false)
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { !rig.pasted.isEmpty && rig.r.phase == .idle }, "다시 인식이 끝나지 않음: \(rig.r.message)")
    rig.wait(0.2)
    rig.expectLocal(take)
    check(!rig.r.canRetry, "성공한 뒤에도 canRetry가 켜져 있음")
    rig.expectConnections(1)
    rig.close()
  }
  test("ElevenLabs로 녹음하는 중 로컬 엔진이 죽어도 녹음 유지") { root in
    let rig = Rig(root, adjust: { $0.prefs.always = true })
    rig.begin()
    rig.feed(take.prefix(second))
    rig.flag("engine-die")
    let marker = rig.library.support.appending(path: "engine-die").path
    check(rig.wait { !FileManager.default.fileExists(atPath: marker) }, "가짜 엔진이 죽지 않음")
    rig.wait(0.3)
    check(rig.r.phase == .short, "녹음이 멈춤: \(rig.r.phase) \(rig.r.message)")
    rig.feed(take.subdata(in: second..<take.count))
    rig.end()
    check(rig.pasted == ["UI 클라우드"], "입력 \(rig.pasted)")
    check(rig.server.peek { $0.audio == take } == true, "서버가 받은 소리가 녹음과 다름")
    rig.close()
  }
}

@MainActor private func engineLimits() {
  let take = sound(1)
  test("로컬 엔진이 멈추면 제한 시간 뒤 정리하고 다시 인식") { root in
    check(Recorder.localLimit == 180, "기본 제한 \(Recorder.localLimit)초")
    defer { Recorder.localLimit = 180 }
    // 추론 도중 멈춘 엔진처럼 SIGTERM에 반응하지 않게 한다. 파이썬은 시작할 때 이 파일을 읽는다.
    let site = root.appending(path: "site")
    try! FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
    try! Data("import signal\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\n".utf8)
      .write(to: site.appending(path: "sitecustomize.py"))
    setenv("PYTHONPATH", site.path, 1)
    let rig = Rig(root, key: nil, adjust: { $0.prefs.always = true })
    unsetenv("PYTHONPATH")
    guard let pid = rig.r.bridge?.pid else { return check(false, "엔진이 없음") }
    kill(pid, SIGSTOP)  // 이 시험이 띄운 가짜 엔진
    Recorder.localLimit = 0.5
    rig.begin()
    rig.feed(take)
    rig.r.stop()
    rig.wait(1)
    check(rig.r.phase == .finishing, "녹음 길이를 더하지 않고 끊음")
    check(rig.wait(2) { rig.r.phase == .idle }, "제한 시간이 지나도 끝나지 않음")
    check(rig.r.canRetry && rig.r.notice == .failure, "녹음을 잃음")
    check(rig.r.message == "로컬 인식이 너무 오래 걸려 멈췄습니다. 녹음은 남아 있습니다. ‘다시 인식’을 누르세요.", "안내 \(rig.r.message)")
    Recorder.localLimit = 180
    rig.mark()
    rig.r.retryFailed()
    check(rig.wait { rig.r.phase == .idle && !rig.pasted.isEmpty }, "다시 인식이 끝나지 않음: \(rig.r.message)")
    rig.expectLocal(take)
    check(!rig.r.canRetry && rig.r.bridge?.pid != pid, "멈춘 엔진을 다시 씀")
    check(kill(pid, 0) == 0, "SIGTERM만으로 끝나 강제 종료를 확인하지 못함")
    let gone = rig.wait(7) { kill(pid, 0) != 0 }
    check(gone, "멈춘 엔진이 남아 있음")
    if !gone { kill(pid, SIGKILL) }
    rig.close()
  }
  test("다시 인식도 제한하고 녹음은 한 건만 남김, 끝난 인식과 회의는 끊지 않음") { root in
    defer { Recorder.localLimit = 180 }
    let rig = Rig(root, key: nil, adjust: { $0.prefs.useCloud = false })
    rig.begin()
    rig.feed(take)
    rig.r.deviceChanged()
    rig.flag("engine-slow")
    Recorder.localLimit = -0.5
    rig.r.retryFailed()
    check(rig.wait { rig.r.phase == .idle } && rig.r.canRetry, "다시 인식을 끊지 않음: \(rig.r.message)")
    check(rig.r.message.contains("너무 오래"), "안내 \(rig.r.message)")
    rig.r.discardFailed()
    check(!rig.r.canRetry, "같은 녹음이 두 번 보관됨")
    Recorder.localLimit = 0.5  // 1초 걸리는 인식보다 길고, 끝난 뒤에는 남지 않는다
    rig.dictate(take)
    rig.wait(1)
    rig.expectLocal(take)
    check(rig.r.message.isEmpty && !rig.r.canRetry, "끝난 인식을 끊음: \(rig.r.message)")
    Recorder.localLimit = -100
    rig.begin(true)
    rig.feed(take)
    rig.end()
    check(rig.r.message == "녹음과 전사록을 저장했습니다.", "회의를 끊음: \(rig.r.message)")
    rig.close()
  }
}

// MARK: - 설정, 단어, 치환

@MainActor private func settings() {
  let take = sound(1)
  test("옛 설정 파일은 ElevenLabs, 고른 엔진은 새 Recorder에서도 유지") { root in
    let old: [String: Any] = [
      "dictation": ["code": 40, "modifiers": 2048], "always": false, "minutes": 42,
      "selected": ["인물/가.md"], "keywords": false, "sounds": false, "livePreview": true,
      "previewMigrated": true, "rules": ["유아이": "UI", "파이썬": "Python"],
    ]
    var saved: [String: Any] = [:]
    @MainActor func run(_ cloud: Bool, first: Bool = false, then next: (Recorder) -> Void = { _ in }) {
      let rig = Rig(
        root,
        before: { if first { try JSONSerialization.data(withJSONObject: old).write(to: $0.config) } })
      check(rig.r.prefs.useCloud == cloud, "useCloud \(rig.r.prefs.useCloud) (기대 \(cloud))")
      rig.dictate(take)
      if cloud { rig.expectCloud() } else { rig.expectLocal(take) }
      rig.expectConnections(cloud ? 1 : 0)
      next(rig.r)
      saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: rig.library.config)) as? [String: Any]) ?? [:]
      let kept = saved.filter { old[$0.key] != nil }
      check(NSDictionary(dictionary: kept).isEqual(to: old), "설정 값이 바뀜: \(kept)")
      rig.close()
    }
    run(true, first: true) { $0.prefs.useCloud = false }
    run(false) { $0.prefs.useCloud = true }
    run(true)
  }
  test("읽지 못하는 설정 파일은 로컬로 시작하고 원본을 보존") { root in
    let broken = Data("{\"engine\":\"local\",\"minutes\":".utf8)
    let rig = Rig(root, before: { try broken.write(to: $0.config) })
    check(!rig.r.prefs.useCloud && rig.r.message.contains("설정 파일을 읽지 못해"), "안내 \(rig.r.message)")
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(0)
    rig.r.prefs.minutes = 42
    let kept = (try? FileManager.default.contentsOfDirectory(
      at: rig.library.support, includingPropertiesForKeys: nil))?
      .filter { $0.lastPathComponent.hasPrefix("preferences 손상") } ?? []
    check(kept.count == 1 && (try? Data(contentsOf: kept[0])) == broken, "보존한 원본 \(kept.count)건")
    rig.close()
    let next = Rig(root)
    check(!next.r.prefs.useCloud && next.r.prefs.minutes == 42 && next.r.message.isEmpty, "다시 켠 뒤 설정이나 안내가 다름")
    next.close()
  }
  test("손상된 설정을 새로 저장할 공간이 없으면 원본을 두고, 다음에도 로컬") { root in
    let library = Library(support: root.appending(path: "support"), docs: root.appending(path: "docs"))
    let broken = Data("{\"engine\":\"local\",".utf8)
    try! library.prepare()
    try! broken.write(to: library.config)
    signal(SIGXFSZ, SIG_IGN)
    var limit = rlimit()
    getrlimit(RLIMIT_FSIZE, &limit)
    var full = rlimit(rlim_cur: 0, rlim_max: limit.rlim_max)
    setrlimit(RLIMIT_FSIZE, &full)
    let first = Recorder(library, simulation: true)
    setrlimit(RLIMIT_FSIZE, &limit)
    check(!first.prefs.useCloud && first.message.contains("설정 저장 실패"), "안내 \(first.message)")
    let files = try! FileManager.default.contentsOfDirectory(atPath: library.support.path)
    check(files.filter { $0.hasPrefix("preferences") } == ["preferences.json"], "남은 파일 \(files)")
    check((try? Data(contentsOf: library.config)) == broken, "원본이 바뀜")
    let next = Recorder(library, simulation: true)
    check(!next.prefs.useCloud && next.message.contains("설정 파일을 읽지 못해"), "다음 실행 \(next.message)")
    let after = Recorder(library, simulation: true)
    check(!after.prefs.useCloud && after.message.isEmpty, "저장된 뒤 \(after.message)")
  }
  test("보관한 원본만 있고 설정이 없으면 첫 실행이 아니라 로컬") { root in
    let rig = Rig(
      root, before: { try Data("{".utf8).write(to: $0.support.appending(path: "preferences 손상 2026.json")) })
    check(!rig.r.prefs.useCloud && rig.r.message.contains("설정 파일을 읽지 못해"), "안내 \(rig.r.message)")
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(0)
    rig.close()
    let next = Recorder(rig.library, simulation: true)
    check(!next.prefs.useCloud && next.message.isEmpty, "다시 켠 뒤 \(next.message)")
  }
  test("단어 힌트가 거절되면 상태에만 적음") { root in
    let rig = Rig(
      root,
      before: { try "가나\n".write(to: $0.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8) })
    rig.server.onTerms = {
      $0.send(["message_type": "keyterms_update_rejected", "reason": "SERVER_DETAIL_", "detail": "SERVER_DETAIL_"])
    }
    rig.dictate(take)
    rig.expectCloud()
    check(rig.r.cloudStatus == "사용 가능 · 단어 목록이 거절되어 적용되지 않았습니다.", "상태 \(rig.r.cloudStatus)")
    check(rig.r.notice == nil, "알림이 뜸")
    rig.server.queue.sync { rig.server.onTerms = { _ in } }
    rig.dictate(take)
    check(rig.r.cloudStatus == "사용 가능", "받아들인 뒤 상태 \(rig.r.cloudStatus)")
    rig.close()
  }
  test("키가 없으면 로컬, 빈 키는 저장하지 않음") { root in
    let rig = Rig(root, key: nil)
    rig.dictate(take)
    rig.expectLocal(take)
    check(!rig.r.hasCloudKey, "키가 없는데 hasCloudKey가 켜져 있음")
    rig.r.simulatedCloud = (fakeKey, rig.server.url)
    check(rig.r.hasCloudKey && !rig.r.saveCloudKey(" \n"), "빈 키를 저장함")
    rig.r.deleteCloudKey()
    check(!rig.r.hasCloudKey, "삭제한 뒤에도 hasCloudKey가 켜져 있음")
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(0)
    rig.close()
  }
  for words in ["", "세이모어, SDK\n"] {
    test(words.isEmpty ? "키워드가 비면 힌트 없음, 치환은 적용" : "힌트는 키워드 파일의 단어만, 치환은 적용") { root in
      let rig = Rig(
        root,
        before: { try words.write(to: $0.context.appending(path: "키워드.txt"), atomically: true, encoding: .utf8) },
        adjust: { $0.prefs.rules = ["유아이": "UI", "에스디케이": "SDK키트"] })
      rig.server.onCommit = { peer, _ in peer.text("유아이 에스디케이") }
      rig.dictate(take)
      rig.expectCloud("UI SDK키트")
      let sent = rig.server.peek { ($0.terms, $0.libraries.count) }
      check(sent?.0 == (words.isEmpty ? [] : [["세이모어", "SDK"]]), "보낸 힌트 \(String(describing: sent))")
      check(sent?.1 == 0, "추가 단어를 보냄")
      rig.close()
    }
  }
}

// MARK: - 키 저장소. 실제 키체인 대신 아래 대체품을 쓴다.

private final class FakeKeys: @unchecked Sendable {
  private let lock = NSLock()
  private var value: KeyStore.Reading
  private var refusing = false
  private var delay = 0.0
  private(set) var calledOnMain = false
  init(_ value: KeyStore.Reading) { self.value = value }

  private func access<T>(_ body: () -> T) -> T {
    if Thread.isMainThread { calledOnMain = true }
    Thread.sleep(forTimeInterval: lock.withLock { delay })
    return lock.withLock(body)
  }
  func set(_ value: KeyStore.Reading? = nil, refusing: Bool = false, delay: Double = 0) {
    lock.withLock {
      if let value { self.value = value }
      self.refusing = refusing
      self.delay = delay
    }
  }
  var stored: String? {
    lock.withLock { if case .key(let key) = value { return key } else { return nil } }
  }
  var store: KeyStore {
    KeyStore(
      read: { self.access { self.value } },
      save: { key in
        self.access {
          if !self.refusing { self.value = .key(key) }
          return !self.refusing
        }
      },
      delete: {
        self.access {
          if !self.refusing { self.value = .missing }
          return !self.refusing
        }
      })
  }
}

@MainActor private func keychain() {
  let take = sound(1)
  @MainActor func rig(_ root: URL, _ keys: FakeKeys) -> Rig {
    let rig = Rig(root, key: "unused", adjust: { $0.keyStore = keys.store })
    return rig
  }
  @MainActor func expectKey(_ rig: Rig) {
    check(rig.server.peek { $0.headers["xi-api-key"] } == fakeKey, "저장소의 키로 접속하지 않음")
  }
  test("앱을 켤 때 읽은 키로 접속, 확인 전후의 상태") { root in
    let keys = FakeKeys(.key(fakeKey))
    let rig = rig(root, keys)
    check(rig.wait { rig.r.cloudStatus == "저장됨, 첫 받아쓰기 때 확인" }, "확인 전 상태 \(rig.r.cloudStatus)")
    rig.dictate(take)
    rig.expectCloud()
    expectKey(rig)
    check(rig.r.cloudStatus == "사용 가능", "확인 뒤 상태 \(rig.r.cloudStatus)")
    check(!keys.calledOnMain, "메인 스레드에서 키체인을 읽음")
    rig.close()
  }
  test("키 없음과 읽기 실패를 구분하고, 다시 연결하면 다시 읽음") { root in
    let keys = FakeKeys(.missing)
    let rig = rig(root, keys)
    check(rig.wait { rig.r.cloudStatus == "API 키가 없어 로컬로 인식합니다." }, "키 없음 상태 \(rig.r.cloudStatus)")
    check(!rig.r.hasCloudKey, "키가 없는데 hasCloudKey가 켜져 있음")
    keys.set(.failed)
    rig.r.reconnectCloud()
    check(rig.wait { rig.r.cloudStatus.contains("읽지 못해") && rig.r.hasCloudKey }, "읽기 실패 상태 \(rig.r.cloudStatus)")
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(0)
    keys.set(.key(fakeKey))
    rig.r.reconnectCloud()
    check(rig.wait { rig.r.cloudStatus.hasPrefix("저장됨") }, "다시 읽지 않음: \(rig.r.cloudStatus)")
    rig.dictate(take)
    rig.expectCloud()
    expectKey(rig)
    rig.close()
  }
  test("저장은 메인 스레드를 막지 않고, 앞뒤 공백을 뺀 키로 접속") { root in
    let keys = FakeKeys(.missing)
    let rig = rig(root, keys)
    check(rig.wait { !rig.r.hasCloudKey }, "준비되지 않음")
    keys.set(delay: 0.5)
    let begun = uptime
    check(rig.r.saveCloudKey(" \(fakeKey)\n"), "저장을 받지 않음")
    check(uptime - begun < 0.2, "저장이 메인 스레드를 막음")
    check(!rig.r.hasCloudKey && rig.r.cloudStatus.contains("저장하고 있습니다"), "저장 중 상태 \(rig.r.cloudStatus)")
    rig.r.reconnectCloud()  // 저장 결과를 버리지 않는다
    check(rig.wait { rig.r.hasCloudKey }, "저장이 끝나지 않음")
    check(keys.stored == fakeKey && !keys.calledOnMain, "저장한 값이나 스레드가 다름")
    rig.dictate(take)
    rig.expectCloud()
    expectKey(rig)
    rig.close()
  }
  for cloud in [true, false] {
    test("화면은 저장이 끝난 뒤에만 저장됨으로 표시 (\(cloud ? "ElevenLabs" : "로컬") 선택)") { root in
      let keys = FakeKeys(.missing)
      let rig = rig(root, keys)
      rig.r.prefs.useCloud = cloud
      rig.r.tab = .settings
      check(rig.wait { !rig.r.cloudStatus.contains("확인하고") }, "준비되지 않음")
      let screen = Screen(rig.r)
      defer { screen.window.close() }
      rig.wait(0.3)
      for refusing in [true, false] {
        keys.set(refusing: refusing, delay: 0.4)
        rig.r.message = "이전 안내"
        // 실패한 뒤에는 남아 있는 키를 그대로 다시 저장한다.
        check(refusing ? screen.enterKey(fakeKey) : screen.press("저장"), "키 입력칸이나 저장 버튼이 없음")
        check(rig.wait(0.3) { rig.r.cloudStatus == "API 키를 저장하고 있습니다." }, "저장 중 상태 \(rig.r.cloudStatus)")
        check(rig.r.message.isEmpty && !rig.r.hasCloudKey, "저장이 끝나기 전 안내 \(rig.r.message)")
        check(rig.wait { rig.r.cloudStatus != "API 키를 저장하고 있습니다." }, "저장이 끝나지 않음")
        let done = cloud ? "저장됨, 첫 받아쓰기 때 확인" : "로컬로 인식합니다. API 키는 저장되어 있습니다."
        let expected = refusing ? "API 키를 저장하지 못했습니다. 다시 시도하세요." : done
        check(rig.r.cloudStatus == expected, "끝난 뒤 상태 \(rig.r.cloudStatus)")
        check(rig.r.message == (refusing ? expected : ""), "끝난 뒤 안내 \(rig.r.message)")
        rig.wait(0.2)
        check(screen.keyField?.stringValue == (refusing ? fakeKey : ""), "\(refusing ? "실패했는데 지움" : "저장했는데 남음")")
        check(keys.stored == (refusing ? nil : fakeKey), "저장한 값이 다름")
      }
      rig.close()
    }
  }
  let late: [(String, (Peer) -> Void)] = [
    ("거절", { $0.fail("auth_error"); $0.shut(1008) }),
    ("한도 소진", { $0.fail("quota_exceeded"); $0.shut(1008) }),
    ("성공", { $0.text(cloudText) }),
  ]
  for (name, answer) in late {
    test("기다리는 중 키를 바꾸면 옛 키의 \(name)은 새 키에 적용하지 않음") { root in
      let keys = FakeKeys(.key("old-key"))
      let rig = rig(root, keys)
      let server = rig.server
      check(rig.wait { rig.r.cloudStatus.hasPrefix("저장됨") }, "준비되지 않음")
      server.onCommit = { peer, _ in server.later(0.5) { answer(peer) } }
      rig.begin()
      rig.feed(take)
      rig.r.stop()
      check(rig.wait { server.peek { $0.commits.count == 1 } == true }, "확정 요청이 없음")
      _ = rig.r.saveCloudKey(fakeKey)
      check(rig.wait(0.3) { keys.stored == fakeKey && rig.r.cloudStatus.hasPrefix("저장됨") }, "저장이 늦음")
      check(rig.wait { rig.r.phase == .idle } && rig.pasted.count == 1, "입력 \(rig.pasted)")
      check(rig.r.cloudStatus == "저장됨, 첫 받아쓰기 때 확인", "새 키의 상태 \(rig.r.cloudStatus)")
      check(rig.r.notice == nil, "옛 키의 알림이 뜸")
      server.queue.sync {
        server.onCommit = { peer, _ in
          peer.text(peer.headers["xi-api-key"] == fakeKey ? cloudText : "옛 키로 접속")
        }
      }
      rig.dictate(take)
      rig.expectCloud()
      rig.expectConnections(2)
      rig.close()
    }
  }
  test("저장 실패를 알리고 전에 쓰던 키를 유지") { root in
    let keys = FakeKeys(.key(fakeKey))
    let rig = rig(root, keys)
    check(rig.wait { rig.r.cloudStatus.hasPrefix("저장됨") }, "준비되지 않음")
    keys.set(refusing: true)
    _ = rig.r.saveCloudKey("다른 키")
    check(rig.wait { rig.r.cloudStatus.contains("저장하지 못했습니다") }, "상태 \(rig.r.cloudStatus)")
    check(rig.r.message.contains("저장하지 못했습니다"), "안내 \(rig.r.message)")
    rig.dictate(take)
    rig.expectCloud()
    expectKey(rig)
    rig.close()
  }
  test("삭제 실패를 알리고 그동안 접속하지 않으며, 다시 삭제할 수 있음") { root in
    let keys = FakeKeys(.key(fakeKey))
    let rig = rig(root, keys)
    check(rig.wait { rig.r.hasCloudKey && rig.r.cloudStatus.hasPrefix("저장됨") }, "준비되지 않음")
    keys.set(refusing: true, delay: 0.5)
    let begun = uptime
    rig.r.deleteCloudKey()
    check(uptime - begun < 0.2 && !rig.r.hasCloudKey, "삭제가 메인 스레드를 막거나 키를 계속 씀")
    check(rig.wait { rig.r.cloudStatus.contains("삭제하지 못했습니다") }, "상태 \(rig.r.cloudStatus)")
    check(rig.r.message.contains("삭제하지 못했습니다") && rig.r.hasCloudKey, "안내 \(rig.r.message)")
    rig.dictate(take)
    rig.expectLocal(take)
    rig.expectConnections(0)
    keys.set()
    rig.r.deleteCloudKey()
    check(rig.wait { rig.r.cloudStatus == "API 키가 없어 로컬로 인식합니다." }, "상태 \(rig.r.cloudStatus)")
    check(keys.stored == nil && !rig.r.hasCloudKey && !keys.calledOnMain, "삭제한 키가 남음")
    rig.close()
  }
  test("키 없음·읽기 실패·차단으로 시작부터 로컬일 때 상태 변화마다 한 번 알리고 trace에 남김") { root in
    let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
    block.frameLength = 4_800
    for n in 0..<4_800 { block.floatChannelData![0][n] = 0.25 * sin(Float(n) * 0.05) }
    let keys = FakeKeys(.missing)
    let rig = rig(root, keys)
    rig.r.simulatedFormat = format
    check(rig.wait { rig.r.cloudStatus == "API 키가 없어 로컬로 인식합니다." }, "초기 상태 \(rig.r.cloudStatus)")

    @MainActor func runOnce() {
      rig.begin()
      for _ in 0..<10 {
        rig.r.mic?.receive(block)
        rig.wait(0.02)
      }
      rig.end()
    }
    @MainActor func latestFallback() -> String? {
      let folders = ((try? FileManager.default.contentsOfDirectory(
        at: rig.library.diagnostics, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent.hasPrefix("dictation-") }
        .sorted { $0.lastPathComponent > $1.lastPathComponent }
      guard let folder = folders.first,
        let trace = (try? JSONSerialization.jsonObject(
          with: Data(contentsOf: folder.appending(path: "trace.json"))) as? [String: Any]),
        let recognition = trace["recognition"] as? [String: Any]
      else { return nil }
      return recognition["fallback"] as? String
    }

    runOnce()
    check(rig.r.notice == .cloud, "키 없음 첫 알림이 없음: \(String(describing: rig.r.notice))")
    check(latestFallback() == "no_key", "키 없음 trace fallback: \(String(describing: latestFallback()))")

    runOnce()
    check(rig.r.notice == nil, "같은 키 없음 상태에서 다시 알림: \(String(describing: rig.r.notice))")
    check(latestFallback() == "no_key", "키 없음 두 번째 trace fallback")

    keys.set(.failed)
    rig.r.reconnectCloud()
    check(rig.wait { rig.r.cloudStatus.contains("읽지 못해") }, "읽기 실패 상태")
    runOnce()
    check(rig.r.notice == .cloud, "읽기 실패 첫 알림이 없음: \(String(describing: rig.r.notice))")
    check(latestFallback() == "key_failed", "읽기 실패 trace fallback: \(String(describing: latestFallback()))")

    runOnce()
    check(rig.r.notice == nil, "같은 읽기 실패 상태에서 다시 알림")

    keys.set(.key(fakeKey))
    rig.r.reconnectCloud()
    check(rig.wait { rig.r.cloudStatus.hasPrefix("저장됨") }, "키 복구 대기")
    rig.server.onOpen = { $0.http(401) }
    runOnce()
    check(rig.r.notice == .cloud, "차단 첫 알림이 없음")
    check(latestFallback() == "blocked", "차단 trace fallback")
    runOnce()
    check(rig.r.notice == nil, "같은 차단 상태에서 다시 알림")
    check(latestFallback() == "blocked", "차단 유지 trace fallback")
    rig.close()
  }
}

// MARK: - 회의

@MainActor private func meetings() {
  let take = sound(3)
  for cloud in [true, false] {
    test("회의는 엔진 설정이 \(cloud ? "ElevenLabs여도" : "로컬이어도") 접속 0회") { root in
      let rig = Rig(root, adjust: { $0.prefs.useCloud = cloud })
      rig.begin(true)
      rig.feed(take)
      rig.wait(0.3)
      rig.end()
      rig.expectConnections(0)
      let heard = rig.heard
      check(heard.count == 1 && heard[0].meeting && heard[0].matches(take), "회의 소리가 로컬에 그대로 가지 않음")
      check(rig.r.transcript == "UI 로컬 \(take.count)바이트\n", "전사록 \(rig.r.transcript)")
      check(rig.pasted.isEmpty, "회의 결과를 입력함 \(rig.pasted)")
      check(rig.library.recentMeetings().count == 1, "저장된 회의가 1건이 아님")
      rig.close()
    }
  }
}

// MARK: - 키 노출. 표준 출력과 오류 출력은 test.sh가 검사한다.

@MainActor private func keyExposure() {
  let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
  let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
  block.frameLength = 4_800
  for n in 0..<4_800 { block.floatChannelData![0][n] = 0.25 * sin(Float(n) * 0.05) }

  let cases: [(String, String?, String?, (FakeServer) -> Void)] = [
    ("성공", nil, nil, { _ in }),
    ("미등록 오류", "temporary", "unknown", { $0.onAudio = { $0.fail("REVIEW_MARK") } }),
    ("HTTP 503", "temporary", "http_503", { $0.onOpen = { $0.http(503) } }),
    ("HTTP 402", "quota", "http_402", { $0.onOpen = { $0.http(402) } }),
    ("HTTP 401 본문에 키", "blocked", "http_401", { $0.onOpen = { $0.http(401, body: fakeKey) } }),
    ("오류 설명에 키", "blocked", "auth_error", {
      $0.onAudio = {
        $0.send(["message_type": "auth_error", "error": "invalid \(fakeKey)"])
        $0.shut(1008, fakeKey)
      }
    }),
  ]
  for (name, fallback, expectedError, setup) in cases {
    let cloud = fallback == nil
    test("\(name): 진단은 녹음 전체와 결과를 남기고 키는 없음") { root in
      let rig = Rig(root, adjust: {
        $0.simulatedFormat = format
        $0.prefs.useCloud = true  // 설정 파일도 검사하도록 한 번 저장한다
      })
      setup(rig.server)
      rig.begin()
      for _ in 0..<20 {
        rig.r.mic?.receive(block)
        rig.wait(0.02)
      }
      rig.end()
      let expected = cloud ? "UI 클라우드" : nil
      check(rig.pasted.count == 1 && (expected == nil || rig.pasted == [expected!]), "입력 \(rig.pasted)")
      check(rig.server.peek { $0.headers["xi-api-key"] } == fakeKey, "서버가 가짜 키를 받지 못함")

      let folders = ((try? FileManager.default.contentsOfDirectory(
        at: rig.library.diagnostics, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.lastPathComponent.hasPrefix("dictation-") }
      check(folders.count == 1, "진단 기록 \(folders.count)건 (기대 1건)")
      if let folder = folders.first {
        let trace = (try? JSONSerialization.jsonObject(
          with: Data(contentsOf: folder.appending(path: "trace.json"))) as? [String: Any]) ?? [:]
        let recognition = trace["recognition"] as? [String: Any]
        check(recognition?["output"] as? String == rig.pasted.last, "진단의 최종문이 입력과 다름")
        check(recognition?["engine"] as? String == (cloud ? "elevenlabs" : "local"), "진단의 엔진이 다름")
        check(recognition?["fallback"] as? String == fallback, "진단의 전환 이유가 \(fallback ?? "없음")이 아님")
        check(recognition?["cloudError"] as? String == expectedError, "진단의 서버 오류 유형이 \(expectedError ?? "없음")이 아님")
        check((recognition?["raw"] as? String)?.hasPrefix("유아이") == true, "진단에 치환 전 원문이 없음")
        let wav = (try? Data(contentsOf: folder.appending(path: "mono16k.wav"))) ?? Data()
        let pcm = wav.range(of: Data("data".utf8)).map { Data(wav[($0.upperBound + 4)...]) } ?? Data()
        let same = cloud ? rig.server.peek { $0.audio == pcm } == true : rig.heard.last?.matches(pcm) == true
        check(!pcm.isEmpty && same, "인식한 소리가 진단 녹음 \(pcm.count)바이트와 다름")
      }
      rig.close()
      rig.wait(0.2)

      var files = 0
      for case let file as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! {
        guard let data = try? Data(contentsOf: file) else { continue }
        files += 1
        check(data.range(of: Data(fakeKey.utf8)) == nil, "\(file.lastPathComponent)에 키가 있음")
      }
      let names = ["preferences.json", "engine.jsonl"].map { rig.library.support.appending(path: $0).path }
      check(files > 0 && names.allSatisfy(FileManager.default.fileExists), "검사할 설정이나 엔진 입력이 없음")
    }
  }
}

// MARK: - 내장 마이크

/// 장치 대신 쓰는 값. 내장 마이크의 소리는 CMSampleBuffer로, 기본 입력의 소리는 PCM 버퍼로 넣는다.
@MainActor private final class FakeMics {
  struct Refused: Error {}
  static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
  var list = [InputCandidate(id: "in", builtIn: true, source: nil, suspended: false)]
  var lid = false
  var looked = 0
  var opened: [String] = []
  var changed: () -> Void = {}
  var refuse: Set<String> = []
  var delay = 0.0
  var tail = false

  var seam: MicSeam {
    MicSeam(
      devices: { self.looked += 1; return self.list },
      lidClosed: { self.lid },
      open: { id, changed in
        let name = id ?? "system"
        self.opened.append(name)
        if self.refuse.contains(name) { throw Refused() }
        Thread.sleep(forTimeInterval: self.delay)
        self.changed = changed
        return id == nil ? Self.format : nil
      },
      close: { mic in
        if self.tail, mic.kind == .builtIn { mic.receive(micSample(48_000, 1, 0.25)) }
      })
  }
}

@MainActor private func microphones() {
  @MainActor func rig(_ root: URL, _ mics: FakeMics, on: Bool = true) -> Rig {
    Rig(root, key: nil, adjust: {
      $0.micSeam = mics.seam
      $0.prefs.diagnosticsEnabled = true
      $0.prefs.useBuiltInMic = on
    })
  }
  @MainActor func speak(_ rig: Rig) {  // 기본 입력 0.1초
    let block = AVAudioPCMBuffer(pcmFormat: FakeMics.format, frameCapacity: 4_800)!
    block.frameLength = 4_800
    for n in 0..<4_800 { block.floatChannelData![0][n] = 0.25 }
    rig.r.mic?.receive(block)
  }
  @MainActor func finish(_ rig: Rig) -> [String: Any] {
    rig.end()
    let folder = ((try? FileManager.default.contentsOfDirectory(
      at: rig.library.diagnostics, includingPropertiesForKeys: nil)) ?? [])
      .first { $0.lastPathComponent.hasPrefix("dictation-") }
    let data = folder.flatMap { try? Data(contentsOf: $0.appending(path: "trace.json")) }
    return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
  }
  @MainActor func expect(_ trace: [String: Any], _ device: String, _ reason: String?) {
    check(
      trace["device"] as? String == device && trace["reason"] as? String == reason,
      "진단 \(String(describing: trace["device"])) \(String(describing: trace["reason"]))")
  }

  test("내장 마이크가 무음이면 기본 입력으로 다시 열고 앞 소리를 남김") { root in
    let mics = FakeMics()
    mics.tail = true
    let rig = rig(root, mics)
    rig.begin()
    rig.r.mic?.receive(micSample(48_000, 1, 0))
    check(rig.wait { mics.opened.count == 2 }, "다시 열지 않음: \(mics.opened)")
    check(mics.opened == ["in", "system"] && rig.r.phase == .short, "\(mics.opened) \(rig.r.phase)")
    speak(rig)
    let trace = finish(rig)
    let bytes = rig.heard.last?.bytes ?? 0  // 0.1초 셋: 무음, 닫으며 받은 소리, 기본 입력
    check(abs(bytes - 9_600) <= 640, "남은 소리 \(bytes)바이트")
    expect(trace, "default", "silent")
    check((trace["openMs"] as? [Int])?.count == 2, "여는 시간 \(String(describing: trace["openMs"]))")
    rig.close()
  }
  test("소리를 받기 전 세션 오류는 바로 다시 열고, 그 뒤 오류는 멈춤") { root in
    let mics = FakeMics()
    let rig = rig(root, mics)
    rig.begin()
    mics.changed()
    check(mics.opened == ["in", "system"] && rig.r.phase == .short, "\(mics.opened) \(rig.r.phase)")
    speak(rig)
    expect(finish(rig), "default", "session_error")
    rig.begin()
    mics.changed()
    for _ in 0..<4 { speak(rig) }  // 0.3초 이상이어야 보관한다
    mics.changed()
    check(rig.r.phase == .idle && rig.r.message.contains("마이크가 변경") && rig.r.canRetry, "\(rig.r.message)")
    check(mics.opened.count == 4, "되풀이해 열음: \(mics.opened)")
    rig.close()
  }
  test("소리를 받은 뒤 세션 오류는 다시 열지 않음") { root in
    let mics = FakeMics()
    let rig = rig(root, mics)
    rig.begin()
    for _ in 0..<5 { rig.r.mic?.receive(micSample(48_000, 1, 0.25)) }
    mics.changed()
    check(rig.r.phase == .idle && rig.r.canRetry && mics.opened == ["in"], "\(rig.r.phase) \(mics.opened)")
    rig.close()
  }
  test("다시 연 기본 입력까지 실패하면 한 번만 시도") { root in
    let mics = FakeMics()
    mics.refuse = ["system"]
    let rig = rig(root, mics)
    rig.begin()
    mics.changed()
    rig.wait(0.3)
    check(rig.r.phase == .idle && rig.r.notice == .failure, "\(rig.r.phase) \(rig.r.message)")
    check(mics.opened == ["in", "system"], "\(mics.opened)")
    rig.close()
  }
  test("3채널이면 죽지 않고 기본 입력으로 다시 엶") { root in
    let mics = FakeMics()
    let rig = rig(root, mics)
    rig.begin()
    rig.r.mic?.receive(micSample(48_000, 3, 0.25))
    check(rig.wait(1) { mics.opened.count == 2 }, "다시 열지 않음")
    speak(rig)
    expect(finish(rig), "default", "format")
    rig.close()
  }
  test("녹음 중 덮개를 닫으면 멈추고 녹음을 보관") { root in
    let mics = FakeMics()
    let rig = rig(root, mics)
    rig.begin()
    for _ in 0..<5 { rig.r.mic?.receive(micSample(48_000, 1, 0.25)) }
    rig.wait(0.2)
    check(rig.r.phase == .short, "덮개를 닫기 전에 멈춤")
    mics.lid = true
    check(rig.wait(1) { rig.r.phase == .idle }, "멈추지 않음")
    check(rig.r.message.contains("마이크가 변경") && rig.r.canRetry, "\(rig.r.message)")
    rig.close()
  }
  for (name, reason, on, prepare): (String, String, Bool, (FakeMics) -> Void) in [
    ("장치 없음", "no_device", true, { $0.list = [] }),
    ("스위치 끔", "off", false, { _ in }),
    ("덮개 닫고 시작", "lid", true, { $0.lid = true }),
    ("열기 실패", "open_failed", true, { $0.refuse = ["in"] }),
  ] {
    test("\(name): 기본 입력으로 녹음하고 이유를 남김") { root in
      let mics = FakeMics()
      prepare(mics)
      let rig = rig(root, mics, on: on)
      rig.begin()
      check(mics.opened.last == "system" && rig.r.mic?.kind == .system, "\(mics.opened)")
      if !on { check(mics.looked == 0, "꺼져 있는데 장치를 찾음") }
      speak(rig)
      expect(finish(rig), "default", reason)
      rig.close()
    }
  }
  test("마이크가 늦게 열려도 짧게 누른 단축키는 손을 뗀 녹음") { root in
    let mics = FakeMics()
    mics.delay = 0.7
    let rig = rig(root, mics)
    let start = uptime
    rig.r.key(true, at: start)
    rig.r.key(false, at: start + 0.1)
    check(rig.r.handsFree && rig.r.phase == .short, "길게 누른 것으로 봄: \(rig.r.phase)")
    for _ in 0..<5 { rig.r.mic?.receive(micSample(48_000, 1, 0.25)) }
    let trace = finish(rig)
    expect(trace, "built_in", nil)
    check(((trace["openMs"] as? [Int])?.first ?? 0) >= 700, "여는 시간 \(String(describing: trace["openMs"]))")
    rig.close()
  }
}

// MARK: - 실행

/// 실패한 시험 수를 돌려준다. 가짜 키는 출력 검사를 위해 keyFile에만 적는다.
@MainActor func runRecorderTests(_ group: String, root: URL, keyFile: String) -> Int {
  setvbuf(stdout, nil, _IOLBF, 0)
  // 실제 엔진과 연결된 폴더에서 실행하면 모델이 켜지므로 먼저 확인한다.
  let engine = Bundle.main.resourceURL!.appending(path: "engine/worker.py")
  guard (try? String(contentsOf: engine, encoding: .utf8))?.contains("engine.jsonl") == true else {
    print("가짜 엔진이 아닙니다. scripts/test.sh로 실행하세요.")
    return 1
  }
  try! fakeKey.write(toFile: keyFile, atomically: true, encoding: .utf8)
  base = root
  DispatchQueue.global().asyncAfter(deadline: .now() + 55) {
    print("실패 \(group): 55초 안에 끝나지 않음")
    fflush(stdout)
    _exit(3)
  }
  let groups: [String: @MainActor () -> Void] = [
    "disconnect": disconnects, "reject": rejections, "cancel": cancels,
    "engine": { engineFailures(); engineLimits() },
    "settings": settings, "meeting": meetings, "key": keyExposure,
    "switch": switches, "interrupt": interruptions, "retry": retries, "keychain": keychain,
    "mic": microphones,
  ]
  guard let run = groups[group] else {
    print("모르는 묶음 \(group)")
    return 1
  }
  run()
  print("\(group): 실패 \(failed)건")
  return failed
}
