// WebGPU executor for WebGradePacket. Shader files, pass order and uniform
// blocks are shared with the Swift implementation. Keep importExternalTexture,
// draw and submit synchronous, since a video texture may expire on the next task.
const families = new Map([
    ['fs_blit', 'single'], ['fs_primary', 'single'], ['fs_cdl', 'single'],
    ['fs_grain', 'single'], ['fs_blur', 'single'], ['fs_wipe', 'dual'],
    ['fs_ingest', 'dual'], ['fs_custom', 'dual'], ['fs_external', 'external'],
    ['fs_lut_trilinear', 'lut'], ['fs_lut_tetrahedral', 'lut'],
]);
const formats = new Map([['rgba16float', 8], ['rgba8unorm', 4]]);
const uniformBytes = 80;

function packetValue(packet) {
    if (ArrayBuffer.isView(packet) || packet instanceof ArrayBuffer) packet = new TextDecoder().decode(packet);
    const plan = typeof packet === 'string' ? JSON.parse(packet) : packet;
    if (plan?.version !== 1 || !Number.isSafeInteger(plan.width) || !Number.isSafeInteger(plan.height) ||
        plan.width < 1 || plan.height < 1 || !Array.isArray(plan.passes) || plan.passes.length === 0) {
        throw Error('Invalid WebGradePacket');
    }
    return plan;
}

function limit(value, minimum = 1) {
    if (!Number.isSafeInteger(value) || value < 0) throw Error('Invalid grading resource limit');
    return Math.max(minimum, value);
}

function layout(device, family) {
    const linear = {sampler: {type: 'filtering'}};
    const view = {texture: {viewDimension: '2d', sampleType: 'float'}};
    let resources;
    switch (family) {
        case 'single': resources = [view, linear]; break;
        case 'dual': resources = [view, view, linear]; break;
        case 'external': resources = [{externalTexture: {}}, linear]; break;
        case 'lut': resources = [view, linear, {texture: {viewDimension: '3d', sampleType: 'float'}}, linear]; break;
    }
    const uniform = {buffer: {type: 'uniform', minBindingSize: uniformBytes}};
    const entries = [uniform, ...resources].map((item, binding) => ({binding, visibility: GPUShaderStage.FRAGMENT, ...item}));
    const group = device.createBindGroupLayout({label: 'Rune grade ' + family, entries});
    return {group, pipeline: device.createPipelineLayout({bindGroupLayouts: [group]})};
}

// Destroy evicted resources as soon as every command buffer that borrowed them
// has been submitted. The queue itself keeps submitted work alive. A resource
// may appear in multiple pending encoders and in multiple passes per encoder.
class GradeStorage {
    constructor(resource) {
        this.resource = resource;
        this.users = 0;
        this.retired = false;
    }

    retire() {
        this.retired = true;
        if (!this.users) {
            this.resource?.destroy();
            this.resource = null;
        }
    }
}

class GradeSubmission {
    constructor() { this.resources = new Set(); }

    borrow(storage) {
        if (this.resources.has(storage)) return;
        this.resources.add(storage);
        storage.users++;
    }

    release() {
        for (const storage of this.resources) {
            if (!--storage.users && storage.retired) storage.retire();
        }
        this.resources.clear();
    }
}

class TargetPool {
    constructor(device, format, budgetBytes, maxIdleFrames) {
        this.device = device;
        this.format = format;
        this.generation = 0;
        this.maxIdleFrames = limit(maxIdleFrames, 0);
        this.entries = new Set();
        this.stats = {allocatedBytes: 0, inUseBytes: 0, budgetBytes: limit(budgetBytes, 0),
            totalTextures: 0, acquisitions: 0, cacheHits: 0, allocations: 0, evictions: 0};
    }

    evict(item) {
        if (item.busy) throw Error('Grading target still active');
        this.entries.delete(item);
        item.storage.retire();
        this.stats.allocatedBytes -= item.bytes;
        this.stats.totalTextures--;
        this.stats.evictions++;
    }

