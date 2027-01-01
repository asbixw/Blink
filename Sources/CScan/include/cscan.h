#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// In-memory file-name index. Entries are append-only; parent index < child index always holds.
typedef struct CSIndex CSIndex;
enum { CS_OTHER = 1, CS_FOLDER = 2, CS_APP = 4, CS_IMAGE = 8, CS_VIDEO = 16, CS_AUDIO = 32, CS_DOCUMENT = 64, CS_CODE = 128, CS_ARCHIVE = 256 };
typedef struct { int32_t idx; int32_t score; } CSHit;
typedef struct { uint64_t size; uint32_t mtime; uint32_t kind; bool isDir; } CSInfo;

CSIndex *cs_new(void);
void cs_free(CSIndex *);
void cs_skip_library(CSIndex *, bool);              // leave ~/Library alone (no Full Disk Access)
uint32_t cs_dead(CSIndex *);
void cs_rdlock(CSIndex *);
void cs_unlock(CSIndex *);
uint32_t cs_count(CSIndex *);                      // live entries
void cs_scan(CSIndex *, const char *const *roots, int nroots);
void cs_sync_dir(CSIndex *, const char *path);     // re-list one directory and apply the differences
void cs_add_path(CSIndex *, const char *path, uint32_t mtime, uint64_t size);
int32_t cs_lookup(CSIndex *, const char *path);    // -1 when absent
void cs_set_boost(CSIndex *, const char *path, uint8_t boost);
void cs_clear_boosts(CSIndex *);
void cs_trim_cache(CSIndex *);                     // free search candidate buffer when hidden
bool cs_save(CSIndex *, const char *file);
CSIndex *cs_load(const char *file);
size_t cs_fold(const char *in, size_t len, char *out);  // lower-case, strip accents; out needs len bytes
uint32_t cs_kind_for_name(const char *name, size_t len, bool isDir);

// Call the following between cs_rdlock and cs_unlock.
int cs_search(CSIndex *, const char *const *tokens, int ntokens, uint32_t kinds, const char *ext, bool fuzzy, CSHit *out, int limit);
int32_t cs_collect_clean(CSIndex *, uint32_t kinds, int32_t *out, int32_t limit);
int32_t cs_dir_files(CSIndex *, const char *dir, uint32_t kinds, int32_t *out, int32_t limit);
size_t cs_path(CSIndex *, int32_t idx, char *buf, size_t cap);
CSInfo cs_info(CSIndex *, int32_t idx);
