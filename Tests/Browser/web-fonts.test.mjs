import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { Duplex } from 'node:stream';
import { brotliCompressSync, createBrotliDecompress, constants } from 'node:zlib';
import { createRuneTextImports, familyStack, instantiateRuneBrowser, mountRuneTextFonts, runeTextFontsReady } from '../../Sources/Rune/Resources/Web/rune-web-text.mjs';
import { woff2Metadata } from '../../Sources/Rune/Resources/Web/rune-web-woff2.mjs';

const regular = readFileSync(new URL('../../Sources/Rune/Resources/Fonts/web/first/Inter-Regular.ttf', import.meta.url));

// Wrap the existing OpenType fixture with a real Brotli stream. Use explicit WOFF2 tags and
// null transforms to keep the test independent of a compressor executable and external files.
function woff2(font) {
    const directory = [], tables = [];
    const count = font.readUInt16BE(4);
    for (let i = 0; i < count; ++i) {
        const record = 12 + i * 16;
        const tag = font.subarray(record, record + 4);
        const offset = font.readUInt32BE(record + 8), length = font.readUInt32BE(record + 12);
        const flags = ['glyf','loca'].includes(tag.toString()) ? 255 : 63;
        const size = [length & 127];
        for (let n = length >>> 7; n; n >>>= 7) size.unshift(128 | (n & 127));
        directory.push(flags, ...tag, ...size);
        tables.push(font.subarray(offset, offset + length));
    }
    const stream = brotliCompressSync(Buffer.concat(tables), { params: { [constants.BROTLI_PARAM_QUALITY]: 2 } });
    const header = Buffer.alloc(48);
    header.write('wOF2');
    header.writeUInt32BE(font.readUInt32BE(0), 4);
    header.writeUInt16BE(count, 12);
    header.writeUInt32BE(font.length, 16);
    header.writeUInt32BE(stream.length, 20);
    const padded = Math.ceil((48 + directory.length + stream.length) / 4) * 4;
    header.writeUInt32BE(padded, 8);
    return Buffer.concat([header, Buffer.from(directory), stream], padded);
}

const compressed = woff2(regular);

// Older Node releases ship a Brotli decoder without the Compression Streams binding.
function withBrotli(t) {
    try { new DecompressionStream('brotli'); }
    catch {
        const original = globalThis.DecompressionStream;
        globalThis.DecompressionStream = class {
            constructor(name) {
                assert.equal(name, 'brotli');
                return Duplex.toWeb(createBrotliDecompress());
            }
        };
        t.after(() => { globalThis.DecompressionStream = original; });
    }
}

function fixture(t, descriptor, respond, lateRespond) {
    const original = globalThis.FontFace;
    globalThis.FontFace = class {
        constructor(family, bytes, descriptors) {
            Object.assign(this, descriptors, { family, bytes, status: 'loaded' });
        }
        async load() { return this; }
    };
    t.after(() => { globalThis.FontFace = original; });
    const memory = new WebAssembly.Memory({ initial: 8 });
    const fonts = new Set(), events = new EventTarget();
    fonts.addEventListener = events.addEventListener.bind(events);
    fonts.removeEventListener = events.removeEventListener.bind(events);
    const doc = { fonts, baseURI: 'https://example.test/app/' };
    const api = createRuneTextImports(() => memory, doc, [], descriptor);
    const state = {changes: 0};
    const mount = mountRuneTextFonts(memory, doc, () => ++state.changes, respond, lateRespond);
    t.after(() => mount.dispose());
    function write(data) { new Uint8Array(memory.buffer).set(data, 8); return data.length; }
    function loaded(fontfaces) { events.dispatchEvent(Object.assign(new Event('loadingdone'), {fontfaces})); }
    return {api, memory, fonts, state, mount, write, loaded, doc};
}

