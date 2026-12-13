import test from 'node:test';
import assert from 'node:assert/strict';
import { createRuneTextImports, familyStack, withRuneTextSceneBatch } from '../../Sources/Rune/Resources/Web/rune-web-text.mjs';

function canvasFixture(t) {
    const saved = globalThis.OffscreenCanvas;
    t.after(() => {
        if (saved) globalThis.OffscreenCanvas = saved;
        else delete globalThis.OffscreenCanvas;
    });
    const calls = [];
    let context;
    globalThis.OffscreenCanvas = class {
        constructor(width, height) { this.width = width; this.height = height; }
        getContext(kind) {
            assert.equal(kind, '2d');
            return context = {
                canvas: this, lang: '', fontKerning: '',
                measureText(text) {
                    calls.push(text);
                    // Simulate a kerned pair to distinguish prefixes from widths
                    // of independent scalars.
                    const width = 10 * [...text].length - (text.includes('AV') ? 2 : 0);
                    return { width, actualBoundingBoxLeft: 0, actualBoundingBoxRight: width,
                        actualBoundingBoxAscent: 7, actualBoundingBoxDescent: 3 };
                },
                clearRect() {},
                fillText(text, x, y) { this.draw = [text, x, y]; },
                getImageData(_x, _y, width, height) {
                    const data = new Uint8ClampedArray(width * height * 4);
                    data.set(this.draw[0] === '🙂' ? [91, 120, 27, 192] : [255, 255, 255, 220]);
                    return { data };
                }
            };
        }
    };
    const memory = new WebAssembly.Memory({ initial: 1 });
    const view = new DataView(memory.buffer);
    const write = (offset, text) => {
        const bytes = new TextEncoder().encode(text);
        new Uint8Array(memory.buffer, offset, bytes.length).set(bytes);
        return bytes.length;
    };
    const host = createRuneTextImports(() => memory, null);
    return { host, context: () => context, view, calls, write };
}

test('space struts share metrics within a scene and remeasure after host face changes', t => {
    const { host, context, view, calls, write } = canvasFixture(t);
    function strut() {
        const line = host.create(0, write(0, ' '), 100, 0, 16, 400, 0, 0, 1, 200, 40);
        assert.ok(line);
        host.release(line);
        return view.getFloat32(204, true);
    }
    withRuneTextSceneBatch(() => {
        assert.equal(strut(), 7);
        assert.equal(withRuneTextSceneBatch(strut), 7);
    });
    assert.equal(calls.filter(s => s === ' ').length, 1);
    const measure = context().measureText;
    let ascent = 15;
    context().measureText = text => ({ ...measure(text), fontBoundingBoxAscent: ascent });
    assert.equal(withRuneTextSceneBatch(strut), 15);
    ascent = 21;
    assert.equal(strut(), 21);
    ascent = 26;
    assert.equal(strut(), 26);
    assert.equal(calls.filter(s => s === ' ').length, 4);
});

test('workers preserve named faces, generic tails and bundle opt-in without CSSOM', () => {
    const css = (source, mono = false, bundled = false) =>
        familyStack(null, source, mono ? 'monospace' : 'sans-serif', bundled).map(f => f.css).join(', ');
    assert.equal(css(''), 'system-ui, sans-serif');
    assert.equal(css('', true), 'ui-monospace, monospace');
    assert.equal(css('Geist', false, true), '"Geist", "Inter", system-ui, sans-serif');
    assert.equal(css('Geist Mono', true, true), '"Geist Mono", "IBM Plex Mono", ui-monospace, monospace');
    assert.equal(css('  -apple-system, BlinkMacSystemFont, system-ui, SYSTEM-UI, Rune Platform, Ru\0ne'),
        '-apple-system, BlinkMacSystemFont, system-ui, "Rune", sans-serif');
    assert.equal(css('"Page, Face", Georgia, serif'), '"Page, Face", "Georgia", serif, system-ui, sans-serif');
    assert.equal(css('JetBrains Mono, ui-monospace', true), '"JetBrains Mono", ui-monospace, monospace');
    assert.equal(css('Weird;body{}'), '"Weird;body{}", system-ui, sans-serif');
});

test('offscreen prefix shaping shares advances, cluster origins and raster state', t => {
    const { host, context, view, calls, write } = canvasFixture(t);
    const line = host.create(0, write(0, 'AVe\u0301'), 100, write(100, 'Page Face'), 15, 600, 0, 0, 1, 200, 40);
    assert.ok(line);
    assert.equal(context().font, '600 15px "Page Face", system-ui, sans-serif');
    assert.equal(view.getFloat32(200, true), 38);
    assert.equal(host.caret(line, 2), 18);
    assert.equal(host.cluster_owner(line, 3), 2);
    assert.equal(host.cluster_owner(line, 4), 2);
    assert.equal(host.cell(line, 1, 2, 300, 304), 1);
    assert.equal(view.getFloat32(300, true), 10);
    assert.equal(view.getFloat32(304, true), 8);
    assert.equal(calls.filter(s => s === 'AV').length, 1);
    assert.equal(host.mask(line, 0, 0, 38, 10, 400), 1);
    assert.equal(view.getUint8(400), 220);
    assert.deepEqual(context().draw, ['AVe\u0301', 0, 7]);
    host.configure(line, 500, write(500, 'fr'), 600, write(600, 'kern=0'), 700, 0, 200, 40);
    assert.equal(context().lang, 'fr');
    assert.equal(context().fontKerning, 'none');
    host.release(line);
});

