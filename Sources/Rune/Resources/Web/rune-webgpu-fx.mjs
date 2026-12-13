// RuneFX keeps the effect packing and stable-fluids clocks in Swift.
// This mirrors the wgpu bindings in rune-fx/src/{pipes,blur,sim/gpu}.rs.
import { retireGPU } from './rune-webgpu-owned.mjs';

const kinds = ['glow', 'pulse', 'electric', 'fire', 'distort', 'motion', 'extras', 'fill'];
export const effectShaders = ['clip', ...['common', ...kinds, 'mip', 'blur', 'firesim'].map(s => 'fx-' + s)];

function effectLayout(d) {
    const f = GPUShaderStage.FRAGMENT, both = f | GPUShaderStage.VERTEX;
    const first = d.createBindGroupLayout({entries: [
        {binding: 0, visibility: both, buffer: {type: 'uniform'}},
        {binding: 1, visibility: both, buffer: {type: 'read-only-storage'}},
        {binding: 2, visibility: f, buffer: {type: 'read-only-storage'}}
    ]});
    const second = d.createBindGroupLayout({entries: [
        ...[0, 1, 3].map(binding => ({binding, visibility: f, texture: {}})),
        {binding: 2, visibility: f, sampler: {}},
        {binding: 4, visibility: f, buffer: {type: 'uniform'}}
    ]});
    return d.createPipelineLayout({bindGroupLayouts: [first, second]});
}

function simulationLayout(d) {
    const visibility = GPUShaderStage.COMPUTE;
    const group = d.createBindGroupLayout({entries: [
        {binding: 0, visibility, buffer: {type: 'uniform'}},
        ...[1, 4, 5].map(binding => ({binding, visibility, texture: {sampleType: 'unfilterable-float'}})),
        {binding: 3, visibility, storageTexture: {format: 'rgba16float'}},
        {binding: 6, visibility, storageTexture: {format: 'r32float'}}
    ]});
    return d.createPipelineLayout({bindGroupLayouts: [group]});
}

export class DemoEffects {
    constructor(renderer) {
        this.r = renderer;
        this.sampler = renderer.device.createSampler({magFilter: 'linear', minFilter: 'linear', mipmapFilter: 'linear'});
        this.grids = new Map();
    }

    pipeline(kind, format, screen) {
        const r = this.r;
        const name = 'fx-' + kinds[kind];
        return r.pipeline(name + '/' + format + Number(screen), () => {
            const module = r.module(name, [r.sources.get('clip'), r.sources.get('fx-common'), r.sources.get(name)].join('\n'));
            const alpha = {srcFactor: 'one', dstFactor: 'one-minus-src-alpha'};
            const color = screen ? {srcFactor: 'one', dstFactor: 'one-minus-src'} : alpha;
            this.layout ??= effectLayout(r.device);
            return r.device.createRenderPipeline({label: 'Rune ' + name, layout: this.layout,
                vertex: {module, entryPoint: 'vs'}, primitive: {topology: 'triangle-strip'},
                fragment: {module, entryPoint: 'fs', targets: [{format, blend: {color, alpha}}]}});
        });
    }

    simulate(encoder, {u, f}) {
        const [id, reset, iterations] = u;
        const [w, h] = f.subarray(3, 5);
        const r = this.r;
        let grid = this.grids.get(id);
        if (!grid || w !== grid.w || h !== grid.h) {
            const names = [];
            const texture = (role, format) => {
                const name = 'fire ' + id + ' ' + role;
                names.push(name);
                return r.texture(name, w, h, format).view;
            };
            const state = [texture('X'), texture('Y')];
            const scalars = ['curl', 'divergence', 'p0', 'p1'].map(n => texture(n, 'r32float'));
            grid = {w, h, names, state, scalars, current: 0};
            this.grids.set(id, grid);
        }
        const [curl, div, p0, p1] = grid.scalars;
        this.simLayout ??= simulationLayout(r.device);
        const pipeline = name => r.pipeline('fire/' + name, () => r.device.createComputePipeline({
            label: 'Rune fire ' + name, layout: this.simLayout, compute: {module: r.module('fx-firesim'), entryPoint: name}
        }));
        const params = f.slice(3, 27);
        const pass = encoder.beginComputePass();
        for (let i = 27; i < f.length; ++i) {
            params[6] = f[i];
            params[7] = i === 27 ? reset : 0;
            const uniform = r.upload(params);
            const x = grid.state[grid.current], y = grid.state[grid.current ^ 1];
            const bind = (input, output, a, b, scalar) =>
                r.group(pipeline('curl'), 0, [uniform, input, null, output, a, b, scalar]);
            const run = (name, group) => {
                pass.setPipeline(pipeline(name));
                pass.setBindGroup(0, group);
                pass.dispatchWorkgroups(Math.ceil(w / 8), Math.ceil(h / 8));
            };
            const forces = bind(x, y, curl, div, p1);
            run('curl', bind(x, y, p1, div, curl));
            run('forces', forces);
            run('divergence', bind(y, x, curl, p0, div));
            const pressure = [bind(y, x, p0, div, p1), bind(y, x, p1, div, p0)];
            for (let j = 0; j < iterations; ++j) run('jacobi', pressure[j & 1]);
            run('project', bind(y, x, iterations & 1 ? p1 : p0, div, curl));
            run('advect', forces);
            grid.current ^= 1;
        }
        pass.end();
    }

