const SOFTWARE_ADAPTER_RE = /swiftshader|llvmpipe|lavapipe|mesa offscreen|microsoft basic render driver|software rasterizer/i;

export function hasNavigatorGpu() {
    return typeof globalThis.navigator?.gpu === 'object' && globalThis.navigator.gpu !== null;
}

export function compilesAsync() {
    return typeof globalThis.navigator?.gpu?.requestAdapter === 'function'
        && typeof globalThis.GPUDevice?.prototype?.createRenderPipelineAsync === 'function';
}

export function gpuSummary(device, adapter) {
    const info = device?.adapterInfo ?? adapter?.info ?? {};
    const parts = [info.vendor, info.architecture, info.device, info.description].filter(Boolean);
    if (info.isFallbackAdapter || adapter?.isFallbackAdapter) parts.push('fallback adapter');
    if (device?.limits?.maxTextureDimension2D != null) {
        parts.push('max texture ' + device.limits.maxTextureDimension2D);
    }
    return parts.join(', ');
}

function isSoftwareInfo(info, adapter) {
    if (!info && !adapter) return false;
    if (info?.isFallbackAdapter || adapter?.isFallbackAdapter) return true;
    const fields = [info?.vendor, info?.architecture, info?.device, info?.description];
    return fields.some(value => typeof value === 'string' && SOFTWARE_ADAPTER_RE.test(value));
}

export function isSoftwareAdapter(adapter, device) {
    return isSoftwareInfo(adapter?.info, adapter) || isSoftwareInfo(device?.adapterInfo, null);
}

export function isSoftwareDevice(device) {
    return isSoftwareInfo(device?.adapterInfo, null);
}

export function dispatchGpuFallback(canvas, stage, reason) {
    if (!canvas || typeof canvas.dispatchEvent !== 'function' || typeof CustomEvent !== 'function') return;
    canvas.dispatchEvent(new CustomEvent('runegpufallback', {
        bubbles: true,
        detail: { stage, reason }
    }));
}

export function restoreGPU(device) {
    if (device && 'onuncapturederror' in device) {
        device.onuncapturederror = null;
    }
}

// Match Rune's per-device error log: the first message names the adapter, the fifth mutes.
export function watchGPU(device, summary, lost, log = console.error, terminal = false) {
    let active = true;
    const seen = new Set();
    function error(event) {
        event.preventDefault();
        const message = event.error?.message ?? '';
        if (seen.size > 4 || seen.has(message)) return;
        seen.add(message);
        const where = seen.size === 1 ? ' on ' + summary : '';
        const mute = seen.size === 5 ? "\n(further GPU errors on this device aren't logged)" : '';
        log('Rune GPU error' + where + ': ' + (event.error?.constructor?.name ?? 'GPUError') + ': ' + message + mute);
    }
    device.addEventListener('uncapturederror', error);
    device.lost.then(info => {
        if (active && (terminal || info.reason !== 'destroyed')) {
            lost((info.reason ?? 'unknown') + ': ' + info.message + ', on ' + summary);
        }
    });
    return () => {
        active = false;
        device.removeEventListener('uncapturederror', error);
    };
}

// Older WebGPU devices may expose only synchronous creation. Bootstrap is the sole compile site.
export async function compilePipeline(device, descriptor) {
    if (typeof device.createRenderPipelineAsync === 'function') return device.createRenderPipelineAsync(descriptor);
    return device.createRenderPipeline(descriptor);
}

export async function scopedGPU(device, operation) {
    for (const kind of ['validation', 'out-of-memory', 'internal']) device.pushErrorScope(kind);
    try {
        return await operation();
    } finally {
        // Pop every scope before yielding, including when pipeline creation threw.
        const errors = await Promise.all([device.popErrorScope(), device.popErrorScope(), device.popErrorScope()]);
        const error = errors.find(Boolean);
        if (error) throw Error((error.constructor?.name ?? 'GPUError') + ': ' + error.message);
    }
}
