#import "Desktop.h"

NSTextField *label(NSString *s, double size, NSFontWeight weight, NSColor *color) {
  NSTextField *t = [NSTextField labelWithString:s];
  t.font = [NSFont systemFontOfSize:size weight:weight];
  t.textColor = color;
  t.lineBreakMode = NSLineBreakByTruncatingMiddle;
  t.maximumNumberOfLines = 1;
  return t;
}
NSButton *icon(NSString *title, NSString *name, id target, SEL action) {
  NSButton *b = [NSButton buttonWithTitle:title target:target action:action];
  b.image = symbol(name);
  b.imagePosition = NSImageOnly;
  b.bordered = NO;
  b.contentTintColor = NSColor.secondaryLabelColor;
  b.toolTip = title;
  b.accessibilityLabel = title;
  return b;
}
void announce(NSWindow *w, NSString *message) {
  if (w.visible && NSWorkspace.sharedWorkspace.voiceOverEnabled)
    NSAccessibilityPostNotificationWithUserInfo(
        w, NSAccessibilityAnnouncementRequestedNotification, @{
          NSAccessibilityAnnouncementKey : message,
          NSAccessibilityPriorityKey : @(NSAccessibilityPriorityMedium)
        });
}
@implementation Palette
- (BOOL)canBecomeKeyWindow {
  return !(self.styleMask & NSWindowStyleMaskNonactivatingPanel);
}
- (BOOL)canBecomeMainWindow {
  return NO;
}
- (void)sendEvent:(NSEvent *)e {
  if (e.type == NSEventTypeKeyDown && _keys && _keys(e))
    return;
  [super sendEvent:e];
}
@end
@implementation Surface
- (BOOL)isFlipped {
  return YES;
}
- (BOOL)mouseDownCanMoveWindow {
  return !_attached;
}
- (void)mouseDown:(NSEvent *)e {
  if (!_attached)
    [self.window performWindowDragWithEvent:e];
}
- (void)setLeave:(dispatch_block_t)leave {
  if (!_leave && leave)
    [self addTrackingArea:[[NSTrackingArea alloc]
                              initWithRect:NSZeroRect
                                   options:NSTrackingActiveAlways | NSTrackingMouseEnteredAndExited |
                                           NSTrackingInVisibleRect
                                     owner:self
                                  userInfo:nil]];
  _leave = [leave copy];
}
- (void)mouseExited:(NSEvent *)e {
  if (_leave)
    _leave();
}
- (void)viewDidChangeEffectiveAppearance {
  [super viewDidChangeEffectiveAppearance];
  [self colors];
}
- (void)colors {
  self.wantsLayer = YES;
  self.layer.cornerCurve = kCACornerCurveContinuous;
  self.layer.cornerRadius = _attached ? 16 : 20;
  self.layer.masksToBounds = YES;
  if (!_attached) {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
      self.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
    }];
    return;
  }
  BOOL dark = [[self.effectiveAppearance
      bestMatchFromAppearancesWithNames:@[ NSAppearanceNameDarkAqua, NSAppearanceNameAqua ]]
      isEqual:NSAppearanceNameDarkAqua];
  self.layer.backgroundColor = [NSColor colorWithSRGBRed:dark ? .155 : .99
                                                   green:dark ? .16 : .99
                                                    blue:dark ? .174 : .995
                                                   alpha:1]
                                   .CGColor;
  self.layer.borderWidth = .5;
  self.layer.borderColor =
      [(dark ? NSColor.whiteColor : NSColor.blackColor) colorWithAlphaComponent:.19].CGColor;
  for (NSView *child in self.subviews)
    child.needsDisplay = YES;
}
@end
static NSString *age(Record *r, BOOL compact) {
  NSDate *date = [NSDate dateWithTimeIntervalSince1970:r.pick.recent / 1000.];
  NSInteger dt = -date.timeIntervalSinceNow;
  NSString *when;
  if (dt < 60)
    when = L("just now");
  else if (dt < 3600)
    when = compact ? F("%ldm ago", dt / 60) : F("%ld min ago", dt / 60);
  else if (dt < 86400)
    when = compact ? F("%ldh ago", dt / 3600) : F("%ld hr ago", dt / 3600);
  else {
    BOOL shortDate = compact && [NSCalendar.currentCalendar isDate:date
                                                       equalToDate:NSDate.date
                                                 toUnitGranularity:NSCalendarUnitYear];
    static NSDateFormatter *formats[2];
    if (!formats[shortDate]) {
      NSDateFormatter *f = [NSDateFormatter new];
      [f setLocalizedDateFormatFromTemplate:shortDate ? @"MMMd" : @"yMMMd"];
      formats[shortDate] = f;
    }
    when = [formats[shortDate] stringFromDate:date];
  }
  return compact ? when : r.pick.observed ? F("Added %@", when) : F("Modified %@", when);
}
NSButton *fileButton(Record *r, Labels names, NSInteger i, BOOL selected, id target, SEL action,
                     Interaction event, Context menu) {
  BOOL image = [[UTType typeWithFilenameExtension:r.url.pathExtension] conformsToType:UTTypeImage];
  QARowModel model = {r.stamp, i, !menu, image, selected};
  return qa_file_button(model,r,r.url,r.folder,r.temporary?L("Pasted image · Temporary PNG"):names[r.path]?:r.path,age(r,NO),age(r,YES),[NSByteCountFormatter stringFromByteCount:r.stamp.size countStyle:NSByteCountFormatterCountStyleFile],target,action,event,menu);
}