    trim(target) {
        while (this.stats.allocatedBytes > target) {
            let victim;
            for (const item of this.entries) {
                if (!item.busy && (!victim || item.lastUsed < victim.lastUsed)) victim = item;
            }
            if (!victim) return;
            this.evict(victim);
        }
    }

    acquire(width, height, submission) {
        this.stats.acquisitions++;
        const bytes = width * height * formats.get(this.format);
        if (bytes + this.stats.inUseBytes > this.stats.budgetBytes) throw Error('Grading pool budget exceeded');
        let match;
        for (const item of this.entries) {
            if (!item.busy && item.width === width && item.height === height &&
                (!match || item.lastUsed > match.lastUsed)) match = item;
        }
        if (match) {
            this.stats.cacheHits++;
        } else {
            this.trim(this.stats.budgetBytes - bytes);
            const texture = this.device.createTexture({
                label: 'Rune grade intermediate', size: [width, height], format: this.format,
                usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.RENDER_ATTACHMENT,
            });
            try {
                match = {width, height, bytes, storage: new GradeStorage(texture), view: texture.createView()};
            } catch (error) {
                texture.destroy();
                throw error;
            }
            this.entries.add(match);
            this.stats.allocations++;
            this.stats.totalTextures++;
            this.stats.allocatedBytes += bytes;
        }
        submission.borrow(match.storage);
        match.busy = true;
        match.lastUsed = this.generation;
        this.stats.inUseBytes += bytes;
        return match.view;
    }

    release() {
        this.generation++;
        this.stats.inUseBytes = 0;
        for (const item of this.entries) {
            item.busy = false;
            if (this.generation - item.lastUsed > this.maxIdleFrames) this.evict(item);
        }
        this.trim(this.stats.budgetBytes);
    }
}

function cached(map, key, capacity, create, stats, evict) {
    if (map.has(key)) {
        const item = map.get(key);
        map.delete(key);
        map.set(key, item);
        if (stats) stats.hits++;
        return item;
    }
    const item = create();
    if (map.size >= capacity) {
        const oldest = map.keys().next().value;
        evict?.(map.get(oldest));
        map.delete(oldest);
        if (stats) stats.evictions++;
    }
    map.set(key, item);
    if (stats) {
        stats.compiles++;
        stats.cachedPipelines = map.size;
    }
    return item;
}

export class RuneWebGrade {
    static async create(device, config = {}) {
        const records = await Promise.all(['single', 'dual', 'lut', 'external'].map(async family => {
            const url = new URL('./rune-grade-' + family + '.wgsl', import.meta.url);
            const response = await fetch(url);
            if (!response.ok) throw Error('Rune grading shader ' + url + ' returned HTTP ' + response.status);
            return [family, await response.text()];
        }));
        return new RuneWebGrade(device, Object.fromEntries(records), config);
    }

    constructor(device, sources, {
        intermediateFormat = 'rgba16float', poolBudgetBytes = 192 * 1024 * 1024, maxIdleFrames = 60,
        maxCachedPipelines = 128, maxCachedLUTs = 16,
    } = {}) {
        if (!formats.has(intermediateFormat)) throw Error('Unsupported grading intermediate format');
        this.device = device;
        this.intermediateFormat = intermediateFormat;
        this.sources = sources;
        this.sampler = device.createSampler({minFilter: 'linear', magFilter: 'linear'});
        this.pool = new TargetPool(device, intermediateFormat, poolBudgetBytes, maxIdleFrames);
        this.maxCachedPipelines = limit(maxCachedPipelines);
        this.maxCachedLUTs = limit(maxCachedLUTs);
        this.pipelines = new Map();
        this.layouts = new Map();
        this.luts = new Map();
        this.pipelineStats = {cachedPipelines: 0, compiles: 0, hits: 0, evictions: 0};
    }

