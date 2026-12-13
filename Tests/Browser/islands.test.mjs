import assert from 'node:assert/strict';
import test from 'node:test';
import { mountRuneFrameClock, wakeRuneBrowser } from '../../Sources/Rune/Resources/Web/rune-web-wake.mjs';
import { mountRuneIslands, selectRuneIsland } from '../../Sources/Rune/Resources/Web/rune-web-islands.mjs';

test('scoped reactor selection restores the original slot through nested calls, errors and stale replies', () => {
    let selected = 0, starts = 0;
    const api = {
        memory: new WebAssembly.Memory({initial:1}),
        rune_web_select_canvas(id) {
            if (id === 9) return -1;
            const old = selected;
            selected = id;
            return old;
        },
        __main_void() { ++starts; },
        inspect: () => selected,
        nested: f => [selected, f(), selected],
        failure() { throw Error('lost device'); }
    };
    const a = selectRuneIsland(api,1).exports, b = selectRuneIsland(api,2).exports;
    assert.equal(a.memory,api.memory);
    assert.equal(a.__main_void(),0);
    assert.equal(starts,0);
    assert.deepEqual(a.nested(b.inspect),[1,2,1]);
    assert.throws(() => b.failure(),/lost device/);
    assert.equal(selected,0);
    assert.equal(selectRuneIsland(api,9).exports.failure(),0);
    assert.equal(selected,0);
});

test('independent frame clocks sharing one memory wake together and detach independently', () => {
    const memory = new WebAssembly.Memory({initial:1});
    let a = 0, b = 0, id = 0;
    const original = [globalThis.requestAnimationFrame,globalThis.cancelAnimationFrame];
    const pending = new Map();
    globalThis.requestAnimationFrame = fn => { pending.set(++id,fn); return id; };
    globalThis.cancelAnimationFrame = id => pending.delete(id);
    function tick() {
        const frames = [...pending.values()];
        pending.clear();
        for (const frame of frames) frame(0);
    }
    const first = mountRuneFrameClock(memory, () => ++a, () => Infinity, () => 1);
    const second = mountRuneFrameClock(memory, () => ++b, () => Infinity, () => 1);
    try {
        first.start();
        second.start();
        wakeRuneBrowser(memory);
        wakeRuneBrowser(memory);
        assert.equal(pending.size,2);
        tick();
        assert.deepEqual([a,b],[2,2]);
        wakeRuneBrowser(memory);
        second.dispose();
        tick();
        assert.deepEqual([a,b],[3,2]);
        first.dispose();
        wakeRuneBrowser(memory);
        assert.equal(pending.size,0);
    } finally {
        first.dispose();
        second.dispose();
        [globalThis.requestAnimationFrame,globalThis.cancelAnimationFrame] = original;
    }
});

test('mount, explicit redraw and replacement release only the targeted browser surface', async () => {
    class Canvas {
        constructor(id) { this.id = id; this.busy = false; }
        hasAttribute() { return this.busy; }
    }
    const root = new Canvas('root'), target = new Canvas('secondary');
    root.ownerDocument = {defaultView:{HTMLCanvasElement:Canvas}, getElementById:()=>target};
    const memory = new WebAssembly.Memory({initial:1});
    let active = 0, commands = [{kind:'mount',slot:1,canvasId:'secondary'}];
    const ready = [], disposals = [], redraw = [];
    const api = {
        memory, rune_web_select_canvas(id) { const before = active; active = id; return before; },
        rune_web_buffer() { return 256; },
        rune_web_island_ready(slot, ok) { ready.push([slot,ok]); },
        slot() { return active; },
        rune_web_islands() {
            if (!commands.length) return 0;
            const bytes = new TextEncoder().encode(JSON.stringify(commands));
            commands = [];
            new Uint8Array(memory.buffer,256,bytes.length).set(bytes);
            return bytes.length;
        }
    };
    let schedule;
    const page = mountRuneIslands(root,{exports:api},{},(canvas,instance,options,group) => {
        if (!group.child) { group.services.canvas = root; schedule = group.requestSync; }
        const id = instance.exports.slot();
        assert.equal(canvas.busy,false);
        canvas.busy = true;
        return {
            ready:Promise.resolve(), requestRedraw:()=>redraw.push(id),
            dispose() { if (canvas.busy) disposals.push(id); canvas.busy = false; }
        };
    });
    await page.ready;
    assert.deepEqual(ready,[[1,1]]);
    commands = [{kind:'redraw',slot:1,canvasId:'secondary'}];
    schedule();
    schedule();
    await Promise.resolve();
    assert.deepEqual(redraw,[1]);
    commands = [{kind:'unmount',slot:1,canvasId:'secondary'}, {kind:'mount',slot:2,canvasId:'secondary'}];
    schedule();
    await Promise.resolve();
    await Promise.resolve();
    assert.deepEqual(ready,[[1,1],[2,1]]);
    assert.deepEqual(disposals,[1]);
    page.dispose();
    assert.deepEqual(disposals,[1,2,0]);
    assert.equal(target.busy,false);
});

