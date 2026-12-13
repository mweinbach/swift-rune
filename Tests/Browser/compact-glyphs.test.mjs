import assert from 'node:assert/strict';
import { test } from 'node:test';
import { CompactGlyphPlan, glyphSegments, wideWrites, isUnitAlignedImage, UnitImagePromoter }
    from '../../Sources/Rune/Resources/Web/rune-compact-glyphs.mjs';
import { RuneInstanceUploads } from '../../Sources/Rune/Resources/Web/rune-instance-uploads.mjs';

function glyphs(n) {
    // Deliberately use a view into a nonzero offset in simulated WASI memory.
    const scene = new Float32Array(n * 32 + 8).subarray(8);
    for (let i = 0; i < n; i++) {
        const p = scene.subarray(i*32, (i+1)*32);
        p.set([i*2 + 0.25, 1, 2, 2]);
        p.set([0.1, 0, 1, 1],8);
        p.set([0, 2, 0, 0.9],16);
        p.set([i%2048, 2047, 0, 0],20);
        p.set([0.25, 0, 1000, 4],24);
    }
    return scene;
}

test('compact glyphs preserve style bits, vertex words, overflow pages and conservative exclusions', () => {
    const source = glyphs(28), plan = new CompactGlyphPlan();
    source[32+9] = -0;
    for (let i = 11; i < 28; i++) source[i*32+18] = 2;
    source[19*32+22] = 1;
    plan.pack(source, 28);
    assert.deepEqual(plan.runs, [
        {start:0, end:11, first:0, block:0, page:0},
        {start:11, end:19, first:11, block:0, page:2},
        {start:20, end:28, first:19, block:0, page:2}
    ]);
    assert.equal(plan.styleCount, 2);
    assert.equal(plan.styles[17], 0x80000000);
    assert.equal(plan.glyphs[6+4], 1 | (2047<<16));
    assert.equal(plan.glyphs[6+5], 1);
    const draws = [];
    glyphSegments(plan.runs, 15, 10, 1, 2, (...args) => draws.push(args));
    assert.deepEqual(draws, [[15,4,1,2,15,0], [19,1,1,2], [20,5,1,2,19,0]]);
    for (const [index,value] of [[0,Infinity],[4,1],[5,0.1],[7,1],[9,NaN],[12,2],[16,1],[18,0.5],
        [18,-1],[19,-1],[19,Infinity],[20,2048],[21,0.25],[22,1],[23,1],[25,-Infinity]]) {
        const eight = glyphs(8);
        eight[32*4+index] = value;
        plan.pack(eight,8);
        assert.equal(plan.glyphCount,0, 'unsafe lane '+index);
    }
    const faded = glyphs(8);
    const words = new Uint32Array(faded.buffer, faded.byteOffset, faded.length);
    words[4*32+28] = 0x80000000;
    words[4*32+31] = 0x20202020;
    plan.pack(faded, 8);
    assert.equal(plan.glyphCount, 8);
    assert.equal(plan.styleCount, 2);
    assert.equal(plan.styles[16+8], 0x80000000);
    assert.equal(plan.styles[16+11], 0x20202020);
    const scope = glyphs(18);
    scope[17] = 8;
    scope[9*32+17] = 9;
    plan.pack(scope,18);
    assert.equal(plan.glyphCount,8);
    assert.equal(plan.runs[0].start,10);
});

