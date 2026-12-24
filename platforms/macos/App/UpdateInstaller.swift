import AppKit
import CryptoKit
import Darwin
import Security

/// Stage on the destination volume. Never elevate privileges, modify
/// quarantine, or remove the running bundle to make space.
final class UpdateInstaller {
  let app: URL
  private let scratch: URL
  private let candidate: URL
  private let original: UInt64
  private let incoming: UInt64
  private var swapped = false

  static func identity(_ url: URL) throws -> UInt64 {
    var s = stat()
    guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR else {
      throw UpdateFailure.location
    }
    return s.st_ino
  }

  static func location(_ app: URL) throws -> UInt64 {
    let parent = app.deletingLastPathComponent()
    guard app.lastPathComponent == "QuickAttach.app",
      !app.pathComponents.contains("AppTranslocation"),
      FileManager.default.isWritableFile(atPath: parent.path),
      FileManager.default.isWritableFile(atPath: app.path)
    else { throw UpdateFailure.location }
    return try identity(app)
  }

  // A valid code signature alone also accepts ad hoc signatures. Pin the leaf
  // to the installed app's value, never a value supplied by the download.
  static let pinKey = "QACodeSigningCertificateSHA256"

  static func validateSigner(_ code: SecStaticCode, pin: String) throws {
    var signing: CFDictionary?
    guard SecCodeCopySigningInformation(
      code, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
      let chain = (signing as? [String: Any])?[kSecCodeInfoCertificates as String]
        as? [SecCertificate],
      let leaf = chain.first,
      SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
        .map({ String(format: "%02x", $0) }).joined() == pin
    else { throw UpdateFailure.unverified }
  }

  static func validateBundle(
    _ url: URL, release: UpdateRelease, key: Data, pin: String?
  ) throws {
    let plist = url.appendingPathComponent("Contents/Info.plist")
    var code: SecStaticCode?
    guard let info = NSDictionary(contentsOf: plist),
      info["CFBundleIdentifier"] as? String == release.bundle,
      info["CFBundleExecutable"] as? String == "QuickAttach",
      info["CFBundleShortVersionString"] as? String == release.version,
      info["CFBundleVersion"] as? String == String(release.build),
      info["LSMinimumSystemVersion"] as? String == release.minimumOS,
      info["QAUpdatePublicKey"] as? String == key.base64EncodedString(),
      SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(
        code,
        SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), nil)
        == errSecSuccess
    else { throw UpdateFailure.unverified }
    #if QA_UPDATE_CHECK
      // The standalone offline fixture uses an unrelated, ad hoc test agent.
      if release.bundle == "app.quickattach.updatecheck", pin == nil { return }
    #endif
    guard let pin, info[pinKey] as? String == pin else { throw UpdateFailure.unverified }
    try validateSigner(code, pin: pin)
  }

  init(app: URL, original: UInt64, release: UpdateRelease, key: Data, archive: URL) throws {
    self.app = app
    self.original = original
    let fm = FileManager.default
    guard try Self.location(app) == original else { throw UpdateFailure.location }
    // The signature on the manifest authenticates this exact ZIP, before
    // any archive parser sees its contents.
    try release.validate(Data(contentsOf: archive, options: .mappedIfSafe))
    let stage = app.deletingLastPathComponent()
      .appendingPathComponent(".QuickAttach-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(
      at: stage, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    scratch = stage
    candidate = stage.appendingPathComponent("QuickAttach.app", isDirectory: true)
    do {
      let zip = stage.appendingPathComponent("verified.zip")
      try fm.copyItem(at: archive, to: zip)
      try release.validate(Data(contentsOf: zip, options: .mappedIfSafe))
      let extract = Process()
      extract.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      extract.arguments = ["-x", "-k", zip.path, stage.path]
      try extract.run()
      extract.waitUntilExit()
      guard extract.terminationStatus == 0 else { throw UpdateFailure.installation }
      incoming = try Self.identity(candidate)
      try Self.validateBundle(
        candidate, release: release, key: key,
        pin: Bundle.main.object(forInfoDictionaryKey: Self.pinKey) as? String)
      try fm.removeItem(at: zip)
    } catch {
      try? fm.removeItem(at: stage)
      throw error
    }
  }

  func swap() throws {
    guard !swapped, try Self.identity(app) == original,
      try Self.identity(candidate) == incoming,
      renamex_np(app.path, candidate.path, UInt32(RENAME_SWAP)) == 0
    else { throw UpdateFailure.location }
    swapped = true
  }

  // Keep the old bundle on disk if either name changed or rollback failed.
  @discardableResult func rollback() -> Bool {
    guard swapped, (try? Self.identity(app)) == incoming,
      (try? Self.identity(candidate)) == original,
      renamex_np(app.path, candidate.path, UInt32(RENAME_SWAP)) == 0
    else { return false }
    swapped = false
    return true
  }

  func commit() {
    if swapped, (try? Self.identity(candidate)) == original,
      (try? Self.identity(app)) == incoming
    {
      try? FileManager.default.removeItem(at: scratch)
    }
  }

  deinit {
    if !swapped && (try? Self.identity(candidate)) == incoming {
      try? FileManager.default.removeItem(at: scratch)
    }
  }

  func relaunch(restoreAccess: Bool, completion: @escaping (Bool) -> Void) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.activates = false
    configuration.arguments = restoreAccess ? ["--updated", "--previously-trusted"] : ["--updated"]
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { running, error in
      DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
        guard error == nil, let running, !running.isTerminated,
          running.processIdentifier != ProcessInfo.processInfo.processIdentifier,
          running.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path
        else {
          rollback()
          completion(false)
          return
        }
        commit()
        completion(true)
      }
    }
  }
}
