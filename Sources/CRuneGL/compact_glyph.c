#include "compact_glyph.h"
#include <limits.h>
#include <stdio.h>
#include <string.h>

enum { glyph_stride = 24, style_stride = 64, styles_per_block = 64, block_bytes = 4096 };
_Static_assert(sizeof(RuneGLCompactRun) == 20, "Compact run records must be packed UInt32 words");

int rune_compact_adopt(const RuneGLAPI *gl, RuneGLCompact *c, int lcd, GLuint program,
                       char *error, size_t capacity) {
    RuneGLCompactProgram *p = lcd ? &c->lcd : &c->gray;
    if (!program) return 0;
    if (p->program) {
        gl->DeleteProgram(program);
        return 1;
    }
    GLint alignment = 0;
    gl->GetIntegerv(GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT, &alignment);
    if (alignment <= 0 || block_bytes % alignment != 0) {
        gl->DeleteProgram(program);
        return 0;
    }
    p->program = program;
    p->viewport = gl->GetUniformLocation(p->program, "uViewport");
    p->origin = gl->GetUniformLocation(p->program, "uOrigin");
    p->srgb = gl->GetUniformLocation(p->program, "uSRGBBlend");
    p->layer = gl->GetUniformLocation(p->program, "uInLayer");
    p->fade_stops = gl->GetUniformLocation(p->program, "uFadeStops");
    GLuint block = gl->GetUniformBlockIndex(p->program, "GlyphStyleBlock");
    GLint atlas = gl->GetUniformLocation(p->program, "uGlyphAtlas");
    if (p->viewport < 0 || p->origin < 0 || (!lcd && p->srgb < 0) || p->layer < 0 ||
        block == UINT_MAX || atlas < 0) {
        if (error && capacity) snprintf(error, capacity, "Invalid compact glyph shader interface");
        gl->DeleteProgram(p->program);
        *p = (RuneGLCompactProgram){0};
        return 0;
    }
    gl->UseProgram(p->program);
    gl->UniformBlockBinding(p->program, block, 0);
    gl->Uniform1i(atlas, 0);
    if (c->vao) return 1;
    gl->GenVertexArrays(1, &c->vao);
    if (!c->vao) {
        rune_compact_destroy(gl, c);
        return 0;
    }
    gl->BindVertexArray(c->vao);
    for (GLuint slot = 0; slot < 3; slot++) {
        gl->EnableVertexAttribArray(slot);
        gl->VertexAttribDivisor(slot, 1);
    }
    gl->BindVertexArray(0);
    return 1;
}

void rune_compact_free_buffers(const RuneGLAPI *gl, RuneGLCompact *c) {
    /* Retain names referenced by the VAO. Releasing the backing stores
     * also gives back memory if the renderer immediately enters rest. */
    if (c->vertices && c->vertex_capacity) {
        gl->BindBuffer(GL_ARRAY_BUFFER, c->vertices);
        gl->BufferData(GL_ARRAY_BUFFER, 0, NULL, GL_STREAM_DRAW);
    }
    if (c->styles && c->style_capacity) {
        gl->BindBuffer(GL_UNIFORM_BUFFER, c->styles);
        gl->BufferData(GL_UNIFORM_BUFFER, 0, NULL, GL_STREAM_DRAW);
    }
    c->vertex_capacity = c->style_capacity = 0;
}

void rune_compact_destroy(const RuneGLAPI *gl, RuneGLCompact *c) {
    if (c->vao) gl->DeleteVertexArrays(1, &c->vao);
    if (c->vertices) gl->DeleteBuffers(1, &c->vertices);
    if (c->styles) gl->DeleteBuffers(1, &c->styles);
    if (c->gray.program) gl->DeleteProgram(c->gray.program);
    if (c->lcd.program) gl->DeleteProgram(c->lcd.program);
    memset(c, 0, sizeof(*c));
}

/* Check the borrowed ranges before any upload. The shader clamps its index
 * within the bound block and never reads outside an allocated style block. */
