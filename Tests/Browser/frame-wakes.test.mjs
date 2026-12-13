import assert from 'node:assert/strict';
import test from 'node:test';
import { clockChange, mountRuneCanvasCoverage, mountRuneFrameClock, wakeRuneBrowser } from '../../Sources/Rune/Resources/Web/rune-web-wake.mjs';

test('resume detects a time-zone change, suspension drift or wall-clock adjustment', () => {
    const before = {wall:5000, mono:1000, zone:-60};
    const change = (wall, mono, zone = -60) => clockChange(before, {wall, mono, zone});
    assert.equal(change(10100, 6000), null);
    assert.equal(change(7999, 2000), null);
    assert.equal(change(8000, 2000), 'significant_time');
    assert.equal(change(3000, 1000), 'system_clock');
    assert.equal(change(3000, 1100, 0), 'time_zone');
    assert.equal(change(Infinity, 2000), null);
    assert.equal(change(4000, NaN), null);
});

test('a resting host uses no callbacks, replaces a later timer, and follows each display refresh while active', () => {
    let now = 0, next = Infinity, drawn = 0, id = 0;
    const frames = new Map(), timers = new Map();
    const old = Object.fromEntries(['requestAnimationFrame', 'cancelAnimationFrame', 'setTimeout', 'clearTimeout']
        .map(key => [key, globalThis[key]]));
    globalThis.requestAnimationFrame = fn => { frames.set(++id, fn); return id; };
    globalThis.cancelAnimationFrame = key => frames.delete(key);
    globalThis.setTimeout = (fn, ms) => { timers.set(++id, {fn, at:now+ms}); return id; };
    globalThis.clearTimeout = key => timers.delete(key);
    const memory = new WebAssembly.Memory({initial:1});
    const host = mountRuneFrameClock(memory, () => { drawn++; }, () => next, () => now);
    function display(hz = 144) {
        const batch = [...frames.values()];
        frames.clear();
        now += 1000 / hz;
        for (const fn of batch) fn(now);
    }
    try {
        host.start();
        assert.equal(drawn, 1);
        assert.equal(frames.size + timers.size, 0);
        wakeRuneBrowser(memory, 2);
        wakeRuneBrowser(memory, 1);
        wakeRuneBrowser(memory, 3);
        assert.equal(timers.size, 1);
        const [{fn, at}] = timers.values();
        assert.ok(at >= 980 && at <= 985);
        now = at;
        timers.clear();
        fn();
        display();
        assert.equal(drawn, 1); // timer woke before the display deadline
        now = 1000;
        next = 0;
        for (const hz of [60, 120, 144]) {
            const before = drawn;
            for (let i = 0; i < hz; i++) display(hz);
            assert.equal(drawn - before, hz);
        }
        assert.equal(timers.size, 0);
        next = Infinity;
        display();
        assert.equal(frames.size + timers.size, 0);
        wakeRuneBrowser(memory, 1);
        wakeRuneBrowser(memory, 0);
        wakeRuneBrowser(memory, 0);
        assert.equal(timers.size, 0);
        assert.equal(frames.size, 1);
        host.dispose();
        wakeRuneBrowser(memory, 0);
        assert.equal(frames.size + timers.size, 0);
    } finally {
        host.dispose();
        for (const [key, value] of Object.entries(old)) {
            if (value === undefined) delete globalThis[key]; else globalThis[key] = value;
        }
    }
});

test('DPR and resize events coalesce before display and retire when drawn, paused or disposed', async t => {
    const old = [globalThis.requestAnimationFrame, globalThis.cancelAnimationFrame];
    t.after(() => { [globalThis.requestAnimationFrame, globalThis.cancelAnimationFrame] = old; });
    const callbacks = new Map();
    let id = 0, draws = 0;
    globalThis.requestAnimationFrame = fn => { callbacks.set(++id, fn); return id; };
    globalThis.cancelAnimationFrame = key => callbacks.delete(key);
    const host = mountRuneFrameClock({}, () => { ++draws; host.resize(); }, () => Infinity, () => 0);
    host.start();
    host.request();
    const retired = callbacks.get(id);
    host.resize();
    host.resize();
    assert.equal(draws, 1);
    await Promise.resolve();
    assert.equal(draws, 2);
    assert.equal(callbacks.size, 0);
    retired();
    assert.equal(draws, 2);
    host.request();
    host.resize();
    callbacks.get(id)();
    await Promise.resolve();
    assert.equal(draws, 3);
    host.resize();
    host.pause();
    await Promise.resolve();
    assert.equal(draws, 3);
    host.afterPresentation();
    host.resize();
    host.dispose();
    await Promise.resolve();
    assert.equal(draws, 3);
});

