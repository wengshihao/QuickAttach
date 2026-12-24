import AppKit
import CryptoKit
import Foundation
import Security

func requireFailure(_ work: () throws -> Void) {
  do {
    try work()
    fatalError("Unexpectedly accepted an invalid update")
  } catch {}
}

// Offline fixture. The archive contains a disposable agent with no
// QuickAttach data, entitlements or permissions. No production keys used.
@main struct UpdateCheck {
  static func main() throws {
    let base = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
    let fm = FileManager.default
    let app = base.appendingPathComponent("QuickAttach.app")
    let zip = base.appendingPathComponent("fixture.zip")
    let key = P256.Signing.PrivateKey()
    let pub = key.publicKey.x963Representation
    let info = base.appendingPathComponent("new/QuickAttach.app/Contents/Info.plist")
    var values =
      try PropertyListSerialization.propertyList(
        from: Data(contentsOf: info),
        format: nil) as! [String: Any]
    values["QAUpdatePublicKey"] = pub.base64EncodedString()
    try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(
      to: info)
    func run(_ tool: String, _ args: [String]) throws {
      let command = Process()
      command.executableURL = URL(fileURLWithPath: tool)
      command.currentDirectoryURL = base
      command.arguments = args
      try command.run()
      command.waitUntilExit()
      precondition(command.terminationStatus == 0)
    }
    try run(
      "/usr/bin/codesign", ["--force", "-s", "-", "--options", "runtime", "new/QuickAttach.app"])
    var adHoc: SecStaticCode?
    precondition(
      SecStaticCodeCreateWithPath(
        base.appendingPathComponent("new/QuickAttach.app") as CFURL, [], &adHoc)
        == errSecSuccess)
    requireFailure {
      try UpdateInstaller.validateSigner(adHoc!, pin: String(repeating: "0", count: 64))
    }
    print("PASS ad hoc signature rejected by the app certificate check")
    try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "new/QuickAttach.app", "fixture.zip"])
    let bytes = try Data(contentsOf: zip)
    var release = UpdateRelease(
      bundle: UpdateRelease.identifier, version: "0.10.0", build: 10,
      minimumOS: "14.0", size: bytes.count, sha256: Data(SHA256.hash(data: bytes)))
    let encoder = JSONEncoder()
    let legacy = try encoder.encode(release)
    let oldFeed = try encoder.encode(
      UpdateRelease.Envelope(payload: legacy, signature: key.signature(for: legacy).derRepresentation))
    precondition(try! UpdateRelease.verify(oldFeed, key: pub).highlights == nil)
    let notes = UpdateRelease.Highlights(en: "Find files faster.", zhHans: "更快找到文件。")
    precondition(!UpdateRelease.Highlights(en: "", zhHans: notes.zhHans).isValid)
    precondition(!UpdateRelease.Highlights(en: "Two\nlines", zhHans: notes.zhHans).isValid)
    precondition(!UpdateRelease.Highlights(en: notes.en, zhHans: String(repeating: "字", count: 46)).isValid)
    release.highlights = notes
    let payload = try encoder.encode(release)
    let signature = try key.signature(for: payload).derRepresentation
    let feed = try encoder.encode(UpdateRelease.Envelope(payload: payload, signature: signature))
    let checked = try UpdateRelease.verify(feed, key: pub)
    precondition(checked.highlights?.text(for: "zh-Hans") == notes.zhHans)
    precondition(checked.highlights?.text(for: "en") == notes.en)
    precondition(checked.highlights?.text(for: nil) == notes.en)
    requireFailure {
      var edited = checked
      edited.highlights = .init(en: "Changed", zhHans: notes.zhHans)
      let tampered = try encoder.encode(
        UpdateRelease.Envelope(payload: encoder.encode(edited), signature: signature))
      _ = try UpdateRelease.verify(tampered, key: pub)
    }
    print("PASS signed bilingual highlights, tamper detection and legacy feed")
    precondition(try! checked.newer(than: "0.9.9", build: 9))
    precondition(try! !checked.newer(than: "0.10.0", build: 10))
    precondition(try! !checked.newer(than: "1.0.0", build: 8))
    precondition(try! !checked.newer(than: "0.9.0", build: 11))
    precondition(UpdateRelease.components("0.10.0-beta") == nil)
    precondition(UpdateDownload.allowed(checked.archive))
    precondition(!UpdateDownload.allowed(URL(string: "https://github.com.evil.example/x")))
    precondition(!UpdateDownload.allowed(URL(string: "http://github.com/x")))
    requireFailure {
      _ = try UpdateRelease.verify(
        feed, key: P256.Signing.PrivateKey().publicKey.x963Representation)
    }
    requireFailure {
      let changed = try encoder.encode(
        UpdateRelease.Envelope(payload: payload + Data([32]), signature: signature))
      _ = try UpdateRelease.verify(changed, key: pub)
    }
    requireFailure { try checked.validate(bytes + Data([0])) }
    let old = try UpdateInstaller.location(app)
    func stage() throws -> UpdateInstaller {
      try UpdateInstaller(app: app, original: old, release: checked, key: pub, archive: zip)
    }
    requireFailure {
      _ = try UpdateInstaller(
        app: app, original: old, release: checked,
        key: Data(repeating: 0, count: 65), archive: zip)
    }
    precondition(try! UpdateInstaller.identity(app) == old)
    print("PASS signed feed, ZIP, version, host and bundle validation")
    do {
      let first = try stage()
      try first.swap()
      precondition(try! UpdateInstaller.identity(app) != old)
      precondition(first.rollback())
      precondition(try! UpdateInstaller.identity(app) == old)
      precondition(fm.fileExists(atPath: app.appendingPathComponent("Contents/Resources/old").path))
    }
    print("PASS atomic replacement and rollback")
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let second = try stage()
    try second.swap()
    second.relaunch(restoreAccess: false) { success in
      let flag = base.appendingPathComponent("restarted")
      guard success, fm.fileExists(atPath: flag.path) else {
        print("FAIL launch or readiness signal")
        exit(1)
      }
      precondition(
        !fm.fileExists(atPath: app.appendingPathComponent("Contents/Resources/old").path))
      precondition(
        !(try! fm.contentsOfDirectory(atPath: base.path)).contains { $0.hasPrefix(".QuickAttach-") }
      )
      print("PASS native agent launched updated executable and previous bundle retired")
      exit(0)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(3) }
    RunLoop.main.run()
  }
}
