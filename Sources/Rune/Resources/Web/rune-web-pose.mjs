import { decodeRuneScene } from './rune-web-packet.mjs';

// RSP1 wraps one regular scene on arm. Later frames carry only viewport,
// clipping, a vec4 projection and up to two independent scrollbar rectangles.
export const poseMagic = 0x31505352;
const headerBytes = 72, chromeBytes = 132;

export class RunePoseScene {
    decode(packet, maxSize, atlasSequence) {
        const {buffer, byteLength, byteOffset} = packet;
        if (byteOffset % 4 || byteLength < headerBytes) throw Error('Invalid Rune pose header');
        const header = new Uint32Array(buffer, byteOffset, headerBytes / 4);
        const [magic, width, height, arm, serial, count, start, end, x, y, w, h] = header;
        const projection = new Float32Array(buffer, byteOffset + 48, 4);
        const patches = header[16], offset = header[17];
        if (magic !== poseMagic || arm > 1 || !width || !height || width > maxSize || height > maxSize ||
            start >= end || end > count || !w || !h || x + w > width || y + h > height ||
            !Number.isFinite(projection[0]) || !Number.isFinite(projection[1]) || projection[2] !== 0 || projection[3] !== 0 ||
            patches > 2 || offset !== headerBytes + patches * chromeBytes || offset > byteLength ||
            (arm ? offset === byteLength : offset !== byteLength)) throw Error('Invalid Rune pose geometry');

        const chrome = [];
        for (let i = 0; i < patches; ++i) {
            const address = headerBytes + i * chromeBytes;
            const slot = packet.getUint32(address, true);
            const data = new Uint32Array(buffer, byteOffset + address + 4, 32);
            if (slot >= count || (slot >= start && slot < end) || slot === chrome[0]?.slot ||
                data[17] !== 0 || data[28] || data[29] || data[30] || data[31])
                throw Error('Invalid Rune pose chrome slot');
            chrome.push({slot, data});
        }
        let scene;
        if (arm) {
            scene = decodeRuneScene(buffer, byteOffset + offset, byteLength - offset, maxSize, atlasSequence);
            if (scene.width !== width || scene.height !== height || scene.count !== count ||
                scene.surfaces.length || scene.layerFilters?.size) throw Error('Invalid Rune pose base stream');
            for (let i = 17; i < scene.instances.length; i += 32) {
                const kind = scene.instances[i];
                if (kind === 8 || kind === 9 || kind === 12 || kind === 13)
                    throw Error('Unsupported layer or effect in Rune pose stream');
            }
            // Keep only identity and immutable draw metadata. The next WASI
            // call can reuse or grow memory, invalidating every typed view.
            this.arm = {serial, start, end, width, height, count, clear: scene.clear.slice(),
                sequence: scene.sequence, srgbBlend: scene.srgbBlend, fadeStops: scene.fadeStops.slice()};
        } else {
            const resident = this.arm;
            if (!resident || serial !== resident.serial || start !== resident.start || end !== resident.end ||
                width !== resident.width || height !== resident.height || count !== resident.count ||
                resident.sequence !== atlasSequence) throw Error('Missing resident Rune pose stream');
            scene = {...resident, duplicate: true, surfaces: []};
        }
        scene.pose = {arm: !!arm, serial, start, end, scissor: [x, y, w, h], projection, chrome};
        return scene;
    }
}
