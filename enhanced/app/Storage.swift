import Foundation

struct Preferences: Codable {
  var dictation: Shortcut?
  var openWindow: Shortcut?
  var always = false
  var minutes = 30
  var selected = Set<String>()
  var keywords = true
  var sounds = true
  private var saveDiagnostics: Bool?
  var diagnosticsEnabled: Bool {
    get { saveDiagnostics ?? true }
    set { saveDiagnostics = newValue }
  }
  // Synthesized decoding leaves this nil for files from before the opt-in change.
  private var previewMigrated: Bool? = true
  private var livePreview: Bool? = false
  var previewEnabled: Bool {
    get { livePreview ?? false }
    set { livePreview = newValue }
  }

  mutating func migratePreviewDefault() -> Bool {
    guard previewMigrated != true else { return false }
    livePreview = false
    previewMigrated = true
    return true
  }
  var rules = ["유아이": "UI", "에이피아이": "API"]
}

struct Library {
  let support, docs: URL
  static let live = Library(
    support: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: "SayMore Enhanced"),
    docs: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appending(
      path: "SayMore"))
  var context: URL { docs.appending(path: "맥락") }
  var meetings: URL { docs.appending(path: "녹음") }
  var config: URL { support.appending(path: "preferences.json") }
  var items: [String] {
    ["키워드.txt"]
      + ["인물", "회의"].flatMap { group -> [String] in
        let names =
          (try? FileManager.default.contentsOfDirectory(atPath: context.appending(path: group).path))
          ?? []
        return names.filter { $0.hasSuffix(".md") && !$0.hasPrefix(".") }.sorted().map {
          group + "/" + $0
        }
      }
  }
  func prepare() throws {
    let fm = FileManager.default
    for dir in [support, meetings, context.appending(path: "인물"), context.appending(path: "회의")] {
      try fm.createDirectory(
        at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    let file = context.appending(path: "키워드.txt")
    if !fm.fileExists(atPath: file.path) {
      try Data().write(to: file, options: .withoutOverwriting)
    }
  }
  func read(_ item: String) throws -> String {
    try FileContext(url: context.appending(path: item)).content()
  }
  func parts(_ prefs: Preferences, meeting: Bool) throws -> [String] {
    try items.filter {
      $0 == "키워드.txt" ? (!meeting || prefs.keywords) : prefs.selected.contains($0)
    }.map(read)
  }
  func recentMeetings() -> [URL] {
    let fm = FileManager.default
    let folders = (try? fm.contentsOfDirectory(
      at: meetings, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    return Array(folders.sorted { $0.lastPathComponent > $1.lastPathComponent }.lazy.filter {
      fm.fileExists(atPath: $0.appending(path: "전사록.txt").path)
        && !fm.fileExists(atPath: $0.appending(path: Journal.marker).path)
    }.prefix(5))
  }

  func unfinished() -> [URL] {
    let folders = try? FileManager.default.contentsOfDirectory(
      at: meetings, includingPropertiesForKeys: nil)
    return (folders ?? []).filter {
      FileManager.default.fileExists(atPath: $0.appending(path: Journal.marker).path)
    }
    .sorted { $0.path > $1.path }
  }
}

// Main thread owns the WAV. The atomic marker binds a transcript to its last
// decoded sample. After a crash the actual byte length wins over the WAV header.
final class Journal {
  static let marker = ".unfinished.json"
  struct State: Codable {
    var text = ""
    var frames = 0
    var parts: [String]
    var rules: [String: String]
    var changes: [ContextChange] = []
    var extra: String { changes.last?.text ?? "" }
  }
  let folder: URL
  private let file: FileHandle
  private(set) var state: State
  private(set) var bytes = 0
  private var saved = 0
  var wav: URL { folder.appending(path: "녹음.wav") }
  var seconds: Int { bytes / 32000 }

  init(folder: URL, new: State? = nil) throws {
    self.folder = folder
    let target = folder.appending(path: "녹음.wav")
    if let new {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try Data(count: 44).write(to: target, options: .withoutOverwriting)
      state = new
    } else {
      state = try JSONDecoder().decode(
        State.self, from: Data(contentsOf: folder.appending(path: Self.marker)))
    }
    file = try FileHandle(forUpdating: target)
    bytes = (Int(try file.seekToEnd()) - 44) & ~1
    guard bytes >= 0, bytes <= Int(UInt32.max) - 36, state.frames >= 0, state.frames <= bytes / 2
    else { throw CocoaError(.fileReadCorruptFile) }
    try checkpoint()
  }

  func append(_ data: Data) throws {
    guard bytes + data.count <= Int(UInt32.max) - 36 else { throw CocoaError(.fileWriteOutOfSpace) }
    try file.write(contentsOf: data)
    bytes += data.count
    if bytes - saved >= 30 * 32000 { try checkpoint() }
  }
  func apply(_ source: any ContextSource) throws {
    let text = try source.content()
    if text != state.extra {
      state.changes.append(ContextChange(frame: bytes / 2, text: text))
    }
    try checkpoint()
  }
  func commit(_ text: String, through frames: Int) throws {
    guard frames >= state.frames, frames <= bytes / 2 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    if !text.isEmpty { state.text += text + "\n" }
    state.frames = frames
    try checkpoint()
  }
  func checkpoint() throws {
    var header = Data()
    func add<T: FixedWidthInteger>(_ x: T) {
      var le = x.littleEndian
      withUnsafeBytes(of: &le) { header.append(contentsOf: $0) }
    }
    header.append(contentsOf: "RIFF".utf8)
    add(UInt32(36 + bytes))
    header.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(UInt32(16000))
    add(UInt32(32000))
    add(UInt16(2))
    add(UInt16(16))
    header.append(contentsOf: "data".utf8)
    add(UInt32(bytes))
    try file.seek(toOffset: 0)
    try file.write(contentsOf: header)
    try file.seek(toOffset: UInt64(44 + bytes))
    try file.synchronize()
    try JSONEncoder().encode(state).write(to: folder.appending(path: Self.marker), options: .atomic)
    try state.text.write(to: folder.appending(path: "전사록.txt"), atomically: true, encoding: .utf8)
    if !state.changes.isEmpty {
      try state.extra.write(
        to: folder.appending(path: "이번 회의 맥락.txt"), atomically: true, encoding: .utf8)
      try JSONEncoder().encode(state.changes).write(
        to: folder.appending(path: "맥락 변경.json"), options: .atomic)
    }
    saved = bytes
  }
  func finish() throws {
    try checkpoint()
    try FileManager.default.removeItem(at: folder.appending(path: Self.marker))
  }
}

func correction(_ original: String, _ edited: String) -> (String, String)? {
  var a = original.split(whereSeparator: { $0.isWhitespace }).map(String.init)
  var b = edited.split(whereSeparator: { $0.isWhitespace }).map(String.init)
  while !a.isEmpty && a.first == b.first {
    a.removeFirst()
    b.removeFirst()
  }
  while !a.isEmpty && a.last == b.last {
    a.removeLast()
    b.removeLast()
  }
  let from = a.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
  let to = b.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
  guard !from.isEmpty, !to.isEmpty, from != to, max(from.count, to.count) <= 40 else { return nil }
  return (from, to)
}

protocol ContextSource {
  func content() throws -> String
}

struct PastedContext: ContextSource {
  var text: String
  func content() -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct FileContext: ContextSource {
  var url: URL
  func content() throws -> String { try String(contentsOf: url, encoding: .utf8) }
}

struct ContextChange: Codable {
  var frame: Int
  var text: String
}
