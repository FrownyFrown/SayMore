// Cloud.swift만으로 확인하는 시험. 기준은 설계 3.1, 4, 7장과 ElevenLabs 문서이다.
// 가짜 서버는 127.0.0.1의 자동 할당 포트만 쓴다. 실제 서버와 키체인은 쓰지 않는다.
// 실행: scripts/test.sh cloud-<묶음>
import CryptoKit
import Foundation
import Network

let fakeKey = "sk_fake_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
private let serverDetail = "SERVER_DETAIL_\(UInt32.random(in: 1...UInt32.max))"
let second = 32_000  // 16kHz, 16비트, 모노 1초의 바이트 수
private let minimumTail = 16_000  // 마지막 구간 0.5초
/// 시험의 제한 시간과 간격을 재는 시계. 제품과 같이 맥이 잠든 시간은 세지 않는다.
var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

// MARK: - 가짜 서버

final class Peer: @unchecked Sendable {
  let connection: NWConnection
  unowned let server: FakeServer
  var target = ""
  var headers: [String: String] = [:]
  var kinds: [String] = []  // 받은 메시지 종류. 순서 확인용
  var raw: [String] = []
  var audio = Data()
  var chunks: [Int] = []
  var arrivals: [TimeInterval] = []
  var commits: [Int] = []  // commit:true를 받은 시점의 누적 바이트
  var commitWasEmpty: [Bool] = []
  var terms: [[String]] = []
  var libraries: [(chunk: Int, words: [String])] = []
  var problems: [String] = []
  var beforeStart = 0
  var started = false
  var ended = false
  private var upgraded = false
  private var input: [UInt8] = []
  private var fragments: [UInt8] = []

  init(_ connection: NWConnection, _ server: FakeServer) {
    self.connection = connection
    self.server = server
  }

  func read() {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, end, error in
      if let data { self.input += data }
      if self.upgraded { self.frames() } else { self.request() }
      if end || error != nil { self.ended = true } else { self.read() }
    }
  }

  private func request() {
    guard target.isEmpty, let end = Data(input).range(of: Data("\r\n\r\n".utf8)) else { return }
    let lines = String(decoding: input[..<end.lowerBound], as: UTF8.self)
      .components(separatedBy: "\r\n")
    input.removeFirst(end.upperBound)
    let first = lines[0].split(separator: " ")
    target = first.count > 1 ? String(first[1]) : "?"
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] =
        line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    }
    server.onOpen(self)
  }

  private func frames() {
    while !ended, input.count >= 2 {
      let opcode = input[0] & 15
      let final = input[0] & 128 != 0
      var length = Int(input[1] & 127)
      var at = 2
      if length > 125 {
        let size = length == 126 ? 2 : 8
        guard input.count >= at + size else { return }
        length = input[at..<at + size].reduce(0) { $0 << 8 | Int($1) }
        at += size
      }
      guard input.count >= at + 4 + length else { return }
      let mask = Array(input[at..<at + 4])
      at += 4
      var body = Array(input[at..<at + length])
      for n in body.indices { body[n] ^= mask[n & 3] }
      input.removeFirst(at + length)
      switch opcode {
      case 0, 1, 2:
        fragments += body
        if final {
          message(fragments)
          fragments = []
        }
      case 8: ended = true
      case 9: frame(10, body)
      default: break
      }
    }
  }

  private func message(_ bytes: [UInt8]) {
    raw.append(String(decoding: bytes, as: UTF8.self))
    guard let json = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
      let kind = json["message_type"] as? String
    else { return problems.append("JSON이 아니거나 message_type이 없음") }
    kinds.append(kind)
    if !started { beforeStart += 1 }
    if kind == "update_keyterms" {
      guard let words = json["keyterms"] as? [String] else {
        return problems.append("update_keyterms에 keyterms 배열이 없음")
      }
      terms.append(words)
      server.onTerms(self)
      return
    }
    guard kind == "input_audio_chunk" else { return problems.append("문서에 없는 메시지 \(kind)") }
    guard let text = json["audio_base_64"] as? String, let sound = Data(base64Encoded: text),
      let commit = json["commit"] as? Bool, json["sample_rate"] as? Int == 16_000
    else { return problems.append("input_audio_chunk의 필수 필드가 잘못됨") }
    if let words = json["keyterm_library"] as? [String] { libraries.append((chunks.count, words)) }
    chunks.append(sound.count)
    arrivals.append(uptime)
    audio += sound
    server.onAudio(self)
    if commit {
      commits.append(audio.count)
      commitWasEmpty.append(sound.isEmpty)
      server.onCommit(self, commits.count)
    }
  }

  func accept() {
    guard !upgraded else { return }
    upgraded = true
    let seed = (headers["sec-websocket-key"] ?? "") + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    let answer = Data(Insecure.SHA1.hash(data: Data(seed.utf8))).base64EncodedString()
    write(
      Data(
        ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
          + "Sec-WebSocket-Accept: \(answer)\r\n\r\n").utf8))
  }

  func start() {
    accept()
    started = true
    send(["message_type": "session_started", "session_id": "fake", "config": [String: Any]()])
  }

  func send(_ json: [String: Any]) {
    frame(1, Array(try! JSONSerialization.data(withJSONObject: json)))
  }

  func text(_ value: String) { send(["message_type": "committed_transcript", "text": value]) }

  func fail(_ kind: String) { send(["message_type": kind, "error": serverDetail]) }

  func shut(_ code: Int, _ reason: String = "") {
    frame(8, [UInt8(code >> 8), UInt8(code & 255)] + Array(reason.utf8))
  }

  func http(_ status: Int, location: String? = nil, body: String = serverDetail) {
    let extra = location.map { "Location: \($0)\r\n" } ?? ""
    let head =
      "HTTP/1.1 \(status) Fake\r\n\(extra)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
    connection.send(
      content: Data((head + body).utf8), contentContext: .finalMessage,
      completion: .contentProcessed { _ in })
  }

  /// 닫힘 메시지 없이 연결을 끊는다.
  func drop() {
    ended = true
    connection.forceCancel()
  }

  private func frame(_ opcode: UInt8, _ body: [UInt8]) {
    var head: [UInt8] = [128 | opcode]
    if body.count < 126 {
      head.append(UInt8(body.count))
    } else if body.count < 65_536 {
      head += [126, UInt8(body.count >> 8), UInt8(body.count & 255)]
    } else {
      head.append(127)
      head += (0..<8).reversed().map { UInt8(truncatingIfNeeded: body.count >> ($0 * 8)) }
    }
    write(Data(head + body))
  }

  private func write(_ data: Data) {
    connection.send(content: data, completion: .contentProcessed { _ in })
  }
}

