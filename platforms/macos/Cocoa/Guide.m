#import "Desktop.h"
#import <ApplicationServices/ApplicationServices.h>

@interface Strip : NSView <NSDraggingSource>
@property(nonatomic) NSImageView *arrow;
@property(nonatomic) BOOL dragging;
@property(nonatomic, weak) Guide *guide;
@property(nonatomic) pid_t pid;
@end
@interface Guide ()
@property(nonatomic, weak) QAWindows *owner;
- (void)track;
@end
@implementation Strip {
  NSImage *_handle;
  NSButton *_close;
  NSEvent *_down;
  NSURL *_bundle;
}
- (instancetype)initRestoring:(BOOL)restore guide:(Guide *)guide {
  if (!(self = [super initWithFrame:NSMakeRect(0, 0, 416, 72)]))
    return nil;
  _guide = guide;
  NSBundle *bundle = NSBundle.mainBundle;
  _bundle = bundle.bundleURL.URLByStandardizingPath;
  NSString *name = [bundle objectForInfoDictionaryKey:@"CFBundleIconFile"];
  NSURL *url = name ? [bundle URLForResource:name withExtension:nil] : nil;
  if (url)
    _handle = [[NSImage alloc] initWithContentsOfURL:url];
  if (!_handle)
    _handle = [NSWorkspace.sharedWorkspace iconForFile:_bundle.path];
  self.wantsLayer = YES;
  self.layer.cornerRadius = 18;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  self.layer.masksToBounds = YES;
  self.layer.borderWidth = 1;
  [self colors];
  NSImageView *handle = [NSImageView imageViewWithImage:_handle];
  handle.imageScaling = NSImageScaleProportionallyUpOrDown;
  place(self, handle, 12, 11, 50, 50);
  NSString *title = L("Drag QuickAttach into the list"), *hint;
  if (restore)
    hint = L("Already on? Remove the old entry before dragging.");
  else if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27)
    hint = L("Turn it on in Device Control and Data Access.");
  else
    hint = L("Turn it on in Accessibility.");
  NSTextField *heading = label(title, 14, NSFontWeightSemibold, NSColor.labelColor),
              *caption = label(hint, 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
  centerLine(heading, 70, 47, 294);
  centerLine(caption, 70, 26, 304);
  [self addSubview:heading];
  [self addSubview:caption];
  _arrow = [NSImageView new];
  _arrow.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:13
                                                                               weight:NSFontWeightBold];
  _arrow.contentTintColor = NSColor.controlAccentColor;
  place(self, _arrow, MIN(352, 75 + heading.intrinsicContentSize.width), 37, 18, 20);
  _close = icon(L("Dismiss Guide"), @"xmark", guide, @selector(stop));
  place(self, _close, 378, 21, 30, 30);
  self.accessibilityElement = YES;
  self.accessibilityRole = NSAccessibilityGroupRole;
  self.accessibilityLabel = title;
  self.accessibilityHelp = hint;
  return self;
}
- (void)colors {
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    self.layer.borderColor = NSColor.separatorColor.CGColor;
  }];
}
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self colors];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return NO;
}
- (BOOL)shouldDelayWindowOrderingForEvent:(NSEvent *)event {
  return YES;
}
- (NSView *)hitTest:(NSPoint)p {
  NSView *v = [super hitTest:p];
  return !v || v == _close || [v isDescendantOf:_close] ? v : self;
}
- (void)resetCursorRects {
  [super resetCursorRects];
  [self addCursorRect:NSMakeRect(0, 0, 378, 72) cursor:NSCursor.openHandCursor];
}
- (void)mouseDown:(NSEvent *)event {
  [NSApp preventWindowOrdering];
  _down = event;
}
- (void)mouseUp:(NSEvent *)event {
  _down = nil;
}
- (NSDraggingItem *)item:(NSPoint)p {
  if (!_bundle.fileURL || ![_bundle.pathExtension isEqual:@"app"] ||
      ![NSFileManager.defaultManager fileExistsAtPath:_bundle.path])
    return nil;
  NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:_bundle];
  [item setDraggingFrame:NSMakeRect(p.x - 22, p.y - 22, 44, 44) contents:_handle];
  return item;
}
- (void)mouseDragged:(NSEvent *)e {
  if (!_down || _dragging)
    return;
  NSPoint p = _down.locationInWindow, q = e.locationInWindow;
  if (hypot(p.x - q.x, p.y - q.y) <= 3)
    return;
  NSEvent *start = _down;
  _down = nil;
  uint8_t access = _guide.owner.access;
  if (qa_settings_pid() != _pid || (access != 1 && access != 2))
    return;
  NSDraggingItem *item = [self item:[self convertPoint:p fromView:nil]];
  if (!item)
    return;
  _dragging = YES;
  self.window.ignoresMouseEvents = YES;
  self.window.alphaValue = .55;
  [self beginDraggingSessionWithItems:@[ item ] event:start source:self]
      .animatesToStartingPositionsOnCancelOrFail = YES;
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)s
    sourceOperationMaskForDraggingContext:(NSDraggingContext)c {
  return c == NSDraggingContextOutsideApplication
             ? NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric
             : NSDragOperationNone;
}
- (BOOL)ignoreModifierKeysForDraggingSession:(NSDraggingSession *)s {
  return YES;
}
- (void)draggingSession:(NSDraggingSession *)s endedAtPoint:(NSPoint)p operation:(NSDragOperation)op {
  self.window.ignoresMouseEvents = NO;
  self.window.alphaValue = 1;
  _dragging = NO;
  mainAsync(^{
    [self.guide track];
  });
}
@end
@implementation Guide {
  NSTimer *_timer;
  double _start, _seen;
  Strip *_strip;
}
- (void)stop {
  [_timer invalidate];
  _timer = nil;
  if (_strip.dragging)
    return;
  [_panel orderOut:nil];
  _panel = nil;
  _strip = nil;
  _seen = 0;
}
- (void)start:(QAWindows *)app {
  if (_strip.dragging)
    return;
  [self stop];
  _start = uptime();
  _owner = app;
  weakSelf;
  _timer = [NSTimer timerWithTimeInterval:.2
                                  repeats:YES
                                    block:^(NSTimer *t) {
                                      [weak track];
                                    }];
  [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
  [self track];
}
- (void)track {
  if (!_timer || (_owner.access != 1 && _owner.access != 2) || uptime() - _start >= 150) {
    [self stop];
    return;
  }
  if (_strip.dragging)
    return;
  if (AXIsProcessTrusted()) {
    _owner.accessChanged();
    return;
  }
  pid_t pid = qa_settings_pid();
  NSArray<NSScreen *> *screens = NSScreen.screens;
  QARect frame, areas[MAX(1, screens.count)];
  int direction = 0;
  if (pid > 0 && screens.count) {
    QARect w = qa_settings_window(pid);
    w.y = screens.firstObject.frame.size.height - w.y - w.height;
    for (NSUInteger i = 0; i < screens.count; i++)
      areas[i] = coords(screens[i].visibleFrame);
    direction = qa_guide(w, areas, screens.count, &frame);
  }
  if (!direction) {
    [_panel orderOut:nil];
    if (uptime() - (_seen ?: _start) > (_seen ? 2 : 10))
      [self stop];
    return;
  }
  _seen = uptime();
  if (!_panel) {
    _strip = [[Strip alloc] initRestoring:_owner.access == 2 guide:self];
    _panel = [[Palette alloc] initWithContentRect:rect(frame)
                                        styleMask:NSWindowStyleMaskNonactivatingPanel
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
    _panel.level = NSFloatingWindowLevel;
    _panel.collectionBehavior = NSWindowCollectionBehaviorTransient |
                                NSWindowCollectionBehaviorFullScreenAuxiliary |
                                NSWindowCollectionBehaviorMoveToActiveSpace;
    _panel.releasedWhenClosed = NO;
    _panel.hidesOnDeactivate = NO;
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = YES;
    _panel.contentView = _strip;
    _panel.accessibilityLabel = L("QuickAttach access guide");
  }
  _strip.pid = pid;
  _strip.arrow.image =
      symbol(@[ @"arrow.up", @"arrow.down", @"arrow.left", @"arrow.right" ][direction - 1]);
  if (!NSEqualRects(_panel.frame, rect(frame)))
    [_panel setFrame:rect(frame) display:YES];
  if (!_panel.visible)
    [_panel orderFrontRegardless];
}
@end