int rune_compact_set(RuneGLCompact *c, const RuneGLCompactInput *input) {
    c->input = (RuneGLCompactInput){0};
    if (!input) return 1;
    if (!c->gray.program || !input->runs || !input->run_count || !input->style_count ||
        input->wide_count > INT_MAX || input->run_count > input->wide_count ||
        input->vertex_count > input->wide_count || input->vertex_count > PTRDIFF_MAX / glyph_stride - 256 ||
        input->style_count > PTRDIFF_MAX / style_stride - styles_per_block ||
        input->vertex_first > input->vertex_count ||
        input->vertex_length > input->vertex_count - input->vertex_first ||
        (input->vertex_length && !input->vertices) ||
        input->style_span_count > input->style_count ||
        (input->style_span_count && (!input->style_spans || !input->styles))) return 0;
    const RuneGLCompactRun *runs = input->runs;
    size_t end = 0, packed = 0;
    for (size_t i = 0; i < input->run_count; ++i) {
        const RuneGLCompactRun r = runs[i];
        if (r.first < end || r.end <= r.first || r.end > input->wide_count ||
            r.vertex != packed || ((r.block & RUNE_COMPACT_LCD) && !c->lcd.program) ||
            (r.block & RUNE_COMPACT_BLOCK) > (input->style_count - 1) / styles_per_block) return 0;
        packed += r.end - r.first;
        end = r.end;
    }
    if (packed != input->vertex_count) return 0;
    int full = c->vertex_capacity < input->vertex_count || c->style_capacity < input->style_count;
    if (full && (input->vertex_first || input->vertex_length != input->vertex_count)) return 0;
    end = 0;
    for (size_t i = 0; i < input->style_span_count; ++i) {
        size_t start = input->style_spans[2*i], count = input->style_spans[2*i + 1];
        if (!count || start < end || start > input->style_count || count > input->style_count - start ||
            (full && start != end)) return 0;
        end = start + count;
    }
    if (full && end != input->style_count) return 0;
    c->input = *input;
    return 1;
}

static void ensure_capacity(const RuneGLAPI *gl, GLenum target, GLuint *buffer, size_t *capacity,
                            size_t items, size_t stride, size_t minimum) {
    if (!*buffer) gl->GenBuffers(1, buffer);
    gl->BindBuffer(target, *buffer);
    if (*capacity >= items) return;
    size_t cap = *capacity ? *capacity : minimum;
    while (cap < items && cap <= (size_t)PTRDIFF_MAX / stride / 2) cap *= 2;
    if (cap < items) cap = ((items + minimum - 1) / minimum) * minimum;
    gl->BufferData(target, (GLsizeiptr)(cap * stride), NULL, GL_STREAM_DRAW);
    *capacity = cap;
}

void rune_compact_upload(const RuneGLAPI *gl, RuneGLCompact *c) {
    const RuneGLCompactInput *in = &c->input;
    if (!in->run_count) return;
    ensure_capacity(gl, GL_ARRAY_BUFFER, &c->vertices, &c->vertex_capacity,
                    in->vertex_count, glyph_stride, 256);
    if (in->vertex_length) {
        const size_t off = in->vertex_first * glyph_stride;
        gl->BufferSubData(GL_ARRAY_BUFFER, off, in->vertex_length * glyph_stride,
                          (const uint8_t *)in->vertices + off);
    }
    ensure_capacity(gl, GL_UNIFORM_BUFFER, &c->styles, &c->style_capacity,
                    in->style_count, style_stride, styles_per_block);
    for (size_t i = 0; i < in->style_span_count; ++i) {
        size_t off = in->style_spans[2*i] * (size_t)style_stride;
        size_t len = in->style_spans[2*i + 1] * (size_t)style_stride;
        gl->BufferSubData(GL_UNIFORM_BUFFER, off, len, (const uint8_t *)in->styles + off);
    }
}

