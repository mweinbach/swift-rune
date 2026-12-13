import { layerBudgetPixels, maxCacheDimension, maxRetainedTargets } from './rune-webgl-layers.mjs';
import { ShadowMasks } from './rune-drop-shadow.mjs';

function keyLanes(lanes, start) {
    let value = 0n;
    for (let i = 3; i >= 0; --i) {
        const lane = Math.min(65535, Math.max(0, Math.round(lanes[start + i])));
        value = (value << 16n) | BigInt(lane);
    }
    return value;
}

// WebCanvasTrim in WebFramePacing.swift. Only trim between submissions.
// The active and post-close limits are 1 MiB at 4 bytes per pixel and
// 2 MiB at 8. Unknown hardware uses the standard four-target allowance.
export const LayerTrim = Object.freeze({ cold: 1, active: 2, idle: 3, all: 4 });
export function trimLayerTargets(targets, mode, driver, release) {
    const integrated = /\b(?:UHD Graphics|Iris|Apple M\d+|Adreno|Mali|PowerVR)\b/i.test(driver.info?.renderer);
    const limit = mode === LayerTrim.cold && integrated ? 2 : 4;
    let remaining = mode >= LayerTrim.idle ? 0 : 512 * 512;
    let kept = 0;
    return targets.filter(target => {
        // WebGL may hold the previous cycle paint in this pool for scissored draws.
        if (driver.cycleRoot === target) return true;
        const pixels = target.width * target.height;
        if (kept < limit && pixels <= remaining) {
            remaining -= pixels;
            ++kept;
            return true;
        }
        release(target);
        return false;
    });
}

function cacheRect(marker) {
    const x = Math.floor(marker[0]), y = Math.floor(marker[1]);
    return [x, y, Math.ceil(marker[0] + marker[2]) - x, Math.ceil(marker[1] + marker[3]) - y];
}

// Map iteration is least- to most-recently used. A texture referenced anywhere in
// this frame must survive admissions: the reactor may already have omitted its draws.
export class LayerCache {
    constructor(bytesPerPixel, capture, release) {
        this.bytesPerPixel = bytesPerPixel;
        this.capture = capture;
        this.release = release;
        this.entries = new Map();
        this.pinned = new Set();
        this.shadows = new ShadowMasks();
        this.strips = new Map();
        this.stripBytes = this.stripHits = this.stripPasses = 0;
        this.budget = layerBudgetPixels * bytesPerPixel;
        this.bytes = 0;
        this.hits = 0;
        this.dirty = true;
    }

    begin(instances) {
        this.pinned.clear();
        if (!this.entries.size) return;
        for (let i = 0; i < instances.length; i += 32) {
            if (instances[i + 17] !== 8 || instances[i + 19] < 0.5 || instances[i + 19] >= 1.5) continue;
            const entry = this.entries.get(keyLanes(instances, i + 4));
            if (entry && entry.signature === keyLanes(instances, i + 20)) this.pinned.add(entry);
        }
    }

    lookup(marker) {
        const key = keyLanes(marker, 4), entry = this.entries.get(key);
        if (!entry || entry.signature !== keyLanes(marker, 20)) return null;
        this.entries.delete(key);
        this.entries.set(key, entry);
        ++this.hits;
        // A moving or scaled layer samples the original texture at its current bounds.
        const [x, y, width, height] = cacheRect(marker);
        return { ...entry.target, x, y, width, height };
    }

    store(marker, source) {
        const [x, y, w, h] = cacheRect(marker);
        if (w < 1 || h < 1 || w > maxCacheDimension || h > maxCacheDimension
            || x < source.x || y < source.y || x + w > source.x + source.width || y + h > source.y + source.height) return;
        const bytes = w * h * this.bytesPerPixel;
        if (bytes + this.stripBytes > this.budget) return;
        const key = keyLanes(marker, 4), signature = keyLanes(marker, 20);
        const old = this.entries.get(key);
        if (old) {
            if (this.pinned.has(old)) return;
            this.evict(key, old);
        }
        const fits = () => this.bytes + this.stripBytes + bytes <= this.budget &&
            this.entries.size + this.strips.size < maxRetainedTargets;
        for (const [id, entry] of this.entries) {
            if (fits()) break;
            if (!this.pinned.has(entry)) this.evict(id, entry);
        }
        if (!fits()) return;
        const target = this.capture(source, x, y, w, h);
        const entry = { signature, target, bytes };
        this.entries.set(key, entry);
        this.pinned.add(entry);
        this.bytes += bytes;
        this.dirty = true;
    }

