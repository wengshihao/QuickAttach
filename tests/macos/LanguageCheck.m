#import "Lab.h"
#import "Transfer.h"
#import <Quartz/Quartz.h>

@interface QAWindows (Checks)
- (BOOL)capture:(NSEvent *)event;
- (void)start;
- (void)showUpdated;
- (void)accessState:(BOOL)value;
- (void)clearMessage;
@end
@interface Strip : NSView
- (instancetype)initRestoring:(BOOL)restore guide:(Guide *)guide;
- (NSDraggingItem *)item:(NSPoint)p;
@end
@interface Updates (Checks)
- (void)show:(NSString *)title
      detail:(NSString *)text
      symbol:(NSString *)glyph
     version:(NSString *)version
      action:(NSString *)action
      cancel:(NSString *)cancel
    progress:(BOOL)progress
      active:(BOOL)active;
- (void)advance:(NSInteger)n;
- (void)cancel;
@end
static void pass(const char *text) {
  printf("PASS %s %s\n", arg(2).UTF8String, text);
  fflush(stdout);
}
static NSArray<NSView *> *descendants(NSView *v) {
  NSMutableArray *all = v.subviews.mutableCopy;
  for (NSView *child in v.subviews)
    if (![child isKindOfClass:NSControl.class])
      [all addObjectsFromArray:descendants(child)];
  return all;
}
static NSButton *button(NSView *root, NSString *title) {
  for (NSButton *b in descendants(root))
    if ([b isKindOfClass:NSButton.class] && [b.title isEqual:title])
      return b;
  return nil;
}
static NSPopUpButton *menu(NSView *root) {
  for (NSPopUpButton *b in descendants(root))
    if ([b isKindOfClass:NSPopUpButton.class] &&
        [b.selectedItem.representedObject isKindOfClass:NSString.class])
      return b;
  return nil;
}
static void selectScope(NSView *v, NSString *key, NSString *title) {
  NSPopUpButton *popup = menu(v);
  check(popup);
  [popup selectItemWithTitle:title];
  check([key isEqual:popup.selectedItem.representedObject]);
  check([popup sendAction:popup.action to:popup.target]);
}
static void capture(NSView *v, NSString *name) {
  check(v && v.bounds.size.width > 0);
  [v layoutSubtreeIfNeeded];
  NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
  check(rep);
  [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
  for (NSTextField *field in descendants(v))
    if ([field isKindOfClass:NSTextField.class] && !field.hidden && field.maximumNumberOfLines != 1 &&
        field.stringValue.length && NSHeight(field.bounds) > 0) {
      NSSize size = [field.cell cellSizeForBounds:field.bounds];
      check(size.height <= NSHeight(field.bounds) + 2);
    }
  NSString *file = [NSString stringWithFormat:@"%@-%@.png", name, arg(2)];
  check([[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToURL:at(root(), file)
                                                                               atomically:YES]);
}
static void dark(NSView *v, NSString *name) {
  v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
  capture(v, name);
  v.appearance = nil;
}
static void waitFor(BOOL (^condition)(void)) {
  double limit = uptime() + 3;
  while (!condition() && uptime() < limit)
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.012]];
  check(condition());
}
static NSEvent *key(unsigned short code, NSString *s, NSUInteger mask, BOOL repeat) {
  return [NSEvent keyEventWithType:NSEventTypeKeyDown
                          location:NSZeroPoint
                     modifierFlags:mask
                         timestamp:0
                      windowNumber:0
                           context:nil
                        characters:s
       charactersIgnoringModifiers:s
                         isARepeat:repeat
                           keyCode:code];
}
static NSEvent *mouse(NSButton *b, NSEventType type, double delta) {
  NSPoint p = [b convertPoint:NSMakePoint(15 + delta, 17) toView:nil];
  return [NSEvent mouseEventWithType:type
                            location:p
                       modifierFlags:0
                           timestamp:uptime()
                        windowNumber:b.window.windowNumber
                             context:nil
                         eventNumber:1
                          clickCount:1
                            pressure:1];
}
static void guide(QAWindows *app) {
  NSPanel *w = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 416, 72)
                                          styleMask:NSWindowStyleMaskNonactivatingPanel
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
  for (int i = 0; i < 2; i++) {
    Strip *v = [[Strip alloc] initRestoring:i guide:app.guide];
    w.contentView = v;
    NSDraggingItem *item = [v item:NSMakePoint(10, 10)];
    check(item && [item.item isEqual:NSBundle.mainBundle.bundleURL.URLByStandardizingPath]);
    NSPasteboard *private = NSPasteboard.pasteboardWithUniqueName;
    check([private writeObjects:@[ item.item ]]);
    check([[NSURL URLFromPasteboard:private].path isEqual:NSBundle.mainBundle.bundleURL.path]);
    [private releaseGlobally];
    check([v hitTest:NSMakePoint(25, 35)] == v && [v hitTest:NSMakePoint(230, 35)] == v &&
          [v hitTest:NSMakePoint(388, 35)] != v);
    NSString *title = i ? @"access-restore" : @"access-guide";
    capture(v, title);
    dark(v, [title stringByAppendingString:@"-dark"]);
    check(button(v, L("Dismiss Guide")));
    [button(v, L("Dismiss Guide")) performClick:nil];
  }
  pass("Permission strip, app URL and drag area");
}
static void setup(QAWindows *app, NSArray<NSURL *> *dirs) {
  check(needs_setup(preferences()));
  app.fixtures = dirs;
  [app welcome];
  NSView *v = app.welcomePanel.contentView;
  QASetupOptions defaults = qa_setup_read(app.setup);
  check(defaults.folders == 3 && defaults.scope == 4 && defaults.nested);
  capture(v, @"first-run");
  dark(v, @"first-run-dark");
  NSURL *a = writeAt(dirs[0], @"Fresh.pdf", @"A"),
        *b = writeAt(mkdirAt(dirs[1], @"sub"), @"Nested.xlsx", @"B");
  NSButton *start = button(v, L("Get Started"));
  check(start && [start.keyEquivalent isEqual:@"\r"]);
  [start performClick:nil];
  waitFor(^BOOL {
    return app.ready && app.latest.count == 2;
  });
  check([scope() isEqual:@"allApps"] && app.grants.count == 2 && !needs_setup(preferences()) &&
        !app.errors.count);
  for (Grant *g in qa_directories(preferences()))
    check(g.nested && g.path);
  capture(v, @"first-access");
  [app accessState:YES];
  capture(v, @"first-ready");
  check(button(v, L("Done")));
  [app configure:YES];
  check(app.cleared && !app.preparing && app.canShow);
  QADisplay t = fixture(NSScreen.screens[0], 1);
  [app.attachment renderSuggestion:&t phase:1];
  check(!app.welcomePanel && !app.cleared && app.preparing);
  capture(app.attachment.panel.contentView, @"resume-browser");
  waitFor(^BOOL {
    return app.latest.count == 2;
  });
  [app.attachment renderSuggestion:&t phase:2];
  check(app.attachment.rows.count == 2);
  [app.attachment discardWindow];
  pass("First upload and automatic recovery after clearing history");
  [app configure:YES];
  [app accessState:NO];
  check([NSFileManager.defaultManager removeItemAtURL:a error:NULL] &&
        [NSFileManager.defaultManager removeItemAtURL:b error:NULL]);
  [app welcome];
  v = app.welcomePanel.contentView;
  [button(v, L("Documents")) performClick:nil];
  check(qa_setup_read(app.setup).folders == 7);
  [button(v, L("Documents")) performClick:nil];
  [button(v, L("Desktop")) performClick:nil];
  [button(v, L("Subfolders")) performClick:nil];
  selectScope(v, @"off", L("Off"));
  check(!qa_setup_read(app.setup).scope);
  selectScope(v, @"browsers", L("Browsers Only"));
  QASetupOptions custom = qa_setup_read(app.setup);
  check(custom.scope == 3 && custom.folders == 1 && !custom.nested);
  [app start];
  waitFor(^BOOL {
    return app.ready;
  });
  check(app.grants.count == 1 && !app.grants[0].nested);
  [app closeSetup];
  for (int i = 0; i < 2; i++) {
    app.fixtures = i ? @[] : @[ dirs[0] ];
    [app welcome];
    [app start];
    waitFor(^BOOL {
      return app.ready;
    });
    check(app.grants.count == 1 - i && app.skipped.length);
    capture(app.welcomePanel.contentView, i ? @"first-unavailable" : @"first-partial");
    [app closeSetup];
  }
  [app configure:YES];
  app.fixtures = nil;
  NSArray *keys = @[
    @"suggestionScope", @"chromeAssist", @"safariAssist", @"welcomed", @"sources", @"hot", @"compare"
  ];
  for (NSString *k in keys)
    [preferences() removeObjectForKey:k];
  for (NSString *k in keys) {
    check(needs_setup(preferences()));
    [preferences() setObject:@NO forKey:k];
    check(!needs_setup(preferences()));
    [preferences() removeObjectForKey:k];
  }
  pass("First run defaults, scope, denied folders and saved opt-outs");
}
static void bindings(QAWindows *a) {
  for (int i = 0; i < 5; i++) {
    QABinding b = qa_binding(a.bindings, i), d = qa_binding(NULL, i);
    check(b.enabled == d.enabled && b.shortcut.code == d.shortcut.code &&
          b.shortcut.flags == d.shortcut.flags);
  }
  for (int i = 0; i < 2; i++) {
    NSEvent *e = key(i + 8, i ? @"v" : @"c", NSEventModifierFlagCommand, NO);
    check(![a key:e] && ![a key:key(i + 8, i ? @"v" : @"c", NSEventModifierFlagCommand, YES)]);
    check(!qa_key_assign(a.bindings, 0, (QABinding){qa_key_event(e), true}));
  }
  NSDictionary *legacy = @{
    @"copyPath" :
        @{@"shortcut" : @{@"key" : @"c", @"flags" : @(NSEventModifierFlagCommand)}, @"enabled" : @YES}
  };
  [preferences() setObject:[NSJSONSerialization dataWithJSONObject:legacy options:0 error:NULL]
                    forKey:@"fileShortcuts"];
  QABindings *migrated = qa_bindings_create(preferences());
  check(!qa_binding(migrated, 3).enabled);
  qa_bindings_destroy(migrated);
  qa_bindings_reset(a.bindings);
  a.shortcuts = YES;
  [a drawSettings];
  capture(a.settings.contentView, @"shortcuts");
  dark(a.settings.contentView, @"shortcuts-dark");
  [button(a.settings.contentView, L("Preview")) performClick:nil];
  check(!qa_binding(a.bindings, 0).enabled && ![a key:key(49, @" ", 0, NO)]);
  QABindings *saved = qa_bindings_create(preferences());
  check(!qa_binding(saved, 0).enabled);
  qa_bindings_destroy(saved);
  [button(a.settings.contentView, L("Preview")) performClick:nil];
  [button(a.settings.contentView, L("Space")) performClick:nil];
  check(a.recording == 0 && [a capture:key(36, @"", 0, NO)] && a.notice);
  check([a capture:key(13, @"w", NSEventModifierFlagCommand, NO)] && a.notice);
  check([a capture:key(35, @"p", NSEventModifierFlagCommand, NO)] && !a.notice && a.recording == -1);
  a.recording = 0;
  check([a capture:key(53, @"", 0, NO)] && a.recording == -1);
  [button(a.settings.contentView, L("Restore Defaults")) performClick:nil];
  check(qa_binding(a.bindings, 0).shortcut.code == 32);
  a.shortcuts = NO;
  [a drawSettings];
  pass("Shortcut conflicts, reassignment, edit keys and persistence");
}
static void preview(QAWindows *app, NSURL *folder) {
  NSURL *url = writeAt(folder, @"preview.txt", @"A");
  app.grants = [NSMutableArray arrayWithObject:qa_directory(folder, YES, NO)];
  Record *r = qa_record(url, app.grants.firstObject.identifier);
  refresh(app, @[ r ]);
  check([app key:key(49, @" ", 0, NO)] && app.preview && app.previewItem);
  Palette *panel = app.preview;
  check(panel.keys(key(49, @" ", 0, YES)) && app.preview == panel);
  check([@"edited" writeToURL:url atomically:NO encoding:NSUTF8StringEncoding error:NULL]);
  [app refreshPreview];
  waitFor(^BOOL {
    return app.previewing.valid;
  });
  check(app.preview == panel && [app.previewing.key isEqual:r.key]);
  writeAt(folder, url.lastPathComponent, @"replacement");
  [app refreshPreview];
  waitFor(^BOOL {
    return button(panel.contentView, L("Preview New Version")) != nil;
  });
  check(app.preview == panel && [app.previewing.key isEqual:r.key]);
  [button(panel.contentView, L("Preview New Version")) performClick:nil];
  check(app.previewing.valid && ![app.previewing.key isEqual:r.key]);
  check([NSFileManager.defaultManager removeItemAtURL:url error:NULL]);
  [app refreshPreview];
  waitFor(^BOOL {
    return !app.previewItem;
  });
  check(app.preview == panel && panel.keys(key(49, @" ", 0, NO)) && !app.preview);
  pass("Quick Look save, atomic replacement, removal, repeat and explicit close");
}
static void hover(FileList *list) {
  CGEventRef raw = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, -1);
  NSEvent *wheel = [NSEvent eventWithCGEvent:raw];
  CFRelease(raw);
  [[list buttonAt:0] scrollWheel:wheel];
  check(list.position > 0 && fabs(list.position + wheel.scrollingDeltaY) < .01);
  [list move:0];
  list.testPointer = [NSValue valueWithPoint:[list convertPoint:NSMakePoint(15, 17)
                                                       fromView:[list buttonAt:0]]];
  for (NSNumber *slot in @[ @0, @14, @15, @16, @17, @14, @1, @0 ]) {
    [list move:slot.doubleValue];
    for (NSButton *button in list.buttons)
      check(!!(qa_row_state(button) & 16) == (button.tag == slot.integerValue));
  }
  list.testPointer = nil;
  [list move:0];
  for (NSButton *b in list.buttons)
    check(!(qa_row_state(b) & 16));
}
@interface Counter : NSObject
@property(nonatomic) int clicks;
@end
@implementation Counter
- (void)count {
  self.clicks++;
}
@end
static void gesture(QAWindows *a, NSButton *b, Record *r) {
  id target = b.target;
  SEL action = b.action;
  Counter *counter = [Counter new];
  b.target = counter;
  b.action = @selector(count);
  a.dragAttempt = nil;
  [b mouseDown:mouse(b, NSEventTypeLeftMouseDown, 0)];
  [b mouseDragged:mouse(b, NSEventTypeLeftMouseDragged, 2)];
  [b mouseUp:mouse(b, NSEventTypeLeftMouseUp, 2)];
  check(counter.clicks == 1 && !a.dragAttempt);
  [b mouseDown:mouse(b, NSEventTypeLeftMouseDown, 0)];
  [b mouseDragged:mouse(b, NSEventTypeLeftMouseDragged, 7)];
  [b mouseDragged:mouse(b, NSEventTypeLeftMouseDragged, 14)];
  [b mouseUp:mouse(b, NSEventTypeLeftMouseUp, 0)];
  check(counter.clicks == 1 && a.dragAttempt == r && !(qa_row_state(b) & 7) && !a.dragging &&
        !qa_suggestions_busy());
  b.target = target;
  b.action = action;
}
static void manual(QAWindows *a, Records rows) {
  refresh(a, rows);
  FileList *list = a.list;
  check(qa_scroll_custom(list) && list.start && [list.counter.stringValue isEqual:@"1–5 / 100"]);
  capture(a.glass, @"recent");
  [preferences() setBool:YES forKey:@"chromeAssist"];
  [a render:0];
  check(button(a.glass, L("Allow Access…")));
  capture(a.glass, @"access-pending");
  [preferences() removeObjectForKey:@"chromeAssist"];
  [a say:L("Folder unavailable. Check Settings.") tone:Warning];
  capture(a.glass, @"recent-warning");
  [a clearMessage];
  [a render:0];
  hover(list);
  pass("One hover during wheel scrolling");
  [list move:35];
  NSButton *b = [list buttonAt:37];
  check(qa_row_file(b) == rows[37] && [b accessibilityPerformPress] && a.chosen == rows[37] &&
        b.accessibilitySelected);
  check([a key:key(125, @"", 0, NO)] && a.chosen == rows[38]);
  check([a key:key(121, @"", 0, NO)] && a.chosen == rows[43] && list.position == 40);
  check([a key:key(18, @"1", 0, NO)] && a.chosen == rows[40]);
  check([a key:key(49, @" ", 0, NO)] && [a.preview.title isEqual:rows[40].name] && !a.beside);
  [a closePreview];
  check([a key:key(119, @"", 0, NO)] && a.chosen == rows.lastObject && list.end);
  capture(a.glass, @"recent-end");
  [a select:0];
  capture(a.glass, @"recent-pair");
  [a select:3];
  capture(a.glass, @"recent-selected");
  dark(a.glass, @"recent-dark");
  a.session = uuid();
  a.panel.alphaValue = 0;
  a.panel.ignoresMouseEvents = YES;
  [a.panel orderBack:nil];
  [a select:41];
  double pos = a.list.position;
  check([a key:key(36, @"", 0, NO)] && [a.revealed isEqual:rows[41].url] && a.panel.visible &&
        !a.canFollow);
  a.revealed = nil;
  check([a key:key(36, @"", 0, YES)] && !a.revealed && a.list.position == pos && a.chosen == rows[41]);
  b = [a.list buttonAt:41];
  NSMenu *m = [b menuForEvent:mouse(b, NSEventTypeRightMouseDown, 0)];
  for (NSNumber *cmd in @[ @3, @4 ]) {
    NSMenuItem *entry = [m itemWithTitle:qa_command_title(cmd.integerValue)];
    check(entry && !entry.keyEquivalent.length);
  }
  [m performActionForItemAtIndex:1];
  check([a.revealed isEqual:a.chosen.url]);
  a.revealed = nil;
  NSEvent *p = key(35, @"p", NSEventModifierFlagCommand, NO);
  check(qa_key_assign(a.bindings, 0, (QABinding){qa_key_event(p), true}) && ![a key:key(49, @" ", 0, NO)] &&
        [a key:p] && a.preview && a.preview.keys(p) && !a.preview);
  qa_bindings_reset(a.bindings);
  pass("Finder selection, stable scroll, menus, custom preview key");
  a.dragging = YES;
  check(!a.canShow);
  a.dragging = NO;
  [a previewFile:rows[0] beside:nil];
  check(a.preview && a.canShow);
  a.latest = @[];
  QADisplay t = fixture(NSScreen.screens.firstObject, 1);
  [a.attachment renderSuggestion:&t phase:1];
  check(!a.panel.visible && !a.preview);
  capture(a.attachment.panel.contentView, @"empty-browser");
  a.latest = rows;
  [a.attachment renderSuggestion:&t phase:2];
  check([a.attachment.rows isEqual:rows]);
  [a.attachment discardWindow];
  pass("Empty file picker and automatic refill");
}
static void attached(QAWindows *a, Records rows) {
  QASuggestions *side = a.attachment;
  a.settings.alphaValue = 0;
  a.settings.ignoresMouseEvents = YES;
  [a.settings orderBack:nil];
  check(a.canShow && a.settings.visible);
  QADisplay t = fixture(NSScreen.screens.firstObject, 1);
  for (int i = 0; i < 3; i++) {
    double width = i == 1 ? 1440 : 1280, height = i == 1 ? 900 : 800, picker = i == 2 ? 1000 : 880;
    QARect screen = {0, 64, width, height - 100},
           sheet = {(width - picker) / 2, 64 + (height - 100) / 2 - 224, picker, 448};
    QAPanel p = {0};
    check(qa_place(sheet, &screen, 1, rows.count, NULL, 0, &p));
    check(NSContainsRect(rect(screen), rect(p.frame)) && !NSIntersectsRect(rect(sheet), rect(p.frame)));
    check(i == 2 ? (p.horizontal && NSMaxY(rect(p.frame)) == sheet.y - 10)
                 : (!p.horizontal && p.frame.x == NSMaxX(rect(sheet)) + 10));
    [side display:&t phase:1 layout:p rows:rows];
    FileList *scroll = side.list;
    NSView *view = side.panel.contentView;
    check(scroll.hasVerticalScroller != p.horizontal);
    NSString *name = [NSString stringWithFormat:@"chrome-%.0f-%.0f", width, picker];
    capture(view, name);
    for (NSView *v in view.subviews)
      if (!v.hidden) {
        check(NSContainsRect(view.bounds, v.frame));
        for (NSView *other in view.subviews)
          if (v != other && !other.hidden)
            check(!NSIntersectsRect(v.frame, other.frame));
      }
    NSButton *first = [scroll buttonAt:0];
    check(first && first.enabled);
    gesture(a, first, rows[0]);
    for (int code = 0; code <= 7; code++) {
      [side notice:code file:rows[0] until:0];
      check((qa_row_state(first) & 3) == (code == 0 ? 3 : 0));
      check(first.accessibilitySelected == (code == 0));
      if (!code)
        capture(view, [name stringByAppendingString:@"-selected"]);
      [side notice:-1 file:nil until:0];
      check(!(qa_row_state(first) & 3));
    }
    if (i == 1) {
      hover(scroll);
      check(qa_scroll_custom(scroll));
      [scroll move:12];
      capture(view, @"scroll-light");
      dark(view, @"scroll-dark");
      dark(view, @"dark");
    }
    if (p.horizontal) {
      [side next];
      check(scroll.position == 5);
      [side previous];
      check(scroll.start);
    }
    [scroll reveal:99];
    check([scroll buttonAt:99] && scroll.end &&
          scroll.counter.cell.cellSize.width <= NSWidth(scroll.counter.frame));
    if (i == 1)
      capture(view, @"chrome-end");
    [scroll move:24];
    NSButton *b = [scroll buttonAt:24];
    Record *file = rows[24];
    NSMenu *menu = [b menuForEvent:mouse(b, NSEventTypeRightMouseDown, 0)];
    check([menu.itemArray.firstObject.title isEqual:L("Preview")] &&
          [menu.itemArray.lastObject.title isEqual:L("Show in Finder")]);
    [menu performActionForItemAtIndex:0];
    check(a.beside && a.previewing == file);
    [a closePreview];
    check(!a.beside);
    [menu performActionForItemAtIndex:1];
    check([a.revealed isEqual:file.url]);
    a.revealed = nil;
    [side notice:0 file:file until:0];
    NSMutableArray *shifted = rows.mutableCopy;
    [shifted removeLastObject];
    [shifted insertObject:rows.lastObject atIndex:0];
    a.latest = shifted;
    [b mouseDown:mouse(b, NSEventTypeLeftMouseDown, 0)];
    [side renderSuggestion:&t phase:2];
    check(side.rows[24] == file);
    [b mouseUp:mouse(b, NSEventTypeLeftMouseUp, 500)];
    [side renderSuggestion:&t phase:2];
    check(side.rows[25] == file);
    NSButton *moved = [side.list buttonAt:25];
    check(moved && (qa_row_state(moved) & 3) == 3 && [moved.toolTip hasPrefix:file.url.path]);
    [menu performActionForItemAtIndex:1];
    check(!a.revealed);
    [side discardWindow];
    a.latest = rows;
  }
  pass("Attached click versus drag, confirmation, reorder, stale menu and previews");
  QARect small = {0, 0, 1024, 440}, buttons[] = {{740, 104, 118, 36}, {880, 104, 118, 36}};
  QAPanel layout = {0};
  check(qa_place(small, &small, 1, rows.count, buttons, 2, &layout) && layout.overlay);
  [side display:&t phase:1 layout:layout rows:rows];
  [side swap];
  check(NSEqualRects(side.panel.frame, rect(layout.alternate)));
  [side swap];
  capture(side.panel.contentView, @"chrome-overlay");
  [side discardWindow];
  QARect screen = {0, 30, 1280, 740};
  check(qa_place((QARect){190, 160, 900, 560}, &screen, 1, 1, NULL, 0, &layout) &&
        layout.frame.width == 180 && layout.frame.height == 100);
  a.latest = @[ rows[0] ];
  [side display:&t phase:1 layout:layout rows:a.latest];
  check(side.list.counter.hidden);
  capture(side.panel.contentView, @"chrome-single");
  [side setValue:rows.firstObject forKey:@"requested"];
  QAResolution result = {.result = 6, .reject = true};
  [side selectionResult:&result];
  check(!side.rows.count && a.latest.count == 1);
  [side discardWindow];
  [side renderSuggestion:&t phase:1];
  check(side.rows.count == 1);
  [side discardWindow];
  [a.settings close];
  pass("Laptop layouts, overlay, single candidate and rejection scope");
}
static void preferencesCheck(QAWindows *app, NSArray<NSURL *> *dirs) {
  for (NSURL *dir in dirs)
    [app.grants addObject:qa_directory(dir, YES, NO)];
  app.grants[1].nested = NO;
  [app drawSettings];
  capture(app.settings.contentView, @"folder-settings");
  check(!app.access);
  NSArray *cases = @[ @"allApps", @"browsers", @"safariOnly", @"chromeOnly", @"off" ];
  NSArray *titles = @[ L("All Apps"), L("Browsers Only"), L("Safari Only"), L("Chrome Only"), L("Off") ];
  for (int i = 0; i < 5; i++) {
    saveScope(cases[i]);
    [app drawSettings];
    check([menu(app.settings.contentView).selectedItem.representedObject isEqual:cases[i]]);
    check([menu(app.settings.contentView).selectedItem.title isEqual:titles[i]]);
  }
  selectScope(app.settings.contentView, @"allApps", L("All Apps"));
  for (int i = 1; i <= 3; i++) {
    if (i == 2)
      [preferences() setBool:YES forKey:@"hadBrowserAccess"];
    if (i == 3)
      app.trusted = YES;
    [app drawSettings];
    check(app.access == i);
    check((button(app.settings.contentView, L("System Settings…")) != nil) == (i < 3));
    capture(app.settings.contentView,
            @[ @"", @"settings-request", @"settings-restore", @"settings-active" ][i]);
  }
  NSArray *examples = @[ @"~/Projects/Exports", @"~/Downloads", @"~/Desktop" ];
  int seen = 0;
  for (NSTextField *f in descendants(app.settings.contentView))
    if ([f isKindOfClass:NSTextField.class]) {
      NSUInteger n = [[dirs valueForKey:@"path"] indexOfObject:f.stringValue];
      if (n != NSNotFound) {
        f.stringValue = examples[n];
        seen++;
      }
    }
  check(seen == 3);
  capture(app.settings.contentView, @"settings-guide");
  app.trusted = NO;
  check(app.access == 2);
  [preferences() removeObjectForKey:@"hadBrowserAccess"];
  selectScope(app.settings.contentView, @"off", L("Off"));
  for (NSString *k in @[ @"suggestionScope", @"safariAssist", @"chromeAssist" ])
    [preferences() removeObjectForKey:k];
  // Browser-only installs predate the scope key. An invalid key must
  // never resurrect the legacy switches or expand observation to other apps.
  [preferences() setBool:YES forKey:@"chromeAssist"];
  check([scope() isEqual:@"chromeOnly"]);
  [preferences() setObject:@"allApps\0off" forKey:@"suggestionScope"];
  check([scope() isEqual:@"off"]);
  [preferences() setObject:@[] forKey:@"suggestionScope"];
  check([scope() isEqual:@"off"]);
  saveScope(@"safariOnly");
  check([preferences() boolForKey:@"safariAssist"] && ![preferences() boolForKey:@"chromeAssist"]);
  for (NSString *k in @[ @"suggestionScope", @"safariAssist", @"chromeAssist" ])
    [preferences() removeObjectForKey:k];
  pass("Scope migration, pending, restored and revoked access");
}
static void updates(QAWindows *a) {
  Updates *u = a.updates;
  [u show:F("QuickAttach %@ is available", @"0.13.0")
        detail:[arg(2) isEqual:@"en"] ? @"Find your files faster." : @"更快找到文件。"
        symbol:nil
       version:F("Version %@ → %@ · %@", @"0.12.0", @"0.13.0", @"1.5 MB")
        action:L("Update & Restart")
        cancel:L("Later")
      progress:NO
        active:NO];
  NSView *v = [[u valueForKey:@"window"] contentView];
  NSButton *skip = button(v, L("Skip Version")), *later = button(v, L("Later")),
           *accept = button(v, L("Update & Restart"));
  check(skip && later && accept && !NSIntersectsRect(skip.frame, later.frame) &&
        !NSIntersectsRect(later.frame, accept.frame));
  capture(v, @"update-offer");
  [u show:L("Checking for updates…")
        detail:L("QuickAttach will restart once the download is verified.")
        symbol:nil
       version:nil
        action:nil
        cancel:L("Cancel")
      progress:YES
        active:NO];
  [u advance:67];
  check([[u valueForKey:@"meter"] doubleValue] == 67);
  capture([[u valueForKey:@"window"] contentView], @"update-progress");
  [u cancel];
  pass("Bilingual update offer and progress");
}
@implementation QAWindows (Lab)
- (void)exercise {
  BOOL zh = [arg(2) isEqual:@"zh-Hans"];
  NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
  check([L("Settings…") isEqual:zh ? @"设置…" : @"Settings…"]);
  guide(self);
  [self render:0];
  capture(self.glass, @"welcome");
  [self drawSettings];
  capture(self.settings.contentView, @"settings");
  check(button(self.settings.contentView, L("Automatically check for updates")) &&
        button(self.settings.contentView, L("Suggested Files")));
  updates(self);
  NSArray *names =
      zh ? @[ @"提案.pdf", @"提案.pdf", @"首页设计.png", @"项目预算.xlsx", @"会议纪要.docx" ]
         : @[ @"Proposal.pdf", @"Proposal.pdf", @"Homepage.png", @"Budget.xlsx", @"Meeting notes.docx" ];
  NSArray *sources = zh ? @[ @"导出", @"下载", @"桌面" ] : @[ @"Exports", @"Downloads", @"Desktop" ];
  NSMutableArray<NSURL *> *dirs = [NSMutableArray new];
  for (NSString *s in sources)
    [dirs addObject:mkdirAt(root(), s)];
  setup(self, dirs);
  bindings(self);
  preview(self, dirs[0]);
  [self configure:YES];
  [self.grants removeAllObjects];
  int slot[] = {0, 1, 2, 1, 2}, sizes[] = {1530200, 1431250, 816300, 75000, 98400},
      ages[] = {12, 180, 720, 1260, 7200};
  for (int i = 0; i < 5; i++) {
    NSURL *url = at(dirs[slot[i]], names[i]);
    check([[NSMutableData dataWithLength:sizes[i]] writeToURL:url atomically:NO]);
    check([NSFileManager.defaultManager
        setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSinceNow:-ages[i]]}
         ofItemAtPath:url.path
                error:NULL]);
  }
  for (int i = 0; i < 105; i++) {
    NSURL *url = writeAt(
        dirs[i % 3], [NSString stringWithFormat:@"%@-%d.txt", zh ? @"历史附件" : @"Attachment", i], @"0");
    check([NSFileManager.defaultManager
        setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSince1970:i + 1]}
         ofItemAtPath:url.path
                error:NULL]);
  }
  preferencesCheck(self, dirs);
  weakSelf;
  self.published = ^(Records rows) {
    strongSelf;
    if (rows.count != qa_recent_limit())
      return;
    self.published = nil;
    manual(self, rows);
    attached(self, rows);
    exit(0);
  };
  [self configure:NO];
  after(10, ^{
    exit(3);
  });
}
@end
