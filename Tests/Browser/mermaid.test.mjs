import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import {
    createRuneMermaidImports, disposeRuneMermaid, validateMermaidHeader, validateMermaidModule,
} from '../../Sources/Rune/Resources/Web/rune-web-mermaid.mjs';
import { fetchRuneGuest } from '../../Sources/Rune/Resources/Web/rune-web-guest.mjs';

const binary = await readFile(new URL('../../scripts/mermaid/mermaid.wasm', import.meta.url));
const module = await WebAssembly.compile(binary);
const tick = () => new Promise(resolve => setImmediate(resolve));
const encoder = new TextEncoder();
const decoder = new TextDecoder();

function fixture(load) {
    const memory = new WebAssembly.Memory({initial: 8});
    const events = [], measurements = [];
    const data = () => new Uint8Array(memory.buffer);
    const api = {
        rune_web_mermaid_ready(attempt, loaded) {
            events.push([attempt, loaded]);
        },
        rune_web_mermaid_measure(kind, length, count) {
            // Swift is allowed to allocate here, detaching the previous memory.
            if (!measurements.length) memory.grow(1);
            const bytes = 24 + length + (kind === 0 ? count * 12 : 0);
            assert.equal(mermaid(6, 0n, 0, 0, 0, 0, 0, bytes), bytes);
            const view = new DataView(memory.buffer);
            assert.ok(view.getFloat32(0, true) > 0);
            measurements.push([kind, decoder.decode(data().subarray(24, 24 + length))]);
            if (kind === 0) {
                view.setFloat32(0, length * 7, true);
                view.setFloat32(4, 18, true);
                return view.getBigUint64(0, true);
            }
            if (count > 0) {
                view.setUint32(0, 0, true);
                view.setUint32(4, length, true);
                view.setFloat32(8, 14, true);
                assert.equal(mermaid(7, 0n, 0, 0, 0, 0, 0, 12), 12);
            }
            return 1n;
        },
    };
    const {mermaid} = createRuneMermaidImports(() => memory, () => api, load);
    function invoke(operation, argument, source, options = []) {
        const text = encoder.encode(source);
        data().set(text, 0);
        data().set(options, text.length);
        return mermaid(operation, argument, 0, text.length, text.length, options.length, 0, 0);
    }
    function receive(count) {
        assert.ok(count > 0);
        assert.equal(mermaid(5, 0n, 0, 0, 0, 0, 0, count), count);
        assert.equal(mermaid(5, 0n, 0, 0, 0, 0, 0, count), -1);
        return data().slice(0, count);
    }
    return {mermaid, invoke, receive, events, measurements, dispose: () => disposeRuneMermaid(memory)};
}

// Independent little-endian MD01 style packet, with an unlimited max width.
function style() {
    const buffer = new ArrayBuffer(512), view = new DataView(buffer);
    let end = 0;
    function byte(n) { view.setUint8(end++, n); }
    function float(n) { view.setFloat32(end, n, true); end += 4; }
    function word(n) { view.setUint32(end, n, true); end += 4; }
    for (const b of encoder.encode('MD01')) byte(b);
    byte(1);
    for (let i = 0; i < 10; ++i) [0.3, 0.5, 0.1, 1].forEach(float);
    [13, 400, 0, 0].forEach(float);
    [0, 0, 0].forEach(byte);
    float(Infinity); float(0.75); word(400); byte(1);
    word(24); word(256); float(512 * 512); word(4096); word(65536);
    byte(0); byte(0);
    return new Uint8Array(buffer, 0, end);
}

test('pinned Mermaid guest declares only the expected imports and exports', async () => {
    assert.equal(createHash('sha256').update(binary).digest('hex'),
        '4815751724bdecfe5f02f04048b92262900a661556e6a7d4deeeca62cf8173ef');
    assert.ok(validateMermaidHeader(binary));
    assert.ok(validateMermaidModule(module));
    const empty = binary.subarray(0, 8);
    assert.ok(validateMermaidHeader(empty));
    assert.ok(!validateMermaidModule(await WebAssembly.compile(empty)));
    assert.ok(!validateMermaidHeader(binary.subarray(0, 7)));
    assert.ok(!validateMermaidHeader(encoder.encode('<html>no guest</html>')));
    const oversized = new Uint8Array(16 * 1024 * 1024 + 1);
    oversized.set(empty);
    assert.ok(!validateMermaidHeader(oversized));
});

