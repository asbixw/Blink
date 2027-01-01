#include "cscan.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <errno.h>
#include <sys/attr.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <sys/resource.h>
#include <dispatch/dispatch.h>
#include <arm_neon.h>

#define F_DIR 1
#define F_DEAD 2
#define F_NODESCEND 4
#define MAXPATH 4096

struct CSIndex {
  pthread_rwlock_t lock;
  uint32_t n, cap, dead;
  uint32_t *rawOff, *foldOff, *mtime; int32_t *parent, *first, *next;
  uint64_t *size; uint8_t *kind, *flags, *noise, *boost, *depth;
  char *raw, *fold; size_t rawLen, rawCap, foldLen, foldCap;
  int32_t *hash; uint32_t hcap; bool skipLib;
  int32_t *dirs; uint32_t nd, dcap;                 // directories in index order
  pthread_mutex_t sm;                              // held while one directory is listed and applied, so an older listing never lands on a newer one
  pthread_mutex_t cm; char ctok[64]; size_t cl; uint32_t *cand, cn, cbase, ccap;   // names matched by the previous query
};
static inline uint8_t kindCode(uint32_t m) { return (uint8_t)__builtin_ctz(m ? m : 1); }
static inline uint32_t kindMask(uint8_t c) { return 1u << c; }

// ---- text folding -------------------------------------------------------
static const char lat1[] = "aaaaaaaceeeeiiiidnooooo*ouuuuypsaaaaaaaceeeeiiiidnooooo/ouuuuypy";
static const char latA[] =
  "aaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiiiiijjkkklllllllllln"
  "nnnnnnnnoooooooorrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzs";
size_t cs_fold(const char *in, size_t len, char *out) {
  const uint8_t *s = (const uint8_t *)in; size_t i = 0, o = 0;
  while (i < len) {
    uint8_t c = s[i];
    if (c < 0x80) { out[o++] = (c >= 'A' && c <= 'Z') ? c + 32 : c; i++; continue; }
    if ((c & 0xE0) == 0xC0 && i + 1 < len) {
      uint32_t u = ((c & 0x1F) << 6) | (s[i + 1] & 0x3F); i += 2;
      if (u >= 0x300 && u <= 0x36F) continue;
      if (u >= 0xC0 && u <= 0xFF) { out[o++] = lat1[u - 0xC0]; continue; }
      if (u >= 0x100 && u < 0x100 + sizeof latA - 1) { out[o++] = latA[u - 0x100]; continue; }
      if (u >= 0x2B9 && u <= 0x2BF) { out[o++] = '\''; continue; }
      if (u >= 0x391 && u <= 0x3A9) u += 0x20;
      else if (u >= 0x410 && u <= 0x42F) u += 0x20;
      else if (u >= 0x400 && u <= 0x40F) u += 0x50;
      else if ((u >= 0x48A && u <= 0x4BF) || (u >= 0x4D0 && u <= 0x52F)) u |= 1;
      if (u == 0x439) u = 0x438; else if (u == 0x451) u = 0x435; else if (u == 0x45E) u = 0x443;
      out[o++] = (char)(0xC0 | (u >> 6)); out[o++] = (char)(0x80 | (u & 0x3F)); continue;
    }
    if (c == 0xE2 && i + 2 < len && s[i + 1] == 0x80 && (s[i + 2] == 0x98 || s[i + 2] == 0x99)) { out[o++] = '\''; i += 3; continue; }
    if (c == 0xE2 && i + 2 < len && s[i + 1] == 0x80 && s[i + 2] == 0xAF) { out[o++] = ' '; i += 3; continue; }
    size_t k = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : 1; while (k-- && i < len) out[o++] = (char)s[i++];
  }
  return o;
}

// ---- kinds --------------------------------------------------------------
typedef struct { const char *exts; uint32_t kind; } KindRow;
static const KindRow rows[] = {
  {" png jpg jpeg heic heif gif webp tiff tif bmp svg ico psd ai raw cr2 nef arw dng avif ", CS_IMAGE},
  {" mp4 mov mkv avi webm m4v flv wmv mpg mpeg 3gp braw ", CS_VIDEO},
  {" mp3 m4a wav flac aac ogg opus aiff aif wma mid midi ", CS_AUDIO},
  {" pdf doc docx txt md rtf rtfd pages odt xls xlsx numbers csv ods ppt pptx key odp epub mobi djvu tex markdown apkg ", CS_DOCUMENT},
  {" c h cpp cc hpp m mm swift py js ts jsx tsx java kt go rs rb php sh zsh html css scss json yaml yml toml xml sql lua cs ipynb vue svelte r dart asm s ", CS_CODE},
  {" zip rar 7z tar gz tgz bz2 xz dmg pkg iso jar zst ", CS_ARCHIVE}};