    evict(key, entry) {
        this.release(entry.target);
        this.entries.delete(key);
        this.bytes -= entry.bytes;
        this.dirty = true;
    }

    // Strip textures are valid for consecutive frames only. Never advertise
    // them as El.cache entries to the CPU-side resident tracker.
    beginStrips() {
        // A flat WebGPU frame skips layer planning altogether.
        this.pinned.clear();
        this.shadows.begin();
        this.stripPasses = 0;
        for (const item of this.strips.values()) item.used = false;
    }

    endStrips() {
        this.shadows.end(this.release);
        for (const [key, item] of this.strips) if (!item.used) this.releaseStrip(key, item);
    }

    releaseStrip(key, item) {
        this.release(item.target);
        this.strips.delete(key);
        this.stripBytes -= item.bytes;
    }

    // Only immutable spans qualify. Glyphs, images, effects and surfaces
    // have content beyond their instance words and need fresh sampling.
    probeStrip(index, instances, surfaces, rect, filter, fadeStops, srgb) {
        let end = index + 1;
        for (; end * 32 < instances.length; ++end) {
            const kind = instances[end * 32 + 17];
            if (kind === 9) break;
            if (kind === 2 || kind === 7 || kind === 8 || kind >= 12) return null;
        }
        if (end * 32 >= instances.length || surfaces.some(s => s.before > index && s.before <= end)) return null;
        const words = new Uint32Array(instances.buffer, instances.byteOffset + index * 128, (end - index) * 32);
        const values = [...rect, ...filter.values, ...(fadeStops ?? [0, 0]), Number(srgb)];
        const old = this.strips.get(index);
        if (old && old.words.length === words.length && old.values.length === values.length &&
            values.every((v, i) => v === old.values[i]) && words.every((v, i) => v === old.words[i])) {
            old.used = true;
            ++this.stripHits;
            return { hit: old.target };
        }
        if (old) this.releaseStrip(index, old);
        return { index, words, values };
    }

    storeStrip(probe, source) {
        if (!probe || probe.hit) return;
        const { index, words, values } = probe;
        const { x, y, width, height } = source;
        const bytes = width * height * this.bytesPerPixel + words.byteLength;
        if (bytes + this.stripBytes + this.bytes > this.budget ||
            this.entries.size + this.strips.size >= maxRetainedTargets) return;
        const target = this.capture(source, x, y, width, height);
        this.strips.set(index, { target, words: words.slice(), values, bytes, used: true });
        this.stripBytes += bytes;
    }

    trim(mode) {
        const before = this.entries.size;
        if (mode >= LayerTrim.active) {
            for (const [key, entry] of this.entries) {
                if (mode === LayerTrim.all || !this.pinned.has(entry)) this.evict(key, entry);
            }
        }
        if (mode >= LayerTrim.idle) {
            this.shadows.end(this.release, true);
            for (const [key, item] of this.strips) this.releaseStrip(key, item);
        }
        if (mode === LayerTrim.all) this.pinned.clear();
        return this.entries.size < before;
    }

    clear() { this.trim(LayerTrim.all); }

    takeChanges(full) {
        if (!full && !this.dirty) return null;
        const words = new Uint32Array(this.entries.size * 4);
        let i = 0;
        for (const [key, { signature }] of this.entries) {
            for (const value of [key, signature]) {
                words[i++] = Number(value & 0xffffffffn);
                words[i++] = Number(value >> 32n);
            }
        }
        this.dirty = false;
        return words;
    }
}
