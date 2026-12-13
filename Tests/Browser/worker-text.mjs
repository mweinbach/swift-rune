import { createRuneTextImports } from '../../Sources/Rune/Resources/Web/rune-web-text.mjs';

const memory = new WebAssembly.Memory({ initial: 2 });
const host = createRuneTextImports(() => memory);
const data = new DataView(memory.buffer);
const encoder = new TextEncoder();
const reference = new OffscreenCanvas(1, 1).getContext('2d');
function check(value, hint) { if (!value) throw Error(hint); }
function write(ptr, text) {
    const bytes = encoder.encode(text);
    new Uint8Array(memory.buffer, ptr, bytes.length).set(bytes);
    return bytes.length;
}
function shape(text, family, mono, rtl) {
    const length = write(64, text);
    const id = host.create(64, length, 256, write(256, family), 32, 400, 0, mono, 0, 0, 40);
    check(id, 'Worker failed to create native glyphs');
    try {
        const advance = data.getFloat32(0, true);
        reference.direction = rtl ? 'rtl' : 'ltr';
        reference.font = '400 32px "' + family + '", ' + (mono ? 'ui-monospace, monospace' : 'system-ui, sans-serif');
        check(Math.abs(advance - reference.measureText(text).width) < 0.01, 'Family stack or advance changed');
        check(Math.abs(host.caret(id, 0) - (rtl ? advance : 0)) < 0.01, 'Origin in worker');
        check(Math.abs(host.caret(id, length) - (rtl ? 0 : advance)) < 0.01, 'Tail in worker');
        const [x, y, width, height] = [12, 16, 20, 24].map(i => data.getInt32(i, true));
        check(width > 0 && height > 0, 'Missing ink');
        check(host.mask(id, x, y, width, height, 512), 'Missing mask');
        check(new Uint8Array(memory.buffer, 512, width * height).some(a => a > 0), 'Worker mask is transparent');
        return advance;
    } finally { host.release(id); }
}
try {
    // Exercise the actual WASI bridge and compare every seam to one
    // unbroken read from the same shaped and kerned Canvas run.
    const title = 'AVATAR Wa ff 37 '.repeat(5);
    const run = host.create(64, write(64, title), 256, 0, 23, 400, 0, 0, 1, 0, 40);
    check(run, 'Worker failed to create a tiled run');
    try {
        const [x, y, width, height] = [12, 16, 20, 24].map(i => data.getInt32(i, true));
        check(width > 512 && width < 2046, 'Expected multiple tiles in one strip');
        check(host.mask(run, x, y, width, height, 512), 'Missing unbroken mask');
        const full = new Uint8Array(memory.buffer, 512, width * height).slice();
        for (let col = 0; col < width; col += 256) {
            const columns = Math.min(256, width - col);
            check(host.mask(run, x + col, y, columns, height, 512), 'Missing tile');
            const tile = new Uint8Array(memory.buffer, 512, columns * height);
            check(tile.every((a, i) => a === full[Math.floor(i / columns) * width + col + i % columns]),
                'A batched read shifted the shaped line');
        }
    } finally {
        host.release(run);
    }
    const regular = shape('AVe\u0301', 'Missing Host', false, false);
    const fixed = shape('wwwww', 'Missing Mono', true, false);
    const rtl = shape('مرحبا', 'Missing Arabic', false, true);
    postMessage(JSON.stringify({ passed: true, regular, fixed, rtl }));
} catch (error) { postMessage('FAIL ' + error.message); }
