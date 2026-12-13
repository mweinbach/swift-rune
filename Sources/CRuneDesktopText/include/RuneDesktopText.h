#ifndef RUNE_DESKTOP_TEXT_H
#define RUNE_DESKTOP_TEXT_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

#if !defined(__wasi__) && (defined(_WIN32) || defined(__unix__) || defined(__APPLE__) || defined(__ANDROID__))
#define RUNE_FONT_NATIVE_WORKER 1
// Nonzero transfers context to one detached thread. Failure leaves it with the caller.
int32_t rune_font_start_worker(void (*run)(void *), void *context);
#endif

#if (defined(__linux__) && !defined(__ANDROID__)) || defined(_WIN32)
// The visitor runs synchronously. UTF-8 name and path pointers are borrowed for
// the call. The path may be absent on hosts with non-file-backed font faces.
typedef void (*RuneDesktopFontVisitor)(void *context, const char *family, const char *path,
    uint32_t face_index, float weight, float minimum_weight, float maximum_weight,
    int32_t italic, int32_t monospace);
void rune_desktop_visit_installed_fonts(void *context, RuneDesktopFontVisitor visit);
// Writes a NUL-terminated family name when the host maps this character to an
// available non-.notdef face. Returns the UTF-8 length or zero on a miss.
int32_t rune_desktop_fallback_family(uint32_t scalar, const char *locale, int32_t mono,
    char *family, int32_t capacity);
#endif

#if defined(__linux__) && !defined(__ANDROID__)
// Fontconfig's FC_RGBA value after applying pattern and font defaults.
int32_t rune_fontconfig_rgba(void);
#endif

// A single styled line. Lengths and cursor indices are UTF-8 byte offsets.
// All coordinates are device pixels, x increases right and y increases down.
// The logical origin of the line is its top left, including for RTL text.
typedef struct RuneDesktopLine RuneDesktopLine;
#if defined(_WIN32) || (defined(__linux__) && !defined(__ANDROID__))
// Returns a borrowed feature string valid until the next callback or return
// from apply_families. A null pointer preserves the explicit line features.
typedef const char *(*RuneDesktopFamilyResolver)(void *context, const char *family, float *scale);
void rune_desktop_line_apply_families(RuneDesktopLine *line,
    RuneDesktopFamilyResolver resolve, void *context);
// Synchronously visits the actual fallback family at a UTF-8 offset. The name
// is borrowed for the call only. Missing or empty runs produce no callback.
typedef void (*RuneDesktopFamilyVisitor)(void *context, const char *family);
void rune_desktop_line_family_at(RuneDesktopLine *line, int32_t byte,
    RuneDesktopFamilyVisitor visit, void *context);
#endif
#if defined(_WIN32)
int32_t rune_windows_fallback_family_with_scale(uint32_t scalar, const char *locale, int32_t mono,
    char *family, int32_t capacity, float *scale);
#endif
#if defined(_WIN32)
// Active (0) and idle (1) keep up to 64 warm faces. Hidden (2) always
// retires the loader, preserving registrations and previously shaped lines.
void rune_windows_trim_text_cache(int32_t mode);
uint32_t rune_windows_loader_file_count(void);
int32_t rune_windows_direct_write_available(void);
// UTF-16 offsets into one script run. The caller warms each requested
// language off the frame thread before its first synchronous use.
int32_t rune_windows_dictionary_word_ends(int32_t language, const uint16_t *text,
    int32_t units, int32_t *ends, int32_t reuse);
enum {
    RUNE_WINDOWS_PIXEL_GEOMETRY_FLAT = 0,
    RUNE_WINDOWS_PIXEL_GEOMETRY_RGB = 1,
    RUNE_WINDOWS_PIXEL_GEOMETRY_BGR = 2
};
RuneDesktopLine *rune_windows_line_create(const char *utf8, int32_t length, const char *family,
    float size_px, int32_t weight, int32_t italic, int32_t mono, int32_t direction, int32_t chromium_mask);
RuneDesktopLine *rune_windows_line_create_configured(const char *utf8, int32_t length, const char *family,
    float size_px, int32_t weight, int32_t italic, int32_t mono, int32_t direction, int32_t chromium_mask,
    const char *language, const char *features, const char *variations);
