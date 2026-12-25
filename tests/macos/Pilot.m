#import "Lab.h"
@implementation QAWindows (Lab)
- (void)exercise {
  NSURL *base =
      at(NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent.URLByDeletingLastPathComponent,
         @"tests/fixtures/generated");
  watch(self, base, @[ @"Picker" ], NO);
}
@end
