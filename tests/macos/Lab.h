#import "Desktop.h"
#import <mach/mach.h>

typedef struct QAWorkspace QAWorkspace;
typedef struct {
  const uint8_t *name;
  size_t length, parent;
  ptrdiff_t previous;
  QADiskStamp stamp;
  int64_t observed_at;
  uint8_t observed, cloud;
} QAFileItem;

typedef struct {
  const char *path;
  size_t source;
  QAIdentity id, root;
  const QASource *handle;
} QAFileParent;
void qa_source_release(const QASource *);
_Bool qa_source_valid(const QASource *);
QAWorkspace *qa_files_create(void);
void qa_files_destroy(QAWorkspace *);
_Bool qa_files_root(QAWorkspace *, size_t slot, const char *path, QAIdentity, _Bool recursive);
_Bool qa_files_exclude(QAWorkspace *, const char *key);
size_t qa_files_count(const QAWorkspace *);
QAFileItem qa_files_item(const QAWorkspace *, size_t);
QAFileParent qa_files_parent(const QAWorkspace *, size_t);
_Bool qa_files_inspect(QAWorkspace *, const char *, void *, QACancelled);

QAFileParent qa_bookmark_resolve(NSData *, const char *);

#define check(...)                                                                                         \
  do {                                                                                                     \
    if (!(__VA_ARGS__)) {                                                                                  \
      fprintf(stderr, "FAIL %s:%d %s\n", __FILE__, __LINE__, #__VA_ARGS__);                                \
      exit(1);                                                                                             \
    }                                                                                                      \
  } while (0)
static inline void after(double seconds, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(),
                 block);
}
static inline NSString *arg(int i) {
  return NSProcessInfo.processInfo.arguments[i];
}
static inline NSURL *root(void) {
  return [NSURL fileURLWithPath:arg(1) isDirectory:YES];
}
static inline NSURL *at(NSURL *dir, NSString *name) {
  return [dir URLByAppendingPathComponent:name];
}
static inline NSURL *mkdirAt(NSURL *dir, NSString *name) {
  NSURL *target = at(dir, name);
  check([NSFileManager.defaultManager createDirectoryAtURL:target
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:NULL]);
  return target;
}
static inline NSURL *writeAt(NSURL *dir, NSString *name, NSString *value) {
  NSURL *url = at(dir, name);
  check([value writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
  return url;
}
static inline void watch(QAWindows *app, NSURL *base, NSArray *paths, BOOL nested) {
  NSMutableArray *grants = [NSMutableArray new];
  for (NSString *path in paths) {
    Grant *g = qa_directory(at(base, path), nested, NO);
    check(g);
    [grants addObject:g];
  }
  app.grants = grants;
  [app configure:NO];
}
static inline unsigned long long footprint(void) {
  task_vm_info_data_t vm = {0};
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  check(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS);
  return vm.phys_footprint;
}
static inline bool never(void *ctx) {
  return false;
}
static inline void refresh(QAWindows *app, Records rows) {
  app.latest = rows;
  app.untouched = YES;
  app.current = rows;
  app.selected = rows.count && !rows.firstObject.pick.conflict ? 0 : -1;
  [app render:0];
}
@interface QASuggestions (Lab)
- (void)display:(const QADisplay *)t phase:(NSInteger)phase layout:(QAPanel)p rows:(Records)rows;
- (void)notice:(NSInteger)code file:(Record *)file until:(double)until;
- (void)swap;
- (void)next;
- (void)previous;
@end
static inline QADisplay fixture(NSScreen *screen, int host) {
  NSRect area = screen.visibleFrame;
  return (QADisplay){.host = host,
                     .bounds = {NSMidX(area) - 440,
                                NSHeight(NSScreen.screens.firstObject.frame) - NSMidY(area) - 224, 880,
                                448}};
}
