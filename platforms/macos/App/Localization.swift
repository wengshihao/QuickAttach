import Foundation

/// The main app ships both .lproj folders. English source strings are also
/// usable by the standalone Swift test tools without a resource bundle.
func L(_ key: String, _ arguments: CVarArg...) -> String {
  let text = Bundle.main.localizedString(forKey: key, value: key, table: nil)
  guard !arguments.isEmpty else { return text }
  return String(format: text, locale: Locale.current, arguments: arguments)
}
