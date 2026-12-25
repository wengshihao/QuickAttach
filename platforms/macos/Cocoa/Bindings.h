#pragma once
#include "../../../crates/bindings/include/quick.h"

typedef struct {
    QAIdentity identity;
    int64_t modified, size, changed;
    uint32_t modified_ns, changed_ns;
} QADiskStamp;
typedef struct QASource QASource;
typedef _Bool (*QACancelled)(void *);
_Bool qa_disk_stamp(const char *path, _Bool directory, QADiskStamp *);
_Bool qa_stamp_equal(QADiskStamp, QADiskStamp, _Bool contentOnly);
// Input strings are borrowed, normalized and free of interior NUL bytes.
int32_t qa_settings_pid(void);
QARect qa_settings_window(int32_t);
uint8_t qa_guide(QARect, const QARect *, size_t, QARect *);
NSString *qa_scope(NSUserDefaults *) __attribute__((ns_returns_retained));
void qa_save_scope(NSUserDefaults *,NSString *);
uint8_t qa_scope_access(NSString *key, _Bool trusted, _Bool past);

// PDF inputs are borrowed during open. The pair owns its snapshot bytes.
typedef struct QAPair QAPair;
typedef struct { const QASource *folder; const char *name; QADiskStamp stamp; } QAPDFInput;
typedef struct { void *left, *right; } QAImagesPair;
enum { QA_PDF_OK, QA_PDF_BUDGET, QA_PDF_ENCRYPTED, QA_PDF_INVALID, QA_PDF_LAYOUT,
       QA_PDF_COUNT, QA_PDF_CANCELLED, QA_PDF_CHANGED };
QAPair *qa_pdf_open(QAPDFInput, QAPDFInput, size_t *count, _Bool *identical, int32_t *error);
void qa_pdf_destroy(QAPair *);
int qa_pdf_preview(const QAPair *, size_t index, QAImagesPair *);
int qa_pdf_compare(const QAPair *, void *, QACancelled, QAPage *, size_t count, QAPage *winner);

// AppKit only receives geometry and completed selection feedback. No AX handles.
typedef struct { int32_t host, kind; QARect bounds, buttons[2]; } QADisplay;
typedef struct { QADiskStamp stamp; uint8_t result; _Bool fresh, reject, clear; } QAResolution;
void qa_suggestions_hide(_Bool dismissed);
void qa_suggestions_refresh(void);
_Bool qa_suggestions_busy(void);
_Bool qa_suggestions_attached(void);
_Bool qa_suggestions_start_drag(void);
void qa_suggestions_end_drag(void);
void qa_suggestions_displayed(void);
_Bool qa_suggestions_select(const QASource *, const char *, QADiskStamp, _Bool temporary);
_Bool qa_probe_route(const char *directory);

typedef struct { double iconCenter, textStart; } QAColumns;
QAColumns qa_face_columns(double width, _Bool large);
// One owned subscription. The update callback and all borrowed data live
// on the native worker. The context is released exactly once, even on failure.
typedef struct QAIndex QAIndex;
QAIndex *qa_index_start(NSArray *,const char *,_Bool,void (^)(NSArray *, NSArray *, NSString *,uint8_t));
void qa_index_stop(QAIndex *);
enum { QA_WAKE, QA_RECHECK, QA_FULL_AUDIT, QA_HIDDEN, QA_VISIBLE, QA_WATCH, QA_MUTE };
void qa_index_signal(const QAIndex *, uint8_t);
void qa_index_open(const QAIndex *, const char *);
void qa_index_paste(const QAIndex *, const char *, QAIdentity, const char *, QADiskStamp, const char *);
void qa_index_remove(const QAIndex *, QAIdentity);

#ifdef __OBJC__
@class NSArray, NSView, NSEvent, NSURL, NSImage, NSScrollView;
_Bool qa_scroll_custom(NSScrollView *);

