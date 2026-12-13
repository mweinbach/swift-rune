import { decodeOutlineUpload } from './rune-web-outlines.mjs';

const stride = 128;
const headerBytes = 56;

const surfaceHeaderBytes = 40;
const surfaceUniformBytes = 13 * 16;
const surfaceRecordBytes = surfaceHeaderBytes + surfaceUniformBytes;

// The preceding R8 image can end on any byte. Only aligned packet views can be
// read directly as Float32Array; plane data never needs realignment.
export function decodeWebSurfaces(memory, offset, end, count) {
    if (end > memory.byteLength || offset > end || count > (end - offset) / surfaceRecordBytes) {
        throw new Error('Invalid Rune surface packet length');
    }
    const view = new DataView(memory);
    const draws = [];
    for (let i = 0; i < count; i++) {
        if (end - offset < surfaceRecordBytes) throw new Error('Truncated Rune surface descriptor');
        const word = index => view.getUint32(offset + index * 4, true);
        const id = index => (BigInt(word(index + 1)) << 32n) | BigInt(word(index));
        const before = word(0), key = id(1), revision = id(3);
        const width = word(5), height = word(6), format = word(7) & 0x0fffffff;
        const partial = (word(7) & 0x10000000) !== 0;
        const hasHDR = word(7) >>> 31;
        let recordBytes = surfaceRecordBytes + hasHDR * 16;
        const hasVideo = (word(7) & 0x40000000) !== 0;
        const videoElementID = hasVideo ? word(8) : undefined;
        const external = (word(7) & 0x20000000) !== 0;
        if (external && (hasVideo || !word(8) || format !== 3 || word(9) > 3 || width > 8192 || height > 8192)) {
            throw new Error('Invalid Rune external image descriptor');
        }
        const externalID = external ? word(8) : 0, options = external ? word(9) : 0;
        const firstLength = hasVideo || external ? 0 : word(8), secondLength = external ? 0 : word(9);
        if (hasVideo && (!videoElementID || hasHDR || format !== 3 || secondLength)) {
            throw new Error('Invalid Rune video element descriptor');
        }
        const packed = format === 0 || format === 3 || format === 4;
        const stride = packed ? (format === 4 ? 8 : 4) : (format >= 5 ? 2 : 1);
        if (width < 1 || height < 1 || width > 16384 || height > 16384 || format > 6
            || (!packed && ((width | height) & 1))) throw new Error('Invalid Rune surface dimensions or format');
        let previous, regions, pixels = width * height;
        if (partial) {
            if (hasVideo || external || end - offset < recordBytes + 12) throw new Error('Invalid Rune surface patch');
            const base = recordBytes / 4;
            previous = id(base);
            const length = word(base + 2);
            if (previous === revision || length > 64 || end - offset < recordBytes + 12 + 16 * length) {
                throw new Error('Invalid Rune surface patch length or predecessor');
            }
            recordBytes += 12 + 16 * length;
            pixels = 0;
            regions = [];
            for (let i = 0; i < length; ++i) {
                const start = base + 3 + i * 4;
                const x = word(start), y = word(start + 1), w = word(start + 2), h = word(start + 3);
                if (!w || !h || x + w > width || y + h > height || (!packed && ((x | y | w | h) & 1))) {
                    throw new Error('Invalid Rune surface patch bounds');
                }
                pixels += w * h;
                regions.push([x, y, w, h]);
            }
            if (pixels * 4 >= width * height * 3) throw new Error('Invalid Rune surface patch area');
        }
        if (partial || firstLength || secondLength) {
            if (firstLength !== pixels * stride || secondLength !== (packed ? 0 : pixels * stride / 2)) {
                throw new Error('Invalid Rune surface plane dimensions');
            }
        }
        if (firstLength + secondLength > end - offset - recordBytes) {
            throw new Error('Truncated Rune surface planes');
        }
        if (i > 0 && before < draws[i - 1].before) throw new Error('Unordered Rune surface draws');
        const start = offset + surfaceHeaderBytes;
        const uniforms = start % 4 === 0
            ? new Float32Array(memory, start, 52)
            : new Float32Array(new Uint8Array(memory, start, surfaceUniformBytes).slice().buffer);
        const hdr = hasHDR
            ? new Float32Array(new Uint8Array(memory, start + surfaceUniformBytes, 16).slice().buffer)
            : undefined;
        offset += recordBytes;
        const primary = new Uint8Array(memory, offset, firstLength);
        offset += firstLength;
        const chroma = new Uint8Array(memory, offset, secondLength);
        offset += secondLength;
        const draw = { before, key, revision, width, height, format, uniforms, hdr, primary, chroma };
        if (partial) draw.patch = { previous, regions };
        if (hasVideo) draw.videoElementID = videoElementID;
        if (external) {
            draw.externalID = externalID;
            draw.flipY = Boolean(options & 1);
            draw.premultipliedAlpha = Boolean(options & 2);
        }
        draws.push(draw);
    }
    if (offset !== end) throw new Error('Trailing data after Rune surface draws');
    return draws;
}

