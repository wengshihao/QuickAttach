#import "Desktop.h"

static bool cancelled(void *p) {
  return [(__bridge NSProgress *)p isCancelled];
}
@interface Comparison : Palette
- (void)begin:(QAWindows *)owner;
@end
@implementation QAWindows (Comparison)
- (Records)pair {
  for (Record *a in self.chosen ? @[ self.chosen ] : self.current)
    if (a.pick.conflict)
      for (Record *b in self.current)
        if (a.pick.conflict == b.pick.conflict && ![a.key isEqual:b.key])
          return @[ a, b ];
  return nil;
}
- (void)compare {
  Records pair = self.pair;
  if (self.preview || self.comparison || !pair || ![self resolve:pair[0] retain:NO] ||
      ![self resolve:pair[1] retain:NO])
    return;
  if (![preferences() boolForKey:@"compare"]) {
    NSAlert *a = [NSAlert new];
    a.messageText = L("Compare PDFs on this Mac?");
    a.informativeText = L("QuickAttach reads the two files only when you compare them. You can turn off "
                          "comparison in Settings.");
    [a addButtonWithTitle:L("Enable and Compare")];
    [a addButtonWithTitle:L("Cancel")];
    [a beginSheetModalForWindow:self.panel
              completionHandler:^(NSModalResponse r) {
                if (r == NSAlertFirstButtonReturn) {
                  [preferences() setBool:YES forKey:@"compare"];
                  [self compare];
                }
              }];
    return;
  }
  NSRect area = NSScreen.mainScreen.visibleFrame;
  Comparison *w = [[Comparison alloc]
      initWithContentRect:NSMakeRect(0, 0, MIN(1160, NSWidth(area) - 64), MIN(864, NSHeight(area) - 86))
                styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                  backing:NSBackingStoreBuffered
                    defer:NO];
  self.comparing = pair;
  self.comparisonAction = [NSProgress progressWithTotalUnitCount:1];
  self.comparison = w;
  [w begin:self];
}
@end
@implementation Comparison {
  __weak QAWindows *_owner;
  Records _files;
  NSProgress *_task;
  dispatch_queue_t _queue;
  QAPair *_document;
  size_t _count;
  BOOL _failed;
  bool _same;
  QAPage _best;
  NSUInteger _page, _ticket;
  NSImageView *_images[2];
  NSButton *_nav[4], *_inside;
  NSTextField *_heading, *_detail;
}
- (void)dealloc {
  if (_document)
    qa_pdf_destroy(_document);
}
- (NSButton *)button:(NSString *)title action:(SEL)action tag:(NSInteger)tag {
  NSButton *b = [NSButton buttonWithTitle:title target:self action:action];
  b.tag = tag;
  b.bordered = NO;
  return b;
}
- (void)begin:(QAWindows *)owner {
  _owner = owner;
  _files = owner.comparing;
  _task = owner.comparisonAction;
  self.title = L("Compare PDFs");
  self.delegate = owner;
  self.releasedWhenClosed = NO;
  self.hidesOnDeactivate = NO;
  self.level = NSFloatingWindowLevel;
  NSView *v = self.contentView;
  double w = NSWidth(v.bounds), h = NSHeight(v.bounds);
  _heading = label(L("Comparing pages…"), 14, NSFontWeightSemibold, NSColor.labelColor);
  _detail = label(L("Processing on this Mac"), 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
  place(v, _heading, 24, h - 42, w - 260, 24);
  place(v, _detail, 24, h - 66, w - 48, 22);
  Labels names = qa_folder_labels(owner.current, nil);
  for (int i = 0; i < 2; i++) {
    Record *file = _files[i];
    double x = i * w / 2 + 20;
    NSTextField *name = label([NSString stringWithFormat:@"%@　/　%@", names[file.path], file.name], 13,
                              NSFontWeightMedium, NSColor.labelColor);
    name.toolTip = file.url.path;
    place(v, name, x, h - 105, w / 2 - 242, 24);
    NSButton *pick = [self button:L("Select File") action:@selector(pick:) tag:i];
    pick.toolTip = L("Select this file in QuickAttach without opening or sending it.");
    place(v, pick, x + w / 2 - 134, h - 109, 98, 32);
    place(v, [self button:L("View Original") action:@selector(pick:) tag:i + 2], x + w / 2 - 231, h - 109,
          98, 32);
    _images[i] = [NSImageView new];
    _images[i].imageScaling = NSImageScaleProportionallyUpOrDown;
    _images[i].accessibilityLabel = name.stringValue;
    place(v, _images[i], x, 64, w / 2 - 40, h - 184);
  }
  NSArray *nav = @[ L("First"), L("Previous"), L("Next"), L("Most Change") ];
  for (int i = 0; i < 4; i++) {
    _nav[i] = [self button:nav[i] action:@selector(move:) tag:i];
    _nav[i].enabled = NO;
    place(v, _nav[i], 18 + i * 100, 15, 100, 34);
  }
  place(v, [self button:L("Back to List") action:@selector(close) tag:0], w - 126, 15, 108, 34);
  _inside = [self button:L("Ignore Margins") action:@selector(move:) tag:4];
  _inside.toolTip = L("Find the page with the largest changed area, excluding the top and bottom 15%.");
  _inside.hidden = YES;
  place(v, _inside, w - 209, h - 56, 188, 34);
  [self center];
  [self makeKeyAndOrderFront:nil];
  _queue = dispatch_queue_create("app.quickattach.diff", DISPATCH_QUEUE_SERIAL);
  dispatch_async(_queue, ^{
    [self analyze];
  });
}
- (void)pick:(NSButton *)b {
  Record *r = _files[b.tag % 2];
  QAWindows *owner = _owner;
  BOOL preview = b.tag >= 2;
  [self close];
  NSUInteger i = [owner.current indexOfObject:r];
  if (owner.panel.visible && owner.session && i != NSNotFound && [owner resolve:r retain:NO]) {
    [owner select:i];
    if (preview)
      [owner peek];
  }
}
- (void)analyze {
  QAPDFInput input[2];
  for (int i = 0; i < 2; i++) {
    Record *r = _files[i];
    input[i] = (QAPDFInput){r.folder, r.name.UTF8String, r.stamp};
  }
  int error = 0;
  size_t count = 0;
  bool same = false;
  QAPage best = {0};
  QAPair *doc = qa_pdf_open(input[0], input[1], &count, &same, &error);
  if (doc && !same) {
    QAPage pages[30];
    error = qa_pdf_compare(doc, (__bridge void *)_task, cancelled, pages, count, &best);
  }
  if (!error && (!_files[0].valid || !_files[1].valid))
    error = QA_PDF_CHANGED;
  mainAsync(^{
    self->_document = doc;
    if (self->_task.cancelled)
      return;
    if (error || !doc) {
      [self fail:error];
      return;
    }
    self->_count = count;
    self->_same = same;
    self->_best = best;
    [self page:best.area ?: 1];
  });
}
- (void)fail:(NSInteger)code {
  _failed = YES;
  NSArray *reasons = @[
    L("Could not read file"), L("Limit per PDF is 25 MiB and 30 pages"),
    L("Encrypted PDFs cannot be compared"), L("Could not read the PDF"),
    L("Page sizes or orientations differ"), L("Page counts differ"),
    L("Comparison timed out or was canceled"), L("The file changed")
  ];
  _heading.stringValue = [L("Comparison incomplete · ") stringByAppendingString:reasons[code]];
  _detail.stringValue = L("Preview either file or press Esc to go back.");
  _inside.hidden = YES;
  for (int i = 0; i < 4; i++)
    _nav[i].enabled = NO;
  _images[0].image = _images[1].image = nil;
}
- (void)move:(NSButton *)b {
  NSUInteger pages[] = {1, _page - 1, _page + 1, _best.area ?: 1, _best.interior};
  [self page:pages[b.tag]];
}
- (void)keyDown:(NSEvent *)e {
  switch (e.keyCode) {
  case 53:
    [self close];
    break;
  case 123:
    [self page:_page - 1];
    break;
  case 124:
    [self page:_page + 1];
    break;
  default:
    [super keyDown:e];
  }
}
- (void)page:(NSUInteger)n {
  if (_failed || !_document || !n || n > _count)
    return;
  _page = n;
  NSUInteger ticket = ++_ticket;
  dispatch_async(_queue, ^{
    if (self->_task.cancelled)
      return;
    QAImagesPair pair = {0};
    int code = qa_pdf_preview(self->_document, n, &pair);
    BOOL valid = !code && self->_files[0].valid && self->_files[1].valid;
    mainAsync(^{
      if (!self->_task.cancelled && self->_ticket == ticket) {
        if (!valid)
          [self fail:QA_PDF_CHANGED];
        else
          [self present:pair];
      }
      if (pair.left)
        CGImageRelease(pair.left);
      if (pair.right)
        CGImageRelease(pair.right);
    });
  });
}
- (void)present:(QAImagesPair)pair {
  _images[0].image = [[NSImage alloc] initWithCGImage:pair.left size:NSZeroSize];
  _images[1].image = [[NSImage alloc] initWithCGImage:pair.right size:NSZeroSize];
  _heading.stringValue = [F("Page %ld of %ld  ·  ", (long)_page, (long)_count)
      stringByAppendingString:_same                 ? L("Byte-for-byte match")
                              : _best.area == _page ? L("Largest changed area")
                                                    : L("Side by side")];
  _detail.stringValue =
      _same ? L("Both files verified in full")
      : !_best.area
          ? L("The files differ, but no clear visual change was found.")
          : F("All pages checked. Page %ld has the largest changed area. Review the original text.",
              (long)_best.area);
  if (_best.interior && _best.interior != _best.area) {
    _inside.title = F("Ignore margins · p. %ld", (long)_best.interior);
    _inside.hidden = NO;
    _inside.enabled = _best.interior != _page;
    if (!_inside.enabled)
      _detail.stringValue = L("This page changes most without the top and bottom 15%. Choose Most Change "
                              "to compare full pages.");
  }
  _nav[0].enabled = _nav[1].enabled = _page > 1;
  _nav[2].enabled = _page < _count;
  _nav[3].enabled = _best.area && _best.area != _page;
}
@end
