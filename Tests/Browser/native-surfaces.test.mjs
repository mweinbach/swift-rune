import assert from 'node:assert/strict';
import test from 'node:test';
import {installSurface, createRuneSurfaceHost} from '../../Sources/Rune/Resources/Web/rune-web-surfaces.mjs';

class VideoFrame {
    constructor(w, h) { this.codedWidth = w; this.codedHeight = h; this.closed = 0; }
    close() { this.closed++; }
}
class ImageBitmap {
    constructor(width, height) { this.width = width; this.height = height; this.closed = 0; }
    close() { this.closed++; }
}
class HTMLCanvasElement {
    constructor(width, height) { this.width = width; this.height = height; }
}
class OffscreenCanvas {
    constructor(width, height) { this.width = width; this.height = height; }
}
class HTMLVideoElement {
    videoWidth = 8;
    videoHeight = 4;
    readyState = 2;
}

function makeHost(id) {
    const calls = [], reports = [], staged = [], scenes = [], commands = [{action: 'install', id, token: 9}];
    let redraws = 0, response;
    const memory = new WebAssembly.Memory({initial: 1});
    const offset = 140;
    function encode(value) {
        const bytes = new TextEncoder().encode(JSON.stringify(value));
        new Uint8Array(memory.buffer, offset, bytes.length).set(bytes);
        return bytes.length;
    }
    const wasm = {
        memory,
        rune_web_buffer(size) { assert.equal(size, 0); return offset; },
        rune_web_surface_next() { return commands.length ? encode(commands.splice(0)) : 0; },
        rune_web_surface_push(...args) {
            calls.push(args);
            return response ?? (args[2] === 0 ? 3 : 1);
        },
        rune_web_surface_clear(token) { calls.push(['clear', token]); return true; },
        rune_web_surface_error(...args) { reports.push(args); },
        rune_web_surface_canvas() { return scenes.length ? encode(scenes) : 0; }
    };
    const stage = {canvas: {}, drawImage: (...args) => staged.push(args), clearRect() {}};
    const doc = {
        defaultView: {VideoFrame, ImageBitmap, HTMLCanvasElement, OffscreenCanvas, HTMLVideoElement},
        createElement() { return {getContext: () => stage}; }
    };
    const host = createRuneSurfaceHost(wasm, {doc, wake() { redraws++; }});
    host.drain();
    return {
        host, calls, reports, commands, scenes, stage, staged, surface: globalThis.rune.surface(id),
        redraws: () => redraws, respond(value) { response = value; }
    };
}

test('registration preserves a prior namespace, and stale handles do not reach replacements', () => {
    const original = globalThis.rune;
    const previous = () => 'old';
    globalThis.rune = {surface: previous, other: 1};
    const submitted = [];
    try {
        assert.throws(() => installSurface('', () => {}, () => {}), /empty/);
        const first = installSurface('chart', value => submitted.push(value), () => submitted.push('clear'));
        const prior = globalThis.rune.surface('chart');
        assert.throws(() => globalThis.rune.surface(5), /string/);
        assert.throws(() => globalThis.rune.surface('unknown'), /not registered/);
        prior.push('one');
        prior.clear();
        const second = installSurface('chart', () => 'source unavailable', () => {});
        first();
        assert.throws(() => prior.clear(), /unregistered/);
        assert.throws(() => globalThis.rune.surface('chart').push('two'), /source unavailable/);
        second();
        assert.deepEqual(submitted, ['one', 'clear']);
        assert.equal(globalThis.rune.surface, previous);
        assert.equal(globalThis.rune.other, 1);
    } finally {
        if (original === undefined) delete globalThis.rune;
        else globalThis.rune = original;
    }
});

