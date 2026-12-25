#import "Lab.h"

static NSArray *scan(Grant *root, Grant *excluded, BOOL nested, NSString *directory) {
  QAWorkspace *work = qa_files_create();
  QAFileParent parent = qa_bookmark_resolve(root.bookmark, root.key.UTF8String);
  check(qa_files_root(work, 0, parent.path, parent.id, nested));
  qa_source_release(parent.handle);
  check(qa_files_exclude(work, root.key.UTF8String));
  if (excluded)
    check(qa_files_exclude(work, excluded.key.UTF8String));
  BOOL ok = qa_files_inspect(work, directory.UTF8String, NULL, never);
  NSMutableArray *files = [NSMutableArray new];
  if (!ok)
    check(directory != nil);
  else if (directory) {
    QAFileParent leaf = qa_files_parent(work, 0);
    check([directory isEqual:@(leaf.path)]);
    qa_source_release(leaf.handle);
  } else
    for (size_t i = 0; i < qa_files_count(work); i++) {
      QAFileItem f = qa_files_item(work, i);
      [files addObject:[[NSString alloc] initWithBytes:f.name
                                                length:f.length
                                              encoding:NSUTF8StringEncoding]];
    }
  qa_files_destroy(work);
  return ok ? [files sortedArrayUsingSelector:@selector(compare:)] : nil;
}
static void identity(NSURL *base) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSURL *tree = mkdirAt(base, @"Tree"), *child = mkdirAt(tree, @"客户"), *dir = mkdirAt(child, @"Export");
  writeAt(dir, @"Budget.xlsx", @"1");
  writeAt(tree, @"Report.pdf", @"2");
  Grant *g = qa_directory(tree, YES, NO);
  check(qa_save_directories(preferences(), @[ g ]) && qa_directories(preferences())[0].nested);
  NSMutableArray *settings = [NSJSONSerialization JSONObjectWithData:[preferences() dataForKey:@"sources"]
                                                             options:NSJSONReadingMutableContainers
                                                               error:NULL];
  [settings[0] removeObjectForKey:@"subfolders"];
  [preferences() setObject:[NSJSONSerialization dataWithJSONObject:settings options:0 error:NULL]
                    forKey:@"sources"];
  Grant *legacy = qa_directories(preferences())[0];
  check(legacy.nested && [legacy.path isEqual:g.path]);
  legacy.nested = NO;
  legacy.enabled = NO;
  check(qa_save_directories(preferences(), @[ legacy ]) && !qa_directories(preferences())[0].nested &&
        !qa_directories(preferences())[0].enabled);
  check([scan(g, nil, YES, nil) isEqual:@[ @"Budget.xlsx", @"Report.pdf" ]]);
  check([scan(g, nil, NO, nil) isEqual:@[ @"Report.pdf" ]]);
  Grant *other = qa_directory(child, YES, NO);
  other.enabled = NO;
  check(scan(g, nil, YES, dir.path) && !scan(g, other, YES, dir.path));
  check([scan(g, other, YES, nil) isEqual:@[ @"Report.pdf" ]]);
  NSURL *moved = at(base, @"Moved");
  check([fm moveItemAtURL:child toURL:moved error:NULL]);
  check([fm createSymbolicLinkAtURL:child withDestinationURL:moved error:NULL]);
  check([scan(g, nil, YES, nil) isEqual:@[ @"Report.pdf" ]]);
  NSURL *personal = mkdirAt(base, @"Isolated");
  Grant *home = qa_directory(personal, NO, NO);
  NSString *name = @"报告 中文.pdf";
  Record *a = qa_record(writeAt(personal, name, @"1"), home.identifier);
  writeAt(personal, @"C.crdownload", @"1");
  writeAt(personal, @".hidden", @"0");
  mkdirAt(personal, @"bundle.app");
  check([fm createSymbolicLinkAtURL:at(personal, @"escape.pdf") withDestinationURL:a.url error:NULL]);
  check(a.valid && [scan(home, nil, NO, nil) isEqual:@[ name ]]);
  Record *b = qa_record(writeAt(personal, name, @"2"), home.identifier);
  check(!a.valid && b.valid && ![a.key isEqual:b.key]);
  NSURL *dest = at(personal, @"副本.pdf");
  check([fm moveItemAtURL:b.url toURL:dest error:NULL]);
  Record *c = qa_record(dest, home.identifier);
  check(!b.valid && c.valid && [b.key isEqual:c.key]);
  check([fm removeItemAtURL:dest error:NULL] && !c.valid);
  check([fm removeItemAtURL:personal error:NULL] && !qa_source_valid(c.folder));
  puts("PASS bookmark migration, paused child, scope and identity");
}
static void routes(NSURL *base) {
  NSMutableArray<Grant *> *grants = [NSMutableArray new];
  NSMutableArray<Record *> *files = [NSMutableArray new];
  for (NSString *key in @[ @"Downloads", @"桌面 导出", @"桌面 导出/版本 3 #1", @"line\nbreak" ]) {
    NSURL *dir = mkdirAt(base, key);
    Grant *g = qa_directory(dir, YES, NO);
    Record *file = qa_record(writeAt(dir, @"报价 单 721.pdf", @"721"), g.identifier);
    check(file.valid && (qa_probe_route(file.path.UTF8String) == (files.count != 3)));
    [grants addObject:g];
    [files addObject:file];
  }
  Record *a = files[0], *b = files[1], *nested = files[2];
  check([NSFileManager.defaultManager moveItemAtURL:[NSURL fileURLWithPath:nested.path]
                                              toURL:at(base, @"原目录")
                                              error:NULL]);
  mkdirAt(base, @"桌面 导出/版本 3 #1");
  check(!nested.valid && [a.name isEqual:b.name] && ![a.key isEqual:b.key] && ![a sameLocation:b]);
  check([b allowed:grants] && ![b allowed:@[ grants[0] ]]);
  grants[1].enabled = NO;
  check(![b allowed:grants]);
  grants[1].enabled = YES;
  check(qa_save_directories(preferences(), grants));
  NSMutableArray *stored = [NSJSONSerialization JSONObjectWithData:[preferences() dataForKey:@"sources"]
                                                           options:NSJSONReadingMutableContainers
                                                             error:NULL];
  stored[1][@"key"] = stored[0][@"key"];
  [preferences() setObject:[NSJSONSerialization dataWithJSONObject:stored options:0 error:NULL]
                    forKey:@"sources"];
  grants = qa_directories(preferences());
  check(!grants[1].path);
  check(![b allowed:grants]);
  writeAt([NSURL fileURLWithPath:b.path], b.name, @"721");
  check(!b.valid && a.valid);
  QAPicker *picker = qa_picker_create();
  QAPickerReply (^step)(int) = ^QAPickerReply(int code) {
    return qa_picker_step(
        picker, (QAPickerEvent){
                    .event = code, .now = 1, .observed = 1, .on_screen = 1, .verified = code == QA_FINISH});
  };
  check(step(QA_POLL).action == QA_PROBE);
  QAPickerReply visible = step(QA_TARGET), click = step(QA_CHOOSE);
  check(visible.action == QA_PRESENT && visible.visible && visible.reconcile &&
        click.revision != visible.revision && click.action == QA_START);
  check(step(QA_POLL).action == QA_IGNORE && step(QA_FINISH).action == QA_REPORT && step(QA_HIDE).detach);
  qa_picker_destroy(picker);
  puts("PASS exact picker routes, homonyms and stale selections");
}
@implementation QAWindows (Lab)
- (void)exercise {
  NSURL *base = root().URLByResolvingSymlinksInPath;
  identity(base);
  routes(base);
  NSURL *source = mkdirAt(base, @"source");
  writeAt(source, @"A.txt", @"0");
  NSPasteboard *pb = NSPasteboard.pasteboardWithUniqueName;
  [pb setString:@"fixture" forType:NSPasteboardTypeString];
  __block Record *original = nil;
  __block int step = 0;
  NSData *png = [NSData dataWithContentsOfFile:arg(2)];
  check(png);
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    check(!self.errors.count);
    if (!step && rows.count == 1) {
      step++;
      self.session = @"fixture";
      self.index.session = self.session;
      self.index.visible = YES;
      qa_index_open(self.index.handle, "fixture");
      refresh(self, rows);
      self.panel.alphaValue = 0;
      self.panel.ignoresMouseEvents = YES;
      [self.panel orderBack:nil];
      [self importImage:pb];
      check([[self valueForKey:@"message"] isEqual:L("No image on the clipboard")]);
      writeAt(source, @"C.crdownload", @"1");
      NSURL *url = writeAt(source, @"B.txt", @"1");
      check([NSFileManager.defaultManager
          setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:50]}
           ofItemAtPath:url.path
                  error:NULL]);
    } else if (step == 1 && rows.count == 2) {
      step++;
      check([rows[0].name isEqual:@"B.txt"] && rows[0].pick.observed && self.current.count == 2);
      [self select:0];
      original = self.chosen;
      writeAt(source, @"B.txt", @"2");
      puts("PASS FSEvents old-mtime arrival and partial file exclusion");
    } else if (step == 2 && ![rows.firstObject isEqual:original]) {
      step++;
      check(!self.chosen && ![self resolve:original retain:NO] && [self.current containsObject:rows[0]]);
      [pb clearContents];
      [pb setData:png forType:NSPasteboardTypePNG];
      [self importImage:pb];
      puts("PASS no silent selection substitution");
    } else if (step == 3 && rows.firstObject.temporary) {
      step++;
      Record *r = self.current.firstObject;
      check(r.temporary && r.pick.pinned && [[pb dataForType:NSPasteboardTypePNG] isEqual:png]);
      [self dismiss];
      [pb releaseGlobally];
      check(r.valid && [self resolve:r retain:YES]);
      NSPasteboard *transport = NSPasteboard.pasteboardWithUniqueName;
      check([transport writeObjects:@[ r.url ]]);
      qa_images_clean(self.store, @[], NSDate.date.timeIntervalSince1970);
      NSTask *child = [NSTask new];
      child.executableURL = [NSURL fileURLWithPath:arg(3)];
      child.arguments = @[
        arg(2).stringByDeletingLastPathComponent.stringByDeletingLastPathComponent, @"--delayed-image",
        transport.name, r.path
      ];
      child.terminationHandler = ^(NSTask *task) {
        mainAsync(^{
          [transport releaseGlobally];
          check(task.terminationStatus == 0);
          puts("PASS retained private paste");
          exit(0);
        });
      };
      check([child launchAndReturnError:NULL]);
    }
  };
  watch(self, base, @[ @"source" ], YES);
  after(15, ^{
    fprintf(stderr, "timeout at %d\n", step);
    exit(1);
  });
}
@end