    get poolStats() {
        const stats = this.pool.stats;
        return {...stats, idleBytes: stats.allocatedBytes - stats.inUseBytes};
    }
    get cachedLUTCount() { return this.luts.size; }
    get residentLUTs() { return [...this.luts.keys()]; }
    clearPool() { this.pool.trim(0); }
    dispose() {
        this.clearPool();
        for (const item of this.luts.values()) item.storage.retire();
        this.luts.clear();
        this.layouts.clear();
        this.pipelines.clear();
        this.pipelineStats.cachedPipelines = 0;
    }
    setPoolBudgetBytes(bytes) {
        this.pool.stats.budgetBytes = limit(bytes, 0);
        this.pool.trim(bytes);
    }

    pipeline(pass, format) {
        const family = families.get(pass.entry);
        if (!family) throw Error('Unknown grading pass ' + pass.entry);
        const source = pass.entry === 'fs_custom' ? pass.wgsl : this.sources[family];
        if (!source) throw Error('Missing WGSL for ' + pass.entry);
        // WGSL includes custom defines and excludes dynamic parameter values.
        // Include it verbatim so caller-provided cache identifiers cannot alias.
        const key = format + '/' + pass.entry + (pass.entry === 'fs_custom' ? '/' + source : '');
        return cached(this.pipelines, key, this.maxCachedPipelines, () => {
            if (!this.layouts.has(family)) this.layouts.set(family, layout(this.device, family));
            const bind = this.layouts.get(family);
            const module = this.device.createShaderModule({label: pass.entry, code: source});
            const state = this.device.createRenderPipeline({
                label: 'Rune grading ' + pass.entry, layout: bind.pipeline,
                vertex: {module, entryPoint: 'vs_main'},
                fragment: {module, entryPoint: pass.entry, targets: [{format}]},
                primitive: {topology: 'triangle-list'},
            });
            return {state, group: bind.group, family};
        }, this.pipelineStats);
    }

    lut(key, tables, submission) {
        const item = cached(this.luts, key, this.maxCachedLUTs, () => {
            const table = tables?.[key];
            const bpp = formats.get(table?.format);
            if (!bpp || !Number.isInteger(table.size) || table.size < 2 || table.size > 65) {
                throw Error('Invalid or missing grading LUT ' + key);
            }
            const n = table.size;
            const bytes = typeof table.bytes === 'string'
                ? Uint8Array.from(atob(table.bytes), c => c.charCodeAt(0)) : table.bytes;
            if (!ArrayBuffer.isView(bytes) || bytes.byteLength !== n * n * n * bpp) throw Error('Invalid LUT payload');
            const texture = this.device.createTexture({
                label: 'Rune grade 3D LUT', dimension: '3d', size: [n, n, n], format: table.format,
                usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
            });
            try {
                this.device.queue.writeTexture({texture}, bytes, {bytesPerRow: n * bpp, rowsPerImage: n}, [n, n, n]);
                return {storage: new GradeStorage(texture), view: texture.createView({dimension: '3d'})};
            } catch (error) {
                texture.destroy();
                throw error;
            }
        }, undefined, old => old.storage.retire());
        submission?.borrow(item.storage);
        return item.view;
    }

    // A separate upload per invocation allows several chains to be encoded
    // before submit without overwriting an earlier pass's dynamic constants.
    uniforms(passes, submission) {
        const alignment = this.device.limits.minUniformBufferOffsetAlignment;
        const stride = Math.ceil(uniformBytes / alignment) * alignment;
        const size = stride * passes.length;
        if (size > this.device.limits.maxBufferSize) throw Error('Too many grading passes');
        const buffer = this.device.createBuffer({
            label: 'Rune grade uniforms', size, mappedAtCreation: true, usage: GPUBufferUsage.UNIFORM,
        });
        if (submission) {
            const storage = new GradeStorage(buffer);
            submission.borrow(storage);
            storage.retire();
        }
        try {
            const words = new Uint32Array(buffer.getMappedRange());
            for (const [index, pass] of passes.entries()) {
                if (pass.uniforms?.length !== 20) throw Error('Invalid grading uniform size');
                words.set(pass.uniforms, index * stride / 4);
            }
        } finally { buffer.unmap(); }
        return {buffer, stride};
    }

