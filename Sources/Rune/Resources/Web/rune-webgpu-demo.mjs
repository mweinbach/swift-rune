// Swift records ordered calls to DemoPasses. WebGPU owns only the resources
// and the command encoding. Ordinary Rune applications never import this file.
import { forEachAtlasPageRun } from './rune-web-packet.mjs';
import { retireGPU } from './rune-webgpu-owned.mjs';
import { DemoEffects, effectShaders } from './rune-webgpu-fx.mjs';
import { light, lightShaders } from './rune-webgpu-light.mjs';

const paint = 1, combine = 2, lighting = 3, simulate = 4, prepare = 5, effect = 6;
const output = 5;
const requireFrame = condition => {
    if (!condition) throw Error('Invalid Rune demo frame');
};

// Keep integer and float aliases of the packet. In particular, converting
// packed fade words to JS numbers and back can canonicalize NaN payloads.
export function demoFrame(memory, pointer, width, height) {
    requireFrame(!(pointer % 4) && pointer >= 0 && pointer + 20 <= memory.byteLength);
    const [length, version, inline, w, h] = new Uint32Array(memory, pointer, 5);
    requireFrame(length >= 5 && pointer + length * 4 <= memory.byteLength &&
        version === 0x314d4452 && inline <= 1 && w === width && h === height);
    const words = new Uint32Array(memory, pointer, length);
    const floats = new Float32Array(memory, pointer, length);
    const commands = [];
    let available = 0;
    for (let i = 5; i < length;) {
        const op = words[i++], count = words[i++];
        requireFrame(i + count <= length && (!inline || op >= simulate));
        const u = words.subarray(i, i + count);
        const f = floats.subarray(i, i + count);
        switch (op) {
            case paint:
                requireFrame(count >= 6 && (count - 6) % 32 === 0 && u[0] < output && u[1] <= 1);
                break;
            case combine:
                requireFrame(count === 9 && u[0] <= 5 && u[1] < output && u[2] < output && u[3] <= output &&
                    u[1] !== u[3] && u[2] !== u[3]);
                break;
            case lighting:
                requireFrame(count >= 39 && u[0] < output && u[1] < output && u[2] <= output &&
                    u[15] * 24 + u[16] * 16 + 39 === count && u[16] <= 8 && u[17] <= 8 &&
                    f[3] === width && f[4] === height && f[5] === Math.ceil(w / 2) && f[6] === Math.ceil(h / 2) &&
                    f[7] === Math.ceil(w / 128) * 16 && f[8] === Math.ceil(h / 128) * 16);
                break;
            case simulate:
                requireFrame(count >= 27 && u[2] <= 64 && Number.isInteger(f[3]) && Number.isInteger(f[4]) &&
                    f[3] > 0 && f[4] > 0);
                break;
            case prepare:
                requireFrame(count >= 4 && u[0] * 64 + u[2] * 4 + u[3] + 4 === count);
                available = u[0];
                break;
            case effect:
                requireFrame(count === 6 && u[1] < available && u[2] < 8 && Number.isFinite(f[5]) && f[5] >= 0);
                break;
            default: requireFrame(false);
        }
        commands.push({op, u, f});
        i += count;
    }
    return {inline, commands};
}

export async function createDemo(driver, source) {
    const names = ['demo', ...effectShaders, ...lightShaders];
    const sources = new Map(await Promise.all(names.map(async name => {
        const file = name === 'demo' ? 'webgpu-demo' : name;
        return [name, await source('rune-' + file + '.wgsl')];
    })));
    return new DemoRenderer(driver, sources);
}

// Keep the pipeline cache device-local. Textures are named by their roles
// in the graph, buffers by their upload order within that frame. Two passes
// sharing an encoder may never overwrite each other's queue.writeBuffer.
class DemoRenderer {
    constructor(driver, sources) {
        this.driver = driver;
        this.device = driver.device;
        this.sources = sources;
        this.pipelines = new Map();
        this.modules = new Map();
        this.buffers = new Map();
        this.textures = new Map();
        this.fx = new DemoEffects(this);
    }

    dispose() {
        for (const slots of this.buffers.values()) {
            for (const buffer of slots) retireGPU(buffer);
        }
        for (const t of this.textures.values()) retireGPU(t.texture);
        this.buffers.clear();
        this.textures.clear();
        this.pipelines.clear();
        this.modules.clear();
    }

    module(name, code) {
        if (!this.modules.has(name)) {
            this.modules.set(name, this.device.createShaderModule({label: 'Rune ' + name, code: code ?? this.sources.get(name)}));
        }
        return this.modules.get(name);
    }

    pipeline(key, make) {
        if (!this.pipelines.has(key)) this.pipelines.set(key, make());
        return this.pipelines.get(key);
    }

    // One 2D view per level/slice group, with the default view for sampling.
    texture(name, width, height, format = 'rgba16float', layers = 1, levels = 1) {
        const t = this.textures.get(name);
        if (t?.width === width && t.height === height && t.format === format &&
            t.layers === layers && t.levels === levels) return t;
        if (width > this.driver.maxSize || height > this.driver.maxSize) throw Error('Rune demo texture exceeds device limits');
        const usage = GPUTextureUsage;
        const texture = this.device.createTexture({label: 'Rune ' + name, format, size: [width, height, layers],
            mipLevelCount: levels, usage: usage.RENDER_ATTACHMENT | usage.TEXTURE_BINDING | usage.STORAGE_BINDING |
                usage.COPY_SRC | usage.COPY_DST});
        const value = {width, height, format, layers, levels, texture, view: texture.createView(), x: 0, y: 0};
        if (levels > 1) value.mips = Array.from({length: levels}, (_, baseMipLevel) =>
            texture.createView({baseMipLevel, mipLevelCount: 1}));
        this.textures.set(name, value);
        if (t) retireGPU(t.texture);
        return value;
    }