// The wire format permits 16K strips. Some WebGL and WebGPU devices have
// 8K texture edges even though the entire page easily fits in one texture.
// Keep logical texel coordinates in instances and fold row-major storage
// only when needed. The destination viewport still has the device limit.
export function atlasStorage(width, height, maxSize) {
    if (!(width > maxSize || height > maxSize)) return {width, height, folded: false};
    if (width > 16384 || height > 16384 || width * height > maxSize * maxSize) {
        throw new Error('Rune atlas exceeds GPU texture limits (' + maxSize + ')');
    }
    return {width: maxSize, height: Math.ceil(width * height / maxSize), folded: true};
}

// No repacking, staging buffer or extra copies. A contiguous update usually
// becomes one write and a short final row. A partial-width patch may straddle
// folded rows, so split those spans before handing them to the graphics API.
export function forEachAtlasUpload(atlas, update, channels, write) {
    if (!atlas.folded) return write(update.x, update.y, update.width, update.height, update.data);
    const stride = atlas.storageWidth;
    const rows = update.width === atlas.width ? 1 : update.height;
    const span = rows === 1 ? update.width * update.height : update.width;
    let offset = 0;
    for (let row = 0; row < rows; ++row) {
        let texel = (update.y + row) * atlas.width + update.x;
        for (let remaining = span; remaining > 0;) {
            const x = texel % stride, y = Math.floor(texel / stride);
            const width = Math.min(stride - x, remaining);
            const height = x === 0 && width === stride ? Math.floor(remaining / stride) : 1;
            const length = width * height, end = offset + length * channels;
            write(x, y, width, height, update.data.subarray(offset, end));
            offset = end;
            texel += length;
            remaining -= length;
        }
    }
}