test('system stacks preserve CSS family lists and keep separate mono and sans fallback tails', () => {
    const css = (raw, mono = false) => familyStack({}, raw, mono ? 'monospace' : 'sans-serif').map(f => f.css);
    assert.deepEqual(css('"Page, Face", serif, SERIF, Rune Platform, Ru\0ne'), ['"Page, Face"', 'serif', 'Rune', 'system-ui', 'sans-serif']);
    assert.deepEqual(css('ui-monospace, Host, HOST', true), ['ui-monospace', 'Host', 'monospace']);
    assert.deepEqual(css(''), ['system-ui', 'sans-serif']);
});

test('embedded WOFF2 joins the startup barrier, retains source bytes, and uses the same slot as SFNT', async t => {
    withBrotli(t);
    const {api, memory, fonts, mount, state, write, loaded} = fixture(t);
    assert.equal(api.font(8, write(regular)), 1);
    assert.equal(fonts.size, 1);
    await runeTextFontsReady(memory);
    assert.equal(api.font(8, write(compressed)), 1);
    new Uint8Array(memory.buffer).fill(0);
    await runeTextFontsReady(memory);
    assert.equal(fonts.size, 1);
    const [face] = fonts;
    assert.equal(face.family, 'Inter');
    assert.equal(face.weight, '400');
    assert.deepEqual(Buffer.from(face.bytes), compressed);
    assert.equal(state.changes, 2);
    loaded([face]);
    assert.equal(state.changes, 2, 'owned face should not invalidate its own measurement');
    loaded([face, {}]);
    assert.equal(state.changes, 3);
    mount.dispose();
    loaded([{}]);
    assert.equal(state.changes, 3);
});

test('page-relative eager and late WOFF2 URLs download once at their respective barriers', async t => {
    withBrotli(t);
    const {api, memory, fonts, mount, state, write} = fixture(t);
    const fetches = [];
    const saved = globalThis.fetch;
    t.after(() => { globalThis.fetch = saved; });
    globalThis.fetch = async url => {
        fetches.push(String(url));
        return new Response(compressed, {headers: {'content-type': 'font/woff2'}});
    };
    for (const [name, late] of [['first', 0], ['first', 0], ['late', 1]]) {
        api.font_url(8, write(Buffer.from('fonts/' + name + '.woff2')), late);
    }
    await runeTextFontsReady(memory);
    assert.deepEqual(fetches, ['https://example.test/app/fonts/first.woff2']);
    assert.equal(state.changes, 1);
    assert.equal([...fonts][0]?.family, 'Inter');
    await mount.presented();
    assert.equal(fetches.at(-1), 'https://example.test/app/fonts/late.woff2');
    assert.equal(state.changes, 2);
});

test('late faces download together, decode individually and publish in order across a broken file', async t => {
    withBrotli(t);
    const arrived = [], transfers = [], loads = [];
    const {api, memory, mount, write, state} = fixture(t, undefined, undefined,
        bytes => arrived.push(bytes.byteLength));
    const saved = globalThis.fetch;
    t.after(() => { globalThis.fetch = saved; });
    globalThis.fetch = async url => {
        transfers.push(new URL(url).pathname);
        return new Response(url.endsWith('bad.ttf') ? new Uint8Array(3) : compressed);
    };
    const first = Promise.withResolvers(), second = Promise.withResolvers();
    const release = Promise.withResolvers(), finish = Promise.withResolvers();
    FontFace.prototype.load = async function() {
        loads.push(this.family);
        if (loads.length === 1) { first.resolve(); await release.promise; }
        else { second.resolve(); await finish.promise; }
        return this;
    };
    const warn = console.warn, failures = [];
    console.warn = message => failures.push(message);
    t.after(() => { console.warn = warn; });
    for (const file of ['one.woff2', './one.woff2', 'bad.ttf', 'two.woff2']) {
        api.font_url(8, write(Buffer.from(file)), 1);
    }
    assert.equal(runeTextFontsReady(memory), null);
    const presented = mount.presented();
    assert.deepEqual(transfers, ['/app/one.woff2', '/app/bad.ttf', '/app/two.woff2']);
    await first.promise;
    assert.equal(loads.length, 1);
    assert.equal(arrived.length, 0);
    release.resolve();
    await second.promise;
    assert.deepEqual(arrived, [compressed.length]);
    assert.equal(state.changes, 1);
    assert.match(failures[0], /bad.ttf/);
    finish.resolve();
    await presented;
    assert.deepEqual(arrived, [compressed.length, compressed.length]);
    assert.equal(state.changes, 2);
    assert.deepEqual(loads, ['Inter', 'Inter']);
});