    plane(index) {
        return index === output ? this.root : this.texture('demo plane ' + index, this.root.width, this.root.height);
    }

    upload(data, usage = GPUBufferUsage.UNIFORM) {
        const n = this.slots.get(usage) ?? 0;
        this.slots.set(usage, n + 1);
        if (!this.buffers.has(usage)) this.buffers.set(usage, []);
        const pool = this.buffers.get(usage);
        const size = data.byteLength;
        if (!size || size > this.device.limits.maxBufferSize) throw Error('Invalid Rune demo upload size');
        if (!pool[n] || pool[n].size < size) {
            if (pool[n]) retireGPU(pool[n]);
            pool[n] = this.device.createBuffer({label: 'Rune demo upload', size: 2 ** Math.ceil(Math.log2(size)),
                usage: usage | GPUBufferUsage.COPY_DST});
        }
        const buffer = pool[n];
        this.device.queue.writeBuffer(buffer, 0, data);
        return {buffer, size};
    }

    storage(words, minimum = 4) {
        return this.upload(words.length ? words : new Uint32Array(minimum), GPUBufferUsage.STORAGE);
    }

    group(pipeline, index, resources) {
        const entries = [];
        resources.forEach((resource, binding) => {
            if (resource) entries.push({binding, resource});
        });
        return this.device.createBindGroup({layout: pipeline.getBindGroupLayout(index), entries});
    }

    // All full-screen draw passes use one triangle. The FX and surface
    // passes supply their own instanced triangle strip pipelines.
    fullscreen(encoder, name, entryPoint, view, format, resources, loadOp = 'clear') {
        const pipeline = this.pipeline(name + '/' + entryPoint + '/' + format, () => {
            const module = this.module(name);
            return this.device.createRenderPipeline({label: 'Rune ' + name + ' ' + entryPoint, layout: 'auto',
                vertex: {module, entryPoint: 'vs'}, fragment: {module, entryPoint, targets: [{format}]}});
        });
        const pass = encoder.beginRenderPass({colorAttachments: [{view, loadOp, storeOp: 'store', clearValue: [0, 0, 0, 0]}]});
        pass.setPipeline(pipeline);
        pass.setBindGroup(0, this.group(pipeline, 0, resources));
        pass.draw(3);
        pass.end();
    }

    paint(encoder, scene, {u, f}) {
        const target = this.plane(u[0]);
        if (u[1]) encoder.beginRenderPass({colorAttachments: [{view: target.view, loadOp: 'clear',
            clearValue: f.subarray(2, 6), storeOp: 'store'}]}).end();
        if (u.length === 6) return;
        const vertices = f.subarray(6);
        const {buffer} = this.upload(vertices, GPUBufferUsage.VERTEX);
        const driver = this.driver;
        // Paint the exact flattened stream, including atlas page breaks.
        // The normal UI upload may have compacted/reordered glyphs.
        forEachAtlasPageRun(vertices, 0, vertices.length / 32, driver.imagePages.length, driver.glyphPages.length,
            (start, count, image, glyph) => driver.drawInstances(encoder, start, count, target, 0, false, scene,
                undefined, image, glyph, undefined, undefined, buffer));
    }

    combine(encoder, {u, f}) {
        const [op, source, destination, target] = u;
        const {view, format} = this.plane(target);
        const srgb = format.endsWith('-srgb') || format === 'rgba16float';
        const params = new Float32Array([...f.subarray(5), op, Number(srgb), f[4], 0]);
        this.fullscreen(encoder, 'demo', 'fs', view, format, [this.plane(source).view,
            this.plane(destination).view, this.upload(params)], op === 3 || op === 4 ? 'load' : 'clear');
    }

    render(encoder, scene, root, memory, pointer) {
        const {inline, commands} = demoFrame(memory, pointer, root.width, root.height);
        this.slots = new Map();
        this.root = root;
        const slots = new Map();
        const {driver, fx} = this;
        const previous = driver.drawGPUEffect;
        try {
            for (const cmd of commands) {
                switch (cmd.op) {
                    case paint: this.paint(encoder, scene, cmd); break;
                    case combine: this.combine(encoder, cmd); break;
                    case lighting: light(this, encoder, cmd); break;
                    case simulate: fx.simulate(encoder, cmd); break;
                    case prepare: fx.prepare(encoder, cmd, scene); break;
                    case effect:
                        if (inline) slots.set(cmd.u[0], cmd);
                        else fx.draw(encoder, cmd);
                        break;
                }
            }
            if (inline) {
                driver.drawGPUEffect = site => {
                    const cmd = slots.get(site.instanceIndex);
                    return cmd ? fx.draw(encoder, cmd, site) : previous?.(site) ?? false;
                };
                driver.frameRenderer.render(encoder, scene, root, 0);
            }
        } finally {
            driver.drawGPUEffect = previous;
            this.root = null;
        }
    }
}
