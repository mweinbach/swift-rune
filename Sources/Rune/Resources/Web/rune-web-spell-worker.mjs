// Adapted from rune-spell/src/web.js at b6db6aed5. MIT, copyright (c) 2026 Anomaly.
// See rune-spellbook-LICENSE.txt.
// Dedicated off-thread Web Worker host for zero-import `spell.wasm` using the `RW01` transferable
// `ArrayBuffer` framing protocol (matching `crates/rune/src/platform/web/wasm_worker.js`).
const SPELL_MAX_DECODED_BYTES = 64 * 1024 * 1024;
const SPELL_MAX_WORD_BYTES = 512;
const SPELL_MAX_LEARNED_BYTES = 256;
const SPELL_MAX_WIRE_BYTES = 32 * 1024;
const SPELL_MAX_INLINE_SUGGESTS = 16;

export function supportsSpellWorker() {
    return (
        typeof globalThis.Worker === 'function' &&
        typeof globalThis.Blob === 'function' &&
        typeof globalThis.URL?.createObjectURL === 'function'
    );
}

export function buildSpellWorkerScript() {
    return `
const MAX_DECODED = ${SPELL_MAX_DECODED_BYTES};
const MAX_WORD = ${SPELL_MAX_WORD_BYTES};
const MAX_LEARNED = ${SPELL_MAX_LEARNED_BYTES};
const MAX_WIRE = ${SPELL_MAX_WIRE_BYTES};
const MAX_INLINE_SUGGESTS = ${SPELL_MAX_INLINE_SUGGESTS};
const OP_LOAD_DICT = 1;
const OP_FREE_DICT = 2;
const OP_CHECK_WORDS = 3;
const OP_SUGGEST = 4;
const OP_ADD_WORD = 5;
const ERR_REJECTED = 1;
const ERR_TRAPPED = 2;
const WORD_MISSPELLED = 0;
const WORD_CORRECT = 1;
const WORD_SKIPPED = 2;

let ex = null;
let poisoned = false;

function makeReply(kind, id, payload) {
  const len = payload ? payload.byteLength : 0;
  const out = new Uint8Array(16 + len);
  const dv = new DataView(out.buffer);
  out[0] = 0x52; out[1] = 0x57; out[2] = 0x30; out[3] = 0x31;
  out[4] = 1; out[5] = kind;
  dv.setUint16(6, 0, true);
  dv.setUint32(8, id >>> 0, true);
  dv.setUint32(12, len >>> 0, true);
  if (len > 0) out.set(payload, 16);
  return out;
}

function sendOk(id, payload) {
  const frame = makeReply(2, id, payload);
  self.postMessage({ kind: 'res', frame: frame.buffer, fatal: false }, [frame.buffer]);
}

function sendErr(id, code, fatal) {
  const frame = makeReply(3, id, new Uint8Array([code]));
  self.postMessage({ kind: 'res', frame: frame.buffer, fatal: !!fatal }, [frame.buffer]);
}

function allocWrite(bytes) {
  if (!bytes || bytes.byteLength === 0) return { ptr: 0, len: 0 };
  const len = bytes.byteLength >>> 0;
  const ptr = ex.alloc(len) >>> 0;
  if (ptr === 0) return null;
  const mem = new Uint8Array(ex.memory.buffer);
  if (ptr + len > mem.byteLength) throw new Error('alloc oob');
  mem.set(bytes, ptr);
  return { ptr, len };
}

function freeBuf(buf) {
  if (!buf || buf.ptr === 0 || buf.len === 0) return;
  try {
    ex.dealloc(buf.ptr >>> 0, buf.len >>> 0);
  } catch (_) {
    poisoned = true;
    throw new Error('dealloc trap');
  }
}

function readWireSuggestions(ptr, len) {
  if (len === 0) return [];
  if (len > MAX_WIRE) throw new Error('wire oversized');
  const mem = new Uint8Array(ex.memory.buffer);
  if (ptr + len > mem.byteLength) throw new Error('wire oob');
  const raw = mem.subarray(ptr, ptr + len);
  if (raw.byteLength < 4) throw new Error('wire truncated');
  const dv = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
  const count = dv.getUint32(0, true);
  if (count > 64) throw new Error('wire count');
  let off = 4;
  const dec = new TextDecoder('utf-8', { fatal: true });
  const items = [];
  for (let i = 0; i < count; i++) {
    if (raw.byteLength - off < 4) throw new Error('wire item len');
    const n = dv.getUint32(off, true);
    off += 4;
    if (n > 256 || raw.byteLength - off < n) throw new Error('wire item body');
    items.push(dec.decode(raw.subarray(off, off + n)));
    off += n;
  }
  if (off !== raw.byteLength) throw new Error('wire trailing');
  return items;
}

function encodeWireSuggestions(items) {
  if (!items.length) return new Uint8Array(0);
  const enc = new TextEncoder();
  const bufs = [];
  let total = 4;
  for (const s of items) {
    if (bufs.length >= 64) break;
    const b = enc.encode(s);
    if (b.byteLength > 256) continue;
    if (total + 4 + b.byteLength > MAX_WIRE) break;
    bufs.push(b);
    total += 4 + b.byteLength;
  }
  if (!bufs.length) return new Uint8Array(0);
  const out = new Uint8Array(total);
  const dv = new DataView(out.buffer);
  dv.setUint32(0, bufs.length >>> 0, true);
  let off = 4;
  for (const b of bufs) {
    dv.setUint32(off, b.byteLength >>> 0, true);
    off += 4;
    out.set(b, off);
    off += b.byteLength;
  }
  return out;
}

function suggestAcrossBuf(dicts, wb, maxPer) {
  const merged = [];
  for (const d of dicts) {
    const outLen = ex.suggest(d, wb.ptr, wb.len, maxPer >>> 0) >>> 0;
    if (outLen === 0) continue;
    const op = ex.out_ptr() >>> 0;
    const found = readWireSuggestions(op, outLen);
    for (const s of found) {
      if (!merged.includes(s)) merged.push(s);
    }
  }
  return encodeWireSuggestions(merged);
}

function handleLoadDict(id, body) {
  if (body.byteLength < 13) return sendErr(id, ERR_REJECTED, false);
  const dv = new DataView(body.buffer, body.byteOffset, body.byteLength);
  const affLen = dv.getUint32(1, true);
  const dicLen = dv.getUint32(5, true);
  const learnedCount = dv.getUint32(9, true);
  if (affLen === 0 || dicLen === 0 || affLen > MAX_DECODED || dicLen > MAX_DECODED) {
    return sendErr(id, ERR_REJECTED, false);
  }
  let off = 13;
  if (body.byteLength - off < affLen + dicLen) return sendErr(id, ERR_REJECTED, false);
  const aff = body.subarray(off, off + affLen); off += affLen;
  const dic = body.subarray(off, off + dicLen); off += dicLen;
  const learned = [];
  for (let i = 0; i < learnedCount; i++) {
    if (body.byteLength - off < 4) return sendErr(id, ERR_REJECTED, false);
    const wl = dv.getUint32(off, true); off += 4;
    if (body.byteLength - off < wl) return sendErr(id, ERR_REJECTED, false);
    if (wl > 0 && wl <= MAX_LEARNED) learned.push(body.subarray(off, off + wl));
    off += wl;
  }
  let affBuf = null;
  let dicBuf = null;
  let dictId = -1;
  try {
    affBuf = allocWrite(aff);
    if (!affBuf) return sendErr(id, ERR_REJECTED, false);
    dicBuf = allocWrite(dic);
    if (!dicBuf) return sendErr(id, ERR_REJECTED, false);
    dictId = ex.load_dict(affBuf.ptr, affBuf.len, dicBuf.ptr, dicBuf.len) | 0;
  } finally {
    if (dicBuf) freeBuf(dicBuf);
    if (affBuf) freeBuf(affBuf);
  }
  if (dictId < 0) return sendErr(id, ERR_REJECTED, false);
  for (const w of learned) {
    let wb = null;
    try {
      wb = allocWrite(w);
      if (wb) ex.add_word(dictId, wb.ptr, wb.len);
    } finally {
      if (wb) freeBuf(wb);
    }
  }
  const out = new Uint8Array(4);
  new DataView(out.buffer).setInt32(0, dictId, true);
  sendOk(id, out);
}

function handleFreeDict(id, body) {
  if (body.byteLength !== 5) return sendErr(id, ERR_REJECTED, false);
  const dictId = new DataView(body.buffer, body.byteOffset, body.byteLength).getInt32(1, true);
  ex.free_dict(dictId);
  sendOk(id, null);
}

function handleCheckWords(id, body) {
  if (body.byteLength < 13) return sendErr(id, ERR_REJECTED, false);
  const dv = new DataView(body.buffer, body.byteOffset, body.byteLength);
  const dc = dv.getUint32(1, true);
  let off = 5;
  if (dc > 64 || body.byteLength - off < dc * 4 + 8) return sendErr(id, ERR_REJECTED, false);
  const dicts = [];
  for (let i = 0; i < dc; i++) {
    dicts.push(dv.getInt32(off, true));
    off += 4;
  }
  const maxSuggest = dv.getUint32(off, true); off += 4;
  const wc = dv.getUint32(off, true); off += 4;
  if (wc > 16384) return sendErr(id, ERR_REJECTED, false);
  const statuses = new Uint8Array(wc);
  const inlineSuggests = [];
  let inlineBytes = 0;
  for (let i = 0; i < wc; i++) {
    if (body.byteLength - off < 4) return sendErr(id, ERR_REJECTED, false);
    const wl = dv.getUint32(off, true); off += 4;
    if (body.byteLength - off < wl) return sendErr(id, ERR_REJECTED, false);
    const w = body.subarray(off, off + wl); off += wl;
    if (wl === 0 || wl > MAX_WORD || dicts.length === 0) {
      statuses[i] = WORD_SKIPPED;
      continue;
    }
    let wb = null;
    try {
      wb = allocWrite(w);
      if (!wb) {
        statuses[i] = WORD_SKIPPED;
        continue;
      }
      let checkedAny = false;
      let accepted = false;
      for (const d of dicts) {
        const res = ex.check_word(d, wb.ptr, wb.len) | 0;
        if (res === 1) { accepted = true; break; }
        if (res === 0) { checkedAny = true; }
      }
      const st = accepted ? WORD_CORRECT : (checkedAny ? WORD_MISSPELLED : WORD_SKIPPED);
      statuses[i] = st;
      if (st === WORD_MISSPELLED && maxSuggest > 0 && inlineSuggests.length < MAX_INLINE_SUGGESTS) {
        const encoded = suggestAcrossBuf(dicts, wb, maxSuggest);
        if (inlineBytes + 8 + encoded.byteLength <= 48 * 1024) {
          inlineSuggests.push([i, encoded]);
          inlineBytes += 8 + encoded.byteLength;
        }
      }
    } finally {
      if (wb) freeBuf(wb);
    }
  }
  const total = 4 + wc + (inlineSuggests.length > 0 ? 4 + inlineBytes : 0);
  const out = new Uint8Array(total);
  const odv = new DataView(out.buffer);
  odv.setUint32(0, wc >>> 0, true);
  out.set(statuses, 4);
  if (inlineSuggests.length > 0) {
    let p = 4 + wc;
    odv.setUint32(p, inlineSuggests.length >>> 0, true); p += 4;
    for (const [idx, enc] of inlineSuggests) {
      odv.setUint32(p, idx >>> 0, true); p += 4;
      odv.setUint32(p, enc.byteLength >>> 0, true); p += 4;
      out.set(enc, p); p += enc.byteLength;
    }
  }
  sendOk(id, out);
}

function handleSuggest(id, body) {
  if (body.byteLength < 13) return sendErr(id, ERR_REJECTED, false);
  const dv = new DataView(body.buffer, body.byteOffset, body.byteLength);
  const dc = dv.getUint32(1, true);
  let off = 5;
  if (dc > 64 || body.byteLength - off < dc * 4 + 8) return sendErr(id, ERR_REJECTED, false);
  const dicts = [];
  for (let i = 0; i < dc; i++) {
    dicts.push(dv.getInt32(off, true));
    off += 4;
  }
  const maxPer = dv.getUint32(off, true); off += 4;
  const wl = dv.getUint32(off, true); off += 4;
  if (body.byteLength - off !== wl) return sendErr(id, ERR_REJECTED, false);
  if (wl === 0 || wl > MAX_WORD || maxPer === 0 || dicts.length === 0) {
    return sendOk(id, null);
  }
  const w = body.subarray(off, off + wl);
  let wb = null;
  let encoded = null;
  try {
    wb = allocWrite(w);
    if (!wb) return sendOk(id, null);
    encoded = suggestAcrossBuf(dicts, wb, maxPer);
  } finally {
    if (wb) freeBuf(wb);
  }
  sendOk(id, encoded);
}

function handleAddWord(id, body) {
  if (body.byteLength < 9) return sendErr(id, ERR_REJECTED, false);
  const dv = new DataView(body.buffer, body.byteOffset, body.byteLength);
  const dc = dv.getUint32(1, true);
  let off = 5;
  if (dc > 64 || body.byteLength - off < dc * 4 + 4) return sendErr(id, ERR_REJECTED, false);
  const dicts = [];
  for (let i = 0; i < dc; i++) {
    dicts.push(dv.getInt32(off, true));
    off += 4;
  }
  const wl = dv.getUint32(off, true); off += 4;
  if (body.byteLength - off !== wl || wl === 0 || wl > MAX_LEARNED) {
    return sendErr(id, ERR_REJECTED, false);
  }
  const w = body.subarray(off, off + wl);
  let wb = null;
  try {
    wb = allocWrite(w);
    if (!wb) return sendErr(id, ERR_REJECTED, false);
    for (const d of dicts) {
      ex.add_word(d, wb.ptr, wb.len);
    }
  } finally {
    if (wb) freeBuf(wb);
  }
  sendOk(id, null);
}

self.onmessage = async (ev) => {
  const msg = ev && ev.data;
  if (!msg || typeof msg !== 'object') return;
  if (msg.kind === 'init') {
    try {
      const instantiated = await WebAssembly.instantiate(msg.module, {});
      const instance = instantiated && instantiated.exports ? instantiated : instantiated.instance;
      const e = instance && instance.exports;
      if (
        !e ||
        !(e.memory instanceof WebAssembly.Memory) ||
        typeof e.alloc !== 'function' ||
        typeof e.dealloc !== 'function' ||
        typeof e.out_ptr !== 'function' ||
        typeof e.load_dict !== 'function' ||
        typeof e.free_dict !== 'function' ||
        typeof e.check_word !== 'function' ||
        typeof e.suggest !== 'function' ||
        typeof e.add_word !== 'function'
      ) {
        self.postMessage({ kind: 'init_err' });
        return;
      }
      ex = e;
      poisoned = false;
      self.postMessage({ kind: 'ready' });
    } catch (_) {
      ex = null;
      self.postMessage({ kind: 'init_err' });
    }
    return;
  }
  if (msg.kind === 'req') {
    if (!(msg.frame instanceof ArrayBuffer) || msg.frame.byteLength < 16) return;
    const raw = new Uint8Array(msg.frame);
    if (raw[0] !== 0x52 || raw[1] !== 0x57 || raw[2] !== 0x30 || raw[3] !== 0x31 || raw[4] !== 1 || raw[5] !== 1) return;
    const dv = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (dv.getUint16(6, true) !== 0) return;
    const id = dv.getUint32(8, true);
    const inLen = dv.getUint32(12, true);
    if (id === 0 || inLen !== raw.byteLength - 16 || inLen === 0) {
      if (id !== 0) sendErr(id, ERR_REJECTED, false);
      return;
    }
    if (!ex || poisoned) {
      sendErr(id, ERR_TRAPPED, true);
      return;
    }
    const body = raw.subarray(16);
    const op = body[0];
    try {
      if (op === OP_LOAD_DICT) handleLoadDict(id, body);
      else if (op === OP_FREE_DICT) handleFreeDict(id, body);
      else if (op === OP_CHECK_WORDS) handleCheckWords(id, body);
      else if (op === OP_SUGGEST) handleSuggest(id, body);
      else if (op === OP_ADD_WORD) handleAddWord(id, body);
      else sendErr(id, ERR_REJECTED, false);
    } catch (_) {
      ex = null;
      poisoned = true;
      sendErr(id, ERR_TRAPPED, true);
    }
  }
};
`;
}