    // primary / secondary are {view}, {planes: [luma, chroma]} or {external}.
    // The output view must match the format and size provided by the caller.
    // When supplying an encoder, call report.submitted() after queue.submit
    // or after discarding the encoder. run() handles this automatically.
    encode(encoder, packet, resources) {
        const submission = new GradeSubmission();
        try {
            const report = this.encodePasses(encoder, packet, resources, submission);
            Object.defineProperty(report, 'submitted', {value: () => submission.release()});
            return report;
        } catch (error) {
            submission.release();
            throw error;
        }
    }

    encodePasses(encoder, packet, {primary, secondary, output, outputFormat = this.intermediateFormat}, submission) {
        const plan = packetValue(packet);
        const {width, height, passes, secondaryIngest} = plan;
        const limit = this.device.limits.maxTextureDimension2D;
        if (width > limit || height > limit) throw Error('Grading dimensions exceed WebGPU limits');
        if (!primary || !output || (plan.usesSecondary && !secondary)) throw Error('Missing grading input or output');
        const {buffer, stride} = this.uniforms(secondaryIngest ? [secondaryIngest, ...passes] : passes, submission);
        let drawn = 0;
        const draw = (pass, a, b, view, format) => {
            const {state, group, family} = this.pipeline(pass, format);
            const resources = [{buffer, offset: drawn * stride, size: uniformBytes}];
            const texture = a?.view ?? a?.planes?.[0];
            switch (family) {
                case 'single': resources.push(texture, this.sampler); break;
                case 'dual': {
                    const second = pass.entry === 'fs_ingest' ? a?.planes?.[1] : b?.view;
                    resources.push(texture, second ?? texture, this.sampler);
                    break;
                }
                case 'lut': resources.push(texture, this.sampler, this.lut(pass.lut, plan.luts, submission), this.sampler); break;
                case 'external': resources.push(a?.external, this.sampler); break;
            }
            if (resources.some(x => !x)) throw Error('Missing grading binding for ' + pass.entry);
            const entries = resources.map((resource, binding) => ({resource, binding}));
            const bindings = this.device.createBindGroup({layout: group, entries});
            const render = encoder.beginRenderPass({
                label: pass.entry, colorAttachments: [{view, loadOp: 'clear', storeOp: 'store'}],
            });
            render.setPipeline(state);
            render.setBindGroup(0, bindings);
            render.draw(3);
            render.end();
            drawn++;
        };
        try {
            const acquire = () => this.pool.acquire(width, height, submission);
            if (secondaryIngest) {
                const view = acquire();
                draw(secondaryIngest, secondary, null, view, this.intermediateFormat);
                secondary = {view};
            }
            const ping = Array.from({length: Math.min(2, passes.length - 1)}, acquire);
            for (const [index, pass] of passes.entries()) {
                const last = index + 1 === passes.length;
                const view = last ? output : ping[index % 2];
                draw(pass, primary, secondary, view, last ? outputFormat : this.intermediateFormat);
                primary = {view};
            }
        } finally { this.pool.release(); }
        return {passesExecuted: drawn, bypassed: plan.bypassed, intermediateFormat: this.intermediateFormat,
            poolStats: this.poolStats, pipelineStats: {...this.pipelineStats}};
    }

    run(packet, resources) {
        const encoder = this.device.createCommandEncoder({label: 'Rune grading'});
        const report = this.encode(encoder, packet, resources);
        try {
            this.device.queue.submit([encoder.finish()]);
            return report;
        } finally {
            report.submitted();
        }
    }

    // Accepts HTMLVideoElement and VideoFrame sources. Missing current
    // frames return null without encoding or submitting any work.
    runExternalSingleTurn(packet, {primary, secondary, colorSpace = 'srgb', ...resources}) {
        const plan = packetValue(packet);
        const pending = source => !source || (typeof source.readyState === 'number' && source.readyState < 2);
        if (pending(primary) || (secondary && pending(secondary))) return null;
        const wrap = source => ({external: this.device.importExternalTexture({source, colorSpace})});
        return this.run(plan, {...resources, primary: wrap(primary), secondary: secondary && wrap(secondary)});
    }
}
