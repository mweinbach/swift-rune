import assert from 'node:assert/strict';
import test from 'node:test';
import { planLayerRects, scrollStripRects } from '../../Sources/Rune/Resources/Web/rune-webgl-layers.mjs';

function instance(kind, rect = [0, 0, 0, 0], options = {}) {
    const p = new Float32Array(32);
    p.set(rect);
    p[11] = options.opacity ?? 0.75;
    p[13] = options.angle ?? 0;
    p[14] = options.pivot?.[0] ?? 0;
    p[15] = options.pivot?.[1] ?? 0;
    p[16] = options.glyphAngle ?? 0;
    p[17] = kind;
    p[18] = options.blur ?? 0;
    p[19] = options.cached ? 1 : 0;
    p.set(options.clip ?? [-1e6, -1e6, 1e6, 1e6], 24);
    return p;
}

function plan(instances, surfaces = []) {
    const packed = new Float32Array(instances.length * 32);
    instances.forEach((instance, i) => packed.set(instance, i * 32));
    return [...planLayerRects(packed, 64, 48, surfaces)];
}

const end = instance(9);

// These rects are also produced by LayersPool.preparePlan on Metal.
test('content outside the viewport can rotate or blur into view', () => {
    assert.deepEqual(plan([instance(8, undefined, { angle: Math.PI / 2 }),
        instance(0, [10, -28, 8, 10]), end]), [[0, [9, -29, 10, 12]]]);
    assert.deepEqual(plan([instance(8, undefined, { blur: 3 }), instance(0, [-7, 14, 4, 4]), end]),
        [[0, [-9, 4, 16, 24]]]);
});

test('nested groups intersect clips and propagate their post-rotation extent', () => {
    const records = [
        instance(8, undefined, { angle: 0.57, pivot: [20, 12], clip: [0, 3, 38, 29] }),
        instance(8, undefined, { angle: -1.1, pivot: [18, 12], blur: 4 }),
        instance(1, [-7, -9, 33, 20], { blur: 1.1 }), end, end,
    ];
    assert.deepEqual(plan(records), [[0, [-2, -6, 46, 44]], [1, [-24, -26, 67, 54]]]);
    assert.deepEqual(plan([instance(8), instance(2, [8.4, 10.3, 22.2, 5.1], { glyphAngle: 0.86 }), end]),
        [[0, [10, 2, 19, 21]]]);
});

test('cached layers retain full bounds when visible and fall back for an oversized target', () => {
    const records = [
        instance(8, [-10, -11, 40, 50], { cached: true }), instance(0, [42, 44, 5, 6]), end,
        instance(8, [-15, -27, 5002, 255], { cached: true }), end,
        instance(8, [-83, -90, 22, 33], { cached: true }), end,
    ];
    assert.deepEqual(plan(records), [[0, [-10, -11, 40, 50]], [3, [0, 0, 64, 48]], [5, [0, 0, 0, 0]]]);
});

test('a surface before a layer end contributes its clipped pixel bounds', () => {
    const uniforms = new Float32Array(52);
    uniforms.set([4.5, 5.5, 10, 20], 4);
    uniforms.set([6.5, 0, 8.5, 26], 16);
    const records = [instance(8), end];
    assert.deepEqual(plan(records, [{ before: 1, uniforms }]), [[0, [6, 5, 3, 21]]]);
    assert.deepEqual(plan(records, [{ before: 0xffffffff, uniforms }]), [[0, [0, 0, 0, 0]]]);
});

test('scroll strips crop to their padded capture before allocating the cross-axis target', () => {
    const values = new Float32Array(40);
    values.set([17, 29, 40, 31], 20);
    values.set([16, 28, 41, 32], 24);
    values[28] = 2;
    const filter = { tag: 7, values };
    const marker = instance(8, [16, 28, 25, 4]);
    marker[19] = 7;
    const packed = Float32Array.of(...marker, ...instance(0, [0, 0, 64, 48]), ...end);
    const plan = planLayerRects(packed, 64, 48, [], new Map([[0, filter]]));
    assert.deepEqual(plan.get(0), [16, 28, 25, 4]);
    assert.deepEqual(scrollStripRects(filter).temp, [17, 29, 23, 2]);
    for (let i = 20; i <= 28; ++i) {
        const stored = values[i];
        values[i] += 0.25;
        assert.equal(scrollStripRects(filter), null);
        values[i] = NaN;
        assert.equal(scrollStripRects(filter), null);
        values[i] = stored;
    }
    values[20] = 15;
    assert.equal(scrollStripRects(filter), null);
    values[20] = 17;
    values[26] += 65536;
    assert.equal(scrollStripRects(filter), null);
});

