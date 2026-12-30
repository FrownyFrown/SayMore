import Foundation

func testMigration() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
  let old = root.appending(path: "SayMore" + " K")
  let support = root.appending(path: Library.live.support.lastPathComponent)
  precondition(support.lastPathComponent == "SayMore Enhanced")
  let namespace = "test." + UUID().uuidString
  let oldID = namespace + ".saymore" + "k"
  let id = namespace + ".enhanced"
  let defaults = UserDefaults(suiteName: id)!
  defer {
    try? fm.removeItem(at: root)
    defaults.removePersistentDomain(forName: oldID)
    defaults.removePersistentDomain(forName: id)
  }
  defaults.setPersistentDomain(["first": 17, "shared": 1], forName: oldID)
  defaults.setPersistentDomain(["shared": 2], forName: id)
  for dir in ["models/asr", "runtime-test/bin", "python/version/bin"] {
    try fm.createDirectory(at: old.appending(path: dir), withIntermediateDirectories: true)
  }
  var prefs = Preferences()
  prefs.minutes = 42
  try JSONEncoder().encode(prefs).write(to: old.appending(path: "preferences.json"))
  let weights = "models/asr/weights"
  try Data([42]).write(to: old.appending(path: weights))
  let link = "runtime-test/bin/python"
  let config = "runtime-test/pyvenv.cfg"
  try Data().write(to: old.appending(path: "python/version/bin/python"))
  try fm.createSymbolicLink(
    at: old.appending(path: "python/current"), withDestinationURL: old.appending(path: "python/version"))
  try fm.createSymbolicLink(
    at: old.appending(path: link), withDestinationURL: old.appending(path: "python/current/bin/python"))
  try Data("home = \(old.path)/python/current/bin".utf8).write(to: old.appending(path: config))

  func run(_ migrate: (String, String) throws -> Void) throws {
    try Upgrade.run(support: support, bundleID: id, defaults: defaults, migratePasswords: migrate)
  }
  do {
    try run { from, to in
      precondition(from == oldID && to == id)
      throw CocoaError(.fileReadNoPermission)
    }
    fatalError("expected Keychain failure")
  } catch is Upgrade.PasswordFailure {}
  precondition(!fm.fileExists(atPath: old.path))
  let library = Library(support: support, docs: root)
  precondition(Recorder(library, simulation: true).prefs.minutes == 42)

  for oldPreview in [nil, true, false] as [Bool?] {
    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(prefs)) as! [String: Any]
    legacy.removeValue(forKey: "previewMigrated")
    legacy["livePreview"] = oldPreview
    try JSONSerialization.data(withJSONObject: legacy).write(to: library.config)
    let recorder = Recorder(library, simulation: true)
    precondition(recorder.prefs.minutes == 42 && !recorder.prefs.previewEnabled)
    let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: library.config)) as! [String: Any]
    precondition(saved["livePreview"] as? Bool == false && saved["previewMigrated"] as? Bool == true)
    recorder.prefs.previewEnabled = true
    precondition(Recorder(library, simulation: true).prefs.previewEnabled)
  }
  print("preview opt-in migration and restart passed")
  precondition(fm.fileExists(atPath: support.appending(path: link).path))
  let home = try String(contentsOf: support.appending(path: config), encoding: .utf8)
  precondition(home == "home = \(support.path)/python/current/bin")
  precondition(defaults.integer(forKey: "first") == 17 && defaults.integer(forKey: "shared") == 2)

  defaults.setPersistentDomain(["later": true], forName: oldID)
  var retries = 0
  try run { _, _ in retries += 1 }
  try run { _, _ in fatalError("repeated password migration") }
  precondition(retries == 1 && !defaults.bool(forKey: "later"))

  // Separate first launch with a partially populated model directory.
  defaults.removePersistentDomain(forName: id)
  try fm.createDirectory(at: old.appending(path: "models/asr"), withIntermediateDirectories: true)
  try Data([1]).write(to: old.appending(path: weights))
  try Data([2]).write(to: old.appending(path: "models/asr/extra"))
  try run { from, to in precondition(from == oldID && to == id) }
  let kept = try Data(contentsOf: support.appending(path: weights))
  let extra = try Data(contentsOf: support.appending(path: "models/asr/extra"))
  precondition(kept == Data([42]) && extra == Data([2]))
  print("upgrade: model, Python links, preferences, conflicts, retry and one-time import passed")
}