test('shared-memory Live wakes ignore a consumed value and redraw only the affected canvas', async () => {
    const memory = new WebAssembly.Memory({initial:1});
    const frames = new Map(), counts = [0, 0], live = [false, false];
    const saved = [globalThis.requestAnimationFrame, globalThis.cancelAnimationFrame];
    let next = 0, probes = 0;
    globalThis.requestAnimationFrame = callback => { frames.set(++next, callback); return next; };
    globalThis.cancelAnimationFrame = id => frames.delete(id);
    const clocks = counts.map((_, i) => mountRuneFrameClock(memory, () => {
        counts[i]++;
        wakeRuneBrowser(memory, -1); // poll updated a sample which this frame consumes
        live[i] = false;
    }, () => Infinity, () => 0, () => { probes++; return live[i]; }));
    try {
        clocks.forEach(clock => clock.start());
        assert.equal(probes, 0);
        await Promise.resolve();
        assert.equal(probes, 2);
        assert.equal(frames.size, 0);
        live[1] = true;
        wakeRuneBrowser(memory, -1);
        wakeRuneBrowser(memory, -1);
        await Promise.resolve();
        assert.equal(probes, 4);
        assert.equal(frames.size, 1);
        const [render] = frames.values();
        frames.clear();
        render();
        await Promise.resolve();
        assert.deepEqual(counts, [1, 2]);
        assert.equal(frames.size, 0);
        live[0] = true;
        wakeRuneBrowser(memory, -1);
        clocks[0].dispose();
        await Promise.resolve();
        assert.equal(frames.size, 0);
    } finally {
        clocks.forEach(clock => clock.dispose());
        [globalThis.requestAnimationFrame, globalThis.cancelAnimationFrame] = saved;
    }
});

test('a covered canvas replaces a suspended rAF with polling and ignores retired callbacks', () => {
    const memory = new WebAssembly.Memory({initial: 1});
    let now = 0, id = 0, draws = 0, polls = 0, peers = 0;
    const frames = new Map(), timers = new Map();
    const old = Object.fromEntries(['requestAnimationFrame', 'cancelAnimationFrame', 'setTimeout', 'clearTimeout']
        .map(key => [key, globalThis[key]]));
    globalThis.requestAnimationFrame = fn => { frames.set(++id, fn); return id; };
    globalThis.cancelAnimationFrame = key => frames.delete(key);
    globalThis.setTimeout = (fn, ms) => { timers.set(++id, {fn, at: now + ms}); return id; };
    globalThis.clearTimeout = key => timers.delete(key);
    const fire = () => {
        const [[key, {fn, at}]] = timers;
        timers.delete(key);
        now = at;
        fn();
    };
    const main = mountRuneFrameClock(memory, () => draws++, () => 0, () => now, undefined,
        {pollHidden() { return [0.5, 0, Infinity][polls++]; }});
    const peer = mountRuneFrameClock(memory, () => assert.fail('hidden startup drew a frame'), () => 0, () => now,
        undefined, {hidden: true, pollHidden() { return ++peers === 1 ? 0.08 : Infinity; }});
    try {
        main.start();
        const [stale] = frames.values();
        peer.start();
        assert.equal(frames.size, 1);
        assert.equal(timers.size, 1);
        fire();
        assert.equal(now, 80);
        assert.equal(peers, 2);
        assert.equal(timers.size, 0);
        peer.dispose();
        main.setCovered(true);
        assert.equal(frames.size, 0);
        stale();
        assert.equal(draws, 1);
        fire();
        assert.equal(polls, 1);
        const [oldTimer] = timers.values();
        assert.equal(oldTimer.at, 580);
        wakeRuneBrowser(memory, 0);
        oldTimer.fn();
        assert.equal(polls, 1);
        assert.equal(timers.size, 1);
        fire();
        assert.equal(polls, 2);
        fire();
        assert.equal(now, 97); // An overdue poll never enters a zero-delay loop.
        assert.equal(polls, 3);
        assert.equal(frames.size + timers.size, 0);
        wakeRuneBrowser(memory, 1);
        const [paused] = timers.values();
        main.setCovered(false);
        main.setCovered(false);
        paused.fn();
        assert.equal(polls, 3);
        assert.equal(timers.size, 0);
        assert.equal(frames.size, 1);
        const [restored] = frames.values();
        frames.clear();
        restored();
        assert.equal(draws, 2);
        main.setCovered(true);
        main.pause();
        assert.equal(frames.size + timers.size, 0);
    } finally {
        main.dispose();
        peer.dispose();
        for (const [key, value] of Object.entries(old)) {
            if (value === undefined) delete globalThis[key]; else globalThis[key] = value;
        }
    }
});

