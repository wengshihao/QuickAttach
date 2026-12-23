import Bridge
import Foundation

public typealias JSON = [String: Any]
public struct Pick: Decodable {
  public let id: String, revision: UInt64, recentAt: Int64, reasons: [String],
    conflictGroup: String?, score: Double
}
public struct Decision: Decodable {
  public let items: [Pick], sessionId: String, revision: UInt64, mode: String
}
public enum Failure: Error {
  case bridge, invalid, unavailable, limit, changed, permission, decode, noImage
}
public final class Engine {
  private let raw = qa_create_v1()
  private let lock = NSLock()
  public init() {}
  deinit { qa_destroy_v1(raw) }
  public func call(_ request: JSON) throws -> Data {
    let payload = try JSONSerialization.data(
      withJSONObject: request.merging(["version": 1]) { _, new in new })
    lock.lock()
    defer { lock.unlock() }
    guard let ptr = String(decoding: payload, as: UTF8.self).withCString({ qa_request_v1(raw, $0) })
    else { throw Failure.bridge }
    defer { qa_free_v1(ptr) }
    return Data(bytes: ptr, count: strlen(ptr))
  }
  public func rank(_ events: [JSON] = [], query: JSON) throws -> Decision {
    try JSONDecoder().decode(Decision.self, from: call(["events": events, "query": query]))
  }
}
public func millis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
