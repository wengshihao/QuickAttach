import CoreGraphics
import Foundation

public struct Digest {
  public let area: Int?, interior: Int?, count: Int, identical: Bool, pages: [[String: Int]]
}
public enum PDFIssue: String, Error {
  case budget = "Limit per PDF is 25 MiB and 30 pages"
  case encrypted = "Encrypted PDFs cannot be compared"
  case invalid = "Could not read the PDF"
  case layout = "Page sizes or orientations differ"
  case count = "Page counts differ"
  case changed = "The file changed"
  case timeout = "Comparison timed out or was canceled"
}
public final class PDFPair {
  let left: CGPDFDocument, right: CGPDFDocument
  public let identical: Bool
  public init(_ a: File, _ b: File) throws {
    guard a.valid(), b.valid() else { throw PDFIssue.changed }
    guard max(a.stamp.size, b.stamp.size) <= 25 * 1024 * 1024 else { throw PDFIssue.budget }
    let x = try Data(contentsOf: a.url)
    let y = try Data(contentsOf: b.url)
    guard a.valid(), b.valid() else { throw PDFIssue.changed }
    identical = x == y
    guard let p = CGDataProvider(data: x as CFData), let q = CGDataProvider(data: y as CFData),
      let u = CGPDFDocument(p), let v = CGPDFDocument(q)
    else { throw PDFIssue.invalid }
    guard !u.isEncrypted, !v.isEncrypted else { throw PDFIssue.encrypted }
    guard max(u.numberOfPages, v.numberOfPages) <= 30 else { throw PDFIssue.budget }
    guard u.numberOfPages == v.numberOfPages else { throw PDFIssue.count }
    guard u.numberOfPages > 0 else { throw PDFIssue.invalid }
    left = u
    right = v
  }
  static func render(_ p: CGPDFPage) throws -> CGContext {
    let box = p.getBoxRect(.cropBox)
    guard box.width > 0, box.height > 0, box.width.isFinite, box.height.isFinite else {
      throw PDFIssue.layout
    }
    let turn = p.rotationAngle % 180 != 0
    let scale = 1024 / max(box.width, box.height)
    let width = max(1, Int(((turn ? box.height : box.width) * scale).rounded()))
    let height = max(1, Int(((turn ? box.width : box.height) * scale).rounded()))
    guard
      let g = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw PDFIssue.invalid }
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    g.setFillColor(gray: 1, alpha: 1)
    g.fill(bounds)
    let natural = CGRect(
      x: 0, y: 0, width: turn ? box.height : box.width, height: turn ? box.width : box.height)
    g.scaleBy(x: bounds.width / natural.width, y: bounds.height / natural.height)
    g.concatenate(
      p.getDrawingTransform(.cropBox, rect: natural, rotate: 0, preserveAspectRatio: true))
    g.drawPDFPage(p)
    return g
  }
  func raster(_ n: Int) throws -> (CGContext, CGContext) {
    guard let a = left.page(at: n), let b = right.page(at: n) else { throw PDFIssue.invalid }
    guard a.getBoxRect(.cropBox) == b.getBoxRect(.cropBox), a.rotationAngle == b.rotationAngle
    else { throw PDFIssue.layout }
    return try (Self.render(a), Self.render(b))
  }
  public func images(_ n: Int) throws -> (CGImage, CGImage) {
    let (x, y) = try raster(n)
    guard let a = x.makeImage(), let b = y.makeImage() else { throw PDFIssue.invalid }
    return (a, b)
  }
  func difference(_ n: Int) throws -> [String: Int] {
    let (a, b) = try raster(n)
    guard let x = a.data?.assumingMemoryBound(to: UInt8.self),
      let y = b.data?.assumingMemoryBound(to: UInt8.self)
    else { throw PDFIssue.invalid }
    defer { withExtendedLifetime((a, b)) {} }
    var area = 0
    var inner = 0
    for row in 0..<a.height {
      let start = row * a.bytesPerRow
      if memcmp(x + start, y + start, a.bytesPerRow) == 0 { continue }
      var changed = 0
      for i in stride(from: start, to: start + a.bytesPerRow, by: 4) {
        if abs(Int(x[i]) - Int(y[i])) > 12 || abs(Int(x[i + 1]) - Int(y[i + 1])) > 12
          || abs(Int(x[i + 2]) - Int(y[i + 2])) > 12
        {
          changed += 1
        }
      }
      area += changed
      if row >= a.height * 15 / 100 && row < a.height - a.height * 15 / 100 { inner += changed }
    }
    return ["area": area, "interior": inner]
  }
  public func compare(cancelled: () -> Bool = { false }) throws -> Digest {
    let count = left.numberOfPages
    if identical {
      return Digest(area: nil, interior: nil, count: count, identical: true, pages: [])
    }
    let start = ProcessInfo.processInfo.systemUptime
    var pages = [[String: Int]]()
    for n in 1...count {
      if cancelled() { throw PDFIssue.timeout }
      pages.append(try autoreleasepool { try difference(n) })
      if ProcessInfo.processInfo.systemUptime - start > 12 || cancelled() { throw PDFIssue.timeout }
    }
    let data = try Engine().call(["pages": pages])
    let result = try JSONDecoder().decode([String: Int?].self, from: data)
    return Digest(
      area: result["area"] ?? nil, interior: result["interior"] ?? nil, count: count,
      identical: false, pages: pages)
  }
}
