// SwiftPM's runtime resources are not present on the WASI filesystem.
// Keep the reviewed JS sources in the executable for every target.
#include "include/CQuickJS.h"
#if defined(__clang__)
#pragma clang diagnostic ignored "-Wc23-extensions"
#endif

static const unsigned char prelude[] = {
#embed "Scripts/prelude.qjsc"
};

const unsigned char *rjs_prelude(size_t *length) {
    *length = sizeof(prelude);
    return prelude;
}

#if !defined(RUNE_PSBC_ONLY)
static const unsigned char parser[] = {
#embed "Scripts/babel-parser.js" suffix(,)
    0
};
static const unsigned char transform[] = {
#embed "Scripts/transform.js" suffix(,)
    0
};

static const unsigned char compiler[] = {
#embed "Scripts/psbc.js" suffix(,)
    0
};

const char *rjs_psbc_compiler(void) { return (const char *)compiler; }
const char *rjs_parser(void) { return (const char *)parser; }
const char *rjs_transform(void) { return (const char *)transform; }
#endif
