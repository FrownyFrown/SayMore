// Polisher와 Recorder 정돈 경로를 가짜 Gemini HTTP 서버로 시험한다.
// 실행: scripts/test.sh polish
import AVFoundation
import Foundation
import Network

// 접두어(AIza 등)를 가정하지 않는 임의 형식의 가짜 키로도 동작하는지 함께 검증한다.
private let fakePolishKey = "test-gemini-key-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")

@MainActor private var problems: [String] = []
@MainActor private func check(_ good: Bool, _ message: @autoclosure () -> String) {
  if !good { problems.append(message()) }
}

private final class PolishFakeServer: @unchecked Sendable {
  struct RecordedRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: [String: Any]
  }

  private let queue = DispatchQueue(label: "PolishFakeServer")
  private let listener: NWListener
  private(set) var port: UInt16 = 0
  var url: URL { URL(string: "http://127.0.0.1:\(port)/v1beta/models/\(Polisher.model):generateContent")! }
  var requests: [RecordedRequest] = []
  var handler: ((RecordedRequest, NWConnection) -> Void)?

  init() {
    listener = try! NWListener(using: .tcp, on: .any)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { state in
      if case .ready = state {
        self.port = self.listener.port?.rawValue ?? 0
        ready.signal()
      }
    }
    listener.newConnectionHandler = { conn in
      self.accept(conn)
    }
    listener.start(queue: queue)
    ready.wait()
  }

  func stop() { listener.cancel() }

  private func accept(_ conn: NWConnection) {
    conn.start(queue: queue)
    var buffer = Data()
    func receiveMore() {
      conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, error in
        if let data { buffer.append(data) }
        if let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
          let headerText = String(decoding: buffer[..<range.lowerBound], as: UTF8.self)
          let lines = headerText.components(separatedBy: "\r\n")
          let first = lines[0].split(separator: " ")
          let method = first.count > 0 ? String(first[0]) : ""
          let path = first.count > 1 ? String(first[1]) : ""
          var headers: [String: String] = [:]
          for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
              let k = line[..<colon].lowercased()
              let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
              headers[k] = v
            }
          }
          let contentLength = Int(headers["content-length"] ?? "0") ?? 0
          let bodyStart = range.upperBound
          if buffer.count >= bodyStart + contentLength {
            let bodyData = buffer.subdata(in: bodyStart..<(bodyStart + contentLength))
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let req = RecordedRequest(method: method, path: path, headers: headers, body: json)
            self.requests.append(req)
            if let handler = self.handler {
              handler(req, conn)
            } else {
              Self.send(conn, status: 200, json: [
                "candidates": [[
                  "finishReason": "STOP",
                  "content": ["role": "model", "parts": [["text": "정돈된 문장입니다."]]],
                ]]
              ])
            }
            return
          }
        }
        if error == nil { receiveMore() }
      }
    }
    receiveMore()
  }

  static func send(
    _ conn: NWConnection,
    status: Int,
    json: [String: Any],
    headers: [String: String] = [:],
    onSent: (() -> Void)? = nil
  ) {
    let body = json.isEmpty ? Data() : (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
    var extra = ""
    for (k, v) in headers {
      extra += "\(k): \(v)\r\n"
    }
    let response =
      "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\n\(extra)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    var data = Data(response.utf8)
    data.append(body)
    conn.send(content: data, completion: .contentProcessed { _ in
      conn.cancel()
      onSent?()
    })
  }
}

@MainActor private func wait(_ seconds: Double = 7, _ ready: () -> Bool) -> Bool {
  let end = uptime + seconds
  while !ready() && uptime < end {
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
  }
  return ready()
}

@MainActor private func runLocalDictation(
  _ rig: Rig,
  text: String,
  beforeStop: (() -> Void)? = nil
) {
  rig.server.onCommit = { peer, _ in peer.text(text) }
  rig.r.key(true)
  rig.r.key(false)
  _ = rig.wait(5) { rig.r.phase == .short }
  rig.feed(Data(count: second))
  beforeStop?()
  rig.r.stop()
}

@MainActor private func latestTrace(in library: Library) -> RecognitionTrace? {
  guard let dirs = try? FileManager.default.contentsOfDirectory(
    at: library.diagnostics, includingPropertiesForKeys: nil
  ).filter({ $0.lastPathComponent.hasPrefix("dictation-") })
    .sorted(by: { $0.lastPathComponent > $1.lastPathComponent }),
    let dir = dirs.first,
    let data = try? Data(contentsOf: dir.appending(path: "trace.json")),
    let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let rec = obj["recognition"],
    let recData = try? JSONSerialization.data(withJSONObject: rec)
  else { return nil }
  return try? JSONDecoder().decode(RecognitionTrace.self, from: recData)
}