test('retiring a warming canvas releases startup and ignores its late rejection', async () => {
    class Canvas { hasAttribute() { return false; } }
    const child = new Canvas(), root = new Canvas();
    root.ownerDocument = {defaultView:{HTMLCanvasElement:Canvas}, getElementById:() => child};
    const memory = new WebAssembly.Memory({initial:1}), reports = [], disposed = [];
    let commands = [{kind:'mount', slot:1, canvasId:'chart'}], schedule, reject;
    const api = {
        memory, rune_web_select_canvas() { return 0; }, rune_web_buffer() { return 128; },
        rune_web_island_ready(slot, ok) { reports.push([slot, ok]); },
        rune_web_islands() {
            if (!commands.length) return 0;
            const bytes = new TextEncoder().encode(JSON.stringify(commands));
            commands = [];
            new Uint8Array(memory.buffer, 128, bytes.length).set(bytes);
            return bytes.length;
        }
    };
    const warm = new Promise((_, fail) => { reject = fail; });
    let generation = 0;
    const page = mountRuneIslands(root, {exports:api}, {}, (canvas, instance, options, group) => {
        if (!group.child) { group.services.canvas = root; schedule = group.requestSync; }
        const id = canvas === child ? ++generation : 0;
        return {ready:id === 1 ? warm : Promise.resolve(), dispose() { disposed.push(id); }};
    });
    commands = [{kind:'unmount',slot:1,canvasId:'chart'}, {kind:'mount',slot:2,canvasId:'chart'}];
    schedule();
    await page.ready;
    assert.deepEqual(disposed, [1]);
    assert.deepEqual(reports, [[2,1]]);
    reject(Error('retired adapter'));
    await Promise.resolve();
    assert.deepEqual(reports, [[2,1]]);
    page.dispose();
    page.dispose();
    assert.deepEqual(disposed, [1,2,0]);
});

test('closing an initializing page releases its readiness barrier and preserves real startup errors', async () => {
    const api = {rune_web_islands:() => 0, rune_web_select_canvas:() => 0};
    let disposals = 0;
    const page = mountRuneIslands({}, {exports:api}, {}, () => ({
        ready:new Promise(() => {}), dispose() { ++disposals; }
    }));
    page.dispose();
    await page.ready;
    assert.equal(disposals,1);
    const failure = mountRuneIslands({}, {exports:api}, {}, (_, __, ___, group) => ({
        ready:Promise.resolve().then(() => { group.disposeChildren(); throw Error('adapter failed'); }),
        dispose() { assert.fail(); }
    }));
    await assert.rejects(failure.ready, /adapter failed/);
});

test('failed canvas mounts carry their individual error through the exchange buffer', async t => {
    class Canvas {}
    const root = new Canvas();
    root.ownerDocument = {defaultView: {HTMLCanvasElement: Canvas}, getElementById: () => null};
    const memory = new WebAssembly.Memory({initial: 1}), errors = [], logs = [];
    const commands = [
        {kind: 'failure', slot: 0, canvasId: 'unsupported', message: 'custom compositor'},
        {kind: 'mount', slot: 1, canvasId: 'météo'},
        {kind: 'mount', slot: 2, canvasId: 'missing'}
    ];
    const api = {
        memory, rune_web_select_canvas() { return 0; }, rune_web_buffer() { return 256; },
        rune_web_islands() {
            if (!commands.length) return 0;
            const bytes = new TextEncoder().encode(JSON.stringify(commands.splice(0)));
            new Uint8Array(memory.buffer, 256, bytes.length).set(bytes);
            return bytes.length;
        },
        rune_web_island_failed(slot, size) {
            const message = new TextDecoder().decode(new Uint8Array(memory.buffer, 256, size));
            errors.push([slot, message]);
        }
    };
    t.mock.method(console, 'warn', () => {});
    t.mock.method(console, 'error', (...args) => logs.push(args));
    const page = mountRuneIslands(root, {exports: api}, {}, (canvas, instance, options, group) => {
        group.services.canvas = root;
        return {ready: Promise.resolve(), dispose() {}};
    });
    await page.ready;
    page.dispose();
    assert.deepEqual(errors, [
        [1, 'cannot mount web island #météo: Missing Rune canvas'],
        [2, 'cannot mount web island #missing: Missing Rune canvas']
    ]);
    assert.deepEqual(logs, [['Rune could not mount canvas #unsupported', 'custom compositor']]);
});
