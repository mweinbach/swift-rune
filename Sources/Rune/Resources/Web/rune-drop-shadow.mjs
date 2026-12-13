import { gaussianTaps } from './rune-blur-kernel.mjs';
import { layerBlendMode } from './rune-webgl-layers.mjs';

// Capture may be snapped outward by a pixel. Preserve the original content
// origin for mask lookup unless the viewport actually cropped that content.
function contentRect(source, values) {
    const { x, y, width, height } = source;
    const l = values[11], t = values[19], r = values[27], b = values[35];
    if (values[7] === 1 && r > l && b > t && l >= x - .5 && t >= y - .5 &&
        r <= x + width + .5 && b <= y + height + .5)
        return [l, t, Math.ceil(r - l), Math.ceil(b - t), false];
    return [x, y, width, height, true];
}

// The sender has no version receipt for mutable atlas texels, arbitrary
// shaders or native surfaces. Always sample them afresh. Stable geometry is
// compared relative to its caster, including when the caster is translated.
function signature(group, scene, content, srgb) {
    const { instances, surfaces, end } = scene;
    const first = group.index + 1;
    if (group.pending || group.shader || end <= first || end - first > 4096 ||
        surfaces.some(s => s.before >= first && s.before <= end)) return null;
    const words = new Uint32Array(instances.buffer, instances.byteOffset + first * 128, (end - first) * 32).slice();
    const values = new Float32Array(words.buffer);
    for (let i = 0; i < values.length; i += 32) {
        const kind = values[i + 17];
        if (kind === 9) continue;
        if (kind === 8) {
            if (values[i + 19] !== 0 || values[i + 13] !== 0 || values[i + 7] !== 0) return null;
        } else if (kind !== 0 && kind !== 1 && kind !== 3) return null;
        for (const k of [0, 1, 24, 25, 26, 27]) {
            const x = values[i+k];
            if (k < 2 || Math.abs(x) < 1e6) values[i+k] = Math.round((x - content[k & 1]) * 64);
        }
    }
    return { words, options: [content[2], content[3], content[4], srgb, group.additive, ...(scene.fadeStops ?? [0, 0])] };
}

export class ShadowMasks {
    constructor() {
        this.items = new Map();
        this.bytes = this.epoch = this.hits = this.misses = this.passes = 0;
    }

    begin() { ++this.epoch; }

    end(release, all = false) {
        for (const [key, item] of this.items) {
            if (!all && this.epoch - item.epoch <= 8 && this.bytes <= 3 * 1024 * 1024 && this.items.size <= 128) continue;
            this.items.delete(key);
            this.bytes -= item.bytes;
            release(item.target);
        }
    }

    resolve(cache, key, current, draw) {
        if (!current) { ++this.misses; return draw(); }
        const item = this.items.get(key);
        if (item) {
            this.items.delete(key);
            if (item.words.length === current.words.length && item.options.length === current.options.length &&
                item.options.every((v, i) => v === current.options[i]) &&
                item.words.every((v, i) => v === current.words[i])) {
                ++this.hits;
                this.items.set(key, item);
                item.epoch = this.epoch;
                return item.target;
            }
            this.bytes -= item.bytes;
            cache.release(item.target);
        }
        ++this.misses;
        const raw = draw();
        const bytes = raw.width * raw.height + current.words.byteLength;
        if (bytes > 3 * 1024 * 1024) return raw;
        const target = cache.capture(raw, raw.x, raw.y, raw.width, raw.height);
        this.items.set(key, { ...current, epoch: this.epoch, bytes, target });
        this.bytes += bytes;
        return target;
    }
}