// Extended display-aware line constructor.
// pixel_geometry: RUNE_WINDOWS_PIXEL_GEOMETRY_{FLAT,RGB,BGR}. FLAT forces grayscale 1x1 rasterization
// even when chromium_mask is non-zero (for OLED / HiDPI / non-ClearType displays).
// gamma <= 0 and enhanced_contrast < 0 defer to DirectWrite's default rendering parameters.
RuneDesktopLine *rune_windows_line_create_display(const char *utf8, int32_t length, const char *family,
    float size_px, int32_t weight, int32_t italic, int32_t mono, int32_t direction, int32_t chromium_mask,
    int32_t pixel_geometry, float gamma, float enhanced_contrast,
    const char *language, const char *features, const char *variations);
// Queries effective DirectWrite alpha-blend parameters using IDWriteFactory::CreateCustomRenderingParams
// and IDWriteGlyphRunAnalysis::GetAlphaBlendParams. Any output pointer may be NULL. Returns 1 on success.
int32_t rune_windows_line_blend_params(const RuneDesktopLine *line, float *gamma,
    float *enhanced_contrast, int32_t *pixel_geometry);
// Packed 3x1 ClearType coverage in spatial [left, center, right] subpixel order, with the same
// logical geometry as rune_desktop_line_mask. Matches Rune's 3x-wide R8 atlas ABI for both RGB
// and BGR panels (the compositor applies the BGR swizzle for BGR subpixel mode).
int32_t rune_windows_line_lcd(const RuneDesktopLine *line, int32_t x, int32_t y,
    int32_t width, int32_t height, uint8_t *rgb);
// Same as rune_windows_line_lcd, with optional R<->B channel swap when swap_rb != 0
// (outputs [right, center, left] for callers expecting pre-swizzled BGR channel order).
int32_t rune_windows_line_lcd_ordered(const RuneDesktopLine *line, int32_t x, int32_t y,
    int32_t width, int32_t height, int32_t swap_rb, uint8_t *rgb);
#endif
#if defined(__wasi__)
// Browser raster platform: 0 other/standalone, 1 desktop Mac, 2 iOS/iPadOS, 3 Windows.
int32_t rune_browser_text_platform(void);
// As rune_desktop_line_cell, with magnitude 2 for a grapheme painted by a registered face.
int32_t rune_browser_ink_cell(const RuneDesktopLine *line, int32_t start, int32_t end,
    float *left, float *advance);
// Fill selection geometry for authored graphemes of a single native line in one host call.
// The caller supplies byte ranges. Collapsed caret positions can differ from selection edges.
typedef struct {
    int32_t start, end;
    float left, advance, caret, end_caret;
    int32_t direction;
} RuneBrowserCell;
void rune_browser_line_cells(const RuneDesktopLine *line, RuneBrowserCell *cells, int32_t count,
    int32_t report_source);
// Canvas font smoothing can change the R8 coverage with the opaque sRGB foreground.
int32_t rune_browser_line_fixed_pitch(const RuneDesktopLine *line);
// Query white coverage in [left, right). Returns 0 for full raster fallback, 1 for
// an empty crop, or 2 + (first covered row << 8) + exclusive end row.
int32_t rune_browser_line_mask_rows(const RuneDesktopLine *line, int32_t x, int32_t y,
    int32_t width, int32_t height, int32_t left, int32_t right, int32_t phase_x, int32_t phase_y);
int32_t rune_browser_line_geometry_style(const RuneDesktopLine *line);
int32_t rune_browser_line_mask_ink(const RuneDesktopLine *line, int32_t x, int32_t y,
    int32_t width, int32_t height, uint32_t rgb, uint8_t *pixels);
void rune_browser_host_wake(double delay_seconds);
#if defined(RUNE_BROWSER_TEXT)
// Guest operations use signed 32-bit arguments and bounded memory copies.
int32_t rune_browser_highlights(int32_t instance, int32_t op, int32_t a, int32_t b,
                                int32_t c, uint8_t *buffer, int32_t length);

int32_t rune_browser_mermaid(int32_t op, uint64_t argument,
                            const uint8_t *source, int32_t source_length,
                            const uint8_t *style, int32_t style_length,
                            uint8_t *out, int32_t capacity);

