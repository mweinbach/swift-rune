import assert from 'node:assert/strict';
import { test } from 'node:test';
import { RuneInstanceUploads } from '../../Sources/Rune/Resources/Web/rune-instance-uploads.mjs';

function frame(count, backing = new Float32Array(count * 32)) {
    return {count, instances: backing.subarray(0, count * 32), paged: true, imagePages: [{}, {}], glyphPages: [{}, {}]};
}

function upload(state, scene, replaced = false) {
    const writes = [];
    state.prepare(scene, replaced, (first, end) => writes.push([first, end]));
    return writes;
}

test('ordinary uploads join nearby changed spans and preserve the reusable WASI memory', () => {
    const uploader = new RuneInstanceUploads(), buffer = new Float32Array(512 * 32);
    const scene = frame(384, buffer);
    assert.deepEqual(upload(uploader, scene, true), [[0, 384]]);
    assert.deepEqual(upload(uploader, scene), []);
    const bits = new Uint32Array(buffer.buffer);
    for (const [i, v] of [[61,0x80000000],[64,0x7fc01234],[128,0x7fc05678],[320,0xffffffff]]) bits[32*i+31] = v;
    assert.deepEqual(upload(uploader, scene), [[61,129],[320,321]]);
    bits[32*128+31] ^= 1;
    assert.deepEqual(upload(uploader, scene), [[128,129]]);
    assert.deepEqual(upload(uploader, frame(12, buffer)), []);
    assert.deepEqual(upload(uploader, frame(24, buffer)), [[12,24]]);
    assert.deepEqual(upload(uploader, frame(0, buffer)), []);
    assert.deepEqual(upload(uploader, frame(24, buffer)), [[0,24]]);
    assert.deepEqual(upload(uploader, frame(24, buffer), true), [[0,24]]);
});

test('page batches live across movement and cycle changes and clip to each layer or surface', () => {
    const state = new RuneInstanceUploads(), s = frame(12), indices = [1,4,8];
    for (const [j,i] of indices.entries()) {
        s.instances[i*32+17] = j === 1 ? 2 : 7;
        s.instances[i*32+(j === 1 ? 18 : 16)] = 1;
    }
    const batches = (first, count) => {
        const calls = [];
        state.forEachRun(first,count,(...args) => calls.push(args));
        return calls;
    };
    upload(state,s);
    const initial = state.runs;
    assert.deepEqual(batches(2,0), []);
    assert.deepEqual(batches(2,8), [[2,2,1,0],[4,4,0,1],[8,2,1,0]]);
    s.instances[2*32] = 5;
    upload(state,s);
    assert.equal(state.runs,initial);
    const patch = {...s, cycleRuns: [[2,3]]};
    s.instances[2*32+19] = 0.5;
    assert.deepEqual(upload(state, patch), [[2,3]]);
    assert.deepEqual(upload(state, patch), []);
    assert.deepEqual(upload(state,s), []);
    assert.equal(state.runs,initial);
    s.instances[4*32+18] = 0;
    assert.deepEqual(upload(state,s), [[4,5]]);
    assert.deepEqual(batches(2,8), [[2,8,1,0]]);
    s.imagePages.length = 1;
    assert.deepEqual(upload(state,s), []);
    assert.deepEqual(batches(2,8), [[2,8,-1,0]]);
    s.paged = false;
    assert.deepEqual(upload(state,s), []);
    assert.deepEqual(batches(2,8), [[2,8,0,0]]);
});

test('a failed queue write forces the next frame to repopulate the buffer', () => {
    const state = new RuneInstanceUploads(), s = frame(256);
    upload(state,s);
    s.instances[32+1] = 1;
    s.instances[200*32+1] = 2;
    assert.throws(() => state.prepare(s, false, (first) => { if (first === 200) throw Error('device lost'); }), /lost/);
    assert.deepEqual(upload(state,s), [[0,256]]);
});

function rect(s, index, x, y, w, h, kind = 0) {
    const p = s.instances.subarray(index * 32, (index + 1) * 32);
    p.set([x,y,w,h]);
    p.set([1,0,0,1], 8);
    p.set([0,kind,0,1], 16);
    p.set([-1e6,-1e6,1e6,1e6], 24);
    return p;
}

function visibleRuns(state, end = state.count) {
    const ranges = [];
    state.forEachRun(0, end, (start, count) => ranges.push([start, start + count]), end);
    return ranges;
}

