#pragma once
#include <stdint.h>
#include <stddef.h>

typedef struct QAEngine QAEngine;
QAEngine *qa_create_v1(void);
char *qa_request_v1(QAEngine *, const char *json);
void qa_free_v1(char *);
void qa_destroy_v1(QAEngine *);

// One serial owner. Context pointers are borrowed synchronously and must not
// reenter this handle. All returned offsets refer to the current host frame.
typedef double (*QAClock)(void);
typedef struct QALibrary QALibrary;
QALibrary *qa_library_create(void);
void qa_library_destroy(QALibrary *);
size_t qa_recent_limit(void);

// Inspect once per unique identity. Positions reference the original native arrays.
// No filename, path or device-specific host object crosses this interface.
typedef struct {
    int32_t device;
    uint32_t birth_ns;
    uint64_t inode;
    int64_t birth;
} QAIdentity;
typedef struct {
    QAIdentity identity;
    int64_t modified, size;
    uint32_t mtime_ns, source;
    uint8_t stable, notified;
} QASample;
typedef struct {
    size_t index;
    int64_t observed_at;
    uint8_t observed, retry;
} QASelection;
enum { QA_STATE, QA_PRIME, QA_RESET, QA_EVENT, QA_RECONCILE, QA_AUDIT, QA_EMPTY, QA_SAMPLED };
enum { QA_FAILED, QA_IDLE, QA_READ, QA_VERIFY, QA_SCHEDULE };
typedef struct {
    uint64_t ticket;
    double delay;
    size_t reserve;
    uint8_t effect, publish, full, shallow, incremental, open_ready;
} QACommand;
QACommand qa_drive(QALibrary *, uint8_t event, double uptime);
double qa_audit_delay(const QALibrary *, double uptime, uint8_t active);
typedef uint8_t (*QAReview)(void *, QASelection row, ptrdiff_t previous);
typedef void (*QAInspect)(void *, size_t slot, ptrdiff_t before, QASample *);
QACommand qa_settle(QALibrary *, const QAIdentity *before, size_t first_count,
                    const QAIdentity *after, size_t second_count, size_t sources,
                    int64_t now, QAClock uptime, void *, QAInspect, QAReview);

void qa_discard_frame(QALibrary *);
typedef struct {
    int64_t modified;
    uint64_t size;
    int64_t observed_at;
    uint64_t family, session;
    uint8_t observed, relocated, temporary, unchanged;
} QAMetadata;
typedef struct {
    size_t slot;
    uint64_t revision;
    int64_t recent;
    double score;
    uint64_t conflict;
    uint8_t observed, pinned;
} QAPick;
typedef void (*QADescribe)(void *, size_t slot, ptrdiff_t previous, QAMetadata *);
ptrdiff_t qa_publish(QALibrary *, size_t start, size_t end, const QAIdentity *, size_t count,
                     uint64_t session, int64_t now, void *, QADescribe, QAPick *, size_t capacity);

// Synchronous access only. Tightly packed RGBA pages, longest edge 1024.
typedef struct { uint64_t area, interior; } QAPage;
int qa_pdf_difference(const uint8_t *a, const uint8_t *b, size_t length,
                      size_t width, size_t height, QAPage *out);
QAPage qa_pdf_best(const QAPage *pages, size_t count);

// Global logical points, Y increasing upwards. No window handles cross the ABI.
typedef struct { double x, y, width, height; } QARect;
typedef struct { size_t visible; double step, fixed; } QAMetrics;
typedef struct { QARect frame, alternate; uint8_t horizontal, overlay; } QAPanel;
QAMetrics qa_panel_metrics(void);
int qa_place(QARect sheet, const QARect *screens, size_t count, size_t total,
             const QARect *buttons, size_t button_count, QAPanel *out);

// One foreground session, owned on the UI thread. A reply's revision must
// match the captured task before delivering an asynchronous completion.
typedef struct QAPicker QAPicker;
enum { QA_HIDE, QA_POLL, QA_MISSING, QA_BLOCKED, QA_SUPPRESSED, QA_TARGET,
       QA_PRESENTED, QA_CHOOSE, QA_FINISH };
enum { QA_IGNORE, QA_PROBE, QA_PREPARE, QA_PRESENT, QA_UPDATE, QA_START,
       QA_REJECT, QA_CLEAR, QA_REPORT };
typedef struct {
    double now, observed;
    uint8_t event, signal, transitioning, same, safari, on_screen;
    uint8_t changed, verified, disallowed, stale;
} QAPickerEvent;
typedef struct {
    uint64_t revision;
    double retry;
    uint8_t action, detach, reconcile, reading, choosing, visible, waiting;
} QAPickerReply;
QAPicker *qa_picker_create(void);
void qa_picker_destroy(QAPicker *);
QAPickerReply qa_picker_step(QAPicker *, QAPickerEvent);
typedef struct { double fallback, settle, first, second, third; } QATiming;
QATiming qa_picker_timing(void);

// A navigation request is synchronous. The host supplies only these operations.
enum { QA_BROWSER, QA_OPEN, QA_SAVE, QA_FINDER };
enum { QA_EXPAND, QA_READY, QA_DIRECT, QA_NAVIGATE, QA_SEARCH, QA_REVALIDATE,
       QA_SELECT, QA_READBACK, QA_CONFIRM_FOLDER, QA_WAIT, QA_TIMEOUT };
enum { QA_ABORT, QA_PENDING, QA_AVAILABLE, QA_MULTIPLE, QA_FOUND, QA_ICON, QA_HERE,
       QA_ELSEWHERE, QA_MISSING_VIEW, QA_DISABLED, QA_DENIED, QA_SELECTED,
       QA_REVEALING, QA_VISIBLE, QA_CONFIRMED };
enum { QA_VERIFIED, QA_STALE, QA_UNSUPPORTED, QA_ABSENT, QA_VIEW, QA_NAVIGATION,
       QA_DISALLOWED, QA_NAVIGATED };
typedef int (*QAPerform)(void *, int op, double value, int flag);
int qa_choose(int host, int local_only, void *, QAPerform, QAClock);
enum { QA_DESCEND, QA_MENU_FIRST, QA_SIDEBAR_FIRST };
typedef struct { size_t level; int via; } QARoute;
QARoute qa_route(ptrdiff_t current, ptrdiff_t standard, ptrdiff_t shared);

// Times in seconds. Negative elapsed/remaining denotes no applicable timer.
typedef struct { uint8_t badge, immediate, when_idle; } QAUpdateAdvice;
double qa_update_delay(double elapsed, uint32_t failures);
double qa_update_reminder(void);
QAUpdateAdvice qa_update_offer(int64_t build, int64_t skipped, int64_t deferred,
                               double remaining, uint8_t automatic, uint8_t manual);
