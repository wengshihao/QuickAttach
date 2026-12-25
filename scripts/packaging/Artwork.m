#import <AppKit/AppKit.h>

static void render(NSString *path, NSInteger w, NSInteger h, double scale, void (^draw)(CGContextRef)) {
  NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                     pixelsWide:w
                                                                     pixelsHigh:h
                                                                  bitsPerSample:8
                                                                samplesPerPixel:4
                                                                       hasAlpha:YES
                                                                       isPlanar:NO
                                                                 colorSpaceName:NSDeviceRGBColorSpace
                                                                    bytesPerRow:0
                                                                   bitsPerPixel:0];
  NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
  [NSGraphicsContext saveGraphicsState];
  NSGraphicsContext.currentContext = context;
  CGContextScaleCTM(context.CGContext, scale, scale);
  draw(context.CGContext);
  [NSGraphicsContext restoreGraphicsState];
  if (![[bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path
                                                                                  atomically:YES])
    exit(1);
}
static NSColor *color(int n) {
  return [NSColor colorWithSRGBRed:(n >> 16) / 255.
                             green:((n >> 8) & 255) / 255.
                              blue:(n & 255) / 255.
                             alpha:1];
}
static void line(NSString *text, double y, double size, NSFontWeight weight, int rgb) {
  NSDictionary *attrs = @{
    NSFontAttributeName : [NSFont systemFontOfSize:size weight:weight],
    NSForegroundColorAttributeName : color(rgb)
  };
  [text drawAtPoint:NSMakePoint((620 - [text sizeWithAttributes:attrs].width) / 2, y) withAttributes:attrs];
}
static void disk(CGContextRef context) {
  [[[NSGradient alloc] initWithStartingColor:color(0xeef7f7)
                                 endingColor:color(0xfcfdfe)] drawInRect:NSMakeRect(0, 0, 620, 360)
                                                                   angle:72];
  line(@"QuickAttach", 287, 26, NSFontWeightBold, 0x123e48);
  NSBezierPath *p = [NSBezierPath bezierPath];
  [p moveToPoint:NSMakePoint(273, 197)];
  [p lineToPoint:NSMakePoint(347, 197)];
  [p moveToPoint:NSMakePoint(335, 209)];
  [p lineToPoint:NSMakePoint(347, 197)];
  [p lineToPoint:NSMakePoint(335, 185)];
  p.lineCapStyle = NSLineCapStyleRound;
  p.lineJoinStyle = NSLineJoinStyleRound;
  p.lineWidth = 3.5;
  [color(0x00837e) setStroke];
  [p stroke];
  line(@"Drag QuickAttach to Applications", 55, 15, NSFontWeightSemibold, 0x163f49);
  line(@"将 QuickAttach 拖到「应用程序」文件夹", 31, 13, NSFontWeightRegular, 0x45646a);
}
static void clip(CGContextRef ctx, int base) {
  NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(100, 100, 824, 824)
                                                      xRadius:193
                                                      yRadius:193];
  CGContextSaveGState(ctx);
  CGContextSetShadowWithColor(ctx, CGSizeMake(0, -10), 24,
                              [NSColor.blackColor colorWithAlphaComponent:.22].CGColor);
  [NSColor.systemTealColor setFill];
  [box fill];
  CGContextRestoreGState(ctx);
  [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:.015 green:.265 blue:.35 alpha:1]
                                 endingColor:[NSColor colorWithSRGBRed:.12 green:.76 blue:.67
                                                                 alpha:1]] drawInBezierPath:box angle:66];
  CGContextTranslateCTM(ctx, 508, 519);
  CGContextRotateCTM(ctx, -.66);
  NSBezierPath *p = [NSBezierPath bezierPath];
  [p moveToPoint:NSMakePoint(179, 156)];
  [p lineToPoint:NSMakePoint(179, -112)];
  [p appendBezierPathWithArcWithCenter:NSMakePoint(0, -112)
                                radius:179
                            startAngle:0
                              endAngle:-180
                             clockwise:YES];
  [p lineToPoint:NSMakePoint(-179, 168)];
  [p appendBezierPathWithArcWithCenter:NSMakePoint(-59, 168)
                                radius:120
                            startAngle:180
                              endAngle:0
                             clockwise:YES];
  [p lineToPoint:NSMakePoint(61, -96)];
  [p appendBezierPathWithArcWithCenter:NSMakePoint(0, -96)
                                radius:61
                            startAngle:0
                              endAngle:-180
                             clockwise:YES];
  [p lineToPoint:NSMakePoint(-61, 136)];
  p.lineCapStyle = NSLineCapStyleRound;
  p.lineWidth = base == 16 ? 76 : 66;
  CGContextSetShadowWithColor(ctx, CGSizeMake(1, -5), 9,
                              [NSColor.blackColor colorWithAlphaComponent:.17].CGColor);
  [NSColor.whiteColor setStroke];
  [p stroke];
}
int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc != 3)
      return 2;
    NSString *folder = @(argv[2]);
    for (int scale = 1; scale <= 2; scale++) {
      NSString *suffix = scale == 2 ? @"@2x.png" : @".png";
      if (!strcmp(argv[1], "disk"))
        render([folder stringByAppendingPathComponent:[@"install" stringByAppendingString:suffix]],
               620 * scale, 360 * scale, scale, ^(CGContextRef ctx) {
                 disk(ctx);
               });
      else
        for (NSNumber *size in @[ @16, @32, @128, @256, @512 ]) {
          int base = size.intValue, pixels = base * scale;
          NSString *file = [NSString stringWithFormat:@"icon_%dx%d%@", base, base, suffix];
          render([folder stringByAppendingPathComponent:file], pixels, pixels, pixels / 1024.,
                 ^(CGContextRef ctx) {
                   clip(ctx, base);
                 });
        }
    }
    return 0;
  }
}