test('right-to-left and intrinsic color draws work without a DOM or page fonts', t => {
    const { host, context, view, write } = canvasFixture(t);
    const rtl = host.create(0, write(0, 'אב'), 100, 0, 13, 400, 1, 1, 0, 200, 40);
    assert.equal(context().font, 'italic 400 13px ui-monospace, monospace');
    assert.equal(context().direction, 'rtl');
    assert.equal(host.caret(rtl, 0), 20);
    assert.equal(host.caret(rtl, 4), 0);
    assert.equal(host.cell(rtl, 0, 2, 300, 304), -1);
    assert.equal(view.getFloat32(300, true), 10);
    host.release(rtl);
    const emoji = host.create(0, write(0, '🙂'), 100, 0, NaN, 0, 0, 0, 0, 200, 40);
    assert.equal(context().font, '1 14px system-ui, sans-serif');
    assert.equal(host.has_color(emoji), 1);
    assert.equal(host.color(emoji, 0, 0, 10, 10, 400), 1);
    assert.deepEqual(Array.from(new Uint8Array(view.buffer, 400, 4)), [91, 120, 27, 192]);
    host.release(emoji);
    const free = host.create(0, write(0, 'a'), 100, write(100, 'serif'), 12, 2000, 0, 0, 1, 200, 40);
    assert.equal(context().font, '1000 12px serif, system-ui, sans-serif');
    host.release(free);
});

test('a disabled document canvas falls back to the worker API, or fails cleanly', t => {
    const { write, view } = canvasFixture(t);
    const doc = { createElement: () => { throw Error('blocked'); } };
    const host = createRuneTextImports(() => view, doc);
    const id = host.create(0, write(0, 'A'), 100, 0, 14, 400, 0, 0, 0, 200, 40);
    assert.ok(id);
    host.release(id);
    globalThis.OffscreenCanvas = class { constructor() { throw Error('blocked'); } };
    const unavailable = createRuneTextImports(() => view, doc);
    assert.equal(unavailable.create(0, 1, 100, 0, 14, 400, 0, 0, 0, 200, 40), 0);
});

test('WASI native line tiles reuse one strip and retain the neighboring bilinear column', t => {
    const { host, context, view, write } = canvasFixture(t);
    const line = host.create(0, write(0, 'A'.repeat(80)), 100, 0, 12, 400, 0, 0, 1, 200, 40);
    let reads = 0;
    context().getImageData = function (_x, _y, width, height) {
        ++reads;
        const data = new Uint8ClampedArray(width * height * 4);
        for (let i = 0; i < width * height; ++i) data[4 * i + 3] = (i % width - this.draw[1] + Math.floor(i / width)) & 255;
        return { data };
    };
    for (const left of [0, 256, 512, 768]) {
        const width = Math.min(256, 801 - left) + 1;
        assert.ok(host.mask(line, left - 1, 0, width, 10, 512));
        for (let row = 0; row < 10; ++row) {
            for (let x = 0; x < width; ++x) {
                assert.equal(view.getUint8(512 + row * width + x), (x + left - 1 + row) & 255);
            }
        }
    }
    assert.equal(reads, 1);
    host.configure(line, 128, write(128, 'ja'), 0, 0, 0, 0, 200, 40);
    assert.ok(host.mask(line, -1, 0, 257, 10, 512));
    assert.equal(reads, 2);
    host.release(line);
});

test('WASI worker batches kerned prefixes once at shared UTF-16 grapheme boundaries', t => {
    const { host, calls, view, write } = canvasFixture(t);
    const line = host.create(0, write(0, 'AV🙂e\u0301'), 100, 0, 12, 400, 0, 0, 1, 200, 40);
    const stops = [0, 1, 2, 6, 9];
    for (let i = 0; i < 4; ++i) {
        view.setInt32(300 + 28 * i, stops[i], true);
        view.setInt32(304 + 28 * i, stops[i + 1], true);
    }
    host.cells(line, 300, 4, 0);
    host.cells(line, 300, 4, 0);
    assert.equal(view.getFloat32(300 + 28 + 12, true), 8);
    assert.equal(view.getFloat32(300 + 56 + 12, true), 10);
    for (const prefix of ['A', 'AV', 'AV🙂']) assert.equal(calls.filter(t => t === prefix).length, 1);
    host.release(line);
});

test('color scheme tracks the owning document, including a return to light mode', () => {
    const doc = { documentElement: { style: {} } };
    const host = createRuneTextImports(() => null, doc);
    host.document_color_scheme(1);
    assert.equal(doc.documentElement.style.colorScheme, 'dark');
    host.document_color_scheme(0);
    assert.equal(doc.documentElement.style.colorScheme, 'light');
    createRuneTextImports(() => null, null).document_color_scheme(1);
    assert.equal(doc.documentElement.style.colorScheme, 'light');
});
