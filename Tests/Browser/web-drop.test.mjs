import assert from 'node:assert/strict';
import test from 'node:test';
import { MAX_DROP_FILES, decodeDropState, dragMeta, hasDraggedFiles, mountRuneDrop } from '../../Sources/Rune/Resources/Web/rune-web-drop.mjs';

// Mirrors the canvas drop routing cases of upstream bridge.test.mjs (bf28c3b5a).

class Target {
    constructor() { this.listeners = new Map(); }
    addEventListener(type, fn) { (this.listeners.get(type) ?? this.listeners.set(type, []).get(type)).push(fn); }
    fire(type, event) { for (const fn of this.listeners.get(type) ?? []) fn({ type, ...event }); }
}

function dragEvent({ files = [], types = ['Files'], effectAllowed = 'all', x = 10, y = 20, mods = {}, relatedTarget = null } = {}) {
    let prevented = false;
    const dataTransfer = { types, files, effectAllowed, dropEffect: '' };
    return {
        event: { dataTransfer, clientX: x, clientY: y, relatedTarget, ...mods, preventDefault() { prevented = true; } },
        get prevented() { return prevented; },
        dataTransfer,
    };
}

function setup({ state = 0, editor = false } = {}) {
    const canvas = new Target();
    const sent = [];
    let word = state;
    const offered = [], settled = [], fallbacks = [];
    mountRuneDrop([canvas], {
        send: event => { sent.push(event); return true; },
        dropState: () => word,
        point: event => ({ x: event.clientX, y: event.clientY }),
        offer: files => { const out = files.map((f, i) => ({ id: i + 1, name: f.name, type: f.type, size: f.size })); offered.push(out); return out; },
        settle: list => settled.push(list),
        fallbackEffect: () => (editor ? 'copy' : 'none'),
        fallback: (event, files) => fallbacks.push(files.map(f => f.name)),
    });
    return { canvas, sent, offered, settled, fallbacks, setWord: w => { word = w; } };
}

test('file drags report position, modifiers and effectAllowed and adopt the host effect', () => {
    const { canvas, sent } = setup({ state: 2 });
    const drag = dragEvent({ effectAllowed: 'copyMove', mods: { shiftKey: true, metaKey: true } });
    canvas.fire('dragover', drag.event);
    assert.ok(drag.prevented);
    assert.deepEqual(sent.at(-1), { kind: 'file_drag_over', shift: true, ctrl: false, alt: false, cmd: true, allowed: 'copyMove', x: 10, y: 20 });
    assert.equal(drag.dataTransfer.dropEffect, 'move');
});

test('with no Rune target the dropEffect falls back to copy over a focused field, else none', () => {
    const focused = setup({ editor: true });
    const a = dragEvent();
    focused.canvas.fire('dragenter', a.event);
    assert.equal(a.dataTransfer.dropEffect, 'copy');
    const idle = setup();
    const b = dragEvent();
    idle.canvas.fire('dragover', b.event);
    assert.equal(b.dataTransfer.dropEffect, 'none');
});

test('unsupported non-file drags are ignored', () => {
    const { canvas, sent } = setup();
    const drag = dragEvent({ types: ['text/html'] });
    canvas.fire('dragover', drag.event);
    assert.equal(drag.prevented, false);
    assert.equal(sent.length, 0);
});

test('leaving to a surface child is not a leave; leaving the canvas is reported once', () => {
    const { canvas, sent } = setup();
    canvas.fire('dragover', dragEvent().event);
    canvas.fire('dragleave', dragEvent({ relatedTarget: canvas }).event);
    assert.equal(sent.filter(e => e.kind === 'file_drag_leave').length, 0);
    canvas.fire('dragleave', dragEvent({ relatedTarget: null }).event);
    canvas.fire('dragleave', dragEvent({ relatedTarget: null }).event);
    assert.equal(sent.filter(e => e.kind === 'file_drag_leave').length, 1);
});

test('a claimed drop offers the files, settles them and skips the field paste', () => {
    const { canvas, sent, offered, settled, fallbacks, setWord } = setup();
    const files = [{ name: 'a.png', type: 'image/png', size: 4 }, { name: 'b.txt', type: 'text/plain', size: 2 }];
    setWord(8);
    const drop = dragEvent({ files });
    canvas.fire('drop', drop.event);
    assert.ok(drop.prevented);
    assert.equal(sent.at(-1).kind, 'file_drop');
    assert.deepEqual(sent.at(-1).files, offered[0]);
    assert.deepEqual(settled, offered);
    assert.deepEqual(fallbacks, []);
});