uint32_t cs_kind_for_name(const char *n, size_t len, bool dir) {
  const char *dot = NULL; for (size_t i = len; i > 1; i--) if (n[i - 1] == '.') { dot = n + i; break; }
  size_t el = dot ? (size_t)(n + len - dot) : 0; char pat[16];
  if (!dot || el == 0 || el > 10) return dir ? CS_FOLDER : CS_OTHER;
  pat[0] = ' '; for (size_t i = 0; i < el; i++) { char c = dot[i]; pat[i + 1] = c >= 'A' && c <= 'Z' ? c + 32 : c; } pat[el + 1] = ' '; pat[el + 2] = 0;
  if (dir) {
    if (!strcmp(pat, " app ")) return CS_APP;
    if (!strcmp(pat, " pages ") || !strcmp(pat, " numbers ") || !strcmp(pat, " key ") || !strcmp(pat, " rtfd ")) return CS_DOCUMENT;
    return CS_FOLDER;
  }
  for (size_t r = 0; r < sizeof rows / sizeof *rows; r++) if (strstr(rows[r].exts, pat)) return rows[r].kind;
  return CS_OTHER;
}
static bool hasSuffix(const char *n, size_t l, const char *s) { size_t k = strlen(s); return l >= k && !strncasecmp(n + l - k, s, k); }
static bool noDescend(const char *n, size_t l) {
  return hasSuffix(n, l, ".app") || hasSuffix(n, l, ".photoslibrary") || hasSuffix(n, l, ".framework") || hasSuffix(n, l, ".bundle") ||
         hasSuffix(n, l, ".pages") || hasSuffix(n, l, ".numbers") || hasSuffix(n, l, ".key") || hasSuffix(n, l, ".rtfd") || (l == 4 && !memcmp(n, ".git", 4));
}
static uint8_t noiseFor(const char *n, size_t l, uint8_t up, bool isDir) {
  uint8_t v = up;
#define IS(x) (l == sizeof(x) - 1 && !memcmp(n, x, sizeof(x) - 1))
  if (up == 1 && (IS("Mobile Documents") || IS("CloudStorage"))) return 0;
  if (n[0] == '.' && v < 1) v = 1;
  if (isDir) {
    if ((IS("Library") || IS("opt") || IS("homebrew")) && v < 1) v = 1;
    if (IS("node_modules") || IS("Caches") || IS("Cache") || IS(".cache") || IS("site-packages") || IS("DerivedData") || IS("__pycache__") ||
        IS(".git") || IS(".venv") || IS("venv") || IS(".Trash") || IS(".cargo") || IS(".rustup") || IS("Containers") || IS(".build")) v = 2;
  }
  return v;
#undef IS
}

