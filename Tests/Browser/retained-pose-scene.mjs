const width = 96, height = 64, count = 6;
const clip = [8, 12, 64, 48];
const canvas = [0, 0, width, height];
function rect(bounds, color, mask = canvas) {
    const data = new Float32Array(32);
    data.set(bounds);
    data.set(color, 8);
    data[18] = 0.5;
    data[19] = 1;
    data.set(mask, 24);
    return data;
}
const thumb = top => rect([74, top, 8, 14], [1, 1, 0, 1]);

export function ordinaryScene(dy = 0, top = 12, arm = false) {
    const bytes = new ArrayBuffer(56 + count * 128 + 5);
    new Uint32Array(bytes, 0, 14).set([0x32475352, width, height, 7, count, 1, 1, 1, 1, 0, 0, 0, 0x3f800000, 0]);
    const mask = arm ? [-1000, -1000, 1000, 1000] : clip;
    const items = [
        rect(canvas, [0, 0, 1, 1]),
        // Covers the whole static background before projection and clip.
        rect([0, -dy, width, height], [1, 0, 0, 1], mask),
        rect([4, 30 - dy, 78, 18], [0, 1, 0, 1], mask),
        rect([8, 64 - dy, 72, 20], [0, 1, 1, 1], mask),
        rect([44, 24, 30, 18], [1, 1, 1, 1]),
        thumb(top)
    ];
    for (let i = 0; i < count; ++i) new Float32Array(bytes, 56 + 128 * i, 32).set(items[i]);
    return bytes;
}

export function poseScene({arm = false, dy = 0, top, serial = 21} = {}) {
    const base = arm ? new Uint8Array(ordinaryScene(0, 12, true)) : null;
    const chrome = top === undefined ? 0 : 1;
    const offset = 72 + chrome * 132;
    const bytes = new ArrayBuffer(offset + (base ? base.length : 0));
    new Uint32Array(bytes, 0, 18).set([
        0x31505352, width, height, Number(arm), serial, count, 1, 4,
        8, 12, 56, 36, 0, 0, 0, 0, chrome, offset
    ]);
    new Float32Array(bytes, 48, 4).set([0, dy, 0, 0]);
    if (chrome) {
        new DataView(bytes).setUint32(72, 5, true);
        new Float32Array(bytes, 76, 32).set(thumb(top));
    }
    if (base) new Uint8Array(bytes, offset).set(base);
    return bytes;
}
