#import "Desktop.h"

// The monitor owns observation, identity, foreground transitions and commit.
// This accessory never makes itself the key window or invokes Open/Save.
@implementation QASuggestions {
  QADisplay _target;
  BOOL _live, _flipped;
  NSInteger _host, _total, _notice;
  QAPanel _layout;
  NSButton *_swap, *_close, *_back, *_forward, *_manage;
  NSImageView *_mark;
  NSTextField *_heading, *_empty;
  __weak NSButton *_marked;
  Record *_confirmation;
  NSTimer *_expiry;
  double _until;
  NSMutableSet<Record *> *_rejected;
}
- (BOOL)dragging {
  return _owner.dragging;
}
- (BOOL)canShow {
  return _owner.canShow;
}
- (BOOL)canFollow {
  return _owner.canFollow;
}
- (BOOL)empty {
  return !_owner.latest.count;
}
- (void)reconcile {
  if (!_owner.cleared)
    [_owner.index signal:QA_RECHECK];
}
- (void)discardWindow {
  [_expiry invalidate];
  _expiry = nil;
  _requested = nil;
  _confirmation = nil;
  if (_live) {
    _owner.index.visible = _owner.panel.visible;
    [_owner log:@"detached"];
  }
  _live = NO;
  _rows = nil;
  _rejected = nil;
  [_panel orderOut:nil];
  _panel = nil;
  _list = nil;
  if (_owner.beside)
    [_owner closePreview];
}
- (Records)available {
  Records all = _owner.latest;
  if (!_rejected.count)
    return all;
  [_rejected intersectSet:[NSSet setWithArray:all]];
  NSMutableArray *remaining = all.mutableCopy;
  [remaining removeObjectsInArray:_rejected.allObjects];
  return remaining;
}
- (void)resume {
  if (_live && !qa_suggestions_busy() && ![_rows isEqual:self.available])
    qa_suggestions_refresh();
}
- (void)close {
  qa_suggestions_hide(true);
}
- (void)manage {
  [_owner preferences];
}
- (void)previous {
  [_list move:ceil(_list.position) - qa_panel_metrics().visible];
}
- (void)next {
  [_list move:floor(_list.position) + qa_panel_metrics().visible];
}
- (void)swap {
  if (_layout.overlay) {
    _flipped = !_flipped;
    [_panel setFrame:rect(_flipped ? _layout.alternate : _layout.frame) display:YES];
  }
}
- (void)prepare:(NSInteger)host count:(NSInteger)count layout:(QAPanel)p {
  if (_panel && _host == host && _total == count)
    return;
  [_panel orderOut:nil];
  [_expiry invalidate];
  _marked = nil;
  _notice = -1;
  _host = host;
  _total = count;
  _layout = (QAPanel){0};
  _panel = [[Palette alloc] initWithContentRect:rect(p.frame)
                                      styleMask:NSWindowStyleMaskNonactivatingPanel
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
  _panel.colorSpace = NSColorSpace.sRGBColorSpace;
  _panel.hidesOnDeactivate = NO;
  _panel.level = NSFloatingWindowLevel;
  _panel.hasShadow = YES;
  _panel.opaque = NO;
  _panel.backgroundColor = NSColor.clearColor;
  _panel.collectionBehavior = NSWindowCollectionBehaviorTransient |
                              NSWindowCollectionBehaviorFullScreenAuxiliary |
                              NSWindowCollectionBehaviorMoveToActiveSpace;
  _panel.accessibilityLabel = host == 2 || host == 3
                                  ? L("Suggested Files")
                                  : F("QuickAttach · %@ suggestions", host == 4 ? L("Finder")
                                                                      : host    ? @"Chrome"
                                                                                : @"Safari");
  Surface *s = [Surface new];
  s.attached = YES;
  _panel.contentView = s;
  [s colors];
  weakSelf;
  s.leave = ^{
    [weak resume];
  };
  _mark = [NSImageView new];
  _heading = [NSTextField wrappingLabelWithString:@""];
  _close = icon(L("Dismiss Suggestions"), @"xmark", self, @selector(close));
  _swap = icon(L("Move suggestions to the other side"), @"arrow.left.arrow.right", self, @selector(swap));
  _back = icon(L("Previous files"), @"chevron.left", self, @selector(previous));
  _forward = icon(L("More files"), @"chevron.right", self, @selector(next));
  _list = qa_list_new();
  for (NSView *v in @[ _mark, _heading, _close, _swap, _back, _forward, _list, _list.counter ])
    [s addSubview:v];
  if (!count) {
    _empty = label(@"", 12, NSFontWeightRegular, NSColor.secondaryLabelColor);
    _empty.alignment = NSTextAlignmentCenter;
    _manage = icon(L("Manage Folders…"), @"folder", self, @selector(manage));
    _manage.imagePosition = NSImageLeading;
    _manage.imageHugsTitle = YES;
    _manage.contentTintColor = NSColor.controlAccentColor;
    [s addSubview:_empty];
    [s addSubview:_manage];
  }
  _list.onScroll = ^{
    strongSelf;
    self->_back.enabled = !self.list.start;
    self->_forward.enabled = !self.list.end;
  };
  [self arrange:p];
}
- (void)header {
  double right = NSMinX((!_back.hidden ? _back : !_swap.hidden ? _swap : _close).frame);
  BOOL narrow = right < 238, idle = _notice < 0;
  double range = narrow ? 74 : 80;
  _list.showsRange = idle;
  _list.counter.font = [NSFont monospacedDigitSystemFontOfSize:narrow ? 9.5 : 10.5
                                                        weight:NSFontWeightMedium];
  centerLine(_list.counter, right - range, 21, range);
  double end = right - (_list.counter.hidden ? 0 : range);
  QAColumns columns = qa_face_columns(_list.rowWidth, false);
  double text = 8 + columns.textStart;
  _mark.hidden = idle && end - text < 100;
  _mark.image = symbol(_notice == 7   ? @"folder.fill"
                       : _notice == 0 ? @"checkmark.circle.fill"
                                      : @"paperclip");
  _mark.contentTintColor =
      (_notice == 0 || _notice == 7) ? NSColor.systemGreenColor : NSColor.systemTealColor;
  _mark.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14
                                                                              weight:NSFontWeightSemibold];
  _mark.frame = NSMakeRect(columns.iconCenter, 10, 20, 22);
  double start = _mark.hidden ? 15 : text, w = end - start;
#if QA_PILOT
  NSString *title = L("Current Folder"), *shortTitle = L("Recent");
#else
  NSString *title = L("Suggested Files"), *shortTitle = L("Picks");
#endif
  _heading.stringValue = idle           ? title
                         : _notice == 0 ? L("Confirm in the dialog")
                         : _notice == 7 ? L("Folder located")
                                        : L("File not selected");
  _heading.maximumNumberOfLines = idle ? 1 : 0;
  _heading.lineBreakMode = idle ? NSLineBreakByTruncatingTail : NSLineBreakByWordWrapping;
  _heading.font = [NSFont systemFontOfSize:idle ? 14 : 13 weight:NSFontWeightSemibold];
  if (_heading.intrinsicContentSize.width + 4 > w) {
    _heading.font = [NSFont systemFontOfSize:idle ? 12.5 : 11.5
                                      weight:idle ? NSFontWeightSemibold : NSFontWeightMedium];
    if (idle && _heading.intrinsicContentSize.width + 4 > w) {
      _heading.stringValue = shortTitle;
      _heading.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    }
  }
  centerLine(_heading, start, 21, w);
}
- (void)arrange:(QAPanel)p {
  BOOL resized = p.frame.width != _layout.frame.width || p.frame.height != _layout.frame.height ||
                 p.horizontal != _layout.horizontal || p.overlay != _layout.overlay;
  if (!resized && NSEqualRects(rect(_layout.frame), rect(p.frame)) &&
      NSEqualRects(rect(_layout.alternate), rect(p.alternate)))
    return;
  _layout = p;
  _flipped = NO;
  [_panel setFrame:rect(p.frame) display:NO];
  if (!resized)
    return;
  double w = p.frame.width, h = p.frame.height;
  _list.hidden = !_total;
  if (!_total) {
    double d = MAX(0, (h - 98) / 3);
    centerLine(_empty, 6, 52 + d, w - 12);
    _manage.frame = NSMakeRect(6, 66 + d, w - 12, 28);
  }
  [_list arrange:NSMakeRect(10, 40, w - 20, p.horizontal ? 50 : h - qa_panel_metrics().fixed - 6)
           count:MAX(1, _total)
      horizontal:p.horizontal
        attached:YES];
  _swap.hidden = !p.overlay;
  _swap.frame = NSMakeRect(w - 70, 7, 30, 28);
  _close.frame = NSMakeRect(w - 38, 7, 30, 28);
  _back.hidden = _forward.hidden = !p.horizontal || !_list.scrollable;
  _back.frame = NSMakeRect(w - 104, 7, 30, 28);
  _forward.frame = NSMakeRect(w - 71, 7, 30, 28);
  [self header];
  _panel.contentView.needsDisplay = YES;
}
- (void)notice:(NSInteger)code file:(Record *)file until:(double)until {
  [_expiry invalidate];
  _expiry = nil;
  if (_marked)
    qa_row_feedback(_marked, 0);
  _marked = nil;
  _notice = code;
  _confirmation = (code == 0 || code == 7) ? file : nil;
  if (code == 0 && file) {
    _marked = [_list buttonAt:[_rows indexOfObject:file]];
    if (_marked)
      qa_row_feedback(_marked, 3);
  }
  [self header];
  if (code < 0)
    return;
  if (!until)
    announce(_panel, _heading.stringValue);
  _until = until ?: uptime() + ((code == 0 || code == 7) ? 2.2 : 1.6);
  weakSelf;
  _expiry = [NSTimer scheduledTimerWithTimeInterval:MAX(0, _until - uptime())
                                            repeats:NO
                                              block:^(NSTimer *t) {
                                                [weak notice:-1 file:nil until:0];
                                                [weak resume];
                                              }];
}
- (void)renderSuggestion:(const QADisplay *)t phase:(NSInteger)phase {
  if (!t || !_owner || _owner.dragging || (phase == 2 && (!_live || qa_suggestions_busy())))
    return;
  Records incoming = self.available;
  if (phase == 2)
    incoming = [_list follow:_rows incoming:incoming];
  BOOL refresh =
      phase != 2 || ((!_list.interacting || !_rows.count) && !_owner.beside && ![_rows isEqual:incoming]);
  NSArray<NSScreen *> *screens = NSScreen.screens;
  if (!screens.count)
    return;
  QARect areas[screens.count];
  for (NSUInteger i = 0; i < screens.count; i++)
    areas[i] = coords(screens[i].visibleFrame);
  double top = screens.firstObject.frame.size.height;
  QARect box = t->bounds, buttons[2];
  box.y = top - box.y - box.height;
  size_t n = 0;
  for (int i = 0; i < 2; i++) {
    QARect b = t->buttons[i];
    if (b.width > 0 && b.height > 0) {
      b.y = top - b.y - b.height;
      buttons[n++] = b;
    }
  }
  QAPanel p = {0};
  if (!qa_place(box, areas, screens.count, MAX(1, (refresh ? incoming : _rows).count), buttons, n, &p)) {
    qa_suggestions_hide(false);
    return;
  }
  [self display:t phase:phase layout:p rows:refresh ? incoming : nil];
}
- (void)display:(const QADisplay *)t phase:(NSInteger)phase layout:(QAPanel)p rows:(Records)incoming {
  if (!phase) {
    [self prepare:t->host count:incoming.count layout:p];
    return;
  }
  if (!self.canShow || (t->host == 4 && !self.canFollow))
    return;
  if (t->host != 4)
    [_owner hideForPicker];
  BOOL changed = _live && _target.kind != t->kind;
  _target = *t;
  if (incoming) {
    double pos = _live ? [_list restore:_rows to:incoming] : 0;
    Record *confirmed = changed ? nil : _confirmation;
    NSInteger notice = _notice;
    double until = _until;
    if (!_live)
      _owner.index.visible = YES;
    _live = YES;
    _rows = incoming;
    qa_suggestions_displayed();
    [self prepare:t->host count:_rows.count layout:p];
    [self arrange:p];
    if (_rows.count)
      [self bind:pos];
    if (confirmed && until > uptime() && [_rows containsObject:confirmed])
      [self notice:notice file:confirmed until:until];
    else
      [self notice:-1 file:nil until:0];
  } else {
    if (changed)
      [self notice:-1 file:nil until:0];
    [self arrange:p];
  }
  if (!_rows.count) {
    BOOL enabled = NO;
    for (Grant *g in _owner.grants)
      enabled |= g.enabled;
    _empty.stringValue = _owner.preparing      ? L("Finding files…")
                         : !_owner.hasSources  ? L("Choose your folders")
                         : _owner.errors.count ? L("Check folder access")
                         : !enabled            ? L("All folders are paused")
                                               : L("No suggestions yet");
    _manage.hidden = _owner.preparing;
  }
#if !QA_PREVIEW
  if (!_panel.visible || !_panel.onActiveSpace) {
    [_panel orderFrontRegardless];
    [_owner log:@"attached"];
  }
#endif
}
- (void)bind:(double)position {
  Records rows = _rows;
  Labels names = qa_folder_labels(rows, nil);
  weakSelf;
  [_list bind:position
         reuse:nil
      selected:-1
         build:^NSButton *(NSInteger i) {
           Record *file = rows[i];
           QASuggestions *controller = weak;
           if (!controller)
             return nil;
           NSButton *button = fileButton(
               file, names, i, NO, controller, @selector(pick:),
               ^uint8_t(NSButton *row, uint8_t input) {
                 return [weak gesture:input button:row file:file];
               },
               nil);
           button.enabled = !qa_suggestions_busy();
           return button;
         }];
}
- (Record *)bound:(NSButton *)button {
  NSInteger i = button.tag;
  if (!_live || qa_suggestions_busy() || !button.enabled || i < 0 || i >= _rows.count ||
      button.window != _panel || [_list buttonAt:i] != button)
    return nil;
  Record *r = _rows[i];
  return qa_row_file(button) == r && [r allowed:_owner.grants] ? r : nil;
}
- (BOOL)gesture:(RowInput)input button:(NSButton *)b file:(Record *)file {
  QAWindows *app = _owner;
  switch (input) {
  case Start:
    if (app.dragging || [self bound:b] != file || ![app resolve:file retain:YES] ||
        !qa_suggestions_start_drag())
      return NO;
    app.dragging = YES;
    if (app.beside)
      [app closePreview];
#if QA_PREVIEW
    app.dragAttempt = file;
    app.dragging = NO;
    qa_suggestions_end_drag();
    return NO;
#else
    return YES;
#endif
  case Released:
    [self resume];
    break;
  case Copied:
  case Cancelled: {
    mainAsync(^{
      app.dragging = NO;
      qa_suggestions_end_drag();
      for (NSButton *row in self.list.buttons)
        row.enabled = !qa_suggestions_busy();
      if (input == Copied) {
        [app extend:file];
        [self reconcile];
      }
      [self resume];
    });
    break;
  }
  case Peek:
  case Reveal:
    if ([self bound:b] != file || ![app resolve:file retain:input == Reveal])
      break;
    if (app.beside)
      [app closePreview];
    if (input == Reveal)
      [app reveal:file];
    else
      [app previewFile:file beside:_panel];
    break;
  }
  return NO;
}
- (void)pick:(NSButton *)b {
  Record *r = [self bound:b];
  if (!r || (r.temporary && ![_owner resolve:r retain:YES]))
    return;
  if (_owner.beside)
    [_owner closePreview];
  if (!qa_suggestions_select(r.folder, r.name.UTF8String, r.stamp, r.temporary))
    return;
  _requested = r;
  for (NSButton *row in _list.buttons)
    row.enabled = NO;
  if (_target.host != 4) {
    [self notice:-1 file:nil until:0];
    _marked = b;
    qa_row_feedback(b, 2);
  }
}
- (void)selectionResult:(const QAResolution *)result {
  if (!_live || !_requested)
    return;
  Record *r = _requested;
  _requested = nil;
  for (NSButton *b in _list.buttons)
    b.enabled = YES;
  NSArray *codes = @[
    @"verified", @"stale", @"unsupported", @"absent", @"view", @"navigation", @"disallowed", @"navigated"
  ];
  if (result->result < codes.count)
    [_owner log:codes[result->result]];
  Record *stable = nil;
  if (result->fresh) {
    stable = qa_stamp_equal(result->stamp, r.stamp, false) ? r : r.reread;
    if (stable && !qa_stamp_equal(stable.stamp, result->stamp, false))
      stable = nil;
  }
  if (_target.host == 4) {
    if (result->result == 7 && stable && self.canFollow && [_owner resolve:stable retain:YES])
      [_owner reveal:stable];
    return;
  }
  if (result->reject) {
    [self notice:-1 file:nil until:0];
    if (!_rejected)
      _rejected = [NSMutableSet new];
    [_rejected addObject:r];
    [self renderSuggestion:&_target phase:2];
  } else if (result->clear)
    [self notice:-1 file:nil until:0];
  else
    [self notice:result->result file:stable until:0];
}
@end
