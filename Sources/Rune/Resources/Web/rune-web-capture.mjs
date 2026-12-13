import { retireGPU, registerGuardedEncoder } from './rune-webgpu-owned.mjs';
// Region reads are issued in the same task as the corresponding draw. WebGPU's
// mapping completes asynchronously, after that particular canvas image has been copied.
const packedLength = (width, height) => {
    const n = 4 * width * height;
    if (!Number.isSafeInteger(n) || width < 1 || height < 1 || n > 0x7fffffff)
        throw new RangeError('Rune capture buffer size overflow');
    return n;
};

function glRead(gl, x, y, width, height) {
    const data = new Uint8Array(packedLength(width, height));
    if (gl.isContextLost()) throw Error('WebGL context lost');
    if (x + width > gl.drawingBufferWidth || y + height > gl.drawingBufferHeight)
        throw Error('Capture extends past the WebGL surface');
    const previous = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
    const pack = gl.getParameter(gl.PIXEL_PACK_BUFFER_BINDING);
    const layout = [gl.PACK_ALIGNMENT, gl.PACK_ROW_LENGTH, gl.PACK_SKIP_PIXELS, gl.PACK_SKIP_ROWS];
    const values = layout.map(key => gl.getParameter(key));
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    const readBuffer = gl.getParameter(gl.READ_BUFFER);
    try {
        if (pack) gl.bindBuffer(gl.PIXEL_PACK_BUFFER, null);
        gl.readBuffer(gl.BACK);
        layout.forEach((key, index) => gl.pixelStorei(key, index ? 0 : 4));
        gl.readPixels(x, gl.drawingBufferHeight - y - height, width, height, gl.RGBA, gl.UNSIGNED_BYTE, data);
        if (gl.isContextLost()) throw Error('WebGL context lost during readback');
    } finally {
        layout.forEach((key, index) => gl.pixelStorei(key, values[index]));
        if (pack) gl.bindBuffer(gl.PIXEL_PACK_BUFFER, pack);
        gl.readBuffer(readBuffer);
        gl.bindFramebuffer(gl.READ_FRAMEBUFFER, previous);
    }
    const stride = width * 4, scratch = new Uint8Array(stride);
    for (let low = 0, high = data.length - stride; low < high; low += stride, high -= stride) {
        scratch.set(data.subarray(low, low + stride));
        data.copyWithin(low, high, high + stride);
        data.set(scratch, high);
    }
    return {data, format: 0};
}

export async function readRuneCanvas(renderer, x, y, width, height) {
    if (renderer.gl) return glRead(renderer.gl, x, y, width, height);
    const { device, context } = renderer;
    const length = packedLength(width, height);
    const texture = context.getCurrentTexture();
    if (x + width > texture.width || y + height > texture.height)
        throw Error('Capture extends past the WebGPU surface');
    const format = texture.format ?? renderer.format;
    if (format !== 'bgra8unorm' && format !== 'rgba8unorm') throw Error('Unsupported canvas format');
    const stride = Math.ceil(width * 4 / 256) * 256;
    const size = height * stride;
    if (size > device.limits.maxBufferSize) throw Error('Capture exceeds the device buffer limit');
    const buffer = device.createBuffer({size, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ});
    try {
        const encoder = device.createCommandEncoder({label: 'Rune capture'});
        const finishRecording = registerGuardedEncoder(encoder);
        try {
            encoder.copyTextureToBuffer({texture, origin: [x, y]}, {buffer, bytesPerRow: stride}, [width, height]);
            device.queue.submit([encoder.finish()]);
        } finally {
            finishRecording();
        }
        await buffer.mapAsync(GPUMapMode.READ);
        const bytes = new Uint8Array(buffer.getMappedRange());
        const data = new Uint8Array(length);
        if (stride === width * 4) data.set(bytes);
        else for (let i = 0; i < height; ++i) {
            data.set(bytes.subarray(i * stride, i * stride + width * 4), i * width * 4);
        }
        buffer.unmap();
        return {data, format: format.startsWith('bgra') ? 1 : 0};
    } finally { retireGPU(buffer); }
}

