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
    size_t slot;
    uint64_t revision;
    int64_t recent;
    double score;
    uint64_t conflict;
    uint8_t observed, pinned;
} QAPick;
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
       QA_PRESENTED, QA_CHOOSE, QA_FINISH, QA_DRAG_START, QA_DRAG_END };
enum { QA_IGNORE, QA_PROBE, QA_PREPARE, QA_PRESENT, QA_UPDATE, QA_START,
       QA_REJECT, QA_CLEAR, QA_REPORT, QA_START_DRAG };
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

// Times in seconds. Negative elapsed/remaining denotes no applicable timer.
typedef struct { uint8_t badge, immediate, when_idle; } QAUpdateAdvice;
double qa_update_delay(double elapsed, uint32_t failures);
double qa_update_reminder(void);
QAUpdateAdvice qa_update_offer(int64_t build, int64_t skipped, int64_t deferred,
                               double remaining, uint8_t automatic, uint8_t manual);
