import AppKit

// A single continuous clip. Render in a fixed design grid for each Icon Composer size.
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for base in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let pixels = base * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gc
    let ctx = gc.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let box = NSBezierPath(
      roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 193, yRadius: 193)
    ctx.saveGState()
    ctx.setShadow(
      offset: CGSize(width: 0, height: -10), blur: 24,
      color: NSColor.black.withAlphaComponent(0.22).cgColor)
    NSColor.systemTeal.setFill()
    box.fill()
    ctx.restoreGState()
    NSGradient(
      starting: NSColor(srgbRed: 0.015, green: 0.265, blue: 0.35, alpha: 1),
      ending: NSColor(srgbRed: 0.12, green: 0.76, blue: 0.67, alpha: 1))!.draw(in: box, angle: 66)
    ctx.translateBy(x: 508, y: 519)
    ctx.rotate(by: -0.66)
    let line = NSBezierPath()
    line.move(to: NSPoint(x: 179, y: 156))
    line.line(to: NSPoint(x: 179, y: -112))
    line.appendArc(
      withCenter: NSPoint(x: 0, y: -112), radius: 179, startAngle: 0, endAngle: -180,
      clockwise: true)
    line.line(to: NSPoint(x: -179, y: 168))
    line.appendArc(
      withCenter: NSPoint(x: -59, y: 168), radius: 120, startAngle: 180, endAngle: 0,
      clockwise: true)
    line.line(to: NSPoint(x: 61, y: -96))
    line.appendArc(
      withCenter: NSPoint(x: 0, y: -96), radius: 61, startAngle: 0, endAngle: -180, clockwise: true)
    line.line(to: NSPoint(x: -61, y: 136))
    line.lineCapStyle = .round
    line.lineWidth = base == 16 ? 76 : 66
    ctx.setShadow(
      offset: CGSize(width: 1, height: -5), blur: 9,
      color: NSColor.black.withAlphaComponent(0.17).cgColor)
    NSColor.white.setStroke()
    line.stroke()
    NSGraphicsContext.restoreGraphicsState()
    let key = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(key))
  }
}