final class FakeServer: @unchecked Sendable {
  let queue = DispatchQueue(label: "fake-server")
  private let listener: NWListener
  private var peers: [Peer] = []
  let port: UInt16
  // 아래 동작은 모두 queue에서 실행한다. 접속 전에 정한다.
  var onOpen: (Peer) -> Void = { $0.start() }
  var onTerms: (Peer) -> Void = { _ in }
  var onAudio: (Peer) -> Void = { _ in }
  var onCommit: (Peer, Int) -> Void = { $0.text("문장\($1)") }

  init() {
    let options = NWParameters.tcp
    options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try! NWListener(using: options)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready, .failed: ready.signal()
      default: break
      }
    }
    var accept: ((NWConnection) -> Void)?
    listener.newConnectionHandler = { accept?($0) }
    listener.start(queue: queue)
    guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue, port > 0
    else { fatalError("가짜 서버를 열지 못했습니다") }
    self.port = port
    queue.sync {
      accept = { [unowned self] connection in
        let peer = Peer(connection, self)
        peers.append(peer)
        connection.start(queue: queue)
        peer.read()
      }
    }
  }

  var url: URL { URL(string: "ws://127.0.0.1:\(port)/v1/speech-to-text/realtime")! }

  /// 서버 상태를 안전하게 읽는다. 접속이 없었으면 nil.
  func peek<T>(_ body: (Peer) -> T) -> T? { queue.sync { peers.first.map(body) } }
  var connections: Int { queue.sync { peers.count } }
  func act(_ body: @escaping (Peer) -> Void) { queue.sync { peers.first.map(body) } }
  func later(_ seconds: Double, _ body: @escaping () -> Void) {
    queue.asyncAfter(deadline: .now() + seconds, execute: body)
  }

  func stop() {
    listener.cancel()
    queue.sync { peers.forEach { $0.connection.forceCancel() } }
  }
}

