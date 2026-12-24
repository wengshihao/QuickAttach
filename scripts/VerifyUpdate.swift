import Foundation

/// Exercise the production installer checks on the unpacked release before
/// keeping any update assets. This tool never launches or replaces the app.
@main struct VerifyUpdate {
  static func main() throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    guard let source = NSDictionary(contentsOfFile: "platforms/macos/Info.plist"),
      let pub = source["QAUpdatePublicKey"] as? String, let key = Data(base64Encoded: pub),
      let pin = source[UpdateInstaller.pinKey] as? String
    else { throw UpdateFailure.unverified }
    let feed = try Data(contentsOf: folder.appendingPathComponent("QuickAttach-update.json"))
    let release = try UpdateRelease.verify(feed, key: key)
    try release.validate(Data(contentsOf: folder.appendingPathComponent(release.filename)))
    let app = folder.appendingPathComponent("unzipped/QuickAttach.app")
    try UpdateInstaller.validateBundle(app, release: release, key: key, pin: pin)
    print("Update accepted by the production manifest, archive and signing checks")
  }
}
