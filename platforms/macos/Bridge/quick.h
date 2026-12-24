#pragma once
#include "../../../crates/bindings/include/quick.h"

// macOS-only adapter. No name or directory record reaches quick-core.
typedef struct {
    size_t name_offset, name_length;
    uint64_t inode;
    int64_t birth, birth_ns, modified, modified_ns, changed, changed_ns, size;
    int32_t device;
    uint32_t directory;
} QADarwinEntry;
ptrdiff_t qa_macos_records(const uint8_t *bytes, size_t capacity, size_t count,
                           uint32_t common, uint32_t length, uint32_t excluded,
                           uint32_t read_mask, QADarwinEntry *entries);
