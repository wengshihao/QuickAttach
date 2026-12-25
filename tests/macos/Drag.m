#import "Lab.h"
@implementation QAWindows (Lab)
- (void)exercise {
  NSURL *base =
      at(NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent,
         @"tests/fixtures/generated");
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    if (rows.count != 4)
      return;
    self.published = nil;
    [self showFiles];
    NSRect area = NSScreen.screens.firstObject.visibleFrame;
    [self.panel setFrameTopLeftPoint:NSMakePoint(NSMidX(area) - 509, NSMaxY(area) - 56)];
  };
  watch(self, base, @[ @"Downloads", @"Exports" ], YES);
}
@end
