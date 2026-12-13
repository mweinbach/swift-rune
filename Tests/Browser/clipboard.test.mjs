import test from 'node:test';
import assert from 'node:assert/strict';
import { mountRuneClipboard } from '../../Sources/Rune/Resources/Web/rune-clipboard.mjs';

function fixture({ active = true, board = {}, field = null, route = () => false, clipboardImage } = {}) {
    const errors = [], sent = [], native = new Map(), requests = [];
    const target = {};
    const doc = {
        addEventListener(type, handler) { native.set(type, handler); },
        hasFocus() { return true; },
        defaultView: {
            navigator: { clipboard: board, userActivation: { isActive: active } },
            DOMException,
            ClipboardItem: class { constructor(data) { this.data = data; } },
            CustomEvent: class { constructor(type, init) { Object.assign(this, { type }, init); } }
        }
    };
    const canvas = {ownerDocument: doc, dispatchEvent(event) { errors.push(event.detail); }};
    const fields = {clipboardTarget(node) { return node === target ? field : null; }};
    const {signal} = new AbortController();
    function send(event) {
        sent.push(event);
        const result = route(event, requests);
        bridge.drain();
        return result;
    }
    const bridge = mountRuneClipboard(canvas, fields, send, () => requests.splice(0), signal, { clipboardImage });
    function fire(type, data, trusted = true) {
        const event = {
            type, target: field ? target : canvas, isTrusted: trusted, clipboardData: data,
            preventDefault() { this.defaultPrevented = true; }
        };
        native.get(type)(event);
        return event;
    }
    return {bridge, errors, sent, requests, fire, win: doc.defaultView, doc};
}

test('denied or inactive reads answer once and expose the refusal without clipboard contents', async () => {
    for (const active of [true, false]) {
        let reads = 0;
        const f = fixture({active, board: { async readText() {
            reads++;
            throw new DOMException('Access denied', 'NotAllowedError');
        } }});
        f.requests.push({operation: 'read', id: '1', forms: 'text'});
        f.bridge.drain();
        await new Promise(resolve => setImmediate(resolve));
        assert.equal(reads, active ? 1 : 0);
        assert.deepEqual(f.sent, [{kind: 'clipboardReply', key: '1', clipboard: undefined}]);
        assert.equal(f.errors[0].name, 'NotAllowedError');
    }
});

test('a rejected native cut preserves the selection and secure copy never exports it', () => {
    const f = fixture({field: 'plain', route(event, queue) {
        if (event.kind !== 'clipboardCut') return true;
        queue.push({operation:'selection', content:{text:'selected'}});
        return true;
    }});
    const rejected = f.fire('cut', {setData() { throw new Error('read-only'); }});
    assert.equal(rejected.defaultPrevented, true);
    assert.deepEqual(f.sent.map(e => e.kind), ['clipboardCut', 'clipboardCancelCut']);
    assert.equal(f.errors.length, 1);
    const writes = [];
    const copied = f.fire('cut', {setData(type, value) { writes.push([type, value]); }});
    assert.equal(copied.defaultPrevented, true);
    assert.deepEqual(writes, [['text/plain','selected']]);
    assert.equal(f.sent.at(-1).kind, 'clipboardCommitCut');
    const secure = fixture({field:'password'});
    assert.equal(secure.fire('copy', {}).defaultPrevented, true);
    assert.equal(secure.fire('cut', {}).defaultPrevented, true);
    assert.deepEqual(secure.sent, []);
});

test('only a trusted paste supplies data and password editors request plain text', () => {
    const f = fixture({field: 'password', route() { return true; }});
    const types = [];
    const data = {getData(mime) { types.push(mime); return 'input'; }, files: []};
    f.fire('paste', data, false);
    assert.deepEqual(types, []);
    const event = f.fire('paste', data);
    assert.deepEqual(types, ['text/plain']);
    assert.equal(event.defaultPrevented, true);
    assert.equal(f.sent[0].clipboard.text, 'input');
});