test('a late WOFF2 uses its original wire data for the private Swift alias only during transfer', async t => {
    withBrotli(t);
    const alias = 'RuneL1234567890abcdefabcd-0';
    const raw = fontFile({ names: [[1, alias]] });
    const {api, memory, mount, write, fonts} = fixture(t, undefined, undefined, bytes => {
        assert.deepEqual(Buffer.from(bytes), compressed);
        assert.equal(api.font(8, write(raw)), 1);
        return true;
    });
    const saved = globalThis.fetch;
    t.after(() => { globalThis.fetch = saved; });
    globalThis.fetch = async () => new Response(compressed);
    api.font_url(8, write(Buffer.from('compact.woff2')), 1);
    await mount.presented();
    const face = () => [...fonts].find(face => face.family === alias);
    assert.deepEqual(Buffer.from(face().bytes), compressed);
    assert.equal(api.font(8, write(raw)), 1);
    assert.deepEqual(Buffer.from(face().bytes), raw);
    assert.equal(runeTextFontsReady(memory), null);
});

test('one document can share late files across distinct reactors without calling a disposed mount', async t => {
    const calls = [], result = Promise.withResolvers();
    const {api, memory, mount, write, doc} = fixture(t, undefined, undefined, () => calls.push('disposed'));
    const live = mountRuneTextFonts(memory, doc, () => {}, null, () => calls.push('live'));
    const other = new WebAssembly.Memory({ initial: 8 });
    const otherAPI = createRuneTextImports(() => other, doc);
    const island = mountRuneTextFonts(other, doc, () => {}, null, () => calls.push('island'));
    t.after(() => { live.dispose(); island.dispose(); });
    const saved = globalThis.fetch;
    let count = 0;
    globalThis.fetch = () => { ++count; return result.promise; };
    t.after(() => { globalThis.fetch = saved; });
    const file = Buffer.from('shared.ttf');
    api.font_url(8, write(file), 1);
    new Uint8Array(other.buffer).set(file, 8);
    otherAPI.font_url(8, file.length, 1);
    const done = Promise.all([mount.presented(), island.presented()]);
    mount.dispose();
    result.resolve(new Response(regular));
    await done;
    assert.equal(count, 1);
    assert.deepEqual(calls, ['live', 'island']);
});

test('malformed directories, oversized data and out-of-bounds metadata are rejected before registration', t => {
    const {api, fonts, write} = fixture(t);
    for (const [offset, value] of [[8, 5], [12, 0], [16, 0x4000001], [20, compressed.length], [32, 1]]) {
        const invalid = Buffer.from(compressed);
        invalid.writeUInt32BE(value, offset);
        assert.throws(() => woff2Metadata(invalid));
        assert.equal(api.font(8, write(invalid)), 0);
    }
    assert.equal(api.font(8, write(compressed.subarray(0, 36))), 0);
    assert.equal(fonts.size, 0);
});

test('a page font already loading at mount can invalidate text, with cleanup on dispose', async () => {
    const doc = {fonts: {status: 'loading', ready: Promise.resolve()}};
    let changes = 0;
    const live = mountRuneTextFonts({}, doc, () => ++changes);
    const retired = mountRuneTextFonts({}, doc, () => ++changes);
    retired.dispose();
    await doc.fonts.ready;
    assert.equal(changes, 1);
    live.dispose();
});