test('browser caches share the 3x viewport budget and reject oversized dimensions', () => {
    const cell = rect => [instance(8, rect, {cached:true}), end];
    assert.deepEqual(plan([...cell([0,0,1290,2796]), ...cell([0,0,512,128])]),
        [[0,[0,0,1290,2796]], [2,[0,0,64,48]]]);
    assert.deepEqual(plan([...cell([0,0,3072,16]), ...cell([0,0,3073,16])]),
        [[0,[0,0,3072,16]], [2,[0,0,64,16]]]);
});

test('rest releases spare layer targets within the pixel budget while retaining a cycle paint', async () => {
    const { LayerTrim, trimLayerTargets } = await import('../../Sources/Rune/Resources/Web/rune-gpu-layer-cache.mjs');
    const cycleRoot = {width:1024,height:512}, tooBig = {width:513,height:512};
    const targets = [cycleRoot, tooBig, ...Array.from({length:7}, () => ({width:256,height:256}))];
    for (const [mode, renderer, count] of [
        [LayerTrim.cold, 'Intel UHD Graphics 770', 2], [LayerTrim.cold, 'Unknown', 4],
        [LayerTrim.active, 'Apple M2', 4], [LayerTrim.idle, '', 0], [LayerTrim.all, '', 0]
    ]) {
        const released = [];
        const kept = trimLayerTargets(targets, mode, {cycleRoot,info:{renderer}}, target => released.push(target));
        assert.equal(kept.length, count + 1);
        assert.equal(kept[0], cycleRoot);
        assert.ok(released.includes(tooBig));
        assert.equal(new Set([...kept, ...released]).size, targets.length);
    }
});

test('only a residency change republishes cached layers after a browser trim', async () => {
    const { LayerTrim, LayerCache } = await import('../../Sources/Rune/Resources/Web/rune-gpu-layer-cache.mjs');
    const target = {x:0, y:0, width:8, height:8};
    const released = [];
    const cache = new LayerCache(4, () => ({ ...target }), t => released.push(t));
    const marker = instance(8, [0,0,8,8], {cached:true});
    marker[4] = 17; marker[20] = 34;
    cache.begin(marker);
    cache.store(marker, target);
    assert.deepEqual([...cache.takeChanges()], [17,0,34,0]);
    assert.equal(cache.trim(LayerTrim.idle), false);
    assert.equal(cache.takeChanges(), null);
    cache.beginStrips();
    cache.endStrips();
    assert.equal(cache.trim(LayerTrim.cold), false);
    assert.equal(cache.trim(LayerTrim.active), true);
    assert.deepEqual([...cache.takeChanges()], []);
    assert.equal(cache.trim(LayerTrim.all), false);
    assert.equal(cache.bytes, 0);
    assert.equal(released.length, 1);
});

test('frame references pin cached targets and strips share their byte and count limits', async () => {
    const { LayerCache } = await import('../../Sources/Rune/Resources/Web/rune-gpu-layer-cache.mjs');
    const target = { x:0, y:0, width:4096, height:4096 };
    for (const bpp of [4,8]) {
        const released = [];
        const cache = new LayerCache(bpp, (_source,x,y,width,height) => ({x,y,width,height}),
            entry => released.push(entry));
        const marker = id => {
            const m = instance(8,[0,0,64,64],{cached:true});
            m[4] = id;
            return m;
        };
        assert.equal(cache.budget, bpp * 896 * 64 * 64);
        cache.begin(new Float32Array());
        const tooWide = marker(0);
        tooWide[2] = 3073;
        cache.store(tooWide, target);
        assert.equal(cache.entries.size, 0);
        for (let i = 0; i < 897; ++i) cache.store(marker(i), target);
        assert.equal(cache.entries.size, 896);
        assert.equal(cache.bytes, cache.budget);
        assert.equal(cache.lookup(marker(896)), null);
        cache.begin(marker(0));
        cache.store(marker(896), target);
        assert.equal(released.length, 1);
        assert.ok(cache.lookup(marker(0)));
        assert.equal(cache.lookup(marker(1)), null);
        cache.clear();
        cache.budget = bpp * 64 * 64 * 2;
        cache.begin(new Float32Array());
        const probe = { index:4, words:Uint32Array.of(1), values:[] };
        cache.storeStrip(probe, { ...target, width:64, height:64 });
        cache.store(marker(42), target);
        assert.equal(cache.entries.size, 0);
        assert.equal(cache.stripBytes, bpp * 64 * 64 + 4);
        cache.clear();
        assert.equal(cache.stripBytes, 0);
    }
});
