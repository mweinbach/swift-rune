// The CPU canvas stays visible through the first hardware submission. A
// device that never signals its fence must leave that canvas interactive.
export const finishLimitMs = 5000;

export class HandoverTimeout extends Error {
    constructor() { super('GPU hand-over frame timed out'); }
}

export function finishGPUFrame(renderer, signal, limit = finishLimitMs) {
    const {device, gl} = renderer;
    return new Promise((resolve, reject) => {
        let timer, frame, fence, settled = false;
        function settle(error) {
            if (settled) return;
            settled = true;
            clearTimeout(timer);
            if (frame != null) cancelAnimationFrame(frame);
            signal.removeEventListener('abort', stop);
            if (fence) gl.deleteSync(fence);
            if (error) reject(error);
            else resolve();
        }
        function stop() { settle(); }
        function check(last = false) {
            if (settled) return;
            try {
                if (gl.isContextLost()) return stop();
                const state = gl.clientWaitSync(fence, 0, 0);
                if (state === gl.WAIT_FAILED) return settle(Error('Rune WebGL frame fence failed'));
                if (state !== gl.TIMEOUT_EXPIRED) return stop();
                if (last) return settle(new HandoverTimeout());
                frame = requestAnimationFrame(() => check());
            } catch (error) { settle(error); }
        }
        if (signal.aborted) return stop();
        signal.addEventListener('abort', stop, {once:true});
        timer = setTimeout(() => device ? settle(new HandoverTimeout()) : check(true), limit);
        try {
            if (device) {
                device.queue.onSubmittedWorkDone().then(stop, settle);
            } else {
                fence = gl.fenceSync(gl.SYNC_GPU_COMMANDS_COMPLETE, 0);
                if (!fence) return settle(Error('Rune could not fence its first WebGL frame'));
                gl.flush();
                check();
            }
        } catch (error) { settle(error); }
    });
}

// Same 15 fields as platform/web/readback.rs. The browser's ImageData is
// RGBA, web APIs can return RGBA, BGRA, padded rows or bottom-up row order.
export function countDrift(cpu, gpu, width, height, row, bgra, inverted) {
    let differing = 0, peak = 0;
    const bounds = [0xffffffff, 0xffffffff, 0, 0];
    let worst = Array(8).fill(0);
    for (let y = 0; y < height; ++y) {
        let p = y * width * 4;
        let q = (inverted ? height - y - 1 : y) * row;
        for (let x = 0; x < width; ++x, p += 4, q += 4) {
            const r = gpu[q + (bgra ? 2 : 0)], g = gpu[q + 1], b = gpu[q + (bgra ? 0 : 2)];
            const delta = Math.max(Math.abs(cpu[p] - r), Math.abs(cpu[p + 1] - g), Math.abs(cpu[p + 2] - b));
            if (delta > 1) {
                bounds[0] = Math.min(bounds[0], x);
                bounds[1] = Math.min(bounds[1], y);
                bounds[2] = Math.max(bounds[2], x + 1);
                bounds[3] = Math.max(bounds[3], y + 1);
            }
            if (delta > peak) {
                peak = delta;
                worst = [x, y, cpu[p], cpu[p + 1], cpu[p + 2], r, g, b];
            }
            if (delta) ++differing;
        }
    }
    return [differing, width * height, peak, ...bounds, ...worst];
}

// Acquire the source texture in the same turn as draw(), before presentation
// invalidates it. No readback or copy is performed without the explicit hook.
export async function readHandoverDrift(renderer, context, width, height) {
    const list = globalThis.__runeDrift;
    if (!Array.isArray(list) || !context || width < 1 || height < 1 ||
        context.canvas.width !== width || context.canvas.height !== height) return;
    const cpu = context.getImageData(0, 0, width, height).data;
    if (renderer.gl) {
        const gl = renderer.gl;
        const current = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
        const gpu = new Uint8Array(width * height * 4);
        gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
        try { gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, gpu); }
        finally { gl.bindFramebuffer(gl.READ_FRAMEBUFFER, current); }
        list.push(countDrift(cpu, gpu, width, height, width * 4, false, true));
        return;
    }
    const device = renderer.device;
    const texture = renderer.context.getCurrentTexture();
    if (texture.width !== width || texture.height !== height) return;
    const stride = Math.ceil(width * 4 / 256) * 256;
    const size = height * stride;
    if (size > device.limits.maxBufferSize) return;
    const buffer = device.createBuffer({size, usage:GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ});
    try {
        const encoder = device.createCommandEncoder();
        encoder.copyTextureToBuffer({texture}, {buffer, bytesPerRow: stride}, [width,height]);
        device.queue.submit([encoder.finish()]);
        await buffer.mapAsync(GPUMapMode.READ);
        const bytes = new Uint8Array(buffer.getMappedRange());
        list.push(countDrift(cpu, bytes, width, height, stride, renderer.format.startsWith('bgra'), false));
        buffer.unmap();
    } finally { buffer.destroy(); }
}