test('native FontFace handles bytes and conventional URLs without Brotli Compression Streams', async t => {
    const decoder = globalThis.DecompressionStream, fetch = globalThis.fetch;
    globalThis.DecompressionStream = undefined;
    globalThis.fetch = async () => new Response(compressed);
    t.after(() => { globalThis.DecompressionStream = decoder; globalThis.fetch = fetch; });
    const { api, memory, fonts, write } = fixture(t, (bytes, url) => url ? null : { family: 'Embedded' });
    assert.equal(api.font(8, write(compressed)), 1);
    api.font_url(8, write(Buffer.from('assets/Host-Family-BoldItalic.woff2?v=2')), 0);
    await runeTextFontsReady(memory);
    const byName = new Map([...fonts].map(face => [face.family, face]));
    assert.equal(byName.get('Embedded')?.weight, '400');
    assert.equal(byName.get('Host Family')?.weight, '700');
    assert.equal(byName.get('Host Family')?.style, 'italic');
});

test('demand font requests share downloads, keep shards and report failure once', async t => {
    const requests = [], completed = [];
    const done = Promise.withResolvers();
    const {api, memory, fonts, write} = fixture(t, undefined, (path, bytes) => {
        completed.push([path, bytes?.length]);
        if (completed.length === 5) done.resolve();
    });
    const saved = globalThis.fetch;
    t.after(() => { globalThis.fetch = saved; });
    globalThis.fetch = async url => {
        requests.push(String(url));
        return url.endsWith('missing.ttf') ? new Response('', {status:404}) : new Response(regular);
    };
    function ask(path, mode = 3) { api.font_url(8, write(Buffer.from(path)), mode); }
    ask('base.ttf', 0);
    await runeTextFontsReady(memory);
    assert.equal(fonts.size, 1);
    ask('base.ttf', 2);
    ask('subset.ttf');
    ask('./subset.ttf');
    ask('missing.ttf');
    ask('http://[');
    assert.equal(completed.length, 0, 'callbacks may not reenter Swift during layout');
    await done.promise;
    assert.deepEqual(requests.map(url => new URL(url).pathname), ['/app/base.ttf', '/app/subset.ttf', '/app/missing.ttf']);
    assert.equal(fonts.size, 2);
    const values = new Map(completed);
    for (const path of ['base.ttf', 'subset.ttf', './subset.ttf']) assert.equal(values.get(path), regular.length);
    assert.equal(values.get('missing.ttf'), undefined);
    assert.equal(values.get('http://['), undefined);
});

test('a demand font that completes before mount is delivered to the first live canvas', async t => {
    const {api, memory, mount, write} = fixture(t);
    mount.dispose();
    const saved = globalThis.fetch;
    t.after(() => { globalThis.fetch = saved; });
    globalThis.fetch = async () => new Response(regular);
    api.font_url(8, write(Buffer.from('preload.ttf')), 2);
    await new Promise(resolve => setImmediate(resolve));
    const seen = [];
    const responder = mountRuneTextFonts(memory, null, () => {}, (url, data) => seen.push([url, data.length]));
    assert.deepEqual(seen, [['preload.ttf', regular.length]]);
    responder.dispose();
});