/// 묶어 두기만 하고 listen하지 않은 포트. 접속하면 항상 거부된다.
private final class RefusedPort {
  private let handle: Int32
  let url: URL
  init() {
    let handle = socket(AF_INET, SOCK_STREAM, 0)
    self.handle = handle
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(handle, $0, size) == 0 && getsockname(handle, $0, &size) == 0
      }
    }
    precondition(bound, "시험용 포트를 얻지 못했습니다")
    url = URL(string: "ws://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/")!
  }
  deinit { Darwin.close(handle) }
}

// MARK: - 시험 도구

private final class Outcome: @unchecked Sendable {
  var results: [Result<String, CloudFailure>] = []
  var offMain = false
}

private enum Kind: String { case temporary, quota, blocked }

@MainActor private var failures: [String] = []
@MainActor private var problemsInCase: [String] = []

@MainActor private func check(_ good: Bool, _ message: String) {
  if !good { problemsInCase.append(message) }
}

/// Recorder 역할. 소리를 모아 두고 짧은 간격으로 tick을 부른다.
@MainActor private final class Dictation {
  let cloud: Cloud
  let outcome = Outcome()
  var take: Data

  init(_ url: URL, _ take: Data = sound(1), first: [String] = [], library: [String] = []) {
    self.take = take
    let outcome = self.outcome
    cloud = Cloud(key: fakeKey, terms: (first: first, library: library), endpoint: url) {
      if !Thread.isMainThread { outcome.offMain = true }
      outcome.results.append($0)
    }
  }

  @discardableResult
  func run(_ seconds: Double, until ready: () -> Bool = { false }) -> Bool {
    let end = uptime + seconds
    while uptime < end {
      if ready() { return true }
      cloud.tick(take)
      // 3ms로 쉬면 타이머 병합으로 25ms, 느린 코어에서는 190ms까지 늘어나 긴 소리를 5초 안에 보내지 못한다.
      CFRunLoopRunInMode(.defaultMode, 0.0005, false)
    }
    return ready()
  }

  func finish() {
    cloud.tick(take)
    cloud.finish()
  }

  /// 결과를 기다린 뒤 조금 더 돌려 두 번째 호출이 없는지 본다.
  private func settle(_ limit: Double) -> Result<String, CloudFailure>? {
    run(limit) { !outcome.results.isEmpty }
    run(0.12)
    check(outcome.results.count == 1, "done 호출 \(outcome.results.count)회 (기대 1회)")
    check(!outcome.offMain, "done이 메인 스레드 밖에서 호출됨")
    return outcome.results.first
  }

  func expect(_ text: String, within limit: Double = 5) {
    guard let result = settle(limit) else { return }
    check(result == .success(text), "결과 \(result) (기대 \(text))")
  }

  /// 빈 확정이 섞이면 빈칸 개수는 설계에 없으므로 낱말만 비교한다.
  func expectWords(_ words: [String], within limit: Double = 5) {
    guard let result = settle(limit) else { return }
    guard case .success(let text) = result else { return check(false, "결과 \(result)") }
    check(text.split(separator: " ").map(String.init) == words, "결과 '\(text)' (기대 \(words))")
  }

  func expect(_ kind: Kind, within limit: Double = 5) {
    guard let result = settle(limit) else { return }
    guard case .failure(let failure) = result else {
      return check(false, "결과 \(result) (기대 \(kind.rawValue))")
    }
    let actual: Kind
    switch failure {
    case .temporary: actual = .temporary
    case .quota: actual = .quota
    case .blocked(let notice):
      actual = .blocked
      check(!notice.isEmpty, "blocked 안내문이 비어 있음")
      for (name, value) in [("키", fakeKey), ("서버 문자열", serverDetail), ("주소", "127.0.0.1")] {
        check(!notice.contains(value), "blocked 안내문에 \(name)가 들어 있음")
      }
    }
    check(actual == kind, "분류 \(actual.rawValue) (기대 \(kind.rawValue))")
  }
}

/// 위치마다 값이 달라 누락, 중복, 순서 바뀜이 모두 드러나는 큰 소리. quiet 구간(초)은 무음.
func sound(_ seconds: Double, quiet: [ClosedRange<Double>] = []) -> Data {
  let count = Int(seconds * 16_000)
  var state: UInt32 = 2_463_534_242
  var samples = [Int16](repeating: 0, count: count)
  for n in 0..<count {
    state ^= state << 13
    state ^= state >> 17
    state ^= state << 5
    let level = Int16(4_000 + Int(state % 8_000))
    samples[n] = state & 0x10000 == 0 ? level : -level
  }
  for range in quiet {
    for n in Int(range.lowerBound * 16_000)..<min(count, Int(range.upperBound * 16_000)) {
      samples[n] = 0
    }
  }
  return samples.withUnsafeBytes { Data($0) }
}

