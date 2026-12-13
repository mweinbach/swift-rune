// Execute the shipped Blob scripts and real Wasm modules on separate threads.
import assert from 'node:assert/strict';
import { resolveObjectURL } from 'node:buffer';
import { readFile } from 'node:fs/promises';
import test from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { Worker as NodeWorker } from 'node:worker_threads';
import { createRuneHighlightImports, disposeRuneHighlights } from '../../Sources/Rune/Resources/Web/rune-web-highlights.mjs';
import { createRuneMermaidImports, disposeRuneMermaid } from '../../Sources/Rune/Resources/Web/rune-web-mermaid.mjs';
import { createGuestWorker } from '../../Sources/Rune/Resources/Web/rune-web-guest-worker.mjs';
import { encodeWireFrame, decodeWireFrame } from '../../Sources/Rune/Resources/Web/rune-web-wasm-worker.mjs';
import { replace } from './canvas-host.mjs';

const diagram = await WebAssembly.compile(await readFile(new URL('../../scripts/mermaid/mermaid.wasm', import.meta.url)));
const lexer = await readFile(new URL('../../scripts/highlights/highlights.wasm', import.meta.url));

async function until(condition) {
    for (let i = 0; i < 1000; ++i) {
        if (condition()) return;
        await delay(5);
    }
    assert.fail('The guest worker did not settle');
}

function browser(t) {
    const page = new EventTarget(), active = new Set();
    replace(t, globalThis, 'addEventListener', page.addEventListener.bind(page));
    replace(t, globalThis, 'removeEventListener', page.removeEventListener.bind(page));
    class BrowserWorker {
        constructor(url) {
            active.add(this);
            this.start = resolveObjectURL(url).text().then(script => {
                if (!active.has(this)) return;
                const prefix = [
                    'const {parentPort} = require("node:worker_threads");',
                    'const self = {postMessage:(value, list) => parentPort.postMessage(value, list)};',
                    'parentPort.on("message", data => self.onmessage({data}));'
                ].join('\n');
                this.thread = new NodeWorker(prefix + '\n' + script, {eval:true});
                this.thread.on('message', data => this.onmessage?.({data}));
                this.thread.on('error', error => this.onerror?.(error));
            });
        }
        postMessage(value, list = []) {
            const data = structuredClone(value, {transfer:list});
            this.start.then(() => this.thread?.postMessage(data, data.frame ? [data.frame] : []));
        }
        terminate() {
            active.delete(this);
            this.thread?.terminate();
        }
    }
    replace(t, globalThis, 'Worker', BrowserWorker);
    t.after(() => { for (const worker of active) worker.terminate(); });
    return {active, page};
}

function counted(text) {
    const bytes = new TextEncoder().encode(text);
    const result = new Uint8Array(4 + bytes.length);
    new DataView(result.buffer).setUint32(0, bytes.length, true);
    result.set(bytes, 4);
    return result;
}

test('Mermaid transfers a validated RW01 request and survives page suspension', async t => {
    const {active, page} = browser(t);
    const memory = new WebAssembly.Memory({initial:1}), replies = [];
    let loaded = false;
    const api = {
        rune_web_mermaid_ready(attempt, ok) { loaded = ok === 1 && attempt === 1n; },
        rune_web_mermaid_reply(id, length) {
            if (!length) return replies.push(null);
            memory.grow(1);
            assert.equal(mermaid(5, 0n, 0, 0, 0, 0, 100, length), length);
            replies.push(decodeWireFrame(new Uint8Array(memory.buffer, 100, length).slice()));
        }
    };
    const {mermaid} = createRuneMermaidImports(() => memory, () => api, async () => diagram);
    t.after(() => disposeRuneMermaid(memory));
    assert.equal(mermaid(0, 1n, 0, 0, 0, 0, 0, 0), 0);
    await until(() => loaded);
    assert.equal(mermaid(8), 2);
    const payload = Uint8Array.of(5, 144, 1, 0, 0, ...counted('flowchart TD\nA --> B'));
    const request = encodeWireFrame(1, 17, payload);
    new Uint8Array(memory.buffer).set(request);
    assert.equal(mermaid(10, 18n, 0, request.length), 0);
    assert.equal(mermaid(10, 17n, 0, request.length), 1);
    assert.equal(mermaid(10, 17n, 0, request.length), 0);
    await until(() => replies.length === 1);
    assert.equal(replies[0].requestId, 17);
    assert.equal(replies[0].kind, 2);
    assert.deepEqual([...replies[0].payload], [4, 1]);
    assert.equal(mermaid(10, 17n, 0, request.length), 1);
    page.dispatchEvent(new Event('pagehide'));
    assert.equal(active.size, 0);
    assert.equal(replies[1], null);
    page.dispatchEvent(new Event('pageshow'));
    await until(() => mermaid(8) === 2);
    disposeRuneMermaid(memory);
    assert.equal(active.size, 0);
    assert.equal(mermaid(8), -1);
});

