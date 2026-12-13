# Browser syntax highlighting

The optional browser guest is the unmodified dist/highlights.wasm from
@pierre/highlights 0.2.0. See LICENSE.md for the Apache 2.0 license.
Its SHA-256 digest is cf5fc4d83e7c1ddab19d163de096f787f87efe61504909aa469434f61ef51e2e.
The browser build stages this file alongside the reactor when RuneHighlights
is linked. It is fetched only when a dedicated code lexer is requested.
Native Swift and standalone WASI use the pretranslated HighlightsWasm.swift.
