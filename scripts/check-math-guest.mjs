// The published Wasm contains Windows paths from Rust panic locations. A
// Unix build has different code layout and path strings. Verify the lockfile
// inputs and the actual wire output before installing the archived module.
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { inflateRawSync } from 'node:zlib';

const build = process.argv[2];
const kit = join(build, 'crates/rune-kit-core');
function checkedAssets(directory, manifest) {
    const hashes = readFileSync(manifest, 'utf8');
    const hash = key => {
        const match = hashes.match(new RegExp(key + ': &str = "([0-9a-f]{64})"'));
        assert.ok(match, 'Missing upstream digest for ' + key);
        return match[1];
    };
    const guest = readFileSync(join(directory, 'ratex-math.wasm.deflate'));
    const fonts = readFileSync(join(directory, 'katex-fonts.pack.deflate'));
    assert.equal(createHash('sha256').update(guest).digest('hex'), hash('WASM_DEFLATE_SHA256'));
    assert.equal(createHash('sha256').update(fonts).digest('hex'), hash('KATEX_FONTS_SHA256'));
    return {guest, source: hash('GUEST_SOURCE_SHA256')};
}

const published = checkedAssets(join(build, 'upstream'), join(build, 'wasm_hash.rs'));
const rebuilt = checkedAssets(join(kit, 'assets/math'), join(kit, 'src/math/wasm_hash.rs'));
assert.equal(published.source, rebuilt.source, 'Guest sources differ from the pinned manifest');

function compile(guest) {
    const module = new WebAssembly.Module(inflateRawSync(guest, {maxOutputLength: 4 * 1024 * 1024}));
    assert.deepEqual(WebAssembly.Module.imports(module), []);
    const api = new WebAssembly.Instance(module).exports;
    assert.equal(api.alloc_input(16 * 1024 + 1), 0);
    return tex => {
        const input = Buffer.from(tex);
        const ptr = api.alloc_input(input.length);
        new Uint8Array(api.memory.buffer, ptr, input.length).set(input);
        const size = api.render_tex(input.length);
        assert.ok(size <= 1024 * 1024);
        const result = Buffer.from(new Uint8Array(api.memory.buffer, api.out_ptr(), size));
        if (size) assert.equal(result.toString('ascii', 0, 4), 'RM01');
        return result;
    };
}
const reference = compile(published.guest);
const fresh = compile(rebuilt.guest);
const cases = [
    'x^2', '\\frac{1}{\\sqrt{x+1}}', '\\sum_{i=1}^{n} i', '\\int_0^1 e^{x} dx',
    '\\left(\\begin{matrix}1&2\\\\3&4\\end{matrix}\\right)', '\\alpha \\to \\beta',
    '\\text{Rune} + \\mathbb{N}', '\\color{red}{a+b}', '', '\\frac{', '\\unknown',
];
for (const tex of cases) {
    const expected = reference(tex);
    if (tex === 'x^2') assert.ok(expected.length > 20);
    assert.ok(fresh(tex).equals(expected), 'Math display list differs for ' + tex);
}
console.log('Math guest verified against ' + cases.length + ' inputs. Compressed guest identical to upstream: ' +
    published.guest.equals(rebuilt.guest));