test('dedicated lexer and isolated live sessions share the compiled module only', async t => {
    const {active} = browser(t);
    replace(t, globalThis, 'fetch', async () => new Response(lexer, {headers:{'Content-Type':'application/wasm'}}));
    const memory = new WebAssembly.Memory({initial:1});
    let ready = 0, result;
    const api = {rune_web_highlights_reply(id, count) {
        assert.ok(count >= 16);
        memory.grow(1);
        assert.equal(highlights(0, 24, id + 1, 0, 0, 0, count), -1);
        assert.equal(highlights(0, 24, id, 0, 0, 0, count), count);
        result = decodeWireFrame(new Uint8Array(memory.buffer, 0, count).slice());
    }};
    const {highlights} = createRuneHighlightImports(() => memory, () => ++ready, () => api);
    t.after(() => disposeRuneHighlights(memory));
    assert.equal(highlights(0, 22), -1);
    await until(() => ready > 0);
    assert.equal(highlights(0, 22), 1);
    const live = highlights(0, 15);
    assert.ok(live > 0);
    const size = highlights(live, 17);
    const payload = Uint8Array.of(1, 62, 0, 0, ...counted('fn main() { let x = 7; }'));
    const request = encodeWireFrame(1, 0xffffffff, payload);
    new Uint8Array(memory.buffer).set(request);
    assert.equal(highlights(0, 23, -1, 0, 0, 0, request.length), 1);
    await until(() => result);
    assert.equal(result.requestId, 0xffffffff);
    assert.equal(result.kind, 2);
    assert.ok(result.payload.length > 0 && result.payload.length % 8 === 0);
    assert.equal(highlights(live, 17), size);
    disposeRuneHighlights(memory);
    assert.equal(active.size, 0);
});

test('a failed worker or a timeout releases queued work and selects synchronous fallback', async t => {
    let active, blocked = false;
    class StalledWorker {
        constructor() {
            if (blocked) throw Error('Blocked by CSP');
            active = this;
        }
        postMessage(data) {
            if (data.kind === 'init') queueMicrotask(() => this.onmessage?.({data:{kind:'ready'}}));
        }
        terminate() { active = null; }
    }
    replace(t, globalThis, 'Worker', StalledWorker);
    const replies = [];
    const options = {script:() => '', maxInput:64, maxOutput:64, deadline:20,
        ready() {}, reply(id, bytes) { replies.push([id, bytes]); }};
    const worker = createGuestWorker(diagram, options);
    t.after(() => worker.dispose());
    worker.start();
    await until(() => worker.active);
    const stale = active.onmessage;
    assert.equal(worker.post(5, encodeWireFrame(1, 5, Uint8Array.of(7))), true);
    await until(() => replies.length);
    assert.equal(active, null);
    assert.equal(worker.active, false);
    assert.deepEqual(replies, [[0, null]]);
    stale({data:{kind:'ready'}});
    assert.equal(worker.active, false);
    blocked = true;
    const fallback = createGuestWorker(diagram, options);
    fallback.start();
    assert.equal(fallback.active, false);
    assert.equal(fallback.loading, false);
    fallback.dispose();
});