@MainActor func runPolishTests(root: URL, keyFile: String) -> Int32 {
  try? fakePolishKey.write(toFile: keyFile, atomically: true, encoding: .utf8)
  let server = PolishFakeServer()
  defer { server.stop() }

  // 1. 정상 정돈 + thought part 제외 + 여러 part 결합 + 치환 사전 유지 + 태그 이스케이프 + 헤더/쿼리 검증
  do {
    let dir = root.appending(path: "t1")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.prefs.rules = ["유아이": "UI", "에이피아이": "API", "미사용": "UNUSED_RULE"]
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    server.handler = { req, conn in
      check(req.headers["x-goog-api-key"] == fakePolishKey, "x-goog-api-key 헤더 누락")
      check(!req.path.contains(fakePolishKey) && !req.path.contains("key="), "URL 쿼리에 키가 포함됨")

      let sysParts = (req.body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]]
      let sys = sysParts?.first?["text"] as? String ?? ""
      let contents = req.body["contents"] as? [[String: Any]]
      let userParts = contents?.first?["parts"] as? [[String: Any]]
      let content = userParts?.first?["text"] as? String ?? ""
      let gen = req.body["generationConfig"] as? [String: Any]
      let thinking = gen?["thinkingConfig"] as? [String: Any]

      check(!sys.contains("UNUSED_RULE"), "t1 치환 표기를 힌트로 전송함")
      check(sys.contains("<transcript_") && content.hasPrefix("<transcript_"), "고유 태그 누락")
      check(content.contains("</transcript>"), "원문 내 </transcript> 문자열 보존 실패")
      check((gen?["maxOutputTokens"] as? Int) != nil, "maxOutputTokens 누락")
      check((thinking?["thinkingLevel"] as? String) == "MINIMAL", "thinkingLevel MINIMAL 누락")

      let lines = content.components(separatedBy: "\n")
      check(lines.first?.hasPrefix("<transcript_") == true && lines.last?.hasPrefix("</transcript_") == true, "래퍼 태그 구조 손상")

      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [[
          "finishReason": "STOP",
          "content": [
            "role": "model",
            "parts": [
              ["thought": true, "text": "이 생각 부분은 출력에 섞이면 안 됩니다."],
              ["text": "UI와 에이피아이 "],
              ["text": "</transcript>를 확인했습니다."],
            ],
          ],
        ]]
      ])
    }

    runLocalDictation(rig, text: "음 유아이랑 에이피아이 </transcript> 확인 좀 해 줘")
    check(wait { rig.r.phase == .idle }, "t1 완료 대기 초과")
    // 모델이 되돌린 표기는 그대로 두고 사전 적용본은 lastRaw에 둔다.
    check(rig.r.last == "UI와 에이피아이 </transcript>를 확인했습니다.", "t1 정돈 결과 불일치: \(rig.r.last)")
    check(rig.r.lastRaw == "음 UI랑 API </transcript> 확인 좀 해 줘", "t1 원문 보존 불일치: \(rig.r.lastRaw)")
    check(rig.r.lastPolished, "t1 lastPolished가 false임")
    check(!rig.r.polishing, "t1 완료 후 polishing이 true로 남음")

    let trace = latestTrace(in: rig.library)
    check(trace?.polished == true, "t1 trace.polished 불일치")
    check(trace?.polishFailure == nil, "t1 trace.polishFailure가 nil이 아님")
    check((trace?.polishMs ?? -1) >= 0, "t1 trace.polishMs 누락")

    // 2. 원문 되돌리기
    rig.r.revertLastToRaw()
    check(rig.r.last == rig.r.lastRaw, "t2 되돌리기 후 last != lastRaw")
    check(!rig.r.lastPolished, "t2 되돌리기 후 lastPolished가 true임")
  }

  // 3. 시간 초과 (5초)
  do {
    let dir = root.appending(path: "t3")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    server.handler = { _, conn in
      DispatchQueue.global().asyncAfter(deadline: .now() + 6.0) {
        conn.cancel()
      }
    }

    rig.r.simulatedDestinationBundleID = "com.apple.Terminal"
    runLocalDictation(rig, text: "시간 초과\n테스트 문장입니다")
    check(wait(8) { rig.r.phase == .idle }, "t3 타임아웃 대기 초과")
    check(rig.r.last == "시간 초과 테스트 문장입니다", "t3 원문 미입력: \(rig.r.last)")
    check(!rig.r.lastPolished, "t3 lastPolished가 true임")
    check(rig.r.notice == .polish, "t3 안내 누락")
    check(rig.pasted.count == 1, "t3 중복 입력 발생: \(rig.pasted.count)")
    let trace = latestTrace(in: rig.library)
    check(trace?.polished == false && trace?.polishFailure == "timeout", "t3 trace 기록 불일치: \(String(describing: trace))")
  }

  // 4. 잘못된 키 (400 API_KEY_INVALID) 및 권한 오류 (403) -> blocked, 재연결 전까지 미호출
  let blockedCases: [(name: String, status: Int, json: [String: Any])] = [
    (
      "402", 402, [:]
    ),
    (
      "400-invalid-key",
      400,
      [
        "error": [
          "code": 400,
          "message": "API key not valid. Please pass a valid API key.",
          "status": "INVALID_ARGUMENT",
          "details": [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "API_KEY_INVALID"]],
        ]
      ]
    ),
    (
      "403-permission",
      403,
      ["error": ["code": 403, "message": "Permission denied", "status": "PERMISSION_DENIED"]]
    ),
  ]
  for bc in blockedCases {
    let dir = root.appending(path: "t4-\(bc.name)")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    let beforeCount = server.requests.count
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: bc.status, json: bc.json)
    }
    runLocalDictation(rig, text: "인증 오류 테스트 문장입니다")
    check(wait { rig.r.phase == .idle }, "t4-\(bc.name) 첫 실행 대기 초과")
    check(rig.r.last == "인증 오류 테스트 문장입니다", "t4-\(bc.name) 원문 미입력")
    check(rig.r.notice == .polish, "t4-\(bc.name) 알림 누락")
    check(server.requests.count == beforeCount + 1, "t4-\(bc.name) 첫 요청 미전송")
    let trace = latestTrace(in: rig.library)
    check(trace?.polishFailure == "blocked", "t4-\(bc.name) trace failure 불일치: \(String(describing: trace?.polishFailure))")

    // 두 번째 받아쓰기에서는 API를 호출하지 않아야 한다.
    rig.mark()
    runLocalDictation(rig, text: "차단 후 두 번째 문장입니다")
    check(wait { rig.r.phase == .idle }, "t4-\(bc.name) 두 번째 실행 대기 초과")
    check(rig.r.last == "차단 후 두 번째 문장입니다", "t4-\(bc.name) 두 번째 원문 미입력")
    check(server.requests.count == beforeCount + 1, "t4-\(bc.name) blocked 상태에서 API를 다시 호출함")

    // 다시 연결하면 호출이 재개된다.
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [[
          "finishReason": "STOP",
          "content": ["role": "model", "parts": [["text": "재연결 후 정돈됨."]]],
        ]]
      ])
    }
    rig.r.reconnectPolish()
    runLocalDictation(rig, text: "재연결 후 문장입니다")
    check(wait { rig.r.phase == .idle }, "t4-\(bc.name) 재연결 후 대기 초과")
    check(rig.r.last == "재연결 후 정돈됨.", "t4-\(bc.name) 재연결 후 정돈 실패: \(rig.r.last)")
  }

  // 5. 429 분당 한도(quota_minute)와 일일 한도(quota_day) 분리 처리
  let quotaCases: [(name: String, expectedCode: String, json: [String: Any])] = [
    ("none", "quota_minute", [:]),
    ("both", "quota_day", ["error": ["details": [["violations": [["quotaId": "RequestsPerDay"], ["quotaId": "RequestsPerMinute"]]]]]]),
    ("long", "quota_minute", ["error": ["details": [["retryDelay": "420s"]]]]),
    (
      "minute",
      "quota_minute",
      [
        "error": [
          "code": 429,
          "message": "Quota exceeded for quota metric 'Generate Content API requests per minute'",
          "status": "RESOURCE_EXHAUSTED",
          "details": [
            ["@type": "type.googleapis.com/google.rpc.QuotaFailure", "violations": [["quotaId": "GenerateRequestsPerMinutePerProjectPerModel-FreeTier"]]],
            ["@type": "type.googleapis.com/google.rpc.RetryInfo", "retryDelay": "15s"],
          ],
        ]
      ]
    ),
    (
      "day",
      "quota_day",
      [
        "error": [
          "code": 429,
          "message": "Quota exceeded for quota metric 'Generate Content API requests per day'",
          "status": "RESOURCE_EXHAUSTED",
          "details": [
            ["@type": "type.googleapis.com/google.rpc.QuotaFailure", "violations": [["quotaId": "GenerateRequestsPerDayPerProjectPerModel-FreeTier"]]],
          ],
        ]
      ]
    ),
  ]
  for qc in quotaCases {
    let dir = root.appending(path: "t5-\(qc.name)")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    let beforeCount = server.requests.count
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 429, json: qc.json)
    }
    runLocalDictation(rig, text: "한도 소진 테스트 문장입니다")
    check(wait { rig.r.phase == .idle }, "t5-\(qc.name) 대기 초과")
    check(rig.r.last == "한도 소진 테스트 문장입니다", "t5-\(qc.name) 원문 미입력")
    check(rig.r.notice == .polish, "t5-\(qc.name) 알림 누락")
    let trace = latestTrace(in: rig.library)
    check(trace?.polishFailure == qc.expectedCode, "t5-\(qc.name) trace failure 불일치: \(String(describing: trace?.polishFailure))")

    // 일시정지 중에는 API 미호출
    runLocalDictation(rig, text: "일시정지 중 문장입니다")
    check(wait { rig.r.phase == .idle }, "t5-\(qc.name) 두 번째 대기 초과")
    check(server.requests.count == beforeCount + 1, "t5-\(qc.name) 일시정지 중 API 호출함")
  }
  check(Polisher.classifyHttpError(status: 429, data: nil, retryAfter: "480") == .quotaMinute(retryAfter: 480), "Retry-After 무시")
  let delayBody = Data(#"{"error":{"message":"RPM","details":[{"retryDelay":"420s"}]}}"#.utf8)
  check(Polisher.classifyHttpError(status: 429, data: delayBody) == .quotaMinute(retryAfter: 420), "긴 대기 시간 단축")
  let initial = Polisher.pauseDuration(server: nil, previous: nil)
  check(initial == 30 && Polisher.pauseDuration(server: nil, previous: .quotaMinute(retryAfter: initial)) == 60, "429 반복 대기")
  check(Polisher.networkFailure(URLError(.timedOut)).diagnosticCode == "timeout", "URLSession 시간 초과")
  check(Polisher.networkFailure(URLError(.notConnectedToInternet)).diagnosticCode == "network", "연결 실패")
  check(Polisher.nextQuotaReset() > Date(), "nextQuotaReset이 미래 시각이 아님")

  // 6. 이상한 출력 거절 (빈 응답, 공백 응답, thought만 존재, 길이 상한 초과) + MAX_TOKENS + SAFETY + promptFeedback 차단
  let invalidCases: [(name: String, json: [String: Any], expectedCode: String)] = [
    ("missing", ["candidates": [["content": ["parts": [["text": "잘린 문장"]]]]]], "unknown"),
    ("null", ["candidates": [["finishReason": NSNull(), "content": ["parts": [["text": "잘린 문장"]]]]]], "unknown"),
    ("number", ["candidates": [["finishReason": 1, "content": ["parts": [["text": "잘린 문장"]]]]]], "unknown"),
    ("marker", ["candidates": [["finishReason": "REVIEW_MARK", "content": ["parts": [["text": "잘린 문장"]]]]]], "unknown"),
    ("empty", ["candidates": [["finishReason": "STOP", "content": ["parts": [["text": ""]]]]]], "emptyOutput"),
    ("whitespace", ["candidates": [["finishReason": "STOP", "content": ["parts": [["text": "   \n  "]]]]]], "emptyOutput"),
    ("thoughtOnly", ["candidates": [["finishReason": "STOP", "content": ["parts": [["thought": true, "text": "생각만 있음"]]]]]], "emptyOutput"),
    ("tooLong", ["candidates": [["finishReason": "STOP", "content": ["parts": [["text": String(repeating: "가", count: 200)]]]]]], "tooLong"),
    ("maxTokens", ["candidates": [["finishReason": "MAX_TOKENS", "content": ["parts": [["text": "잘린 문장"]]]]]], "maxTokens"),
    ("safetyFinish", ["candidates": [["finishReason": "SAFETY", "content": ["parts": [["text": ""]]]]]], "refusal"),
    ("promptBlocked", ["promptFeedback": ["blockReason": "SAFETY"]], "refusal"),
  ]
  do {
    let dir = root.appending(path: "t6")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    for c in invalidCases {
      server.handler = { _, conn in
        PolishFakeServer.send(conn, status: 200, json: c.json)
      }
      runLocalDictation(rig, text: "정상 원문 테스트입니다")
      check(wait { rig.r.phase == .idle }, "t6-\(c.name) 대기 초과")
      check(rig.r.last == "정상 원문 테스트입니다", "t6-\(c.name) 원문 미입력")
      check(!rig.r.lastPolished, "t6-\(c.name) lastPolished가 true임")
      let trace = latestTrace(in: rig.library)
      check(trace?.polishFailure == c.expectedCode, "t6-\(c.name) failure 불일치")
    }
  }

  // 7. 정돈 중 취소 -> 늦은 응답 무시, idle 복귀
  do {
    let dir = root.appending(path: "t7")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    var pendingConn: NWConnection?
    server.handler = { _, conn in
      pendingConn = conn
    }
    runLocalDictation(rig, text: "취소할 받아쓰기 문장입니다")
    check(wait { rig.r.phase == .finishing && rig.r.polishing }, "t7 정돈 대기 상태 진입 실패")
    rig.r.cancel()
    check(rig.r.phase == .idle && !rig.r.polishing, "t7 cancel 후 idle 복귀 실패")
    if let conn = pendingConn {
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [[
          "finishReason": "STOP",
          "content": ["parts": [["text": "취소 뒤 도착한 문장"]]],
        ]]
      ])
    }
    _ = wait(0.3) { false }
    check(rig.r.last == "취소할 받아쓰기 문장입니다" && !rig.r.lastPolished, "t7 취소 원문 누락")
    check(rig.pasted.isEmpty, "t7 취소 후 늦은 응답이 입력됨: \(rig.pasted)")
  }

  // 8. 짧은 글 (공백 제외 5자 이하) -> API 미호출, 원문 입력
  do {
    let dir = root.appending(path: "t8")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    let beforeCount = server.requests.count
    runLocalDictation(rig, text: "안 녕 하 세 요")
    check(wait { rig.r.phase == .idle }, "t8 대기 초과")
    check(rig.r.last == "안 녕 하 세 요", "t8 원문 불일치: \(rig.r.last)")
    check(server.requests.count == beforeCount, "t8 5자 이하에서 API를 호출함")
    let trace = latestTrace(in: rig.library)
    check(trace?.polishFailure == "short", "t8 trace failure 불일치: \(String(describing: trace?.polishFailure))")
  }

  // 9. 옛 설정 파일 호환 + 기본값 꺼짐 + 키 저장 시 켜짐 + 끄기 유지
  do {
    let dir = root.appending(path: "t9")
    let lib = Library(support: dir.appending(path: "support"), docs: dir.appending(path: "docs"))
    try? lib.prepare()
    let oldJSON = """
      {
        "always": false,
        "minutes": 30,
        "selected": [],
        "keywords": true,
        "sounds": true,
        "rules": {"테스트": "TEST"}
      }
      """
    try? oldJSON.write(to: lib.config, atomically: true, encoding: .utf8)
    let r = Recorder(lib, simulation: true)
    check(!r.prefs.polish, "t9 기본값이 꺼짐이 아님")
    check(r.prefs.rules["테스트"] == "TEST", "t9 기존 rules 손실")

    var stored: String?
    r.polishKeyStore = KeyStore(
      read: { stored.map { .key($0) } ?? .missing },
      save: { stored = $0; return true },
      delete: { stored = nil; return true }
    )
    _ = r.savePolishKey(fakePolishKey)
    check(wait { r.prefs.polish && r.hasPolishKey }, "t9 키 저장 후 자동 켜짐 실패")

    r.prefs.polish = false
    let r2 = Recorder(lib, simulation: true)
    check(!r2.prefs.polish, "t9 끄기 상태가 재시작 후 유지되지 않음")
  }

  // 10. 키 없음·실패 -> 원문 입력 및 이유 안내
  do {
    let dir = root.appending(path: "t10")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = nil
    })
    defer { rig.close() }

    let beforeCount = server.requests.count
    runLocalDictation(rig, text: "키 없이 정돈 켜진 문장입니다")
    check(wait { rig.r.phase == .idle }, "t10 대기 초과")
    check(rig.r.last == "키 없이 정돈 켜진 문장입니다", "t10 원문 미입력")
    check(rig.r.notice == .polish, "t10 키 없음 알림 누락")
    check(server.requests.count == beforeCount, "t10 키 없음 상태에서 API 호출함")
    let trace = latestTrace(in: rig.library)
    check(trace?.polishFailure == "missingKey", "t10 trace failure 불일치: \(String(describing: trace?.polishFailure))")
  }

  check(Polisher.minOutputLength(for: String(repeating: "가", count: 41)) == 7, "t11 41자 하한")
  // 11. 하한 검사: 과도하게 짧아진 응답은 거절하고 원문 입력, 정상 취소/짧은 입력은 허용
  do {
    let dir = root.appending(path: "t11")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    // 11a. 공백 제외 30자 이상 원문에서 15% 미만 응답 -> tooShort 거절, 원문 입력
    let longRaw = "내일 오전 10시에 디자인 리뷰를 진행하려고 했는데 일정이 겹쳐서 오후 3시로 옮기고 회의실도 다시 잡아야 할 것 같습니다"
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "취소."]]]]]
      ])
    }
    runLocalDictation(rig, text: longRaw)
    check(wait { rig.r.phase == .idle }, "t11a 대기 초과")
    check(rig.r.last == longRaw, "t11a 원문 미입력: \(rig.r.last)")
    check(!rig.r.lastPolished, "t11a lastPolished가 true임")
    check(latestTrace(in: rig.library)?.polishFailure == "tooShort", "t11a failure 불일치")

    // 11b. 크게 취소했지만 정상적인 최종 의도(15% 이상)는 허용
    let cancelRaw = "내일 오전 10시에 김치찌개 먹고 회의하자 아 아니다 다 취소하고 그냥 내일 오후 2시에 회의 잡아 줘"
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "내일 오후 2시에 회의 잡아 줘."]]]]]
      ])
    }
    runLocalDictation(rig, text: cancelRaw)
    check(wait { rig.r.phase == .idle }, "t11b 대기 초과")
    check(rig.r.last == "내일 오후 2시에 회의 잡아 줘.", "t11b 정상 취소 정돈 실패: \(rig.r.last)")
    check(rig.r.lastPolished, "t11b lastPolished가 false임")

    // 11c. 공백 제외 30자 미만 원문은 비율 하한 미적용
    let shortRaw = "음 어 그니까 뭐지 아 그냥 하지 마"
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "하지 마."]]]]]
      ])
    }
    runLocalDictation(rig, text: shortRaw)
    check(wait { rig.r.phase == .idle }, "t11c 대기 초과")
    check(rig.r.last == "하지 마.", "t11c 짧은 원문 정돈 실패: \(rig.r.last)")
    check(rig.r.lastPolished, "t11c lastPolished가 false임")
  }

  // 12. 응답 도착 후 메인 큐에 콜백이 올라간 직후 취소하고 새 받아쓰기 시작 -> 세대 검사로 구 응답 무시
  do {
    let dir = root.appending(path: "t12")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    var pendingConn: NWConnection?
    server.handler = { _, conn in
      pendingConn = conn
    }
    runLocalDictation(rig, text: "첫 번째 받아쓰기 문장입니다")
    check(wait { rig.r.phase == .finishing && rig.r.polishing && pendingConn != nil }, "t12 1차 정돈 대기 실패")

    let sent = DispatchSemaphore(value: 0)
    PolishFakeServer.send(pendingConn!, status: 200, json: [
      "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "첫 번째 정돈 응답"]]]]]
    ]) {
      sent.signal()
    }
    sent.wait()
    // RunLoop를 돌리지 않고 대기해 Polisher.complete의 DispatchQueue.main.async 블록이 메인 큐에 대기하게 둔다.
    Thread.sleep(forTimeInterval: 0.15)

    // 메인 큐 콜백 실행 전에 취소하고 곧바로 2차 받아쓰기를 .finishing 단계까지 진입시킨다.
    rig.r.cancel()
    check(rig.r.phase == .idle, "t12 cancel 후 idle 아님")

    rig.server.onCommit = { peer, _ in peer.text("두 번째 받아쓰기 문장입니다") }
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "두 번째 정돈 응답"]]]]]
      ])
    }
    rig.r.key(true)
    rig.r.key(false)
    rig.feed(Data(count: second))
    rig.r.stop()
    check(rig.r.phase == .finishing, "t12 2차 finishing 진입 실패")

    check(wait { rig.r.phase == .idle }, "t12 2차 완료 대기 초과")
    check(rig.r.last == "두 번째 정돈 응답", "t12 구 콜백이 새 받아쓰기를 덮어씀: \(rig.r.last)")
    check(rig.pasted == ["두 번째 정돈 응답"], "t12 입력 이력 불일치: \(rig.pasted)")
  }

  // 13. HTTP 리다이렉트 시 x-goog-api-key 헤더가 다른 주소로 넘어가지 않음
  do {
    let redirectTarget = PolishFakeServer()
    defer { redirectTarget.stop() }

    let dir = root.appending(path: "t13")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    server.handler = { _, conn in
      PolishFakeServer.send(
        conn,
        status: 302,
        json: ["error": ["code": 302, "message": "Found"]],
        headers: ["Location": redirectTarget.url.absoluteString]
      )
    }
    runLocalDictation(rig, text: "리다이렉트 테스트 문장입니다")
    check(wait { rig.r.phase == .idle }, "t13 대기 초과")
    check(redirectTarget.requests.isEmpty, "t13 리다이렉트 대상 서버로 요청이 전달됨")
    check(rig.r.last == "리다이렉트 테스트 문장입니다", "t13 원문 미입력: \(rig.r.last)")
    check(!rig.r.lastPolished, "t13 lastPolished가 true임")
    check(latestTrace(in: rig.library)?.polishFailure == "http_302", "t13 failure 불일치")
  }

  // 14. 터미널류 앱에서는 목록 줄바꿈을 공백으로 평탄화하고, 일반 앱에서는 유지
  do {
    let listOutput = "오늘 할 일:\n1. 키 확인\n2. 테스트\n3. 배포"

    let termDir = root.appending(path: "t14-term")
    let termRig = Rig(termDir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
      r.simulatedDestinationBundleID = "com.apple.Terminal"
    })
    defer { termRig.close() }

    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [["finishReason": "STOP", "content": ["parts": [["text": listOutput]]]]]
      ])
    }
    runLocalDictation(termRig, text: "오늘 할 일은 첫째 키 확인 둘째 테스트 셋째 배포야")
    check(wait { termRig.r.phase == .idle }, "t14-term 대기 초과")
    check(!termRig.r.last.contains("\n") && !termRig.r.last.contains("\r"), "t14-term 터미널 결과에 줄바꿈 포함: \(termRig.r.last)")
    check(termRig.r.last == "오늘 할 일: 1. 키 확인 2. 테스트 3. 배포", "t14-term 평탄화 결과 불일치: \(termRig.r.last)")

    termRig.r.prefs.polish = false
    runLocalDictation(termRig, text: listOutput)
    check(wait { termRig.r.phase == .idle } && termRig.r.last == Polisher.flattenNewlines(listOutput), "t14 끔 줄바꿈")
    let editDir = root.appending(path: "t14-edit")
    let editRig = Rig(editDir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
      r.simulatedDestinationBundleID = "com.apple.TextEdit"
    })
    defer { editRig.close() }

    runLocalDictation(editRig, text: "오늘 할 일은 첫째 키 확인 둘째 테스트 셋째 배포야")
    check(wait { editRig.r.phase == .idle }, "t14-edit 대기 초과")
    check(editRig.r.last == listOutput, "t14-edit 일반 앱 줄바꿈 손실: \(editRig.r.last)")
  }

  // 15. ElevenLabs 막힘 -> 로컬 인식 -> 정돈 성공 (엔진 알림, 정돈 결과, trace 모두 정상)
  do {
    let dir = root.appending(path: "t15")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    rig.server.queue.sync {
      rig.server.onOpen = { peer in
        peer.start()
        peer.fail("auth_error")
        peer.shut(1008)
      }
    }
    server.handler = { req, conn in
      let contents = req.body["contents"] as? [[String: Any]]
      let userText = ((contents?.first?["parts"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
      check(userText.contains("UI 로컬 32000바이트"), "t15 로컬 원문이 정돈 요청에 없음: \(userText)")
      PolishFakeServer.send(conn, status: 200, json: [
        "candidates": [["finishReason": "STOP", "content": ["parts": [["text": "정돈된 로컬 결과입니다."]]]]]
      ])
    }

    rig.r.key(true)
    rig.r.key(false)
    _ = rig.wait(5) { rig.r.phase == .short }
    rig.feed(Data(count: second))
    rig.r.stop()

    check(wait { rig.r.phase == .idle }, "t15 대기 초과")
    check(rig.r.last == "정돈된 로컬 결과입니다.", "t15 정돈 결과 불일치: \(rig.r.last)")
    check(rig.r.lastPolished, "t15 lastPolished가 false임")
    check(rig.pasted == ["정돈된 로컬 결과입니다."], "t15 입력 횟수/내용 불일치: \(rig.pasted)")
    check(rig.r.notice == .cloud, "t15 클라우드 차단 알림 누락: \(String(describing: rig.r.notice))")
    check(rig.r.message.contains("키를 확인"), "t15 엔진 알림 메시지 불일치: \(rig.r.message)")

    let trace = latestTrace(in: rig.library)
    check(trace?.engine == "local", "t15 trace.engine 불일치: \(String(describing: trace?.engine))")
    check(trace?.fallback == "blocked", "t15 trace.fallback 불일치: \(String(describing: trace?.fallback))")
    check(trace?.cloudError == "auth_error", "t15 trace.cloudError 불일치: \(String(describing: trace?.cloudError))")
    check(trace?.polished == true, "t15 trace.polished 불일치: \(String(describing: trace?.polished))")
    check(trace?.polishFailure == nil, "t15 trace.polishFailure가 nil 아님: \(String(describing: trace?.polishFailure))")
    check(trace?.polishMs != nil, "t15 trace.polishMs 누락")
    check(trace?.output == "정돈된 로컬 결과입니다.", "t15 trace.output 불일치: \(String(describing: trace?.output))")
  }

  // 16. ElevenLabs 막힘 + 정돈 실패가 한 받아쓰기에서 겹칠 때 알림 유지, 원문 1회 입력, trace 합동 기록
  do {
    let dir = root.appending(path: "t16")
    let rig = Rig(dir, adjust: { r in
      r.prefs.useCloud = true
      r.prefs.polish = true
      r.prefs.rules = ["유아이": "UI"]
      r.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
      r.simulatedPolish = (fakePolishKey, server.url)
    })
    defer { rig.close() }

    rig.server.queue.sync {
      rig.server.onOpen = { peer in
        peer.start()
        peer.fail("auth_error")
        peer.shut(1008)
      }
    }
    server.handler = { _, conn in
      PolishFakeServer.send(conn, status: 400, json: [
        "error": [
          "code": 400,
          "message": "API key not valid.",
          "status": "INVALID_ARGUMENT",
          "details": [["reason": "API_KEY_INVALID"]]
        ]
      ])
    }

    rig.r.key(true)
    rig.r.key(false)
    _ = rig.wait(5) { rig.r.phase == .short }
    rig.feed(Data(count: second))
    rig.r.stop()

    check(wait { rig.r.phase == .idle }, "t16 대기 초과")
    check(rig.r.last == "UI 로컬 32000바이트", "t16 원문 치환 결과 불일치: \(rig.r.last)")
    check(!rig.r.lastPolished, "t16 lastPolished가 true임")
    check(rig.pasted == ["UI 로컬 32000바이트"], "t16 원문 1회 입력 불일치: \(rig.pasted)")
    check(rig.r.notice == .cloud, "t16 정돈 실패 알림이 클라우드 알림을 덮어씀: \(String(describing: rig.r.notice))")
    check(rig.r.message.contains("키를 확인"), "t16 클라우드 알림 메시지가 덮어써짐: \(rig.r.message)")
    check(rig.r.polishStatus.contains("API 키"), "t16 정돈 상태 미갱신: \(rig.r.polishStatus)")

    let trace = latestTrace(in: rig.library)
    check(trace?.engine == "local", "t16 trace.engine 불일치: \(String(describing: trace?.engine))")
    check(trace?.fallback == "blocked", "t16 trace.fallback 불일치: \(String(describing: trace?.fallback))")
    check(trace?.cloudError == "auth_error", "t16 trace.cloudError 불일치: \(String(describing: trace?.cloudError))")
    check(trace?.polished == false, "t16 trace.polished 불일치: \(String(describing: trace?.polished))")
    check(trace?.polishFailure == "blocked", "t16 trace.polishFailure 불일치: \(String(describing: trace?.polishFailure))")
    check(trace?.polishMs != nil, "t16 trace.polishMs 누락")
    check(trace?.output == "UI 로컬 32000바이트", "t16 trace.output 불일치: \(String(describing: trace?.output))")
  }

  // 두 엔진에 같은 문장을 넣어 중복 치환과 연쇄 치환을 검사한다.
  for cloud in [false, true] {
    for mode in ["off", "success", "failure"] {
      let name = "rules-\(cloud)-\(mode)"
      let rig = Rig(root.appending(path: name), adjust: { r in
        r.prefs.useCloud = cloud
        r.prefs.polish = mode != "off"
        r.prefs.rules = ["유아이": "유아이X", "A": "B", "B": "C"]
        r.simulatedPolish = (fakePolishKey, server.url)
      })
      defer { rig.close() }
      let before = server.requests.count
      rig.flag("engine-rules")
      let expected = "유아이X B 32000바이트"
      server.handler = { _, conn in
        PolishFakeServer.send(conn, status: mode == "success" ? 200 : 503, json: [
          "candidates": [["finishReason": "STOP", "content": ["parts": [["text": expected + "."]]]]]
        ])
      }
      runLocalDictation(rig, text: "유아이 A 32000바이트")
      check(wait { rig.r.phase == .idle }, "\(name) 대기 초과")
      check(server.requests.count == before + (mode == "off" ? 0 : 1), "\(name) 요청 횟수")
      check(rig.r.lastPolished == (mode == "success"), "\(name) 정돈 상태")
      check(rig.pasted == [expected + (mode == "success" ? "." : "")], "\(name) 치환 횟수")
      if mode == "success" { check(rig.r.lastRaw == expected, "\(name) 원문 치환") }
    }
  }

  do {
    let rig = Rig(root.appending(path: "empty-error"), adjust: {
      $0.simulatedFormat = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
    })
    defer { rig.close() }
    rig.server.onOpen = { $0.start(); $0.fail("auth_error") }
    rig.begin()
    check(rig.wait { rig.ops.contains("start") }, "빈 녹음 로컬 전환 실패")
    rig.end()
    let trace = latestTrace(in: rig.library)
    check(trace?.fallback == "blocked" && trace?.cloudError == "auth_error", "빈 녹음 전환 사유 누락")
  }

  if problems.isEmpty {
    print("통과 polish")
    return 0
  }
  for p in problems { print("실패: \(p)") }
  return 1
}