@class NSButton, NSMenu, NSString;
typedef struct { QADiskStamp stamp; ptrdiff_t index; _Bool attached, image, selected; } QARowModel;
NSButton *qa_file_button(QARowModel, id file, NSURL *, const QASource *,
                         NSString *source, NSString *age, NSString *compact, NSString *size,
                         id target, SEL, uint8_t (^event)(NSButton *, uint8_t), NSMenu *(^menu)(void))
    __attribute__((ns_returns_retained));
id qa_row_file(NSView *);
uint8_t qa_row_state(NSView *);
void qa_row_feedback(NSButton *, uint8_t);
#endif

// Installation always consumes the same verified offer that provided the UI text.
typedef struct QAOffer QAOffer;
typedef struct QAInstallation QAInstallation;
typedef struct { uint64_t device, inode; } QAInstalled;
typedef struct {
  const char *version, *url, *english, *chinese;
  int64_t build;
  size_t size;
} QAOfferDetail;
QAOffer *qa_release_verify(const uint8_t *, size_t, const uint8_t *, size_t);
QAOfferDetail qa_release_info(const QAOffer *);
void qa_release_drop(QAOffer *);
int8_t qa_release_newer(const QAOffer *, const char *, int64_t, uint32_t, uint32_t, uint32_t);
_Bool qa_installed(const char *, _Bool, QAInstalled *);
uint8_t qa_install_prepare(const QAOffer *, const char *, QAInstalled, const char *, const char *, QAInstallation **);
_Bool qa_install_swap(QAInstallation *);
_Bool qa_install_rollback(QAInstallation *);
void qa_install_commit(QAInstallation *);
void qa_install_drop(QAInstallation *);

#ifdef __OBJC__
@class NSUserDefaults, NSData;
_Bool needs_setup(NSUserDefaults *);
typedef struct QAImages QAImages;
QAImages *qa_images_open(const char *);
void qa_images_destroy(QAImages *);
void *qa_images_make(const QAImages *, NSData *, double, uint8_t *);
uint8_t qa_images_extend(const QAImages *, const char *, double);
void qa_images_clean(const QAImages *, NSArray *, double);
typedef struct QABindings QABindings;
typedef struct { uintptr_t flags; uint8_t code; } QAKey;
typedef struct { QAKey shortcut; _Bool enabled; } QABinding;
QABindings *qa_bindings_create(NSUserDefaults *);
void qa_bindings_destroy(QABindings *);
void qa_bindings_reset(QABindings *);
QABinding qa_binding(const QABindings *, size_t);
ptrdiff_t qa_key_action(const QABindings *, QAKey);
_Bool qa_key_assign(QABindings *, size_t, QABinding);
enum { QA_PASS,QA_CONSUME,QA_COMMAND,QA_QUIT,QA_PREFERENCES,QA_AUDIT,QA_CLOSE,QA_ADD_FOLDER,QA_MOVE };
typedef struct { ptrdiff_t selected, scroll; uint8_t command, action; } QAResponse;
QAResponse qa_palette_key(const QABindings *, NSEvent *,size_t,double,ptrdiff_t);
QAKey qa_key_event(NSEvent *);
uint8_t qa_hot_key(size_t);
@class NSWindow, NSString, NSPopUpButton;
typedef struct {
    ptrdiff_t hot, recording;
    _Bool shortcuts, conflict, compare, updates, automatic, pilot;
    uint8_t access;
} QASettings;
typedef struct { _Bool enabled, nested, failed; } QAFolderState;
NSString *qa_key_title(QAKey, NSString *) __attribute__((ns_returns_retained));
NSString *qa_command_title(size_t) __attribute__((ns_returns_retained));
typedef struct QASetup QASetup;
typedef struct { uint8_t folders; _Bool nested; uint8_t scope; } QASetupOptions;
QASetup *qa_setup_new(NSView *, id, QASetupOptions);
QASetupOptions qa_setup_read(const QASetup *);
void qa_setup_wait(const QASetup *);
void qa_setup_result(NSView *, id, NSString *, NSString *, _Bool, _Bool, _Bool);
void qa_setup_release(QASetup *);
void qa_settings_show(NSWindow *, id, QASettings, NSString *, const QABindings *, NSString *,
                      NSArray *, const QAFolderState *);
#endif