// ---- storage ------------------------------------------------------------
static void *xr(void *p, size_t s) { void *q = realloc(p, s); if (!q) abort(); return q; }
static void grow(CSIndex *x, uint32_t want) {
  if (want <= x->cap) return;
  uint32_t c = x->cap ? x->cap : 1024; while (c < want) c += c / 2;
#define G(f) x->f = xr(x->f, (size_t)c * sizeof *x->f)
  G(mtime); G(parent); G(first); G(next); G(size); G(kind); G(flags); G(noise); G(boost); G(depth);
#undef G
  x->rawOff = xr(x->rawOff, ((size_t)c + 1) * 4); x->foldOff = xr(x->foldOff, ((size_t)c + 1) * 4); x->cap = c;
}
CSIndex *cs_new(void) {
  CSIndex *x = calloc(1, sizeof *x); pthread_rwlock_init(&x->lock, NULL); pthread_mutex_init(&x->cm, NULL); pthread_mutex_init(&x->sm, NULL); grow(x, 1024); x->rawOff[0] = x->foldOff[0] = 0;
  x->hcap = 4096; x->hash = malloc(x->hcap * 4); memset(x->hash, 0xFF, x->hcap * 4); return x;
}
void cs_free(CSIndex *x) {
  if (!x) return;
  free(x->rawOff); free(x->foldOff); free(x->mtime); free(x->parent); free(x->first); free(x->next); free(x->size); free(x->kind);
  free(x->flags); free(x->noise); free(x->boost); free(x->depth); free(x->raw); free(x->fold); free(x->hash); free(x->dirs); free(x->cand); pthread_mutex_destroy(&x->cm); pthread_mutex_destroy(&x->sm); pthread_rwlock_destroy(&x->lock); free(x);
}
void cs_skip_library(CSIndex *x, bool on) { x->skipLib = on; }
uint32_t cs_dead(CSIndex *x) { return x->dead; }
void cs_rdlock(CSIndex *x) { pthread_rwlock_rdlock(&x->lock); }
void cs_unlock(CSIndex *x) { pthread_rwlock_unlock(&x->lock); }
uint32_t cs_count(CSIndex *x) { cs_rdlock(x); uint32_t c = x->n - x->dead; cs_unlock(x); return c; }
// each stored name is NUL-terminated in both buffers
static inline const char *rawName(CSIndex *x, int32_t i, size_t *l) { *l = x->rawOff[i + 1] - x->rawOff[i] - 1; return x->raw + x->rawOff[i]; }
static inline uint32_t hsh(int32_t p, const char *n, size_t l) {
  uint64_t h = 1469598103934665603ull ^ (uint32_t)p * 0x9E3779B97F4A7C15ull; for (size_t i = 0; i < l; i++) { h ^= (uint8_t)n[i]; h *= 1099511628211ull; } return (uint32_t)(h ^ (h >> 32));
}
static void hput(CSIndex *x, int32_t i) { size_t l; const char *n = rawName(x, i, &l); uint32_t m = x->hcap - 1, h = hsh(x->parent[i], n, l) & m; while (x->hash[h] >= 0) h = (h + 1) & m; x->hash[h] = i; }
static void rehash(CSIndex *x, uint32_t want) {
  uint32_t c = 4096; while (c < want * 2) c *= 2;
  free(x->hash); x->hcap = c; x->hash = malloc((size_t)c * 4); memset(x->hash, 0xFF, (size_t)c * 4);
  for (uint32_t i = 0; i < x->n; i++) if (!(x->flags[i] & F_DEAD)) hput(x, (int32_t)i);
}
static int32_t child(CSIndex *x, int32_t p, const char *n, size_t l) {
  uint32_t m = x->hcap - 1, h = hsh(p, n, l) & m;
  for (; x->hash[h] >= 0; h = (h + 1) & m) {
    int32_t i = x->hash[h]; if (x->parent[i] != p || (x->flags[i] & F_DEAD)) continue;
    size_t k; const char *r = rawName(x, i, &k); if (k == l && !memcmp(r, n, l)) return i;
  }
  return -1;
}
static void add_dir(CSIndex *x, int32_t i) { if (x->nd == x->dcap) { x->dcap = x->dcap ? x->dcap * 2 : 1024; x->dirs = xr(x->dirs, (size_t)x->dcap * 4); } x->dirs[x->nd++] = i; }
static int32_t append(CSIndex *x, int32_t p, const char *n, size_t l, bool dir, uint32_t mt, uint64_t sz) {
  grow(x, x->n + 1); if (x->n * 2 >= x->hcap) rehash(x, x->n * 2);
  if (x->rawLen + l + 1 > x->rawCap) { x->rawCap = (x->rawCap + l + 1) * 2 + 65536; x->raw = xr(x->raw, x->rawCap); }
  if (x->foldLen + l + 65 > x->foldCap) { x->foldCap = (x->foldCap + l + 65) * 2 + 65536; x->fold = xr(x->fold, x->foldCap); }
  int32_t i = (int32_t)x->n++;
  memcpy(x->raw + x->rawLen, n, l); x->raw[x->rawLen + l] = 0; x->rawLen += l + 1; x->rawOff[i + 1] = (uint32_t)x->rawLen;
  const char *fn = n; size_t fl = l; if (p < 0) { for (size_t k = l; k > 0; k--) if (n[k - 1] == '/') { fn = n + k; fl = l - k; break; } }
  size_t o = cs_fold(fn, fl, x->fold + x->foldLen); x->fold[x->foldLen + o] = 0; x->foldLen += o + 1; x->foldOff[i + 1] = (uint32_t)x->foldLen;
  x->parent[i] = p; x->first[i] = -1; x->next[i] = -1; x->mtime[i] = mt; x->size[i] = sz; x->boost[i] = 0;
  x->kind[i] = kindCode(cs_kind_for_name(fn, fl, dir)); x->noise[i] = noiseFor(fn, fl, p < 0 ? 0 : x->noise[p], dir);
  x->depth[i] = p < 0 ? 0 : (x->depth[p] < 250 ? x->depth[p] + 1 : 250);
  x->flags[i] = (dir ? F_DIR : 0) | (dir && (noDescend(fn, fl) || (x->skipLib && p >= 0 && x->parent[p] < 0 && fl == 7 && !memcmp(fn, "Library", 7))) ? F_NODESCEND : 0);
  if (p >= 0) { x->next[i] = x->first[p]; x->first[p] = i; }
  hput(x, i); if (dir) add_dir(x, i); return i;
}
static void kill_tree(CSIndex *x, int32_t i) {
  if (x->flags[i] & F_DEAD) return; x->flags[i] |= F_DEAD; x->dead++;
  for (int32_t c = x->first[i]; c >= 0; c = x->next[c]) kill_tree(x, c);
}
static void unlink_child(CSIndex *x, int32_t i) {
  int32_t p = x->parent[i]; if (p < 0) return; int32_t *s = &x->first[p]; while (*s >= 0 && *s != i) s = &x->next[*s]; if (*s == i) *s = x->next[i];
}
int32_t cs_lookup_nolock(CSIndex *x, const char *path) {
  size_t len = strlen(path); while (len > 1 && path[len - 1] == '/') len--;
  for (size_t cut = len;; cut--) {            // roots are stored with their full path
    if (cut == len || path[cut] == '/') {
      int32_t i = child(x, -1, path, cut);
      if (i >= 0) {
        size_t s = cut;
        while (i >= 0 && s < len) { size_t b = s + 1, e = b; while (e < len && path[e] != '/') e++; i = child(x, i, path + b, e - b); s = e; }
        if (i >= 0) return i;
      }
    }
    if (!cut) return -1;
  }
}
int32_t cs_lookup(CSIndex *x, const char *p) { cs_rdlock(x); int32_t i = cs_lookup_nolock(x, p); cs_unlock(x); return i; }
void cs_add_path(CSIndex *x, const char *path, uint32_t mt, uint64_t sz) {
  pthread_rwlock_wrlock(&x->lock); int32_t p = child(x, -1, "", 0); if (p < 0) p = append(x, -1, "", 0, true, 0, 0);
  size_t len = strlen(path), s = 0;
  while (s < len) { size_t b = s + 1, e = b; while (e < len && path[e] != '/') e++; int32_t c = child(x, p, path + b, e - b); if (c < 0) c = append(x, p, path + b, e - b, e < len, mt, sz); p = c; s = e; }
  cs_unlock(x);
}
void cs_set_boost(CSIndex *x, const char *p, uint8_t b) { pthread_rwlock_wrlock(&x->lock); int32_t i = cs_lookup_nolock(x, p); if (i >= 0) x->boost[i] = b; cs_unlock(x); }
void cs_clear_boosts(CSIndex *x) { pthread_rwlock_wrlock(&x->lock); memset(x->boost, 0, x->n); cs_unlock(x); }
void cs_trim_cache(CSIndex *x) { pthread_mutex_lock(&x->cm); free(x->cand); x->cand = NULL; x->ccap = 0; x->cn = 0; x->cbase = 0; x->cl = 0; pthread_mutex_unlock(&x->cm); }
size_t cs_path(CSIndex *x, int32_t i, char *buf, size_t cap) {
  size_t at = cap; buf[--at] = 0;
  while (i >= 0) { size_t l; const char *n = rawName(x, i, &l); if (l + 1 > at) break; at -= l; memcpy(buf + at, n, l); i = x->parent[i]; if (i >= 0) buf[--at] = '/'; }
  memmove(buf, buf + at, cap - at); return cap - at - 1;
}
CSInfo cs_info(CSIndex *x, int32_t i) { return (CSInfo){x->size[i], x->mtime[i], kindMask(x->kind[i]), (x->flags[i] & F_DIR) != 0}; }

