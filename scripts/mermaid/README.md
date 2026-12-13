# Browser Mermaid renderer

The optional browser guest runs the Mermaid parser, layout and SVG compiler
from [Anomaly Rune](https://github.com/anomalyco/rune/tree/b6db6aed5a00ec9dd75e065baaad68731487102e/tools/mermaid-wasm).
The guest and its Rune shim are distributed under the [MIT license](LICENSE).
Its SHA-256 digest is 4815751724bdecfe5f02f04048b92262900a661556e6a7d4deeeca62cf8173ef.

Regenerate or verify it from a local clone that contains the pinned revision.
Both commands use Rust 1.99.1 and the wasm32-unknown-unknown target, with a
locked, offline build. They leave the clone and the caller's working copy intact
during checks.

    scripts/build-mermaid-wasm.sh --source /path/to/rune
    scripts/build-mermaid-wasm.sh --source /path/to/rune --check
