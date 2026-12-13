#include "layer_cache.h"
#include <math.h>
#include <stdlib.h>

/* Keep hot lookups independent of painter order. The LRU contains exactly
 * the textures charged to the byte budget. The frame pins textures referenced
 * by its markers before admitting new ones, since the runtime may have omitted
 * those markers' cached children already. */
enum { CACHE_BUCKETS = 521, CACHE_MAX_TARGETS = 1024 };
typedef struct Entry {
    struct Entry *newer, *older, *next_hash;
    RuneGLCachedLayer id;
    GLuint texture, framebuffer;
    GLenum format;
    RuneGLCachedTexture tile;
    uint64_t bytes, pinned_frame;
} Entry;

struct RuneLayerCache {
    const RuneGLAPI *gl;
    Entry *newest, *oldest, *buckets[CACHE_BUCKETS];
    GLuint read_fbo, write_fbo;
    uint64_t budget, frame, reserved_bytes;
    size_t reserved_targets;
    RuneGLLayerCacheStats stats;
};

static uint64_t unpack_key(const float lanes[4]) {
    uint64_t result = 0;
    for (int i = 0; i < 4; i++) {
        uint64_t lane = (uint64_t)roundf(fminf(65535, fmaxf(0, lanes[i])));
        result |= lane << (16 * i);
    }
    return result;
}

RuneGLCachedLayer rune_cache_key(const float *p) {
    return (RuneGLCachedLayer){unpack_key(p + 4), unpack_key(p + 20)};
}

static unsigned int bucket(uint64_t key) {
    return (unsigned int)(key % CACHE_BUCKETS);
}

static Entry *find_key(const RuneLayerCache *cache, uint64_t key) {
    for (Entry *e = cache->buckets[bucket(key)]; e; e = e->next_hash)
        if (e->id.key == key && !e->tile.tile_size) return e;
    return NULL;
}

static void unlink_lru(RuneLayerCache *cache, Entry *e) {
    if (e->newer) e->newer->older = e->older; else cache->newest = e->older;
    if (e->older) e->older->newer = e->newer; else cache->oldest = e->newer;
}

static void mark_newest(RuneLayerCache *cache, Entry *e) {
    e->older = cache->newest;
    e->newer = NULL;
    if (e->older) e->older->newer = e; else cache->oldest = e;
    cache->newest = e;
}

static void evict(RuneLayerCache *cache, Entry *e) {
    Entry **link = &cache->buckets[bucket(e->id.key)];
    while (*link != e) link = &(*link)->next_hash;
    *link = e->next_hash;
    unlink_lru(cache, e);
    if (e->framebuffer) cache->gl->DeleteFramebuffers(1, &e->framebuffer);
    if (e->texture) cache->gl->DeleteTextures(1, &e->texture);
    cache->stats.bytes -= e->bytes;
    cache->stats.count--;
    cache->stats.evictions++;
    cache->stats.generation++;
    free(e);
}

RuneLayerCache *rune_cache_create(const RuneGLAPI *gl) {
    RuneLayerCache *cache = calloc(1, sizeof(*cache));
    if (cache) { cache->gl = gl; cache->budget = 32u * 1024u * 1024u; }
    return cache;
}

void rune_cache_rest(RuneLayerCache *cache) {
    rune_cache_trim_unused(cache, 1);
}

void rune_cache_trim_unused(RuneLayerCache *cache, uint64_t grace_frames) {
    for (Entry *entry = cache->oldest; entry;) {
        Entry *next = entry->newer;
        if (cache->frame - entry->pinned_frame >= grace_frames) evict(cache, entry);
        entry = next;
    }
}

void rune_cache_remove(RuneLayerCache *cache, RuneGLCachedLayer layer) {
    for (Entry *entry = cache->buckets[bucket(layer.key)]; entry;) {
        Entry *next = entry->next_hash;
        if (entry->id.key == layer.key && entry->id.signature == layer.signature) evict(cache, entry);
        entry = next;
    }
}

void rune_cache_clear(RuneLayerCache *cache) {
    while (cache->oldest) evict(cache, cache->oldest);
}

void rune_cache_destroy(RuneLayerCache *cache) {
    if (!cache) return;
    rune_cache_clear(cache);
    cache->gl->DeleteFramebuffers(1, &cache->read_fbo);
    cache->gl->DeleteFramebuffers(1, &cache->write_fbo);
    free(cache);
}

void rune_cache_budget(RuneLayerCache *cache, uint64_t bytes) {
    cache->budget = bytes;
    while (cache->stats.bytes > bytes) evict(cache, cache->oldest);
}

RuneGLLayerCacheStats rune_cache_stats(const RuneLayerCache *cache) { return cache->stats; }
uint64_t rune_cache_budget_bytes(const RuneLayerCache *cache) { return cache->budget; }

int rune_cache_contains(const RuneLayerCache *cache, RuneGLCachedLayer id) {
    Entry *e = find_key(cache, id.key);
    return e && e->id.signature == id.signature;
}