test('a read requested after a write observes the completed system write', async () => {
    let complete, contents = 'previous';
    const f = fixture({board: {
        async writeText(text) {
            await new Promise(resolve => { complete = resolve; });
            contents = text;
        },
        async readText() { return contents; }
    }});
    f.requests.push({operation:'write', content:{text:'new'}}, {operation:'read', id:'2', forms:'text'});
    f.bridge.drain();
    assert.deepEqual(f.sent, []);
    complete();
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(f.sent, [{kind:'clipboardReply', key:'2', clipboard:{text:'new'}}]);
});

test('an asynchronously normalized image retains its browser file offer through the paste callback', async () => {
    const { webFile, claimWebFile, releaseWebFile } = await import('../../Sources/Rune/Resources/Web/rune-clipboard.mjs');
    let resolve, claimed;
    const file = {
        name: 'cover.png', type: 'image/png', size: 3,
        arrayBuffer: () => new Promise(done => { resolve = done; })
    };
    const { fire } = fixture({route(event, requests) {
        if (event.kind === 'clipboardPrepareImagePaste') {
            requests.push({operation: 'eventRead', id: '1'});
            return true;
        }
        if (event.kind === 'clipboardReply') {
            const { id } = event.clipboard.files[0];
            assert.equal(webFile(id), file);
            assert.equal(claimWebFile(id), true);
            claimed = id;
        }
    }});
    const input = fire('paste', {getData() { return ''; }, files: [file]});
    assert.equal(input.defaultPrevented, true);
    resolve(new Uint8Array([1, 2, 3]).buffer);
    await new Promise(done => setImmediate(done));
    assert.equal(webFile(claimed), file);
    releaseWebFile(claimed);
    assert.equal(webFile(claimed), undefined);
});

test('an image write starts during activation and owns its single completion, sealing later reads', async () => {
    const stages = [];
    const done = Promise.withResolvers();
    const f = fixture({
        board: {
            async write(items) {
                stages.push('request');
                const data = items[0].data['image/png'];
                assert.ok(data instanceof Promise);
                const blob = await data;
                stages.push('encoded');
                assert.equal(blob.type, 'image/png');
                const sig = new Uint8Array(await blob.slice(0, 8).arrayBuffer());
                assert.deepEqual([...sig], [137, 80, 78, 71, 13, 10, 26, 10]);
            },
            async readText() { stages.push('read'); return 'done'; }
        },
        clipboardImage(id, mode) {
            assert.equal(id, '45');
            if (mode === 0) { stages.push('current'); return true; }
            assert.equal(mode, 1);
            stages.push('extract');
            return { width: 1, height: 1, bytes: new Uint8Array([255, 0, 0, 255]) };
        },
        route(event) {
            if (event.kind === 'clipboardReply') done.resolve();
            return true;
        }
    });
    f.requests.push({ operation: 'writeImage', id: '45' }, { operation: 'read', id: '46', forms: 'text' });
    f.bridge.drain();
    assert.deepEqual(stages, ['request']);
    await done.promise;
    assert.deepEqual(stages, ['request', 'extract', 'current', 'encoded', 'read']);
    assert.deepEqual(f.sent, [
        { kind: 'clipboardCopyAck', key: '45', ok: true, error: undefined },
        { kind: 'clipboardReply', key: '46', clipboard: { text: 'done' } }
    ]);
});

