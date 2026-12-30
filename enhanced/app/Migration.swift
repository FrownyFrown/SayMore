import Foundation
import Security

enum Upgrade {
  // The previous directory and service used the same product components.
  private static let previous = ["SayMore", "K"]
  private static let previousName = previous.joined(separator: " ")
  private static let imported = "didImportEnhancedSettingsV1"
  private static let passwords = "didImportEnhancedPasswordsV1"
  struct PasswordFailure: Error { let cause: Error }
  private static let fm = FileManager.default

  static func run(
    support: URL, bundleID: String, defaults: UserDefaults = .standard,
    migratePasswords: (String, String) throws -> Void = movePasswords
  ) throws {
    var current = defaults.persistentDomain(forName: bundleID) ?? [:]
    let namespace = bundleID.split(separator: ".").dropLast().joined(separator: ".")
    let oldID = namespace + "." + previous.joined().lowercased()

    if current[imported] as? Bool != true {
      let old = support.deletingLastPathComponent().appending(path: previousName)
      if fm.fileExists(atPath: old.path) {
        try moveMissing(old, to: support)
      }
      // Also retry after an interruption between the rename and path repair.
      if fm.fileExists(atPath: support.path) {
        try relocatePython(from: old, to: support)
      }
      let legacy = defaults.persistentDomain(forName: oldID) ?? [:]
      current.merge(legacy) { existing, _ in existing }
      current[imported] = true
      defaults.setPersistentDomain(current, forName: bundleID)
    }
    // A locked Keychain must not block dictation or repeat the file import.
    if current[passwords] as? Bool != true {
      do {
        try migratePasswords(oldID, bundleID)
      } catch {
        throw PasswordFailure(cause: error)
      }
      defaults.set(true, forKey: passwords)
    }
  }

  // Normally a single rename. Merge missing models after a partial installation,
  // leaving conflicts in place and never following links into another directory.
  private static func moveMissing(_ source: URL, to target: URL, models: Bool = false) throws {
    if !fm.fileExists(atPath: target.path) {
      try fm.moveItem(at: source, to: target)
      return
    }
    for dir in [source, target] {
      let values = try dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
      guard values.isDirectory == true, values.isSymbolicLink != true else { return }
    }
    for item in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
      let dest = target.appending(path: item.lastPathComponent)
      let merge = models || item.lastPathComponent == "models"
      if merge || !fm.fileExists(atPath: dest.path) {
        try moveMissing(item, to: dest, models: merge)
      }
    }
    // rmdir only removes an empty directory. Conflicting originals stay intact.
    _ = rmdir(source.path)
  }

  // uv uses absolute links both for the managed interpreter and the virtualenv.
  private static func relocatePython(from old: URL, to root: URL) throws {
    let prefix = old.path + "/python/"
    let python = root.appending(path: "python")
    func repair(_ url: URL) throws {
      guard let path = try? fm.destinationOfSymbolicLink(atPath: url.path),
        path.hasPrefix(prefix) else { return }
      let temp = url.deletingLastPathComponent().appending(path: UUID().uuidString)
      try fm.createSymbolicLink(
        atPath: temp.path, withDestinationPath: python.path + "/" + path.dropFirst(prefix.count))
      defer { try? fm.removeItem(at: temp) }
      guard rename(temp.path, url.path) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
    }
    if fm.fileExists(atPath: python.path) {
      for link in try fm.contentsOfDirectory(at: python, includingPropertiesForKeys: nil) {
        try repair(link)
      }
    }
    for dir in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    where dir.lastPathComponent.hasPrefix("runtime-") {
      try repair(dir.appending(path: "bin/python"))
      let config = dir.appending(path: "pyvenv.cfg")
      if fm.fileExists(atPath: config.path) {
        let text = try String(contentsOf: config, encoding: .utf8)
        if text.contains(prefix) {
          try text.replacingOccurrences(of: prefix, with: python.path + "/")
            .write(to: config, atomically: true, encoding: .utf8)
        }
      }
    }
  }

  // Change the service in place without reading password data or overwriting
  // an account that already exists under the new service.
  static func movePasswords(from oldID: String, to newID: String) throws {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: oldID,
      kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return }
    guard status == errSecSuccess, let items = result as? [[CFString: Any]] else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
    for item in items {
      guard let account = item[kSecAttrAccount] as? String else { continue }
      let match: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: oldID, kSecAttrAccount: account,
      ]
      let update = SecItemUpdate(match as CFDictionary, [kSecAttrService: newID] as CFDictionary)
      guard [errSecSuccess, errSecDuplicateItem, errSecItemNotFound].contains(update) else {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(update))
      }
    }
  }
}
