#import "Desktop.h"
#import <Quartz/Quartz.h>
#import <malloc/malloc.h>

NSUserDefaults *preferences(void) {
#ifdef QA_LAB
  static NSUserDefaults *isolated;
  if (!isolated)
    isolated =
        [[NSUserDefaults alloc] initWithSuiteName:[@"app.quickattach.lab." stringByAppendingString:uuid()]];
  return isolated;
#else
  return NSUserDefaults.standardUserDefaults;
#endif
}

@implementation QAWindows {
  Records _rendered;
  Labels _labels;
  NSInteger _highlight;
  double _built;
  NSArray<NSView *> *_toolbar;
  NSImageView *_mark;
  NSTextField *_title;
  NSButton *_allow;
  NSString *_message;
  Tone _tone;
  NSTimer *_expiry, *_clear;
  dispatch_queue_t _utility;
  BOOL _diagnostics;
}
- (instancetype)init {
  if (!(self = [super init]))
    return nil;
  _panel = [[Palette alloc] initWithContentRect:NSZeroRect
                                      styleMask:NSWindowStyleMaskBorderless
                                        backing:NSBackingStoreBuffered
                                          defer:NO];
  _glass = [Surface new];
  _attachment = [QASuggestions new];
  _attachment.owner = self;
  _guide = [Guide new];
  _updates = [Updates new];
  _updates.owner = self;
  _index = [Subscription new];
  _grants = qa_directories(preferences());
  _bindings = qa_bindings_create(preferences());
  _current = _latest = @[];
  _errors = [NSSet set];
  _selected = _recording = _highlight = -1;
  _utility = dispatch_queue_create("app.quickattach.maintenance", DISPATCH_QUEUE_SERIAL);
  _diagnostics = [NSProcessInfo.processInfo.arguments containsObject:@"--picker-diagnostics"];
  NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                     inDomains:NSUserDomainMask]
                    .firstObject;
  _images = [base URLByAppendingPathComponent:@"app.quickattach.local/Images" isDirectory:YES];
#ifdef QA_LAB
#if QA_PILOT || QA_DRAG
  _images = [NSFileManager.defaultManager.temporaryDirectory
      URLByAppendingPathComponent:QA_PILOT ? @"app.quickattach.pilot/Images"
                                           : @"app.quickattach.drag/Images"
                      isDirectory:YES];
  _diagnostics = QA_PILOT;
#else
  _images = [[NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[1]
                        isDirectory:YES] URLByAppendingPathComponent:@"Private" isDirectory:YES];
