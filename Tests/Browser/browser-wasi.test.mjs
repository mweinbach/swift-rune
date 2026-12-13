import test from 'node:test';
import assert from 'node:assert/strict';
import {createRuneWasi} from '../../Sources/Rune/Resources/Web/rune-web-wasi.mjs';

function reactor(program = 'demo') {
    const memory = new WebAssembly.Memory({initial: 2});
    const host = createRuneWasi(program);
    let initialized = false;
    host.initialize({exports: {memory, _initialize() {
        initialized = true;
        assert.equal(host.wasiImport.args_sizes_get(0, 4), 0);
    }}});
    assert.ok(initialized);
    return {api: host.wasiImport, memory};
}

test('standalone WASI supplies one UTF-8 program name and no environment or filesystem', () => {
    const {api, memory} = reactor('Rune Δ');
    const data = new DataView(memory.buffer);
    assert.equal(data.getUint32(0, true), 1);
    const bytes = new TextEncoder().encode('Rune Δ\0');
    assert.equal(data.getUint32(4, true), bytes.length);
    assert.equal(api.args_get(32, 64), 0);
    assert.equal(data.getUint32(32, true), 64);
    assert.deepEqual(new Uint8Array(memory.buffer, 64, bytes.length), bytes);
    assert.equal(api.environ_sizes_get(0, 4), 0);
    assert.equal(data.getBigUint64(0, true), 0n);
    assert.equal(api.fd_prestat_get(3, 0), 8);
    assert.equal(api.path_open(3), 8);
    assert.equal(api.fd_read(0, 0, 0, 32), 0);
    assert.equal(data.getUint32(32, true), 0);
    assert.equal(api.fd_fdstat_get(2, 32), 0);
    assert.equal(data.getUint8(32), 2);
    assert.equal(api.fd_read(2, 0, 0, 32), 8);
});

test('WASI clocks and random bytes use current memory after growth', () => {
    const {api, memory} = reactor();
    memory.grow(1);
    const data = new DataView(memory.buffer);
    assert.equal(api.clock_time_get(0, 0n, 0), 0);
    assert.ok(data.getBigUint64(0, true) > 1_000_000_000_000_000_000n);
    assert.equal(api.clock_time_get(1, 0n, 8), 0);
    assert.ok(data.getBigUint64(8, true) < data.getBigUint64(0, true));
    assert.equal(api.clock_time_get(99, 0n, 8), 28);
    assert.equal(api.random_get(65536, 65536 + 64), 0);
    assert.ok(new Uint8Array(memory.buffer, 131072, 64).some(Boolean));
    assert.equal(data.getUint8(131072 + 64), 0);
});

test('WASI keeps split UTF-8 and descriptor lifetime local to each reactor', t => {
    const output = [];
    t.mock.method(console, 'log', line => output.push(line));
    const {api, memory} = reactor();
    const retry = reactor().api;
    const bytes = new TextEncoder().encode('λ\nhello');
    new Uint8Array(memory.buffer, 128, bytes.length).set(bytes);
    new Uint32Array(memory.buffer, 16, 4).set([128, 1, 129, bytes.length - 1]);
    assert.equal(api.fd_write(1, 16, 2, 48), 0);
    assert.equal(new DataView(memory.buffer).getUint32(48, true), bytes.length);
    assert.deepEqual(output, ['λ']);
    assert.equal(api.fd_close(1), 0);
    assert.deepEqual(output, ['λ', 'hello']);
    assert.equal(api.fd_write(1, 16, 2, 48), 8);
    assert.equal(retry.fd_fdstat_get(1, 32), 0);
    assert.throws(() => api.proc_exit(17), /status 17/);
});
