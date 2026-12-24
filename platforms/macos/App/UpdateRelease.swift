import CryptoKit
import Foundation

enum UpdateFailure: Error {
  case unverified, incompatible, installation, location, connection, missing
}

/// Only the signed document supplies version and archive identities. URLs
/// are derived locally, never taken from a release description or redirect.
struct UpdateRelease: Codable {
  #if QA_UPDATE_CHECK
    static let identifier = "app.quickattach.updatecheck"
  #else
    static let identifier = "app.quickattach.local"
  #endif
  static let repo = "https://github.com/wengshihao/QuickAttach/releases"
  static let feed = URL(string: repo + "/latest/download/QuickAttach-update.json")!
  static let maxArchive = 32 * 1024 * 1024

  let bundle: String
  let version: String
  let build: Int
  let minimumOS: String
  let size: Int
  let sha256: Data
  // Older manifests have no highlights. Older clients ignore this signed field.
  var highlights: Highlights?
  var filename: String { "QuickAttach-\(version)-arm64.zip" }
  var archive: URL { URL(string: Self.repo + "/download/v\(version)/" + filename)! }

  struct Envelope: Codable {
    let payload: Data
    let signature: Data
  }

  struct Highlights: Codable, Equatable {
    let en: String
    let zhHans: String

    enum CodingKeys: String, CodingKey {
      case en
      case zhHans = "zh-Hans"
    }

    var isValid: Bool {
      func fits(_ text: String, limit: Int) -> Bool {
        (1...limit).contains(text.count)
          && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
          && text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
      }
      return fits(en, limit: 110) && fits(zhHans, limit: 45)
    }

    func text(for language: String?) -> String? {
      guard isValid else { return nil }
      return language?.hasPrefix("zh") == true ? zhHans : en
    }
  }

  static func components(_ version: String, count: ClosedRange<Int> = 3...3) -> [Int]? {
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard count.contains(parts.count) else { return nil }
    let values = parts.compactMap { part -> Int? in
      guard part.count <= 6, let n = Int(part), n >= 0, String(n) == part else { return nil }
      return n
    }
    return values.count == parts.count ? values : nil
  }

  static func verify(_ data: Data, key: Data) throws -> Self {
    let decoder = JSONDecoder()
    guard data.count <= 16_384, let envelope = try? decoder.decode(Envelope.self, from: data),
      let pub = try? P256.Signing.PublicKey(x963Representation: key),
      let sig = try? P256.Signing.ECDSASignature(derRepresentation: envelope.signature),
      pub.isValidSignature(sig, for: envelope.payload),
      let release = try? decoder.decode(Self.self, from: envelope.payload),
      release.bundle == identifier, release.build > 0,
      components(release.version) != nil, components(release.minimumOS, count: 2...3) != nil,
      release.sha256.count == 32, (1...maxArchive).contains(release.size)
    else { throw UpdateFailure.unverified }
    return release
  }

  func newer(than version: String, build: Int) throws -> Bool {
    guard let local = Self.components(version), let remote = Self.components(self.version),
      let os = Self.components(minimumOS, count: 2...3)
    else { throw UpdateFailure.incompatible }
    guard self.build > build, local.lexicographicallyPrecedes(remote) else { return false }
    let required = OperatingSystemVersion(
      majorVersion: os[0], minorVersion: os[1], patchVersion: os.count > 2 ? os[2] : 0)
    guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else {
      throw UpdateFailure.incompatible
    }
    return true
  }

  func validate(_ bytes: Data) throws {
    guard bytes.count == size, Data(SHA256.hash(data: bytes)) == sha256 else {
      throw UpdateFailure.unverified
    }
  }
}
