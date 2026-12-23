import AppKit
import Foundation

// 620 × 360 pt. Finder places the two live icons, their names and the
// Applications alias on top of this background.
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let frame = CGRect(x: 0, y: 0, width: 620, height: 360)
func color(_ rgb: Int) -> NSColor {
  NSColor(
    srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
    blue: CGFloat(rgb & 255) / 255, alpha: 1)
}
for scale in [1, 2] {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 620 * scale,
    pixelsHigh: 360 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  let context = NSGraphicsContext(bitmapImageRep: bitmap)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = context
  context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  NSGradient(starting: color(0xEEF7F7), ending: color(0xFCFDFE))!.draw(in: frame, angle: 72)
  func line(_ text: String, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight, _ rgb: Int) {
    let a: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(rgb),
    ]
    let w = (text as NSString).size(withAttributes: a).width
    (text as NSString).draw(at: NSPoint(x: (620 - w) / 2, y: y), withAttributes: a)
  }
  line("QuickAttach", 287, 26, .bold, 0x123E48)
  let arrow = NSBezierPath()
  arrow.move(to: NSPoint(x: 273, y: 197))
  arrow.line(to: NSPoint(x: 347, y: 197))
  arrow.move(to: NSPoint(x: 335, y: 209))
  arrow.line(to: NSPoint(x: 347, y: 197))
  arrow.line(to: NSPoint(x: 335, y: 185))
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.lineWidth = 3.5
  color(0x00837E).setStroke()
  arrow.stroke()
  line("Drag QuickAttach to Applications", 55, 15, .semibold, 0x163F49)
  line("将 QuickAttach 拖到「应用程序」文件夹", 31, 13, .regular, 0x45646A)
  NSGraphicsContext.restoreGraphicsState()
  let name = scale == 2 ? "install@2x.png" : "install.png"
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: directory.appendingPathComponent(name))
}
