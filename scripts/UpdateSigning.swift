import CryptoKit
// Maintainer-only tool. The private key is generated and used by Keychain.
import Foundation
import Security

@main
struct Signing {
  static let tag = Data("app.quickattach.local.updates.p256.v1".utf8)
  static func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
  }

  static func signingKey(create: Bool) -> SecKey {
    let query: [CFString: Any] = [
      kSecClass: kSecClassKey, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
      kSecAttrApplicationTag: tag, kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
      kSecReturnRef: true,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let item { return item as! SecKey }
    guard create && status == errSecItemNotFound else {
      fail("QuickAttach signing key unavailable (\(status)). No key created.")
    }
    let attributes: [CFString: Any] = [
      kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
      kSecAttrLabel: "QuickAttach Update Signing",
      kSecPrivateKeyAttrs: [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag]
        as [CFString: Any],
    ]
    var error: Unmanaged<CFError>?
    guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
      fail("Keychain could not create the QuickAttach key.")
    }
    return key
  }

  static func main() throws {
    let args = CommandLine.arguments
    let info = NSDictionary(contentsOfFile: "platforms/macos/Info.plist")!
    let pinned = info["QAUpdatePublicKey"] as? String
    let create = args.count == 2 && args[1] == "--create"
    let show = args.count == 2 && args[1] == "--public"
    let test = args.count == 2 && args[1] == "--self-test"
    guard create || show || test || args.count == 3 else {
      fail("usage: scripts/update-sign --public | --create | --self-test | archive.zip output.json")
    }
    let key = signingKey(create: create && pinned == nil)
    guard let pub = SecKeyCopyPublicKey(key),
      let bytes = SecKeyCopyExternalRepresentation(pub, nil) as Data?
    else { fail("Cannot read public key.") }
    if let pinned, bytes.base64EncodedString() != pinned {
      fail("This signing key does not match the public key pinned in the app.")
    }
    if create || show {
      print(bytes.base64EncodedString())
      return
    }
    if test {
      let message = Data(("QuickAttach signing check " + UUID().uuidString).utf8)
      let verifier = try P256.Signing.PublicKey(x963Representation: bytes)
      guard pinned != nil,
        let der = SecKeyCreateSignature(
          key, .ecdsaSignatureMessageX962SHA256, message as CFData, nil) as Data?,
        verifier.isValidSignature(
          try P256.Signing.ECDSASignature(derRepresentation: der),
          for: message)
      else { fail("Signing check failed.") }
      print("PASS Keychain signature matches the application's public key")
      return
    }
    guard pinned != nil,
      let version = info["CFBundleShortVersionString"] as? String,
      let build = Int(info["CFBundleVersion"] as? String ?? ""),
      let os = info["LSMinimumSystemVersion"] as? String,
      info["CFBundleIdentifier"] as? String == UpdateRelease.identifier
    else { fail("Missing update metadata.") }
    let path = "docs/releases/\(version).json"
    guard let notes = FileManager.default.contents(atPath: path),
      let highlights = try? JSONDecoder().decode(UpdateRelease.Highlights.self, from: notes),
      highlights.isValid
    else { fail("Add single-line update highlights to \(path) in en (1–110) and zh-Hans (1–45).") }
    let archive = URL(fileURLWithPath: args[1])
    let data = try Data(contentsOf: archive, options: .mappedIfSafe)
    let release = UpdateRelease(
      bundle: UpdateRelease.identifier, version: version,
      build: build, minimumOS: os, size: data.count, sha256: Data(SHA256.hash(data: data)),
      highlights: highlights)
    guard release.filename == archive.lastPathComponent else { fail("Unexpected archive name.") }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let payload = try encoder.encode(release)
    guard
      let signature = SecKeyCreateSignature(
        key, .ecdsaSignatureMessageX962SHA256,
        payload as CFData, nil) as Data?
    else { fail("Keychain signing failed.") }
    let envelope = try encoder.encode(
      UpdateRelease.Envelope(payload: payload, signature: signature))
    let verified = try UpdateRelease.verify(envelope, key: bytes)
    guard verified.highlights == highlights else { fail("Signed update highlights differ.") }
    try verified.validate(data)
    try envelope.write(to: URL(fileURLWithPath: args[2]), options: .atomic)
    print("Signed and verified QuickAttach \(version) (\(build))")
  }
}
