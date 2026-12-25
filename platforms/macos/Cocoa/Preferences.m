#import "Desktop.h"
#import <ApplicationServices/ApplicationServices.h>

NSString *scope(void) {
#if QA_PILOT
  return @"safariOnly";
#else
  return qa_scope(preferences());
#endif
}
void saveScope(NSString *s) {
  qa_save_scope(preferences(), s);
}
static NSURL *preset(NSInteger i) {
  return [NSFileManager.defaultManager URLsForDirectory:i == 0   ? NSDownloadsDirectory
                                                        : i == 1 ? NSDesktopDirectory
                                                                 : NSDocumentDirectory
                                              inDomains:NSUserDomainMask]
      .firstObject;
}
static NSArray *titles(void) {
  return @[ L("Downloads"), L("Desktop"), L("Documents") ];
}
static NSArray *symbols(void) {
  return @[ @"arrow.down.circle", @"menubar.dock.rectangle", @"doc.text" ];
}
static Palette *window(double width, double height) {
  Palette *w = [[Palette alloc] initWithContentRect:NSMakeRect(0, 0, width, height)
                                          styleMask:0
                                            backing:NSBackingStoreBuffered
                                              defer:YES];
  w.backgroundColor = NSColor.clearColor;
  w.colorSpace = NSColorSpace.sRGBColorSpace;
  w.opaque = NO;
  w.hasShadow = YES;
  w.hidesOnDeactivate = NO;
  w.releasedWhenClosed = NO;
  [w center];
  return w;
}
@interface FolderButton : NSButton
@end
@implementation FolderButton {
  BOOL _inside;
}
- (void)updateTrackingAreas {
  [super updateTrackingAreas];
  if (!self.trackingAreas.count)
    [self addTrackingArea:[[NSTrackingArea alloc]
                              initWithRect:NSZeroRect
                                   options:NSTrackingActiveInKeyWindow | NSTrackingMouseEnteredAndExited |
                                           NSTrackingInVisibleRect
                                     owner:self
                                  userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e {
  _inside = YES;
  self.needsDisplay = YES;
}
- (void)mouseExited:(NSEvent *)e {
  _inside = NO;
  self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)r {
  NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1)
                                                    xRadius:13
                                                    yRadius:13];
  NSColor *tint = NSColor.controlAccentColor;
  [[(_inside || self.highlighted ? tint : NSColor.labelColor) colorWithAlphaComponent:self.highlighted ? .18
                                                                                      : _inside ? .1
                                                                                                : .045]
      setFill];
  [p fill];
  if (_inside || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast) {
    [[tint colorWithAlphaComponent:.65] setStroke];
    [p stroke];
  }
  NSImage *image = [self.image
      imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ tint ]]];
  NSSize size = image.size;
  [image drawInRect:NSMakeRect(NSMidX(self.bounds) - size.width / 2, 26 - size.height / 2, size.width,
                               size.height)
            fromRect:NSZeroRect
           operation:NSCompositingOperationSourceOver
            fraction:1
      respectFlipped:YES
               hints:nil];
  NSDictionary *style =
      @{NSFontAttributeName : self.font, NSForegroundColorAttributeName : NSColor.labelColor};
  [self.title
         drawAtPoint:NSMakePoint(NSMidX(self.bounds) - [self.title sizeWithAttributes:style].width / 2, 49)
      withAttributes:style];
}
@end
@implementation QAWindows (Settings)
- (void)emptyState {
  if (self.preparing) {
    NSTextField *t = label(L("Finding files…"), 14, NSFontWeightMedium, NSColor.secondaryLabelColor);
    t.alignment = NSTextAlignmentCenter;
    place(self.glass, t, 20, 92, 370, 24);
    return;
  }
  BOOL first = !self.hasSources, paused = !first, shallow = NO;
  for (Grant *g in self.grants)
    if (g.enabled) {
      paused = NO;
      shallow |= !g.nested && !self.errors.count;
    }
  NSString *heading = first    ? L("Choose your folders")
                      : paused ? L("All folders are paused")
                               : L("No suggestions yet");
  NSString *detail = first               ? L("Then drag files into chats or websites.")
                     : paused            ? L("Resume a folder in Settings to see its files.")
                     : shallow           ? L("Check Subfolders in Settings to include nested files.")
                     : self.errors.count ? L("Check folder access")
                                         : L("New files will appear here automatically.");
  place(self.glass, label(heading, 19, NSFontWeightSemibold, NSColor.labelColor), 20, 59, 370, 28);
  place(self.glass, label(detail, 13, NSFontWeightRegular, NSColor.secondaryLabelColor), 20, 90, 370, 22);
  if (first)
    for (int i = 0; i < 3; i++) {
      FolderButton *b =
          [FolderButton buttonWithTitle:i == 2 ? L("Other Folder") : titles()[i]
                                 target:self
                                 action:i == 2 ? @selector(addFolder) : @selector(addPreset:)];
      b.tag = i;
      b.bordered = NO;
      b.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
      b.accessibilityLabel = b.title;
      b.image = [symbol(i == 2 ? @"folder.badge.plus" : symbols()[i])
          imageWithSymbolConfiguration:[NSImageSymbolConfiguration
                                           configurationWithPointSize:23
                                                               weight:NSFontWeightMedium]];
      b.imagePosition = NSImageAbove;
      b.toolTip = L("Choose a folder in the system dialog");
      place(self.glass, b, 18 + i * 126, 123, 121, 82);
    }
  NSButton *b = icon(first ? L("Set up automatic suggestions…") : L("Manage Folders…"),
                     first ? @"rectangle.on.rectangle" : @"folder", self, @selector(preferences));
  b.imagePosition = NSImageLeading;
  b.imageHugsTitle = YES;
  place(self.glass, b, first ? 16 : 15, first ? 214 : 124, first ? 378 : 178, first ? 30 : 32);
}
- (void)welcome {
  self.welcomePanel = window(448, 376);
  self.welcomePanel.title = @"QuickAttach";
  Surface *body = [Surface new];
  self.welcomePanel.contentView = body;
  [body colors];
  self.setup = qa_setup_new(body, self, (QASetupOptions){3, true, 4});
  weakSelf;
  self.welcomePanel.keys = ^BOOL(NSEvent *e) {
    BOOL cmd = e.modifierFlags & NSEventModifierFlagCommand;
    if (cmd && [e.charactersIgnoringModifiers isEqual:@"q"])
      [weak quit];
    else if (e.keyCode == 53 || (cmd && [e.charactersIgnoringModifiers isEqual:@"w"]))
      [weak closeSetup];
    else
      return NO;
    return YES;
  };
#if !QA_PREVIEW
  [self leaveSetup];
#endif
}
- (BOOL)leaveSetup {
  if (self.installing)
    return NO;
  if (!self.welcomePanel)
    return YES;
  if (self.ready) {
    [self closeSetup];
    return YES;
  }
  [NSApp activate];
  [self.welcomePanel makeKeyAndOrderFront:nil];
  return NO;
}
- (void)changed {
  if (self.setup && !self.settingUp)
    qa_setup_read(self.setup);
}
- (void)start {
  if (!self.setup || self.settingUp)
    return;
  QASetupOptions choice = qa_setup_read(self.setup);
  if (!choice.folders)
    return;
  self.settingUp = YES;
  qa_setup_wait(self.setup);
#if QA_PREVIEW
  NSArray<NSURL *> *fixtures = self.fixtures;
#endif
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableArray *grants = [NSMutableArray new], *ok = [NSMutableArray new],
                   *missing = [NSMutableArray new];
    for (int i = 0; i < 3; i++)
      if (choice.folders & (1 << i)) {
#if QA_PREVIEW
        NSURL *url = i < fixtures.count ? fixtures[i] : nil;
#else
 NSURL *url=preset(i);
#endif
        Grant *g = url ? qa_directory(url, choice.nested, YES) : nil;
        if (!g || [[grants valueForKey:@"key"] containsObject:g.key])
          [missing addObject:titles()[i]];
        else {
          [grants addObject:g];
          [ok addObject:titles()[i]];
        }
      }
    mainAsync(^{
      self.settingUp = NO;
      self.grants = grants;
      self.connected = [ok componentsJoinedByString:@" · "];
      self.skipped = [missing componentsJoinedByString:@" · "];
      if (qa_save_directories(preferences(), grants))
        saveScope(choice.scope == 4 ? @"allApps" : choice.scope == 3 ? @"browsers" : @"off");
      else
        [self say:L("Could not save your settings.") tone:Warning];
      [self configure:NO];
      self.accessChanged();
      self.ready = YES;
      [self drawWelcome];
      if (grants.count && choice.scope && !self.trusted)
        [self openAccessSettings];
    });
  });
}
- (void)drawWelcome {
  if (!self.ready)
    return;
  if (self.setup)
    qa_setup_release(self.setup);
  self.setup = NULL;
  qa_setup_result(self.welcomePanel.contentView, self, self.connected, self.skipped,
                  ![scope() isEqual:@"off"], self.trusted, self.conflict);
}
- (void)closeSetup {
  if (self.settingUp || !self.welcomePanel)
    return;
  if (!self.ready) {
    self.grants = [NSMutableArray new];
    qa_save_directories(preferences(), self.grants);
    saveScope(@"off");
    [self configure:NO];
    self.accessChanged();
  }
  [self.welcomePanel close];
  self.welcomePanel = nil;
  self.ready = NO;
  if (self.setup)
    qa_setup_release(self.setup);
  self.setup = NULL;
}
- (void)manual {
  [self closeSetup];
  [self preferences];
}
- (void)openPrivacy {
  [self openAccessSettings];
}
- (void)files {
  [self showFiles];
}
- (void)close {
  [self closeSetup];
}
- (void)openShortcuts {
  self.shortcuts = YES;
  [self preferences];
}
- (void)closePreferences {
  if (!self.settings.attachedSheet)
    [self.settings close];
}
- (void)preferences {
  if (!self.leaveSetup || self.dragging || self.panel.attachedSheet || self.settings.attachedSheet)
    return;
  qa_suggestions_hide(false);
  if (self.panel.visible) {
    self.previous = nil;
    [self dismiss];
  }
  [self drawSettings];
  [NSApp activate];
  [self.settings makeKeyAndOrderFront:nil];
}
- (void)drawSettings {
  if (!self.settings) {
    self.settings = window(564, 570);
    self.settings.title = L("QuickAttach Settings");
    self.settings.delegate = self;
    weakSelf;
    self.settings.keys = ^BOOL(NSEvent *e) {
      if ([weak capture:e])
        return YES;
      BOOL cmd = e.modifierFlags & NSEventModifierFlagCommand;
      if (cmd && [e.charactersIgnoringModifiers isEqual:@"q"])
        [weak quit];
      else if (!weak.settings.attachedSheet &&
               (e.keyCode == 53 || (cmd && [e.charactersIgnoringModifiers isEqual:@"w"])))
        [weak closePreferences];
      else
        return NO;
      return YES;
    };
  }
  QASettings info = {[preferences() integerForKey:@"hot"],
                     self.recording,
                     self.shortcuts,
                     self.conflict,
                     [preferences() boolForKey:@"compare"],
                     self.updates.enabled,
                     self.updates.automatic,
                     QA_PILOT,
                     self.access};
  NSMutableArray *paths = [NSMutableArray new];
  NSMutableData *data = [NSMutableData dataWithLength:sizeof(QAFolderState) * MAX(1, self.grants.count)];
  QAFolderState *flags = data.mutableBytes;
  if (!self.shortcuts)
    for (Grant *g in self.grants) {
      flags[paths.count] = (QAFolderState){g.enabled, g.nested, [self.errors containsObject:g.identifier]};
      [paths addObject:g.path ?: @""];
    }
  qa_settings_show(self.settings, self, info, scope(), self.bindings, self.notice, paths, flags);
}
- (void)changePage:(NSSegmentedControl *)control {
  self.shortcuts = control.selectedSegment == 1;
  self.recording = -1;
  self.notice = nil;
  [self drawSettings];
}
- (void)folderOptions:(NSButton *)b {
  NSMenu *m = [NSMenu new];
  for (int i = 0; i < 3; i++) {
    NSMenuItem *item = [m addItemWithTitle:[titles()[i] stringByAppendingString:@"…"]
                                    action:@selector(addPreset:)
                             keyEquivalent:@""];
    item.tag = i;
    item.image = symbol(symbols()[i]);
    item.target = self;
  }
  [m addItem:NSMenuItem.separatorItem];
  [m addItemWithTitle:[L("Other Folder") stringByAppendingString:@"…"]
               action:@selector(addFolder)
        keyEquivalent:@""]
      .target = self;
  [m popUpMenuPositioningItem:nil atLocation:NSZeroPoint inView:b];
}
- (void)settingsOptions:(NSButton *)b {
  NSMenu *m = [NSMenu new];
  SEL actions[] = {@selector(clear), @selector(resetAll), @selector(quit)};
  NSArray *names = @[ L("Clear History…"), L("Reset App…"), L("Quit QuickAttach") ];
  for (int i = 0; i < 3; i++)
    [m addItemWithTitle:names[i] action:actions[i] keyEquivalent:@""].target = self;
  [m popUpMenuPositioningItem:nil atLocation:NSZeroPoint inView:b];
}
- (void)changeScope:(NSPopUpButton *)sender {
  NSString *selection = sender.selectedItem.representedObject;
  if (!selection || [scope() isEqual:selection])
    return;
  BOOL wasOff = [scope() isEqual:@"off"];
  qa_suggestions_hide(false);
  saveScope(selection);
  self.accessChanged();
  if (wasOff)
    [self openAccessSettings];
  [self drawSettings];
}
- (void)openAccessSettings {
#ifndef QA_LAB
  self.accessChanged();
  if (self.access != 1 && self.access != 2)
    return;
  if (self.panel.visible) {
    self.previous = nil;
    [self dismiss];
  }
  NSURL *url = [NSURL
      URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
  if ([NSWorkspace.sharedWorkspace openURL:url])
    [self.guide start:self];
  else {
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)
                                      @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES});
    self.accessChanged();
  }
