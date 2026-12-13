# CRuneBrotli

The WOFF2 reader decodes the font's compressed tables into a single bounded buffer.
It rejects truncated streams, trailing data, and a mismatch with the declared table size.

The unmodified decoder and common code in `vendor` come from the Brotli Authors'
[1.2.0 source distribution](https://pypi.org/project/Brotli/1.2.0/#files),
under the [MIT license](vendor/LICENSE). The archive `brotli-1.2.0.tar.gz` has SHA-256
`e310f77e41941c13340a95976fe66a8a95b01e783d430eeaf7a2f87e0a57dd0a`.

Only `c/common`, `c/dec`, and the decoder's headers from `c/include` are used.
`Decoder.inc` builds these files as one translation unit with prefixed symbols.
When upgrading, check global definitions with `nm` to avoid collisions with another
Brotli library linked by an embedding application.