function revokeWorkerUrl(handle) {
    if (!handle || handle.revoked || !handle.url) return;
    handle.revoked = true;
    try {
        if (typeof globalThis.URL?.revokeObjectURL === 'function') {
            globalThis.URL.revokeObjectURL(handle.url);
        }
    } catch {}
    handle.url = null;
}

export function spawnSpellWorker(module, onReady, onInitErr, onReply, onError) {
    if (!supportsSpellWorker() || !module) {
        try { if (typeof onInitErr === 'function') onInitErr(); } catch {}
        return null;
    }
    let url = null;
    try {
        const blob = new Blob([buildSpellWorkerScript()], { type: 'application/javascript' });
        url = URL.createObjectURL(blob);
    } catch {
        try { if (typeof onInitErr === 'function') onInitErr(); } catch {}
        return null;
    }

    let worker = null;
    try {
        worker = new Worker(url);
    } catch {
        try { URL.revokeObjectURL(url); } catch {}
        try { if (typeof onInitErr === 'function') onInitErr(); } catch {}
        return null;
    }

    const handle = { worker, url, revoked: false, terminated: false };

    worker.onmessage = (ev) => {
        if (handle.terminated) return;
        const msg = ev && ev.data;
        if (!msg || typeof msg !== 'object') return;
        if (msg.kind === 'ready') {
            revokeWorkerUrl(handle);
            if (typeof onReady === 'function') onReady();
            return;
        }
        if (msg.kind === 'init_err') {
            terminateSpellWorker(handle);
            if (typeof onInitErr === 'function') onInitErr();
            return;
        }
        if (msg.kind === 'res' && msg.frame instanceof ArrayBuffer) {
            if (typeof onReply === 'function') onReply(new Uint8Array(msg.frame), !!msg.fatal);
        }
    };

    worker.onerror = () => {
        if (handle.terminated) return;
        terminateSpellWorker(handle);
        if (typeof onError === 'function') onError();
    };

    worker.onmessageerror = () => {
        if (handle.terminated) return;
        terminateSpellWorker(handle);
        if (typeof onError === 'function') onError();
    };

    try {
        worker.postMessage({ kind: 'init', module });
    } catch {
        terminateSpellWorker(handle);
        try { if (typeof onInitErr === 'function') onInitErr(); } catch {}
        return null;
    }

    return handle;
}

// The client owns these complete RW01 frames. Transfer them in place to
// avoid copying a pair of large dictionary files a second time.
export function postSpellWorkerRequest(handle, frame) {
    if (!handle || handle.terminated || !handle.worker) return false;
    try {
        handle.worker.postMessage({ kind: 'req', frame: frame.buffer }, [frame.buffer]);
        return true;
    } catch {
        return false;
    }
}

export function terminateSpellWorker(handle) {
    if (!handle || handle.terminated) return;
    handle.terminated = true;
    if (handle.worker) {
        try { handle.worker.onmessage = null; } catch {}
        try { handle.worker.onerror = null; } catch {}
        try { handle.worker.onmessageerror = null; } catch {}
        try { handle.worker.terminate(); } catch {}
        handle.worker = null;
    }
    revokeWorkerUrl(handle);
}
