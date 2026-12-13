// RuneShaderUniforms has two adjacent uint32 fields. Preserve their bit
// patterns while converting from global element origin to this layer's
// clipped render target. Retained cycle packets can replay at another crop.
export function elementShaderUniforms(placement, target, images) {
    // A legacy placement may now refer to a four-texture prelude.
    const expanded = placement.spec?.wgsl?.includes('var t_tex0:');
    const bytes = new Uint32Array(expanded ? 124 : placement.words.length);
    bytes.set(placement.words);
    if (placement.pages) {
        for (let slot = 0; slot < 4; ++slot) {
            const offset = 76 + slot * 12;
            const image = images?.[placement.pages[slot]];
            if (!image) bytes.fill(0, offset, offset + 12);
            else if (image.folded) bytes[offset + 11] = image.width;
        }
    }
    const values = new Float32Array(bytes.buffer);
    values[4] += target.x;
    values[5] += target.y;
    values[6] = target.width;
    values[7] = target.height;
    return bytes;
}

// A checking or rejected program leaves this element unshaded. While it
// is checking, ancestors cannot admit that provisional image to LayerCache.
// Retain failures so invalid WGSL does not schedule a wake on every draw.
const limit = 64;
class ShaderCache {
    constructor(driver, entries) {
        this.driver = driver;
        this.entries = entries;
        this.disposed = false;
        this.pending = new Set();
        this.reported = new WeakSet();
        this.pinned = new Set();
    }

    beginFrame() { this.pinned.clear(); }

    // Visible draws get first choice of slots. Reuse their pipeline and
    // completion wake if a prewarm request names the same shader.
    prewarm(specs, format) {
        for (const spec of specs) this.request(spec, format);
    }

    request(spec, format) {
        const key = format + '/' + spec.key;
        const entries = this.entries;
        let program = entries.get(key);
        if (program && (program.entry !== spec.entry || program.source !== this.source(spec))) {
            // Treat a colliding hash as an uncached failure, never run a
            // program compiled for an unrelated element.
            return null;
        }
        if (program) entries.delete(key);
        else {
            if (entries.size >= limit) {
                let evicted = false;
                for (const [id, previous] of entries) {
                    if (previous.checking || this.pinned.has(id)) continue;
                    entries.delete(id);
                    this.release(previous);
                    evicted = true;
                    break;
                }
                if (!evicted) return null;
            }
            program = {entry: spec.entry, source: this.source(spec)};
            const reject = error => {
                if (!this.disposed) console.warn('Rune element shader ' + spec.entry + ': ' + error.message);
            };
            try {
                const result = this.compile(spec, format, program);
                if (result?.then) {
                    program.checking = result.then(ready => { program.ready = ready; }, reject)
                        .finally(() => { program.checking = null; });
                } else program.ready = result;
            } catch (error) {
                reject(error);
            }
        }
        entries.set(key, program);
        this.pinned.add(key);
        const promise = program.checking;
        if (!this.reported.has(program)) {
            this.reported.add(program);
            const settle = () => {
                if (promise) this.pending.delete(promise);
                if (!this.disposed && entries.get(key) === program) {
                    this.driver.onElementShaderSettled?.(spec.key, program.ready ? 1 : 2);
                }
            };
            if (promise) {
                this.pending.add(promise);
                promise.then(settle);
            } else {
                // A sibling may already have linked it. Report after the
                // current draw, outside a potentially borrowed WASM frame.
                queueMicrotask(settle);
            }
        }
        return program;
    }

    wait() { return Promise.all(this.pending); }

    release() {}

    dispose() {
        this.disposed = true;
        this.pending.clear();
        this.pinned.clear();
    }
}

export class WebGLElementShaders extends ShaderCache {
    constructor(driver, vertex, startProgram, finishProgram) {
        super(driver, new Map());
        this.vertex = vertex;
        this.start = startProgram;
        this.finish = finishProgram;
        this.parallel = driver.gl.getExtension('KHR_parallel_shader_compile');
    }

    source(spec) { return spec.glsl; }

    compile(spec, format, program) {
        if (!spec.glsl) return null;
        const gl = this.driver.gl;
        const pending = this.start(gl, this.vertex, '#define RUNE_WEBGL 1\nprecision highp sampler2D;\n' + spec.glsl);
        const finish = () => {
            program.linking = null;
            const ready = this.finish(gl, pending);
            const index = gl.getUniformBlockIndex(ready.program, 'RuneShaderBlock');
            if (index !== gl.INVALID_INDEX) gl.uniformBlockBinding(ready.program, index, 0);
            return ready;
        };
        if (!this.parallel) return finish();
        program.linking = pending;
        return new Promise((resolve, reject) => {
            const poll = () => {
                try {
                    if (this.disposed || gl.isContextLost()) { resolve(null); return; }
                    if (gl.getProgramParameter(pending.program, this.parallel.COMPLETION_STATUS_KHR)) {
                        resolve(finish());
                    } else setTimeout(poll, 10);
                } catch (error) { reject(error); }
            };
            setTimeout(poll, 0);
        });
    }

