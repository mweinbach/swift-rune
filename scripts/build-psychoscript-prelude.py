#!/usr/bin/env python3
"""Build the internal QuickJS boot image from the reviewed Rune prelude."""

import argparse
from pathlib import Path
import os
import shlex
import subprocess
import tempfile


QUICKJS = Path(__file__).resolve().parents[1] / "Sources" / "CQuickJS"
IMAGE = QUICKJS / "Scripts" / "prelude.qjsc"
DRIVER = r"""
#include "quickjs.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const unsigned char body[] = {
#embed "Scripts/prelude.js" suffix(,)
    0
};

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    const char *fmt = "(function(){%s\n})()";
    size_t capacity = sizeof body + strlen(fmt);
    char *text = malloc(capacity);
    if (!text) return 1;
    int len = snprintf(text, capacity, fmt, (const char *)body);
    if (len < 0 || (size_t)len >= capacity) return 1;

    JSRuntime *rt = JS_NewRuntime();
    if (!rt) return 1;
    JSContext *ctx = JS_NewContext(rt);
    if (!ctx) return 1;
    JSValue fn = JS_Eval(ctx, text, len, "prelude.js",
                         JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
    if (JS_IsException(fn)) {
        JSValue err = JS_GetException(ctx);
        fprintf(stderr, "prelude.js: %s\n", JS_ToCString(ctx, err));
        return 1;
    }
    size_t size;
    uint8_t *bytes = JS_WriteObject(ctx, &size, fn,
                                     JS_WRITE_OBJ_BYTECODE | JS_WRITE_OBJ_STRIP_SOURCE);
    if (!bytes) return 1;
    FILE *file = fopen(argv[1], "wb");
    if (!file || fwrite(bytes, 1, size, file) != size || fclose(file)) return 1;
    js_free(ctx, bytes);
    JS_FreeValue(ctx, fn);
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    free(text);
    return 0;
}
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="compare against the committed image")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        source = directory / "prelude.c"
        source.write_text(DRIVER)
        executable = directory / ("prelude.exe" if os.name == "nt" else "prelude")
        output = directory / "prelude.qjsc"
        subprocess.run(
            [*shlex.split(os.environ.get("CC", "clang")), "-D_GNU_SOURCE", "-DNDEBUG",
             "-I.", "-Ivendor", "-Wno-c23-extensions", str(source), "vendor/quickjs.c",
             "vendor/dtoa.c", "vendor/libregexp.c", "vendor/libunicode.c",
             "-o", str(executable), "-lm"], cwd=QUICKJS, check=True,
        )
        subprocess.run([str(executable), str(output)], check=True)
        image = output.read_bytes()
    if args.check:
        if not IMAGE.is_file() or IMAGE.read_bytes() != image:
            raise SystemExit("Stale boot image. Run scripts/build-psychoscript-prelude.py")
    else:
        IMAGE.write_bytes(image)
    print(f"{IMAGE.name} ({len(image)} bytes)")


if __name__ == "__main__":
    main()
