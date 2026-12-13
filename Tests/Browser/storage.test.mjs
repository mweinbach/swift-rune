import test from 'node:test';
import assert from 'node:assert/strict';
import {createRuneStorageImports} from '../../Sources/Rune/Resources/Web/rune-web-storage.mjs';

function bridge(host, complete) {
    const memory = new WebAssembly.Memory({ initial: 1 });
    const api = createRuneStorageImports(() => memory, complete, host);
    const operation = (op, key, value = '') => {
        const put = (pos, str) => {
            const bytes = new TextEncoder().encode(str);
            new Uint8Array(memory.buffer).set(bytes, pos);
            return bytes.length;
        };
        const status = api.storageOp(op, 128, put(128, key), 512, put(512, value), 4);
        const length = new DataView(memory.buffer).getUint32(4, true);
        return {status, length};
    };
    const read = length => {
        assert.equal(api.storageRead(1024, length), 1);
        const value = new TextDecoder('utf-8', { ignoreBOM: true })
            .decode(new Uint8Array(memory.buffer, 1024, length));
        assert.equal(api.storageRead(1024, length), 0);
        return value;
    };
    return {...api, operation, read, memory};
}

test('localStorage is UTF-8 exact and the read snapshot survives memory growth', () => {
    const map = new Map();
    const host = {localStorage: {
        getItem: key => map.get(key) ?? null,
        setItem: (key, value) => map.set(key, value),
        removeItem: key => map.delete(key),
    }};
    const {operation, memory, read} = bridge(host);
    const key = '\uFEFFprefs\0β';
    const value = '\uFEFFhéllo 🐉\0';
    assert.deepEqual(operation(0, key), {status: 0, length: 0});
    assert.equal(operation(1, key, value).status, 0);
    assert.equal(map.get(key), value);
    const {status, length} = operation(0, key);
    assert.equal(status, 1);
    map.set(key, '');
    memory.grow(1);
    assert.equal(read(length), value);
    assert.deepEqual(operation(0, key), {status: 1, length: 0});
    assert.equal(read(0), '');
    assert.equal(operation(2, key).status, 0);
    assert.equal(map.size, 0);
});

test('DOM name takes precedence over legacy codes and blocked access can recover', () => {
    for (const [error, expected] of [
        [{name: 'SecurityError', code: 22, message: 'denied'}, -3],
        [{name: 'QuotaExceededError', code: 18}, -2],
        [{name: 'NS_ERROR_DOM_QUOTA_REACHED'}, -2],
        [{code: 18}, -3],
        [{code: 22}, -2],
        [{code: 1014}, -2],
        [new Error('transient'), -1],
    ]) {
        let denied = true;
        const host = {get localStorage() {
            if (denied) throw error;
            return {getItem: () => 'ok'};
        }};
        const {operation, read} = bridge(host);
        const result = operation(0, 'key');
        assert.equal(result.status, expected);
        assert.ok(read(result.length).length > 0);
        denied = false;
        assert.equal(read(operation(0, 'key').length), 'ok');
    }
    const {operation, read} = bridge({});
    assert.equal(read(operation(0, 'key').length), 'no localStorage');
});

test('origin storage distinguishes denied, rejected and unavailable requests', async () => {
    const answers = new Map();
    let resolvePersist;
    const storage = {
        persist() { return new Promise(resolve => { resolvePersist = resolve; }); },
        persisted() { return Promise.reject(new Error('no permission')); },
        estimate() { return Promise.resolve({usage: 1.75, quota: -1}); },
    };
    const {storageRequest} = bridge({navigator: {storage}}, (token, ...values) => answers.set(token, values));
    assert.equal(storageRequest(0, 5), 1);
    assert.equal(typeof resolvePersist, 'function');
    assert.equal(storageRequest(1, 8), 1);
    assert.equal(storageRequest(2, 9), 1);
    assert.equal(storageRequest(3, 10), 0);
    assert.equal(bridge({}, () => {}).storageRequest(0, 11), 0);
    assert.equal(bridge({get navigator() { throw Error('blocked'); }}, () => {}).storageRequest(0, 12), 0);
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(answers.get(9), [2, 1.75, NaN]);
    assert.deepEqual(answers.get(8), [-1, NaN, NaN]);
    assert.equal(answers.has(5), false);
    resolvePersist(false);
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(answers.get(5), [0, NaN, NaN]);
    assert.equal(answers.size, 3);
});