test('streaming and fallback downloads reject HTML, false lengths and unknown interfaces', async () => {
    const original = globalThis.fetch;
    try {
        const fetchGuest = () => fetchRuneGuest('diagram.wasm', undefined, 64, validateMermaidHeader, validateMermaidModule);
        for (const [bytes, headers, message] of [
            [binary.subarray(0, 8), {'Content-Type': ' Text/Html ; charset=utf8'}, /HTML/],
            [binary.subarray(0, 8), {'Content-Type': 'application/xhtml+xml'}, /HTML/],
            [binary.subarray(0, 8), {'Content-Length': '65'}, /response/],
            [binary.subarray(0, 65), {'Content-Length': '8'}, /Oversized/],
            [binary.subarray(0, 8), {}, /interface/],
        ]) {
            globalThis.fetch = () => new Response(bytes, {headers});
            await assert.rejects(fetchGuest(), message);
        }
    } finally {
        globalThis.fetch = original;
    }
});

test('obsolete and disposed WebAssembly loads never notify the reactor', async () => {
    const started = [];
    const host = fixture((url, signal) => new Promise((resolve, reject) => started.push({url, signal, resolve, reject})));
    host.invoke(0, 1n, 'old.wasm');
    host.invoke(0, 2n, 'current.wasm');
    await tick();
    assert.deepEqual(started.map(item => item.url), ['old.wasm', 'current.wasm']);
    assert.ok(started[0].signal.aborted);
    started[0].resolve(module);
    started[1].reject(Error('offline'));
    await tick();
    assert.deepEqual(host.events, [[2n, 0]]);
    host.invoke(0, 3n, 'retry.wasm');
    await tick();
    host.dispose();
    assert.ok(started[2].signal.aborted);
    started[2].resolve(module);
    await tick();
    assert.deepEqual(host.events, [[2n, 0]]);
    assert.equal(host.invoke(2, 400n, 'flowchart TD\nA --> B'), -1);
});

test('real guest returns diagrams, steady state and SVG using reactor text measurements', async () => {
    const host = fixture(async () => module);
    const source = 'flowchart TD\nA[Start] -->|ok| B[Finish]';
    assert.equal(host.invoke(0, 11n, 'mermaid.wasm'), 0);
    assert.equal(host.invoke(2, 400n, source), -1);
    await tick();
    assert.deepEqual(host.events, [[11n, 1]]);
    assert.equal(host.invoke(2, 400n, source), 1);
    assert.equal(host.invoke(2, 1n, source), 0);
    assert.equal(host.invoke(2, 400n, 'kanban\nA'), 0);
    const scene = host.receive(host.invoke(3, 0n, source, style()));
    assert.deepEqual([...scene.subarray(0, 7)], [77, 68, 48, 49, 2, 0, 1]);
    assert.ok(decoder.decode(scene).includes('Finish'));
    const growing = host.receive(host.invoke(3, 1n, source, style()));
    assert.equal(growing[5], 1);
    const svg = host.receive(host.invoke(4, 1n, source, style()));
    assert.deepEqual([...svg.subarray(0, 6)], [77, 68, 48, 49, 3, 1]);
    assert.equal(new DataView(svg.buffer).getUint32(6, true), svg.length - 10);
    assert.ok(decoder.decode(svg.subarray(10)).includes('<svg'));
    assert.ok(host.measurements.some(([kind, text]) => kind === 0 && text === 'Start'));
    assert.ok(host.measurements.some(([kind, text]) => kind === 1 && text === 'Finish'));
    assert.equal(host.mermaid(3, 0n, -1, 100, 0, 0, 0, 0), -1);
    assert.equal(host.invoke(2, 400n, source), 1);
    assert.equal(host.invoke(1, 0n, ''), 0);
    assert.equal(host.invoke(2, 400n, source), -1);
    host.dispose();
});