// Validate the full RSG2/RSG3 envelope before either graphics API consumes its zero-copy views.
export function decodeRuneScene(memory, pointer, length, maxSize, atlasSequence) {
    if (length < headerBytes || pointer % 4) throw new Error('Invalid Rune scene header');
    const h = new Uint32Array(memory, pointer, headerBytes / 4);
    const paged = h[0] === 0x33475352;
    if (!paged && h[0] !== 0x32475352) throw new Error('Unsupported Rune GPU scene format');
    const [, width, height, flags, count, gw, gh, iw, ih] = h;
    if (paged && (!iw || ih || !(flags & 32) || (flags & 20))) throw new Error('Invalid Rune paged scene header');
    const pagedGlyphs = paged && !!(flags & 128);
    if (pagedGlyphs && (!gw || gh || (flags & 10))) throw new Error('Invalid Rune glyph page header');
    if (!width || !height || width > maxSize || height > maxSize ||
        (!pagedGlyphs && (!gw || !gh)) || (!paged && (!iw || !ih))) {
        throw new Error(`Rune scene exceeds GPU texture limits (${maxSize})`);
    }
    if (!pagedGlyphs) atlasStorage(gw, gh, maxSize);
    if (!paged) atlasStorage(iw, ih, maxSize);
    const primitiveBytes = count * stride;
    let offset = headerBytes + primitiveBytes;
    if (length < offset) throw new Error('Invalid Rune scene length');
    const packet = new DataView(memory, pointer, length);
    let sequence, previous, duplicate = false;
    if (flags & 32) {
        if (length - offset < 8) throw new Error('Truncated Rune atlas sequence');
        previous = packet.getUint32(offset, true);
        sequence = packet.getUint32(offset + 4, true);
        offset += 8;
        duplicate = sequence === atlasSequence;
    }
    // Optional packed ScrollFade::stops words (2 x uint32 representing exact f32 integers in g.flags.zw).
    let fadeStops = [0, 0];
    if (flags & 256) {
        if (length - offset < 8) throw new Error('Truncated Rune fade stops');
        fadeStops = [packet.getUint32(offset, true), packet.getUint32(offset + 4, true)];
        offset += 8;
    }
    const instances = new Float32Array(memory, pointer + headerBytes, count * 32);
    let layerFilters;
    if (flags & 512) {
        if (length - offset < 4) throw new Error('Truncated Rune filter count');
        const records = packet.getUint32(offset, true);
        offset += 4;
        if (records > count * 4 || records * 168 > length - offset) throw new Error('Invalid Rune filter count');
        layerFilters = new Map();
        for (let n = 0; n < records; ++n, offset += 168) {
            const index = packet.getUint32(offset, true), tag = packet.getUint32(offset + 4, true);
            const kind = instances[index * 32 + 17];
            const matches = tag === 1 ? kind === 13 && instances[index * 32 + 18] === tag
                : (tag === 4 || tag === 6 || tag === 7 || tag === 8) && kind === 8 && instances[index * 32 + 19] === tag;
            if (!matches || (tag !== 8 && layerFilters.has(index))) throw new Error('Invalid Rune filter marker');
            // Retained cycles can outlive this WASM packet.
            const values = new Float32Array(memory, pointer + offset + 8, 40).slice();
            if (!values.every(Number.isFinite)) throw new Error('Invalid Rune filter uniforms');
            if (tag !== 8) {
                layerFilters.set(index, { tag, values });
                continue;
            }
            // A shadow stack is carried in consecutive four-entry chunks.
            // Validate before handing any dimensions or tap counts to the GPU.
            const start = values[4], size = values[5], total = values[6];
            const previous = layerFilters.get(index);
            if (!Number.isInteger(total) || total < 1 || total > 16 || start !== (previous?.entries.length ?? 0) ||
                previous && previous.values[6] !== total || size !== Math.min(4, total - start) || size <= 0 ||
                values.subarray(0, 4).some((v, i) => v < 0 || previous && previous.values[i] !== v))
                throw new Error('Invalid Rune shadow chunk');
            const filter = previous ?? { tag, values, entries: [] };
            for (let j = 0; j < size; ++j) {
                const at = 8 + j * 8;
                const [x, y, sigma] = values.subarray(at, at + 3);
                const color = values.slice(at + 4, at + 8);
                if (sigma < 0 || sigma > 64 || color[3] <= 0) throw new Error('Invalid Rune shadow entry');
                filter.entries.push({ x, y, sigma, color });
            }
            layerFilters.set(index, filter);
        }
        for (const filter of layerFilters.values()) {
            if (filter.tag === 8 && filter.entries.length !== filter.values[6])
                throw new Error('Truncated Rune shadow stack');
        }
    }
    function readShaderSpecs(definitions, sourceEnd) {
        const decoder = new TextDecoder('utf-8', {fatal: true});
        function string(bytes) {
            const stride = Math.ceil(bytes / 4) * 4;
            if (stride > sourceEnd - offset) throw new Error('Truncated Rune element shader source');
            // Copy before decoding. WASM may use shared memory, and retained
            // cycles must outlive the next packet and memory growth.
            const value = decoder.decode(new Uint8Array(memory, pointer + offset, bytes).slice());
            offset += stride;
            return value;
        }
        const specs = [];
        for (let i = 0; i < definitions; i++) {
            if (sourceEnd - offset < 20) throw new Error('Truncated Rune element shader definition');
            const low = packet.getUint32(offset, true), high = packet.getUint32(offset + 4, true);
            const a = packet.getUint32(offset + 8, true), b = packet.getUint32(offset + 12, true);
            const c = packet.getUint32(offset + 16, true);
            offset += 20;
            if (!a || !b) throw new Error('Missing Rune element shader entry or source');
            specs.push({key: low + '/' + high, entry: string(a), wgsl: string(b), glsl: string(c)});
        }
        return specs;
    }
    let elementShaders;
    if ((flags & 8192) && !(flags & 1024)) throw new Error('Missing Rune extended shader table');
    if (flags & 1024) {
        if (length - offset < 8) throw new Error('Truncated Rune element shader header');
        const definitions = packet.getUint32(offset, true), placements = packet.getUint32(offset + 4, true);
        offset += 8;
        const extended = !!(flags & 8192);
        const recordSize = extended ? 131 * 4 : 78 * 4;
        const remaining = length - offset;
        if (!definitions || definitions > placements || placements > count ||
            definitions * 20 + placements * recordSize > remaining) {
            throw new Error('Invalid Rune element shader count');
        }
        const specs = readShaderSpecs(definitions, length - recordSize * placements);
        elementShaders = new Map();
        for (let i = 0; i < placements; i++, offset += recordSize) {
            const index = packet.getUint32(offset, true), spec = specs[packet.getUint32(offset + 4, true)];
            if (!spec || instances[index * 32 + 17] !== 8 || instances[index * 32 + 19] !== 2 ||
                elementShaders.has(index)) throw new Error('Invalid Rune element shader marker');
            const words = new Uint32Array(memory, pointer + offset + 8, extended ? 124 : 76).slice();
            if (words[10] > 64 || words[11] !== (flags & 1)) throw new Error('Invalid Rune element shader uniforms');
            if (extended) {
                const pending = packet.getUint32(offset + 126 * 4, true);
                if (pending > 1) throw new Error('Invalid Rune shader pending mode');
                const pages = new Uint32Array(memory, pointer + offset + 127 * 4, 4).slice();
                elementShaders.set(index, {spec, words, pending, pages});
            } else elementShaders.set(index, {spec, words});
        }
    }
    let prewarmShaders;
    if (flags & 4096) {
        if (length - offset < 4) throw new Error('Truncated Rune element shader prewarm header');
        const definitions = packet.getUint32(offset, true);
        offset += 4;
        if (!definitions || definitions > 64 || definitions * 20 > length - offset)
            throw new Error('Invalid Rune element shader prewarm count');
        prewarmShaders = readShaderSpecs(definitions, length);
    }
    let outlines;
    if (flags & 2048) {
        outlines = decodeOutlineUpload(packet, offset, length);
        offset += 32 + outlines.words.byteLength;
    }
    function readAtlas(width, height, channels, bits, fullFlag, patchFlag) {
        const full = !!(bits & fullFlag);
        let x = 0, y = 0, w = width, h = height;
        if (bits & patchFlag) {
            if (full || sequence === undefined) throw new Error('Invalid Rune atlas flags');
            x = packet.getUint32(offset, true);
            y = packet.getUint32(offset + 4, true);
            w = packet.getUint32(offset + 8, true);
            h = packet.getUint32(offset + 12, true);
            offset += 16;
            if (!w || !h || x + w > width || y + h > height) throw new Error('Rune atlas patch exceeds its texture');
        } else if (!full) { return null; }
        const size = w * h * channels;
        if (size > length - offset) throw new Error('Truncated Rune atlas data');
        const data = new Uint8Array(memory, pointer + offset, size);
        offset += size;
        return { full, x, y, width: w, height: h, data };
    }
    function readPages(count, channels) {
        if (count > (length - offset) / 12) throw new Error('Truncated Rune texture page descriptors');
        const pages = [];
        for (let index = 0; index < count; index++) {
            if (length - offset < 12) throw new Error('Truncated Rune texture page descriptor');
            const width = packet.getUint32(offset, true), height = packet.getUint32(offset + 4, true);
            const bits = packet.getUint32(offset + 8, true);
            offset += 12;
            if ((!width !== !height) || bits > 2 || (!width && bits)) {
                throw new Error('Invalid Rune texture page geometry at page ' + index + ': ' + width + 'x' + height + ' flags=' + bits + ' max=' + maxSize);
            }
            atlasStorage(width, height, maxSize);
            pages.push({width, height, update: readAtlas(width, height, channels, bits, 1, 2)});
        }
        return pages;
    }
    const glyphPages = pagedGlyphs ? readPages(gw, 1)
        : [{width: gw, height: gh, update: readAtlas(gw, gh, 1, flags, 2, 8)}];
    const imagePages = paged ? readPages(iw, 4)
        : [{width: iw, height: ih, update: readAtlas(iw, ih, 4, flags, 4, 16)}];
    const glyphs = glyphPages[0].update;
    const fullyUploaded = page => !page.width || page.update?.full;
    const full = glyphPages.every(fullyUploaded) && imagePages.every(fullyUploaded);
    if (sequence !== undefined && !duplicate && !full && previous !== atlasSequence) {
        throw new Error('Rune atlas patch requires its matching resident scene');
    }
    const images = imagePages[0].update;
    const surfaces = decodeWebSurfaces(memory, pointer + offset, pointer + length, h[13]);
    const clear = new Float32Array(memory, pointer + 36, 4);
    return {width, height, count, glyphWidth: glyphPages[0].width, glyphHeight: glyphPages[0].height, glyphPages, imageWidth: imagePages[0].width, imageHeight: imagePages[0].height, imagePages, paged,
        sequence, duplicate, glyphs, images, surfaces, clear, instances, srgbBlend: !!(flags & 1), fadeStops, layerFilters, elementShaders, prewarmShaders, outlines};
}