/// 받은 소리 = 넣은 소리 + (마지막 구간이 0.5초보다 짧을 때만) 무음.
@MainActor private func checkSound(_ server: FakeServer, _ take: Data) {
  guard let (audio, commits, problems) = server.peek({ ($0.audio, $0.commits, $0.problems) }) else {
    return check(false, "서버에 접속하지 않음")
  }
  check(problems.isEmpty, "메시지 형식: \(problems)")
  check(audio.prefix(take.count) == take, "받은 소리가 넣은 소리와 다름 (\(audio.count)/\(take.count)바이트)")
  let start = commits.dropLast().last ?? 0
  let expected = start + max(take.count - start, minimumTail)
  check(audio.count == expected, "받은 바이트 \(audio.count) (기대 \(expected))")
  check(audio.dropFirst(take.count).allSatisfy { $0 == 0 }, "덧붙인 소리가 무음이 아님")
  check(commits.last == audio.count, "마지막 확정 뒤에 소리가 더 옴")
}

@MainActor private func test(_ name: String, _ body: () -> Void) {
  Cloud.connectTimeout = 3
  Cloud.commitTimeout = 3
  Cloud.backlogLimit = 100_000_000
  Cloud.sendInterval = 0.001
  problemsInCase = []
  let begun = Date()
  body()
  let time = String(format: "%.2f초", Date().timeIntervalSince(begun))
  if problemsInCase.isEmpty { return print("통과 \(name) (\(time))") }
  print("실패 \(name) (\(time))")
  problemsInCase.forEach { print("  - \($0)") }
  failures.append(name)
}

/// 가짜 서버 하나와 받아쓰기 하나로 하는 시험. 끝나면 둘 다 닫는다.
@MainActor private func test(
  _ name: String, _ take: Data = sound(1), first: [String] = [], library: [String] = [],
  server setup: (FakeServer) -> Void = { _ in }, _ body: (FakeServer, Dictation) -> Void
) {
  test(name) {
    let server = FakeServer()
    setup(server)
    let dictation = Dictation(server.url, take, first: first, library: library)
    body(server, dictation)
    check(server.connections <= 1, "접속 \(server.connections)회. 재접속하면 안 됨")
    dictation.cloud.close()
    server.stop()
  }
}

// MARK: - 끊김

@MainActor private func disconnects() {
  test("접속 거부") {
    let port = RefusedPort()
    let d = Dictation(port.url)
    d.expect(.temporary)
    d.cloud.close()
  }
  for upgrade in [false, true] {
    test(
      upgrade ? "연결됐지만 session_started 없음" : "접속 응답 없음",
      server: { $0.onOpen = { if upgrade { $0.accept() } } }
    ) { server, d in
      Cloud.connectTimeout = 0.3
      let begun = uptime
      d.run(3) { !d.outcome.results.isEmpty }
      check(uptime - begun > 0.2, "제한 시간 전에 포기함")
      d.expect(.temporary)
      check(server.peek { $0.beforeStart } == 0, "session_started 전에 메시지를 보냄")
    }
  }
  test(
    "녹음 중 끊김", sound(3),
    server: { $0.onAudio = { if $0.audio.count > second { $0.drop() } } }
  ) { _, d in d.expect(.temporary) }
  test("녹음 중 서버가 1011로 닫음", server: { $0.onAudio = { $0.shut(1011) } }) { _, d in
    d.expect(.temporary)
  }
  test("finish 직후 끊김", server: { $0.onCommit = { p, _ in p.drop() } }) { _, d in
    d.finish()
    d.expect(.temporary)
  }
  test(
    "확정 1건 수신 뒤 끊김", sound(35),
    server: { server in
      server.onCommit = { p, n in
        if n == 1 { p.text("문장1") } else { p.drop() }
      }
    }
  ) { server, d in
    d.finish()
    d.expect(.temporary)
    check(server.peek { $0.commits.count } == 2, "35초 발화의 확정 요청이 2회가 아님")
  }
}

// MARK: - 지연