test('style rollover retries short prefixes, leaves short tails wide and updates only touched records', () => {
    const a = glyphs(71), plan = new CompactGlyphPlan(), next = new CompactGlyphPlan();
    for (let i = 0; i < 71; i++) a[i*32+8] = i;
    plan.pack(a,71);
    assert.equal(plan.glyphCount,64);
    assert.equal(plan.styleCount,64);
    a[62*32+17] = 0;
    plan.pack(a,71);
    assert.equal(plan.glyphCount,70);
    assert.equal(plan.styleCount,72);
    assert.deepEqual(plan.runs[1],{start:63,end:71,first:62,block:1,page:0});
    assert.equal(plan.styles[62*16],0);
    a[65*32+8] = 0.25;
    a[4*32] += 1;
    next.pack(a,71);
    const changes = [];
    next.sync(plan,(style, _, offset, count) => changes.push([style,offset*4,count*4]));
    assert.deepEqual(changes, [[false,4*24,24],[true,66*64,64]]);
    changes.length = 0;
    plan.discardShadow();
    next.sync(plan,(style, _, offset, count) => changes.push([style,offset*4,count*4]));
    assert.deepEqual(changes, [[false,0,70*24],[true,0,4096],[true,4096,8*64]]);
});

test('repair and dirty unions skip every compact interval, with no duplicate writes', () => {
    let seed = 11;
    const random = () => ((seed = (Math.imul(seed,1664525)+1013904223)>>>0) >>> 17);
    const ranges = () => {
        const result = [];
        let start = random()%11;
        while (start < 128) {
            const end = start + random()%19 + 1;
            result.push({start,end});
            start = end + random()%12;
        }
        return result;
    };
    for (let i=0; i<512; i++) {
        const count = random()%148, dirty = ranges(), previous = ranges(), current = ranges(), actual = [];
        wideWrites(dirty,previous,current,count,(start,end) => {
            assert.ok(start < end);
            for (let j=start; j<end; j++) actual.push(j);
        });
        const want = [];
        for (let j=0; j<count; j++) {
            const covers = r => r.start <= j && j < r.end;
            if ((dirty.some(covers) || previous.some(covers)) && !current.some(covers)) want.push(j);
        }
        assert.deepEqual(actual,want);
    }
});

test('a changed eligibility repairs untouched bytes on both sides and on disable or queue failure', () => {
    const scene = {instances:glyphs(18), count:18}, state = new RuneInstanceUploads();
    const driver = {compactGlyphsEnabled:true, syncCompact: () => true};
    const writes = [];
    const flush = () => {
        writes.length = 0;
        state.prepare(scene,false,(a,b) => writes.push([a,b]),driver);
        return writes;
    };
    assert.deepEqual(flush(),[]);
    scene.instances[6*32+16] = 1;
    assert.deepEqual(flush(),[[0,7]]);
    scene.instances[12*32+19] = -1;
    assert.deepEqual(flush(),[[7,18]]);
    scene.instances[12*32+19] = 0.9;
    assert.deepEqual(flush(),[]);
    driver.compactGlyphsEnabled = false;
    assert.deepEqual(flush(),[[7,18]]);
    driver.compactGlyphsEnabled = true;
    assert.deepEqual(flush(),[]);
    driver.syncCompact = () => { throw Error('lost'); };
    scene.instances[10*32] += 2;
    assert.throws(flush,/lost/);
    let seeded = 0;
    driver.syncCompact = (next,prev) => {
        next.sync(prev,(_,__,___,count)=>{ seeded += count*4; });
        return true;
    };
    assert.deepEqual(flush(),[[0,7]]);
    assert.equal(seeded,11*24+64);
});

test('aligned image promotion borrows surrounding bytes and never mutates the packet', () => {
    const a = glyphs(6), bits = new Uint32Array(a.buffer,a.byteOffset,a.length), p = new UnitImagePromoter();
    a.set([1,2,8,12],32);
    a.set([0,7,24,1],32+16);
    a.set([0,0,8+1/4096,12],32+20);
    assert.equal(isUnitAlignedImage(a,32),true);
    a[32+22] += 1/4096;
    assert.equal(isUnitAlignedImage(a,32),false);
    a[32+22] = 8;
    a.set([1.25,2.25,8.5,12.5],128);
    a.set([-20,8,2,3],128+12);
    a.set([0,7,2,2],128+16);
    a.set([1,2,2,3],128+20);
    assert.equal(isUnitAlignedImage(a,128),true);
    a[128+14] += 1/4096;
    assert.equal(isUnitAlignedImage(a,128),false);
    a[128+14] = 2;
    const before = bits.slice();
    const parts = [];
    p.write(a,bits,0,6,(first,end,source,start) => {
        parts.push([first,end,source===a,start]);
        if (source!==a) {
            assert.equal(source[18],28);
            assert.equal(source[3*32+18],6);
            assert.equal(source[32+18],0);
        }
    });
    assert.deepEqual(parts,[[0,1,true,0],[1,5,false,0],[5,6,true,5]]);
    assert.deepEqual(bits,before);
});