// Returns the required UTF-8 length or -1 when the browser lacks the locale.
// Writes no partial output when capacity is too small.
int32_t rune_browser_intl(int32_t op, const uint8_t *tag, size_t tag_len,
                          const uint8_t *input, size_t input_len, int32_t digits,
                          uint8_t *output, size_t capacity);
// Set the browser app badge, or clear it on zero. Returns zero if the operation is unsupported.
int32_t rune_browser_app_badge(uint32_t count);
// Offset east of UTC in seconds at the given instant, or NaN outside Date's range.
double rune_browser_timezone_offset(double epoch_milliseconds);
// Compare UTF-8 names. Return -1, 0, 1 or 2 if the browser declines the locale.
int32_t rune_browser_compare_names(const char *a, size_t a_len, const char *b, size_t b_len,
                                    const char *language, size_t language_len);
// A NULL key selects the page pathname. A missing reload snapshot returns -1.
int32_t rune_browser_dev_state_length(const char *key, size_t length);
int32_t rune_browser_dev_state_read(uint8_t *output, size_t length);
int32_t rune_browser_storage_op(int32_t op, const char *key, size_t key_len,
                                const char *value, size_t value_len, uint32_t *size);
int32_t rune_browser_storage_read(uint8_t *output, size_t length);
int32_t rune_browser_storage_request(int32_t op, uint32_t token);
// Synchronously draws a checked color-icon plan into straight RGBA8 pixels.
int32_t rune_browser_color_icon_rgba(const uint8_t *plan, int32_t length, int32_t px, uint8_t *output);
// Synchronous browser spell request. READ consumes the sized response.
int32_t rune_browser_spell_request(int32_t op, const uint8_t *input, int32_t length);
void rune_browser_spell_read(uint8_t *output, int32_t length);
// A null family clears previous weight declarations for this reactor.
void rune_browser_font_weight(const char *family, float weight, float low, float high);
// Modes 0/1 select eager and post-presentation loads. Modes 2/3 select demand and additive demand.
void rune_browser_font_url(const char *url, int32_t late);
void rune_browser_note_panic(const char *message, size_t message_len, const char *location, size_t location_len,
                             const char *phase, size_t phase_len);
uint32_t rune_browser_native_view(uint32_t operation, uint64_t id, const char *element, size_t length);
void rune_browser_document_color_scheme(int32_t dark);
int32_t rune_browser_history(int32_t op, const char *url, size_t length, uint8_t *output, size_t capacity);
// Browser dictionary segmentation. Text is UTF-8, the query and its result use UTF-16.
void rune_browser_word_range(const uint8_t *text, int32_t length, int32_t position, int32_t bounds[2]);
// Refines the UAX #14 break flags (one per UTF-16 boundary) inside dictionary-script runs.
void rune_browser_dictionary_lines(const uint8_t *text, int32_t length, uint8_t *breaks);
// Refines UAX #29 word flags (one per UTF-8 boundary) for visual caret movement.
void rune_browser_dictionary_words(const uint8_t *text, int32_t length, uint8_t *breaks);
#endif
#endif
#if defined(__ANDROID__)
void rune_android_text_attach(void *native_activity);
int32_t rune_android_bundled_fonts_ready(void);
int32_t rune_android_text_outlines_available(void);
#endif
// Adds a font to this process's text backend. The caller may release the byte
// buffer immediately. File registrations require the file to remain available.
int32_t rune_desktop_register_font_file(const char *utf8_path);
int32_t rune_desktop_register_font_bytes(const uint8_t *bytes, uint32_t length);
typedef struct {
    // Native raster layout and its ink bounds, measured from the line's top left.
    float advance, ascent, descent;
    int32_t ink_x, ink_y, ink_width, ink_height;
    // Unhinted face extents at the requested device-pixel size. Descent is positive.
    // cap_height is zero when unavailable.
    float font_ascent, font_descent, cap_height;
} RuneDesktopLineMetrics;
#if defined(_WIN32)
typedef struct {
    int32_t start, end;
    float left, advance, caret, end_caret;
    int32_t direction;
} RuneWindowsCell;
void rune_windows_line_cells(const RuneDesktopLine *line, RuneWindowsCell *cells, int32_t count);
// Layout metrics (advance, ascent, descent, font_ascent, font_descent, cap_height) without
// forcing glyph-run raster analysis. ink_* fields are left zero.
RuneDesktopLineMetrics rune_windows_line_layout_metrics(const RuneDesktopLine *line);
// Nonzero when every shaped cluster in the line is a single UTF-16 code unit.
int32_t rune_windows_line_is_unit_clusters(const RuneDesktopLine *line);
#endif
// direction: 0 = auto, 1 = LTR, 2 = RTL. An empty family selects the system UI font.
RuneDesktopLine *rune_desktop_line_create(const char *utf8, int32_t length,
    const char *family, float size_px, int32_t weight, int32_t italic,
    int32_t mono, int32_t direction);
