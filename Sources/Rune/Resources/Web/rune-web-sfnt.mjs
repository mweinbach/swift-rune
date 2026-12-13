// Face zero of a TTF/OTF/TTC. All offsets in a collection are relative to
// the original file. Borrow the caller's bytes until a usable face is known.
const utf16 = new TextDecoder('utf-16be', { ignoreBOM: true });
let macRoman;

export function sfntTables(bytes) {
    if (bytes.length < 12) return null;
    const data = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    let dir = 0;
    if (data.getUint32(0) === 0x74746366) { // ttcf
        const faces = data.getUint32(8);
        if (!faces || 12 + 4 * faces > bytes.length) return null;
        dir = data.getUint32(12);
    }
    if (dir + 12 > bytes.length || ![0x10000, 0x4f54544f, 0x74727565].includes(data.getUint32(dir))) return null;
    const count = data.getUint16(dir + 4);
    if (dir + 12 + count * 16 > bytes.length) return null;
    const tables = new Map();
    for (let i = 0; i < count; ++i) {
        const record = dir + 12 + 16 * i;
        const tag = String.fromCharCode(...bytes.subarray(record, record + 4));
        if (tag === 'hvgl') return null;
        const offset = data.getUint32(record + 8), size = data.getUint32(record + 12);
        if (offset && offset + size <= bytes.length) tables.set(tag, [offset, size]);
    }
    return tables;
}

function usableCmap(data) {
    if (!data || data.byteLength < 4) return false;
    const count = data.getUint16(2);
    if (4 + count * 8 > data.byteLength) return false;
    for (let i = 0; i < count; ++i) {
        const entry = 4 + 8 * i;
        const platform = data.getUint16(entry), id = data.getUint16(entry + 2);
        if (!(platform === 0 && (id <= 4 || id === 6) || platform === 1 && id === 0 ||
              platform === 3 && (id === 0 || id === 1 || id === 10))) continue;
        const start = data.getUint32(entry + 4), remaining = data.byteLength - start;
        if (!start || remaining < 2) continue;
        const format = data.getUint16(start);
        if (format === 0 && remaining >= 262) return true;
        if ((format === 4 || format === 6) && remaining >= 4) {
            const length = data.getUint16(start + 2);
            if (length >= (format === 4 ? 14 : 10) && length <= remaining) return true;
        }
        if ((format === 10 || format === 12 || format === 13) && remaining >= 8) {
            const length = data.getUint32(start + 4);
            if (length >= (format === 10 ? 20 : 16) && length <= remaining) return true;
        }
    }
    return false;
}

// Fontique ranks the absolute first record as a fallback. Only an absent
// typographic name can fall back to the legacy family name. An invalid
// preferred record makes the face unusable.
function pickName(data, id) {
    const count = data.getUint16(2), strings = data.getUint16(4);
    if (6 + 12 * count > data.byteLength || strings > data.byteLength) return null;
    let best = 0, priority = 0;
    for (let i = 0; i < count; ++i) {
        const p = 6 + 12 * i;
        if (data.getUint16(p + 6) !== id) continue;
        const lang = data.getUint16(p + 4);
        const rank = lang === 0x409 ? 3 : lang === 0 ? 2 : i === 0 ? 1 : 0;
        if (rank > priority) { best = p; priority = rank; }
        if (rank === 3) break;
    }
    if (!best) return undefined;
    const platform = data.getUint16(best), encoding = data.getUint16(best + 2);
    const pos = strings + data.getUint16(best + 10), length = data.getUint16(best + 8);
    if (pos + length > data.byteLength) return null;
    if (platform === 0 || platform === 3 && [0, 1, 10].includes(encoding)) {
        return utf16.decode(new Uint8Array(data.buffer, data.byteOffset + pos, length & ~1));
    }
    if (platform === 1 && encoding === 0) {
        macRoman ??= new TextDecoder('macintosh');
        return macRoman.decode(new Uint8Array(data.buffer, data.byteOffset + pos, length));
    }
    return null;
}

function weightAxis(data) {
    if (!data || data.byteLength < 16) return;
    const offset = data.getUint16(4), count = data.getUint16(8), stride = data.getUint16(10);
    if (!offset || stride < 20 || offset + count * stride > data.byteLength) return;
    for (let i = 0; i < count; ++i) {
        const axis = offset + i * stride;
        if (data.getUint32(axis) !== 0x77676874) continue; // wght
        const low = data.getInt32(axis + 4) / 65536, high = data.getInt32(axis + 12) / 65536;
        if (low >= 1 && low <= high && high <= 1000) return low + ' ' + high;
        return;
    }
}

export function describeTables(bytes, tags, declared) {
    if (!tags || tags.has('hvgl')) return null;
    function table(tag) {
        const range = tags.get(tag);
        if (range && range[0] + range[1] <= bytes.byteLength)
            return new DataView(bytes.buffer, bytes.byteOffset + range[0], range[1]);
    }
    const name = table('name');
    if (!name || name.byteLength < 6 || !usableCmap(table('cmap'))) return null;
    const preferred = pickName(name, 16);
    const family = (preferred === undefined ? pickName(name, 1) : preferred)
        ?.replace(/[\u0000-\u001f\u007f-\u009f]/gu, '').trim();
    if (!family) return null;
    const os2 = table('OS/2'), head = table('head');
    let nominal = 400, style = 'normal', stretch = 'normal';
    if (os2?.byteLength >= 78) {
        nominal = os2.getUint16(4);
        const flags = os2.getUint16(62);
        style = flags & 1 ? 'italic' : flags & 512 ? 'oblique' : 'normal';
        const widths = ['ultra-condensed', 'extra-condensed', 'condensed', 'semi-condensed', 'normal',
            'semi-expanded', 'expanded', 'extra-expanded', 'ultra-expanded'];
        stretch = widths[os2.getUint16(6) - 1] ?? 'normal';
    } else if (head?.byteLength >= 54) {
        const flags = head.getUint16(44);
        nominal = flags & 1 ? 700 : 400;
        style = flags & 2 ? 'italic' : 'normal';
    }
    const weight = declared?.get(family.toLowerCase())?.get(nominal) ?? weightAxis(table('fvar')) ??
        String(Math.min(1000, Math.max(1, nominal)));
    return { family, weight, style, stretch, color: ['COLR', 'CBDT', 'sbix', 'SVG '].some(tag => tags.has(tag)) };
}
