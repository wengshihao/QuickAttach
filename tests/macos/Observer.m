#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
// Never request access or retain titles, pixels or unknown owner names.
int main(void) {
  @autoreleasepool {
    printf("AX trusted=%s\n", AXIsProcessTrusted() ? "true" : "false");
    NSArray *allowed = @[
      @"FixtureHost", @"Google Chrome", @"Safari", @"Safari浏览器", @"Open and Save Panel Service",
      @"com.apple.appkit.xpc.openAndSavePanelService", @"QuickAttach", @"QuickAttach Pilot",
      @"QuickAttachPilot", @"DragSource"
    ];
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(
        kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in windows) {
      NSString *owner = w[(__bridge NSString *)kCGWindowOwnerName];
      if (![allowed containsObject:owner])
        continue;
      CGRect b;
      if (!CGRectMakeWithDictionaryRepresentation(
              (__bridge CFDictionaryRef)w[(__bridge NSString *)kCGWindowBounds], &b) ||
          b.size.width <= 150 || b.size.height <= 100)
        continue;
      printf("%s level %d visible %s bounds %s\n", owner.UTF8String,
             [w[(__bridge NSString *)kCGWindowLayer] intValue],
             [w[(__bridge NSString *)kCGWindowIsOnscreen] boolValue] ? "true" : "false",
             NSStringFromRect(b).UTF8String);
    }
    NSString *front = NSWorkspace.sharedWorkspace.frontmostApplication.localizedName;
    printf("front %s\n", [allowed containsObject:front] ? front.UTF8String : "other");
    return 0;
  }
}