#if defined(__linux__) && !defined(__ANDROID__)
// Visit actual shaped font runs that support point-size tracking. Table bytes are
// borrowed and valid only for the duration of the synchronous visitor call.
typedef void (*RuneLinuxTrackVisitor)(void *context, int32_t offset, int32_t length,
    const uint8_t *table, uint32_t bytes, uint16_t units_per_em);
void rune_linux_line_visit_tracks(const RuneDesktopLine *line,
    RuneLinuxTrackVisitor visitor, void *context);
typedef void (*RuneLinuxFamilyTrackVisitor)(void *context, int32_t offset, int32_t length,
    const uint8_t *table, uint32_t bytes, uint16_t units_per_em, const char *family);
void rune_linux_line_visit_family_tracks(const RuneDesktopLine *line,
    RuneLinuxFamilyTrackVisitor visitor, void *context);
// Tight horizontal ink bounds, without a raster tile or antialias guard.
int32_t rune_linux_symbol_bounds(const RuneDesktopLine *line, int32_t start, int32_t end,
    float *left, float *right);

RuneDesktopLine *rune_linux_line_create_configured(const char *utf8, int32_t length,
    const char *family, float size_px, int32_t weight, int32_t italic, int32_t mono, int32_t direction,
    const char *language, const char *features, const char *variations);
#endif
#if defined(__wasi__)
// explicit_inter is derived before appending or resolving fallback families.
RuneDesktopLine *rune_browser_line_create_for_stack(const char *utf8, int32_t length,
    const char *family, float size_px, int32_t weight, int32_t italic, int32_t mono, int32_t direction,
    const char *language, const char *features, const char *variations, int32_t explicit_inter);
RuneDesktopLine *rune_browser_line_create_configured(const char *utf8, int32_t length,
    const char *family, float size_px, int32_t weight, int32_t italic, int32_t mono, int32_t direction,
    const char *language, const char *features, const char *variations);
#endif
// Apply a language tag and comma-separated tag=value numeric OpenType settings after creation.
void rune_desktop_line_configure(RuneDesktopLine *line, const char *language,
    const char *features, const char *variations);
void rune_desktop_line_destroy(RuneDesktopLine *line);
RuneDesktopLineMetrics rune_desktop_line_metrics(const RuneDesktopLine *line);
// First logical UTF-8 byte of the native shaping cluster containing byte.
// Returns byte for an unavailable cluster or an index outside the line.
int32_t rune_desktop_line_cluster_owner(const RuneDesktopLine *line, int32_t byte);
#if defined(_WIN32) || (defined(__linux__) && !defined(__ANDROID__))
// Glyph origins, advances and UTF-8 cluster owners from the retained native layout.
// Includes glyphs without ink, such as ordinary spaces.
typedef void (*RuneQualityGlyphFn)(void *context, uint32_t glyph, int32_t utf8_owner,
    float x, float y, float advance);
int32_t rune_desktop_line_quality_glyphs(const RuneDesktopLine *line, void *context, RuneQualityGlyphFn emit);
// Independent text_quality raster experiment. Positions are absolute device pixels,
// and the top row of each A8 bitmap is borrowed only for the callback.
typedef void (*RuneQualityMaskFn)(void *context, int32_t x, int32_t y, int32_t width,
    int32_t height, int32_t stride, const uint8_t *pixels);
