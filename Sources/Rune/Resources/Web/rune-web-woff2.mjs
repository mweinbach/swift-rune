// The browser's FontFace decoder handles glyph reconstruction, hints and validation. It still
// needs a CSS family up front. Read the untransformed name and style metadata from the WOFF2
// Brotli stream, keeping the original compressed bytes for Canvas, DOM and feature aliases.
export const maxFontBytes = 64 * 1024 * 1024;
const tags = [
    'cmap','head','hhea','hmtx','maxp','name','OS/2','post','cvt ','fpgm','glyf','loca','prep','CFF ','VORG','EBDT',
    'EBLC','gasp','hdmx','kern','LTSH','PCLT','VDMX','vhea','vmtx','BASE','GDEF','GPOS','GSUB','EBSC','JSTF','MATH',
    'CBDT','CBLC','COLR','CPAL','SVG ','sbix','acnt','avar','bdat','bloc','bsln','cvar','fdsc','feat','fmtx','fvar',
    'gvar','hsty','just','lcar','mort','morx','opbd','prop','trak','Zapf','Silf','Glat','Gloc','Feat','Sill'
];

export function isWoff2(bytes) {
    return bytes[0] === 0x77 && bytes[1] === 0x4f && bytes[2] === 0x46 && bytes[3] === 0x32;
}

function check(valid) {
    if (!valid) throw new Error('Invalid or oversized WOFF2 font');
}

// Stop a malformed stream at the declared expansion size. Never materialize an unbounded
// response with arrayBuffer() and only keep the small slices used for the CSS descriptor.
async function readTables(compressed, length, tables, decoder) {
    const reader = new Blob([compressed]).stream().pipeThrough(decoder).getReader();
    const wanted = ['name', 'cmap', 'OS/2', 'head', 'fvar'].filter(tag => tables.has(tag));
    const ranges = wanted.map(tag => ({ tag, start: tables.get(tag)[0], size: tables.get(tag)[1] }));
    const bytes = new Uint8Array(ranges.reduce((n, range) => n + range.size, 0));
    let offset = 0;
    for (const range of ranges) {
        tables.set(range.tag, [offset, range.size]);
        offset += range.size;
    }
    let seen = 0;
    try {
        for (;;) {
            const { value, done } = await reader.read();
            if (done) break;
            const next = seen + value.byteLength;
            check(next <= length);
            for (const { tag, start, size } of ranges) {
                const left = Math.max(start, seen), right = Math.min(start + size, next);
                if (right > left) bytes.set(value.subarray(left - seen, right - seen), tables.get(tag)[0] + left - start);
            }
            seen = next;
        }
        check(seen === length);
        return { bytes, tables };
    } finally {
        await reader.cancel().catch(() => {});
    }
}

// Directory validation runs synchronously so a bad asset can be refused by the Wasm import.
export function woff2Metadata(bytes) {
    check(isWoff2(bytes) && bytes.length >= 48 && bytes.length <= maxFontBytes);
    const data = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const count = data.getUint16(12), size = data.getUint32(16), compressed = data.getUint32(20);
    check([0x10000, 0x4f54544f, 0x74727565].includes(data.getUint32(4)));
    check(data.getUint32(8) === bytes.length && data.getUint16(14) === 0);
    check(count > 0 && count <= 512 && size >= 12 && size <= maxFontBytes && compressed > 0);
    let pos = 48;
    function byte() {
        check(pos < bytes.length);
        return bytes[pos++];
    }
    function base128() {
        let n = 0;
        for (let i = 0; i < 5; ++i) {
            const b = byte();
            check((i !== 0 || b !== 0x80) && n < 0x2000000);
            n = n * 128 + (b & 0x7f);
            if (b < 128) return n;
        }
        throw new Error('Invalid WOFF2 base128 length');
    }
    const tables = new Map();
    let length = 0, originalSize = 12 + 16 * count;
    for (let i = 0; i < count; ++i) {
        const flags = byte(), transform = flags >> 6;
        const tag = tags[flags & 63] ?? String.fromCharCode(byte(), byte(), byte(), byte());
        check(!tables.has(tag));
        const original = base128();
        originalSize += Math.ceil(original / 4) * 4;
        const glyphs = tag === 'glyf' || tag === 'loca';
        check(glyphs ? transform === 0 || transform === 3 : transform === 0 || (tag === 'hmtx' && transform === 1));
        const transformed = glyphs ? transform === 0 : transform !== 0;
        const size = transformed ? base128() : original;
        check(tag !== 'loca' || !transformed || size === 0);
        tables.set(tag, [length, size]);
        length += size;
        check(length <= maxFontBytes && originalSize <= maxFontBytes);
    }
    const end = pos + compressed, padded = Math.ceil(end / 4) * 4;
    check(tables.has('name') && originalSize === size && padded <= bytes.length);
    for (const field of [28, 40]) {
        const start = data.getUint32(field), count = data.getUint32(field + 4);
        if (count) check(start >= padded && start + count <= bytes.length);
    }
    let decoder;
    try { decoder = new DecompressionStream('brotli'); }
    catch { return null; } // Browser FontFace often supports WOFF2 before Compression Streams does.
    return readTables(bytes.subarray(pos, end), length, tables, decoder);
}

// A host can supply exact CSS descriptors for anonymous bytes and fingerprinted URLs. For
// conventional URLs such as "Geist-Mono-Bold.woff2", the filename gives a useful CSS alias.
export function urlFontDescriptor(url) {
    if (!url) return null;
    const path = new URL(url);
    if (!['https:', 'http:', 'file:'].includes(path.protocol)) return null;
    const stem = decodeURIComponent(path.pathname.split('/').at(-1)).replace(/\.woff2$/i, '');
    const name = stem.replace(/[-_]+/g, ' ').trim();
    const match = / (thin|extralight|light|regular|medium|semibold|bold|extrabold|black|[1-9]00|variable)? *(italic)?$/i.exec(name);
    const family = (match ? name.slice(0, match.index) : name).trim();
    if (!family) return null;
    const weights = { thin: 100, extralight: 200, light: 300, regular: 400, medium: 500, semibold: 600,
        bold: 700, extrabold: 800, black: 900, variable: '1 1000' };
    const style = match?.[2] ? 'italic' : 'normal';
    const raw = match?.[1]?.toLowerCase();
    return { family, weight: String(weights[raw] ?? raw ?? 400), style };
}
