import {test} from 'node:test';
import assert from 'node:assert/strict';
import {EncoderRetirements, retireGPU, trackEncoder} from '../../Sources/Rune/Resources/Web/rune-webgpu-owned.mjs';
import {gpuOutlineBackend} from '../../Sources/Rune/Resources/Web/rune-web-outlines.mjs';

function asset(id, history) {
    return {destroy() { history.push(id); }};
}

test('an unreferenced texture or buffer is explicitly released once', () => {
    const pool = new EncoderRetirements(), history = [], texture = asset(1, history);
    pool.retire(texture);
    pool.retire(texture);
    pool.retire(null);
    pool.retire(asset(2, history));
    assert.deepEqual(history, [1, 2]);
    assert.equal(pool.retiredCount, 0);
});

test('the same open encoder is deduplicated and a stale close cannot retire a replacement', () => {
    const pool = new EncoderRetirements(), history = [], key = {};
    const close = pool.track(key);
    assert.equal(pool.track(key), close);
    assert.equal(pool.activeEncoders, 1);
    pool.retire(asset(1, history));
    assert.deepEqual(history, []);
    close();
    const replacement = pool.track(key);
    pool.retire(asset(2, history));
    close();
    assert.deepEqual(history, [1]);
    assert.equal(pool.retiredCount, 1);
    replacement();
    assert.deepEqual(history, [1, 2]);
    assert.equal(pool.activeEncoders, 0);
});

test('interleaved encoders wait for all and only readers open on release', () => {
    const pool = new EncoderRetirements(), history = [];
    const submitA = pool.track({});
    pool.retire(asset(1, history));
    const submitB = pool.track({});
    pool.retire(asset(2, history));
    assert.equal(pool.retiredCount, 2);
    submitA();
    assert.deepEqual(history, [1]);
    const dropC = pool.track({});
    pool.retire(asset(3, history));
    submitB();
    assert.deepEqual(history, [1, 2]);
    dropC();
    assert.deepEqual(history, [1, 2, 3]);
    assert.equal(pool.retiredCount, 0);
});

test('destruction may reenter and register the next encoder', () => {
    const pool = new EncoderRetirements(), history = [];
    const close = pool.track({});
    let next;
    pool.retire({destroy() {
        next = pool.track({});
        pool.retire(asset(1, history));
    }});
    close();
    assert.equal(pool.retiredCount, 1);
    assert.deepEqual(history, []);
    next();
    assert.deepEqual(history, [1]);
});

test('abandoning an outline copy flushes its resources without closing the caller', () => {
    const history = [];
    const resource = asset(1, history);
    const backend = gpuOutlineBackend({
        createCommandEncoder: () => ({copyTextureToTexture() {
            retireGPU(resource);
            assert.deepEqual(history, []);
            throw Error('copy failed');
        }})
    });
    const submit = trackEncoder({});
    assert.throws(() => backend.preserve({}, {}, 1, 1), /copy failed/);
    assert.deepEqual(history, []);
    submit();
    assert.deepEqual(history, [1]);
    backend.free({texture: asset(2, history)});
    assert.deepEqual(history, [1, 2]);
});