@MainActor private func delays() {
  test(
    "늦은 접속 뒤 성공",
    server: { server in server.onOpen = { p in server.later(0.5) { p.start() } } }
  ) { server, d in
    Cloud.connectTimeout = 2
    d.run(3) { server.peek { $0.audio.count == second } == true }
    check(server.peek { $0.beforeStart } == 0, "session_started 전에 메시지를 보냄")
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
  }
  test(
    "접속 전에 finish", sound(2),
    server: { server in server.onOpen = { p in server.later(1.3) { p.start() } } }
  ) { server, d in
    Cloud.commitTimeout = 1  // 확정 제한 시간은 접속 대기 시간을 포함하지 않는다
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
  }
  test(
    "확정 응답 초과와 늦은 확정",
    server: { server in server.onCommit = { p, _ in server.later(0.7) { p.text("늦은 문장") } } }
  ) { server, d in
    Cloud.commitTimeout = 0.3
    d.finish()
    d.run(3) { server.peek { $0.commits.count == 1 } == true }
    let asked = uptime
    d.run(3) { !d.outcome.results.isEmpty }
    let waited = uptime - asked
    check(waited > 0.2 && waited < 0.65, "확정 대기 \(waited)초 (기대 0.3초)")
    d.run(0.7)
    d.expect(.temporary)
  }
  test("남은 소리를 보내는 시간은 확정 제한에서 제외", sound(16)) { server, d in
    Cloud.sendInterval = 0.04  // 40조각을 보내는 데 1.6초
    Cloud.commitTimeout = 1
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
  }
  test(
    "중간 확정 응답이 늦어도 녹음 유지", sound(31),
    server: { server in
      server.onCommit = { p, n in server.later(n == 1 ? 1.5 : 0) { p.text("문장\(n)") } }
    }
  ) { server, d in
    Cloud.commitTimeout = 1
    d.run(3) { server.peek { $0.commits.count == 1 } == true }
    d.run(1.7)
    check(d.outcome.results.isEmpty, "녹음 중에 done이 호출됨")
    d.finish()
    d.expect("문장1 문장2")
  }
  test("밀린 소리 한도 초과", sound(0.1)) { server, d in
    Cloud.sendInterval = 30
    Cloud.backlogLimit = 64_000
    d.run(3) { server.peek { $0.audio.count > 0 } == true }
    d.take = sound(1.5)
    d.run(0.2)
    check(d.outcome.results.isEmpty, "한도 안에서 done이 호출됨")
    d.take = sound(4)
    d.expect(.temporary)
  }
}

// MARK: - 거절

@MainActor private func rejections() {
  let http: [(Int, Kind)] = [
    (401, .blocked), (403, .blocked), (400, .blocked), (404, .blocked), (422, .blocked),
    (402, .quota), (408, .temporary), (429, .temporary), (500, .temporary), (503, .temporary),
  ]
  for (status, kind) in http {
    test("HTTP \(status)", server: { $0.onOpen = { $0.http(status) } }) { _, d in d.expect(kind) }
  }
  let events: [(String, Kind)] = [
    ("auth_error", .blocked), ("unaccepted_terms", .blocked), ("invalid_request", .blocked),
    ("input_error", .blocked), ("chunk_size_exceeded", .blocked), ("quota_exceeded", .quota),
    ("rate_limited", .temporary), ("resource_exhausted", .temporary),
    ("queue_overflow", .temporary), ("transcriber_error", .temporary), ("error", .temporary),
    ("session_time_limit_exceeded", .temporary), ("commit_throttled", .temporary),
    ("insufficient_audio_activity", .temporary), ("brand_new_error", .temporary),
  ]
  for (event, kind) in events {
    // 오류 이름 뒤에 닫힘이 따라온다. 닫힘 때문에 temporary로 바뀌거나 두 번 알리면 안 된다.
    test(
      "접속 뒤 \(event)",
      server: { $0.onAudio = { if $0.chunks.count == 1 { $0.fail(event); $0.shut(1008, serverDetail) } } }
    ) { _, d in d.expect(kind) }
  }
  for (event, kind) in [("auth_error", Kind.blocked), ("quota_exceeded", .quota)] {
    test(
      "session_started 대신 \(event)",
      server: { $0.onOpen = { $0.accept(); $0.fail(event); $0.shut(1008) } }
    ) { _, d in d.expect(kind) }
  }
  test(
    "finish 뒤 quota_exceeded",
    server: { $0.onCommit = { p, _ in p.fail("quota_exceeded"); p.shut(1008) } }
  ) { _, d in
    d.finish()
    d.expect(.quota)
  }
  for status in [302, 307] {
    test("HTTP \(status)의 목적지에 접속하지 않음") {
      let target = FakeServer()
      let server = FakeServer()
      let place = target.url.absoluteString.replacingOccurrences(of: "ws:", with: "http:")
      server.onOpen = { $0.http(status, location: place) }
      let d = Dictation(server.url)
      d.expect(.temporary)  // 4.5의 "모르는 오류"
      d.run(0.3)
      check(target.connections == 0, "목적지 접속 \(target.connections)회")
      check(server.connections == 1, "원래 서버 접속 \(server.connections)회")
      d.cloud.close()
      server.stop()
      target.stop()
    }
  }
}