size_t rune_compact_first(const RuneGLCompact *c, size_t start) {
    const RuneGLCompactRun *runs = c->input.runs;
    size_t lo = 0, hi = c->input.run_count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (runs[mid].end <= start) lo = mid + 1;
        else hi = mid;
    }
    return lo;
}

/* Keep in sync with CompactGlyph.shouldCoalesceWideSpan. The C renderer
   also chooses full-buffer writes when the active stream slot changes. */
static int compact_coalesce(const RuneGLCompact *c, size_t start, size_t end, size_t index) {
    const size_t length = end - start;
    if (length < 512 || c->input.run_count - index < 4) return 0;
    const size_t limit = length / 4 < 256 ? length / 4 : 256;
    const RuneGLCompactRun *runs = c->input.runs;
    size_t cursor = start, fragments = 0, holes = 0, skipped = 0;
    for (; index < c->input.run_count && runs[index].first < end; ++index) {
        const size_t first = runs[index].first > cursor ? runs[index].first : cursor;
        const size_t last = runs[index].end < end ? runs[index].end : end;
        if (first >= last) continue;
        fragments += first > cursor;
        holes++;
        skipped += last - first;
        if (skipped > limit) return 0;
        cursor = last;
    }
    fragments += cursor < end;
    return holes >= 4 && fragments >= 4;
}

void rune_compact_write_wide(const RuneGLAPI *gl, const RuneGLCompact *c, const void *instances,
                            size_t first, size_t length) {
    const RuneGLCompactRun *runs = c->input.runs;
    const uint8_t *bytes = instances;
    size_t end = first + length;
    const size_t index = rune_compact_first(c, first);
    if (compact_coalesce(c, first, end, index)) {
        gl->BufferSubData(GL_ARRAY_BUFFER, first * 128, length * 128, bytes + first * 128);
        return;
    }
    for (size_t i = index; i < c->input.run_count && runs[i].first < end; ++i) {
        if (runs[i].first > first)
            gl->BufferSubData(GL_ARRAY_BUFFER, first * 128, (runs[i].first - first) * 128, bytes + first * 128);
        first = runs[i].end;
    }
    if (first < end) gl->BufferSubData(GL_ARRAY_BUFFER, first * 128, (end - first) * 128, bytes + first * 128);
}

void rune_compact_draw(const RuneGLAPI *gl, const RuneGLCompact *c, const RuneGLCompactRun *run,
                      size_t first, size_t end, int width, int height, int x, int y, int srgb, int layer,
                      const float fade_stops[2]) {
    const RuneGLCompactProgram *p = run->block & RUNE_COMPACT_LCD ? &c->lcd : &c->gray;
    const uintptr_t offset = (run->vertex + first - run->first) * glyph_stride;
    gl->UseProgram(p->program);
    gl->Uniform2f(p->viewport, (float)width, (float)height);
    gl->Uniform2f(p->origin, (float)x, (float)y);
    if (p->srgb >= 0) gl->Uniform1i(p->srgb, srgb);
    gl->Uniform1i(p->layer, layer);
    if (p->fade_stops >= 0) gl->Uniform2f(p->fade_stops, fade_stops[0], fade_stops[1]);
    gl->BindVertexArray(c->vao);
    gl->BindBufferRange(GL_UNIFORM_BUFFER, 0, c->styles, (GLintptr)(run->block & RUNE_COMPACT_BLOCK) * block_bytes, block_bytes);
    gl->BindBuffer(GL_ARRAY_BUFFER, c->vertices);
    gl->VertexAttribPointer(0, 4, GL_FLOAT, GL_FALSE, glyph_stride, (const void *)offset);
    gl->VertexAttribIPointer(1, 2, GL_UNSIGNED_SHORT, glyph_stride, (const void *)(offset + 16));
    gl->VertexAttribIPointer(2, 1, GL_UNSIGNED_INT, glyph_stride, (const void *)(offset + 20));
    rune_gl_note_draw(gl);
    gl->DrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 4, (GLsizei)(end - first));
}
