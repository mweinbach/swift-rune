import test from 'node:test';
import assert from 'node:assert/strict';
import { planBlurAtlas, drawBlurAtlas } from '../../Sources/Rune/Resources/Web/rune-blur-atlas.mjs';
import { planLayerRects } from '../../Sources/Rune/Resources/Web/rune-webgl-layers.mjs';
import { width, height, scene, packedScene } from './blur-scenes.mjs';

function batch(items, cap = 8192, options = {}) {
    const instances = new Float32Array(items.length * 32);
    items.forEach((q, i) => instances.set(q, i * 32));
    return planBlurAtlas({instances, surfaces: [], ...options}, planLayerRects(instances, width, height), cap);
}

test('adjacent equal-size layers keep a constant capture, filter and composite cost', () => {
    for (const [sigma, passes] of [[0.9, 0], [2.7, 2], [5.5, 4], [60, 4]]) {
        for (const n of [8, 256]) {
            const items = Array.from({length: n}, () => scene(false, sigma)).flat();
            const plan = batch(items, 8192);
            // Large halos can require multiple sheets under the device limit.
            const pages = plan.stats.pages;
            assert.equal(plan.stats.tiles, n);
            assert.equal(plan.stats.passes, passes * pages);
            assert.equal(plan.stats.draws, (2 + passes) * pages);
            if (sigma < 10) assert.equal(pages, 1);
            for (const {commands} of plan.pages) {
                assert.equal(commands.length, 1 + passes);
                for (const cmd of commands) assert.ok(cmd.first + cmd.count <= plan.records.length / 32);
            }
        }
    }
});

test('mixed tiers do not read and write the same target, nested pages finish first', () => {
    const {items} = packedScene();
    const plan = batch(items);
    assert.equal(plan.stats.pages, 2);
    assert.equal(plan.stats.tiles, 15);
    assert.equal(plan.stats.passes, 2);
    const used = new Set(), pages = [], composites = [];
    const root = {root: true};
    const draw = drawBlurAtlas(plan, {
        target: (width, height) => ({width, height, inUse: true}),
        clear(target) { pages.push(target); },
        capture(cmd, target) { used.add(target); },
        pass(cmd, mode, source, target) {
            assert.ok(used.has(source));
            assert.notEqual(source, target);
            if (mode === 4) composites.push([source, target]);
            used.add(target);
        }
    });
    assert.equal(draw(0, root), items.length - 1);
    assert.equal(draw(1, root), undefined);
    assert.equal(composites.length, 4);
    for (const pair of composites.slice(0, 3)) assert.deepEqual(pair, [pages[0], pages[1]]);
    assert.deepEqual(composites.at(-1), [pages[1], root]);
    assert.equal([...used].filter(t => t.inUse === false).length, 1);
});

test('mixed sheets use disjoint working rectangles, painter cuts and exact edge clips', () => {
    const plan = batch([1, 2, 4, 5, 8, 19, 32].flatMap(s => scene(false, s)), 256);
    assert.ok(plan.pages.length > 1);
    for (const {w, h, packed} of plan.pages) {
        assert.ok(w <= 256 && h <= 256);
        for (let i = 0; i < packed.length; ++i) {
            const [x, y, width, height] = packed[i].rect;
            assert.ok(x + width <= w && y + height <= h);
            for (const {rect: [l, t, w, h]} of packed.slice(i + 1)) {
                assert.ok(x + width < l || y + height < t || l + w < x || t + h < y);
            }
        }
    }
    const fields = scene(false, 1.3);
    fields[1][0] = -40;
    fields[1].set([-1e6, -1e6, 1e6, 1e6], 24);
    fields[1][17] = 6;
    fields[1].set([1, 2, 3, 4], 4);
    fields[1].set([5, 6], 20);
    const bits = new Uint32Array(fields[1].buffer);
    bits[28] = 0x7f858019; // packed half widths, a signaling NaN as a float
    const crop = batch(fields);
    const first = crop.pages[0].commands[0];
    assert.ok(first.scissor);
    const stored = crop.records;
    const {rect, tile} = crop.pages[0].packed[0];
    const dx = rect[0] - tile.bounds[0], dy = rect[1] - tile.bounds[1];
    assert.deepEqual([...stored.slice(4, 8)], [1 + dx, 2 + dy, 3 + dx, 4 + dy]);
    assert.deepEqual([...stored.slice(20, 22)], [5 + dx, 6 + dy]);
    assert.deepEqual([...stored.slice(24, 28)], [-1e6, -1e6, 1e6, 1e6]);
    assert.equal(new Uint32Array(stored.buffer)[28], 0x7f858019);
    assert.equal(fields[1][0], -40);
});

