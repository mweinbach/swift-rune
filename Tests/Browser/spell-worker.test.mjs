import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolveObjectURL } from 'node:buffer';
import { Worker as NodeWorker } from 'node:worker_threads';
import test from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { createRuneSpellImports, mountRuneSpelling } from '../../Sources/Rune/Resources/Web/rune-web-spell.mjs';
import { buildSpellWorkerScript } from '../../Sources/Rune/Resources/Web/rune-web-spell-worker.mjs';
import { decodeWordBatch } from '../../Sources/Rune/Resources/Web/rune-web-spell-client.mjs';
import { decodeWireFrame } from '../../Sources/Rune/Resources/Web/rune-web-wasm-worker.mjs';

const wasm = await readFile(new URL('../../Sources/Rune/Resources/Web/rune-spellbook.wasm', import.meta.url));

async function until(condition) {
    for (let i = 0; i < 1000; ++i) {
        if (condition()) return;
        await delay(5);
    }
    assert.fail('Timed out waiting for spell worker');
}

// Run the exact browser worker against the shipped guest, including real
// transfer-list detachment. Hold selected replies to exercise stale epochs.
function fixture(t, { blocked = false, dictionary } = {}) {
    const messages = [], workers = [], held = [], blobs = [];
    const watch = { hold: false, wakes: 0 };
    const previous = Object.getOwnPropertyDescriptor(globalThis, 'Worker');
    class BrowserWorker {
        constructor(url) {
            if (blocked) throw new Error('worker-src refused blob');
            blobs.push(resolveObjectURL(url).text());
            workers.push(this);
            const harness = [
                'const {parentPort} = require("node:worker_threads");',
                'const self = {postMessage: (data, transfer) => parentPort.postMessage(data, transfer)};',
                'parentPort.on("message", data => self.onmessage({data}));',
            ].join('\n');
            this.thread = new NodeWorker(harness + '\n' + buildSpellWorkerScript(), { eval: true });
            this.thread.on('message', data => {
                const deliver = () => this.onmessage?.({ data });
                if (watch.hold && data.kind === 'res') held.push(deliver);
                else deliver();
            });
            this.thread.on('error', error => this.onerror?.(error));
        }

        postMessage(message, transfer) {
            if (message.kind === 'req') {
                const packet = decodeWireFrame(new Uint8Array(message.frame));
                assert.equal(packet.ok, true);
                const op = packet.payload[0];
                const view = new DataView(packet.payload.buffer, packet.payload.byteOffset);
                const words = op === 3 ? view.getUint32(9 + 4 * view.getUint32(1, true), true) : 0;
                messages.push({ op, words });
            }
            this.thread.postMessage(message, transfer);
            if (transfer) assert.equal(message.frame.byteLength, 0);
        }

        terminate() { this.terminated = true; return this.thread.terminate(); }
    }
    Object.defineProperty(globalThis, 'Worker', { value: BrowserWorker, configurable: true });
    t.mock.method(globalThis, 'fetch', async url => {
        if (url.pathname.endsWith('.wasm')) return new Response(wasm);
        if (dictionary && url.pathname.endsWith('.dic')) return new Response(dictionary);
        return new Response(await readFile(new URL('./spell/' + url.pathname.split('/').pop(), import.meta.url)));
    });
    const memory = new WebAssembly.Memory({ initial: 8 });
    const win = new EventTarget(), doc = { defaultView: win, baseURI: 'https://rune.test/' };
    const api = createRuneSpellImports(() => memory, doc, ['en-US', 'de']);
    const dispose = mountRuneSpelling(memory, doc, () => watch.wakes++);
    const encoder = new TextEncoder(), decoder = new TextDecoder();
    function call(op, value) {
        const input = encoder.encode(value);
        new Uint8Array(memory.buffer).set(input);
        const size = api.spell_request(op, 0, input.length);
        api.spell_read(0, size);
        return new Uint8Array(memory.buffer, 0, size).slice();
    }
    t.after(async () => {
        dispose();
        if (previous) Object.defineProperty(globalThis, 'Worker', previous);
        else delete globalThis.Worker;
        await Promise.all(workers.map(worker => worker.thread.terminate()));
        for (const blob of blobs) assert.equal(await blob, buildSpellWorkerScript());
    });
    call(2, '["en-US"]');
    return {
        workers, messages, held, watch, win, dispose,
        select: tags => call(2, JSON.stringify(tags)),
        check: text => [...new Uint32Array(call(3, text).buffer)],
        suggest: word => JSON.parse(decoder.decode(call(4, word))),
        learn: word => call(5, word),
        ignore: word => call(6, word),
        release() { watch.hold = false; for (const deliver of held.splice(0)) deliver(); },
    };
}

