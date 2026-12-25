#import <AppKit/AppKit.h>
@interface Demo : NSObject <NSApplicationDelegate>
@property(nonatomic) NSArray *cases;
@end
@implementation Demo {
  NSWindow *_window;
  NSPopUpButton *_task;
  NSSegmentedControl *_policy;
  NSView *_body;
  BOOL _expanded;
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
  _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 560, 450)
                                        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
  _window.title = @"QuickAttach　·　合成回放";
  _window.releasedWhenClosed = NO;
  _task = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(22, 385, 215, 34) pullsDown:NO];
  [_task addItemsWithTitles:@[ @"高分", @"低分", @"同分", @"相似", @"权限失效", @"手动低分", @"空列表" ]];
  _task.target = self;
  _task.action = @selector(change);
  _policy = [NSSegmentedControl segmentedControlWithLabels:@[ @"固定列表", @"自适应" ]
                                              trackingMode:NSSegmentSwitchTrackingSelectOne
                                                    target:self
                                                    action:@selector(change)];
  _policy.frame = NSMakeRect(284, 382, 246, 38);
  _policy.selectedSegment = 1;
  _body = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 560, 354)];
  _window.contentView.subviews = @[ _task, _policy, _body ];
  [self change];
  [_window center];
  [_window makeKeyAndOrderFront:nil];
  [NSApp activate];
}
- (void)change {
  _expanded = NO;
  [self render];
}
- (void)expand {
  _expanded = !_expanded;
  [self render];
}
- (void)line:(NSString *)text y:(double)y {
  NSTextField *v = [NSTextField labelWithString:text];
  v.frame = NSMakeRect(32, y, 500, 28);
  v.font = [NSFont systemFontOfSize:y == 300 ? 17 : 13
                             weight:y == 300 ? NSFontWeightSemibold : NSFontWeightRegular];
  v.textColor = y == 300 ? NSColor.labelColor : NSColor.secondaryLabelColor;
  [_body addSubview:v];
}
- (void)render {
  _body.subviews = @[];
  NSDictionary *d = self.cases[_task.indexOfSelectedItem][_policy.selectedSegment ? @"adaptive" : @"fixed"];
  NSString *mode = d[@"mode"];
  NSArray *items = d[@"items"];
  NSDictionary *names = @{
    @"single" : @"单项快捷入口",
    @"pair" : @"两个相似候选，未预选",
    @"list" : @"紧凑列表",
    @"fixed" : @"固定列表",
    @"quiet" : @"保持安静",
    @"manual" : @"不附着，仅可手动进入"
  };
  [self line:names[mode] ?: mode y:300];
  NSInteger count = [(@{@"single" : @1, @"pair" : @2, @"list" : @3, @"manual" : @0, @"quiet" : @0}[mode]
                          ?: @5) integerValue];
  for (int i = 0; i < MIN(items.count, _expanded ? 5 : count); i++)
    [self line:[NSString stringWithFormat:@"文件 %@　　%@", items[i][@"id"],
                                          [items[i][@"reasons"] componentsJoinedByString:@" · "]]
             y:234 - 55 * i];
  if (items.count > count) {
    NSButton *b = [NSButton buttonWithTitle:_expanded ? @"收起"
                                            : count   ? @"展开全部"
                                                      : @"手动打开"
                                     target:self
                                     action:@selector(expand)];
    b.frame = NSMakeRect(405, 290, 118, 36);
    [_body addSubview:b];
  }
  [self line:[NSString stringWithFormat:@"原始顺序　%@　　合成场景，不连接真实宿主",
                                        [[items valueForKey:@"id"] componentsJoinedByString:@"  →  "]]
           y:8];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
  return YES;
}
@end
int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc < 2)
      return 2;
    NSArray *rows = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[1])]
                                                    options:0
                                                      error:NULL];
    if (rows.count != 7)
      return 1;
    for (NSDictionary *r in rows)
      if (![r[@"adaptive"][@"mode"] isEqual:r[@"expected"]] ||
          ![[r[@"fixed"][@"items"] valueForKey:@"id"] isEqual:[r[@"adaptive"][@"items"] valueForKey:@"id"]])
        return 1;
    if (argc > 2 && !strcmp(argv[2], "--check")) {
      puts("PASS AppKit replay data 7");
      return 0;
    }
    NSApplication *app = NSApplication.sharedApplication;
    Demo *demo = [Demo new];
    demo.cases = rows;
    app.delegate = demo;
    [app setActivationPolicy:NSApplicationActivationPolicyRegular];
    [app run];
    return 0;
  }
}