test('idle drops CPU shadows, retains visible runs, then re-seeds changed GPU records', () => {
    const state = new RuneInstanceUploads(), scene = {instances:glyphs(16), count:16};
    let bytes = 0;
    const driver = {compactGlyphsEnabled:true, syncCompact: (next,prev) => {
        next.sync(prev,(_,__,___,n)=>{bytes+=n*4;});
        return true;
    }};
    const flush = () => {
        bytes = 0;
        state.prepare(scene,false,()=>assert.fail('unexpected wide write'),driver);
        return bytes;
    };
    assert.equal(flush(),16*24+64);
    assert.equal(flush(),0);
    state.unchangedSince = performance.now()-2100;
    assert.equal(flush(),0);
    assert.equal(state.compact.glyphs.length,0);
    assert.equal(state.compact.styles.length,0);
    const draws = [];
    state.forEachRun(1,11,(...args)=>draws.push(args));
    assert.deepEqual(draws,[[1,11,0,0,1,0]]);
    scene.instances[3*32] += 1;
    assert.equal(flush(),16*24+64);
});

test('browser wide writes bridge only interior compact runs within the per-span byte budget', () => {
    function collect(count, holes) {
        const writes = [];
        wideWrites([{start: 0, end: count}], [], holes.map(([start, end]) => ({start, end})), count,
            (start, end) => writes.push([start, end]), true);
        return writes;
    }
    assert.deepEqual(collect(400, [[20,40], [120,160], [260,280]]), [[0,400]]);
    assert.deepEqual(collect(256, [[20,84]]), [[0,256]]);
    assert.deepEqual(collect(400, [[20,85]]), [[0,20], [85,400]]);
    assert.deepEqual(collect(256, [[0,30], [60,80], [226,256]]), [[30,226]]);
    assert.deepEqual(collect(200, [[20,50], [90,120], [150,180]]), [[0,90], [120,150], [180,200]]);
    const holes = Array.from({length: 100}, (_, i) => [10 + i * 80, 74 + i * 80]);
    const writes = collect(9000, holes);
    assert.equal(writes.length, 97);
    assert.equal(writes.reduce((sum, [a, b]) => sum + b - a, 0), 9000 - 100 * 64 + 256);
    assert.deepEqual(collect(100, [[0,100]]), []);
    assert.deepEqual(collect(0, []), []);
    assert.deepEqual(collect(400, [[10,42], [42,80]]), [[0,10], [80,400]]);
});

test('mixed browser uploads send one wide range and still submit compact glyphs', () => {
    const scene = {instances: glyphs(256), count: 256};
    for (let i = 0; i < 256; i++) {
        if (i < 20 || i >= 84) scene.instances[i * 32 + 17] = 0;
    }
    let compactCount = 0;
    const driver = {compactGlyphsEnabled: true, syncCompact(next) {
        compactCount = next.glyphCount;
        return true;
    }};
    const state = new RuneInstanceUploads(), writes = [];
    state.prepare(scene, true, (start, end) => writes.push([start, end]), driver);
    assert.equal(compactCount, 64);
    assert.deepEqual(writes, [[0,256]]);
    writes.length = 0;
    state.prepare(scene, false, (start, end) => writes.push([start, end]), driver);
    assert.deepEqual(writes, []);
});