    prepare(encoder, {u}, scene) {
        const [count, flags, , active] = u;
        const r = this.r;
        const ids = u.subarray(4, 4 + active);
        for (const [id, grid] of this.grids) if (!ids.includes(id)) {
            for (const name of grid.names) {
                retireGPU(r.textures.get(name).texture);
                r.textures.delete(name);
            }
            this.grids.delete(id);
        }
        if (!count) return;
        const first = 4 + active, tables = first + count * 64;
        this.instances = r.storage(u.subarray(first, tables));
        this.tables = r.storage(u.subarray(tables));
        this.flags = flags;
        this.stops = scene.fadeStops ?? [0, 0];
        this.source = r.driver.emptyPageView;
        if (flags & 1) {
            const {width, height} = r.root;
            const levels = Math.min(7, 1 + Math.floor(Math.log2(Math.max(width, height))));
            const mask = r.texture('mask', width, height, 'rgba16float', 1, levels);
            encoder.copyTextureToTexture({texture: r.plane(3).texture}, {texture: mask.texture}, [width, height]);
            for (let i = 1; i < levels; ++i) {
                r.fullscreen(encoder, 'fx-mip', 'fs', mask.mips[i], mask.format, [mask.mips[i - 1], this.sampler]);
            }
            this.source = mask.view;
        } else if (flags & 2) this.source = r.plane(3).view;
    }

    blur(encoder, backdrop, sigma, instance) {
        const r = this.r;
        const w = Math.ceil(r.root.width / 2), h = Math.ceil(r.root.height / 2);
        const levels = Math.min(6, 1 + Math.floor(Math.log2(Math.max(w, h))));
        if (levels < 2) return backdrop;
        const down = r.texture('blur down', w, h, 'rgba16float', 1, levels);
        const up = r.texture('blur up', w, h, 'rgba16float', 1, levels);
        const level = Math.min(Math.log2(Math.max(1, sigma / 2)), levels - 1);
        const n = Math.max(1, Math.ceil(level));
        const weight = level - n + 1;
        for (let i = 0; i <= n; ++i) {
            const input = i ? down.mips[i - 1] : backdrop;
            r.fullscreen(encoder, 'fx-blur', 'fs_down', down.mips[i], down.format, [input, null, this.sampler]);
        }
        for (let i = n - 1; i >= 0; --i) {
            const last = i + 1 === n;
            const input = (last ? down : up).mips[i + 1];
            const uniform = r.upload(new Float32Array([last ? weight : 1, 0, 0, 0]));
            r.fullscreen(encoder, 'fx-blur', 'fs_up', up.mips[i], up.format, [input, down.mips[i], this.sampler, uniform]);
        }
        // Inst.xf signals that the pyramid is available and how much of
        // the local filter it should replace for very small frost radii.
        r.device.queue.writeBuffer(this.instances.buffer, instance * 256 + 13 * 16,
            new Float32Array([1, Math.min(sigma / 3, 1), 0, 0]));
        return up.mips[0];
    }

    draw(encoder, {u, f}, site) {
        const [, instance, kind, flags, gridID] = u;
        const r = this.r;
        const {width, height, view, format} = site ?? r.plane(0);
        const [x, y] = site?.origin ?? [0, 0];
        const empty = r.driver.emptyPageView;
        let backdrop = site?.backdrop;
        if (flags & 1 && !site) {
            const snapshot = r.plane(1);
            encoder.copyTextureToTexture({texture: r.plane(0).texture}, {texture: snapshot.texture}, [width, height]);
            backdrop = snapshot.view;
        }
        const blurred = backdrop && f[5] > 0 ? this.blur(encoder, backdrop, f[5], instance) : empty;
        let source = flags & 8 ? this.source : empty;
        if (flags & 16) {
            const grid = this.grids.get(gridID);
            if (!grid) throw Error('Missing Rune fire grid');
            source = grid.state[grid.current];
        }
        const pipeline = this.pipeline(kind, format, !!(flags & 4));
        const globals = r.upload(new Float32Array([r.root.width, r.root.height, Number(!!(this.flags & 4)),
            Number(!!(this.flags & 8)), x, y, width, height]));
        const encoding = r.upload(new Float32Array([Number(!!(flags & 2)), Number(!!backdrop), ...this.stops]));
        const pass = encoder.beginRenderPass({colorAttachments: [{view, loadOp: 'load', storeOp: 'store'}]});
        pass.setPipeline(pipeline);
        pass.setBindGroup(0, r.group(pipeline, 0, [globals, this.instances, this.tables]));
        pass.setBindGroup(1, r.group(pipeline, 1, [backdrop ?? empty, source, this.sampler, blurred, encoding]));
        if (site) pass.setScissorRect(...site.scissor);
        pass.draw(4, 1, 0, instance);
        pass.end();
        return true;
    }
}