test('permission denial, empty offers, and image supersession report a terminal acknowledgment', async () => {
    for (const operation of ['unsupported', 'writeImage', 'write']) {
        let extracted = false;
        const f = fixture({ active: false, clipboardImage() { extracted = true; } });
        f.requests.push({ operation, id: '7', content: { text: 'private' } });
        f.bridge.drain();
        await new Promise(resolve => setImmediate(resolve));
        assert.equal(extracted, false);
        assert.equal(f.sent.length, 1);
        assert.equal(f.sent[0].kind, 'clipboardCopyAck');
        assert.equal(f.sent[0].ok, false);
        assert.ok(!f.sent[0].error.includes('private'));
    }
    let written = false;
    const f = fixture({
        board: { async write(items) { await items[0].data['image/png']; written = true; } },
        clipboardImage(_id, mode) {
            return mode === 0 ? false : { width: 1, height: 1, bytes: new Uint8Array(4) };
        }
    });
    f.requests.push({ operation: 'writeImage', id: '42' });
    f.bridge.drain();
    for (let i = 0; i < 100 && !f.sent.length; ++i) await new Promise(resolve => setTimeout(resolve, 5));
    assert.equal(written, false);
    assert.deepEqual(f.sent, [{ kind: 'clipboardCopyAck', key: '42', ok: false, error: 'superseded' }]);
});

test('a 12 MP camera paste uses item-only offers, bounded canvases and one retry', async () => {
    for (const kind of ['convertToBlob', 'toBlob']) {
        const file = {name: 'photo.jpg', type: 'image/jpeg', size: 5_000_000};
        const {fire, win, doc, sent} = fixture({route(event, requests) {
            if (event.kind === 'clipboardPrepareImagePaste') {
                requests.push({operation:'eventRead', id:'5'});
                return true;
            }
        }});
        const draws = [];
        let closed = false, lookups = 0;
        const bitmap = {width: 4032, height: 3024, close() { closed = true; }};
        win.createImageBitmap = async source => {
            assert.equal(source, file);
            return bitmap;
        };
        const canvas = {getContext() {
            return {drawImage(source, x, y, w, h) {
                assert.equal(source, bitmap);
                assert.deepEqual([x, y, w, h], [0, 0, canvas.width, canvas.height]);
                draws.push([w, h]);
            }};
        }};
        const encode = () => draws.length === 1
            ? {size: 33 * 1024 * 1024}
            : new Blob([new Uint8Array([1, 2, 3])], {type: 'image/png'});
        if (kind === 'convertToBlob') {
            win.OffscreenCanvas = class { constructor() { return canvas; } };
            canvas.convertToBlob = encode;
        } else {
            doc.createElement = () => canvas;
            canvas.toBlob = callback => callback(encode());
        }
        const item = {kind: 'file', type: file.type, getAsFile() { ++lookups; return file; }};
        const e = fire('paste', {getData: () => '', files: [], items: [{kind: 'string'}, item]});
        assert.ok(e.defaultPrevented);
        await new Promise(resolve => setImmediate(resolve));
        assert.equal(lookups, 1);
        assert.equal(draws.length, 2);
        assert.ok(draws[0][0] * draws[0][1] <= 4_000_000);
        assert.ok(Math.abs(draws[0][0] / draws[0][1] - 4 / 3) < 0.001);
        assert.deepEqual(draws[1], draws[0].map(n => Math.floor(n / 2)));
        const reply = sent.find(e => e.kind === 'clipboardReply');
        assert.equal(reply.clipboard.png, 'AQID');
        assert.equal(reply.clipboard.files[0].name, file.name);
        assert.equal(closed, true);
        assert.equal(canvas.width + canvas.height, 0);
    }
});

test('secure paste never queries item files or offers photos', () => {
    const {fire, sent} = fixture({field:'password'});
    let calls = 0;
    fire('paste', {getData: () => 'text', files: [], items:[
        {kind:'file', type:'image/png', getAsFile() { calls++; }}
    ]});
    assert.equal(calls, 0);
    assert.ok(!sent.some(e => e.kind === 'clipboardPrepareImagePaste' || e.clipboard?.files));
});

