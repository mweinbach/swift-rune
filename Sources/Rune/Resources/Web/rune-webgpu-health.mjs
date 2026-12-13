const SOFTWARE_ADAPTER_RE = /swiftshader|llvmpipe|lavapipe|mesa offscreen|microsoft basic render driver|software rasterizer/i;

export function isFullWindow(config, fullWindow) {
    return Boolean(fullWindow && !config.webDocument &&
        (!config.canvasId || (config.fullViewport && !config.fitContentHeight)));
}

export function webStart(config, fullWindow, override) {
    if (config.webDocument || config.gpuLossPolicy === 'terminal') return 'off';
    if (typeof override === 'string') override = override.trim().toLowerCase();
    let mode = ['off', 'only', 'gpu'].includes(config.cpuFirst) ? config.cpuFirst : 'auto';
    if (override === 'gpu' || override === 'prefer-gpu') mode = 'gpu';
    if (override === '0' || override === 'off') mode = 'off';
    if (override === 'only' || override === 'auto') mode = override;
    // An embedded canvas can own a permanent 2D context, but cannot add
    // a temporary full-window surface over its host document.
    return mode === 'only' || isFullWindow(config, fullWindow) ? mode : 'off';
}

// Match the native WebGpuRecovery loss budget. An unsuccessful acquisition
// consumes an attempt just like the loss that led to the first acquisition.
export function recoveryDelay() {
    let losses = 0, lastLoss = -Infinity;
    return now => {
        if (losses >= 3) return null;
        const forgiven = Math.floor(Math.max(0, now - lastLoss) / 300_000);
        losses = Math.max(0, losses - forgiven) + 1;
        lastLoss = now;
        return losses < 3 ? losses * 100 : null;
    };
}

// A canvas can lose its configuration while its WebGPU device stays
// healthy. Keep these failures separate from the device-loss budget.
export class SurfaceConfigurationError extends Error {
    constructor(cause) { super(String(cause?.message ?? cause), {cause}); }
}

export class SurfaceAcquisitionError extends Error {
    constructor(cause) { super('WebGPU canvas acquisition failed', {cause}); }
}

export function acquireCanvasTexture(context, configuration) {
    try {
        return context.getCurrentTexture();
    } catch (error) {
        if (!configuration || error?.name !== 'InvalidStateError') throw error;
    }
    try {
        context.configure(configuration);
    } catch (error) {
        throw new SurfaceConfigurationError(error);
    }
    // A successful configure followed by another lost surface is fatal.
    // Do not charge it to the configuration retry or device loss budgets.
    try {
        return context.getCurrentTexture();
    } catch (error) {
        if (error?.name !== 'InvalidStateError') throw error;
        throw new SurfaceAcquisitionError(error);
    }
}

export function isSoftwareRenderer(info) {
    return [info?.renderer, info?.vendor].some(field =>
        typeof field === 'string' && SOFTWARE_ADAPTER_RE.test(field));
}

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
    if (!canvas || typeof canvas.dispatchEvent !== 'function' || typeof CustomEvent !== 'function') return false;
    const event = new CustomEvent('runegpufallback', {
        bubbles: true, cancelable: true,
        detail: { stage, reason }
    });
    return !canvas.dispatchEvent(event) || event.defaultPrevented;
}

export function canvasHiddenOrDetached(canvas) {
    return canvas?.isConnected === false || canvas?.getClientRects?.()?.length === 0;
}

export function showGPUError(canvas, message, embedded) {
    const doc = canvas.ownerDocument;
    const label = doc.createElement('pre');
    label.setAttribute('data-rune-error', '');
    label.textContent = message;
    label.style.cssText = 'white-space:pre-wrap;background:Canvas;color:CanvasText';
    if (embedded && canvas.parentElement) {
        Object.assign(label.style, {margin: '0', padding: '16px', border: '1px solid #444', borderRadius: '8px'});
        canvas.parentElement.insertBefore(label, canvas);
    } else {
        Object.assign(label.style, {position: 'fixed', inset: '0', zIndex: '1', padding: '24px'});
        doc.body?.append(label);
    }
}

export function restoreGPU(device) {
    if (device && 'onuncapturederror' in device) {
        device.onuncapturederror = null;
    }
}

// Match Rune's per-device error log: the first message names the adapter, the fifth mutes.
export function watchGPU(device, summary, lost, log = console.error, terminal = false) {
    // A successful adapter probe alone cannot clear a pending reload guard.
    try { globalThis.__runeWebGpuReady?.(); } catch {}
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
            lost((info.reason ?? 'unknown') + ': ' + info.message + ', on ' + summary, info);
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
        const [internal, memory, validation] = await Promise.all([
            device.popErrorScope(), device.popErrorScope(), device.popErrorScope(),
        ]);
        // A transient memory shortage must not permanently reject a shader.
        const error = memory ?? internal ?? validation;
        if (error) throw Error((error.constructor?.name ?? 'GPUError') + ': ' + error.message);
    }
}
