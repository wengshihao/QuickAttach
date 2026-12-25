#import "Lab.h"

static NSData *book(int i) {
  return [NSData dataWithContentsOfURL:at(root(), [NSString stringWithFormat:@"%d.xlsx", i])];
}
static void date(NSURL *url, int seconds) {
  check([NSFileManager.defaultManager
      setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:seconds]}
       ofItemAtPath:url.path
              error:NULL]);
}
static NSEvent *mouse(NSEventType type) {
  return [NSEvent mouseEventWithType:type
                            location:NSZeroPoint
                       modifierFlags:0
                           timestamp:0
                        windowNumber:0
                             context:nil
                         eventNumber:1
                          clickCount:1
                            pressure:1];
}
@implementation QAWindows (Lab)
- (void)exercise {
  NSURL *base = root().URLByResolvingSymlinksInPath;
  NSURL *folder = mkdirAt(base, @"source"), *nested = mkdirAt(folder, @"客户 A/2026/第四季度/财务/导出");
  NSURL *file = at(nested, @"项目预算.xlsx");
  check([book(0) writeToURL:file atomically:NO]);
  date(file, 50);
  for (int i = 1; i <= 5; i++)
    writeAt(folder, [NSString stringWithFormat:@"%d.txt", i], @"1");
  NSURL *archive = mkdirAt(folder, @"历史资料");
  NSInteger extra = [(NSProcessInfo.processInfo.environment[@"QA_BACKLOG"] ?: @"1000") integerValue];
  for (int i = 0; i < extra; i++)
    @autoreleasepool {
      date(writeAt(archive, [NSString stringWithFormat:@"archive-%d.txt", i], @"0"), 100);
    }
  __block int step = 0;
  __block Records pinned = nil;
  __block BOOL finished = NO;
  __block double saved = uptime();
  __block Record *chosen = nil;
  QADisplay target = fixture(NSScreen.screens.firstObject, 1);
  NSFileManager *fm = NSFileManager.defaultManager;
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    check(!self.errors.count);
    for (Record *row in rows)
      check(![row.name hasPrefix:@"~$"]);
    if (rows.count < 5)
      return;
    Record *first = rows.firstObject;
    BOOL match = [first.url.path isEqual:file.path];
    QASuggestions *side = self.attachment;
    switch (step) {
    case 0: {
      if (rows.count == 5 && extra) {
        for (Record *row in rows)
          check([row.path isEqual:folder.path]);
        return;
      }
      printf("Initial index %ld files %.2f ms\n", extra + 6, (uptime() - saved) * 1000);
      check(![[rows valueForKey:@"name"] containsObject:file.lastPathComponent]);
      pinned = rows;
      step = 1;
      writeAt(nested, @"~$项目预算.xlsx", @"0");
      check([book(1) writeToURL:file atomically:YES]);
      saved = uptime();
      [side renderSuggestion:&target phase:1];
      check([side.rows isEqual:rows]);
      break;
    }
    case 1:
    case 2:
    case 3:
    case 4: {
      if (!match || [first isEqual:pinned.firstObject])
        return;
      check(step != 3 || finished);
      check(first.valid && [[NSData dataWithContentsOfURL:file] isEqual:book(step % 3)]);
      check([first.root isEqual:self.grants.firstObject.key] && [first allowed:self.grants]);
      check(qa_probe_route(first.path.UTF8String) && [first.path isEqual:nested.path]);
      NSButton *pressed = [side.list buttonAt:0];
      check(pressed);
      [pressed mouseDown:mouse(NSEventTypeLeftMouseDown)];
      [side renderSuggestion:&target phase:2];
      check([side.rows isEqual:pinned]);
      [pressed mouseUp:mouse(NSEventTypeLeftMouseUp)];
      [side renderSuggestion:&target phase:2];
      check([side.rows isEqual:rows]);
      printf("save %d to panel %.2f ms\n", step, (uptime() - saved) * 1000);
      if (step == 1) {
        NSButton *button = [side.list buttonAt:0];
        side.list.testPointer = [NSValue valueWithPoint:[side.list convertPoint:NSMakePoint(12, 12)
                                                                       fromView:button]];
        Records hover = [side.list follow:pinned incoming:rows];
        check([hover[0] isEqual:pinned[0]] && [hover[1] isEqual:first] &&
              [[NSSet setWithArray:hover] isEqual:[NSSet setWithArray:rows]]);
        side.list.testPointer = nil;
        step = 2;
        pinned = rows;
        check([book(2) writeToURL:file atomically:NO]);
        saved = uptime();
      } else if (step == 2) {
        check([pinned[0].key isEqual:first.key] && !pinned[0].valid &&
              [[pinned[0] stable:nil] isEqual:first]);
        NSProgress *cancel = [NSProgress progressWithTotalUnitCount:1];
        [cancel cancel];
        check(![first stable:cancel]);
        pinned = rows;
        step = 3;
        for (int i = 0; i < 4; i++)
          after(i * .045, ^{
            check([book(i % 3) writeToURL:file atomically:YES]);
            saved = uptime();
            finished = i == 3;
          });
      } else if (step == 3) {
        check(![pinned[0] stable:nil]);
        pinned = rows;
        step = 4;
        for (int i = 1; i <= 5; i++)
          writeAt(folder, [NSString stringWithFormat:@"%d.txt", i], @"2");
        after(.018, ^{
          check([book(1) writeToURL:file atomically:YES]);
          saved = uptime();
        });
      } else {
        step = 5;
        [side discardWindow];
        self.session = @"manual-test";
        refresh(self, rows);
        [self select:2];
        chosen = self.chosen;
        pinned = self.current;
        self.panel.alphaValue = 0;
        self.panel.ignoresMouseEvents = YES;
        [self.panel orderBack:nil];
        check([book(2) writeToURL:file atomically:YES]);
        self.index.session = self.session;
        qa_index_open(self.index.handle, self.session.UTF8String);
      }
      break;
    }
    case 5: {
      if (!match || [first isEqual:pinned.firstObject] || ![self.current isEqual:rows])
        return;
      check([self.chosen isEqual:chosen]);
      NSButton *row = [self.list buttonAt:2];
      self.simulatePress = YES;
      [row mouseDown:mouse(NSEventTypeLeftMouseDown)];
      NSMutableArray *next = rows.mutableCopy;
      [next removeObjectAtIndex:3];
      [next insertObject:rows[3] atIndex:0];
      self.latest = next;
      [self follow:NO];
      check(![self.current isEqual:next] && [self.current[2] isEqual:chosen]);
      self.simulatePress = NO;
      [row mouseUp:mouse(NSEventTypeLeftMouseUp)];
      [self follow:NO];
      check([self.current isEqual:next] && self.selected == 3 && [self.chosen isEqual:chosen]);
      [self.panel orderOut:nil];
      puts("PASS nested workbook, exact route, excluded lock file, hover and refresh");
      step = 6;
      self.grants[0].nested = NO;
      check(![first allowed:self.grants]);
      [self configure:NO];
      break;
    }
    case 6:
      for (Record *r in rows)
        check([r.path isEqual:folder.path]);
      step = 7;
      self.grants[0].nested = YES;
      [self configure:NO];
      break;
    case 7: {
      if (!match)
        return;
      step = 8;
      NSURL *incoming = mkdirAt(base, @"Incoming"),
            *older = at(mkdirAt(incoming, @"导出"), file.lastPathComponent);
      check([book(1) writeToURL:older atomically:NO]);
      date(older, 1);
      check([fm moveItemAtURL:incoming toURL:at(folder, @"客户 B") error:NULL]);
      break;
    }
    case 8: {
      NSMutableArray<Record *> *copies = [NSMutableArray new];
      for (Record *r in rows)
        if ([r.name isEqual:file.lastPathComponent])
          [copies addObject:r];
      if (copies.count != 2)
        return;
      check(first == copies[0] && !match && first.pick.observed);
      Labels labels = qa_folder_labels(rows, nil);
      check(![labels[copies[0].path] isEqual:labels[copies[1].path]]);
      pinned = rows;
      step = 9;
      check([fm moveItemAtURL:at(folder, @"客户 B") toURL:at(base, @"Returned") error:NULL]);
      break;
    }
    case 9:
      if (!match)
        return;
      check(!pinned[0].valid && ![[rows valueForKey:@"key"] containsObject:pinned[0].key]);
      puts("PASS scope toggle, moved subtree in/out, old mtime, distinct same-name workbooks");
      step = 10;
      [side renderSuggestion:&target phase:1];
      [self.index signal:QA_MUTE];
      check([book(2) writeToURL:at(nested, @"Missed.xlsx") atomically:YES]);
      break;
    case 10:
      if (![[rows valueForKey:@"name"] containsObject:@"Missed.xlsx"])
        return;
      check([first.name isEqual:@"Missed.xlsx"] && first.valid);
      [side renderSuggestion:&target phase:2];
      check([side.rows.firstObject isEqual:first]);
      puts("PASS open panel recovered missed nested save");
      step = 11;
      pinned = rows;
      [self.index signal:QA_WATCH];
      check([fm removeItemAtURL:first.url error:NULL]);
      break;
    case 11:
      if ([[rows valueForKey:@"key"] containsObject:pinned[0].key])
        return;
      check(!pinned[0].valid && match);
      [side renderSuggestion:&target phase:2];
      check(![side.rows containsObject:pinned[0]]);
      puts("PASS automatic removal");
      exit(0);
    }
  };
  watch(self, base, @[ @"source" ], YES);
  after(14, ^{
    fprintf(stderr, "timeout at step %d\n", step);
    exit(2);
  });
}
@end