// ---- directory listing --------------------------------------------------
typedef struct { uint32_t off; uint16_t len; bool dir; uint32_t mt; uint64_t sz; } Ent;
typedef struct { Ent *e; uint32_t n, cap; char *names; size_t nl, nc; char *buf; } Listing;
#define BULK (256 * 1024)
static void lfree(Listing *l) { free(l->e); free(l->names); free(l->buf); }
static bool list_dir(const char *path, dev_t dev, Listing *l) {
  l->n = 0; l->nl = 0; if (!l->buf) l->buf = malloc(BULK);
  int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC); if (fd < 0) return false;
  struct stat st; if (dev && (fstat(fd, &st) || st.st_dev != dev)) { close(fd); return false; }
  struct attrlist al = {.bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME, .fileattr = ATTR_FILE_DATALENGTH};
  int got; bool ok = true;
  while ((got = getattrlistbulk(fd, &al, l->buf, BULK, 0)) != 0) {
    if (got < 0) { if (errno == EINTR) continue; ok = false; break; }
    char *p = l->buf;
    for (int k = 0; k < got; k++) {
      char *q = p; uint32_t rl; memcpy(&rl, q, 4); q += 4; attribute_set_t ret; memcpy(&ret, q, sizeof ret); q += sizeof ret;
      const char *nm = NULL; size_t nlen = 0; uint32_t type = 0; struct timespec mt = {0}; int64_t sz = 0;
      if (ret.commonattr & ATTR_CMN_NAME) { attrreference_t r; memcpy(&r, q, sizeof r); nm = q + r.attr_dataoffset; nlen = r.attr_length ? r.attr_length - 1 : 0; q += sizeof r; }
      if (ret.commonattr & ATTR_CMN_OBJTYPE) { memcpy(&type, q, 4); q += 4; }
      if (ret.commonattr & ATTR_CMN_MODTIME) { memcpy(&mt, q, sizeof mt); q += sizeof mt; }
      if (ret.fileattr & ATTR_FILE_DATALENGTH) memcpy(&sz, q, 8);
      p += rl; if (!nm || !nlen || nlen > 1024 || !strcmp(nm, ".DS_Store")) continue;
      if (l->n == l->cap) { l->cap = l->cap ? l->cap * 2 : 256; l->e = xr(l->e, l->cap * sizeof(Ent)); }
      if (l->nl + nlen + 1 > l->nc) { l->nc = (l->nc + nlen + 1) * 2 + 4096; l->names = xr(l->names, l->nc); }
      l->e[l->n++] = (Ent){(uint32_t)l->nl, (uint16_t)nlen, type == VDIR, (uint32_t)(mt.tv_sec > 0 ? mt.tv_sec : 0), (uint64_t)sz};
      memcpy(l->names + l->nl, nm, nlen); l->names[l->nl + nlen] = 0; l->nl += nlen + 1;
    }
  }
  close(fd); return ok;
}
typedef struct { int32_t idx; dev_t dev; } Job;
typedef struct { CSIndex *x; pthread_mutex_t m; pthread_cond_t c; Job *q; size_t n, cap; int busy; } Pool;
static void push(Pool *p, int32_t i, dev_t d) { if (p->n == p->cap) { p->cap = p->cap ? p->cap * 2 : 1024; p->q = xr(p->q, p->cap * sizeof(Job)); } p->q[p->n++] = (Job){i, d}; }
static void *worker(void *a) {
  // never trigger downloads of cloud-only folders
  setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
  Pool *p = a; Listing l = {0}; char path[MAXPATH];
  pthread_mutex_lock(&p->m);
  for (;;) {
    while (!p->n && p->busy) pthread_cond_wait(&p->c, &p->m);
    if (!p->n) break;
    Job j = p->q[--p->n]; p->busy++; cs_path(p->x, j.idx, path, MAXPATH); pthread_mutex_unlock(&p->m);
    bool ok = list_dir(path, j.dev, &l);
    pthread_mutex_lock(&p->m); pthread_rwlock_wrlock(&p->x->lock);
    if (ok || l.n) for (uint32_t k = 0; k < l.n; k++) {
      Ent *e = &l.e[k]; int32_t i = append(p->x, j.idx, l.names + e->off, e->len, e->dir, e->mt, e->sz);
      if (e->dir && !(p->x->flags[i] & F_NODESCEND)) push(p, i, j.dev);
    }
    pthread_rwlock_unlock(&p->x->lock); p->busy--; pthread_cond_broadcast(&p->c);
  }
  pthread_mutex_unlock(&p->m); lfree(&l); return NULL;
}
static void run_pool(Pool *p, int nt) {
  pthread_mutex_init(&p->m, NULL); pthread_cond_init(&p->c, NULL); pthread_t t[16];
  pthread_attr_t at; pthread_attr_init(&at); if (qos_class_self() == QOS_CLASS_BACKGROUND) pthread_attr_set_qos_class_np(&at, QOS_CLASS_BACKGROUND, 0);
  for (int k = 0; k < nt; k++) pthread_create(&t[k], &at, worker, p);
  pthread_attr_destroy(&at);
  for (int k = 0; k < nt; k++) pthread_join(t[k], NULL);
  free(p->q); pthread_mutex_destroy(&p->m); pthread_cond_destroy(&p->c);
}
static void shrink(CSIndex *x) {
  pthread_rwlock_wrlock(&x->lock);
  uint32_t c = x->n + 256;
  if (x->cap > c + 4096) {
#define S(f) x->f = xr(x->f, (size_t)c * sizeof *x->f)
    S(mtime); S(parent); S(first); S(next); S(size); S(kind); S(flags); S(noise); S(boost); S(depth);
#undef S
    x->rawOff = xr(x->rawOff, ((size_t)c + 1) * 4); x->foldOff = xr(x->foldOff, ((size_t)c + 1) * 4); x->cap = c;
  }
  if (x->rawCap > x->rawLen + 16384) { x->rawCap = x->rawLen + 4096; x->raw = xr(x->raw, x->rawCap); }
  if (x->foldCap > x->foldLen + 16384) { x->foldCap = x->foldLen + 4096; x->fold = xr(x->fold, x->foldCap); }
  if (x->dcap > x->nd + 1024) { x->dcap = x->nd + 64; x->dirs = xr(x->dirs, (size_t)x->dcap * 4); }
  pthread_rwlock_unlock(&x->lock);
}
void cs_scan(CSIndex *x, const char *const *roots, int nr) {
  Pool p = {.x = x};
  for (int r = 0; r < nr; r++) {
    struct stat st; if (stat(roots[r], &st) || !S_ISDIR(st.st_mode)) continue;
    pthread_rwlock_wrlock(&x->lock); int32_t i = append(x, -1, roots[r], strlen(roots[r]), true, (uint32_t)st.st_mtime, 0); pthread_rwlock_unlock(&x->lock); push(&p, i, st.st_dev);
  }
  run_pool(&p, 6);
  shrink(x);
}
static int cmpEnt(void *names, const void *a, const void *b) { return strcmp((char *)names + ((const Ent *)a)->off, (char *)names + ((const Ent *)b)->off); }
static bool inListing(Listing *l, const char *n, bool dir) {
  uint32_t lo = 0, hi = l->n;
  while (lo < hi) { uint32_t m = (lo + hi) / 2; int c = strcmp(l->names + l->e[m].off, n); if (!c) return l->e[m].dir == dir; if (c < 0) lo = m + 1; else hi = m; }
  return false;
}
// Caller holds sm. dev, when set, keeps the walk on one disk.
static void sync_dir(CSIndex *x, const char *path, dev_t dev) {
  cs_rdlock(x); int32_t d = cs_lookup_nolock(x, path); bool skip = d < 0 || !(x->flags[d] & F_DIR) || (x->flags[d] & F_NODESCEND); cs_unlock(x);
  if (skip) return;
  setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
  struct stat st = {0}; Listing l = {0}; bool gone = lstat(path, &st) != 0 && errno == ENOENT;
  if (dev && !gone && st.st_dev != dev) return;
  if (!gone && !list_dir(path, 0, &l)) { lfree(&l); return; }   // unreadable is not the same as empty
  if (l.n) qsort_r(l.e, l.n, sizeof(Ent), l.names, cmpEnt);
  Pool p = {.x = x}; char **again = NULL; size_t na = 0, ca = 0, pl = strlen(path);
  pthread_rwlock_wrlock(&x->lock);
  d = cs_lookup_nolock(x, path);
  if (d >= 0 && gone) { unlink_child(x, d); kill_tree(x, d); }
  else if (d >= 0) {
    for (int32_t *s = &x->first[d]; *s >= 0;) {
      int32_t c = *s; size_t k;
      if (!inListing(&l, rawName(x, c, &k), (x->flags[c] & F_DIR) != 0)) { *s = x->next[c]; kill_tree(x, c); } else s = &x->next[c];
    }
    for (uint32_t k = 0; k < l.n; k++) {
      Ent *e = &l.e[k]; const char *n = l.names + e->off; int32_t c = child(x, d, n, e->len);
      if (c >= 0) {
        // A folder moved into this one's place is reported only for the parent, so its new date is the one sign its contents differ.
        if (e->dir && x->mtime[c] != e->mt && !(x->flags[c] & F_NODESCEND)) {
          if (na == ca) { ca = ca ? ca * 2 : 16; again = xr(again, ca * sizeof *again); }
          char *q = xr(NULL, pl + e->len + 2); memcpy(q, path, pl); q[pl] = '/'; memcpy(q + pl + 1, n, e->len + 1u); again[na++] = q;
        }
        x->mtime[c] = e->mt; x->size[c] = e->sz; continue;
      }
      c = append(x, d, n, e->len, e->dir, e->mt, e->sz); if (e->dir && !(x->flags[c] & F_NODESCEND)) push(&p, c, st.st_dev);
    }
  }
  pthread_rwlock_unlock(&x->lock); lfree(&l);
  if (p.n) run_pool(&p, 2); else free(p.q);
  for (size_t k = 0; k < na; k++) { sync_dir(x, again[k], st.st_dev); free(again[k]); }
  free(again);
}
void cs_sync_dir(CSIndex *x, const char *path) { pthread_mutex_lock(&x->sm); sync_dir(x, path, 0); pthread_mutex_unlock(&x->sm); }

