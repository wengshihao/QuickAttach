#import "Lab.h"

static double ms(void) {
  return uptime() * 1000;
}
static double cpu(void) {
  return clock() * 1000. / CLOCKS_PER_SEC;
}
static int byCost(const void *a, const void *b) {
  double x = *(double *)a, y = *(double *)b;
  return (x > y) - (x < y);
}
static void report(const char *name, double *times, int n) {
  qsort(times, n, sizeof(double), byCost);
  printf("%s %d %.6f %.6f\n", name, n, (times[(n - 1) / 2] + times[n / 2]) / 2, times[(n * 95 - 1) / 100]);
  fflush(stdout);
}
static void measure(const char *name, int n, void (^body)(int)) {
  double times[n];
  for (int i = 0; i <= n; i++) {
    double start = ms();
    @autoreleasepool {
      body(i);
    }
    if (i)
      times[i - 1] = ms() - start;
  }
  report(name, times, n);
}
static void local(QAWindows *app, Records rows, int n) {
  NSArray<Grant *> *grants = app.grants;
  measure("walk", n > 3000 ? 5 : 12, ^(int pass) {
    size_t total = 0;
    for (Grant *g in grants) {
      QAWorkspace *work = qa_files_create();
      for (Grant *other in grants)
        check(qa_files_exclude(work, other.key.UTF8String));
      QAFileParent parent = qa_bookmark_resolve(g.bookmark, g.key.UTF8String);
      check(qa_files_root(work, 0, parent.path, parent.id, true));
      qa_source_release(parent.handle);
      check(qa_files_inspect(work, NULL, NULL, never));
      NSMutableDictionary *folders = [NSMutableDictionary new];
      for (size_t i = 0; i < qa_files_count(work); i++) {
        QAFileItem item = qa_files_item(work, i);
        NSURL *dir = folders[@(item.parent)];
        if (!dir) {
          QAFileParent p = qa_files_parent(work, item.parent);
          dir = [NSURL fileURLWithPath:@(p.path) isDirectory:YES];
          folders[@(item.parent)] = dir;
          qa_source_release(p.handle);
        }
        NSString *name = [[NSString alloc] initWithBytes:item.name
                                                  length:item.length
                                                encoding:NSUTF8StringEncoding];
        NSURL *url = [dir URLByAppendingPathComponent:name isDirectory:NO];
        if (!pass && !total)
          check(qa_stamp_equal(qa_record(url, g.identifier).stamp, item.stamp, false));
        total++;
      }
      qa_files_destroy(work);
    }
    check(total == n);
  });
  measure("panel-cold", 20, ^(int i) {
    refresh(app, @[]);
    refresh(app, rows);
    check(qa_row_file([app.list buttonAt:0]) == rows[0]);
  });
  measure("panel-rebuild", 100, ^(int i) {
    refresh(app, rows);
    check(app.current.count == 100);
  });
  NSMutableArray *other = rows.mutableCopy;
  [other exchangeObjectAtIndex:0 withObjectAtIndex:1];
  measure("panel-reorder", 100, ^(int i) {
    refresh(app, i % 2 ? rows : other);
    for (int j = 0; j < 2; j++)
      check(qa_row_file([app.list buttonAt:j]) == app.latest[j]);
  });
  refresh(app, rows);
  measure("select-visible", 100, ^(int i) {
    NSInteger k = i % 5;
    [app select:k];
    check(app.chosen == rows[k] && (qa_row_state([app.list buttonAt:k]) & 3) == 1);
  });
  measure("scroll-100", 10, ^(int i) {
    refresh(app, rows);
    for (int j = 5; j < 100; j += 5)
      [app.list move:j];
    check([app.list buttonAt:99]);
  });
  printf("PASS %d files, 3 sources, 100 suggestions\n", n);
  exit(0);
}
@implementation QAWindows (Lab)
- (void)exercise {
  check([root().lastPathComponent hasPrefix:@"quickattach-perf-"]);
  int n = arg(2).intValue;
  static double audit[3], auditCpu[3], save[12], saveCpu[12];
  __block int audits = 0, saves = 0;
  __block double start = ms(), work = cpu();
  __block NSURL *target = nil;
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    check(!self.errors.count && rows.count == 100);
    double elapsed = ms() - start, used = cpu() - work;
    if (!target) {
      report("initial-wall", &elapsed, 1);
      report("initial-cpu", &used, 1);
      for (int i = 0; i < 100; i++) {
        int k = n - i - 1;
        check([rows[i].name
            isEqual:[NSString stringWithFormat:@"Item-%05d.%@", k, k % 4 ? @"xlsx" : @"pdf"]]);
      }
      target = rows.lastObject.url;
      check([target.path hasPrefix:[root().path stringByAppendingString:@"/"]]);
    } else if (audits < 3) {
      audit[audits] = elapsed;
      auditCpu[audits++] = used;
    } else {
      if (![rows[0].url isEqual:target] || rows[0].stamp.size != 50 + saves)
        return;
      save[saves] = elapsed;
      saveCpu[saves++] = used;
    }
    if (saves == 12) {
      report("audit-wall", audit, 3);
      report("audit-cpu", auditCpu, 3);
      report("save-wall", save, 12);
      report("save-cpu", saveCpu, 12);
      [self.index connect:self clear:YES];
      local(self, rows, n);
      return;
    }
    work = cpu();
    start = ms();
    if (audits < 3)
      [self.index signal:QA_FULL_AUDIT];
    else {
      NSMutableData *data = [NSMutableData dataWithLength:50 + saves];
      memset(data.mutableBytes, 1, data.length);
      check([data writeToURL:target atomically:NO]);
    }
  };
  watch(self, root(), @[ @"S0", @"S1", @"S2" ], YES);
  after(100, ^{
    exit(3);
  });
}
@end