// MARK: - 중복

@MainActor private func duplicates() {
  test("65초 발화, 조용한 구간 없음", sound(65)) { server, d in
    d.finish()
    d.expect("문장1 문장2 문장3")
    checkSound(server, d.take)
    let commits = server.peek { $0.commits } ?? []
    check(commits.count == 3, "확정 요청 \(commits.count)회 (기대 3회)")
    for (from, to) in zip([0] + commits, commits.dropLast()) {
      let gap = Double(to - from) / Double(second)
      check(gap >= 29.5 && gap <= 30.5, "중간 확정 간격 \(gap)초 (기대 30초)")
    }
  }
  test(
    "65초 발화, 조용한 곳에서 확정",
    sound(65, quiet: [10...11, 22...23.5, 45...46.5])
  ) { server, d in
    d.finish()
    d.expect("문장1 문장2 문장3")
    checkSound(server, d.take)
    let places = (server.peek { $0.commits } ?? []).dropLast().map { Double($0) / Double(second) }
    check(
      places.count == 2 && (22...23.5).contains(places[0]) && (45...46.5).contains(places[1]),
      "중간 확정 위치 \(places)초 (기대 22~23.5, 45~46.5)")
  }
  test(
    "시각 이벤트 동시 수신", sound(40),
    server: { server in
      server.onCommit = { p, n in
        server.later(n == 2 ? 0.3 : 0) {
          p.text("문장\(n)")
          p.send([
            "message_type": "committed_transcript_with_timestamps", "text": "문장\(n)",
            "language_code": "ko", "words": [Any](),
          ])
        }
      }
    }
  ) { _, d in
    d.finish()
    d.expect("문장1 문장2")
  }
  test(
    "부분 결과와 모르는 메시지는 결과에 넣지 않음",
    server: { server in
      server.onAudio = { p in
        p.send(["message_type": "partial_transcript", "text": "임시", "turn_probability": 0.1])
        p.send(["message_type": "future_event", "text": "모름"])
        p.send(["message_type": "warning", "warning": "주의"])
      }
      server.onCommit = { p, _ in
        p.send(["message_type": "committed_transcript", "text": "최종", "segment_index": 0, "new": [1]])
      }
    }
  ) { _, d in
    d.finish()
    d.expect("최종")
  }
  test("중간 확정을 받아도 finish 전에는 끝내지 않음", sound(31)) { server, d in
    d.run(3) { server.peek { $0.commits.count == 1 } == true }
    d.run(0.3)
    check(d.outcome.results.isEmpty, "finish 전에 done이 호출됨")
    d.finish()
    d.expect("문장1 문장2")
  }
  test(
    "확정 응답이 한꺼번에 옴", sound(65),
    server: { $0.onCommit = { p, n in if n == 3 { (1...3).forEach { p.text("문장\($0)") } } } }
  ) { _, d in
    d.finish()
    d.expect("문장1 문장2 문장3")
  }
  test(
    "가운데 빈 확정", sound(65),
    server: { $0.onCommit = { p, n in p.text(n == 2 ? "" : "문장\(n)") } }
  ) { _, d in
    d.finish()
    d.expectWords(["문장1", "문장3"])
  }
  test("모두 빈 확정", server: { $0.onCommit = { p, _ in p.text("") } }) { _, d in
    d.finish()
    d.expectWords([])
  }
  test("완료 직후 끊김", server: { $0.onCommit = { p, _ in p.text("문장1"); p.shut(1000) } }) { _, d in
    d.finish()
    d.expect("문장1")
  }
  test("완료 뒤 확정이 한 번 더 옴", server: { $0.onCommit = { p, _ in p.text("문장1"); p.text("문장1") } }) {
    _, d in
    d.finish()
    d.expect("문장1")
  }
  test("close 뒤 확정", server: { $0.onCommit = { _, _ in } }) { server, d in
    d.finish()
    d.run(3) { server.peek { $0.commits.count == 1 } == true }
    // 메인 스레드를 멈춘 채 확정을 보내, 도착했지만 처리되지 않은 상태에서 close를 부른다.
    server.act { $0.text("늦은 문장") }
    usleep(200_000)
    d.cloud.close()
    d.run(0.3)
    check(d.outcome.results.isEmpty, "close 뒤 done 호출 \(d.outcome.results.count)회")
    d.run(2) { server.peek { $0.ended } == true }
    check(server.peek { $0.ended } == true, "close 뒤에도 연결이 남아 있음")
  }
  test("접속 중 close", server: { server in server.onOpen = { p in server.later(0.2) { p.start() } } }) {
    server, d in
    Cloud.connectTimeout = 0.3
    d.run(0.1)
    d.cloud.close()
    d.cloud.close()
    d.run(0.5)
    check(d.outcome.results.isEmpty, "close 뒤 done 호출 \(d.outcome.results.count)회")
    check((server.peek { $0.audio.count } ?? 0) == 0, "close 뒤 소리를 보냄")
  }
}

