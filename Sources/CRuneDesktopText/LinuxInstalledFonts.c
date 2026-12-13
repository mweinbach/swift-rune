#if defined(__linux__) && !defined(__ANDROID__)
#include "RuneDesktopText.h"
#include <fontconfig/fontconfig.h>
#include <math.h>
#include <stddef.h>
#include <string.h>

static float css_weight(double value) {
    if (!isfinite(value)) return 400;
    double weight = FcWeightToOpenTypeDouble(value);
    return weight < 0 ? 400 : (float)weight;
}

// FcSetSystem excludes app-font memfds, including instance-private family
// names. Hold a reference to the configuration during enumeration. Loading
// glyphs or creating a Pango font map on this thread is unnecessary.
void rune_desktop_visit_installed_fonts(void *context, RuneDesktopFontVisitor visit) {
    if (!visit) return;
    FcConfig *config = FcConfigReference(FcConfigGetCurrent());
    if (!config) return;
    FcFontSet *system = FcConfigGetFonts(config, FcSetSystem);
    if (system) for (int i = 0; i < system->nfont; ++i) {
        FcPattern *pattern = system->fonts[i];
        FcChar8 *name = NULL, *path = NULL;
        if (FcPatternGetString(pattern, FC_FAMILY, 0, &name) != FcResultMatch || !name || !*name) continue;
        FcPatternGetString(pattern, FC_FILE, 0, &path);
        int index = 0, spacing = FC_PROPORTIONAL, slant = FC_SLANT_ROMAN;
        FcPatternGetInteger(pattern, FC_INDEX, 0, &index);
        FcPatternGetInteger(pattern, FC_SPACING, 0, &spacing);
        FcPatternGetInteger(pattern, FC_SLANT, 0, &slant);
        double raw = FC_WEIGHT_REGULAR;
        float weight = 400, minimum = 0, maximum = 0;
        FcRange *range = NULL;
        if (FcPatternGetRange(pattern, FC_WEIGHT, 0, &range) == FcResultMatch && range) {
            double lower = 0, upper = 0;
            if (FcRangeGetDouble(range, &lower, &upper)) {
                minimum = css_weight(lower);
                maximum = css_weight(upper);
                weight = fminf(maximum, fmaxf(minimum, 400));
            }
        } else if (FcPatternGetDouble(pattern, FC_WEIGHT, 0, &raw) == FcResultMatch) {
            weight = css_weight(raw);
        }
        // FreeType uses the high bits for named variable instances, not
        // collection indices. All such instances share the same cmap.
        visit(context, (const char *)name, (const char *)path, (uint32_t)index & 0xffff,
              weight, minimum, maximum, slant != FC_SLANT_ROMAN,
              spacing == FC_MONO || spacing == FC_CHARCELL);
    }
    FcConfigDestroy(config);
}

int32_t rune_desktop_fallback_family(uint32_t scalar, const char *locale, int32_t mono,
    char *family, int32_t capacity) {
    if (!family || capacity < 2 || scalar > 0x10ffff || (scalar >= 0xd800 && scalar <= 0xdfff)) return 0;
    int32_t n = 0;
    FcPattern *requested = FcPatternCreate(), *match = NULL;
    FcCharSet *chars = FcCharSetCreate();
    if (!requested || !chars || !FcCharSetAddChar(chars, scalar) ||
        !FcPatternAddCharSet(requested, FC_CHARSET, chars)) goto done;
    FcPatternAddString(requested, FC_FAMILY, (const FcChar8 *)(mono ? "monospace" : "sans-serif"));
    if (locale && *locale) FcPatternAddString(requested, FC_LANG, (const FcChar8 *)locale);
    FcPatternAddBool(requested, FC_SCALABLE, FcTrue);
    FcConfigSubstitute(NULL, requested, FcMatchPattern);
    FcDefaultSubstitute(requested);
    FcResult status;
    match = FcFontMatch(NULL, requested, &status);
    FcChar8 *name = NULL;
    FcCharSet *coverage = NULL;
    if (match && FcPatternGetCharSet(match, FC_CHARSET, 0, &coverage) == FcResultMatch && coverage &&
        FcCharSetHasChar(coverage, scalar) &&
        FcPatternGetString(match, FC_FAMILY, 0, &name) == FcResultMatch && name &&
        strncmp((const char *)name, "RuneL", 5) != 0) {
        const size_t length = strlen((const char *)name);
        if (length < (size_t)capacity) {
            memcpy(family, name, length + 1);
            n = (int32_t)length;
        }
    }
done:
    if (match) FcPatternDestroy(match);
    if (requested) FcPatternDestroy(requested);
    if (chars) FcCharSetDestroy(chars);
    return n;
}
#endif