// Minimal OpenType records exercise the same face-zero cases as Rust's
// platform/web_math/page_fonts_tests.rs through the real Wasm imports.
function fontFile({collection = false, names = [[1, 'Base']], flags = 0, osSize = 78,
        headFlags = 0, headSize = 54, axis, cmap = 1, hvgl = false} = {}) {
    const tables = new Map();
    const nameBytes = names.map(([, text]) => typeof text === 'string' ? Buffer.from(text,'utf16le').swap16() : text);
    const namesStart = 6 + names.length * 12;
    const name = Buffer.alloc(namesStart);
    name.writeUInt16BE(names.length, 2);
    name.writeUInt16BE(namesStart, 4);
    let pos = 0;
    names.forEach(([id,, lang = 0x409, platform = 3, encoding = 1], i) => {
        const length = nameBytes[i].length;
        [platform, encoding, lang, id, length, pos].forEach((n, j) => name.writeUInt16BE(n, 6 + 12 * i + 2 * j));
        pos += length;
    });
    tables.set('name', Buffer.concat([name, ...nameBytes]));
    const chars = Buffer.alloc(28);
    [0,1,3,cmap,0,12,4,16].forEach((n,i) => chars.writeUInt16BE(n,i*2));
    tables.set('cmap', chars);
    const os2 = Buffer.alloc(78);
    os2.writeUInt16BE(450, 4);
    os2.writeUInt16BE(flags, 62);
    tables.set('OS/2', os2.subarray(0, osSize));
    const head = Buffer.alloc(54);
    head.writeUInt16BE(headFlags, 44);
    tables.set('head', head.subarray(0, headSize));
    if (axis !== undefined) {
        const fvar = Buffer.alloc(36);
        fvar.writeUInt16BE(axis, 4);
        fvar.writeUInt16BE(1, 8);
        fvar.writeUInt16BE(20, 10);
        fvar.write('wght', 16);
        [100,450,950].forEach((n,i) => fvar.writeInt32BE(n * 65536, 20 + i * 4));
        tables.set('fvar', fvar);
    }
    if (hvgl) tables.set('hvgl',Buffer.alloc(1));
    const start = collection ? 20 : 0;
    const directory = Buffer.alloc(start + 12 + 16 * tables.size);
    if (collection) {
        directory.write('ttcf');
        [0x10000,2,start,0xffffffff].forEach((n,i) => directory.writeUInt32BE(n, 4 + 4 * i));
    }
    directory.write('OTTO', start);
    directory.writeUInt16BE(tables.size, start + 4);
    let offset = directory.length, cursor = start + 12;
    for (const [tag, bytes] of tables) {
        directory.write(tag, cursor);
        directory.writeUInt32BE(offset, cursor + 8);
        directory.writeUInt32BE(bytes.length, cursor + 12);
        cursor += 16;
        offset += bytes.length;
    }
    return Buffer.concat([directory, ...tables.values()]);
}

test('page fonts read face zero, Mac Roman, preferred English, styles and variable weights', async t => {
    const { api, memory, fonts, write } = fixture(t);
    const face = async options => {
        assert.equal(api.font(8, write(fontFile(options))), 1);
        await runeTextFontsReady(memory);
        const {family, weight, style} = [...fonts].at(-1);
        return [family,weight,style];
    };
    const names = [[1,'Legacy'],[16,'Neutral',0],[16,'Display']];
    assert.deepEqual(await face({ names, collection:true, flags:513, axis:16 }), ['Display','100 950','italic']);
    const mac = [[1, Buffer.from([67,97,102,142]), 0, 1, 0]];
    assert.deepEqual(await face({ names:mac, flags:512 }), ['Café','450','oblique']);
    assert.deepEqual(await face({names:[[1,'Famille',0x40c]], osSize:77, headFlags:3}), ['Famille','700','italic']);
    assert.deepEqual(await face({osSize:77, headFlags:3, headSize:53}), ['Base','400','normal']);
    assert.deepEqual(await face({axis:0}), ['Base','450','normal']);
});

test('invalid preferred records, directories and cmaps never register or block startup', t => {
    const { api, memory, fonts, write } = fixture(t);
    const bad = fontFile({ collection:true });
    bad.writeUInt32BE(100, 8);
    for (const bytes of [bad, fontFile({ names:[[1,'Legacy'],[16,'']] }),
            fontFile({ names:[[2,'Regular'],[1,'Famille',0x40c]] }),
            fontFile({names:[[16,'Invalid',0,3,9]]}), fontFile({cmap:8}), fontFile({hvgl:true})]) {
        assert.equal(api.font(8, write(bytes)), 0);
    }
    assert.equal(api.font(memory.buffer.byteLength - 2, 80), 0);
    assert.equal(runeTextFontsReady(memory), null);
    assert.equal(fonts.size, 0);
});