// ---- search -------------------------------------------------------------
enum { Q_NONE, Q_FUZZY, Q_SUB, Q_WORD, Q_PREFIX, Q_STEM, Q_EXACT };
static const int16_t points[] = {0, 90, 200, 420, 620, 860, 900};
static inline bool alnumb(uint8_t c) { return c >= 0x80 || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z'); }
static inline const char *find(const char *h, const char *end, const char *n, size_t l) {
  uint8x16_t a = vdupq_n_u8((uint8_t)n[0]);
  if (l == 1) {
    while (h + 16 <= end) {
      uint8x16_t m = vceqq_u8(vld1q_u8((const uint8_t *)h), a);
      uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(m), 4)), 0);
      if (bits) return h + (__builtin_ctzll(bits) >> 2);
      h += 16;
    }
    for (; h < end; h++) if (*h == n[0]) return h;
    return NULL;
  }
  // compare first and last byte of the needle 16 positions at a time
  uint8x16_t b = vdupq_n_u8((uint8_t)n[l - 1]);
  while (h + 16 <= end) {
    uint8x16_t m = vandq_u8(vceqq_u8(vld1q_u8((const uint8_t *)h), a), vceqq_u8(vld1q_u8((const uint8_t *)h + l - 1), b));
    uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(m), 4)), 0);
    while (bits) { int k = __builtin_ctzll(bits) >> 2; if (!memcmp(h + k, n, l)) return h + k; bits &= ~(0xFull << (k * 4)); }
    h += 16;
  }
  for (; h + l <= end; h++) if (*h == n[0] && !memcmp(h, n, l)) return h;
  return NULL;
}
static void match_exact(CSIndex *x, const char *t, size_t l, uint32_t lo, uint32_t hi, uint8_t *q) {
  const char *base = x->fold, *p = base + x->foldOff[lo], *end = base + x->foldOff[hi]; uint32_t i = lo;
  while (p < end) {
    const char *h = find(p, end, t, l); if (!h || h + l > end) break;
    uint32_t off = (uint32_t)(h - base);
    if (off >= x->foldOff[i + 1]) {                                // locate the entry holding this hit
      uint32_t step = 1, a = i + 1; while (a + step < hi && x->foldOff[a + step] <= off) { a += step; step *= 2; }
      uint32_t b = a + step < hi ? a + step : hi; while (a + 1 < b) { uint32_t m = (a + b) / 2; if (x->foldOff[m] <= off) a = m; else b = m; } i = a;
    }
    uint32_t s = x->foldOff[i], e = x->foldOff[i + 1] - 1; uint8_t v;
    if (off == s) {
      if (off + l == e) v = Q_EXACT; else if (h[l] == '.' && !memchr(h + l + 1, '.', e - off - l - 1)) v = Q_STEM; else v = Q_PREFIX;
    } else v = !alnumb((uint8_t)h[-1]) ? Q_WORD : Q_SUB;
    if (v > q[i]) q[i] = v;
    p = v >= Q_PREFIX ? base + e + 1 : h + 1;
  }
}
// Bitap with k edits; only words that start near the token's first letter count, which keeps noise down.
static void match_fuzzy(CSIndex *x, const char *t, size_t l, uint32_t lo, uint32_t hi, uint8_t *q) {
  if (l > 62) return; uint64_t mask[256] = {0}; for (size_t k = 0; k < l; k++) mask[(uint8_t)t[k]] |= 1ull << k;
  uint64_t goal = 1ull << (l - 1);
  for (uint32_t i = lo; i < hi; i++) {
    const uint8_t *s = (const uint8_t *)x->fold + x->foldOff[i], *e = (const uint8_t *)x->fold + x->foldOff[i + 1] - 1; uint64_t r0 = 0, r1 = 0; uint8_t prev = 0;
    for (; s < e; s++) {
      uint64_t st = alnumb(prev) ? 0 : 1, c = mask[*s], o0 = r0;
      r0 = ((r0 << 1) | st) & c;
      r1 = (((r1 << 1)) & c) | (o0 << 1) | o0 | (r0 << 1); prev = *s;
      if ((r0 | r1) & goal) { if (q[i] < Q_FUZZY) q[i] = Q_FUZZY; break; }
    }
  }
}
static inline bool worse(CSHit a, CSHit b) { return a.score != b.score ? a.score < b.score : a.idx > b.idx; }
static void heap_put(CSHit *h, int *n, int lim, CSHit v) {
  if (*n < lim) { int i = (*n)++; while (i && worse(v, h[(i - 1) / 2])) { h[i] = h[(i - 1) / 2]; i = (i - 1) / 2; } h[i] = v; return; }
  if (!worse(h[0], v)) return;
  int i = 0; for (;;) { int c = 2 * i + 1; if (c >= lim) break; if (c + 1 < lim && worse(h[c + 1], h[c])) c++; if (!worse(h[c], v)) break; h[i] = h[c]; i = c; } h[i] = v;
}
static int cmpHit(const void *a, const void *b) { return worse(*(const CSHit *)a, *(const CSHit *)b) ? 1 : -1; }
typedef struct { uint32_t kinds, now; const char *ext; size_t el, total; int nt; } Ask;
// base: summed match quality of the words
static inline void consider(CSIndex *x, const Ask *a, uint32_t i, int base, CSHit *h, int *n, int lim) {
  uint32_t kind = kindMask(x->kind[i]); if ((x->flags[i] & F_DEAD) || !(kind & a->kinds) || x->parent[i] < 0) return;
  uint32_t fs = x->foldOff[i], fl = x->foldOff[i + 1] - 1 - fs;
  if (a->el && !(fl > a->el && x->fold[fs + fl - a->el - 1] == '.' && !memcmp(x->fold + fs + fl - a->el, a->ext, a->el))) return;
  int s = base; if (a->nt) s = s / a->nt + (int)(200 * (a->total > fl ? fl : a->total) / (fl ? fl : 1));
  uint32_t age = a->now > x->mtime[i] ? a->now - x->mtime[i] : 0;
  s += age < 86400 ? 70 : age < 604800 ? 50 : age < 2592000 ? 30 : age < 31536000 ? 10 : 0;
  if (!a->nt) s += (int)(x->mtime[i] / 600 - 2000000);           // no words: newest first
  s -= x->noise[i] == 2 ? 650 : x->noise[i] == 1 ? 450 : 0; s -= 5 * (x->depth[i] < 20 ? x->depth[i] : 20); s += kind == CS_APP ? 150 : kind == CS_FOLDER ? 25 : 0;
  if (x->boost[i]) s += 5 * x->boost[i]; else s -= kind == CS_CODE ? 220 : kind == CS_OTHER ? 120 : 0;   // never opened by the user
  heap_put(h, n, lim, (CSHit){(int32_t)i, s});
}
// Single-pass exact match for one-word queries: streams hits directly into cand and the heap without an n-byte quality array.
static void match_exact_one(CSIndex *x, const char *t, size_t l, uint32_t lo, uint32_t hi, const Ask *ask, uint32_t *cand, uint32_t *wp, CSHit *heap, int *cnt, int lim) {
  const char *base = x->fold, *p = base + x->foldOff[lo], *end = base + x->foldOff[hi]; uint32_t i = lo, w = *wp;
  int32_t cur = -1; uint8_t best = 0;
  while (p < end) {
    const char *h = find(p, end, t, l); if (!h || h + l > end) break;
    uint32_t off = (uint32_t)(h - base);
    if (off >= x->foldOff[i + 1]) {
      uint32_t step = 1, a = i + 1; while (a + step < hi && x->foldOff[a + step] <= off) { a += step; step *= 2; }
      uint32_t b = a + step < hi ? a + step : hi; while (a + 1 < b) { uint32_t m = (a + b) / 2; if (x->foldOff[m] <= off) a = m; else b = m; } i = a;
    }
    uint32_t s = x->foldOff[i], e = x->foldOff[i + 1] - 1; uint8_t v;
    if (off == s) {
      if (off + l == e) v = Q_EXACT; else if (h[l] == '.' && !memchr(h + l + 1, '.', e - off - l - 1)) v = Q_STEM; else v = Q_PREFIX;
    } else v = !alnumb((uint8_t)h[-1]) ? Q_WORD : Q_SUB;
    if ((int32_t)i != cur) {
      if (cur >= 0) { cand[w++] = (uint32_t)cur; consider(x, ask, (uint32_t)cur, points[best], heap, cnt, lim); }
      cur = (int32_t)i; best = v;
    } else if (v > best) best = v;
    p = v >= Q_PREFIX ? base + e + 1 : h + 1;
  }
  if (cur >= 0) { cand[w++] = (uint32_t)cur; consider(x, ask, (uint32_t)cur, points[best], heap, cnt, lim); }
  *wp = w;
}
static uint8_t quality(CSIndex *x, uint32_t i, const char *t, size_t l) {
  const char *b = x->fold + x->foldOff[i], *end = x->fold + x->foldOff[i + 1] - 1; uint8_t best = Q_NONE;
  for (const char *p = b; p + l <= end; p++) {
    if (*p != t[0] || memcmp(p, t, l)) continue;
    if (p == b) return p + l == end ? Q_EXACT : p[l] == '.' && !memchr(p + l + 1, '.', (size_t)(end - p) - l - 1) ? Q_STEM : Q_PREFIX;
    if (!alnumb((uint8_t)p[-1])) return Q_WORD; best = Q_SUB;
  }
  return best;
}
enum { P = 16 };
static int gather(CSHit *heaps, const int *cnt, int parts, int limit, CSHit *out) {
  if (parts == 1) { int k = cnt[0]; qsort(heaps, k, sizeof(CSHit), cmpHit); if (k > limit) k = limit; memcpy(out, heaps, sizeof(CSHit) * k); return k; }
  CSHit *all = malloc(sizeof(CSHit) * (size_t)limit * parts); int k = 0; for (int c = 0; c < parts; c++) for (int j = 0; j < cnt[c]; j++) all[k++] = heaps[(size_t)limit * c + j];
  qsort(all, k, sizeof(CSHit), cmpHit); if (k > limit) k = limit; memcpy(out, all, sizeof(CSHit) * k); free(all); return k;
}
// One word. Every name matching "tele" also matched "tel", so the next letter only re-checks the previous matches. Caller holds cm.
static int search_one(CSIndex *x, const char *t, size_t l, const Ask *ask, CSHit *out, int limit) {
  uint32_t n = x->n; if (x->ccap < n) { x->ccap = n + n / 8; x->cand = xr(x->cand, (size_t)x->ccap * 4); }
  bool narrow = x->cl && l >= x->cl && !memcmp(x->ctok, t, x->cl) && x->cbase <= n;
  if (narrow) for (uint32_t i = x->cbase; i < n; i++) x->cand[x->cn++] = i;
  uint32_t span = narrow ? x->cn : n, *cand = x->cand; int parts = span < 16384 ? 1 : P; uint32_t step = span / parts + 1;
  CSHit *heaps = malloc(sizeof(CSHit) * (size_t)limit * parts); int cnt[P] = {0}; uint32_t kept[P] = {0}; int *cntp = cnt; uint32_t *kp = kept;
  void (^part)(size_t) = ^(size_t c) {
    uint32_t lo = (uint32_t)c * step, hi = lo + step < span ? lo + step : span, w = lo; if (lo >= hi) return; CSHit *h = heaps + (size_t)limit * c;
    if (narrow) { for (uint32_t k = lo; k < hi; k++) { uint32_t i = cand[k]; uint8_t v = quality(x, i, t, l); if (v) { cand[w++] = i; consider(x, ask, i, points[v], h, &cntp[c], limit); } } }
    else match_exact_one(x, t, l, lo, hi, ask, cand, &w, h, &cntp[c], limit);
    kp[c] = w - lo;
  };
  if (parts == 1) part(0); else dispatch_apply(parts, DISPATCH_APPLY_AUTO, part);   // as urgent as whoever asked
  uint32_t w = 0; for (int c = 0; c < parts; c++) if (kept[c]) { memmove(cand + w, cand + (size_t)c * step, (size_t)kept[c] * 4); w += kept[c]; }
  x->cn = w; x->cbase = n; x->cl = l; memcpy(x->ctok, t, l);
  int k = gather(heaps, cnt, parts, limit, out); free(heaps); return k;
}
int cs_search(CSIndex *x, const char *const *tok, int nt, uint32_t kinds, const char *ext, bool fuzzy, CSHit *out, int limit) {
  if (nt > 8) nt = 8; if (limit < 1 || !x->n) return 0;
  uint32_t n = x->n; size_t tlv[8], *tl = tlv, total = 0; for (int t = 0; t < nt; t++) total += tl[t] = strlen(tok[t]);
  Ask askv = {kinds, (uint32_t)time(NULL), ext, ext ? strlen(ext) : 0, total, nt}, *ask = &askv;
  if (nt == 1 && !fuzzy && tl[0] > 0 && tl[0] < sizeof x->ctok) { pthread_mutex_lock(&x->cm); int k = search_one(x, tok[0], tl[0], ask, out, limit); pthread_mutex_unlock(&x->cm); return k; }
  int parts = n < 16384 ? 1 : P; uint32_t step = n / parts + 1;
  uint8_t *q = NULL, *own = NULL, *acc = NULL; uint8_t full = (uint8_t)((1u << nt) - 1);
  if (nt > 0) {
    q = calloc((size_t)n * nt, 1); own = malloc(n);
    void (^matchPart)(size_t) = ^(size_t c) {
      uint32_t lo = (uint32_t)c * step, hi = lo + step < n ? lo + step : n; if (lo >= hi) return;
      for (int t = 0; t < nt; t++) { uint8_t *qt = q + (size_t)n * t; if (tl[t]) match_exact(x, tok[t], tl[t], lo, hi, qt); if (fuzzy && tl[t] >= 5) match_fuzzy(x, tok[t], tl[t], lo, hi, qt); }
      memset(own + lo, 0, hi - lo); for (int t = 0; t < nt; t++) { const uint8_t *qt = q + (size_t)n * t; uint8_t bit = (uint8_t)(1u << t); for (uint32_t i = lo; i < hi; i++) own[i] |= qt[i] ? bit : 0; }
    };
    if (parts == 1) matchPart(0); else dispatch_apply(parts, DISPATCH_APPLY_AUTO, matchPart);
    if (nt > 1) {   // words found in parent folders count too; only directories pass matches down
      acc = malloc(n); for (uint32_t k = 0; k < x->nd; k++) { int32_t d = x->dirs[k], p = x->parent[d]; acc[d] = own[d] | (p >= 0 ? acc[p] : 0); }
    }
  }
  CSHit *heaps = malloc(sizeof(CSHit) * (size_t)limit * parts); int cnt[P] = {0}; int *cntp = cnt;
  void (^scorePart)(size_t) = ^(size_t c) {
    uint32_t lo = (uint32_t)c * step, hi = lo + step < n ? lo + step : n; CSHit *h = heaps + (size_t)limit * c;
    if (nt) {
      for (uint32_t i = lo; i < hi;) {
        uint64_t z; if (i + 8 <= hi && (memcpy(&z, own + i, 8), !z)) { i += 8; continue; }
        if (own[i] && (own[i] == full || (acc && x->parent[i] >= 0 && (own[i] | acc[x->parent[i]]) == full))) {
          int s = 0; for (int t = 0; t < nt; t++) { uint8_t v = q[(size_t)n * t + i]; s += v ? points[v] : 60; }
          consider(x, ask, i, s, h, &cntp[c], limit);
        }
        i++;
      }
    } else {
      for (uint32_t i = lo; i < hi; i++) consider(x, ask, i, 0, h, &cntp[c], limit);
    }
  };
  if (parts == 1) scorePart(0); else dispatch_apply(parts, DISPATCH_APPLY_AUTO, scorePart);
  int k = gather(heaps, cnt, parts, limit, out); free(heaps); free(q); free(own); free(acc); return k;
}
int32_t cs_collect_clean(CSIndex *x, uint32_t kinds, int32_t *out, int32_t limit) {
  int32_t k = 0;
  for (uint32_t i = 0; i < x->n && k < limit; i++) {
    if ((x->flags[i] & (F_DEAD | F_DIR)) || !x->size[i] || !(kindMask(x->kind[i]) & kinds)) continue;
    int32_t p = x->parent[i]; if (p < 0 || x->noise[p] != 0) continue;
    out[k++] = (int32_t)i;
  }
  return k;
}
int32_t cs_dir_files(CSIndex *x, const char *dir, uint32_t kinds, int32_t *out, int32_t limit) {
  int32_t d = cs_lookup_nolock(x, dir); if (d < 0 || !(x->flags[d] & F_DIR)) return 0;
  int32_t k = 0;
  for (int32_t c = x->first[d]; c >= 0 && k < limit; c = x->next[c]) {
    if ((x->flags[c] & (F_DEAD | F_DIR)) || !x->size[c] || !(kindMask(x->kind[c]) & kinds)) continue;
    out[k++] = c;
  }
  return k;
}