test('per-mount object ids, direct copies and WebGL staging remain isolated', () => {
    const a = makeHost('a'), b = makeHost('b');
    try {
        const external = [
            new VideoFrame(8, 4), new ImageBitmap(8, 4), new HTMLCanvasElement(8, 4),
            new OffscreenCanvas(8, 4), new HTMLVideoElement()
        ];
        for (const [index, object] of external.entries()) {
            a.surface.push(object);
            assert.deepEqual(a.calls.at(-1), [9, index + 1, index, 8, 4]);
            const draw = {externalID: index + 1, width: 8, height: 4};
            assert.equal(a.host.textureSource(draw, true), object);
            const staged = index === 0 || index === 3;
            assert.equal(a.host.textureSource(draw, false), staged ? a.stage.canvas : object);
            if (index === 1) {
                assert.equal(a.host.textureSource({...draw, flipY: true}, false), a.stage.canvas);
                assert.equal(a.host.textureSource({...draw, premultipliedAlpha: true}, false), a.stage.canvas);
            }
        }
        assert.equal(a.staged.length, 4);
        assert.equal(a.redraws(), 5);
        const other = new VideoFrame(16, 9);
        b.surface.push(other);
        assert.equal(b.host.textureSource({externalID: 1, width: 16, height: 9}, true), other);
        a.surface.clear();
        assert.equal(a.redraws(), 6);
        assert.deepEqual(a.calls.at(-1), ['clear', 9]);
        a.host.dispose();
        assert.equal(external[0].closed, 1);
        assert.equal(external[1].closed, 0);
        assert.equal(other.closed, 0);
        assert.throws(() => a.surface.clear(), /unregistered/);
        b.commands.push({action: 'release', token: 1, close: true});
        b.host.drain();
        assert.equal(other.closed, 1);
        b.host.dispose();
        assert.equal(other.closed, 1);
    } finally {
        a.host.dispose();
        b.host.dispose();
    }
    assert.equal(globalThis.rune, undefined);
});

test('invalid frames are rejected before crossing WASM and failed imports release ownership', () => {
    assert.equal(createRuneSurfaceHost({}), null);
    const {host, surface, calls, respond} = makeHost('invalid');
    try {
        assert.throws(() => surface.push({}), /Expected VideoFrame/);
        const decoded = new HTMLVideoElement();
        decoded.readyState = 1;
        assert.throws(() => surface.push(decoded), /not yet decoded/);
        for (const width of [0, -1, NaN, 4.1, 8193]) {
            const bad = new VideoFrame(width, 1);
            assert.throws(() => surface.push(bad), /8192/);
            assert.equal(bad.closed, 1);
        }
        assert.deepEqual(calls, []);
        const good = new VideoFrame(4, 3);
        good.displayWidth = 8;
        good.displayHeight = 6;
        respond(0);
        assert.throws(() => surface.push(good), /unavailable/);
        assert.deepEqual(calls[0], [9, 1, 0, 8, 6]);
        assert.equal(good.closed, 1);
    } finally {
        host.dispose();
    }
});

test('Canvas2D applies clip, orientation, alpha, flip, inversion and restores state on failure', () => {
    const {host, surface, scenes, reports} = makeHost('draw');
    try {
        const image = new HTMLCanvasElement(12, 10);
        surface.push(image);
        scenes.push({externalID: 1, flipY: true, invert: true, plan: {
            srcSize: [12, 10], alpha: 0.75, smoothing: false,
            clip: [3, 4, 5, 6], transform: [0, 1, -1, 0, 9, 11]
        }});
        const events = [];
        const ctx = {};
        for (const name of ['save', 'beginPath', 'rect', 'clip', 'transform', 'scale', 'drawImage', 'restore']) {
            ctx[name] = (...args) => events.push([name, ...args]);
        }
        assert.equal(host.drawCanvas(ctx), true);
        assert.equal(ctx.filter, 'invert(1)');
        assert.equal(ctx.globalAlpha, 0.75);
        assert.equal(ctx.imageSmoothingEnabled, false);
        assert.deepEqual(events, [
            ['save'], ['beginPath'], ['rect', 3, 4, 5, 6], ['clip'], ['transform', 0, 1, -1, 0, 9, 11],
            ['scale', 1, -1], ['drawImage', image, -6, -5, 12, 10], ['restore']
        ]);
        image.height = 8;
        assert.equal(host.drawCanvas(ctx), false);
        assert.equal(host.drawCanvas(ctx), false);
        host.drain();
        assert.deepEqual(reports, [[1, 1, 12, 8]]);
        image.height = 10;
        ctx.drawImage = () => { throw Error('lost'); };
        assert.equal(host.drawCanvas(ctx), false);
        assert.deepEqual(events.at(-1), ['restore']);
        host.drain();
        assert.deepEqual(reports.at(-1), [1, 3, 12, 10]);
    } finally {
        host.dispose();
    }
});
