import {gpuSummary, isSoftwareAdapter, watchGPU} from './rune-webgpu-health.mjs';

// One adapter and device per running page, including concurrent first mounts.
// Generation identity prevents an old canvas, disposed after device loss,
// from destroying or evicting its replacement.
const gpu = Symbol('Rune WebGPU device');
class PageGPU {
    constructor(api, page, powerPreference, deviceLimits) {
        this.page = page;
        this.deviceLimits = deviceLimits;
        // An absent app preference leaves selection up to the browser.
        this.adapter = powerPreference === 'high-performance' || powerPreference === 'low-power'
            ? api.requestAdapter({powerPreference}) : api.requestAdapter();
        this.clients = new Set();
        this.configured = Promise.resolve();
    }
    retire() {
        if (this.page[gpu] === this) delete this.page[gpu];
    }
    async open(adapter) {
        // Match GpuLimits.baseline even for reactors without a limits export.
        // Some mobile adapters advertise much larger buffers than the browser
        // can grant to a fresh device.
        const requiredLimits = {};
        for (const key of ['maxTextureDimension1D', 'maxTextureDimension2D', 'maxTextureDimension3D',
                           'minUniformBufferOffsetAlignment', 'minStorageBufferOffsetAlignment']) {
            const value = adapter.limits[key];
            if (Number.isSafeInteger(value) && value > 0) requiredLimits[key] = value;
        }
        const {maxBufferSize, maxStorageBufferBindingSize} = adapter.limits;
        const baseline = 256 * 1024 * 1024;
        if (Number.isSafeInteger(maxBufferSize)) requiredLimits.maxBufferSize = Math.min(maxBufferSize, baseline);
        if (Number.isSafeInteger(maxStorageBufferBindingSize)) {
            requiredLimits.maxStorageBufferBindingSize =
                Math.min(maxStorageBufferBindingSize, requiredLimits.maxBufferSize ?? baseline);
        }
        if (this.deviceLimits) {
            // WebIDL getters can live on the prototype of GPUSupportedLimits.
            const limits = {};
            for (const key in adapter.limits) {
                const value = adapter.limits[key];
                if (Number.isSafeInteger(value) && value >= 0) limits[key] = value;
            }
            const requested = this.deviceLimits(limits);
            if (requested) {
                for (const [key, value] of Object.entries(requested)) {
                    if (!Object.hasOwn(limits, key) || !Number.isSafeInteger(value) || value < 0) continue;
                    requiredLimits[key] = key.startsWith('min')
                        ? Math.max(value, limits[key]) : Math.min(value, limits[key]);
                }
                if (requiredLimits.maxStorageBufferBindingSize !== undefined) {
                    requiredLimits.maxStorageBufferBindingSize = Math.min(
                        requiredLimits.maxStorageBufferBindingSize, requiredLimits.maxBufferSize ?? baseline);
                }
            }
            this.deviceLimits = null;
        }
        const device = await adapter.requestDevice({label: 'Rune', requiredLimits});
        this.device = device;
        this.unwatch = watchGPU(device, gpuSummary(device, adapter), (reason, loss) => {
            this.retire();
            this.lost = reason;
            for (const client of Array.from(this.clients)) {
                if (client.terminal || loss.reason !== 'destroyed') client.onLost?.(reason);
            }
        }, console.error, true);
        return device;
    }
    release(client) {
        if (!this.clients.delete(client) || this.clients.size > 0) return;
        this.retire();
        this.unwatch?.();
        this.device?.destroy();
    }
}

export async function acquirePageGPU(api, page = {}, {powerPreference, deviceLimits, rejectSoftware = false, terminal = false} = {}) {
    const group = page[gpu] ??= new PageGPU(api, page, powerPreference, deviceLimits);
    const client = {terminal};
    group.clients.add(client);
    try {
        const adapter = await group.adapter;
        if (!adapter) throw Error('WebGPU has no compatible adapter');
        if (rejectSoftware && isSoftwareAdapter(adapter)) {
            throw Error('WebGPU software fallback adapter rejected under CpuFirst::Auto');
        }
        const device = await (group.opening ??= group.open(adapter));
        if (rejectSoftware && isSoftwareAdapter(adapter, device)) {
            throw Error('WebGPU software fallback device rejected under CpuFirst::Auto');
        }
        return {
            adapter, device,
            programs(compile) {
                // Concurrent islands share the exact shader modules, layouts
                // and pipelines produced by this device generation. A failed
                // warmup must never poison a later attempt on the same page.
                if (!group.programs) {
                    const work = Promise.resolve(compile());
                    group.programs = work;
                    work.catch(() => { if (group.programs === work) group.programs = null; });
                }
                return group.programs;
            },
            configure(operation) {
                // Error scopes are a stack on GPUDevice. Avoid interleaving
                // validation scopes when several canvas contexts open at once.
                const run = group.configured.then(operation);
                group.configured = run.catch(() => {});
                return run;
            },
            watch(onLost) {
                if (group.lost) throw Error('Rune GPU device lost: ' + group.lost);
                client.onLost = onLost;
            },
            release() { group.release(client); }
        };
    } catch (error) {
        group.release(client);
        throw error;
    }
}
