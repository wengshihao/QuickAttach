#import <QuartzCore/QuartzCore.h>
#import "Lab.h"
static void sample(const char *phase) {
  printf("%s,%llu\n", phase, footprint());
  fflush(stdout);
}
static void step(QAWindows *app, NSInteger n) {
  const char *phases[] = {"primary", "secondary", "return", "settings"};
  if (n == 4) {
    sample("hidden");
    after(60, ^{
      sample("idle60");
      [app quit];
    });
    return;
  }
  if (n == 3) {
    [app drawSettings];
    app.settings.ignoresMouseEvents = YES;
    [app.settings orderFrontRegardless];
  } else {
    NSScreen *screen = NSScreen.screens[n % 2];
    QADisplay t = fixture(screen, 0);
    [app.attachment renderSuggestion:&t phase:1];
    NSPanel *p = app.attachment.panel;
    check(p.visible && p.screen == screen);
    p.ignoresMouseEvents = YES;
    [p displayIfNeeded];
    [CATransaction flush];
  }
  const char *phase = phases[n];
  after(.45, ^{
    sample(phase);
    if (n == 3)
      [app.settings close];
    else
      [app.attachment discardWindow];
    after(.3, ^{
      step(app, n + 1);
    });
  });
}
@implementation QAWindows (Lab)
- (void)exercise {
  if (NSScreen.screens.count < 2) {
    fputs("Connect a second display to run this check.\n", stderr);
    exit(2);
  }
  NSArray *files = @[
    @"会议记录.txt", @"设计方案.pdf", @"设计方案.pdf", @"截图.png",
    @"产品调研与用户研究阶段性结论及下一阶段执行计划.md"
  ];
  NSMutableArray *folders = [NSMutableArray new];
  for (int i = 0; i < 5; i++) {
    NSString *name = [NSString stringWithFormat:@"项目 %d", i + 1];
    [folders addObject:name];
    writeAt(mkdirAt(root(), name), files[i], @"QuickAttach");
  }
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    if (rows.count != 5)
      return;
    self.published = nil;
    puts("phase,footprint_bytes");
    sample("index");
    mainAsync(^{
      step(self, 0);
    });
  };
  watch(self, root(), folders, YES);
  after(10, ^{
    if (self.published)
      exit(1);
  });
}
@end