test('ineligible subtrees retain independent isolation and surfaces cut composite runs', () => {
    const normal = () => scene(false, 1.3);
    for (const [lane, value] of [[19, 1], [13, 0.1], [16, 1], [16, 8], [18, NaN], [18, 0]]) {
        const items = normal();
        items[0][lane] = value;
        assert.equal(batch(items), null);
    }
    assert.equal(batch(normal(), 16), null);
    for (const options of [{surfaces: [{before: 3}]}, {layerFilters: new Map([[0, {}]])},
        {elementShaders: new Map([[0, {}]])}]) assert.equal(batch(normal(), 128, options), null);
    const separate = batch([...normal(), ...normal()], 256, {surfaces: [{before: 4}]});
    assert.equal(separate.roots.size, 2);
});

function atlasDriver() {
    const driver = {layerFormat: 'rgba16float', srgbBlend: false, drawingOutlines: false,
        glyphPages: [{contentID: Symbol()}], imagePages: [{contentID: Symbol()}, {contentID: Symbol()}]};
    const pool = [], work = [];
    const backend = {
        driver, pool, fadeStops: [0, 0],
        target(width, height) {
            let target = pool.find(t => !t.inUse && t.width === width && t.height === height);
            if (!target) pool.push(target = {width, height});
            return Object.assign(target, {inUse: true, used: true, format: driver.layerFormat, blurPage: null});
        },
        clear() { work.push('clear'); },
        capture() { work.push('capture'); },
        pass(cmd, mode) { work.push(mode); }
    };
    function run(items, submitted = true) {
        for (const target of pool) target.used = target.inUse = false;
        work.length = 0;
        backend.submission = {submitted: false};
        const plan = batch(items);
        drawBlurAtlas(plan, backend)(0, {});
        backend.submission.submitted = submitted;
        return plan.stats;
    }
    return {backend, work, run};
}

test('stable pages skip all but root composites and nested content invalidates parents', () => {
    const {run, work, backend} = atlasDriver(), {items} = packedScene();
    assert.equal(run(items).reusedPages, 0);
    assert.equal(run(items).reusedPages, 2);
    assert.deepEqual(work, [4]);
    // Outer opacity is applied after the page filter, inner opacity before it.
    items[0][11] = 0.5;
    assert.equal(run(items).reusedPages, 2);
    items[1][11] = 0.5;
    assert.equal(run(items).reusedPages, 1);
    items[2][8] = 0.5;
    assert.equal(run(items).reusedPages, 0);
    assert.equal(run(items).reusedPages, 2);
    backend.fadeStops[1] = 0.5;
    assert.equal(run(items).reusedPages, 0);
    backend.driver.srgbBlend = true;
    assert.equal(run(items).reusedPages, 0);
    backend.driver.layerFormat = 'rgba8unorm';
    assert.equal(run(items).reusedPages, 0);
});

test('retention checks sampled texture identities, exact packed words and submission', () => {
    const {run, backend: {driver}, work} = atlasDriver(), items = scene(false, 2.5);
    items[1][17] = 7;
    items[1][16] = 1;
    items[2][17] = 2;
    const bits = new Uint32Array(items[2].buffer);
    bits[28] = 0x7f858019;
    assert.equal(run(items, false).passes, 2);
    assert.equal(run(items).passes, 2);
    assert.equal(run(items).passes, 0);
    driver.imagePages[0].contentID = Symbol();
    assert.equal(run(items).reusedPages, 1);
    assert.deepEqual(work, [4]);
    driver.imagePages[1].contentID = Symbol();
    assert.equal(run(items).reusedPages, 0);
    driver.glyphPages[0].contentID = Symbol();
    assert.equal(run(items).reusedPages, 0);
    bits[28]++;
    assert.equal(run(items).reusedPages, 0);
    driver.drawingOutlines = true;
    assert.equal(run(items).reusedPages, 0);
    assert.equal(run(items).reusedPages, 0);
});