size_t rune_cache_entries(const RuneLayerCache *cache, RuneGLCachedLayer *out, size_t capacity) {
    size_t count = 0;
    for (Entry *e = cache->newest; e; e = e->older) {
        if (e->tile.tile_size) continue;
        if (out && count < capacity) out[count] = e->id;
        ++count;
    }
    return count;
}

size_t rune_cache_textures(const RuneLayerCache *cache, RuneGLCachedTexture *out, size_t capacity) {
    size_t count = 0;
    for (Entry *e = cache->newest; e; e = e->older) {
        if (out && count < capacity) {
            out[count] = e->tile;
            out[count].id = e->id;
            out[count].bytes = e->bytes;
        }
        ++count;
    }
    return count;
}

void rune_cache_begin(RuneLayerCache *cache) {
    cache->frame++;
    cache->stats.passes = 0;
    cache->reserved_bytes = 0;
    cache->reserved_targets = 0;
}

int rune_cache_pin(RuneLayerCache *cache, RuneGLCachedLayer id) {
    Entry *e = find_key(cache, id.key);
    if (!e || e->id.signature != id.signature) return 0;
    e->pinned_frame = cache->frame;
    return 1;
}

GLuint rune_cache_lookup(RuneLayerCache *cache, RuneGLCachedLayer id) {
    Entry *e = find_key(cache, id.key);
    if (!e || e->id.signature != id.signature) {
        cache->stats.misses++;
        return 0;
    }
    unlink_lru(cache, e);
    mark_newest(cache, e);
    cache->stats.hits++;
    return e->texture;
}

void rune_cache_record_pass(RuneLayerCache *cache) { cache->stats.passes++; }

static GLuint copy_region(RuneLayerCache *cache, GLenum format, GLuint source,
                          int x, int y, int width, int height) {
    const RuneGLAPI *gl = cache->gl;
    if (!cache->read_fbo) gl->GenFramebuffers(1, &cache->read_fbo);
    if (!cache->write_fbo) gl->GenFramebuffers(1, &cache->write_fbo);
    GLuint texture = 0;
    gl->GenTextures(1, &texture);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, texture);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl->TexImage2D(GL_TEXTURE_2D, 0, (GLint)format, width, height, 0, GL_RGBA,
                   format == GL_RGBA16F ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE, NULL);
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, cache->read_fbo);
    gl->FramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, source, 0);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, cache->write_fbo);
    gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
    int complete = gl->CheckFramebufferStatus(GL_READ_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE &&
                   gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
    if (complete) {
        gl->Disable(GL_SCISSOR_TEST);
        gl->BlitFramebuffer(x, y, x + width, y + height, 0, 0, width, height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    }
    gl->FramebufferTexture2D(GL_READ_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0);
    gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0);
    if (!complete) { gl->DeleteTextures(1, &texture); return 0; }
    cache->stats.target_allocations++;
    return texture;
}

/* A layer can move between whole-texture and tiled storage. Drop its old
 * representation as a unit, without touching a marker pinned earlier in
 * this frame. Only the textures in the current grid can certify residency. */
static int same_grid(const Entry *entry, RuneGLCachedTexture tile, GLenum format) {
    RuneGLCachedTexture old = entry->tile;
    return entry->id.signature == tile.id.signature && entry->format == format &&
        old.tile_size == tile.tile_size && old.layer_width == tile.layer_width &&
        old.layer_height == tile.layer_height;
}

static Entry *find_tile(const RuneLayerCache *cache, RuneGLCachedTexture tile, GLenum format) {
    for (Entry *e = cache->buckets[bucket(tile.id.key)]; e; e = e->next_hash) {
        if (e->id.key == tile.id.key && same_grid(e, tile, format) &&
            e->tile.col == tile.col && e->tile.row == tile.row &&
            e->tile.width == tile.width && e->tile.height == tile.height) return e;
    }
    return NULL;
}

static uint32_t side(uint32_t length) { return (length + 63u) & ~63u; }
static uint64_t tile_bytes(RuneGLCachedTexture tile, GLenum format) {
    return (uint64_t)side(tile.width) * side(tile.height) * (format == GL_RGBA16F ? 8u : 4u);
}

void rune_cache_reserve_tiles(RuneLayerCache *cache, const RuneGLTileJob *jobs, size_t count, GLenum format) {
    for (size_t i = 0; i < count; ++i) {
        RuneGLCachedTexture tile = jobs[i].texture;
        Entry *hit = find_tile(cache, tile, format);
        if (hit) {
            hit->pinned_frame = cache->frame;
        } else {
            cache->reserved_bytes += tile_bytes(tile, format);
            cache->reserved_targets++;
        }
    }
}

/* If eviction will free an exact bucket, move its texture and framebuffer
 * directly to the incoming tile. Steady scrolling allocates no new storage
 * once the budget has filled with like-sized targets. */