// ---- snapshot -----------------------------------------------------------
typedef struct { char magic[8]; uint32_t n, dead; uint64_t rawLen, foldLen; } Head;
bool cs_save(CSIndex *x, const char *file) {
  char tmp[MAXPATH]; snprintf(tmp, sizeof tmp, "%s.tmp", file); int fd = open(tmp, O_CREAT | O_TRUNC | O_WRONLY, 0600); if (fd < 0) return false; FILE *f = fdopen(fd, "wb");
  cs_rdlock(x); Head h = {"BLINKv2", x->n, x->dead, x->rawLen, x->foldLen}; bool ok = fwrite(&h, sizeof h, 1, f) == 1; size_t n = x->n;
#define W(p, c) ok = ok && fwrite(p, sizeof *(p), c, f) == (c)
  W(x->rawOff, n + 1); W(x->foldOff, n + 1); W(x->mtime, n); W(x->parent, n); W(x->first, n); W(x->next, n); W(x->size, n); W(x->kind, n); W(x->flags, n); W(x->noise, n); W(x->boost, n); W(x->depth, n); W(x->raw, x->rawLen); W(x->fold, x->foldLen);
  cs_unlock(x); ok = !fclose(f) && ok; if (ok) ok = !rename(tmp, file); else unlink(tmp); return ok;
}
CSIndex *cs_load(const char *file) {
  FILE *f = fopen(file, "rb"); if (!f) return NULL; Head h; struct stat st; fstat(fileno(f), &st);
  bool ok = fread(&h, sizeof h, 1, f) == 1 && !memcmp(h.magic, "BLINKv2", 8) && h.n > 0 && h.n < 1u << 28;
  if (ok) ok = (uint64_t)st.st_size == sizeof h + 8ull * (h.n + 1ull) + (uint64_t)h.n * (4 * 4 + 8 + 1 + 4) + h.rawLen + h.foldLen;
  if (!ok) { fclose(f); return NULL; }
  CSIndex *x = cs_new(); grow(x, h.n); size_t n = x->n = h.n; x->dead = h.dead; x->rawLen = h.rawLen; x->foldLen = h.foldLen; x->rawCap = h.rawLen + 64; x->foldCap = h.foldLen + 128; x->raw = xr(x->raw, x->rawCap); x->fold = xr(x->fold, x->foldCap);
#define R(p, c) ok = ok && fread(p, sizeof *(p), c, f) == (c)
  R(x->rawOff, n + 1); R(x->foldOff, n + 1); R(x->mtime, n); R(x->parent, n); R(x->first, n); R(x->next, n); R(x->size, n); R(x->kind, n); R(x->flags, n); R(x->noise, n); R(x->boost, n); R(x->depth, n); R(x->raw, x->rawLen); R(x->fold, x->foldLen);
  fclose(f); if (!ok) { cs_free(x); return NULL; } rehash(x, (uint32_t)n); for (uint32_t i = 0; i < n; i++) if (x->flags[i] & F_DIR) add_dir(x, (int32_t)i);
  shrink(x);
  return x;
}
