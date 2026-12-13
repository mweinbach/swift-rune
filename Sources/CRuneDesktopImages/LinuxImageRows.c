#if defined(__linux__) && !defined(__ANDROID__)
#include "CRuneDesktopImages.h"
#include <limits.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <jpeglib.h>
#include <png.h>

typedef struct {
    const uint8_t *encoded;
    size_t remaining;
    uint32_t width, height, target_width, target_height;
    uint64_t allocation;
    RuneImageRow consume;
    void *context;
    char *error;
    size_t error_size;
    uint8_t *row;
} ImageRows;

static int fail(ImageRows *reader, const char *message) {
    if (reader->error && reader->error_size)
        snprintf(reader->error, reader->error_size, "%s", message);
    return 0;
}

static void png_failure(png_structp png, png_const_charp message) {
    fail((ImageRows *)png_get_error_ptr(png), message);
    png_longjmp(png, 1);
}

static void png_warning_ignored(png_structp png, png_const_charp message) {
    (void)png;
    (void)message;
}

static void png_read_memory(png_structp png, png_bytep dst, png_size_t count) {
    ImageRows *reader = (ImageRows *)png_get_io_ptr(png);
    if (count > reader->remaining) png_error(png, "Truncated PNG");
    memcpy(dst, reader->encoded, count);
    reader->encoded += count;
    reader->remaining -= count;
}

static int decode_png(ImageRows *reader) {
    png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, reader, png_failure, png_warning_ignored);
    if (!png) return fail(reader, "Cannot create PNG decoder");
    png_infop info = png_create_info_struct(png);
    if (!info) {
        png_destroy_read_struct(&png, NULL, NULL);
        return fail(reader, "Cannot create PNG metadata");
    }
    if (setjmp(png_jmpbuf(png))) {
        png_destroy_read_struct(&png, &info, NULL);
        return 0;
    }
    png_set_read_fn(png, reader, png_read_memory);
    png_set_user_limits(png, reader->width, reader->height);
#ifdef PNG_SET_USER_LIMITS_SUPPORTED
    png_set_chunk_cache_max(png, 256);
    png_set_chunk_malloc_max(png, (png_alloc_size_t)(
        reader->allocation > 16u * 1024u * 1024u ? 16u * 1024u * 1024u : reader->allocation));
#endif
#ifdef PNG_HANDLE_AS_UNKNOWN_SUPPORTED
    /* Profiles and orientation have already been parsed in Swift. Do not inflate text or
     * metadata into a second buffer while streaming rows. Keep PLTE and tRNS intact. */
    static const png_byte ancillary[] = {
        'i','C','C','P',0, 'i','T','X','t',0, 't','E','X','t',0,
        'z','T','X','t',0, 'e','X','I','f',0
    };
    png_set_keep_unknown_chunks(png, PNG_HANDLE_CHUNK_NEVER, ancillary, 5);
#endif
    png_read_info(png, info);
    png_uint_32 width, height;
    int depth, color, interlace, compression, filter;
    if (!png_get_IHDR(png, info, &width, &height, &depth, &color, &interlace, &compression, &filter)
        || width != reader->width || height != reader->height)
        png_error(png, "PNG dimensions changed after preflight");
    if (interlace != PNG_INTERLACE_NONE) {
        png_destroy_read_struct(&png, &info, NULL);
        return -1;
    }
    if (depth == 16) png_set_strip_16(png);
    if (color == PNG_COLOR_TYPE_PALETTE) png_set_palette_to_rgb(png);
    if (color == PNG_COLOR_TYPE_GRAY && depth < 8) png_set_expand_gray_1_2_4_to_8(png);
    if (png_get_valid(png, info, PNG_INFO_tRNS)) png_set_tRNS_to_alpha(png);
    if (color == PNG_COLOR_TYPE_GRAY || color == PNG_COLOR_TYPE_GRAY_ALPHA) png_set_gray_to_rgb(png);
    png_read_update_info(png, info);
    int channels = png_get_channels(png, info);
    size_t stride = png_get_rowbytes(png, info);
    if ((channels != 3 && channels != 4) || stride != (uint64_t)width * channels
        || stride > reader->allocation)
        png_error(png, "PNG row exceeds source byte budget");
    reader->row = malloc(stride);
    if (!reader->row) png_error(png, "Cannot allocate PNG row");
    for (uint32_t y = 0; y < height; ++y) {
        png_read_row(png, reader->row, NULL);
        if (!reader->consume(reader->context, width, height, channels, reader->row, stride)) {
            png_destroy_read_struct(&png, &info, NULL);
            return fail(reader, "PNG decode cancelled");
        }
    }
    png_read_end(png, NULL);
    png_destroy_read_struct(&png, &info, NULL);
    return 1;
}

typedef struct {
    struct jpeg_error_mgr standard;
    jmp_buf recovery;
    ImageRows *reader;
} JpegError;

