#import "Desktop.h"
#import <Quartz/Quartz.h>

enum Command { Preview, Finder, Compare, CopyPath, Paste, SaveCopy, Remove };
static const NSUInteger modifiers = NSEventModifierFlagCommand | NSEventModifierFlagShift |
                                    NSEventModifierFlagOption | NSEventModifierFlagControl;
@implementation QAWindows (Commands)
- (BOOL)key:(NSEvent *)e {
  if (self.dragging || self.panel.attachedSheet)
    return NO;
  QAResponse result =
      qa_palette_key(self.bindings, e, self.current.count, self.list.position, self.selected);
  switch (result.action) {
  case QA_COMMAND:
    [self command:result.command];
    break;
  case QA_QUIT:
    [self quit];
    break;
  case QA_PREFERENCES:
    [self preferences];
    break;
  case QA_AUDIT:
    [self.index signal:QA_FULL_AUDIT];
    break;
  case QA_CLOSE:
    [self dismiss];
    break;
  case QA_ADD_FOLDER:
    [self addFolder];
    break;
  case QA_MOVE:
    if (result.scroll >= 0)
      [self.list move:result.scroll];
    if (result.selected >= 0)
      [self select:result.selected];
    break;
  case QA_CONSUME:
    break;
  default:
    return NO;
  }
  return YES;
}
- (void)showActions:(NSButton *)b {
  [[self menuFor:self.chosen] popUpMenuPositioningItem:nil
                                            atLocation:NSMakePoint(0, b.flipped ? NSHeight(b.bounds) : 0)
                                                inView:b];
}
- (NSMenu *)menuFor:(Record *)r {
  NSMenu *m = [NSMenu new];
  m.autoenablesItems = NO;
  NSArray *images = @[
    @"eye", @"folder", @"rectangle.split.2x1", @"doc.on.doc", @"clipboard", @"square.and.arrow.down",
    @"minus.circle"
  ];
  void (^add)(NSInteger, BOOL) = ^(NSInteger cmd, BOOL enabled) {
    NSString *title = cmd == SaveCopy ? L("Save Copy…")
                      : cmd == Remove ? L("Remove from List")
                                      : qa_command_title(cmd);
    NSMenuItem *i = [m addItemWithTitle:title action:@selector(runItem:) keyEquivalent:@""];
    i.image = symbol(images[cmd]);
    i.target = self;
    i.tag = cmd;
    i.enabled = enabled;
    i.representedObject = r ? @[ self.session ?: @"", r ] : @[ self.session ?: @"" ];
    if (cmd == Paste)
      i.toolTip = L("Creates a temporary PNG kept for at least 24 hours.");
    if (cmd >= SaveCopy)
      return;
    QABinding b = qa_binding(self.bindings, cmd);
    if (b.enabled) {
      i.keyEquivalent = [NSString stringWithFormat:@"%c", b.shortcut.code];
      i.keyEquivalentModifierMask = b.shortcut.flags;
    }
  };
  if (self.current.count) {
    add(Preview, r != nil);
    add(Finder, r != nil);
    add(CopyPath, r != nil);
    if (r.temporary) {
      add(SaveCopy, YES);
      add(Remove, YES);
    } else if ((r && r.pick.conflict) || (!r && self.pair))
      add(Compare, YES);
    [m addItem:NSMenuItem.separatorItem];
  }
  add(Paste, YES);
  NSMenuItem *folder = [m addItemWithTitle:L("Add Folder…") action:@selector(addFolder) keyEquivalent:@"o"];
  folder.target = self;
  folder.image = symbol(@"folder.badge.plus");
  [m addItem:NSMenuItem.separatorItem];
  NSMenuItem *shortcuts = [m addItemWithTitle:L("Keyboard Shortcuts…")
                                       action:@selector(openShortcuts)
                                keyEquivalent:@""];
  shortcuts.target = self;
  shortcuts.image = symbol(@"keyboard");
  return m;
}
- (void)runItem:(NSMenuItem *)item {
  NSArray *binding = item.representedObject;
  if (![self.session isEqual:binding.firstObject] || self.dragging || self.panel.attachedSheet)
    return;
  if (item.tag != Paste) {
    if (binding.count == 1) {
      if (self.chosen)
        return;
    } else {
      NSUInteger i = [self.current indexOfObject:binding[1]];
      if (i == NSNotFound)
        return;
      [self select:i];
    }
  }
  [self command:item.tag];
}
- (void)perform:(NSInteger)cmd file:(Record *)r {
  if (cmd == Preview) {
    self.untouched = NO;
    [self previewFile:r beside:nil];
  } else if (cmd == Finder) {
    self.untouched = NO;
    self.previous = nil;
    [self reveal:r];
  } else if (cmd == CopyPath) {
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    BOOL copied = [pb setString:r.url.path forType:NSPasteboardTypeString];
    [self say:copied ? L("Path copied") : L("Could not copy path") tone:copied ? Success : Warning];
  }
}
- (void)peek {
  [self command:Preview];
}
- (void)command:(NSInteger)cmd {
  if (cmd == Paste) {
    [self importImage:NSPasteboard.generalPasteboard];
    return;
  }
  if (cmd == Compare) {
    [self compare];
    return;
  }
  if (cmd == Preview && (self.preview || self.comparison))
    return;
  Record *r = self.chosen;
  if (!r)
    return;
  if (cmd == Remove) {
    if (r.temporary && self.index.handle)
      qa_index_remove(self.index.handle, r.stamp.identity);
    return;
  }
  if (cmd == SaveCopy) {
    if (!r.temporary || ![self resolve:r retain:NO])
      return;
    NSSavePanel *p = NSSavePanel.savePanel;
    p.nameFieldStringValue = r.name;
    p.allowedContentTypes = @[ UTTypePNG ];
    [p beginSheetModalForWindow:self.panel
              completionHandler:^(NSModalResponse result) {
                if (result != NSModalResponseOK || !p.URL || ![self resolve:r retain:NO])
                  return;
                BOOL copied = [NSFileManager.defaultManager copyItemAtURL:r.url toURL:p.URL error:NULL];
                [self say:copied ? L("Copy saved") : L("Could not save. Try another name.")
                     tone:copied ? Success : Warning];
              }];
    return;
  }
  [self.action cancel];
  if ([self resolve:r retain:cmd != Preview]) {
    [self perform:cmd file:r];
    return;
  }
  if (r.temporary || ![r allowed:self.grants])
    return;
  NSString *token = self.session;
  NSInteger epoch = self.epoch;
  NSProgress *task = [NSProgress progressWithTotalUnitCount:1];
  self.action = task;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    Record *next = [r stable:task];
    if (!next)
      return;
    mainAsync(^{
      if (!task.cancelled && [token isEqual:self.session] && epoch == self.epoch && self.panel.visible &&
          !self.dragging && !self.preview && !self.comparison && !self.panel.attachedSheet &&
          !self.list.pressed && [self.chosen.key isEqual:r.key] && [self.chosen sameLocation:r] &&
          [self resolve:next retain:cmd != Preview])
        [self perform:cmd file:next];
    });
  });
}
- (void)importImage:(NSPasteboard *)board {
  NSString *type = [board availableTypeFromArray:@[
    NSPasteboardTypePNG, NSPasteboardTypeTIFF, @"public.jpeg", @"public.heic"
  ]];
  NSData *bytes = type ? [board dataForType:type] : nil;
  if (!bytes) {
    [self say:L("No image on the clipboard") tone:Warning];
    return;
  }
  NSString *token = self.session;
  NSInteger epoch = self.epoch;
  [self say:L("Creating temporary PNG…") tone:Info];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    uint8_t error = 0;
    NSString *name =
        CFBridgingRelease(qa_images_make(self.store, bytes, NSDate.date.timeIntervalSince1970, &error));
    Record *file = name ? qa_record([self.images URLByAppendingPathComponent:name], @"paste") : nil;
    mainAsync(^{
      if (![self.session isEqual:token] || self.epoch != epoch)
        return;
      QADiskStamp directory;
      if (file && self.index.handle && qa_disk_stamp(file.path.UTF8String, true, &directory))
        qa_index_paste(self.index.handle, file.path.UTF8String, directory.identity, file.name.UTF8String,
                       file.stamp, token.UTF8String);
      else
        [self say:error == 2 ? L("Image exceeds 40 MP or 64 MiB") : L("Could not read or save image")
             tone:Warning];
    });
  });
}
@end

