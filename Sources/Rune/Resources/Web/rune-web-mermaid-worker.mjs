// Adapted from rune-mermaid/src/web.js at f2e1580ed. MIT, copyright (c) 2026 Anomaly.
// See rune-spellbook-LICENSE.txt.
// Dedicated off-thread Web Worker host for zero-import `mermaid.wasm` using the `RW01`
// transferable `ArrayBuffer` framing protocol (matching `crates/rune-spell/src/web.js` and
// `crates/rune/src/platform/web/wasm_worker.js`).

export const MERMAID_MAX_INPUT_BYTES = 256 * 1024;
export const MERMAID_MAX_OUTPUT_BYTES = 2 * 1024 * 1024;
export const MERMAID_REQUEST_DEADLINE_MS = 500;

export const WORKER_ERR_REJECTED = 1;
export const WORKER_ERR_TRAPPED = 2;

export function buildMermaidWorkerScript() {
    return `
const MAX_IN = ${MERMAID_MAX_INPUT_BYTES};
const MAX_OUT = ${MERMAID_MAX_OUTPUT_BYTES};
const ERR_REJECTED = ${WORKER_ERR_REJECTED};
const ERR_TRAPPED = ${WORKER_ERR_TRAPPED};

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
        typeof e.handle_request !== 'function'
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
    if (
      raw[0] !== 0x52 ||
      raw[1] !== 0x57 ||
      raw[2] !== 0x30 ||
      raw[3] !== 0x31 ||
      raw[4] !== 1 ||
      raw[5] !== 1
    ) {
      return;
    }
    const dv = new DataView(raw.buffer, raw.byteOffset, raw.byteLength);
    if (dv.getUint16(6, true) !== 0) return;
    const id = dv.getUint32(8, true);
    const inLen = dv.getUint32(12, true);
    if (id === 0 || inLen !== raw.byteLength - 16 || inLen === 0 || inLen > MAX_IN) {
      if (id !== 0) sendErr(id, ERR_REJECTED, false);
      return;
    }
    if (!ex || poisoned) {
      sendErr(id, ERR_TRAPPED, true);
      return;
    }
    const body = raw.subarray(16);
    let inBuf = null;
    try {
      inBuf = allocWrite(body);
      if (!inBuf) {
        sendErr(id, ERR_REJECTED, false);
        return;
      }
      const outLen = ex.handle_request(inBuf.ptr, inBuf.len) >>> 0;
      if (outLen === 0 || outLen > MAX_OUT) {
        sendErr(id, ERR_REJECTED, false);
        return;
      }
      const op = ex.out_ptr() >>> 0;
      const mem = new Uint8Array(ex.memory.buffer);
      if (op === 0 || op + outLen > mem.byteLength) {
        sendErr(id, ERR_REJECTED, false);
        return;
      }
      const copy = mem.subarray(op, op + outLen).slice();
      sendOk(id, copy);
    } catch (_) {
      ex = null;
      poisoned = true;
      sendErr(id, ERR_TRAPPED, true);
    } finally {
      if (inBuf && ex && !poisoned) {
        try {
          freeBuf(inBuf);
        } catch (_) {
          ex = null;
          poisoned = true;
        }
      }
    }
  }
};
`;
}