#endif
#endif
  _store = qa_images_open(_images.path.UTF8String);
  return self;
}
- (void)dealloc {
  qa_bindings_destroy(_bindings);
  qa_images_destroy(_store);
}
- (BOOL)installing {
  return _updates.installing;
}
- (BOOL)updatesAvailable {
  return _updates.enabled;
}
- (NSString *)updateVersion {
  return _updates.availableVersion;
}
- (BOOL)showing {
  return _panel.visible || _settings.visible;
}
- (BOOL)hasSources {
  return _grants.count > 0;
}
- (BOOL)canInterrupt {
  return !_welcomePanel && !_dragging && !_panel.visible && !_preview && !_comparison &&
         !_settings.attachedSheet && !qa_suggestions_attached() && !_guide.panel && !NSApp.modalWindow;
}
- (BOOL)pressed {
#if QA_PREVIEW
  if (_simulatePress)
    return _list.pressed;
#endif
  return (NSEvent.pressedMouseButtons & 1) && _list.pressed;
}
- (BOOL)canShow {
  return !self.installing && !_dragging && !_settings.attachedSheet && !_panel.attachedSheet &&
         !_preview.attachedSheet && !_comparison.attachedSheet && (!_panel.visible || !self.pressed);
}
- (BOOL)canFollow {
  return self.canShow && !_panel.visible && !_cleared;
}
- (BOOL)freeToFollow {
  return !_dragging && !_preview && !_comparison && !_panel.attachedSheet && !self.pressed;
}
- (void)hideForPicker {
  if (!self.canShow)
    return;
  if (_cleared)
    [self configure:NO];
  if (_ready && _trusted)
    [self closeSetup];
  if (_panel.visible) {
    _previous = nil;
    [self dismiss];
  }
}
- (void)log:(NSString *)s {
  if (_diagnostics) {
    printf("QuickAttach %s\n", s.UTF8String);
    fflush(stdout);
  }
}
- (uint8_t)access {
  return qa_scope_access(scope(), _trusted, [preferences() boolForKey:@"hadBrowserAccess"]);
}
- (void)accessState:(BOOL)allowed {
  if (allowed || [scope() isEqual:@"off"])
    [_guide stop];
  if (allowed == _trusted)
    return;
  _trusted = allowed;
  [self log:allowed ? @"assist-on" : @"assist-off"];
  if (_ready)
    [self drawWelcome];
  if (_settings.visible)
    [self drawSettings];
  if (_panel.visible)
    [self header];
}
- (void)prepareWithHotKey:(BOOL (^)(NSInteger))hot access:(dispatch_block_t)access {
  self.hot = hot;
  self.accessChanged = access;
  _panel.colorSpace = NSColorSpace.sRGBColorSpace;
  _panel.contentView = _glass;
  _panel.opaque = NO;
  _panel.backgroundColor = NSColor.clearColor;
  _panel.hasShadow = YES;
  _panel.floatingPanel = YES;
  _panel.level = NSFloatingWindowLevel;
  _panel.hidesOnDeactivate = NO;
  _panel.releasedWhenClosed = NO;
  _panel.collectionBehavior =
      NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
  weakSelf;
  _panel.keys = ^BOOL(NSEvent *e) {
    return [weak key:e];
  };
  _panel.accessibilityLabel = L("QuickAttach Suggested Files");
  [_glass colors];
  _glass.leave = ^{
    [weak follow:NO];
  };
  _title = label(@"QuickAttach", 16, NSFontWeightSemibold, NSColor.labelColor);
  _mark = [NSImageView new];
  // The window owns its fixed controls. Refreshing rows only replaces the
  // content below them, including when sources temporarily become empty.
  [_glass addSubview:_mark];
  [_glass addSubview:_title];
  place(_glass, icon(L("More Actions"), @"ellipsis.circle", self, @selector(showActions:)), 290, 11, 32,
        30);
  place(_glass, icon(L("Settings ⌘,"), @"gearshape", self, @selector(preferences)), 326, 11, 32, 30);
  place(_glass, icon(L("Close Esc"), @"xmark", self, @selector(dismiss)), 363, 11, 30, 30);
  _toolbar = _glass.subviews.copy;
  _allow = [NSButton buttonWithTitle:L("Allow Access…") target:self action:@selector(openAccessSettings)];
  _allow.bezelStyle = NSBezelStyleRounded;
  _allow.controlSize = NSControlSizeSmall;
  _allow.accessibilityLabel = L("Allow automatic suggestions");
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(sheet:)
                                             name:NSWindowDidEndSheetNotification
                                           object:_panel];
}
- (void)sheet:(NSNotification *)n {
  mainAsync(^{
    [self follow:NO];
  });
}
- (void)register {
  _conflict = !_hot([preferences() integerForKey:@"hot"]);
}
- (void)quit {
  if (!self.installing)
    [NSApp terminate:nil];
}
- (void)finish {
  [_guide stop];
  [_action cancel];
  [_comparisonAction cancel];
  if (_setup)
    qa_setup_release(_setup);
  _setup = NULL;
  [_index connect:self clear:YES];
}
- (void)loadSources {
  [self configure:NO];
}
- (void)scheduleUpdates {
  [_updates schedule];
}
- (void)checkForUpdates {
  [_updates check];
}
- (void)setAutomaticUpdates:(NSButton *)b {
  [_updates toggle:b.state == NSControlStateValueOn];
  [self drawSettings];
}
- (void)wake:(NSNotification *)n {
  if (!_cleared)
    [_index signal:QA_WAKE];
  if ([n.name isEqual:NSWorkspaceDidWakeNotification])
    [_updates afterWake];
}
- (void)maintenance {
  NSMutableSet *keys = [NSMutableSet setWithArray:[_current valueForKey:@"key"]];
  if (_previewing)
    [keys addObject:_previewing.key];
  dispatch_async(_utility, ^{
    qa_images_clean(self.store, keys.allObjects, NSDate.date.timeIntervalSince1970);
  });
}
- (void)invalidate {
  [_expiry invalidate];
  _expiry = nil;
  _rendered = nil;
  _labels = nil;
  _highlight = -1;
  if (!_panel.visible) {
    _glass.subviews = _toolbar;
    _list = nil;
  }
}
- (void)configure:(BOOL)clear {
  [_action cancel];
  [self invalidate];
  qa_suggestions_hide(false);
  _epoch++;
  _current = _latest = @[];
  _errors = [NSSet set];
  _selected = -1;
  _cleared = clear;
  _preparing = NO;
  for (Grant *g in _grants)
    _preparing |= !clear && g.enabled;
  [_index connect:self clear:clear];
  if (_panel.visible)
    [self render:0];
}
- (void)receive:(Records)rows errors:(NSSet *)errors origin:(NSString *)session explicit:(BOOL)explicit {
  if (!_latest.count && rows.count)
    [self log:@"ready"];
  BOOL changed = _preparing || ![_errors isEqual:errors], refresh = changed || ![rows isEqual:_latest];
  _preparing = NO;
  if (refresh && !_panel.visible)
    [self invalidate];
  _latest = rows;
  _errors = errors;
  [self refreshPreview];
  if (refresh)
    qa_suggestions_refresh();
  if (changed && _settings.visible)
    [self drawSettings];
  if (_panel.visible && [_session isEqual:session]) {
    for (Record *r in _comparing)
      if (!r.valid) {
        [_comparison close];
        break;
      }
    [self follow:explicit];
    if (changed) {
      if (!_current.count)
        [self render:0];
      else
        [self header];
    }
  }
#ifdef QA_LAB
  if (self.published)
    self.published(rows);
#endif
}
- (void)toggle {
  if (!_panel.visible)
    [self showFiles];
  else if (!NSApp.active && self.freeToFollow) {
    [NSApp activate];
    [_panel makeKeyAndOrderFront:nil];
  } else
    [self dismiss];
}
- (void)showFiles {
  if (![self leaveSetup] || _panel.attachedSheet || _settings.attachedSheet || _dragging)
    return;
  qa_suggestions_hide(false);
  if (_cleared)
    [self configure:NO];
  NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
  if (app && app.processIdentifier != NSProcessInfo.processInfo.processIdentifier)
    _previous = app;
  _session = uuid();
  _index.visible = YES;
  _index.session = _session;
  if (_index.handle)
    qa_index_open(_index.handle, _session.UTF8String);
  [_settings close];
  [_expiry invalidate];
  _expiry = nil;
  [self clearMessage];
  _untouched = YES;
  _current = _latest;
  _selected = _current.count && !_current.firstObject.pick.conflict ? 0 : -1;
  [self render:0];
  NSRect area = NSScreen.mainScreen.visibleFrame;
  for (NSScreen *screen in NSScreen.screens)
    if (NSPointInRect(NSEvent.mouseLocation, screen.frame)) {
      area = screen.visibleFrame;
      break;
    }
  [_panel setFrameTopLeftPoint:NSMakePoint(NSMaxX(area) - 434, NSMaxY(area) - 22)];
  [NSApp activate];
  [_panel makeKeyAndOrderFront:nil];
}
- (void)dismiss {
  if (_dragging || _panel.attachedSheet)
    return;
  [_action cancel];
  _session = nil;
  _index.visible = NO;
  [self closePreview];
  [_comparison close];
  [_panel orderOut:nil];
  BOOL reuse = _current.count && [_current isEqual:_latest] &&
               _selected == (_current.firstObject.pick.conflict ? -1 : 0) && !_message;
  for (Record *r in _current)
    if (r.temporary)
      reuse = NO;
  if (reuse) {
    weakSelf;
    [_expiry invalidate];
    _expiry = [NSTimer scheduledTimerWithTimeInterval:8
                                              repeats:NO
                                                block:^(NSTimer *t) {
                                                  [weak invalidate];
                                                }];
  } else
    [self invalidate];
  _current = @[];
  _selected = -1;
  if (NSApp.active)
    [_previous activateWithOptions:0];
  _previous = nil;
}
- (Record *)chosen {
  return _selected >= 0 && _selected < _current.count ? _current[_selected] : nil;
}
- (void)follow:(BOOL)explicit {
  if (!_panel.visible || !_session || [_current isEqual:_latest] || !self.freeToFollow)
    return;
  Records next = !explicit && _list ? [_list follow:_current incoming:_latest] : _latest;
  if ([next isEqual:_current])
    return;
  double pos = explicit ? 0 : [_list restore:_current to:next];
  Record *choice = self.chosen;
  _current = next;
  _selected = -1;
  if (explicit || _untouched) {
    if (next.count && !next.firstObject.pick.conflict)
      _selected = 0;
    if (explicit) {
      _untouched = NO;
      [self clearMessage];
    }
  } else if (choice)
    for (NSUInteger i = 0; i < next.count; i++)
      if ([next[i].key isEqual:choice.key] && [next[i] sameLocation:choice]) {
        _selected = i;
        break;
      }
  [self render:pos];
}
- (void)clearMessage {
  [_clear invalidate];
  _clear = nil;
  _message = nil;
}
- (void)say:(NSString *)text tone:(Tone)tone {
  [self clearMessage];
  _message = text;
  _tone = tone;
  [self header];
  announce(_panel, text);
  weakSelf;
  _clear = [NSTimer scheduledTimerWithTimeInterval:tone == Success ? 2 : 5
                                           repeats:NO
                                             block:^(NSTimer *t) {
                                               strongSelf;
                                               [self clearMessage];
                                               [self header];
                                             }];
}
- (void)header {
  NSString *status = _message
                         ?: (_errors.count           ? L("Folder unavailable. Check Settings.")
                             : self.chosen.temporary ? L("Temporary PNG · Kept at least 24 hours")
                                                     : nil);
  BOOL idle = !status;
  Tone kind = _message ? _tone : _errors.count ? Warning : Info;
  _mark.image = symbol(kind == Success   ? @"checkmark.circle.fill"
                       : kind == Warning ? @"exclamationmark.triangle.fill"
                       : idle            ? @"paperclip"
                                         : @"info.circle");
  _mark.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:idle ? 17 : 15
                                                                              weight:NSFontWeightSemibold];
  _mark.contentTintColor = kind == Success   ? NSColor.systemGreenColor
                           : kind == Warning ? NSColor.systemOrangeColor
                                             : NSColor.systemTealColor;
  _title.stringValue = status ?: L("Suggested Files");
  _title.font = [NSFont systemFontOfSize:idle ? 16 : 12
                                  weight:idle ? NSFontWeightSemibold : NSFontWeightMedium];
  _title.maximumNumberOfLines = idle ? 1 : 2;
  _title.lineBreakMode = NSLineBreakByWordWrapping;
  _title.toolTip = status;
  double start = _current.count ? 10 + qa_face_columns(386, true).textStart : 45;
  centerLine(_title, start, 26, (idle ? 202 : 285) - start);
  BOOL offer = idle && (self.access == 1 || self.access == 2);
  if (offer) {
    _allow.toolTip = self.access == 1
                         ? L("Automatic suggestions need Accessibility access for QuickAttach.")
                         : L("Suggestions paused. If access is on, remove and re-add QuickAttach.");
    if (!_allow.superview)
      place(_glass, _allow, 201, 13, 89, 26);
  } else
    [_allow removeFromSuperview];
  _list.showsRange = idle && !offer;
  if (_list)
    centerLine(_list.counter, 202, 26, 84);
}
- (void)highlight {
  if (_highlight == _selected)
    return;
  NSButton *old = [_list buttonAt:_highlight], *next = [_list buttonAt:_selected];
  if (old)
    qa_row_feedback(old, 0);
  if (next)
    qa_row_feedback(next, 1);
  _highlight = _selected;
}
- (BOOL)fresh {
  return _rendered.count && _list && uptime() - _built < 8;
}
- (void)render:(double)pos {
  if (self.fresh && _current.count == _rendered.count) {
    BOOL same = YES;
    for (NSUInteger i = 0; i < _current.count; i++)
      if (![_current[i] samePresentation:_rendered[i]]) {
        same = NO;
        break;
      }
    [self highlight];
    if (!same)
      [self bind:pos];
    else if (pos != _list.position)
      [_list move:pos];
    if (!same || _message || _errors.count || self.chosen.temporary || _title.toolTip ||
        ((_allow.superview != nil) != (self.access == 1 || self.access == 2)))
      [self header];
    return;
  }
  [self invalidate];
  _highlight = _selected;
  _built = uptime();
  NSUInteger visible = MIN(_current.count, qa_panel_metrics().visible);
  double height = visible ? 64 * visible + 60 : self.hasSources ? 175 : 258;
  NSPoint top = NSMakePoint(NSMinX(_panel.frame), NSMaxY(_panel.frame));
  [_panel setContentSize:NSMakeSize(410, height)];
  if (_panel.visible && _panel.screen) {
    NSRect area = _panel.screen.visibleFrame;
    [_panel setFrameTopLeftPoint:NSMakePoint(MAX(NSMinX(area), MIN(NSMaxX(area) - 410, top.x)),
                                             MIN(NSMaxY(area), MAX(NSMinY(area) + height, top.y)))];
  }
  if (_panel.visible)
    _glass.subviews = _toolbar;
  _list = nil;
  _mark.frame = NSMakeRect(visible ? qa_face_columns(386, true).iconCenter : 16, 13, 24, 26);
  if (!visible)
    [self emptyState];
  else {
    _list = qa_list_new();
    [_glass addSubview:_list];
    [_glass addSubview:_list.counter];
    [_list arrange:NSMakeRect(12, 52, 386, 64 * visible - 4)
             count:_current.count
        horizontal:NO
          attached:NO];
    [self bind:pos];
  }
  [self header];
  [_panel invalidateShadow];
}
- (void)bind:(double)position {
  Records rows = _current;
  Labels names = qa_folder_labels(rows, _labels);
  BOOL preserve = NSWorkspace.sharedWorkspace.voiceOverEnabled;
  NSMutableArray *help = [NSMutableArray new];
  for (size_t i = 0; i < 2; i++) {
    QABinding binding = qa_binding(_bindings, i);
    if (binding.enabled)
      [help addObject:[NSString stringWithFormat:@"%@ %@", qa_key_title(binding.shortcut, L("Space")),
                                                 qa_command_title(i)]];
  }
  NSString *keys = [help componentsJoinedByString:@" · "];
  weakSelf;
  [_list bind:position
      reuse:^NSInteger(NSUInteger i) {
        if (i >= self->_rendered.count)
          return -1;
        Record *r = self->_rendered[i];
        if (![self->_labels[r.path] isEqual:names[r.path]])
          return -1;
        if ([r samePresentation:rows[i]])
          return i;
        if (!preserve) {
          NSUInteger j = [rows indexOfObject:r];
          if (j != NSNotFound && [r samePresentation:rows[j]])
            return j;
        }
        return -1;
      }
      selected:_selected
      build:^NSButton *(NSInteger i) {
        QAWindows *controller = weak;
        if (!controller)
          return nil;
        Record *r = rows[i];
        NSButton *b = fileButton(
            r, names, i, i == controller.selected, controller, @selector(chooseRow:),
            ^uint8_t(NSButton *button, uint8_t input) {
              return [weak gesture:input file:r];
            },
            ^NSMenu * {
              return [weak menuFor:r];
            });
        if (keys.length) {
          b.toolTip = [b.toolTip stringByAppendingFormat:@"\n%@", keys];
          b.accessibilityHelp = keys;
        }
        return b;
      }];
  _rendered = rows;
  _labels = names;
}
- (void)chooseRow:(NSButton *)b {
  if ([_list buttonAt:b.tag] == b && b.tag >= 0 && b.tag < _current.count &&
      [_current[b.tag] isEqual:qa_row_file(b)])
    [self select:b.tag];
}
- (BOOL)gesture:(RowInput)input file:(Record *)r {
  if (input == Start) {
    if (_dragging || ![_current containsObject:r] || ![self resolve:r retain:YES])
      return NO;
    _untouched = NO;
    _dragging = YES;
    return YES;
  }
  if (input == Released)
    mainAsync(^{
      [self follow:NO];
    });
  if (input == Peek)
    [self peek];
  if (input == Copied || input == Cancelled)
    mainAsync(^{
      self.dragging = NO;
#if QA_DRAG
      printf("source ended %d\n", input == Copied);
      fflush(stdout);
#endif
      if (input == Copied) {
        [self extend:r];
        [self dismiss];
      } else {
        [self follow:NO];
        [self say:L("Drop canceled") tone:Info];
      }
    });
  return NO;
}
- (void)select:(NSInteger)i {
  if (i < 0 || i >= _current.count || _dragging)
    return;
  [_action cancel];
  _untouched = NO;
  BOOL update = _message || self.chosen.temporary != _current[i].temporary;
  _selected = i;
  [self clearMessage];
  if (self.fresh) {
    [self highlight];
    if (update)
      [self header];
  } else
    [self render:_list.position];
  [_list reveal:i];
  NSButton *b = [_list buttonAt:i];
  if (b)
    NSAccessibilityPostNotification(b, NSAccessibilitySelectedChildrenChangedNotification);
}
- (BOOL)extend:(Record *)r {
  return !r.temporary || !qa_images_extend(_store, r.key.UTF8String, NSDate.date.timeIntervalSince1970);
}
- (BOOL)resolve:(Record *)file retain:(BOOL)retain {
  if (!file || ![file allowed:_grants] || !file.valid) {
    [_index signal:QA_RECHECK];
    mainAsync(^{
      [self follow:NO];
    });
    return NO;
  }
  if (retain && ![self extend:file]) {
    [self say:L("Could not extend image retention.") tone:Warning];
    return NO;
  }
  return YES;
}
- (void)reveal:(Record *)file {
#if QA_PREVIEW
  self.revealed = file.url;
#else
  [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ file.url ]];
#endif
}
- (void)windowWillClose:(NSNotification *)note {
  NSWindow *w = note.object;
  if (w == _settings) {
    _recording = -1;
    _notice = nil;
    _shortcuts = NO;
    _settings = nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
                     malloc_zone_pressure_relief(NULL, 0);
                   });
    return;
  }
  if (w == _comparison) {
    [_comparisonAction cancel];
    _comparison = nil;
    _comparing = nil;
  } else if (w == _preview) {
    _previewGeneration++;
    [_previewItem close];
    _previewItem = nil;
    _preview = nil;
    _previewing = nil;
    if (_beside) {
      _beside = NO;
      mainAsync(^{
        qa_suggestions_refresh();
      });
      return;
    }
  } else
    return;
  if (_panel.visible && _session) {
    [_panel makeKeyAndOrderFront:nil];
    [self follow:NO];
  }
}
@end