// MARK: - 전송

@MainActor private func transfers() {
  // test()가 값을 바꾸기 전에 기본값을 읽는다.
  let defaults =
    Cloud.connectTimeout == 3 && Cloud.commitTimeout == 3 && Cloud.backlogLimit == 160_000
    && Cloud.sendInterval == 0.05
  test("기본 상수와 공식 주소") {
    check(defaults, "제한값의 기본값이 설계 4.2, 4.4와 다름")
    check(
      Cloud.official.absoluteString == "wss://api.elevenlabs.io/v1/speech-to-text/realtime",
      "공식 주소가 다름")
  }
  test("쿼리와 메시지 형식", sound(3)) { server, d in
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
    let target = server.peek { $0.target } ?? ""
    let parts = URLComponents(string: target)
    check(parts?.path == "/v1/speech-to-text/realtime", "경로 \(parts?.path ?? "없음")")
    let query = (parts?.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }.sorted()
    let expected = [
      "audio_format=pcm_16000", "commit_strategy=manual", "language_code=ko",
      "model_id=scribe_v3_live",
    ]
    check(query == expected, "쿼리 \(query)")
    check(server.peek { $0.commitWasEmpty } == [true], "마지막 확정이 빈 조각이 아님")
    check(server.peek { $0.terms.isEmpty && $0.libraries.isEmpty } == true, "단어가 없는데 힌트를 보냄")
  }
  test("조금씩 들어오는 소리", Data()) { server, d in
    let whole = sound(2.03)
    for end in stride(from: 1_600, to: whole.count, by: 1_600) {
      d.take = whole.prefix(end)
      d.run(0.008)
    }
    d.run(0.1)
    let before = server.peek { $0.chunks } ?? []
    check(!before.isEmpty, "녹음 중에 소리를 보내지 않음")
    check(before.allSatisfy { (3_200...12_800).contains($0) }, "녹음 중 조각 크기 \(before)")
    d.take = whole
    d.finish()
    d.expect("문장1")
    checkSound(server, whole)
  }
  test("전송 속도와 조각 크기", sound(4)) { server, d in
    Cloud.sendInterval = 0.05
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
    let (chunks, times) = server.peek { ($0.chunks, $0.arrivals) } ?? ([], [])
    check(chunks.allSatisfy { $0 <= 12_800 }, "조각 크기 \(chunks)")
    // 4초는 12,800바이트씩 10번이므로 간격이 9번 있다.
    let spent = times.last.map { $0 - times[0] } ?? 0
    check(spent > 0.38, "4초 분량을 \(spent)초에 보냄 (실시간의 8배 초과)")
  }
  test("0.2초 발화는 무음을 붙여 0.5초", sound(0.2)) { server, d in
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
  }
  test("중간 확정 직후 끝난 발화", sound(30.7)) { server, d in
    d.finish()
    d.expect("문장1 문장2")
    checkSound(server, d.take)
  }
  let first = ["세이모어", "Qwen3 ASR", "가상도서관"]
  let library = (0..<3_000).map { "추가단어\($0)" }
  test("단어 힌트와 추가 단어", sound(3), first: first, library: library) { server, d in
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
    guard let (kinds, terms, sent) = server.peek({ ($0.kinds, $0.terms, $0.libraries) }) else { return }
    check(kinds.first == "update_keyterms", "첫 메시지가 update_keyterms가 아님")
    check(terms == [first], "update_keyterms \(terms)")
    check(sent.count == 1 && sent.first?.chunk == 0, "keyterm_library가 첫 조각에 한 번만 있지 않음")
    check(sent.first?.words == library, "keyterm_library의 내용이 다름")
  }
  test(
    "단어 힌트가 거절돼도 계속하고 거절 여부를 남김", first: first,
    server: {
      $0.onTerms = {
        $0.send(["message_type": "keyterms_update_rejected", "reason": serverDetail, "error": serverDetail])
      }
    }
  ) { _, d in
    check(!d.cloud.termsRejected, "거절되기 전에 거절로 표시함")
    d.finish()
    d.expect("문장1")
    check(d.cloud.termsRejected, "거절을 알 수 없음")
  }
  test("추가 단어가 없으면 보내지 않음", first: first) { server, d in
    d.finish()
    d.expect("문장1")
    check(server.peek { $0.terms } == [first], "update_keyterms가 다름")
    check(server.peek { $0.libraries.isEmpty } == true, "빈 keyterm_library를 보냄")
  }
  test(
    "단어 힌트가 거절돼도 계속", first: first,
    server: {
      $0.onTerms = {
        $0.send([
          "message_type": "keyterms_update_rejected", "reason": "invalid_keyterm",
          "detail": serverDetail,
        ])
      }
    }
  ) { server, d in
    d.run(0.2)
    d.finish()
    d.expect("문장1")
    checkSound(server, d.take)
  }
}

