// WASM i32 parameters arrive signed. Badge counts are unsigned UInt32 values.
export function runeAppBadge(count, target = globalThis.navigator) {
    try {
        count >>>= 0;
        const name = count ? 'setAppBadge' : 'clearAppBadge';
        const method = target?.[name];
        if (typeof method !== 'function') return 0;
        const result = count ? method.call(target, count) : method.call(target);
        Promise.resolve(result).catch(() => {});
        return 1;
    } catch {
        return 0;
    }
}
