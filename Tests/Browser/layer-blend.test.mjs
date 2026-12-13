import assert from 'node:assert/strict';
import test from 'node:test';
import { layerBlendMode, webGLBlend, webGPUBlend } from '../../Sources/Rune/Resources/Web/rune-webgl-layers.mjs';

test('explicit isolation and additive content preserve the composite mode', () => {
    const marker = new Float32Array(32);
    for (let mode = 0; mode <= 11; ++mode) {
        marker[16] = 0x101 | (mode << 1);
        assert.equal(layerBlendMode(marker, false), mode);
        assert.equal(layerBlendMode(marker, true), mode || 1);
    }
    marker[16] = 0x1fe;
    assert.equal(layerBlendMode(marker, false), 0);
});

test('GL and WebGPU use identical Porter-Duff factors for color and alpha', () => {
    const gl = {
        FUNC_ADD: 'add', ONE: 'one', ZERO: 'zero', DST_ALPHA: 'dst-alpha', SRC_ALPHA: 'src-alpha',
        blendEquationSeparate: (color, alpha) => assert.deepEqual([color, alpha], ['add', 'add']),
        blendFuncSeparate: (...factors) => { gl.factors = factors; }
    };
    for (const [mode, srcFactor, dstFactor] of [[10, 'dst-alpha', 'zero'], [11, 'zero', 'src-alpha']]) {
        webGLBlend(gl, mode);
        assert.deepEqual(gl.factors, [srcFactor, dstFactor, srcFactor, dstFactor]);
        const expected = { srcFactor, dstFactor };
        assert.deepEqual(webGPUBlend(mode), { color: expected, alpha: expected });
    }
});
