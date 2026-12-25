#pragma once
#ifndef QA_PILOT
#define QA_PILOT 0
#endif
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Bindings.h"

#define L(s) [NSBundle.mainBundle localizedStringForKey:@s value:@s table:nil]
#define F(s, ...) [NSString localizedStringWithFormat:L(s), __VA_ARGS__]
#define mainAsync(block) dispatch_async(dispatch_get_main_queue(), (block))
#define weakSelf __weak typeof(self) weak = self
#define strongSelf                                                                                         \
  __strong typeof(weak) self = weak;                                                                       \
  if (!self)                                                                                               \
  return
static inline double uptime(void) {
  return NSProcessInfo.processInfo.systemUptime;
}
static inline NSRect rect(QARect r) {
  return NSMakeRect(r.x, r.y, r.width, r.height);
}
static inline QARect coords(NSRect r) {
  return (QARect){r.origin.x, r.origin.y, r.size.width, r.size.height};
}
static inline NSString *uuid(void) {
  return NSUUID.UUID.UUIDString;
}
static inline NSImage *symbol(NSString *s) {
  return [NSImage imageWithSystemSymbolName:s accessibilityDescription:nil];
}
static inline void place(NSView *parent, NSView *v, double x, double y, double w, double h) {
  v.frame = NSMakeRect(x, y, w, h);
  [parent addSubview:v];
}
static inline void centerLine(NSTextField *t, double x, double y, double width) {
  double h = [t.cell cellSizeForBounds:NSMakeRect(0, 0, width, 60)].height;
  t.frame = NSMakeRect(x, y - h / 2, width, h);
}
NSTextField *label(NSString *, double, NSFontWeight, NSColor *);
NSButton *icon(NSString *, NSString *, id, SEL);
void announce(NSWindow *, NSString *);

NSUserDefaults *preferences(void);
NSString *scope(void);
void saveScope(NSString *);

@interface Palette : NSPanel
@property(nonatomic, copy) BOOL (^keys)(NSEvent *);
@end
@interface Surface : NSView
@property(nonatomic) BOOL attached;
@property(nonatomic, copy) dispatch_block_t leave;
- (void)colors;
@end
@class QAWindows, QASuggestions;
@interface Grant : NSObject
@property(nonatomic, readonly) NSString *identifier, *key;
@property(nonatomic, readonly) NSData *bookmark;
@property(nonatomic) BOOL enabled, nested;
- (NSString *)path;
@end
Grant *qa_directory(NSURL *, _Bool, _Bool) __attribute__((ns_returns_retained));
NSMutableArray<Grant *> *qa_directories(NSUserDefaults *) __attribute__((ns_returns_retained));
_Bool qa_save_directories(NSUserDefaults *, NSArray<Grant *> *);
@interface Record : NSObject
@property(nonatomic, readonly) const QASource *folder;
@property(nonatomic, readonly) NSString *root, *path, *name, *key;
@property(nonatomic, readonly) NSURL *url;
@property(nonatomic, readonly) QADiskStamp stamp;
@property(nonatomic, readonly) QAPick pick;
@property(nonatomic, readonly) BOOL temporary;

- (Record *)reread;
- (BOOL)valid;
- (BOOL)allowed:(NSArray<Grant *> *)grants;
- (BOOL)sameLocation:(Record *)other;
- (BOOL)samePresentation:(Record *)other;
- (Record *)stable:(NSProgress *)progress;
@end
Record *qa_record(NSURL *, NSString *) __attribute__((ns_returns_retained));
typedef NSArray<Record *> *Records;
@interface Subscription : NSObject
@property(nonatomic) QAIndex *handle;
@property(nonatomic) NSString *session;
@property(nonatomic) BOOL visible;
- (void)connect:(QAWindows *)app clear:(BOOL)clear;
- (void)signal:(uint8_t)mode;
@end

typedef NS_ENUM(uint8_t, RowInput) { Start, Released, Peek, Reveal, Copied, Cancelled };
typedef uint8_t (^Interaction)(NSButton *, uint8_t);
typedef NSMenu * (^Context)(void);
typedef NSDictionary<NSString *, NSString *> *Labels;
Labels qa_folder_labels(Records, Labels) __attribute__((ns_returns_retained));
NSButton *fileButton(Record *, Labels, NSInteger, BOOL, id, SEL, Interaction, Context);
@interface FileList : NSScrollView
@property(nonatomic, readonly) NSArray<NSButton *> *buttons;
- (NSButton *)buttonAt:(NSInteger)index;
@property(nonatomic, readonly) NSTextField *counter;
@property(nonatomic) BOOL showsRange;
@property(nonatomic, readonly) double position, rowWidth;
@property(nonatomic, readonly) BOOL start, end, scrollable, interacting, pressed;
@property(nonatomic, copy) dispatch_block_t onScroll;
#if QA_PREVIEW
@property(nonatomic) NSValue *testPointer;
#endif
- (void)arrange:(NSRect)frame count:(NSUInteger)count horizontal:(BOOL)horizontal attached:(BOOL)attached;
- (void)bind:(double)position
       reuse:(NSInteger (^)(NSUInteger))reuse
    selected:(NSInteger)selected
       build:(NSButton * (^)(NSInteger))build;
