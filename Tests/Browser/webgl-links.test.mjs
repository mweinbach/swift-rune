import assert from 'node:assert/strict';
import { test } from 'node:test';
import { linkWebGLPrograms, RuneWebGL } from '../../Sources/Rune/Resources/Web/rune-webgl.mjs';

const programs = { primitive: ['v', 'f'], layer: ['v', 'l'] };

function compiler(parallel = true) {
    const events = { allocated: 0, active: new Set(), links: [], checks: 0, compilerChecks: 0, waits: [], now: 0 };
    function make() {
        const handle = ++events.allocated;
        events.active.add(handle);
        return handle;
    }
    function remove(handle) { assert(events.active.delete(handle), 'each temporary should be freed exactly once'); }
    const gl = {
        LINK_STATUS: 1, ACTIVE_UNIFORMS: 2, COMPILE_STATUS: 3, VERTEX_SHADER: 4, FRAGMENT_SHADER: 5,
        getExtension(name) {
            assert.equal(name, 'KHR_parallel_shader_compile');
            return parallel ? { COMPLETION_STATUS_KHR: 6 } : null;
        },
        createProgram: make, createShader: make, shaderSource() {}, compileShader() {}, attachShader() {},
        linkProgram: handle => { events.links.push(handle); },
        deleteShader: remove, deleteProgram: remove, isContextLost: () => Boolean(events.lost),
        getProgramParameter(handle, key) {
            if (key === 6) { events.checks++; return this.ready(handle); }
            if (key === this.LINK_STATUS) {
                if (parallel) assert(this.ready(handle), 'early link query can block a browser turn');
                return handle !== events.rejected;
            }
            assert.equal(key, this.ACTIVE_UNIFORMS);
            return 0;
        },
        ready: () => true,
        getShaderParameter(_, name) {
            assert.equal(name, this.COMPILE_STATUS);
            events.compilerChecks++;
            return !events.badShader;
        },
        getShaderInfoLog: () => 'bad shader', getProgramInfoLog: () => 'bad link'
    };
    const options = {
        isAborted: () => events.aborted,
        now: () => events.now,
        wait: async delay => {
            events.waits.push(delay);
            events.now += delay;
            events.tick?.();
        }
    };
    return { gl, options, events };
}

test('submit the whole batch before polling, and deliver finished programs together', async () => {
    const { gl, options, events } = compiler();
    assert.deepEqual(await linkWebGLPrograms(gl, {}, options), {});
    assert.deepEqual(events.waits, []);
    gl.ready = program => program === 1 || events.now >= 16;
    events.tick = () => assert.deepEqual(events.links, [1, 4]);
    const result = await linkWebGLPrograms(gl, programs, options);
    assert.equal(events.checks, 4);
    assert.equal(events.compilerChecks, 0);
    assert.deepEqual(events.waits, [0, 8, 8]);
    assert.deepEqual([...events.active], [result.primitive.program, result.layer.program]);
});

test('a cold link can take over five seconds, and all batches have a new 60 second budget', async () => {
    const { gl, options, events } = compiler();
    events.tick = () => { if (!events.now) events.now = 59990; };
    gl.ready = () => events.now >= 60000;
    assert((await linkWebGLPrograms(gl, programs, options)).primitive);
    assert.deepEqual(events.waits, [0, 8, 2]);
    gl.ready = () => events.now >= 66500;
    assert((await linkWebGLPrograms(gl, programs, options)).primitive);
    assert(events.now >= 66500);
    assert.equal(events.compilerChecks, 0);
});

test('timeout bounds the last delay and releases both linked and pending objects', async () => {
    const { gl, options, events } = compiler();
    events.tick = () => { if (!events.now) events.now = 59990; };
    gl.ready = program => program === 1;
    await assert.rejects(linkWebGLPrograms(gl, programs, options), /timed out/);
    assert.deepEqual(events.waits, [0, 8, 2]);
    assert.equal(events.active.size, 0);
});

test('quit cancels submission and pending polls, context loss preempts a compile failure', async () => {
    const { gl, options, events } = compiler();
    events.aborted = true;
    assert.equal(await linkWebGLPrograms(gl, programs, options), null);
    assert.equal(events.allocated, 0);
    events.aborted = false;
    events.tick = () => { events.aborted = true; };
    assert.equal(await linkWebGLPrograms(gl, programs, options), null);
    assert.deepEqual(events.waits, [0]);
    assert.equal(events.active.size, 0);
    events.aborted = false;
    events.tick = () => { events.lost = true; };
    await assert.rejects(linkWebGLPrograms(gl, programs, options), /context lost/);
    assert.equal(events.checks, 0);
    assert.equal(events.active.size, 0);
});

test('submit, compile and link failure unwind the whole batch without synchronous polling', async () => {
    for (const failure of ['submit', 'compile', 'link']) {
        const { gl, options, events } = compiler(false);
        if (failure === 'submit') {
            const create = gl.createShader;
            gl.createShader = () => events.allocated === 5 ? null : create();
        } else {
            events.rejected = 4;
            events.badShader = failure === 'compile';
        }
        const message = { submit: /create Rune WebGL shader/, compile: /bad shader/, link: /bad link/ };
        await assert.rejects(linkWebGLPrograms(gl, programs, options), message[failure]);
        assert.deepEqual(events.waits, []);
        assert.equal(events.active.size, 0);
    }
});

test('a rejected Windfoil program leaves the classic renderer alive without resubmission', async () => {
    const { gl, options, events } = compiler();
    const live = await linkWebGLPrograms(gl, programs, options);
    const driver = Object.assign(Object.create(RuneWebGL.prototype), {
        gl, info: {}, outlineSupport: 0,
        outlineSources: { 'outline.frag': 'o', 'frame.vert': 'v', 'frame.frag': 'f' }, ...live,
    });
    events.rejected = 7;
    assert.equal(await driver.prepareOutlines(), false);
    assert.equal(await driver.prepareOutlines(), false);
    assert.equal(driver.outlineSupport, -1);
    assert.match(driver.info.outlineError, /bad link/);
    assert.deepEqual(events.links, [1, 4, 7]);
    assert.deepEqual([...events.active], [live.primitive.program, live.layer.program]);
});