test('worker replays newly learned words and returns UTF-8 spans with inline suggestions', async t => {
    const app = fixture(t);
    app.watch.hold = true;
    const text = '🐾 cafés walking teh qqqzz\nteh user@thing foo_bar';
    assert.deepEqual(app.check(text), []);
    await until(() => app.held.length === 1);
    app.learn('qqqzz');
    app.held.shift()();
    await until(() => app.held.length === 1);
    app.learn('whileadding');
    app.release();
    await until(() => app.watch.wakes === 1);
    assert.deepEqual(app.messages.map(x => x.op), [1, 5, 5]);
    assert.deepEqual(app.check(text), []);
    assert.deepEqual(app.check(text), []);
    await until(() => app.watch.wakes === 2);
    const expected = [...text.matchAll(/teh/g)].flatMap(match => {
        const start = Buffer.byteLength(text.slice(0, match.index));
        return [start, start + 3];
    });
    assert.deepEqual(app.check(text), expected);
    assert.ok(app.suggest('teh').includes('the'));
    assert.deepEqual(app.messages.map(x => x.op), [1, 5, 5, 3]);
    app.ignore('teh');
    assert.deepEqual(app.check(text), []);
    app.select([]);
    assert.equal(app.messages.at(-1).op, 2);
    app.dispose();
    assert.ok(app.workers[0].terminated);
});

test('worker drops stale checks and recovers from BFCache with fresh handles', async t => {
    const app = fixture(t);
    app.check('teh');
    await until(() => app.watch.wakes === 1);
    app.watch.hold = true;
    app.check('teh');
    await until(() => app.held.length === 1);
    app.learn('teh');
    app.release();
    assert.deepEqual(app.check('teh'), []);
    await until(() => app.suggest('wolk').includes('walk'));
    assert.equal(app.messages.filter(x => x.op === 4).length, 1);
    app.win.dispatchEvent(new Event('pagehide'));
    assert.equal(app.workers[0].terminated, true);
    assert.deepEqual(app.check('teh xxxzzz'), []);
    assert.equal(app.workers.length, 1);
    app.win.dispatchEvent(new Event('pageshow'));
    await until(() => app.check('teh xxxzzz').length === 2);
    assert.deepEqual(app.check('teh xxxzzz'), [4, 10]);
    assert.equal(app.workers.length, 2);
    app.dispose();
    const wakes = app.watch.wakes;
    app.win.dispatchEvent(new Event('pagehide'));
    app.win.dispatchEvent(new Event('pageshow'));
    assert.equal(app.watch.wakes, wakes);
});

test('large paragraphs resume after the in-flight limit and use bounded batches', async t => {
    const words = Array.from({length: 16_390}, (_, i) => 'rune' + String.fromCharCode(
        97 + i % 26, 97 + Math.floor(i / 26) % 26, 97 + Math.floor(i / 676)));
    const app = fixture(t, { dictionary: [words.length, ...words].join('\n') + '\n' });
    const text = [...words, 'zzzerror'].join(' ');
    app.check(text);
    await until(() => app.check(text).length > 0);
    assert.deepEqual(app.check(text), [text.length - 8, text.length]);
    const batches = app.messages.filter(x => x.op === 3).map(x => x.words);
    assert.deepEqual(batches, [4096, 4096, 4096, 4096, 7]);
});

test('CSP failure selects local spelling without dropping edits', async t => {
    const app = fixture(t, { blocked: true });
    await until(() => app.check('teh').length === 2);
    assert.deepEqual(app.check('teh'), [0, 3]);
    assert.ok(app.suggest('teh').includes('the'));
    assert.deepEqual(app.workers, []);
});

test('two retries bound a repeatedly faulting guest and invalidate pending work', async t => {
    const app = fixture(t);
    for (let i = 0; i < 3; ++i) {
        await until(() => app.check('teh').length === 2);
        app.workers[i].onerror();
        await Promise.resolve();
        assert.ok(app.workers[i].terminated);
        assert.deepEqual(app.check('teh'), []);
    }
    assert.equal(app.workers.length, 3);
    assert.deepEqual(app.check('teh'), []);
});

test('a malformed status, span or suggestion fails the entire batch', () => {
    for (const data of [[], [1,0,0,0], [1,0,0,0,3], [1,0,0,0,0,17,0,0,0],
        [1,0,0,0,1,0,0,0,0,0], [1,0,0,0,0,1,0,0,0,1,0,0,0,0,0,0,0],
        [1,0,0,0,0,1,0,0,0,0,0,0,0,1,0,0,0]]) {
        assert.throws(() => decodeWordBatch(Uint8Array.from(data), 1), RangeError);
    }
});
