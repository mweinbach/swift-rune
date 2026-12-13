// A synthetic WheelEvent loses the device's original legacy tick units.
// Preserve them for events forwarded from an accessibility or native layer.
const forwardedWheels = new WeakMap();
export function rememberWheelSource(forwarded, source) {
    forwardedWheels.set(forwarded, forwardedWheels.get(source) ?? source);
}

export function wheelMetadata(event) {
    const source = forwardedWheels.get(event) ?? event;
    const {wheelDeltaX, wheelDeltaY} = source;
    return {
        wheelDeltaX: Number.isFinite(wheelDeltaX) ? wheelDeltaX : undefined,
        wheelDeltaY: Number.isFinite(wheelDeltaY) ? wheelDeltaY : undefined,
    };
}

// Ten W3C pointer lanes shared with WebMath.decodeWebPointerTelemetry.
// Preserve absent pressure as null, since zero is a meaningful pen sample.
export function packPointerTelemetry(sample, event = sample) {
    const type = sample.pointerType || event.pointerType;
    const kind = type === 'touch' ? 1 : type === 'pen' ? 2 : 0;
    function lane(name) {
        const value = typeof sample[name] === 'number' ? sample[name] : event[name];
        return Number.isFinite(value) ? value : null;
    }
    const id = Math.max(0, lane('pointerId') ?? 0);
    if (!kind) return [0, id, null, 0, 0, 0, null, null, null, 0];
    const width = lane('width'), height = lane('height');
    const button = lane('button'), buttons = lane('buttons');
    const eraser = button === 5 || (buttons & 32) !== 0;
    const barrel = kind === 2 && (button === 2 || (buttons & 2) !== 0);
    return [
        kind, id, lane('pressure'), lane('tiltX') ?? 0, lane('tiltY') ?? 0, lane('twist') ?? 0,
        width > 0 ? width : null, height > 0 ? height : null,
        kind === 2 ? lane('tangentialPressure') || null : null,
        (eraser ? 1 : 0) | (barrel ? 2 : 0)
    ];
}

// The Swift host consumes samples immediately. Bound one coalesced burst by
// the same 64-sample limit as Rune's winit timestamp and telemetry queues.
export function pointerSamples(kind, event) {
    if (kind !== 'pointermove' || (event.pointerType === 'touch' && event.button !== -1)) return [event];
    const samples = event.getCoalescedEvents?.();
    return samples?.length ? samples.slice(-64) : [event];
}

export function forwardCanvasPointer(canvas, type, src) {
    const init = {
        pointerId: src.pointerId ?? 1, pointerType: src.pointerType ?? 'mouse',
        isPrimary: src.isPrimary ?? true, button: src.button ?? (type === 'pointermove' ? -1 : 0),
        buttons: src.buttons ?? 0, clientX: src.clientX ?? 0, clientY: src.clientY ?? 0,
        pressure: src.pressure, tangentialPressure: src.tangentialPressure,
        tiltX: src.tiltX, tiltY: src.tiltY, twist: src.twist, width: src.width, height: src.height,
        shiftKey: !!src.shiftKey, ctrlKey: !!src.ctrlKey, altKey: !!src.altKey, metaKey: !!src.metaKey,
        bubbles: false, cancelable: true
    };
    const PointerEvent = canvas.ownerDocument?.defaultView?.PointerEvent ?? globalThis.PointerEvent;
    const ev = typeof PointerEvent === 'function' ? new PointerEvent(type, init) : Object.assign({ type }, init);
    canvas.dispatchEvent(ev);
}