export function shadowPasses(source, rect, sigma, additive, maxSize) {
    const [x, y, width, height] = rect;
    const pad = Math.ceil(Math.fround(3 * sigma)), reduction = Math.min(8, Math.max(1, sigma / 3));
    const w = width + 2 * pad, h = height + 2 * pad;
    const rw = Math.min(maxSize, Math.ceil(w / reduction)), rh = Math.min(maxSize, Math.ceil(h / reduction));
    const sx = w / rw, sy = h / rh, direct = w === rw && h === rh;
    const map = [pad, 1/sx, 1/sy, 0];
    const passes = [];
    const pass = (mode, scale) => {
        const taps = mode === 2 ? null : gaussianTaps(sigma, scale);
        const values = new Float32Array(524);
        values.set([rw, rh, mode, (taps?.length ?? 0) / 4,
            mode === 2 ? sx : 1, mode === 2 ? sy : 1, pad, Number(additive),
            x - source.x, y - source.y, source.width, source.height]);
        if (taps) values.set(taps, 12);
        passes.push(values);
    };
    if (!direct) pass(2, 1);
    pass(direct ? 3 : 0, sx);
    pass(1, sy);
    return { map, passes, width: rw, height: rh };
}

// Within a batch, equal sigmas share one blur slot. More than four unique
// sigmas require another source-over pass, preserving authored painter order.
export function shadowBatches(entries) {
    const batches = [];
    let batch;
    for (const entry of entries) {
        if (!batch || entry.sigma > 0 && batch.slots.size === 4 && !batch.slots.has(entry.sigma)) {
            batch = { slots: new Map(), entries: [] };
            batches.push(batch);
        }
        if (entry.sigma > 0 && !batch.slots.has(entry.sigma)) batch.slots.set(entry.sigma, batch.slots.size);
        batch.entries.push(entry);
    }
    return batches;
}

function accumulationRect(source, parent, reach) {
    const x = Math.max(parent.x, Math.floor(source.x - reach[0]));
    const y = Math.max(parent.y, Math.floor(source.y - reach[1]));
    const right = Math.min(parent.x + parent.width, Math.ceil(source.x + source.width + reach[2]));
    const bottom = Math.min(parent.y + parent.height, Math.ceil(source.y + source.height + reach[3]));
    return right > x && bottom > y ? [x, y, right-x, bottom-y] : null;
}

function renderShadow(frame, source, parent, group, scene, adapter) {
    const filter = group.filter;
    const content = contentRect(source, filter.values);
    const current = signature(group, scene, content, frame.driver.srgbBlend);
    const plan = shadowBatches(filter.entries);
    const masks = new Map();
    for (const { sigma } of filter.entries) {
        if (sigma === 0 || masks.has(sigma)) continue;
        const geometry = shadowPasses(source, content, sigma, group.additive, adapter.max);
        const texture = frame.cache.shadows.resolve(frame.cache, group.index + '/' + sigma, current, () => {
            let input = source;
            for (const values of geometry.passes) {
                const target = adapter.blur(input, geometry, values);
                ++frame.cache.shadows.passes;
                if (input !== source) input.inUse = false;
                input = target;
            }
            return input;
        });
        masks.set(sigma, { texture, map: geometry.map });
    }
    const reach = filter.values.subarray(0, 4);
    let accum;
    if (plan.length > 1) {
        const rect = accumulationRect(source, parent.target, reach);
        if (rect) accum = adapter.accumulate(rect);
    }
    if (plan.length === 1 || accum) for (const batch of plan) {
        const params = new Float32Array(168);
        params.set(reach);
        params.set([content[0], content[1], batch.entries.length, accum ? 1 : 0], 4);
        const textures = [];
        for (const [sigma, slot] of batch.slots) {
            const { texture, map } = masks.get(sigma);
            textures.push(texture);
            params.set(map, 8 + 4 * slot);
            params.set([texture.width, texture.height], 24 + 4 * slot);
        }
        for (const [index, entry] of batch.entries.entries()) {
            params.set([entry.x, entry.y, batch.slots.get(entry.sigma) ?? -1, 0], 40 + index * 4);
            params.set(entry.color, 104 + index * 4);
        }
        adapter.composite(accum ?? parent.target, params, textures, !!accum);
    }
    if (accum) {
        const params = new Float32Array(168);
        params.set(reach);
        params[7] = 2;
        params.set([accum.x, accum.y], 8);
        params.set([accum.width, accum.height], 24);
        adapter.composite(parent.target, params, [accum], false);
        accum.inUse = false;
    }
    for (const { texture } of masks.values()) texture.inUse = false;
}