test('offscreen and document coverage share one wake state, local to each canvas', () => {
    const observers = new Map(), clocks = [], events = [];
    class IntersectionObserver {
        constructor(fn) { this.notify = fn; }
        observe(canvas) { this.canvas = canvas; observers.set(canvas, this); }
        disconnect() { observers.delete(this.canvas); }
    }
    const ownerDocument = {hidden: false, defaultView: {IntersectionObserver}};
    function mount(id) {
        const canvas = {ownerDocument};
        const wasm = {
            rune_web_poll_hidden() {},
            rune_web_occluded(covered) {
                events.push([id, covered]);
                return id === 'changed' && !covered ? 1 : 0;
            }
        };
        const coverage = mountRuneCanvasCoverage(canvas, wasm, {
            setCovered(value, redraw) { clocks.push([id, value, redraw]); }
        });
        const observer = observers.get(canvas);
        return {...coverage, show(value) { observer.notify([{target: canvas, isIntersecting: value}]); }};
    }
    const board = mount('changed'), clean = mount('clean');
    board.show(false);
    board.show(false);
    board.setHidden(true);
    board.setSurfaceBlocked(true);
    board.show(true);
    board.setHidden(false);
    assert.deepEqual(events, [['changed', 1]]);
    board.setSurfaceBlocked(false);
    clean.show(false);
    clean.show(true);
    clean.dispose();
    clean.show(false);
    board.dispose();
    assert.equal(observers.size, 0);
    assert.deepEqual(events, [['changed', 1], ['changed', 0], ['clean', 1], ['clean', 0]]);
    assert.deepEqual(clocks, [
        ['changed', true, false], ['changed', false, true],
        ['clean', true, false], ['clean', false, false]
    ]);
});

test('a clean reveal stays asleep until the next deadline', () => {
    let now = 0, next = Infinity, draws = 0;
    const timers = new Map();
    const original = [globalThis.setTimeout, globalThis.clearTimeout];
    globalThis.setTimeout = (fn, ms) => { timers.set(fn, ms); return fn; };
    globalThis.clearTimeout = fn => timers.delete(fn);
    const clock = mountRuneFrameClock({}, () => draws++, () => next, () => now,
                                     undefined, {hidden: true, pollHidden: () => Infinity});
    try {
        clock.start();
        clock.setCovered(false, false);
        assert.equal(draws, 0);
        assert.equal(timers.size, 0);
        clock.setCovered(true);
        next = 0.25;
        clock.setCovered(false, false);
        assert.equal(timers.size, 1);
        assert.ok([...timers.values()][0] >= 230);
        assert.equal(draws, 0);
    } finally {
        clock.dispose();
        [globalThis.setTimeout, globalThis.clearTimeout] = original;
    }
});

test('visible maintenance and quiet app wakes poll before asking for a display frame', async () => {
    let now = 0, id = 0, drawn = 0, polls = 0, next = 10;
    const timers = new Map(), frames = new Map();
    const saved = new Map(['requestAnimationFrame', 'cancelAnimationFrame', 'setTimeout', 'clearTimeout']
        .map(key => [key, globalThis[key]]));
    globalThis.setTimeout = (fn, ms) => { timers.set(++id, {fn, at: now + ms}); return id; };
    globalThis.clearTimeout = key => timers.delete(key);
    globalThis.requestAnimationFrame = fn => { frames.set(++id, fn); return id; };
    globalThis.cancelAnimationFrame = key => frames.delete(key);
    const memory = new WebAssembly.Memory({initial:1});
    const host = mountRuneFrameClock(memory, () => drawn++, () => next, () => now, undefined, {
        pollVisible() { polls++; return next; }
    });
    function fireTimer() {
        const [key, {fn, at}] = timers.entries().next().value;
        timers.delete(key);
        now = at;
        fn();
    }
    try {
        host.start();
        assert.equal(drawn, 1);
        assert.equal(frames.size, 0);
        assert.equal(timers.size, 1);
        next = Infinity;
        fireTimer();
        assert.equal(now, 10000);
        assert.equal(polls, 1);
        assert.equal(timers.size + frames.size, 0);

        wakeRuneBrowser(memory);
        wakeRuneBrowser(memory);
        assert.equal(polls, 1, 'never call back through WASI during an import');
        await Promise.resolve();
        assert.equal(polls, 2);
        assert.equal(drawn, 1);
        assert.equal(frames.size, 0);
        next = 0.050;
        wakeRuneBrowser(memory);
        await Promise.resolve();
        assert.equal(timers.size, 1);
        assert.equal(frames.size, 0);
        next = 0;
        fireTimer();
        assert.equal(frames.size, 1);
        assert.equal(drawn, 1);
        const display = frames.values().next().value;
        frames.clear();
        next = Infinity;
        display();
        assert.equal(drawn, 2);
        assert.equal(frames.size + timers.size, 0);

        const before = polls;
        wakeRuneBrowser(memory);
        host.dispose();
        await Promise.resolve();
        assert.equal(polls, before, 'disposed clocks must discard a queued app wake');
    } finally {
        host.dispose();
        for (const [key, value] of saved) {
            if (value === undefined) delete globalThis[key];
            else globalThis[key] = value;
        }
    }
});