- (void)move:(double)position;
- (void)reveal:(NSUInteger)i;
- (double)restore:(Records)old to:(Records)incoming;
- (Records)follow:(Records)old incoming:(Records)incoming;
@end

FileList *qa_list_new(void) __attribute__((ns_returns_retained));
@interface QASuggestions : NSObject
@property(nonatomic, weak) QAWindows *owner;
@property(nonatomic) Palette *panel;
@property(nonatomic) FileList *list;
@property(nonatomic) Records rows;
@property(nonatomic) Record *requested;
- (void)discardWindow;
- (void)renderSuggestion:(const QADisplay *)value phase:(NSInteger)phase;
- (void)selectionResult:(const QAResolution *)value;
@end

@interface Guide : NSObject
@property(nonatomic) NSPanel *panel;
- (void)stop;
- (void)start:(QAWindows *)app;
@end
@interface Updates : NSObject
@property(nonatomic, weak) QAWindows *owner;
@property(nonatomic, readonly) BOOL enabled, automatic;
@property(nonatomic) BOOL installing;
@property(nonatomic, readonly) NSString *availableVersion;
- (void)schedule;
- (void)afterWake;
- (void)check;
- (void)toggle:(BOOL)on;
- (void)reset;
@end
typedef NS_ENUM(NSInteger, Tone) { Info, Success, Warning };
@interface QAWindows : NSObject <NSWindowDelegate>
@property(nonatomic, copy) BOOL (^hot)(NSInteger);
@property(nonatomic, copy) dispatch_block_t accessChanged;
@property(nonatomic) QABindings *bindings;
@property(nonatomic) QAImages *store;
@property(nonatomic) NSURL *images;
#ifdef QA_LAB
@property(nonatomic, copy) void (^published)(Records);
#endif
@property(nonatomic) Subscription *index;
@property(nonatomic) NSMutableArray<Grant *> *grants;
@property(nonatomic) QASuggestions *attachment;
@property(nonatomic) Updates *updates;
@property(nonatomic) Guide *guide;
@property(nonatomic) Palette *panel, *settings, *preview, *comparison, *welcomePanel;
@property(nonatomic) Surface *glass;
@property(nonatomic) FileList *list;
@property(nonatomic) NSRunningApplication *previous;
@property(nonatomic) Record *previewing;
@property(nonatomic) BOOL beside, ready, dragging, cleared, conflict, trusted, preparing, untouched,
    shortcuts;
@property(nonatomic) NSInteger recording, epoch, selected;
@property(nonatomic) NSString *notice, *session;
@property(nonatomic) Records current, latest, comparing;
@property(nonatomic) NSSet<NSString *> *errors;
@property(nonatomic) NSProgress *action;
@property(nonatomic, readonly) Record *chosen;
@property(nonatomic, readonly) BOOL installing, showing, canShow, canFollow, canInterrupt, hasSources;
@property(nonatomic, readonly) uint8_t access;
@property(nonatomic) QASetup *setup;
@property(nonatomic) NSString *skipped, *connected;
@property(nonatomic) BOOL settingUp;
@property(nonatomic) NSUInteger previewGeneration;
@property(nonatomic) id previewItem;
@property(nonatomic) NSProgress *comparisonAction;
#if QA_PREVIEW
@property(nonatomic) NSURL *revealed;
@property(nonatomic) BOOL simulatePress;
@property(nonatomic) Record *dragAttempt;
@property(nonatomic) NSArray<NSURL *> *fixtures;
#endif
- (void)log:(NSString *)s;
- (void)prepareWithHotKey:(BOOL (^)(NSInteger))hot access:(dispatch_block_t)access;
- (void)register;
- (void)maintenance;
- (void)configure:(BOOL)clear;
- (void)receive:(Records)rows errors:(NSSet *)errors origin:(NSString *)session explicit:(BOOL)explicit;
- (void)follow:(BOOL)explicit;
- (void)render:(double)position;
- (void)select:(NSInteger)index;
- (void)invalidate;
- (void)showFiles;
- (void)dismiss;
- (void)toggle;
- (void)quit;
- (void)hideForPicker;
- (void)say:(NSString *)text tone:(Tone)tone;
- (BOOL)resolve:(Record *)file retain:(BOOL)retain;
- (BOOL)extend:(Record *)file;
- (void)reveal:(Record *)file;
@end
@interface QAWindows (Actions)
- (void)previewFile:(Record *)file beside:(NSPanel *)picker;
- (void)refreshPreview;
- (void)closePreview;
@end
@interface QAWindows (Comparison)
- (void)compare;
- (Records)pair;
@end
@interface QAWindows (Commands)
- (BOOL)key:(NSEvent *)event;
- (void)peek;
- (void)showActions:(NSButton *)sender;
- (NSMenu *)menuFor:(Record *)file;
- (void)importImage:(NSPasteboard *)board;
@end
@interface QAWindows (Settings)
- (BOOL)leaveSetup;
- (void)emptyState;
- (void)addPreset:(NSButton *)b;
- (void)drawSettings;
- (void)preferences;
- (void)openShortcuts;
- (void)openAccessSettings;
- (void)addFolder;
- (void)drawWelcome;
- (void)welcome;
- (void)closeSetup;
@end
@interface QAWindows (Lab)
- (void)exercise;

@end
