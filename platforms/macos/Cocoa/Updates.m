#import "Desktop.h"
#import "Transfer.h"

static NSString *const repo = @"https://github.com/wengshihao/QuickAttach/releases";
static NSString *const automatic = @"automaticallyCheckUpdates", *const last = @"lastUpdateCheck",
                       *const skip = @"skippedUpdateBuild", *const later = @"remindUpdateBuild",
                       *const until = @"remindUpdateAfter";

@interface Offer : NSObject
@property(nonatomic) QAOffer *signedOffer;
@property(nonatomic) NSString *version, *notes;
@property(nonatomic) NSURL *archive;
@property(nonatomic) NSInteger build, size;
@end
@implementation Offer
- (void)dealloc {
  if (_signedOffer)
    qa_release_drop(_signedOffer);
}
+ (instancetype)read:(NSURL *)url key:(NSData *)key {
  NSData *bytes = [NSData dataWithContentsOfURL:url];
  if (!bytes.length || bytes.length > 16384 || key.length != 65)
    return nil;
  QAOffer *parsed = qa_release_verify(bytes.bytes, bytes.length, key.bytes, key.length);
  if (!parsed)
    return nil;
  Offer *r = [Offer new];
  r.signedOffer = parsed;
  QAOfferDetail info = qa_release_info(parsed);
  r.version = @(info.version);
  r.build = info.build;
  r.size = info.size;
  r.archive = [NSURL URLWithString:@(info.url)];
  const char *text = [NSBundle.mainBundle.preferredLocalizations.firstObject hasPrefix:@"zh"]
                         ? info.chinese
                         : info.english;
  if (text)
    r.notes = @(text);
  return r;
}
@end
@implementation Updates {
  NSData *_key;
  NSString *_version;
  NSInteger _build;
  NSURL *_app;
  QAInstalled _initial;
  NSTimer *_timer, *_reminder;
  NSUInteger _generation, _failures;
  BOOL _manual;
  Transfer *_request;
  Offer *_offer, *_pending;
  Palette *_window;
  NSProgressIndicator *_meter;
  NSTextField *_percent;
}
- (instancetype)init {
  if (!(self = [super init]))
    return nil;
  NSBundle *bundle = NSBundle.mainBundle;
  _app = bundle.bundleURL;
  _version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
  _build = [[bundle objectForInfoDictionaryKey:@"CFBundleVersion"] integerValue];
  _key = [[NSData alloc]
      initWithBase64EncodedString:[bundle objectForInfoDictionaryKey:@"QAUpdatePublicKey"] ?: @""
                          options:0];
  qa_installed(_app.path.UTF8String, false, &_initial);
  return self;
}
- (BOOL)enabled {
#if QA_PREVIEW
  return YES;
#elif defined(QA_LAB)
  return NO;
#else
  return [NSBundle.mainBundle.bundleIdentifier isEqual:@"app.quickattach.local"] && _key.length == 65 &&
         _build > 0;
#endif
}
- (BOOL)automatic {
  return ![preferences() objectForKey:automatic] || [preferences() boolForKey:automatic];
}
- (void)clearPending {
  [_reminder invalidate];
  _reminder = nil;
  _pending = nil;
}
- (void)reset {
  for (NSString *k in @[ automatic, last, skip, later, until ])
    [preferences() removeObjectForKey:k];
  _failures = 0;
  [self clearPending];
  _availableVersion = nil;
  [self cancel];
  [self schedule];
}
- (void)toggle:(BOOL)on {
  [preferences() setBool:on forKey:automatic];
  if (!on) {
    [self clearPending];
    _availableVersion = nil;
    if (!_manual)
      [self cancel];
  }
  [self schedule];
}
- (void)afterWake {
  if (self.enabled && self.automatic && !_window && !_request) {
    if (_pending)
      [self present];
    else
      [self schedule];
  }
}
- (void)schedule {
  NSDate *date = [preferences() objectForKey:last];
  [self later:qa_update_delay([date isKindOfClass:NSDate.class] ? -date.timeIntervalSinceNow : -1, 0)];
}
- (void)later:(double)delay {
  [_timer invalidate];
  _timer = nil;
#ifndef QA_LAB
  if (!self.enabled || !self.automatic)
    return;
  weakSelf;
  _timer = [NSTimer scheduledTimerWithTimeInterval:delay
                                           repeats:NO
                                             block:^(NSTimer *t) {
                                               [weak check:NO];
                                             }];
  _timer.tolerance = MIN(30, delay * .1);
#endif
}
- (void)cancel {
  if (_installing)
    return;
  ++_generation;
  [_request cancel];
  _request = nil;
  [_window close];
  _window = nil;
  _manual = NO;
  _offer = nil;
  if (!_timer.valid)
    [self schedule];
}
- (void)dismiss {
  if (_offer && !_request) {
    [preferences() setInteger:_offer.build forKey:later];
    [preferences() setObject:[NSDate dateWithTimeIntervalSinceNow:qa_update_reminder()] forKey:until];
  }
  [self cancel];
}
- (void)ignore {
  if (!_offer)
    return;
  [preferences() setInteger:_offer.build forKey:skip];
  _availableVersion = nil;
  [self cancel];
}
- (void)releases {
  [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:repo]];
  [self cancel];
}
- (void)check {
  [self check:YES];
}
- (void)check:(BOOL)manual {
#ifndef QA_LAB
  if (!self.enabled || !_owner || (!manual && !self.automatic))
    return;
  if (manual && _window) {
    [NSApp activate];
    [_window makeKeyAndOrderFront:nil];
    return;
  }
  if (!manual && (_request || _window)) {
    [self later:300];
    return;
  }
  _manual = manual;
  if (manual) {
    [self clearPending];
    [self show:L("Checking for updates…")
          detail:L("Looking for a new QuickAttach release on GitHub.")
          symbol:nil
         version:nil
          action:nil
          cancel:L("Cancel")
        progress:NO
          active:YES];
  }
  if (_request)
    return;
  NSUInteger token = ++_generation;
  Transfer *task = [Transfer new];
  task.limit = 16384;
  task.completion = ^(NSURL *file, NSInteger error) {
    Offer *r = file ? [Offer read:file key:self->_key] : nil;
    mainAsync(^{
      if (token != self->_generation)
        return;
      self->_request = nil;
      [self checked:r error:error];
    });
  };
  _request = task;
  [task
      fetch:[NSURL
                URLWithString:[repo stringByAppendingString:@"/latest/download/QuickAttach-update.json"]]];
#endif
}
- (void)checked:(Offer *)r error:(NSInteger)error {
  if (!r) {
    if (_manual)
      [self failure:error ?: Unverified];
    [self later:qa_update_delay(-1, (uint32_t)++_failures)];
    return;
  }
  _failures = 0;
  [self clearPending];
  _availableVersion = nil;
  [preferences() setObject:NSDate.date forKey:last];
  [self schedule];
  NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
  int newer = qa_release_newer(r.signedOffer, _version.UTF8String, _build, (uint32_t)os.majorVersion,
                               (uint32_t)os.minorVersion, (uint32_t)os.patchVersion);
  if (newer < 0) {
    if (_manual)
      [self failure:Incompatible];
    return;
  }
  if (!newer) {
    if (_manual)
      [self show:L("You’re up to date")
            detail:F("QuickAttach %@ is the latest version.", _version)
            symbol:@"checkmark.circle"
           version:nil
            action:nil
            cancel:L("Done")
          progress:NO
            active:NO];
    return;
  }
  NSDate *date = [preferences() objectForKey:until];
  QAUpdateAdvice advice = qa_update_offer(
      r.build, [preferences() integerForKey:skip], [preferences() integerForKey:later],
      [date isKindOfClass:NSDate.class] ? date.timeIntervalSinceNow : -1, self.automatic, _manual);
  if (advice.badge)
    _availableVersion = r.version;
  if (advice.immediate)
    [self offer:r];
  else if (advice.when_idle) {
    _pending = r;
    [self present];
  }
}
- (void)present {
  if (!self.automatic || !_pending)
    return;
  if (!_owner.canInterrupt || _window || _request) {
    [_reminder invalidate];
    weakSelf;
    _reminder = [NSTimer scheduledTimerWithTimeInterval:15
                                                repeats:NO
                                                  block:^(NSTimer *t) {
                                                    [weak present];
                                                  }];
    return;
  }
  Offer *r = _pending;
  [self clearPending];
  [self offer:r];
}
- (void)offer:(Offer *)r {
  _offer = r;
  NSString *size = [NSByteCountFormatter stringFromByteCount:r.size
                                                  countStyle:NSByteCountFormatterCountStyleFile];
  [self show:F("QuickAttach %@ is available", r.version)
        detail:r.notes ?: L("QuickAttach will restart. macOS may ask you to grant access again.")
        symbol:nil
       version:F("Version %@ → %@ · %@", _version, r.version, size)
        action:L("Update & Restart")
        cancel:L("Later")
      progress:NO
        active:NO];
}
- (void)download {
#ifndef QA_LAB
  Offer *r = _offer;
  if (!r || !r.signedOffer || _request || _installing)
    return;
  if (!_owner.canInterrupt) {
    [self failure:Busy];
    return;
  }
  QAInstalled original;
  if (!qa_installed(_app.path.UTF8String, true, &original) || original.device != _initial.device ||
      original.inode != _initial.inode) {
    [self failure:Location];
    return;
  }
  _manual = YES;
  [self show:F("Downloading QuickAttach %@…", r.version)
        detail:L("QuickAttach will restart once the download is verified.")
        symbol:nil
       version:nil
        action:nil
        cancel:L("Cancel")
      progress:YES
        active:YES];
  NSUInteger token = ++_generation;
  Transfer *task = [Transfer new];
  task.limit = r.size;
  task.progress = ^(NSInteger pct) {
    mainAsync(^{
      if (token == self->_generation)
        [self advance:pct];
    });
  };
  task.completion = ^(NSURL *archive, NSInteger error) {
    QAInstallation *stage = NULL;
    NSString *pin = [NSBundle.mainBundle objectForInfoDictionaryKey:@"QACodeSigningCertificateSHA256"];
    if (archive)
      error = qa_install_prepare(r.signedOffer, self->_app.path.UTF8String, original, pin.UTF8String,
                                 archive.path.UTF8String, &stage);
    mainAsync(^{
      if (token != self->_generation) {
        if (stage)
          qa_install_drop(stage);
        return;
      }
      self->_request = nil;
      if (!stage) {
        [self failure:error ?: Installation];
        return;
      }
      [self install:stage];
    });
  };
  _request = task;
  [task fetch:r.archive];
#endif
}
- (void)install:(QAInstallation *)stage {
  if (!_owner.canInterrupt) {
    qa_install_drop(stage);
    [self failure:Busy];
    return;
  }
  _installing = YES;
  [self show:L("Restarting QuickAttach…")
        detail:L("The download has been verified.")
        symbol:@"checkmark.shield"
       version:nil
        action:nil
        cancel:nil
      progress:YES
        active:NO];
  [self advance:100];
  if (!qa_install_swap(stage)) {
    qa_install_drop(stage);
    _installing = NO;
    [self failure:Location];
    return;
  }
  _owner.hot(-1);
  relaunch(_app, stage, _owner.trusted, ^(BOOL ok) {
    self.installing = NO;
    if (ok)
      [self.owner quit];
    else {
      [self.owner register];
      [self failure:Installation];
    }
  });
}
- (void)failure:(NSInteger)error {
  BOOL checking = !_offer;
  _offer = nil;
  NSArray *reasons = @[
    L("Finish choosing or dragging files, then try again."),
    L("This update could not be verified. Nothing was installed."),
    L("Move QuickAttach to a writable Applications folder, then try again."),
    L("QuickAttach could not finish updating. Check the installed app before retrying."),
    L("Couldn’t fetch the update from GitHub. Please try again later."),
    checking ? L("The latest release has no signed in-app update.")
             : L("This download is no longer available."),
    L("This update requires a newer version of macOS.")
  ];
  [self show:L("Update unavailable")
        detail:reasons[error]
        symbol:@"exclamationmark.triangle"
       version:nil
        action:error != Busy && error != Unverified ? L("View Releases") : nil
        cancel:L("Close")
      progress:NO
        active:NO];
}
- (void)show:(NSString *)title
      detail:(NSString *)text
      symbol:(NSString *)glyph
     version:(NSString *)version
      action:(NSString *)action
      cancel:(NSString *)cancel
    progress:(BOOL)progress
      active:(BOOL)active {
  if (!_window) {
    _window = [[Palette alloc] initWithContentRect:NSMakeRect(0, 0, 414, 220)
                                         styleMask:0
                                           backing:NSBackingStoreBuffered
                                             defer:YES];
    _window.title = L("QuickAttach Update");
    _window.colorSpace = NSColorSpace.sRGBColorSpace;
    _window.backgroundColor = NSColor.clearColor;
    _window.opaque = NO;
    _window.hasShadow = YES;
    _window.releasedWhenClosed = NO;
    _window.hidesOnDeactivate = NO;
    [_window center];
    weakSelf;
    _window.keys = ^BOOL(NSEvent *e) {
      if (e.keyCode != 53 && (!(e.modifierFlags & NSEventModifierFlagCommand) ||
                              ![e.charactersIgnoringModifiers isEqual:@"w"]))
        return NO;
      if (!weak.installing)
        [weak dismiss];
      return YES;
    };
  }
  Surface *v = [Surface new];
  _window.contentView = v;
  [v colors];
  NSImageView *image = [NSImageView imageViewWithImage:symbol(glyph ?: @"arrow.down.circle")];
  image.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:21
                                                                              weight:NSFontWeightMedium];
  image.contentTintColor =
      [glyph isEqual:@"exclamationmark.triangle"] ? NSColor.systemOrangeColor : NSColor.systemTealColor;
  place(v, image, 22, 22, 30, 30);
  place(v, label(title, 17, NSFontWeightSemibold, NSColor.labelColor), 61, 26, 332, 22);
  NSTextField *detail =
      label(text, 13, NSFontWeightRegular, version ? NSColor.labelColor : NSColor.secondaryLabelColor);
  detail.maximumNumberOfLines = 3;
  detail.lineBreakMode = NSLineBreakByWordWrapping;
  place(v, detail, 24, 66, 366, 56);
  if (version) {
    place(v, label(version, 12, NSFontWeightRegular, NSColor.secondaryLabelColor), 24, 124, 366, 19);
    NSButton *ignore = [NSButton buttonWithTitle:L("Skip Version") target:self action:@selector(ignore)];
    ignore.bordered = NO;
    ignore.contentTintColor = NSColor.secondaryLabelColor;
    ignore.font = [NSFont systemFontOfSize:12];
    place(v, ignore, 20, 163, 98, 30);
  }
  double edge = 388;
  for (int i = 0; i < 2; i++) {
    NSString *s = i ? cancel : action;
    if (!s)
      continue;
    NSButton *b = [NSButton buttonWithTitle:s
                                     target:self
                                     action:i         ? @selector(dismiss)
                                            : version ? @selector(download)
                                                      : @selector(releases)];
    b.bezelStyle = NSBezelStyleRounded;
    b.controlSize = NSControlSizeLarge;
    if (!i)
      b.bezelColor = NSColor.controlAccentColor;
    [b sizeToFit];
    double width = MAX(86, NSWidth(b.frame) + 8);
    place(v, b, edge - width, 158, width, 40);
    edge -= width + 8;
  }
  if (progress) {
    _meter = [NSProgressIndicator new];
    _meter.style = NSProgressIndicatorStyleBar;
    _meter.maxValue = 100;
    _meter.indeterminate = NO;
    place(v, _meter, 26, 125, 310, 16);
    _percent = label(@"0%", 12, NSFontWeightMedium, NSColor.secondaryLabelColor);
    _percent.alignment = NSTextAlignmentRight;
    _percent.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    place(v, _percent, 339, 125, 51, 16);
  }
#if !QA_PREVIEW
  if (active) {
    [NSApp activate];
    [_window makeKeyAndOrderFront:nil];
  } else
    [_window orderFrontRegardless];
#endif
}
- (void)advance:(NSInteger)pct {
  _meter.doubleValue = pct;
  _percent.stringValue = [NSString stringWithFormat:@"%ld%%", (long)pct];
}
@end