int32_t rune_desktop_line_quality_masks(const RuneDesktopLine *line, int32_t start, int32_t end,
    float origin_x, float baseline_y, int32_t hint, float embolden, void *context, RuneQualityMaskFn emit);
#endif
// Raster-only view of glyphs whose shaping cluster starts in the given UTF-8 range.
// Coordinates and baseline are those of the source line. A continuation returns a
// valid view with empty ink. Release the view with rune_desktop_line_destroy.
RuneDesktopLine *rune_desktop_line_extract_ink(const RuneDesktopLine *line, int32_t start, int32_t end);
#if defined(_WIN32) || defined(__linux__) || defined(__ANDROID__)
// A cluster view's shaped contours in the original line's device coordinates (y down).
// Commands are move, line, quadratic, cubic, and close (0...4). A valid empty view
// succeeds without emitting a contour. Color or unrepresentable ink uses the raster path.
typedef void (*RuneOutlineEmit)(void *context, int32_t command,
    float x1, float y1, float x2, float y2, float x3, float y3);
int32_t rune_desktop_line_outline(const RuneDesktopLine *ink, RuneOutlineEmit emit, void *context);
// Visits original shaped clusters with conservative device-pixel ink bounds. The byte
// offset names the original line's UTF-8 cluster owner. Zero requests per-range lookup.
typedef void (*RuneOutlineRegion)(void *context, int32_t utf8_owner,
    float left, float top, float right, float bottom);
int32_t rune_desktop_line_outline_regions(const RuneDesktopLine *line, RuneOutlineRegion emit, void *context);
// Stable identity and true pen of a single shaped glyph, for sharing curves
// between independently shaped strings. Returns zero for multi-glyph clusters.
// Bit 0 indicates success. Bit 1 identifies a face with the OS/2 CJK ranges.
int32_t rune_desktop_line_outline_single(const RuneDesktopLine *line, int32_t owner,
    uint64_t *font_id, uint32_t *glyph, float *pen_x, float *pen_y);
// The same single glyph at pen (0, 0) in device pixels, including the shaped
// font's size, axes and transforms. Position with the pen from outline_single.
int32_t rune_desktop_line_outline_unplaced(const RuneDesktopLine *line, int32_t owner,
    RuneOutlineEmit emit, void *context);
#if defined(__linux__) && !defined(__ANDROID__)
enum { RUNE_LINUX_HINT_DESIGN = 0, RUNE_LINUX_HINT_CHROMIUM = 1, RUNE_LINUX_HINT_AUTO = 2 };
// Shape-derived FreeType curves. A nonnegative owner requests intrinsic geometry
// from the original line. A negative owner exports an entire extracted ink view.
int32_t rune_linux_line_outline_fitted(const RuneDesktopLine *line, int32_t owner,
    float ppem, int32_t look, RuneOutlineEmit emit, void *context);
#endif
// Unscaled design metrics for Rune's 7–18 ppem CoreGraphics-style Y transform.
// The named glyphs are resolved via post, never via Unicode or OS/2 heights.
int32_t rune_desktop_line_apple_hint_metrics(const RuneDesktopLine *line, int32_t owner, double metrics[5]);
#endif
float rune_desktop_line_caret(const RuneDesktopLine *line, int32_t byte_offset);
// Visual left edge and positive advance of [byte_offset, byte_end), a grapheme.
// Returns +1 for LTR, -1 for RTL or 0 for an empty range.
int32_t rune_desktop_line_cell(const RuneDesktopLine *line, int32_t byte_offset, int32_t byte_end,
    float *left, float *advance);
// Paint the requested rectangle into a packed width * height R8 coverage buffer.
int32_t rune_desktop_line_mask(const RuneDesktopLine *line, int32_t x, int32_t y,
    int32_t width, int32_t height, uint8_t *pixels);
// The R8 mask contains foreground-tinted ink. Embedded palette colors are
// returned separately as straight sRGB RGBA, transparent outside colored glyphs.
int32_t rune_desktop_line_has_color(const RuneDesktopLine *line);
int32_t rune_desktop_line_color(const RuneDesktopLine *line, int32_t x, int32_t y,
    int32_t width, int32_t height, uint8_t *rgba);
#ifdef __cplusplus
}
#endif
#endif
