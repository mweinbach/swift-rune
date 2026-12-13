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

// Each Swift event carries its own phase, coordinates, timestamp and telemetry.
// Keep the newest samples when a burst would overflow Rune's touch ring.
export function pointerSamples(kind, event) {
    if (kind !== 'pointermove' || (event.pointerType === 'touch' && event.button !== -1)) return [event];
    const samples = event.getCoalescedEvents?.();
    return samples?.length ? samples.slice(-256) : [event];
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

// WebKit sends cumulative trackpad deltas, often accompanied by Ctrl+wheel.
// Ask the runtime once whether the hit target owns a pinch or rotation. Touch
// pointers already deliver their own two-finger gestures through the runtime.
export function mountWebKitGestures(canvas, signal, owns, localPoint, send) {
    const doc = canvas.ownerDocument, win = doc.defaultView;
    const options = { signal, passive: false };
    const touches = new Set();
    let stream = null, timer = null;
    const point = e => Number.isFinite(e?.clientX) && Number.isFinite(e?.clientY) ? localPoint(e) : null;
    const scale = e => Number.isFinite(e?.scale) && e.scale > 0 ? e.scale : null;
    const rotation = e => Number.isFinite(e?.rotation) ? e.rotation : null;
    function clearTimer() {
        if (timer !== null) clearTimeout(timer);
        timer = null;
    }
    function arm(state) {
        clearTimer();
        timer = setTimeout(() => {
            if (stream === state) end(null, true);
        }, 1500);
    }
    function forward(state, phase, event, cancelled = false) {
        const nextScale = scale(event) ?? state.scale;
        const nextRotation = rotation(event) ?? state.rotation;
        const scaleDelta = nextScale / state.scale - 1;
        // Safari reports clockwise degrees, Rune uses counterclockwise degrees.
        const rotationDegrees = state.rotation - nextRotation;
        state.position = point(event) ?? state.position;
        state.scale = nextScale;
        state.rotation = nextRotation;
        if (phase === 'changed' && !scaleDelta && !rotationDegrees) return;
        send({ kind: 'gesture', phase, ...state.position, scaleDelta, rotationDegrees, cancelled,
            shift: !!event?.shiftKey, ctrl: !!event?.ctrlKey, alt: !!event?.altKey, cmd: !!event?.metaKey });
    }
    function end(event, cancelled) {
        const state = stream;
        stream = null;
        clearTimer();
        if (state?.forwarding) forward(state, 'ended', event, cancelled);
    }
    function reset() {
        touches.clear();
        end(null, true);
    }
    doc.addEventListener('gesturestart', event => {
        if (!owns(event.composedPath?.()[0] ?? event.target)) return;
        end(null, true);
        const position = point(event);
        if (!send({ kind: 'gestureStart', ...position }) || signal.aborted) return;
        event.preventDefault();
        if (touches.size) {
            stream = { forwarding: false };
            return;
        }
        stream = { forwarding: true, position, scale: scale(event) ?? 1, rotation: rotation(event) ?? 0 };
        arm(stream);
        forward(stream, 'began', event);
    }, options);
    doc.addEventListener('gesturechange', event => {
        if (!stream || !owns(event.composedPath?.()[0] ?? event.target)) return;
        event.preventDefault();
        if (stream.forwarding) {
            arm(stream);
            forward(stream, 'changed', event);
        }
    }, options);
    doc.addEventListener('gestureend', event => end(event, false), { signal, passive: true });
    canvas.addEventListener('pointerdown', event => {
        if (event.pointerType !== 'touch') return;
        touches.add(event.pointerId);
        if (stream?.forwarding) end(null, true);
    }, { signal, capture: true });
    for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) {
        canvas.addEventListener(type, event => touches.delete(event.pointerId), { signal, capture: true });
    }
    win.addEventListener('blur', reset, { signal });
    doc.addEventListener('visibilitychange', () => { if (doc.hidden) reset(); }, { signal });
    signal.addEventListener('abort', () => { stream = null; clearTimer(); touches.clear(); }, { once: true });
    return { get forwarding() { return stream?.forwarding === true; } };
}