test('an unclaimed drop falls back to the focused-field paste with every file', () => {
    const { canvas, fallbacks } = setup();
    canvas.fire('drop', dragEvent({ files: [{ name: 'note.txt', type: 'text/plain', size: 3 }] }).event);
    assert.deepEqual(fallbacks, [['note.txt']]);
});

test('a drop without files ends an active drag; a huge drop is capped', () => {
    const { canvas, sent, offered } = setup();
    canvas.fire('dragover', dragEvent().event);
    canvas.fire('drop', dragEvent({ files: [] }).event);
    assert.equal(sent.at(-1).kind, 'file_drag_leave');
    const many = Array.from({ length: MAX_DROP_FILES + 5 }, (_, i) => ({ name: `f${i}`, type: '', size: 1 }));
    canvas.fire('drop', dragEvent({ files: many }).event);
    assert.equal(offered.at(-1).length, MAX_DROP_FILES);
});

test('helpers: Files detection across DOMStringList shapes, meta defaults and state decoding', () => {
    assert.equal(hasDraggedFiles({ dataTransfer: { types: { contains: t => t === 'Files' } } }), true);
    assert.equal(hasDraggedFiles({ dataTransfer: { types: new Set(['Files']) } }), true);
    assert.equal(hasDraggedFiles({ dataTransfer: { types: [], files: [{}] } }), true);
    assert.equal(hasDraggedFiles({}), false);
    assert.equal(dragMeta({ dataTransfer: {} }).allowed, 'all');
    assert.deepEqual(decodeDropState(3 | 8), { effect: 'link', claimed: true });
    assert.deepEqual(decodeDropState(undefined), { effect: 'none', claimed: false });
});

test('plain text hovers expose modifiers and coordinates without reading the payload', () => {
    const { canvas, sent } = setup({ state: 2 });
    const over = dragEvent({ types: ['text/plain'], effectAllowed: 'copyMove', mods: { altKey: true } });
    over.dataTransfer.getData = () => assert.fail('read attempted during protected mode');
    canvas.fire('dragover', over.event);
    assert.equal(over.prevented, true);
    assert.equal(over.dataTransfer.dropEffect, 'move');
    assert.deepEqual(sent, [{ kind: 'text_drag_over', shift: false, ctrl: false, alt: true, cmd: false, allowed: 'copyMove', x: 10, y: 20 }]);
});

test('unclaimed text preserves browser defaults, even over a focused field', () => {
    const { canvas, sent, offered, fallbacks } = setup({ editor: true });
    const drag = dragEvent({ types: ['text/plain'] });
    canvas.fire('dragover', drag.event);
    assert.equal(drag.prevented, false);
    assert.equal(drag.dataTransfer.dropEffect, '');
    const drop = dragEvent({ types: ['text/plain'] });
    drop.dataTransfer.getData = () => 'plain';
    canvas.fire('drop', drop.event);
    assert.equal(drop.prevented, false);
    assert.equal(sent.at(-1).kind, 'text_drop');
    assert.equal(sent.at(-1).text, 'plain');
    assert.deepEqual(offered, []);
    assert.deepEqual(fallbacks, []);
});

test('claimed text suppresses the default and empty or blocked payloads end the drag', () => {
    const { canvas, sent } = setup({ state: 8 });
    const drop = dragEvent({ types: new Set(['text/plain']) });
    drop.dataTransfer.getData = type => type === 'text/plain' ? 'a\n🙂' : '';
    canvas.fire('drop', drop.event);
    assert.equal(sent.at(-1).text, 'a\n🙂');
    assert.equal(drop.prevented, true);
    for (const reader of [() => '', () => { throw new Error('denied'); }]) {
        const empty = dragEvent({ types: ['text/plain'] });
        empty.dataTransfer.getData = reader;
        canvas.fire('drop', empty.event);
        assert.equal(sent.at(-1).kind, 'file_drag_leave');
        assert.equal(empty.prevented, false);
    }
});

test('browser file representations win when a drag also advertises plain text', () => {
    const { canvas, sent } = setup({ state: 8 });
    const mixed = dragEvent({ types: ['text/plain', 'Files'], files: [{ name: 'a.txt' }] });
    mixed.dataTransfer.getData = () => assert.fail('unexpected file representation fallback');
    canvas.fire('dragover', mixed.event);
    canvas.fire('drop', mixed.event);
    assert.deepEqual(sent.map(event => event.kind), ['file_drag_over', 'file_drop']);
});
