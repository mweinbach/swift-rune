import assert from 'node:assert/strict';
import {test} from 'node:test';
import {RuneCycleScene} from '../../Sources/Rune/Resources/Web/rune-web-cycles.mjs';
import {RuneInstanceUploads} from '../../Sources/Rune/Resources/Web/rune-instance-uploads.mjs';
import {poseScene, ordinaryScene} from './retained-pose-scene.mjs';

function decode(decoder, bytes, sequence) {
    return decoder.decode(bytes, 0, bytes.byteLength, 8192, sequence);
}

test('static pose identity survives WASI memory reuse, then expires on any ordinary draw', () => {
    const decoder = new RuneCycleScene();
    const bytes = poseScene({arm:true});
    const arm = decode(decoder, bytes);
    assert.equal(arm.instances.length, 6 * 32);
    new Uint8Array(bytes).fill(255);
    const step = decode(decoder, poseScene({dy: 5}));
    assert.deepEqual(Array.from(step.clear), [0,0,0,1]);
    assert.deepEqual(Array.from(step.pose.projection), [0,5,0,0]);
    assert.equal(step.instances, undefined);
    assert.equal(step.duplicate, true);
    assert.throws(() => decode(decoder, poseScene({serial:22})), /resident/);
    assert.throws(() => decode(decoder, poseScene(), 10), /resident/);
    decode(decoder, ordinaryScene());
    assert.throws(() => decode(decoder, poseScene()), /resident/);
});

test('pose chrome writes only changed rectangles and keeps the ordinary shadow coherent', () => {
    const decoder = new RuneCycleScene();
    const state = new RuneInstanceUploads();
    const arm = decode(decoder, poseScene({arm:true}));
    state.prepare(arm, false, () => {});
    state.applyPose(arm, assert.fail);
    assert.equal(state.occludedBy, null);
    state.applyPose(decode(decoder, poseScene({dy:8})), assert.fail);
    const writes = [];
    state.applyPose(decode(decoder, poseScene({dy:12, top:30})), (slot, data) => writes.push([slot, data.byteLength]));
    assert.deepEqual(writes, [[5,128]]);
    assert.equal(state.heldFloats[32 * 5 + 1], 30);
    const ordinary = decode(decoder, ordinaryScene(0, 12, true));
    state.prepare(ordinary, false, (begin,end) => writes.push([begin,end]));
    assert.deepEqual(writes.at(-1), [5,6]);
});

test('pose decoder rejects invalid clipping, ranges, patches and layer markers', () => {
    const decoder = new RuneCycleScene();
    decode(decoder, poseScene({arm:true}));
    for (const [index, word] of [[1,0],[6,5],[7,7],[8,96],[11,0],[13,0x7fc00001],
                                [14,1],[16,3],[17,0],[18,1],[18,6],[19+17,1],[19+31,1]]) {
        const bytes = poseScene({top:15});
        new Uint32Array(bytes)[index] = word;
        assert.throws(() => decode(decoder, bytes), /Invalid Rune pose/);
    }
    for (const length of [4, 68, 71, 72, 100, 203]) {
        assert.throws(() => decode(decoder, poseScene({top:15}).slice(0,length)), /Invalid Rune pose/);
    }
    for (const kind of [8, 9, 12, 13]) {
        const bytes = poseScene({arm:true});
        new Float32Array(bytes, 72 + 56, 32)[17] = kind;
        assert.throws(() => decode(decoder, bytes), /Unsupported layer/);
    }
});