test('opaque interiors split visible spans only before the covering draw and inside the same surface scope', () => {
    const state = new RuneInstanceUploads(), s = frame(6);
    for (const i of [0, 1, 3]) rect(s, i, 12, 12, 6, 6);
    for (const i of [2, 5]) rect(s, i, 150, 0, 8, 8);
    const cover = rect(s, 4, 0, 0, 128, 128);
    upload(state, s);
    assert.deepEqual(visibleRuns(state), [[2,3],[4,6]]);
    assert.deepEqual(visibleRuns(state, 4), [[0,4]]);
    s.surfaces = [{before: 3}];
    assert.deepEqual(upload(state, s), []);
    assert.deepEqual(visibleRuns(state), [[0,3],[4,6]]);
    cover[11] = 0.999;
    upload(state, {...s, cycleRuns: [[4,5]]});
    assert.deepEqual(visibleRuns(state), [[0,6]]);
    cover[11] = 1;
    cover[23] = -1;
    upload(state, s);
    assert.equal(state.occludedBy, null);
    cover[23] = 0;
    new Uint32Array(cover.buffer, cover.byteOffset)[31] = 0x80000000;
    upload(state, s);
    assert.equal(state.occludedBy, null);
});

test('layer masks, additive composites, effects and nearby backdrop blurs protect their input', () => {
    const state = new RuneInstanceUploads(), s = frame(5);
    const layer = rect(s, 0, 0, 0, 128, 128, 8);
    layer[19] = 0;
    rect(s, 1, 12, 12, 16, 16);
    const blur = rect(s, 2, 30, 30, 4, 4, 13);
    blur[16] = 4;
    rect(s, 3, 0, 0, 128, 128);
    rect(s, 4, 0, 0, 0, 0, 9);
    upload(state, s);
    assert.equal(state.occludedBy, null);
    blur[0] = 96;
    upload(state, s);
    assert.deepEqual(visibleRuns(state), [[0,1],[2,5]]);
    for (const mode of [2,4,6,7]) {
        layer[19] = mode;
        upload(state, s);
        assert.equal(state.occludedBy, null);
    }
    layer[19] = 0;
    layer[16] = 1;
    upload(state, s);
    assert.equal(state.occludedBy, null);
    layer[16] = 0;
    blur[17] = 12;
    upload(state, s);
    assert.equal(state.occludedBy, null);
});

test('page runs resume inside each previous batch when appending, trimming or changing a tail', () => {
    const backing = new Float32Array(128*32), s = frame(64,backing);
    for (let i=0; i<64; i++) {
        const a = s.instances.subarray(i*32);
        if (i%9===1) a.set([i%2,7,0,1],16);
        if (i%7===4) a.set([0,2,i%2,1],16);
        if (i%11===3) a.set([0,12,0,1],16);
        if (i%13===6) a.set([0,8,0,1],16);
    }
    for (let cut=0; cut<=64; cut++) {
        for (const count of [cut,64,75]) {
            const state = new RuneInstanceUploads(), full = new RuneInstanceUploads();
            upload(state,s);
            const current = frame(count,backing.slice());
            for (let i=cut; i<count; i++)
                current.instances.set([1,7,0,1],i*32+16);
            upload(state,current);
            upload(full,current);
            assert.deepEqual(state.runs,full.runs);
            if (count===cut && count<64) assert.equal(state.batchResumedAt,cut);
        }
    }
});

test('ground offset checks exact wire colors, coverage and patched prefix slots', () => {
    const state = new RuneInstanceUploads(), scene = frame(3);
    const clear = new Float32Array([0, 0.4, 0.6, 1]);
    Object.assign(scene, {width: 320, height: 240, clear});
    const i = scene.instances;
    i.set([0, 0, 320, 240]);
    i.set(clear, 8);
    i.set([0, 0, 320, 240], 24);
    upload(state, scene);
    assert.equal(state.groundOffset(scene), 1);
    for (const [idx, bad] of [[0,0.125], [2,319.5], [3,Infinity], [4,5], [8,-0], [9,NaN], [11,0.999],
        [16,0.25], [17,4], [18,0.501], [20,-1], [24,-Infinity], [25,0.01], [27,239], [28,-0], [31,1]]) {
        const actual = i[idx];
        i[idx] = bad;
        upload(state, scene);
        assert.equal(state.groundOffset(scene), 0, 'slot ' + idx);
        i[idx] = actual;
    }
    i.set([-0.0001,0,320.0001,240]);
    upload(state, scene);
    assert.equal(Math.fround(i[0]+i[2]), 320);
    assert.equal(state.groundOffset(scene), 0);
    i.set([-5,-2,329,242]); i[18] = 0.5;
    upload(state, scene);
    assert.equal(state.groundOffset(scene), 1);
    assert.equal(state.groundOffset({...scene, surfaces:[{before:1}]}), 0);
    assert.equal(state.groundOffset({...scene, pose:{start:0}}), 0);
    const data = new Uint32Array(i.slice(0,32).buffer);
    new Float32Array(data.buffer)[8] = 1;
    scene.pose = {start:1, chrome:[{slot:0, data}]};
    assert.equal(state.groundOffset(scene), 1);
    state.applyPose(scene, () => {});
    assert.equal(state.groundOffset(scene), 0);
});
