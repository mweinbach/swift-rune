# Browser Mermaid renderer

The optional browser guest runs the Mermaid parser, layout and SVG compiler
from [Anomaly Rune](https://github.com/anomalyco/rune/tree/f2e1580ed65a896b214b4c039e051a341de573f1/tools/mermaid-wasm).
The guest and its Rune shim are distributed under the [MIT license](LICENSE).
Its SHA-256 digest is cd834016df13f3ecd182887b3c379dc873075dd6490a37e0e7f4af7095842f94.

Regenerate or verify it from a local clone that contains the pinned revision.
Both commands use Rust 1.99.1 and the wasm32-unknown-unknown target, with a
locked, offline build. They leave the clone and the caller's working copy intact
during checks.

    scripts/build-mermaid-wasm.sh --source /path/to/rune
    scripts/build-mermaid-wasm.sh --source /path/to/rune --check
