/* Packed CF_DIB and CF_DIBV5 images, including the duplicate masks written
   by GDI. Mirrors rune-transfer/src/clipboard/windows.rs. Untrusted handles
   can start on any alignment, so read all fields explicitly. */
#include "RuneBitmap.h"
#include <stdlib.h>
#include <string.h>

enum { RGB = 0, BITFIELDS = 3, ALPHABITFIELDS = 6 };
static const uint32_t bgra[] = {0xff0000u, 0xff00u, 0xffu, 0xff000000u};

static uint16_t get16(const uint8_t *p) {
    return (uint16_t)(p[0] | (uint16_t)p[1] << 8);
}

static uint32_t get32(const uint8_t *p) {
    return get16(p) | (uint32_t)get16(p + 2) << 16;
}

static void put32(uint8_t *p, uint32_t value) {
    for (int i = 0; i < 4; ++i) p[i] = (uint8_t)(value >> (8 * i));
}

static int valid_size(uint32_t w, uint32_t h) {
    return w && h && (uint64_t)w * h <= RUNE_BITMAP_PIXELS;
}

int rune_dib_encode_v5(const uint8_t *bitmap, size_t length, uint8_t *data, size_t size) {
    if (!bitmap || !data || length < 8) return 0;
    uint32_t w = get32(bitmap), h = get32(bitmap + 4);
    if (!valid_size(w, h) || length - 8 != (size_t)w * h * 4 ||
        size < RUNE_DIB_V5_HEADER + length - 8) return 0;
    memset(data, 0, RUNE_DIB_V5_HEADER);
    put32(data, RUNE_DIB_V5_HEADER);
    put32(data + 4, w);
    put32(data + 8, 0u - h); /* Keep Swift's top-down CF_DIBV5. */
    data[12] = 1;
    data[14] = 32;
    put32(data + 16, BITFIELDS);
    put32(data + 20, (uint32_t)(length - 8));
    for (int i = 0; i < 4; ++i) put32(data + 40 + i * 4, bgra[i]);
    put32(data + 56, 0x73524742); /* LCS_sRGB */
    put32(data + 108, 4); /* LCS_GM_IMAGES */
    const uint8_t *rgba = bitmap + 8;
    uint8_t *dst = data + RUNE_DIB_V5_HEADER;
    for (size_t i = 0; i < length - 8; i += 4) {
        dst[i] = rgba[i+2]; dst[i+1] = rgba[i+1]; dst[i+2] = rgba[i]; dst[i+3] = rgba[i+3];
    }
    return 1;
}

struct channel { uint32_t mask, shift, max; };

static int parse_masks(const uint8_t *data, size_t size, size_t header, uint32_t bits,
                       uint32_t encoding, struct channel channels[4], size_t *base) {
    uint32_t masks[] = {bgra[0], bgra[1], bgra[2], 0};
    if (encoding == RGB) {
        if (bits == 16) {
            masks[0] = 0x7c00; masks[1] = 0x3e0; masks[2] = 0x1f;
        } else if (bits == 32 && header >= 56 && get32(data + 52) == bgra[3]) {
            masks[3] = bgra[3];
        }
    } else {
        if (bits == 24 || (encoding == ALPHABITFIELDS && header == 52)) return 0;
        size_t count = (encoding == ALPHABITFIELDS || header >= 56) ? 4 : 3;
        if (size < 40 + count * 4) return 0;
        for (size_t i = 0; i < count; ++i) masks[i] = get32(data + 40 + i * 4);
        if (header == 40) *base += count * 4;
    }
    uint32_t allowed = bits == 16 ? 0xffffu : UINT32_MAX;
    for (int i = 0; i < 4; ++i) {
        uint32_t m = masks[i], shift = 0;
        if ((!m && i < 3) || (m & ~allowed)) return 0;
        allowed &= ~m;
        while (m && !(m & 1)) { ++shift; m >>= 1; }
        if (m & (m + 1)) return 0;
        channels[i] = (struct channel){masks[i], shift, m};
    }
    return 1;
}

static uint8_t extract(struct channel c, uint32_t pixel) {
    if (!c.max) return 255; /* implicit alpha */
    uint32_t value = (pixel & c.mask) >> c.shift;
    return c.max == 255 ? (uint8_t)value : (uint8_t)(((uint64_t)value * 255 + c.max / 2) / c.max);
}

static int fits(size_t offset, size_t bytes, size_t end) {
    return offset <= end && bytes <= end - offset;
}

