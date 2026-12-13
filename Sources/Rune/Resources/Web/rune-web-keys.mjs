// DOM modifier and lock-key state forwarded with keyboard events (`platform/web/bridge.js`,
// upstream 39ebfbf6f CapsLock/NumLock/ScrollLock/AltGraph and bcd0aec10 Hyper).

const modState = (event, name) => typeof event?.getModifierState === 'function' && !!event.getModifierState(name);

export function isPasteChord(event) {
    return ((event.metaKey || event.ctrlKey) && !modState(event, 'AltGraph') && event.key?.toLowerCase() === 'v')
        || (event.shiftKey && event.key === 'Insert');
}

/// Lock and extra modifier flags the browser reports via `getModifierState`, in the same bit
/// layout as upstream's `syncMods` (shift 1, ctrl 2, alt 4, meta 8, CapsLock 16, NumLock 32,
/// ScrollLock 64, AltGraph 128, Hyper 256).
export function webModifierBits(event) {
    return (event?.shiftKey ? 1 : 0)
        | (event?.ctrlKey ? 2 : 0)
        | (event?.altKey ? 4 : 0)
        | (event?.metaKey ? 8 : 0)
        | (modState(event, 'CapsLock') ? 16 : 0)
        | (modState(event, 'NumLock') ? 32 : 0)
        | (modState(event, 'ScrollLock') ? 64 : 0)
        | (modState(event, 'AltGraph') ? 128 : 0)
        | (modState(event, 'Hyper') ? 256 : 0);
}

/// The lock/extra modifier fields added to every key event sent to the host.
export function webModifierState(event) {
    const bits = webModifierBits(event);
    return {
        capsLock: !!(bits & 16),
        numLock: !!(bits & 32),
        scrollLock: !!(bits & 64),
        altGraph: !!(bits & 128),
        hyper: !!(bits & 256),
    };
}

/// Keys that only change modifier state; they never type into a mirrored field.
export const MOD_KEYS = ['Shift', 'Control', 'Alt', 'Meta', 'AltGraph', 'Hyper'];

/// Control keys a mirrored text field must not treat as text input (39ebfbf6f adds the lock and
/// group keys).
export const FIELD_CONTROL_KEYS = [' ', 'Backspace', 'Delete', 'Insert', 'ContextMenu', 'PrintScreen',
    'CapsLock', 'NumLock', 'ScrollLock', 'ModeChange', 'GroupNext', 'Pause'];
