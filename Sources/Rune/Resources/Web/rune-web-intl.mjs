// One bounded set of formatters per reactor. Cache unsupported combinations
// as well, so a missing locale does not repeatedly invoke the constructor.
const limit = 32;
const utf8 = new TextDecoder('utf-8', { ignoreBOM:true, fatal:true });
const encoder = new TextEncoder();

function cached(cache, key, build) {
    if (cache.has(key)) return cache.get(key);
    let value;
    try { value = build(); } catch { value = null; }
    if (cache.size >= limit) cache.delete(cache.keys().next().value);
    cache.set(key, value);
    return value;
}

function supported(ctor, tag) {
    return typeof ctor === 'function' && tag && !/^und(?:[-_]|$)/i.test(tag)
        && !!ctor.supportedLocalesOf([tag]).length;
}

function construct(tag, kind, options) {
    const ctor = globalThis.Intl?.[kind];
    if (!supported(ctor, tag)) return null;
    return new ctor(tag, options);
}

function numeric(tag, options) {
    function build(options) {
        try { return construct(tag, 'NumberFormat', options); }
        catch (error) {
            if (!options.roundingMode) throw error;
            const {roundingMode, ...rest} = options;
            return construct(tag, 'NumberFormat', rest);
        }
    }
    try { return build(options); }
    catch (error) {
        // Older implementations cap maximumFractionDigits at 20.
        if (!(options.maximumFractionDigits > 20)) throw error;
        return build({...options, maximumFractionDigits:20,
            minimumFractionDigits:Math.min(20, options.minimumFractionDigits ?? 0)});
    }
}

function list(bytes) {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const items = [];
    for (let offset = 0; offset < bytes.length;) {
        const size = view.getUint32(offset, true);
        offset += 4;
        if (size > bytes.length - offset) throw RangeError('Truncated list entry');
        items.push(utf8.decode(bytes.subarray(offset, offset + size)));
        offset += size;
    }
    return items;
}

// Query the default user setting each time. The preferred language can
// remain unchanged when the user switches clock formats.
export function preferredHourCycle(intl = globalThis.Intl) {
    try {
        const options = new intl.DateTimeFormat(undefined, {hour: 'numeric'}).resolvedOptions();
        if (['h11', 'h12', 'h23', 'h24'].includes(options.hourCycle)) return options.hourCycle;
        if (typeof options.hour12 === 'boolean') return options.hour12 ? 'h12' : 'h23';
    } catch {}
    return '';
}

// Operation numbers follow WebIntl.Operation in RuneI18n. A negative result
// tells Swift to use its locale-independent root fallback.
export function createRuneIntlImports(getMemory) {
    const numbers = new Map(), plurals = new Map(), lists = new Map();
    function format(op, tag, input, digits) {
        if (op === 8) return preferredHourCycle();
        if (op <= 1) {
            const ctor = globalThis.Intl?.Locale;
            if (typeof ctor !== 'function') return;
            try {
                const raw = new ctor(tag.replaceAll('_', '-'));
                if (op === 0) return raw.toString();
                const max = raw.maximize();
                return [raw.language, raw.region, max.language, max.script, max.region].join('|');
            } catch {
                return op === 0 ? 'und' : '';
            }
        }
        if (op === 6 || op === 7) {
            const fmt = cached(lists, op + ':' + tag, () => construct(tag, 'ListFormat',
                {style:'long', type:op === 6 ? 'conjunction' : 'disjunction'}));
            return fmt?.format(list(input));
        }
        const raw = utf8.decode(input);
        if (op === 2) {
            const rules = cached(plurals, digits + ':' + tag, () => construct(tag, 'PluralRules',
                {minimumFractionDigits:digits, maximumFractionDigits:digits}));
            return rules?.select(Number(raw));
        }
        if (op === 3) {
            const fmt = cached(numbers, 'i:' + tag, () => numeric(tag, {maximumFractionDigits:0}));
            if (!fmt) return;
            const n = Number(raw);
            if (Number.isSafeInteger(n)) return fmt.format(n);
            try { return fmt.format(BigInt(raw)); }
            catch { return fmt.format(raw); }
        }
        if (op === 4) {
            const fmt = cached(numbers, 'f:' + digits + ':' + tag,
                () => numeric(tag, {maximumFractionDigits:digits, roundingMode:'halfExpand'}));
            return fmt?.format(Number(raw));
        }
        if (op === 5) {
            const plus = raw.startsWith('+');
            const integer = raw.replace(/^[+-]/, '').split('.')[0];
            const width = integer.startsWith('0') ? integer.length : 1;
            if (width > 21 || digits > 100) return;
            const key = ['d', digits, width, plus, tag].join(':');
            const fmt = cached(numbers, key, () => numeric(tag, {
                minimumIntegerDigits:width, minimumFractionDigits:digits,
                maximumFractionDigits:digits, signDisplay:plus ? 'always' : 'auto',
            }));
            if (!fmt) return;
            const value = plus ? raw.slice(1) : raw;
            // Feeding Intl a string preserves all digits in modern browsers.
            let result;
            try { result = fmt.format(value); }
            catch { result = fmt.format(Number(value)); }
            if (!result.includes('∞') && !result.includes('Infinity')) return result;
        }
    }
    return {
        intl(op, tagPtr, tagSize, inputPtr, length, digits, out, capacity) {
            try {
                const memory = getMemory().buffer;
                const tag = utf8.decode(new Uint8Array(memory, tagPtr >>> 0, tagSize >>> 0));
                const value = format(op, tag, new Uint8Array(memory, inputPtr >>> 0, length >>> 0), digits);
                if (typeof value !== 'string') return -1;
                const result = encoder.encode(value);
                if (result.length > 0x7fffffff) return -1;
                if (result.length <= capacity) new Uint8Array(memory, out >>> 0, result.length).set(result);
                return result.length;
            } catch { return -1; }
        }
    };
}
