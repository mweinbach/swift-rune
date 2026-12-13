import assert from 'node:assert/strict';
import test from 'node:test';
import {atlasStorage, forEachAtlasUpload, decodeRuneScene} from '../../Sources/Rune/Resources/Web/rune-web-packet.mjs';
import {pagedPacket} from './image-page-scene.mjs';

for (const [width, height] of [[13, 4], [3, 19], [1, 64], [64, 1], [8, 6]]) {
    for (const channels of [1, 4]) {
        test('logical atlas ' + width + 'x' + height + ' x' + channels + ' full and straddling patches', () => {
            const storage = atlasStorage(width, height, 8);
            assert.ok(storage.width <= 8 && storage.height <= 8);
            const atlas = {width, height, storageWidth: storage.width, folded: storage.folded};
            const texture = new Uint8Array(storage.width * storage.height * channels);
            const expected = new Uint8Array(width * height * channels);
            function update(x, y, w, h, seed) {
                const data = Uint8Array.from({length: w * h * channels}, (_, k) => (k + seed) % 251);
                for (let i = 0; i < h; i++) {
                    expected.set(data.subarray(i*w*channels, (i+1)*w*channels), ((y+i)*width+x)*channels);
                }
                forEachAtlasUpload(atlas, {x, y, width: w, height: h, data}, channels, (left, top, cols, rows, pixels) => {
                    assert.ok(left >= 0 && top >= 0 && left+cols <= storage.width && top+rows <= storage.height);
                    assert.equal(pixels.length, rows * cols * channels);
                    assert.equal(pixels.buffer, data.buffer);
                    for (let row = 0; row < rows; row++) {
                        const offset = ((top + row) * storage.width + left) * channels;
                        texture.set(pixels.subarray(row*cols*channels, (row+1)*cols*channels), offset);
                    }
                });
                assert.deepEqual(texture.subarray(0, expected.length), expected);
            }
            update(0, 0, width, height, 1);
            update(width > 2 ? 1 : 0, height > 2 ? 1 : 0, Math.max(1, width-2), Math.max(1, height-2), 23);
            update(width-1, height-1, 1, 1, 87);
        });
    }
}

test('folded pages preserve strict frame and atlas allocation limits', () => {
    const decode = (width, pages) => {
        const packet = pagedPacket({width, height: 2, instances: [], pages, glyphs: [255]});
        return decodeRuneScene(packet.buffer, 0, packet.length, 8);
    };
    const scene = decode(4, [{width: 16, height: 4, data: new Uint8Array(256)}]);
    assert.equal(scene.imagePages[0].width, 16);
    assert.throws(() => decode(9, [{width: 1, height: 1, data: new Uint8Array(4)}]), /texture limits/);
    assert.throws(() => decode(2, [{width: 16, height: 5}]), /texture limits/);
    assert.throws(() => atlasStorage(16385, 1, 8192), /texture limits/);
});
