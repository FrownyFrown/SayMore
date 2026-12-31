import Foundation

func testTerms() throws {
  try testMicrophoneChoice()
  var failed = [String]()
  func check(_ passed: Bool, _ name: String) { if !passed { failed.append(name) } }
  // 키워드 파일 읽기. engine/context.py와 같은 기준
  precondition(terms(in: "").isEmpty && terms(in: " \n,;\n").isEmpty)
  let notes = "이 파일은 제품 회의에서 쓰는 말입니다.\r\n\r\nSwiftUI, 도서관;세이모어\n버전 3.14\n하나 둘 셋 넷 다섯 여섯\n"
  precondition(terms(in: notes) == ["SwiftUI", "도서관", "세이모어", "버전 3.14"])
  let edge = String(repeating: "가", count: 36)
  precondition(terms(in: "\(edge)\n\(edge)나\na<|b") == [edge])

  // 추가와 삭제는 해당 단어만 바꾼다
  precondition(adding("노션", to: "") == "노션\n" && adding("노션", to: "설명입니다.") == "설명입니다.\n노션\n")
  let added = adding(" 노션 ", to: notes)
  precondition(added == notes.replacingOccurrences(of: "SwiftUI,", with: "노션\nSwiftUI,"))
  precondition(removing("노션", from: added) == notes)
  for same in ["도서관", "", "문장입니다.", edge + "나"] { precondition(adding(same, to: notes) == notes) }
  precondition(removing("도서관", from: notes) == notes.replacingOccurrences(of: " 도서관;", with: ""))
  precondition(removing("SwiftUI", from: notes) == notes.replacingOccurrences(of: "SwiftUI, 도서관;", with: "도서관,"))
  precondition(removing("없음", from: notes) == notes && removing("노션", from: "노션") == "")
  precondition(removing("a", from: "a, b, a\na\n") == "b\n")

  // 다른 단어를 지울 때 줄 끝에 남은 단어가 문장으로 바뀌지 않는다
  check(terms(in: removing("Google", from: "Yahoo!, Google\n")) == ["Yahoo!"], "삭제가 옆 단어를 지움")

  // 맨 위로. 옮기지 못하면 원문을 그대로 돌려준다
  check(movingToTop("세이모어", in: notes)
    == notes.replacingOccurrences(of: "SwiftUI, 도서관;세이모어", with: "세이모어\nSwiftUI, 도서관"), "맨 위로")
  for (word, text) in [("Yahoo!", "세이모어, Yahoo!, Google"), ("Apple Inc.", "파이썬\nApple Inc., 도서관\n"),
                       ("Yahoo!", "Google\nYahoo!,\n"), ("없음", notes)] {
    check(movingToTop(word, in: text) == text, "맨 위로가 원문을 바꿈: \(word)")
  }
  let mixed = "주제 문장입니다.\r\nYahoo!, Google\r\nApple Inc.;파이썬, 도서관;파이썬\n버전 3.14"
  for word in terms(in: mixed) {
    check(Set(terms(in: movingToTop(word, in: mixed))) == Set(terms(in: mixed)), "맨 위로가 단어를 지움: \(word)")
  }

  // ElevenLabs로 보내는 목록
  let rules = ["유아이": "UI"]
  let empty = cloudTerms("")
  precondition(empty.first.isEmpty && empty.library.isEmpty)
  let decomposed = "도서관".decomposedStringWithCanonicalMapping
  let unique = cloudTerms("도서관, UI, \(decomposed)\nUI\na[b]\n" + String(repeating: "가", count: 51))
  precondition(unique.first == ["도서관", "UI"] && unique.library.isEmpty)
  precondition(cloudTerms(decomposed).first[0].unicodeScalars.count == 3)
  func split(_ count: Int, _ width: Int) -> (Int, Int) {
    let words = (0..<count).map { String(format: "%0\(width)d", $0) }
    let result = cloudTerms(words.joined(separator: "\n"))
    precondition(result.first + result.library == Array(words.prefix(result.first.count + 10_000)))
    return (result.first.count, result.library.count)
  }
  precondition(split(100, 9) == (100, 0) && split(101, 9) == (100, 1))
  precondition(split(100, 10) == (90, 10) && split(26, 36) == (25, 1))
  precondition(split(10_101, 5) == (100, 10_000))

  // 치환. 앞의 두 줄은 tests/test_engine.py의 test_replacements와 같은 사례
  precondition(applyRules("유아이와 유아이킷.", ["유아이": "UI", "유아이킷": "UIKit", "UI": "X"]) == "UI와 UIKit.")
  precondition(applyRules("C++", ["C++": "cpp", "": "x"]) == "cpp")
  precondition(applyRules("그대로", [:]) == "그대로" && applyRules("가 나", [" ": "x"]) == "가 나")
  precondition(applyRules("a.b axb", ["a.b": #"$0\1"#]) == #"$0\1 axb"#)
  precondition(applyRules("유아이".decomposedStringWithCanonicalMapping, rules) == "UI")

  // engine이 없는 옛 설정 파일
  let root = temporary.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let library = Library(support: root, docs: root)
  // 편집하는 동안 다른 곳에서 바뀐 파일은 덮지 않는다
  try library.prepare()
  let keywords = "키워드.txt"
  let saved = try library.save("노션\n", to: keywords, replacing: "")
  check(try saved && library.read(keywords) == "노션\n", "키워드 저장")
  try Data("노션\n도서관\n".utf8).write(to: library.context.appending(path: keywords))
  let stale = try library.save("노션\nSwiftUI\n", to: keywords, replacing: "노션\n")
  check(try !stale && library.read(keywords) == "노션\n도서관\n", "바뀐 키워드 파일을 덮음")

  let old = #"{"dictation":{"code":40,"modifiers":2048},"always":true,"minutes":42,"selected":["인물/가.md"],"keywords":false,"sounds":false,"livePreview":true,"previewMigrated":true,"rules":{"파이썬":"Python"}}"#
  try Data(old.utf8).write(to: library.config)
  let recorder = Recorder(library, simulation: true)
  func kept(_ p: Preferences) -> Bool {
    p.dictation == Shortcut(code: 40, modifiers: 2048) && p.always && p.minutes == 42 && p.selected == ["인물/가.md"] && !p.keywords
      && !p.sounds && p.previewEnabled && p.rules == ["파이썬": "Python"]
  }
  precondition(recorder.prefs.engine == nil && recorder.prefs.useCloud && kept(recorder.prefs))
  for cloud in [false, true] {
    recorder.prefs.useCloud = cloud
    let saved = Recorder(library, simulation: true).prefs
    precondition(saved.useCloud == cloud && kept(saved))
  }
  precondition(failed.isEmpty, failed.joined(separator: " / "))
  print("keywords, cloud limits, replacements and old preferences passed")
}