    run(group) {
        const driver = this.driver, gl = driver.gl, source = group.target;
        const program = this.request(group.shader.spec, source.format);
        if (!program?.ready) {
            if (program?.checking) group.pending = true;
            return source;
        }
        const {x, y, width, height, format} = source;
        const shaded = driver.target(x, y, width, height, format);
        gl.bindFramebuffer(gl.FRAMEBUFFER, shaded.fbo);
        gl.viewport(0, 0, width, height);
        gl.disable(gl.BLEND);
        gl.disable(gl.SCISSOR_TEST);
        gl.clearColor(0, 0, 0, 0);
        gl.clear(gl.COLOR_BUFFER_BIT);
        gl.bindVertexArray(driver.fullscreenVAO);
        gl.useProgram(program.ready.program);
        this.buffer ??= gl.createBuffer();
        gl.bindBuffer(gl.UNIFORM_BUFFER, this.buffer);
        gl.bufferData(gl.UNIFORM_BUFFER, elementShaderUniforms(group.shader, source, driver.imagePages), gl.STREAM_DRAW);
        gl.bindBufferBase(gl.UNIFORM_BUFFER, 0, this.buffer);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, source.texture);
        gl.uniform1i(program.ready.uniforms.t_src ?? null, 0);
        for (let i = 0; i < 4; ++i) {
            const location = gl.getUniformLocation(program.ready.program, 't_tex' + i);
            if (location == null) continue;
            const image = driver.imagePages?.[group.shader.pages?.[i]] ?? driver.emptyImage;
            gl.activeTexture(gl.TEXTURE0 + 1 + i);
            gl.bindTexture(gl.TEXTURE_2D, image.texture);
            gl.uniform1i(location, 1 + i);
        }
        gl.activeTexture(gl.TEXTURE0);
        gl.drawArrays(gl.TRIANGLES, 0, 3);
        return shaded;
    }

    release(program) {
        const gl = this.driver.gl;
        if (program.ready) gl.deleteProgram(program.ready.program);
        if (program.linking) {
            for (const shader of program.linking.shaders) gl.deleteShader(shader);
            gl.deleteProgram(program.linking.program);
        }
    }

    dispose() {
        super.dispose();
        for (const program of this.entries.values()) this.release(program);
        this.entries.clear();
        if (this.buffer) this.driver.gl.deleteBuffer(this.buffer);
    }
}

// Sibling canvases using one device share compilation and validation. Each
// renderer still owns its own transient targets, uniforms and wake callback.
const sharedPipelines = new WeakMap();
export class WebGPUElementShaders extends ShaderCache {
    constructor(driver) {
        const device = driver.device;
        let entries = sharedPipelines.get(device);
        if (!entries) sharedPipelines.set(device, entries = new Map());
        super(driver, entries);
    }

    source(spec) { return spec.wgsl; }

    async compile(spec, format) {
        const {device} = this.driver;
        const label = 'Rune element shader ' + spec.entry;
        const {FRAGMENT, VERTEX} = GPUShaderStage;
        // Pop before yielding. Other rendering may occur on the same device
        // during this compile and must keep its own validation scope.
        device.pushErrorScope('validation');
        let pipeline, validation;
        try {
            const module = device.createShaderModule({label, code: spec.wgsl});
            const extended = spec.wgsl.includes('var t_tex0:');
            const bindings = device.createBindGroupLayout({label, entries: [
                {binding: 0, visibility: FRAGMENT, texture: {sampleType: 'float'}},
                {binding: 1, visibility: FRAGMENT, sampler: {type: 'filtering'}},
                {binding: 2, visibility: VERTEX | FRAGMENT, buffer: {type: 'uniform', minBindingSize: extended ? 496 : 304}},
                ...(extended ? [3, 4, 5, 6].map(binding =>
                    ({binding, visibility: FRAGMENT, texture: {sampleType: 'float'}})) : [])
            ]});
            const layout = device.createPipelineLayout({label, bindGroupLayouts: [bindings]});
            const descriptor = {label, layout,
                vertex: {module, entryPoint: 'rune_vs_main'},
                fragment: {module, entryPoint: spec.entry, targets: [{format}]}};
            pipeline = device.createRenderPipelineAsync
                ? device.createRenderPipelineAsync(descriptor) : device.createRenderPipeline(descriptor);
        } catch (error) {
            pipeline = Promise.reject(error);
        } finally {
            validation = device.popErrorScope();
        }
        const [ready, error] = await Promise.all([pipeline, validation]);
        if (error) throw Error(error.message);
        return ready;
    }

    run(frame, encoder, group) {
        const source = group.target;
        const program = this.request(group.shader.spec, source.format);
        if (!program?.ready) {
            if (program?.checking) group.pending = true;
            return source;
        }
        const {x, y, width, height, format} = source;
        const shaded = frame.target(x, y, width, height, format);
        const bindings = frame.device.createBindGroup({
            layout: program.ready.getBindGroupLayout(0),
            entries: [
                {binding: 0, resource: source.view},
                {binding: 1, resource: this.driver.sampler},
                {binding: 2, resource: frame.uniform(elementShaderUniforms(group.shader, source, this.driver.imagePages))},
                ...(group.shader.spec.wgsl.includes('var t_tex0:') ? [0, 1, 2, 3].map(i =>
                    ({binding: i + 3, resource: this.driver.imagePages?.[group.shader.pages?.[i]]?.view
                        ?? this.driver.emptyPageView})) : [])
            ]
        });
        const pass = encoder.beginRenderPass({label: 'Rune element shader', colorAttachments: [{
            view: shaded.view, clearValue: [0, 0, 0, 0], loadOp: 'clear', storeOp: 'store'
        }]});
        pass.setPipeline(program.ready);
        pass.setBindGroup(0, bindings);
        pass.draw(3);
        pass.end();
        return shaded;
    }
}