/* With v5 profiles both header|pixels|profile and header|profile|pixels
   occur. Never read profile data as pixels or open a linked profile. */
static size_t pixel_offset(const uint8_t *data, size_t size, size_t header,
                           uint32_t encoding, size_t base, size_t bytes) {
    int duplicate = header >= 108 && encoding == BITFIELDS && size - header >= 12 &&
                    !memcmp(data + header, data + 40, 12);
    if (header == RUNE_DIB_V5_HEADER &&
        (get32(data + 56) == 0x4d424544 || get32(data + 56) == 0x4c494e4b) &&
        get32(data + 116) != 0) {
        size_t start = get32(data + 112), length = get32(data + 116);
        if (start < base || !fits(start, length, size)) return 0;
        size_t end = start + length;
        if (duplicate && start == base + 12) {
            if (fits(end, bytes, size)) return end;
            /* Three pixels can coincidentally look like the masks. */
            return bytes == 12 ? base : 0;
        }
        if (duplicate && fits(base + 12, bytes, start)) return base + 12;
        if (fits(base, bytes, start)) return base;
        return fits(end, bytes, size) ? end : 0;
    }
    if (duplicate && fits(base + 12, bytes, size)) return base + 12;
    return fits(base, bytes, size) ? base : 0;
}

RuneDibStatus rune_dib_decode(const uint8_t *data, size_t size, uint8_t **result, size_t *length) {
    if (!result || !length) return RUNE_DIB_INVALID;
    *result = NULL;
    *length = 0;
    if (!data || size < 12 || size > RUNE_DIB_LIMIT) return RUNE_DIB_INVALID;
    size_t header = get32(data);
    if (header == 12) {
        return valid_size(get16(data + 4), get16(data + 6)) ? RUNE_DIB_UNSUPPORTED : RUNE_DIB_INVALID;
    }
    if ((header != 40 && header != 52 && header != 56 && header != 108 && header != 124) ||
        size < header) return RUNE_DIB_INVALID;
    uint32_t w = get32(data + 4), h = get32(data + 8);
    int top_down = h > INT32_MAX;
    if (top_down) h = 0u - h;
    if (!valid_size(w, h) || get16(data + 12) != 1) return RUNE_DIB_INVALID;
    uint32_t bits = get16(data + 14), encoding = get32(data + 16);
    if ((bits != 16 && bits != 24 && bits != 32) ||
        (encoding != RGB && encoding != BITFIELDS && encoding != ALPHABITFIELDS)) {
        return RUNE_DIB_UNSUPPORTED;
    }
    struct channel channels[4];
    size_t base = header;
    if (!parse_masks(data, size, header, bits, encoding, channels, &base)) return RUNE_DIB_INVALID;
    uint32_t colors = get32(data + 32);
    if (colors > (size - base) / 4) return RUNE_DIB_INVALID;
    base += (size_t)colors * 4;
    /* valid_size caps both the padded source rows and the RGBA allocation,
       even on 32-bit platforms. */
    size_t stride = ((size_t)w * bits + 31) / 32 * 4;
    size_t offset = pixel_offset(data, size, header, encoding, base, stride * h);
    if (!offset) return RUNE_DIB_INVALID;
    size_t output = 8 + (size_t)w * h * 4;
    uint8_t *bitmap = malloc(output);
    if (!bitmap) return RUNE_DIB_INVALID;
    put32(bitmap, w);
    put32(bitmap + 4, h);
    int standard = channels[0].mask == bgra[0] && channels[1].mask == bgra[1] &&
                   channels[2].mask == bgra[2] && (!channels[3].mask || channels[3].mask == bgra[3]);
    for (size_t y = 0; y < h; ++y) {
        const uint8_t *src = data + offset + (top_down ? y : h - 1 - y) * stride;
        uint8_t *dst = bitmap + 8 + y * w * 4;
        for (size_t x = 0; x < w; ++x, src += bits / 8, dst += 4) {
            if (standard) {
                dst[0] = src[2]; dst[1] = src[1]; dst[2] = src[0];
                dst[3] = channels[3].mask ? src[3] : 255;
            } else {
                uint32_t value = bits == 16 ? get16(src) : get32(src);
                for (int i = 0; i < 4; ++i) dst[i] = extract(channels[i], value);
            }
        }
    }
    *result = bitmap;
    *length = output;
    return RUNE_DIB_DECODED;
}
