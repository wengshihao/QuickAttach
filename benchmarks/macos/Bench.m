#import <QuartzCore/QuartzCore.h>
#import "Lab.h"

static void report(const char *key, double value) {
  printf("%s,%.9f\n", key, value);
  fflush(stdout);
}
static void ranking(void) {
  QAEngine *engine = qa_create_v1();
  NSMutableArray *events = [NSMutableArray new];
  for (int i = 0; i < 600; i++)
    [events addObject:@{
      @"eventId" : [NSString stringWithFormat:@"e%d", i],
      @"kind" : @"snapshot",
      @"id" : [NSString stringWithFormat:@"f%d", i],
      @"sourceId" : [NSString stringWithFormat:@"d%d", i % 3],
      @"revision" : @1,
      @"mtime" : @(i),
      @"at" : @900
    }];
  for (int i = 0; i <= 100; i++)
    @autoreleasepool {
      double start = uptime();
      NSData *json = [NSJSONSerialization dataWithJSONObject:@{
        @"version" : @1,
        @"events" : i ? @[] : events,
        @"query" : @{@"now" : @1000, @"limit" : @5, @"policy" : @"recent-v1"}
      }
                                                     options:0
                                                       error:NULL];
      NSString *request = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
      char *result = qa_request_v1(engine, request.UTF8String);
      check(result);
      NSDictionary *response = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:result
                                                                                      length:strlen(result)]
                                                               options:0
                                                                 error:NULL];
      qa_free_v1(result);
      if (i)
        report("rank_ms", (uptime() - start) * 1000);
      check([response[@"items"] count] == 5);
    }
  qa_destroy_v1(engine);
}
@implementation QAWindows (Lab)
- (void)exercise {
  double start = uptime();
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    if (rows.count < 5)
      return;
    self.published = nil;
    report("index_ms", (uptime() - start) * 1000);
    report("before_ui_bytes", footprint());
    for (int i = 0; i <= 100; i++)
      @autoreleasepool {
        double before = uptime();
        [self toggle];
        [self.panel displayIfNeeded];
        [CATransaction flush];
        check(self.current.count == rows.count);
        if (i)
          report("handler_ms", (uptime() - before) * 1000);
        self.previous = nil;
        [self dismiss];
      }
    double t = uptime();
    clock_t before = clock();
    after(60, ^{
      report("idle_bytes", footprint());
    });
    after(300, ^{
      report("cpu_pct", (clock() - before) * 100. / CLOCKS_PER_SEC / (uptime() - t));
      ranking();
      watch(self, root(), @[ @"Downloads", @"Exports" ], YES);
      after(1, ^{
        [self showFiles];
        [self select:0];
        [self peek];
        check(self.preview.visible);
        __block unsigned long long peak = footprint();
        NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:.1
                                                         repeats:YES
                                                           block:^(NSTimer *t) {
                                                             unsigned long long used = footprint();
                                                             peak = MAX(peak, used);
                                                           }];
        after(4, ^{
          [timer invalidate];
          report("preview_peak_bytes", peak);
          [self closePreview];
          [self quit];
        });
      });
    });
  };
  watch(self, root(), @[ @"Bench/0", @"Bench/1", @"Bench/2" ], YES);
  after(15, ^{
    if (self.published) {
      report("index_timeout", 1);
      exit(1);
    }
  });
}
@end