static void jpeg_failure(j_common_ptr codec) {
    JpegError *error = (JpegError *)codec->err;
    char message[JMSG_LENGTH_MAX];
    codec->err->format_message(codec, message);
    fail(error->reader, message);
    longjmp(error->recovery, 1);
}

static void jpeg_warning_ignored(j_common_ptr codec) { (void)codec; }

static int jpeg_rows(ImageRows *reader, struct jpeg_decompress_struct *codec) {
    jpeg_mem_src(codec, reader->encoded, (unsigned long)reader->remaining);
    if (jpeg_read_header(codec, TRUE) != JPEG_HEADER_OK) return fail(reader, "Invalid JPEG header");
    if (codec->image_width != reader->width || codec->image_height != reader->height)
        return fail(reader, "JPEG dimensions changed after preflight");
    if (codec->data_precision != 8 || (codec->num_components != 1 && codec->num_components != 3))
        return -1;

    /* Select the smallest 1/8, 1/4 or 1/2 IDCT output covering both target axes.
     * If even half-resolution falls short the host handles the full raster. */
    unsigned denominator = 8;
    while (denominator > 1 &&
           (((reader->width + denominator - 1) / denominator < reader->target_width) ||
            ((reader->height + denominator - 1) / denominator < reader->target_height)))
        denominator >>= 1;
    if (denominator == 1) return -1;
    codec->scale_num = 1;
    codec->scale_denom = denominator;
    codec->out_color_space = JCS_RGB;
    jpeg_calc_output_dimensions(codec);
    if (codec->output_width < reader->target_width || codec->output_height < reader->target_height)
        return -1;
    uint64_t samples = (uint64_t)codec->output_width * codec->output_height;
    if (samples * codec->num_components > reader->allocation)
        return fail(reader, "JPEG scaled samples exceed source byte budget");
    /* A progressive/multiscan JPEG needs a coefficient buffer for the entire original. */
    if (jpeg_has_multiple_scans(codec)
        && ((reader->width + UINT64_C(7)) & ~UINT64_C(7))
             * ((reader->height + UINT64_C(7)) & ~UINT64_C(7))
             * codec->num_components * 2 > reader->allocation)
        return fail(reader, "JPEG coefficients exceed source byte budget");
    if (reader->allocation <= LONG_MAX) codec->mem->max_memory_to_use = (long)reader->allocation;
    if (!jpeg_start_decompress(codec) || codec->output_components != 3)
        return fail(reader, "Cannot start JPEG decompression");
    size_t stride = (size_t)codec->output_width * 3;
    if (stride > reader->allocation) return fail(reader, "JPEG row exceeds source byte budget");
    reader->row = malloc(stride);
    if (!reader->row) return fail(reader, "Cannot allocate JPEG row");
    while (codec->output_scanline < codec->output_height) {
        if (jpeg_read_scanlines(codec, &reader->row, 1) != 1)
            return fail(reader, "Truncated JPEG scanline");
        if (!reader->consume(reader->context, codec->output_width, codec->output_height, 3, reader->row, stride))
            return fail(reader, "JPEG decode cancelled");
    }
    return jpeg_finish_decompress(codec) ? 1 : fail(reader, "Incomplete JPEG");
}

static int decode_jpeg(ImageRows *reader, struct jpeg_decompress_struct *codec) {
    if (reader->remaining > ULONG_MAX) return fail(reader, "JPEG input too large");
    JpegError error;
    error.reader = reader;
    codec->err = jpeg_std_error(&error.standard);
    error.standard.error_exit = jpeg_failure;
    error.standard.output_message = jpeg_warning_ignored;
    if (setjmp(error.recovery)) {
        jpeg_destroy_decompress(codec);
        return 0;
    }
    jpeg_create_decompress(codec);
    int result = jpeg_rows(reader, codec);
    jpeg_destroy_decompress(codec);
    return result;
}

int rune_image_decode_rows(const uint8_t *data, size_t size,
                           uint32_t width, uint32_t height, uint32_t target_width, uint32_t target_height,
                           uint64_t max_source_alloc, RuneImageRow row, void *context,
                           char *error, size_t error_size) {
    ImageRows reader = {data, size, width, height, target_width, target_height, max_source_alloc,
                        row, context, error, error_size, NULL};
    if (!data || size < 2 || !row || !width || !height || !target_width || !target_height
        || target_width > width || target_height > height
        || target_width > RUNE_IMAGE_MAX_SIDE || target_height > RUNE_IMAGE_MAX_SIDE || !max_source_alloc)
        return fail(&reader, "Invalid image size or allocation budget");
    int result = -1;
    if (size >= 8 && !png_sig_cmp(data, 0, 8)) {
        result = decode_png(&reader);
    } else if (data[0] == 0xff && data[1] == 0xd8) {
        struct jpeg_decompress_struct codec = {0};
        result = decode_jpeg(&reader, &codec);
    }
    free(reader.row);
    return result;
}
#endif