export function glDropShadow(frame, source, parent, group, scene) {
    const driver = frame.driver, gl = driver.gl, u = driver.layer.uniforms;
    renderShadow(frame, source, parent, group, scene, {
        max: driver.maxSize,
        blur(input, geometry, values) {
            const output = driver.target(0, 0, geometry.width, geometry.height, gl.R8);
            gl.uniform4fv(u['uFilter[0]'], values, 0, 12);
            if (values[3]) gl.uniform4fv(u['uShadowKernel[0]'], values, 12, values[3] * 4);
            driver.fullscreen(9, output, input);
            return output;
        },
        accumulate(rect) {
            const target = driver.target(...rect);
            gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
            gl.clearColor(0, 0, 0, 0);
            gl.clear(gl.COLOR_BUFFER_BIT);
            return target;
        },
        composite(target, p, textures, accumulating) {
            const final = p[7] === 2;
            gl.uniform4f(u.uShadowMeta, source.width, source.height, p[6], Number(final));
            const data = final ? [p[8], p[9], p[24], p[25], 0, 0, 0, 0]
                : [0, 0, 0, 0, p[4] - source.x, p[5] - source.y, 0, 0];
            gl.uniform4fv(u['uFilter[0]'], data);
            if (!final) {
                gl.uniform4fv(u['uShadowMap[0]'], p, 8, 16);
                gl.uniform4fv(u['uShadowGeo[0]'], p, 40, 64);
                gl.uniform4fv(u['uShadowColor[0]'], p, 104, 64);
            }
            const count = final ? 0 : textures.length;
            try {
                for (let i = 0; i < count; ++i) {
                    gl.uniform1i(u['uShadow'+i], i+2);
                    gl.activeTexture(gl.TEXTURE0 + i + 2);
                    gl.bindTexture(gl.TEXTURE_2D, textures[i].texture);
                }
                driver.fullscreen(accumulating ? 10 : 1, target, source, final ? textures[0] : source,
                    accumulating ? 0 : layerBlendMode(group.marker, parent.additive));
            } finally {
                for (let i = 0; i < count; ++i) {
                    gl.activeTexture(gl.TEXTURE0 + i + 2);
                    gl.bindTexture(gl.TEXTURE_2D, null);
                    gl.uniform1i(u['uShadow'+i], 0);
                }
                gl.activeTexture(gl.TEXTURE1);
            }
        }
    });
}

export function gpuDropShadow(frame, encoder, source, parent, group, scene) {
    const sample = frame.driver.sampler;
    renderShadow(frame, source, parent, group, scene, {
        max: frame.device.limits.maxTextureDimension2D,
        blur(input, geometry, values) {
            const target = frame.target(0, 0, geometry.width, geometry.height, 'r8unorm');
            frame.pass(encoder, 'shadow-alpha', target, [input.view, sample, frame.uniform(values)]);
            return target;
        },
        accumulate(rect) {
            const target = frame.target(...rect);
            encoder.beginRenderPass({ colorAttachments: [{ view: target.view, loadOp: 'clear', storeOp: 'store',
                clearValue: [0, 0, 0, 0] }] }).end();
            return target;
        },
        composite(target, params, textures, accumulating) {
            const header = new Float32Array(44);
            new Uint8Array(header.buffer).set(new Uint8Array(group.marker.buffer, group.marker.byteOffset, 128));
            header.set([target.x, target.y, target.width, target.height], 32);
            header.set([source.x, source.y, source.width, source.height], 36);
            if (scene.fadeStops) header.set(scene.fadeStops, 40);
            const views = Array.from({length: 4}, (_, i) => (textures[i] ?? source).view);
            const mode = accumulating ? 0 : layerBlendMode(group.marker, parent.additive);
            frame.pass(encoder, 'shadow', target, [frame.uniform(header), source.view, sample, ...views, frame.uniform(params)],
                       { blend: mode < 2 ? !!mode : mode });
        }
    });
}
