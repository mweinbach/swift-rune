import assert from 'node:assert/strict';
import test from 'node:test';
import { createRuneIntlImports, preferredHourCycle } from '../../Sources/Rune/Resources/Web/rune-web-intl.mjs';

function fixture() {
    const memory = new WebAssembly.Memory({initial:4});
    const {intl} = createRuneIntlImports(() => memory);
    const encode = value => new TextEncoder().encode(value);
    const call = (op, tag, value = '', digits = 0, capacity = 65536) => {
        const lang = encode(tag);
        const data = typeof value === 'string' ? encode(value) : value;
        const buffer = new Uint8Array(memory.buffer);
        buffer.set(lang, 0);
        buffer.set(data, 256);
        buffer.fill(0xab, 65536);
        const size = intl(op, 0, lang.length, 256, data.length, digits, 65536, capacity);
        if (size < 0) return null;
        if (size > capacity) {
            assert.equal(buffer[65536], 0xab);
            return size;
        }
        return new TextDecoder().decode(buffer.subarray(65536, 65536 + size));
    };
    return {call, memory, intl};
}

test('locale tags, exact numeric inputs, cardinal scale and explicit root handling', () => {
    const {call, memory} = fixture();
    assert.equal(call(0, 'zh_hant_tw'), 'zh-Hant-TW');
    assert.equal(call(0, 'en@.invalid'), 'und');
    assert.equal(call(1, 'zh-HK'), 'zh|HK|zh|Hant|HK');
    assert.equal(call(1, 'en@.invalid'), '');
    assert.equal(call(2, 'en', '1'), 'one');
    assert.equal(call(2, 'en', '1', 1), 'other');
    assert.equal(call(2, 'pl', '23'), 'few');
    assert.equal(call(3, 'en', '9223372036854775807'), '9,223,372,036,854,775,807');
    assert.equal(call(4, 'de', '-1.005', 2), '-1,01');
    assert.equal(call(5, 'de', '+001.50', 2), '+001,50');
    assert.equal(call(5, 'de', '1'.repeat(396), 0), null);
    assert.equal(call(5, 'de', '0'.repeat(22), 0), null);
    assert.equal(call(5, 'de', '1.0', 101), null);
    assert.equal(call(3, 'und', '1234'), null);
    assert.equal(call(3, 'und-Latn', '1234'), null);
    assert.equal(call(3, 'zz-ZZ', '1234'), null);
    memory.grow(1);
    assert.equal(call(3, 'en-IN', '123456789'), '12,34,56,789');
});

test('long mixed-language lists round-trip NUL, empty items and buffer retry without partial writes', () => {
    const {call} = fixture();
    const item = new TextEncoder().encode('ß\0漢'.repeat(100));
    const input = new Uint8Array(4 + item.length + 4 + 5);
    new DataView(input.buffer).setUint32(0, item.length, true);
    input.set(item, 4);
    input.set([1,0,0,0,97], input.length - 5);
    for (const [op, type] of [[6, 'conjunction'], [7, 'disjunction']]) {
        const expected = new Intl.ListFormat('en', {type}).format(['ß\0漢'.repeat(100), '', 'a']);
        const needed = call(op, 'en', input, 0, 1);
        assert.equal(needed, new TextEncoder().encode(expected).length);
        assert.equal(call(op, 'en', input, 0, needed), expected);
    }
    assert.equal(call(6, 'en', input.subarray(0, 3)), null);
    assert.equal(call(6, 'en', input.subarray(0, 8)), null);
});

test('unsupported Intl methods fail closed and formatter caches have bounded cardinality', () => {
    const {call, intl} = fixture();
    const original = globalThis.Intl;
    let constructed = 0;
    try {
        globalThis.Intl = undefined;
        assert.equal(call(3, 'fr', '10'), null);
        assert.equal(call(0, 'en'), null);
        globalThis.Intl = {NumberFormat:class extends original.NumberFormat {
            constructor(...args) { super(...args); constructed++; }
        }};
        assert.equal(call(3, 'fr', '10'), null);
        for (let i = 0; i < 36; i++) {
            call(4, 'en', '1', i);
            call(4, 'en', '1', i);
        }
        assert.equal(constructed, 36);
        assert.equal(call(3, 'fr', '10'), '10');
        assert.equal(constructed, 37);
        assert.equal(intl(3, -1, 1, 0, 0, 0, 256, 128), -1);
    } finally {
        globalThis.Intl = original;
    }
});

test('clock preference resolves the hour cycle first and reads the live hour12 fallback', () => {
    const options = { hourCycle: 'h24', hour12: true };
    const mock = { DateTimeFormat: class {
        constructor(locale, format) {
            assert.equal(locale, undefined);
            assert.equal(format.hour, 'numeric');
        }
        resolvedOptions() { return options; }
    }};
    for (const value of ['h11', 'h12', 'h23', 'h24']) {
        options.hourCycle = value;
        assert.equal(preferredHourCycle(mock), value);
    }
    options.hourCycle = 'unknown';
    assert.equal(preferredHourCycle(mock), 'h12');
    options.hour12 = false;
    assert.equal(preferredHourCycle(mock), 'h23');
    assert.equal(preferredHourCycle(null), '');
    assert.equal(fixture().call(8, ''), preferredHourCycle());
});