// MARK: - 키 노출. 표준 출력과 오류 출력은 test.sh가 모든 묶음에서 검사한다.

@MainActor private func keyExposure() {
  func inspect(_ server: FakeServer) {
    guard let (target, header, raw) = server.peek({ ($0.target, $0.headers["xi-api-key"], $0.raw) })
    else { return check(false, "서버에 접속하지 않음") }
    check(header == fakeKey, "xi-api-key 헤더가 다름")
    check(!target.contains(fakeKey) && !target.contains("token="), "주소에 키가 있음")
    check(!raw.contains { $0.contains(fakeKey) }, "메시지에 키가 있음")
    let ps = Process()
    let pipe = Pipe()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axww", "-o", "args="]
    ps.standardOutput = pipe
    do { try ps.run() } catch { return check(false, "ps 실행 실패") }
    let list = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    check(list.contains(CommandLine.arguments[0]), "ps 목록에 이 시험이 없음")
    check(!list.contains(fakeKey), "프로세스 인자에 키가 있음")
  }
  test("성공", sound(2), first: ["단어"], library: ["추가"]) { server, d in
    d.run(0.1)
    inspect(server)
    d.finish()
    d.expect("문장1")
    inspect(server)
  }
  // 서버가 오류 설명에 키를 되돌려 보내는 경우까지 본다.
  test("HTTP 401 본문에 키", server: { $0.onOpen = { $0.http(401, body: fakeKey) } }) { server, d in
    d.expect(.blocked)
    inspect(server)
  }
  test(
    "auth_error 설명에 키",
    server: {
      $0.onAudio = {
        $0.send(["message_type": "auth_error", "error": "invalid key \(fakeKey)"])
        $0.shut(1008, fakeKey)
      }
    }
  ) { server, d in
    d.expect(.blocked)
    inspect(server)
  }
  test("녹음 중 끊김", server: { $0.onAudio = { $0.drop() } }) { server, d in
    d.expect(.temporary)
    inspect(server)
  }
}

// MARK: - 실행

/// 실패한 시험 수를 돌려준다. 가짜 키는 test.sh의 출력 검사를 위해 keyFile에만 적는다.
@MainActor func runCloudTests(_ group: String, keyFile: String) -> Int {
  setvbuf(stdout, nil, _IOLBF, 0)
  signal(SIGPIPE, SIG_IGN)
  try! fakeKey.write(toFile: keyFile, atomically: true, encoding: .utf8)
  DispatchQueue.global().asyncAfter(deadline: .now() + 40) {
    print("실패 \(group): 40초 안에 끝나지 않음")
    fflush(stdout)
    _exit(3)
  }
  let groups: [String: @MainActor () -> Void] = [
    "disconnect": disconnects, "delay": delays, "reject": rejections, "duplicate": duplicates,
    "transfer": transfers, "key": keyExposure,
  ]
  guard let run = groups[group] else {
    print("모르는 묶음 \(group)")
    return 1
  }
  run()
  print("\(group): 실패 \(failures.count)건")
  return failures.count
}