#endif
}
- (void)toggleCompare:(NSButton *)b {
  [preferences() setBool:b.state == NSControlStateValueOn forKey:@"compare"];
}
- (void)apply {
  qa_save_directories(preferences(), self.grants);
  [self configure:NO];
  if (self.settings.visible)
    [self drawSettings];
}
- (void)addFolder {
  [self choose:nil preset:nil];
}
- (void)addPreset:(NSButton *)b {
  NSURL *url = preset(b.tag);
  if (url)
    [self choose:nil preset:url];
}
- (void)renew:(NSButton *)b {
  if (b.tag >= 0 && b.tag < self.grants.count)
    [self choose:self.grants[b.tag] preset:nil];
}
- (void)toggleSubfolders:(NSButton *)b {
  if (b.tag < 0 || b.tag >= self.grants.count)
    return;
  self.grants[b.tag].nested = b.state == NSControlStateValueOn;
  [self apply];
}
- (void)pause:(NSButton *)b {
  if (b.tag < 0 || b.tag >= self.grants.count)
    return;
  self.grants[b.tag].enabled = !self.grants[b.tag].enabled;
  [self apply];
}
- (void)remove:(NSButton *)b {
  if (b.tag < 0 || b.tag >= self.grants.count)
    return;
  [self.grants removeObjectAtIndex:b.tag];
  [self apply];
}
- (void)choose:(Grant *)renew preset:(NSURL *)url {
#if QA_PILOT
  NSAlert *note = [NSAlert new];
  note.messageText = L("Pilot only uses the sample folder. Use QuickAttach to add personal folders.");
  [note runModal];
#else
  NSOpenPanel *p = NSOpenPanel.openPanel;
  p.canChooseFiles = NO;
  p.canChooseDirectories = YES;
  p.allowsMultipleSelection = !renew && !url;
  if (url)
    p.directoryURL = url;
  p.prompt = L("Add Folder");
  p.message = L("Choose a folder for suggestions.");
  NSButton *nested = [NSButton checkboxWithTitle:L("Include subfolders") target:nil action:NULL];
  nested.state = !renew || renew.nested;
  [nested sizeToFit];
  p.accessoryView = nested;
  p.accessoryViewDisclosed = YES;
  NSWindow *parent = self.settings.visible ? self.settings : self.panel;
  [p beginSheetModalForWindow:parent
            completionHandler:^(NSModalResponse result) {
              if (result != NSModalResponseOK)
                return;
              BOOL failed = NO;
              for (NSURL *entry in p.URLs) {
                Grant *g = qa_directory(entry, nested.state == NSControlStateValueOn, NO);
                if (!g) {
                  failed = YES;
                  continue;
                }
                BOOL duplicate = NO;
                for (Grant *old in self.grants)
                  if (old != renew && [old.key isEqual:g.key])
                    duplicate = YES;
                if (duplicate) {
                  failed = YES;
                  continue;
                }
                if (renew) {
                  NSUInteger i = [self.grants indexOfObjectIdenticalTo:renew];
                  if (i != NSNotFound)
                    self.grants[i] = g;
                } else
                  [self.grants addObject:g];
              }
              [self apply];
              if (failed) {
                NSAlert *alert = [NSAlert new];
                alert.messageText = L("Some folders are already added or unavailable.");
                [alert beginSheetModalForWindow:parent completionHandler:nil];
              }
            }];
#endif
}
- (void)clear {
  [self wipe:NO];
}
- (void)resetAll {
  [self wipe:YES];
}
- (void)wipe:(BOOL)reset {
  NSAlert *a = [NSAlert new];
  a.messageText = reset ? L("Reset QuickAttach?") : L("Clear suggestion history?");
  a.informativeText =
      [(reset ? L("This removes folder access bookmarks and resets your settings. ")
              : L("QuickAttach will scan your folders again next time you open the panel. "))
          stringByAppendingString:L("Original files stay in place. Temporary images are kept for at least "
                                    "24 hours so other apps can read them.")];
  [a addButtonWithTitle:L("Cancel")];
  [a addButtonWithTitle:reset ? L("Reset") : L("Clear")];
  [a beginSheetModalForWindow:self.settings
            completionHandler:^(NSModalResponse response) {
              if (response != NSAlertSecondButtonReturn)
                return;
              if (reset) {
                self.grants = [NSMutableArray new];
                for (NSString *key in @[
                       @"sources", @"hot", @"compare", @"welcomed", @"suggestionScope", @"safariAssist",
                       @"chromeAssist", @"hadBrowserAccess"
                     ])
                  [preferences() removeObjectForKey:key];
                qa_bindings_reset(self.bindings);
                [self.updates reset];
                self.accessChanged();
                [self register];
              }
              [self configure:YES];
              [self maintenance];
              [self drawSettings];
            }];
}
- (void)changeHotKey:(NSPopUpButton *)popup {
  self.recording = -1;
  NSInteger index = popup.indexOfSelectedItem;
  uint8_t code = qa_hot_key(index);
  if (code && qa_key_action(self.bindings, (QAKey){NSEventModifierFlagOption | NSEventModifierFlagShift,
                                                   tolower(code)}) >= 0)
    self.notice = L("Shortcut in use. Choose another.");
  else {
    self.notice = nil;
    [preferences() setInteger:index forKey:@"hot"];
    [self register];
  }
  [self drawSettings];
}
- (void)toggleShortcut:(NSButton *)b {
  QABinding key = qa_binding(self.bindings, b.tag);
  key.enabled = b.state == NSControlStateValueOn;
  [self invalidate];
  BOOL ok = qa_key_assign(self.bindings, b.tag, key);
  self.recording = ok ? -1 : b.tag;
  self.notice = ok ? nil : L("Shortcut in use. Choose another.");
  [self drawSettings];
}
- (void)recordShortcut:(NSButton *)b {
  self.recording = self.recording == b.tag ? -1 : b.tag;
  self.notice = nil;
  [self drawSettings];
}
- (BOOL)capture:(NSEvent *)e {
  if (!self.shortcuts || self.recording < 0 || self.settings.attachedSheet)
    return NO;
  if (e.isARepeat)
    return YES;
  self.notice = nil;
  QAKey key = qa_key_event(e);
  if (e.keyCode == 53)
    self.recording = -1;
  else if (!key.code)
    self.notice = L("Press a letter, Space or Return. Esc cancels.");
  else {
    [self invalidate];
    if (qa_key_assign(self.bindings, self.recording, (QABinding){key, true}))
      self.recording = -1;
    else
      self.notice = L("Shortcut in use. Choose another.");
  }
  [self drawSettings];
  return YES;
}
- (void)resetShortcuts {
  qa_bindings_reset(self.bindings);
  self.recording = -1;
  self.notice = nil;
  [self invalidate];
  [self drawSettings];
}
@end