function appPasteFixture() {
    const listeners = new Map();
    const doc = {
        body: { nodeType: 1 }, documentElement: { nodeType: 1 }, defaultView: {},
        addEventListener(type, handler) {
            if (type === 'paste') listeners.set(handler, handler);
        }
    };
    function island({ full = false, ime = true, suppress = false, handled = true } = {}) {
        const sent = [], controller = new AbortController();
        const proxy = { nodeType: 1, tagName: 'TEXTAREA' };
        const canvas = { nodeType: 1, ownerDocument: doc };
        const mirror = {
            nodeType: 1,
            contains(node) { return node === this || this === node.parentElement || this === node.parentElement?.parentElement; },
            addEventListener(type, handler) { if (type === 'paste') this.paste = handler; }
        };
        const fields = {
            appImeActive: () => ime,
            activeEditor: () => proxy,
            clipboardTarget: node => node === proxy && doc.activeElement === proxy ? 'plain' : null
        };
        mountRuneClipboard(canvas, fields, event => { sent.push(event); return handled; }, () => [], controller.signal, {
            surfaces: [mirror], suppressPaste: () => suppress, allowDocumentPaste: full
        });
        return { mirror, proxy, canvas, sent, controller };
    }
    function paste(target, options = {}) {
        const event = {
            type: 'paste', isTrusted: true, target, defaultPrevented: false,
            clipboardData: { files: [], getData: type => ({ 'text/plain': 'hello', 'text/html': '<b>hello</b>' })[type] ?? '' },
            preventDefault() { this.defaultPrevented = true; }, ...options
        };
        target.parentElement?.paste?.(event);
        for (const fn of listeners.values()) fn(event);
        return event.defaultPrevented;
    }
    return { doc, island, paste };
}

test('app IME paste follows the selected accessibility mirror exactly once across bubbling and shadow roots', () => {
    const { doc, island, paste } = appPasteFixture();
    const first = island(), second = island({ handled: false });
    doc.activeElement = second.proxy;
    const button = { nodeType: 1, tagName: 'BUTTON', parentElement: second.mirror };
    assert.equal(paste(button), false);
    assert.equal(second.sent.length, 1);
    assert.equal(second.sent[0].kind, 'clipboardPaste');
    assert.equal(second.sent[0].clipboard.html, '<b>hello</b>');
    assert.equal(paste(doc.body, { composedPath: () => [button, second.mirror] }), false);
    assert.equal(second.sent.length, 2);
    assert.equal(first.sent.length, 0);
    second.controller.abort();
    paste(button);
    assert.equal(second.sent.length, 2);
});

test('app IME leaves native editing, other islands, inactive fields and preempted pastes alone', () => {
    const { doc, island, paste } = appPasteFixture();
    const { mirror, sent, proxy } = island();
    const label = { nodeType: 1, parentElement: mirror };
    doc.activeElement = doc.body;
    assert.equal(paste(doc.body), false);
    doc.activeElement = proxy;
    const editor = { nodeType: 1, parentElement: mirror, getAttribute: k => k === 'contenteditable' ? 'true' : null };
    for (const target of [editor, { nodeType: 3, parentElement: editor },
        { nodeType: 1, tagName: 'INPUT', parentElement: mirror }, { nodeType: 1 }]) {
        assert.equal(paste(target), false);
    }
    assert.equal(paste(label, { isTrusted: false }), false);
    assert.equal(paste(label, { defaultPrevented: true }), true);
    doc.activeElement = { tagName: 'TEXTAREA' };
    assert.equal(paste(label), false);
    const plain = island({ ime: false });
    doc.activeElement = plain.proxy;
    assert.equal(paste({ nodeType: 1, parentElement: plain.mirror }), false);
    assert.deepEqual(plain.sent, []);
    assert.deepEqual(sent, []);
    doc.activeElement = proxy;
    assert.equal(paste(doc.body), true);
    assert.equal(sent.length, 1);
});

test('fullscreen app IME catches body pastes and respects middle-paste suppression', () => {
    for (const suppress of [true, false]) {
        const { doc, island, paste } = appPasteFixture();
        const { sent } = island({ full: true, suppress });
        doc.activeElement = doc.body;
        assert.equal(paste(doc.body), true);
        assert.equal(sent.length, suppress ? 0 : 1);
    }
});