// Plain primitives inherit the current binding. Base glyphs can use any image binding.
// A secondary glyph page or a new image page changes the pair as in Renderer::batch.
export function forEachAtlasPageRun(instances, first, count, imageCount, glyphCount, emit, prefix) {
    if (!count && !prefix) return;
    const resolve = (raw, size) => {
        const page = Math.max(0, Math.trunc(raw));
        return page < size ? page : -1;
    };
    let begin = prefix?.first ?? first, image = prefix?.image ?? 0, glyph = prefix?.glyph ?? 0;
    const end = first + count;
    for (let i = first; i < end; i++) {
        const offset = i * 32 + 16;
        const kind = instances[offset + 1];
        let nextImage = image, nextGlyph = glyph;
        if (kind === 7) {
            nextImage = resolve(instances[offset], imageCount);
            nextGlyph = 0;
        } else if (kind === 2) {
            const requested = resolve(instances[offset + 2], glyphCount);
            // Both root and offscreen Rust targets fall back to the base glyph bind.
            nextGlyph = requested < 0 ? 0 : requested;
            if (requested !== 0 || glyph !== 0) nextImage = 0;
        } else continue;
        if (nextImage === image && nextGlyph === glyph) continue;
        if (begin < i) emit(begin, i - begin, image, glyph);
        begin = i;
        image = nextImage;
        glyph = nextGlyph;
    }
    emit(begin, end - begin, image, glyph);
}
