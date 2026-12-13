import { retireGPU } from './rune-webgpu-owned.mjs';
import { backdropSigmas, groupBlurPlan, roundUp, workTargetSize } from './rune-blur-kernel.mjs';

// Per-pass aligned records are immutable while a submission is in flight.
// Repeated geometry and sigma can reuse all the records without CPU upload.
function gaussianUniforms(frame, plan) {
    const { width, height, rw, rh, sx, sy, tx, ty, reduced } = plan;
    const { device } = frame;
    const alignment = device.limits.minUniformBufferOffsetAlignment;
    const stride = roundUp(520 * 4, alignment);
    const count = reduced ? 4 : 2;
    const buffer = device.createBuffer({ label: 'Rune Gaussian kernels', mappedAtCreation: true,
        usage: GPUBufferUsage.UNIFORM, size: stride * count });
    try {
        const mapped = buffer.getMappedRange();
        function write(pass, w, h, vertical, taps, mx, my) {
            const record = new Float32Array(mapped, pass * stride, 520);
            record.set([w, h, vertical, taps?.length / 4 || 0, mx, my]);
            if (taps) record.set(taps, 8);
        }
        if (reduced) {
            write(0, width, height, 0, null, sx, sy);
            write(3, rw, rh, 0, null, 1 / sx, 1 / sy);
        }
        write(reduced ? 1 : 0, rw, rh, 0, tx, 1, 1);
        write(reduced ? 2 : 1, rw, rh, 1, ty, 1, 1);
        buffer.unmap();
        return { buffer, stride };
    } catch (error) {
        retireGPU(buffer);
        throw error;
    }
}

export function blurGroup(frame, encoder, source, sigma, additive) {
    const { width, height } = source;
    const key = Math.min(sigma, 64) + '/' + width + '/' + height;
    const cache = frame.blurKernels;
    let entry = cache.get(key);
    if (!entry) {
        const plan = groupBlurPlan(width, height, sigma);
        if (!plan) return source;
        entry = { plan, ...gaussianUniforms(frame, plan) };
        // A busy animated frame can contain many unique radii. Resources
        // referenced by the current encoder are retired only after submit.
        if (cache.size >= 16) {
            const oldest = cache.keys().next().value;
            frame.retired.push(cache.get(oldest).buffer);
            cache.delete(oldest);
        }
        cache.set(key, entry);
    }
    entry.used = true;
    const { plan, buffer, stride } = entry;
    const { rw, rh, reduced } = plan;
    const work = slot => {
        const size = workTargetSize(frame[slot], rw, rh, width, height);
        frame[slot] = size;
        return frame.target(0, 0, size.width, size.height);
    };
    // Frame targets are distinct until inUse is cleared. The final pass
    // samples only scratch, so it can return the original layer in place.
    const primary = work('blurPrimary');
    const secondary = reduced ? work('blurSecondary') : null;
    if (!reduced) frame.blurSecondary = null;
    function pass(index, mode, input, output) {
        const extent = output === source ? [width, height] : [rw, rh];
        frame.pass(encoder, 'gaussian', output, [
            input.view, frame.driver.sampler, { buffer, offset: index * stride, size: 520 * 4 }
        ], { constants: { MODE: mode, ADDITIVE: index === 0 && additive }, extent });
    }
    if (reduced) {
        pass(0, 2, source, primary);
        pass(1, 0, primary, secondary);
        pass(2, 0, secondary, primary);
        pass(3, 3, primary, source);
        secondary.inUse = false;
    } else {
        pass(0, 0, source, primary);
        pass(1, 0, primary, source);
    }
    primary.inUse = false;
    return source;
}

export function drawBackdrop(frame, encoder, source, marker, filter, additive) {
    const { width, height } = source;
    const sigma = marker[16];
    const s = Math.max(backdropSigmas[0], Math.min(sigma, backdropSigmas.at(-1)));
    let n = 1;
    while (n < backdropSigmas.length - 1 && s > backdropSigmas[n]) n++;
    const a = backdropSigmas[n - 1], b = backdropSigmas[n];
    const share = (s*s - a*a) / (b*b - a*a);
    const reach = Math.min(sigma, b) * 3 + 2;
    const mx = marker[0] - source.x, my = marker[1] - source.y;
    const left = Math.max(0, mx - reach), top = Math.max(0, my - reach);
    const right = Math.min(width, mx + marker[2] + reach), bottom = Math.min(height, my + marker[3] + reach);
    if (right <= left || bottom <= top) return;
    const align = 2 << n;
    const x = Math.floor(left / align) * align, y = Math.floor(top / align) * align;
    const step = 1 << (backdropSigmas.length - 1);
    const pw = roundUp(Math.ceil((right - x) / 2), step), ph = roundUp(Math.ceil((bottom - y) / 2), step);
    const ew = pw * 2, eh = ph * 2;
    const region = [(left - x) / ew, (top - y) / eh, (right - x) / ew, (bottom - y) / eh];
    const levels = [];
    let input = source;
    function pass(output, entry, fine, weight, bounds, map) {
        const params = new Float32Array([weight, 0, 0, 0, ...bounds, ...map, 0, 0, 0, 0]);
        frame.pass(encoder, 'backdrop', output,
            [input.view, fine.view, frame.driver.sampler, frame.uniform(params)], { entry });
        input = output;
    }
    for (let i = 0; i <= n; ++i) {
        const level = frame.target(0, 0, pw >> i, ph >> i);
        pass(level, 'fs_down', input, 0,
            i ? region : [left / width, top / height, right / width, bottom / height],
            i ? [1, 1, 0, 0] : [ew / width, eh / height, x / width, y / height]);
        levels.push(level);
    }
    for (let i = n - 1; i >= 0; --i) {
        const output = frame.target(0, 0, pw >> i, ph >> i);
        const previous = input;
        pass(output, 'fs_up', levels[i], i === n - 1 ? share : 1, region, [1, 1, 0, 0]);
        previous.inUse = levels[i].inUse = false;
    }
    frame.composite(encoder, source, { ...input, x: source.x + x, y: source.y + y, width: ew, height: eh }, marker, additive, filter);
    input.inUse = false;
}