// Each isolated subtree uses a full packet. A separate renderer keeps its atlas,
// shaders and residency ownership independent of the next visible frame.
export function mountRuneCaptures(wasm, canvas, wake, {page, glSources, surfaceTiming} = {}) {
    if (!wasm.rune_web_enable_captures || !wasm.rune_web_capture_requests ||
        !wasm.rune_web_capture_packet || !wasm.rune_web_capture_result) return null;
    wasm.rune_web_enable_captures();
    let generation = 0, closed = false, scratch, owner, serial = Promise.resolve();
    const pending = new Map();

    function release() {
        generation++;
        scratch?.dispose();
        scratch = null;
        owner = null;
        serial = Promise.resolve();
    }

    async function subtree(renderer, packet, width, height, epoch) {
        if (closed || epoch !== generation) throw Error('Capture was cancelled');
        if (!scratch) {
            const target = canvas.ownerDocument.createElement('canvas');
            target.width = width;
            target.height = height;
            const options = { transparent: true, page, surfaceTiming: surfaceTiming?.mediaElement &&
                { mediaElement: surfaceTiming.mediaElement } };
            const driver = renderer.gl
                ? await renderer.constructor.create(target, glSources(), options)
                : await renderer.constructor.create(target, options);
            if (closed || epoch !== generation) {
                driver?.dispose();
                throw Error('Capture was cancelled');
            }
            scratch = driver;
        }
        const driver = scratch;
        driver.draw(packet, 0, packet.byteLength);
        const shaders = driver.frameRenderer?.shaders;
        if (shaders?.pending?.size) {
            await shaders.wait();
            if (closed || epoch !== generation) throw Error('Capture was cancelled');
            driver.draw(packet, 0, packet.byteLength);
        }
        return readRuneCanvas(driver, 0, 0, width, height);
    }

    function finish(token, result, failure) {
        if (closed || !pending.delete(token)) return;
        const {data, format} = result ?? {};
        let size = 0;
        if (data) {
            const address = wasm.rune_web_buffer(data.length);
            if (address) {
                new Uint8Array(wasm.memory.buffer, address, data.length).set(data);
                size = data.length;
            }
        }
        if (wasm.rune_web_capture_result(token, size > 0 ? format : failure, size)) wake();
    }

    function lost() {
        release();
        for (const token of pending.keys()) finish(token, null, -2);
    }

    return {
        draw(renderer) {
            if (closed) return;
            if (owner && renderer !== owner) lost();
            const limit = renderer.device?.limits?.maxTextureDimension2D ?? 16384;
            const count = wasm.rune_web_capture_requests(canvas.width, canvas.height, limit);
            if (count < 1) return;
            owner = renderer;
            // Another bridge call may grow wasm memory or reuse this same transfer buffer.
            const words = new Uint32Array(wasm.memory.buffer, wasm.rune_web_buffer(0), count * 6).slice();
            const epoch = generation;
            for (let i = 0; i < words.length; i += 6) {
                const [token, x, y, width, height, packetLength] = words.subarray(i, i + 6);
                pending.set(token, epoch);
                try {
                    let task;
                    if (packetLength) {
                        if (wasm.rune_web_capture_packet(token) !== packetLength) throw Error('Missing subtree scene');
                        const packet = new Uint8Array(wasm.memory.buffer, wasm.rune_web_buffer(0), packetLength).slice().buffer;
                        task = serial.then(() => subtree(renderer, packet, width, height, epoch));
                        serial = task.then(() => {}, () => {});
                    } else {
                        task = readRuneCanvas(renderer, x, y, width, height);
                    }
                    task.then(result => {
                        if (epoch === generation) finish(token, result, -1);
                    }, () => {
                        if (epoch === generation) finish(token, null, renderer.lostReason || renderer.gl?.isContextLost() ? -2 : -1);
                    });
                } catch { finish(token, null, -1); }
            }
        },
        lost,
        dispose() {
            closed = true;
            pending.clear();
            release();
        }
    };
}