static void recycle(RuneLayerCache *cache, Entry *e, Entry *replacement) {
    if (replacement && !replacement->texture && e->framebuffer &&
        e->format == replacement->format && side(e->tile.width) == side(replacement->tile.width) &&
        side(e->tile.height) == side(replacement->tile.height)) {
        replacement->texture = e->texture;
        replacement->framebuffer = e->framebuffer;
        e->texture = e->framebuffer = 0;
    }
    evict(cache, e);
}

static int make_room(RuneLayerCache *cache, RuneGLCachedLayer id, uint64_t bytes, Entry *incoming) {
    if (cache->reserved_bytes > cache->budget || bytes > cache->budget - cache->reserved_bytes ||
        cache->reserved_targets >= CACHE_MAX_TARGETS) return 0;
    uint64_t limit = cache->budget - cache->reserved_bytes - bytes;
    for (Entry *e = cache->buckets[bucket(id.key)]; e;) {
        Entry *next = e->next_hash;
        if (e->id.key == id.key && (!incoming || !same_grid(e, incoming->tile, incoming->format))) {
            if (e->pinned_frame == cache->frame) return 0;
            recycle(cache, e, incoming);
        }
        e = next;
    }
    Entry *candidate = cache->oldest;
    while (cache->stats.bytes > limit || cache->stats.count >= CACHE_MAX_TARGETS - cache->reserved_targets) {
        while (candidate && candidate->pinned_frame == cache->frame) candidate = candidate->newer;
        if (!candidate) return 0;
        Entry *next = candidate->newer;
        recycle(cache, candidate, incoming);
        candidate = next;
    }
    return 1;
}

static void insert(RuneLayerCache *cache, Entry *e) {
    e->pinned_frame = cache->frame;
    unsigned int index = bucket(e->id.key);
    e->next_hash = cache->buckets[index];
    cache->buckets[index] = e;
    mark_newest(cache, e);
    cache->stats.allocations++;
    cache->stats.generation++;
    cache->stats.count++;
    cache->stats.bytes += e->bytes;
}

GLuint rune_cache_tile(RuneLayerCache *cache, RuneGLCachedTexture tile, GLenum format,
                       GLuint *framebuffer, int *hit) {
    if (tile.tile_size == 0 || tile.tile_size > 512 || tile.tile_size % 64 ||
        tile.width == 0 || tile.width > tile.tile_size || tile.height == 0 || tile.height > tile.tile_size)
        return 0;
    Entry *e = find_tile(cache, tile, format);
    *hit = e != NULL;
    if (e) {
        unlink_lru(cache, e);
        mark_newest(cache, e);
        e->pinned_frame = cache->frame;
        cache->stats.hits++;
        *framebuffer = e->framebuffer;
        return e->texture;
    }
    cache->stats.misses++;
    const uint64_t bytes = tile_bytes(tile, format);
    if (!cache->reserved_targets || cache->reserved_bytes < bytes) return 0;
    cache->reserved_targets--;
    cache->reserved_bytes -= bytes;
    e = calloc(1, sizeof(*e));
    if (!e) return 0;
    e->id = tile.id;
    e->tile = tile;
    e->bytes = bytes;
    e->format = format;
    const RuneGLAPI *gl = cache->gl;
    if (!make_room(cache, tile.id, bytes, e)) goto fail;
    if (!e->texture) {
        gl->GenTextures(1, &e->texture);
        gl->GenFramebuffers(1, &e->framebuffer);
        if (!e->texture || !e->framebuffer) goto fail;
        gl->ActiveTexture(GL_TEXTURE0);
        gl->BindTexture(GL_TEXTURE_2D, e->texture);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        gl->TexImage2D(GL_TEXTURE_2D, 0, (GLint)format, (GLsizei)side(tile.width), (GLsizei)side(tile.height),
                       0, GL_RGBA, format == GL_RGBA16F ? GL_HALF_FLOAT : GL_UNSIGNED_BYTE, NULL);
        gl->BindFramebuffer(GL_FRAMEBUFFER, e->framebuffer);
        gl->FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, e->texture, 0);
        if (gl->CheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) goto fail;
        cache->stats.target_allocations++;
    }
    insert(cache, e);
    *framebuffer = e->framebuffer;
    return e->texture;
fail:
    if (e->framebuffer) gl->DeleteFramebuffers(1, &e->framebuffer);
    if (e->texture) gl->DeleteTextures(1, &e->texture);
    free(e);
    return 0;
}

int rune_cache_store(RuneLayerCache *cache, RuneGLCachedLayer id, GLenum format, GLuint source,
                     int x, int y, int width, int height, int adopt) {
    if (width <= 0 || height <= 0) return 0;
    const uint64_t bytes = (uint64_t)width * (uint64_t)height * (format == GL_RGBA16F ? 8u : 4u);
    if (!make_room(cache, id, bytes, NULL)) return 0;
    Entry *e = calloc(1, sizeof(*e));
    if (!e) return 0;
    e->texture = adopt ? source : copy_region(cache, format, source, x, y, width, height);
    if (!e->texture) { free(e); return 0; }
    e->id = id;
    e->bytes = bytes;
    e->format = format;
    insert(cache, e);
    return 1;
}
