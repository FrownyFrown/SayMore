import Foundation
import Security

enum CloudFailure: Error, Equatable {
  case temporary  // 이번 받아쓰기만 로컬
  case quota  // 1시간 동안 로컬
  case blocked(String)  // 키나 설정을 고칠 때까지 로컬. 값은 앱이 정한 안내문
}

// 받아쓰기 한 번에 하나씩 만들며, 만들면 바로 접속한다.
// 모든 호출과 콜백은 메인 스레드. done은 최대 한 번 호출한다.
// 서버 오류 문자열, 키, URL은 어디에도 출력하거나 넘기지 않는다.
final class Cloud: NSObject {
  static let official = URL(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!

  static var connectTimeout: TimeInterval = 3
  static var commitTimeout: TimeInterval = 3
  static var backlogLimit = 160_000  // 5초
  static var sendInterval: TimeInterval = 0.05  // 0.4초 조각과 곱해 실시간의 8배가 상한

  // 16kHz, 16비트, 모노: 1초 = 32,000바이트
  private static let minimumChunk = 3_200
  private static let maximumChunk = 12_800
  private static let minimumSegment = 16_000  // 0.5초보다 짧은 확정은 거절될 수 있다
  private static let quietCommit = 640_000  // 20초부터 조용한 조각에서 확정
  private static let forcedCommit = 960_000  // 30초. 서버의 36초 자동 확정보다 먼저
  private static let quietLevel = 0.01  // RMS, 약 -40dBFS

  private let terms: (first: [String], library: [String])
  private var done: ((Result<String, CloudFailure>) -> Void)?
  private var session: URLSession!
  private var socket: URLSessionWebSocketTask!

  private let openedAt = Cloud.now
  private var started = false
  private var finishing = false
  private var sending = false
  private var firstChunk = true
  private var offset = 0  // take에서 보낸 위치
  private var segment = 0  // 직전 확정 뒤 보낸 바이트
  private var nextSend: TimeInterval = 0
  private var progressAt: TimeInterval = 0  // 종료 뒤 멈춘 전송을 찾는 기준
  private var finalCommitAt: TimeInterval?
  private var requested = 0
  private var committed = [String]()
  private(set) var termsRejected = false  // 거절돼도 받아쓰기는 힌트 없이 계속된다
  private(set) var errorType: String?

  private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

  init(
    key: String, terms: (first: [String], library: [String]), endpoint: URL = Cloud.official,
    done: @escaping (Result<String, CloudFailure>) -> Void
  ) {
    self.terms = terms
    self.done = done
    super.init()
    var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
    parts?.queryItems = [
      URLQueryItem(name: "model_id", value: "scribe_v3_live"),
      URLQueryItem(name: "audio_format", value: "pcm_16000"),
      URLQueryItem(name: "language_code", value: "ko"),
      URLQueryItem(name: "commit_strategy", value: "manual"),
    ]
    var request = URLRequest(url: parts?.url ?? endpoint)
    request.setValue(key, forHTTPHeaderField: "xi-api-key")
    session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
    socket = session.webSocketTask(with: request)
    receive()
    socket.resume()
  }

  /// take는 녹음 시작부터 쌓인 소리 전체. finish 뒤에도 done이 올 때까지 계속 부른다.
  func tick(_ take: Data) {
    guard done != nil else { return }
    let now = Cloud.now
    guard started else {
      if now - openedAt > Cloud.connectTimeout { complete(.failure(.temporary)) }
      return
    }
    if let finalCommitAt {
      if now - finalCommitAt > Cloud.commitTimeout { complete(.failure(.temporary)) }
      return
    }
    let waiting = max(0, take.count - offset) & ~1
    if waiting > Cloud.backlogLimit || (finishing && now - progressAt > Cloud.commitTimeout) {
      complete(.failure(.temporary))
      return
    }
    guard !sending, now >= nextSend else { return }

    if waiting >= Cloud.minimumChunk || (finishing && waiting > 0) {
      let from = take.startIndex + offset
      let chunk = take.subdata(in: from..<from + min(waiting, Cloud.maximumChunk))
      offset += chunk.count
      let length = segment + chunk.count
      sendAudio(
        chunk,
        commit: length >= Cloud.forcedCommit
          || (length >= Cloud.quietCommit && Cloud.isQuiet(chunk)))
    } else if finishing, segment < Cloud.minimumSegment {
      sendAudio(Data(count: min(Cloud.minimumSegment - segment, Cloud.maximumChunk)), commit: false)
    } else if finishing {
      finalCommitAt = now
      sendAudio(Data(), commit: true)
    }
  }

  func finish() {
    guard !finishing else { return }
    finishing = true
    progressAt = Cloud.now
  }

  func close() {
    done = nil
    socket.cancel(with: .normalClosure, reason: nil)
    session.finishTasksAndInvalidate()  // 세션이 delegate로 잡고 있는 self를 놓는다
  }

  private func complete(_ result: Result<String, CloudFailure>) {
    guard let done else { return }
    close()
    done(result)
  }

  // MARK: 보내기

  private func sendAudio(_ pcm: Data, commit: Bool) {
    var message: [String: Any] = [
      "message_type": "input_audio_chunk", "audio_base_64": pcm.base64EncodedString(),
      "commit": commit, "sample_rate": 16_000,
    ]
    if firstChunk, !terms.library.isEmpty { message["keyterm_library"] = terms.library }
    firstChunk = false
    segment = commit ? 0 : segment + pcm.count
    if commit { requested += 1 }
    // 타이머가 조금 늦어도 평균 속도는 유지하고, 밀린 몫을 한꺼번에 몰아 보내지는 않는다.
    let now = Cloud.now
    nextSend = max(nextSend, now - Cloud.sendInterval) + Cloud.sendInterval
    send(message)
  }

  private func send(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else {
      complete(.failure(.temporary))
      return
    }
    sending = true
    progressAt = Cloud.now
    socket.send(.string(String(decoding: data, as: UTF8.self))) { [weak self] error in
      // 전송 실패는 연결 종료로 이어진다. 먼저 와 있는 오류 메시지를 읽도록 receive가 분류한다.
      if error == nil { self?.sending = false }
    }
  }

  private static func isQuiet(_ pcm: Data) -> Bool {
    let sum = pcm.withUnsafeBytes { bytes in
      stride(from: 0, to: bytes.count - 1, by: 2).reduce(0.0) { sum, i in
        let value = Double(bytes.loadUnaligned(fromByteOffset: i, as: Int16.self)) / 32_768
        return sum + value * value
      }
    }
    return sum < quietLevel * quietLevel * Double(pcm.count / 2)
  }

  // MARK: 받기

  private func receive() {
    socket.receive { [weak self] result in
      guard let self, self.done != nil else { return }
      switch result {
      case .success(let message):
        switch message {
        case .string(let text): self.handle(Data(text.utf8))
        case .data(let data): self.handle(data)
        @unknown default: break
        }
        if self.done != nil { self.receive() }
      case .failure:
        self.disconnected()
      }
    }
  }

  private func handle(_ data: Data) {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let type = object["message_type"] as? String
    else { return }
    switch type {
    case "session_started":
      guard !started else { return }
      started = true
      progressAt = Cloud.now
      if !terms.first.isEmpty { send(["message_type": "update_keyterms", "keyterms": terms.first]) }
    case "committed_transcript":
      // 요청하지 않은 확정이나 글자가 없는 확정은 끝을 셀 수 없게 만든다. 로컬에서 전체를 다시 인식한다.
      guard let text = object["text"] as? String, committed.count < requested else {
        complete(.failure(.temporary))
        return
      }
      committed.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
      if finalCommitAt != nil, committed.count == requested {
        complete(.success(committed.filter { !$0.isEmpty }.joined(separator: " ")))
      }
    case "keyterms_update_rejected":
      termsRejected = true
    default:
      if let failure = Cloud.failure(type) {
        errorType = type
        complete(.failure(failure))
      } else if object["error"] != nil {
        errorType = "unknown"
        complete(.failure(.temporary))
      }
    }
  }

  private static func failure(_ type: String) -> CloudFailure? {
    switch type {
    case "quota_exceeded": return .quota
    case "auth_error": return .blocked("ElevenLabs API 키를 확인하세요.")
    case "unaccepted_terms": return .blocked("ElevenLabs 사이트에서 음성 인식 약관에 동의하세요.")
    case "invalid_request", "input_error", "chunk_size_exceeded":
      return .blocked("ElevenLabs 연결 설정을 확인하세요.")
    case "error", "rate_limited", "resource_exhausted", "queue_overflow", "transcriber_error",
      "session_time_limit_exceeded", "commit_throttled", "insufficient_audio_activity":
      return .temporary
    default: return nil
    }
  }

  private func disconnected() {
    let status = (socket.response as? HTTPURLResponse)?.statusCode ?? 0
    if status > 0, errorType == nil { errorType = "http_\(status)" }
    let failure: CloudFailure
    switch status {
    case 402: failure = .quota
    case 401: failure = .blocked("ElevenLabs API 키를 확인하세요.")
    case 403: failure = .blocked("ElevenLabs API 키의 권한을 확인하세요.")
    case 408, 429: failure = .temporary
    case 400..<500: failure = .blocked("ElevenLabs 연결 설정을 확인하세요.")
    default: failure = .temporary
    }
    complete(.failure(failure))
  }
}

extension Cloud: URLSessionTaskDelegate {
  // 이동을 허용하면 xi-api-key 헤더가 다른 주소로도 전달된다.
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    disconnected()
  }
}

// 시험은 같은 모양의 값을 넣어 키체인을 대신한다. 모든 호출은 키체인 확인 창에서 멈출 수 있다.
struct KeyStore {
  enum Reading { case key(String), missing, failed }
  var read: () -> Reading
  var save: (String) -> Bool
  var delete: () -> Bool

  static let keychain = keychain(account: "elevenlabs-api-key")

  static func keychain(account: String) -> KeyStore {
    let item: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: "com.saymore.enhanced",
      kSecAttrAccount: account,
    ]
    return KeyStore(
      read: {
        var query = item
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess, let data = result as? Data, !data.isEmpty,
          let key = String(data: data, encoding: .utf8)
        else { return .failed }
        return .key(key)
      },
      save: { key in
        let value = [kSecValueData: Data(key.utf8)]
        let status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(item.merging(value) { $1 } as CFDictionary, nil) == errSecSuccess
      },
      delete: {
        let status = SecItemDelete(item as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
      })
  }
}
