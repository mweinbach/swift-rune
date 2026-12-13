import { retireGPU, registerGuardedEncoder } from './rune-webgpu-owned.mjs';
// Windfoil and Slug use a shared append-only RGBA32UI store. The same 1024
// texels per row and exact bit patterns are consumed on native and web.
const width = 1024, maxRows = 2048;

export function decodeOutlineUpload(packet, offset, limit) {
    if (limit - offset < 32) throw Error('Truncated Rune outline descriptor');
    const id = [];
    for (let n = 0; n < 6; n++) id.push(packet.getUint32(offset + n * 4, true));
    const first = packet.getUint32(offset + 24, true), used = packet.getUint32(offset + 28, true);
    offset += 32;
    if (!used || used > width * maxRows || first > used || (used - first) * 16 > limit - offset) {
        throw Error('Invalid Rune outline upload');
    }
    const words = new Uint32Array(packet.buffer, packet.byteOffset + offset, (used - first) * 4);
    return { key: id.join('/'), first, used, words };
}

// Split unaligned uploads into a first partial row, complete rows, and a last
// partial row. No padding and no CPU mirror of the GPU's completed prefix.
export function syncOutlineStore(renderer, change, backend) {
    if (!change) return;
    const { key, used, first, words } = change;
    const previous = renderer.outlineStore;
    if (first && (previous?.key !== key || previous.used < first)) {
        throw Error('Rune outline prefix is no longer resident');
    }
    if (previous?.key === key && previous.used >= used) return;

    const rows = Math.max(4, 2 ** Math.ceil(Math.log2(Math.ceil(used / width))));
    const grows = !previous || previous.rows < rows;
    const next = grows ? backend.allocate(width, rows)
        : { texture: previous.texture, view: previous.view, rows: previous.rows };
    try {
        if (grows && first) backend.preserve(previous, next, width, Math.ceil(first / width));
        let at = first;
        while (at < used) {
            const x = at % width;
            const w = Math.min(width - x, used - at);
            const h = w === width ? Math.floor((used - at) / width) : 1;
            const start = (at - first) * 4;
            backend.write(next, x, Math.floor(at / width), w, h, words.subarray(start, start + w * h * 4));
            at += w * h;
        }
    } catch (error) {
        if (grows) backend.free(next);
        else { previous.used = 0; previous.key = null; }
        throw error;
    }
    if (grows && previous) backend.free(previous);
    next.key = key;
    next.used = used;
    renderer.outlineStore = next;
}

export function glOutlineBackend(gl) {
    const bind = store => gl.bindTexture(gl.TEXTURE_2D, store.texture);
    return {
        allocate(w, rows) {
            const store = { texture: gl.createTexture(), rows };
            if (!store.texture) throw Error('Cannot allocate Rune outline texture');
            bind(store);
            gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA32UI, w, rows);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
            return store;
        },
        preserve(old, next, w, rows) {
            const fb = gl.createFramebuffer();
            if (!fb) throw Error('Cannot allocate Rune outline framebuffer');
            const previous = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
            try {
                gl.bindFramebuffer(gl.READ_FRAMEBUFFER, fb);
                gl.framebufferTexture2D(gl.READ_FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, old.texture, 0);
                if (gl.checkFramebufferStatus(gl.READ_FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
                    throw Error('Cannot copy Rune outline texture');
                }
                bind(next);
                gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 0, 0, w, rows);
            } finally {
                gl.bindFramebuffer(gl.READ_FRAMEBUFFER, previous);
                gl.deleteFramebuffer(fb);
            }
        },
        write(store, x, y, w, h, words) {
            bind(store);
            gl.texSubImage2D(gl.TEXTURE_2D, 0, x, y, w, h, gl.RGBA_INTEGER, gl.UNSIGNED_INT, words);
        },
        free(store) { gl.deleteTexture(store.texture); }
    };
}

export function gpuOutlineBackend(device) {
    return {
        allocate(w, rows) {
            const texture = device.createTexture({ label: 'Rune outline store', format: 'rgba32uint', size: [w, rows],
                usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST | GPUTextureUsage.COPY_SRC });
            return { texture, view: texture.createView(), rows };
        },
        preserve(old, next, w, rows) {
            const copy = device.createCommandEncoder({ label: 'Rune grow outline store' });
            const finish = registerGuardedEncoder(copy);
            try {
                copy.copyTextureToTexture({ texture: old.texture }, { texture: next.texture }, [w, rows]);
                device.queue.submit([copy.finish()]);
            } finally { finish(); }
        },
        write(store, x, y, w, h, words) {
            device.queue.writeTexture({texture: store.texture, origin: [x, y]}, words, {bytesPerRow: w * 16}, [w, h]);
        },
        free(store) { retireGPU(store.texture); }
    };
}