@implementation QAWindows (Actions)
- (void)closePreview {
  [self.preview close];
}
- (void)previewFile:(Record *)r beside:(NSPanel *)picker {
  if (self.preview || self.comparison)
    return;
  NSRect area = ((picker ?: self.panel).screen ?: NSScreen.mainScreen).visibleFrame;
  NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable;
  if (picker)
    style |= NSWindowStyleMaskNonactivatingPanel;
  Palette *w = [[Palette alloc]
      initWithContentRect:NSMakeRect(0, 0, MIN(720, area.size.width - 80), MIN(780, area.size.height - 120))
                styleMask:style
                  backing:NSBackingStoreBuffered
                    defer:NO];
  if (picker)
    w.collectionBehavior =
        NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
  w.title = r.name;
  w.level = NSFloatingWindowLevel;
  w.delegate = self;
  w.releasedWhenClosed = NO;
  w.hidesOnDeactivate = NO;
  self.preview = w;
  self.beside = picker != nil;
  [self loadPreview:r];
  weakSelf;
  w.keys = ^BOOL(NSEvent *e) {
    NSUInteger flags = e.modifierFlags & modifiers;
    BOOL toggle = weak.beside ? (e.keyCode == 49 && !flags)
                              : qa_key_action(weak.bindings, qa_key_event(e)) == Preview;
    if (e.keyCode != 53 &&
        !(flags == NSEventModifierFlagCommand &&
          [e.charactersIgnoringModifiers.lowercaseString isEqual:@"w"]) &&
        !toggle)
      return NO;
    if (!e.isARepeat)
      [weak closePreview];
    return YES;
  };
  [w setFrameOrigin:NSMakePoint(NSMidX(area) - NSWidth(w.frame) / 2, NSMidY(area) - NSHeight(w.frame) / 2)];
#if !QA_PREVIEW
  [w makeKeyAndOrderFront:nil];
#endif
}
- (Record *)replacement {
  Record *r = self.previewing;
  if (!r || r.temporary || ![r allowed:self.grants])
    return nil;
  Record *next = r.reread;
  return [next.key isEqual:r.key] ? nil : next;
}
- (void)showUpdated {
  Record *next = self.replacement;
  if (next) {
    self.previewGeneration++;
    [self loadPreview:next];
  } else
    [self refreshPreview];
}
- (void)unavailable:(BOOL)changed {
  [self.previewItem close];
  self.previewItem = nil;
  NSView *body = self.preview.contentView;
  body.subviews = @[];
  NSImageView *image =
      [NSImageView imageViewWithImage:symbol(changed ? @"doc.badge.clock" : @"doc.questionmark")];
  image.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:32
                                                                              weight:NSFontWeightLight];
  image.contentTintColor = NSColor.secondaryLabelColor;
  NSStackView *box = [NSStackView stackViewWithViews:@[
    image, label(changed ? L("This file has changed.") : L("Preview unavailable"), 16, NSFontWeightSemibold,
                 NSColor.labelColor)
  ]];
  box.orientation = NSUserInterfaceLayoutOrientationVertical;
  box.alignment = NSLayoutAttributeCenterX;
  box.spacing = 14;
  if (changed)
    [box addArrangedSubview:[NSButton buttonWithTitle:L("Preview New Version")
                                               target:self
                                               action:@selector(showUpdated)]];
  box.translatesAutoresizingMaskIntoConstraints = NO;
  [body addSubview:box];
  [NSLayoutConstraint activateConstraints:@[
    [box.centerXAnchor constraintEqualToAnchor:body.centerXAnchor],
    [box.centerYAnchor constraintEqualToAnchor:body.centerYAnchor]
  ]];
}
- (void)loadPreview:(Record *)r {
  self.previewing = r;
  if (self.previewItem) {
    [self.previewItem refreshPreviewItem];
    return;
  }
  NSView *body = self.preview.contentView;
  body.subviews = @[];
  QLPreviewView *view = [[QLPreviewView alloc] initWithFrame:body.bounds style:QLPreviewViewStyleNormal];
  if (!view) {
    [self unavailable:NO];
    return;
  }
  view.shouldCloseWithWindow = NO;
  view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  [body addSubview:view];
  self.previewItem = view;
  view.previewItem = r.url;
}
- (void)refreshPreview {
  Record *r = self.previewing;
  if (!r)
    return;
  if (![r allowed:self.grants]) {
    [self unavailable:NO];
    return;
  }
  if (self.previewItem && r.valid)
    return;
  NSUInteger generation = ++self.previewGeneration;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC),
                 dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                   Record *next = [r stable:nil];
                   mainAsync(^{
                     if (generation != self.previewGeneration || !self.preview)
                       return;
                     if (next && [next allowed:self.grants] && next.valid) {
                       if (!self.previewItem || !qa_stamp_equal(next.stamp, r.stamp, true))
                         [self loadPreview:next];
                       else
                         self.previewing = next;
                     } else
                       [self unavailable:self.replacement != nil];
                   });
                 });
}
@end