test('declared face ranges take precedence over axes and survive Wasm memory growth', async t => {
    const { api, memory, fonts, write } = fixture(t);
    api.font_weight(8, write(Buffer.from('bASe')), 450, 100, 599);
    api.font_weight(8, write(Buffer.from('Base')), 450, 200, 650);
    const font = fontFile({axis:16});
    assert.equal(api.font(8, write(font)), 1);
    memory.grow(1);
    new Uint8Array(memory.buffer).fill(0);
    await runeTextFontsReady(memory);
    const [face] = fonts;
    assert.equal(face.weight, '100 599');
    assert.deepEqual(Buffer.from(face.bytes), font);
    api.font_weight(0, 0, 0, 0, 0);
    assert.equal(api.font(8, write(font)), 1);
    await runeTextFontsReady(memory);
    assert.equal([...fonts].at(-1).weight, '100 950');
});

// A reactor that exports memory and rune_web_fonts_changed. Production
// instantiateRuneBrowser chooses first-cut files for this export set.
const fontReactor = Buffer.from('AGFzbQEAAAABBAFgAAADAgEABQMBAAgHIwIGbWVtb3J5AgAWcnVuZV93ZWJfZm9udHNfY2hhbmdlZAAACgQBAgAL', 'base64');
async function demandFixture(t) {
    const { doc } = fixture(t);
    const original = globalThis.fetch, requests = [];
    doc.createElement = () => ({ getContext: () => ({}) });
    globalThis.fetch = async url => {
        requests.push(url.pathname.split('/Fonts/')[1]);
        return new Response(readFileSync(url));
    };
    t.after(() => { globalThis.fetch = original; });
    async function mount() {
        const { instance } = await instantiateRuneBrowser(fontReactor, {}, { document: doc });
        const memory = instance.exports.memory;
        const bridge = createRuneTextImports(() => memory, doc, [], undefined, true);
        let changes = 0;
        const lifecycle = mountRuneTextFonts(memory, doc, () => ++changes);
        t.after(() => lifecycle.dispose());
        function run(text, family, size = 14, explicit = -1, mono = false) {
            const bytes = new Uint8Array(memory.buffer), data = Buffer.from(text), stack = Buffer.from(family);
            bytes.set(data, 256);
            bytes.set(stack, 1024);
            // A configured line defers metrics until configure. Demand is
            // decided at creation so these tests need no canvas polyfill.
            const id = bridge.create(256, data.length, 1024, stack.length, size, 400, 0, +mono, 1, 0, 40, 1, explicit);
            if (id) bridge.release(id);
            return id;
        }
        return { run, presented: lifecycle.presented, changes: () => changes, memory, bridge };
    }
    const first = await mount();
    assert.equal(requests.length, 4);
    return { first, requests, mount };
}

test('embedded Inter stays idle until a visible run uses the cut, including on a later island', async t => {
    const { first, requests, mount } = await demandFixture(t);
    assert.equal(first.run('', 'Inter'), 0);
    assert.ok(first.run('hidden', 'Inter', 0.001));
    first.run('ABC', 'IBM Plex Mono');
    first.run('123', 'IBM Plex Mono, Inter', 15, 0);
    first.run('你好', 'Missing Primary');
    first.run('abc', '', 15, -1, true);
    await first.presented();
    assert.equal(requests.length, 4);
    const second = await mount();
    assert.equal(requests.length, 4);
    second.run('Hello', '');
    assert.equal(requests.length, 7);
    first.run('Hello again', 'Inter');
    await Promise.all([first.presented(), second.presented()]);
    assert.equal(first.changes(), 1);
    assert.equal(second.changes(), 1);
    assert.equal(requests.length, 7);
});

test('explicit Inter demand latches before presentation even when Plex covers the run', async t => {
    const { first, requests } = await demandFixture(t);
    first.run('ế', 'IBM Plex Mono, "InTeR"');
    assert.equal(requests.length, 4);
    await first.presented();
    assert.equal(requests.length, 7);
    assert.equal(first.changes(), 1);
});

test('app-supplied Inter prevents a latched fallback from replacing it', async t => {
    const { first, requests } = await demandFixture(t);
    first.run('Hello', 'Inter');
    new Uint8Array(first.memory.buffer).set(regular);
    assert.equal(first.bridge.font(0, regular.byteLength), 1);
    await runeTextFontsReady(first.memory);
    await first.presented();
    assert.equal(requests.length, 4);
});
