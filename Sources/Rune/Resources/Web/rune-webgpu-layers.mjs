import { planBlurAtlas, drawBlurAtlas } from './rune-blur-atlas.mjs';
import { forEachAtlasPageRun } from './rune-web-packet.mjs';
import { retireGPU } from './rune-webgpu-owned.mjs';
import { gpuDropShadow } from './rune-drop-shadow.mjs';
import { WebGPUElementShaders } from './rune-element-shaders.mjs';
import { compilePipeline } from './rune-webgpu-health.mjs';
import { LayerCache, LayerTrim, trimLayerTargets } from './rune-gpu-layer-cache.mjs';
import { planLayerRects, scrollStripRects, inverseRows, layerMatrix, layerBlendMode, webGPUBlend } from './rune-webgl-layers.mjs';
import { blurGroup, drawBackdrop } from './rune-webgpu-filters.mjs';

const usage = () => GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC |
    GPUTextureUsage.COPY_DST | GPUTextureUsage.TEXTURE_BINDING;
const shaders = {
    composite: ['uniform', 'texture', 'sampler'],
    shadow: ['uniform', 'texture', 'sampler', 'texture', 'texture', 'texture', 'texture', 'uniform'],
    'shadow-alpha': ['texture', 'sampler', 'uniform'],
    surface: ['uniform', 'texture', 'texture', 'sampler'],
    gaussian: ['texture', 'sampler', 'uniform'],
    'blur-atlas': ['texture', 'sampler', 'uniform'],
    'blur-atlas-composite': ['uniform', null, 'texture', 'uniform', 'sampler'],
    backdrop: ['texture', 'texture', 'sampler', 'uniform']
};
const asRect = target => [target.x, target.y, target.width, target.height];
const pipelineKey = (name, format, entry, blend, constants) =>
    [name, format, entry, blend, constants?.MODE, constants?.ADDITIVE].join('/');

function clear(encoder, target) {
    encoder.beginRenderPass({ colorAttachments: [{ view: target.view, loadOp: 'clear', storeOp: 'store',
        clearValue: [0, 0, 0, 0] }] }).end();
}

function copy(encoder, source, target, sx, sy, dx, dy, width, height) {
    encoder.copyTextureToTexture({ texture: source.texture, origin: [sx, sy] },
        { texture: target.texture, origin: [dx, dy] }, [width, height]);
}

export class RuneWebGPUFrame {
    static async create(driver) {
        const frame = new RuneWebGPUFrame(driver);
        try {
            await Promise.all(Object.entries(shaders).map(async ([name, resources]) => {
                const url = new URL('./rune-webgpu-' + name + '.wgsl', import.meta.url);
                const response = await fetch(url);
                if (!response.ok) throw new Error('Unable to load ' + url);
                let code = await response.text();
                if (name === 'composite' || name === 'surface' || name === 'shadow' || name === 'blur-atlas-composite') code = driver.clipSource + '\n' + code;
                const label = 'Rune ' + name;
                const module = driver.device.createShaderModule({ label, code });
                const info = await module.getCompilationInfo?.();
                const errors = (info?.messages ?? []).filter(m => m.type === 'error');
                if (errors.length) throw new Error(label + ': ' + errors.map(m => m.lineNum + ' ' + m.message).join('\n'));
                const entries = resources.map((kind, binding) => {
                    if (!kind) return null;
                    const visibility = GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT;
                    if (kind === 'uniform') return { binding, visibility, buffer: { type: 'uniform' } };
                    if (kind === 'texture') return { binding, visibility, texture: { sampleType: 'float' } };
                    return { binding, visibility, sampler: { type: 'filtering' } };
                }).filter(Boolean);
                const bindings = driver.device.createBindGroupLayout({ label, entries });
                const layout = driver.device.createPipelineLayout({ label, bindGroupLayouts: [bindings] });
                frame.programs.set(name, { module, bindings, layout });
                await frame.preparePipelines(name);
            }));
            return frame;
        } catch (error) {
            frame.dispose();
            throw error;
        }
    }

    constructor(driver) {
        this.driver = driver;
        this.device = driver.device;
        this.programs = new Map();
        this.blurKernels = new Map();
        this.pipelines = new Map();
        this.targets = [];
        this.retired = [];
        this.images = new Map();
        this.timings = new Set();
        this.waiting = [];
        this.surfaceEpoch = 0;
        this.pages = [];
        this.cache = new LayerCache(8,
            (source, x, y, w, h) => this.capture(source, x, y, w, h),
            target => this.retired.push(target.texture));
    }

    uniform(values) {
        const alignment = this.device.limits.minUniformBufferOffsetAlignment;
        const bytes = values.byteLength;
        let page = this.pages[this.pageIndex];
        if (page && page.used + bytes > page.data.byteLength) page = this.pages[++this.pageIndex];
        if (!page) {
            const size = 64 * 1024;
            const buffer = this.device.createBuffer({ label: 'Rune frame uniforms', size,
                usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
            page = { buffer, data: new Uint8Array(size), used: 0 };
            this.pages.push(page);
        }
        const offset = page.used;
        page.data.set(new Uint8Array(values.buffer, values.byteOffset, bytes), offset);
        page.used += Math.ceil(bytes / alignment) * alignment;
        return { buffer: page.buffer, offset, size: bytes };
    }

    target(x, y, width, height, format = this.driver.layerFormat) {
        let target = this.targets.find(t => !t.inUse && t.width === width && t.height === height && t.format === format);
        if (!target) {
            const max = this.device.limits.maxTextureDimension2D;
            if (!(width > 0 && height > 0 && width <= max && height <= max)) {
                throw new Error('Rune WebGPU render target exceeds device limits: ' + width + 'x' + height);
            }
            const texture = this.device.createTexture({ label: 'Rune compositor target', format,
                size: [width, height], usage: usage() });
            target = { texture, view: texture.createView(), width, height, format };
            this.targets.push(target);
        }
        Object.assign(target, { x, y, inUse: true, used: true, blurPage: null });
        return target;
    }

    capture(source, x, y, width, height) {
        let target = source;
        if (width !== source.width || height !== source.height) {
            target = this.target(x, y, width, height);
            copy(this.encoder, source, target, x - source.x, y - source.y, 0, 0, width, height);
        }
        this.targets.splice(this.targets.indexOf(target), 1);
        return target;
    }

    async preparePipelines(name) {
        const { module, layout } = this.programs.get(name);
        if (name === 'blur-atlas' || name === 'blur-atlas-composite') {
            const composite = name === 'blur-atlas-composite';
            const suffix = composite ? 'blur_atlas_composite' : 'blur_atlas';
            const attributes = Array.from({length: composite ? 8 : 5}, (_, shaderLocation) => ({
                shaderLocation, offset: shaderLocation * 16, format: shaderLocation === 7 ? 'uint32x4' : 'float32x4'
            }));
            const buffers = [{arrayStride: 128, stepMode: 'instance', attributes}];
            const formats = composite ? [this.driver.format, this.driver.srgbFormat, this.driver.layerFormat] :
                [this.driver.layerFormat];
            await Promise.all(formats.map(async format => {
                const key = name + '/' + format;
                const target = composite ? {format, blend: webGPUBlend(0)} : {format};
                const pipeline = await compilePipeline(this.device, {
                    label: 'Rune ' + key, layout,
                    vertex: {module, entryPoint: 'vs_' + suffix, buffers},
                    fragment: {module, entryPoint: 'fs_' + suffix, targets: [target]},
                    primitive: {topology: 'triangle-strip'}
                });
                this.pipelines.set(key, pipeline);
            }));
            return;
        }
        const jobs = [];
        const strip = name === 'composite' || name === 'surface' || name === 'shadow';
        const prepare = (format, entry = 'fs', blend, constants) => {
            const key = pipelineKey(name, format, entry, blend, constants);
            const output = { format };
            if (blend !== undefined) {
                output.blend = webGPUBlend(Number(blend));
            }
            const descriptor = { label: 'Rune ' + key, layout,
                vertex: { module, entryPoint: 'vs' },
                fragment: { module, entryPoint: entry, constants, targets: [output] },
                primitive: { topology: strip ? 'triangle-strip' : 'triangle-list' } };
            jobs.push(compilePipeline(this.device, descriptor).then(pipeline => this.pipelines.set(key, pipeline)));
        };
        if (strip) {
            for (const format of [this.driver.format, this.driver.srgbFormat, this.driver.layerFormat]) {
                for (const additive of [false, true]) prepare(format, 'fs', additive);
                if (name === 'composite' || name === 'shadow') for (let mode = 2; mode <= 11; ++mode) prepare(format, 'fs', mode);
            }
        } else if (name === 'shadow-alpha') {
            prepare('r8unorm');
        } else if (name === 'gaussian') {
            for (const MODE of [0, 2, 3]) for (const ADDITIVE of [false, true]) {
                if (MODE === 3 && ADDITIVE) continue;
                prepare(this.driver.layerFormat, 'fs', undefined, { MODE, ADDITIVE });
            }
        } else {
            for (const entry of ['fs_down', 'fs_up']) prepare(this.driver.layerFormat, entry);
        }
        await Promise.all(jobs);
    }

    pass(encoder, name, target, resources, { entry = 'fs', constants, blend, extent } = {}) {
        const { bindings } = this.programs.get(name);
        const key = pipelineKey(name, target.format, entry, blend, constants);
        const pipeline = this.pipelines.get(key);
        if (!pipeline) throw new Error('Unsupported Rune WebGPU pipeline ' + key);
        const strip = name === 'composite' || name === 'surface' || name === 'shadow';
        const group = this.device.createBindGroup({ layout: bindings,
            entries: resources.map((resource, binding) => ({ binding, resource })) });
        const pass = encoder.beginRenderPass({ label: 'Rune ' + name, colorAttachments: [{
            view: target.view, loadOp: blend === undefined ? 'clear' : 'load', clearValue: [0, 0, 0, 0], storeOp: 'store'
        }] });
        if (extent) pass.setViewport(0, 0, extent[0], extent[1], 0, 1);
        pass.setPipeline(pipeline);
        pass.setBindGroup(0, group);
        pass.draw(strip ? 4 : 3);
        pass.end();
    }

    composite(encoder, target, source, marker, additive, filter) {
        const stops = marker[17] === 8 && marker[19] === 9 ? marker.subarray(8, 10) : this.fadeStops;
        const values = new Float32Array(96);
        // Preserve all packed clip bits, including encodings which look like float NaNs.
        new Uint8Array(values.buffer).set(new Uint8Array(marker.buffer, marker.byteOffset, marker.byteLength));
        values.set(asRect(target), 32);
        values.set(asRect(source), 36);
        if (stops) {
            values[40] = stops[0] ?? 0;
            values[41] = stops[1] ?? 0;
        }
        const matrix = marker[17] === 8 ? layerMatrix(marker) : null;
        values.set(inverseRows(matrix), 44);
        if (filter) {
            values[42] = filter.tag;
            values[43] = Number(this.driver.srgbBlend);
            values.set(filter.values, 56);
        }
        if (marker[17] === 13) {
            // Replace by coverage, preserving the blurred sample's own alpha.
            // Mode 8 erases covered destination pixels. Mode 1 then adds the
            // filtered, premultiplied sample. Both states are precompiled.
            const tag = values[42];
            values[42] = -8;
            this.pass(encoder, 'composite', target, [this.uniform(values), source.view, this.driver.sampler],
                { blend: 8 });
            values[42] = tag;
            additive = true;
        }
        const mode = marker[17] === 8 && filter?.tag !== -7 ? layerBlendMode(marker, additive) : Number(additive);
        this.pass(encoder, 'composite', target, [this.uniform(values), source.view, this.driver.sampler],
            { blend: mode < 2 ? !!mode : mode });
    }

    prepareSurface(draw) {
        let resident = this.images.get(draw.key);
        const sameShape = resident && resident.width === draw.width && resident.height === draw.height &&
            resident.format === draw.format && Boolean(resident.video) === Boolean(draw.videoElementID) &&
            Boolean(resident.external) === Boolean(draw.externalID);
        if (sameShape && resident.revision === draw.revision) {
            resident.epoch = this.surfaceEpoch;
            return resident;
        }
        const video = draw.videoElementID && this.driver.surfaceTiming?.mediaElement?.(draw.videoElementID);
        if (draw.videoElementID && (!video || video.readyState < 2 ||
            video.videoWidth !== draw.width || video.videoHeight !== draw.height)) return null;
        const external = this.driver.surfaceTiming?.externalSurfaces;
        const source = draw.externalID ? external?.textureSource(draw, true) : video;
        if (draw.externalID && !source) return null;
        if (!source && !draw.primary.length && !draw.patch) throw new Error('Rune surface references an unavailable WebGPU texture revision');
        const max = this.device.limits.maxTextureDimension2D;
        if (draw.width > max || draw.height > max) throw new Error('Rune surface exceeds WebGPU dimensions');
        // Queue writes follow the previous frame's submit. Within a command buffer, however,
        // every earlier placement still needs its own revision after these writes complete.
        const reuse = sameShape && resident.epoch !== this.surfaceEpoch;
        if (draw.patch && (!reuse || resident.revision !== draw.patch.previous)) {
            throw new Error('Rune WebGPU surface patch has no matching predecessor');
        }
        const textures = reuse ? resident.textures : [], views = reuse ? resident.views : [];
        const plane = (index, format, width, height, stride, bytes) => {
            if (!reuse) {
                const texture = this.device.createTexture({ label: 'Rune native surface', format,
                    size: [width, height], usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST |
                        (source ? GPUTextureUsage.RENDER_ATTACHMENT : 0) });
                textures.push(texture);
                views.push(texture.createView());
            }
            if (source) {
                this.device.queue.copyExternalImageToTexture({ source, flipY: Boolean(draw.flipY) },
                    { texture: textures[index], colorSpace: 'srgb', premultipliedAlpha: Boolean(draw.premultipliedAlpha) },
                    [width, height]);
                if (draw.externalID) external.report(draw.externalID, 0, width, height);
            } else if (draw.patch) {
                let offset = 0;
                for (const [x, y, w, h] of draw.patch.regions) {
                    const size = [w >> index, h >> index], bytesPerRow = size[0] * stride;
                    this.device.queue.writeTexture({ texture: textures[index], origin: [x >> index, y >> index] },
                        bytes, { offset, bytesPerRow }, size);
                    offset += bytesPerRow * size[1];
                }
            } else {
                this.device.queue.writeTexture({ texture: textures[index] }, bytes, { bytesPerRow: width * stride }, [width, height]);
            }
        };
        try {
            if (draw.format === 1 || draw.format === 2) {
                plane(0, 'r8unorm', draw.width, draw.height, 1, draw.primary);
                plane(1, 'rg8unorm', draw.width / 2, draw.height / 2, 2, draw.chroma);
            } else if (draw.format === 5 || draw.format === 6) {
                plane(0, 'rg8unorm', draw.width, draw.height, 2, draw.primary);
                plane(1, 'rgba8unorm', draw.width / 2, draw.height / 2, 4, draw.chroma);
            } else if (draw.format === 4) {
                plane(0, 'rgba16float', draw.width, draw.height, 8, draw.primary);
            } else {
                plane(0, draw.format === 0 ? 'bgra8unorm' : 'rgba8unorm', draw.width, draw.height, 4, draw.primary);
            }
        } catch (error) {
            if (reuse) this.images.delete(draw.key);
            this.retired.push(...textures);
            if (!draw.externalID) throw error;
            external.report(draw.externalID, 3, draw.width, draw.height);
            return null;
        }
        if (resident && !reuse) this.retired.push(...resident.textures);
        resident = { width: draw.width, height: draw.height, revision: draw.revision, format: draw.format,
            textures, views, video: Boolean(video), external: Boolean(draw.externalID), epoch: this.surfaceEpoch };
        this.images.set(draw.key, resident);
        return resident;
    }

    drawSurface(encoder, draw, resident, level) {
        if (!resident) return;
        const { target, additive } = level;
        const values = new Float32Array(56);
        values.set(draw.uniforms);
        values.set(draw.hdr ?? [1, 1, 0, 0], 52);
        values.set([target.width, target.height, target.x, target.y]);
        this.pass(encoder, 'surface', target,
            [this.uniform(values), resident.views[0], resident.views[1] ?? resident.views[0], this.driver.sampler],
            { blend: additive });
    }

    effect(encoder, marker, stack, index, instanceIndex = index) {
        if (!this.driver.drawGPUEffect) return false;
        const target = stack.at(-1).target;
        const { x, y, width, height, format } = target;
        const bleed = Math.max(0, marker[18]);
        const left = Math.max(0, Math.floor(Math.max(marker[24], marker[0] - bleed)) - x);
        const top = Math.max(0, Math.floor(Math.max(marker[25], marker[1] - bleed)) - y);
        const right = Math.min(width, Math.ceil(Math.min(marker[26], marker[0] + marker[2] + bleed)) - x);
        const bottom = Math.min(height, Math.ceil(Math.min(marker[27], marker[1] + marker[3] + bleed)) - y);
        if (right <= left || bottom <= top) return false;
        let backdrop = null, snapshot = null;
        if (marker[16] >= 0.5) {
            const root = stack[0].target;
            backdrop = target.view;
            if (x || y || width !== root.width || height !== root.height) {
                snapshot = this.target(0, 0, root.width, root.height, format);
                clear(encoder, snapshot);
                const l = Math.max(0, x), t = Math.max(0, y);
                const r = Math.min(root.width, x + width), b = Math.min(root.height, y + height);
                if (r > l && b > t) copy(encoder, target, snapshot, l - x, t - y, l, t, r - l, b - t);
                backdrop = snapshot.view;
            }
        }
        const scratch = this.target(x, y, width, height, format);
        copy(encoder, target, scratch, left, top, left, top, right - left, bottom - top);
        let opacity = 1, turn = 0;
        for (const level of stack) if (level.marker) {
            opacity *= level.marker[11];
            if (!layerMatrix(level.marker) && level.marker[13]) turn = level.marker[13];
        }
        const accepted = this.driver.drawGPUEffect({ device: this.device, encoder, view: scratch.view, format, backdrop, index, instanceIndex,
            mark: ((marker[12] & 65535) | ((marker[13] & 65535) << 16)) >>> 0, data: marker.slice(20, 24),
            rect: marker.slice(0, 4), clip: marker.slice(24, 28), scissor: [left, top, right - left, bottom - top],
            scale: marker[19], width, height, origin: [x, y], inLayer: stack.length > 1, opacity, turn,
            additive: stack.at(-1).additive, srgbBlend: this.driver.srgbBlend });
        if (accepted && typeof accepted.then === 'function') throw new Error('Rune WebGPU effects must encode synchronously');
        if (accepted !== false) copy(encoder, scratch, target, left, top, left, top, right - left, bottom - top);
        if (snapshot) snapshot.inUse = false;
        scratch.inUse = false;
        return true;
    }

    beginBlurAtlas(encoder, scene, rects, first) {
        const {driver, device} = this;
        const plan = planBlurAtlas(scene, rects, driver.maxSize, first);
        if (!plan || plan.records.byteLength > device.limits.maxBufferSize) return null;
        const buffer = device.createBuffer({label: 'Rune blur tiles', size: plan.records.byteLength,
            usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST});
        this.retired.push(buffer);
        device.queue.writeBuffer(buffer, 0, plan.records);
        this.blurAtlasStats = plan.stats;
        this.blurSubmission = {submitted: false};
        return drawBlurAtlas(plan, {
            driver, pool: this.targets, fadeStops: this.fadeStops, submission: this.blurSubmission,
            target: (width, height) => this.target(0, 0, width, height),
            clear: target => clear(encoder, target),
            capture(cmd, target) {
                forEachAtlasPageRun(plan.records, cmd.first, cmd.count, driver.imagePages.length,
                    driver.glyphPages.length, (start, count, image, glyph) => {
                        driver.drawInstances(encoder, start, count, target, 1, false, scene,
                            cmd.scissor, image, glyph, undefined, undefined, buffer);
                    });
            },
            pass: (cmd, mode, source, target) => {
                const {x, y, width, height, format} = target;
                const name = mode === 4 ? 'blur-atlas-composite' : 'blur-atlas';
                const pipeline = this.pipelines.get(name + '/' + format);
                const uniform = (...values) => this.uniform(new Float32Array(values));
                const entries = mode === 4 ? [
                    {binding: 0, resource: uniform(width, height, 0, 0, 0, 0, ...this.fadeStops)},
                    {binding: 2, resource: source.view},
                    {binding: 3, resource: uniform(x, y, width, height)},
                    {binding: 4, resource: driver.sampler}
                ] : [
                    {binding: 0, resource: source.view},
                    {binding: 1, resource: driver.sampler},
                    {binding: 2, resource: uniform(width, height, mode, 0)}
                ];
                const group = device.createBindGroup({layout: this.programs.get(name).bindings, entries});
                const pass = encoder.beginRenderPass({colorAttachments: [
                    {view: target.view, loadOp: 'load', storeOp: 'store'}
                ]});
                if (cmd.scissor) pass.setScissorRect(...cmd.scissor);
                pass.setPipeline(pipeline);
                pass.setBindGroup(0, group);
                pass.setVertexBuffer(0, buffer);
                pass.draw(4, cmd.count, 0, cmd.first);
                pass.end();
            }
        });
    }

    render(encoder, scene, root, first = 0) {
        this.destroyRetired();
        this.encoder = encoder;
        this.fadeStops = scene.fadeStops ?? [0, 0];
        this.pageIndex = 0;
        this.surfaceEpoch++;
        this.cache.beginStrips();
        for (const page of this.pages) page.used = 0;
        for (const target of this.targets) target.used = target.inUse = false;
        for (const kernel of this.blurKernels.values()) kernel.used = false;
        this.surfaceFrame = false;
        const { instances, count, width, height, surfaces, layerFilters, elementShaders } = scene;
        this.shaders?.beginFrame();
        const stack = [{ target: root, additive: false }];
        let nextSurface = 0, effectIndex = 0;
        const flush = end => {
            const level = stack.at(-1);
            if (end > first && level.target) {
                this.driver.drawInstances(encoder, first, end - first, level.target, stack.length - 1, level.additive, scene);
            }
            first = end;
        };
        try {
            let rects, atlas;
            this.blurAtlasStats = null;
            if (scene.pose) {
                if (scene.pose.arm) this.cache.clear();
                this.driver.drawPose(encoder, scene, root, first);
                first = count;
            }
            const residents = surfaces.map(draw => this.prepareSurface(draw));
            for (let i = first; i <= count; ++i) {
                while (nextSurface < surfaces.length && (surfaces[nextSurface].before <= i || i === count)) {
                    flush(i);
                    if (stack.at(-1).target) this.drawSurface(encoder, surfaces[nextSurface], residents[nextSurface], stack.at(-1));
                    ++nextSurface;
                }
                if (i === count) break;
                const kind = instances[i * 32 + 17];
                if (kind !== 8 && kind !== 9 && kind !== 12 && kind !== 13) continue;
                flush(i);
                first = i + 1;
                const marker = instances.subarray(i * 32, (i + 1) * 32);
                const parent = stack.at(-1);
                if (kind === 8) {
                    // Flat virtual lists take one instance scan and one instanced draw.
                    if (!rects) {
                        rects = planLayerRects(instances, width, height, surfaces, layerFilters);
                        this.cache.begin(instances);
                        atlas = this.beginBlurAtlas(encoder, scene, rects, i);
                    }
                    const end = atlas?.(i, parent.target);
                    if (end !== undefined) {
                        i = end;
                        first = i + 1;
                        continue;
                    }
                    const rect = rects.get(i);
                    const filter = layerFilters?.get(i);
                    const strip = scrollStripRects(filter);
                    let probe = null;
                    let target = null;
                    if (parent.target && rect[2] > 0 && rect[3] > 0) {
                        if (strip) probe = this.cache.probeStrip(i, instances, surfaces, rect, filter, this.fadeStops, this.driver.srgbBlend);
                        const hit = probe?.hit ?? (marker[19] >= 0.5 && marker[19] < 1.5 && this.cache.lookup(marker));
                        if (hit) this.composite(encoder, parent.target, hit, marker, parent.additive, filter);
                        else {
                            target = this.target(...rect);
                            clear(encoder, target);
                        }
                    }
                    stack.push({ index: i, target, marker, probe, strip, shader: elementShaders?.get(i), filter, additive: !!(marker[16] & 1) });
                } else if (kind === 9) {
                    if (stack.length < 2) throw new Error('Unexpected Rune WebGPU layer end');
                    const group = stack.pop();
                    if (!group.target) continue;
                    const destination = stack.at(-1);
                    let shaded = group.target;
                    if (group.shader) {
                        this.shaders ??= new WebGPUElementShaders(this.driver);
                        shaded = this.shaders.run(this, encoder, group);
                    }
                    if (group.pending) destination.pending = true;
                    if (group.pending && group.shader?.pending === 1) {
                        group.target.inUse = false;
                        continue;
                    }
                    let filtered = blurGroup(this, encoder, shaded, group.marker[18], group.additive);
                    if (group.filter?.tag === 7) {
                        const temp = group.strip ? this.target(...group.strip.temp) :
                            this.target(filtered.x, filtered.y, filtered.width, filtered.height);
                        this.cache.stripPasses += 2;
                        clear(encoder, temp);
                        this.composite(encoder, temp, filtered, group.marker, false, {tag: -7, values: group.filter.values});
                        filtered.inUse = false;
                        filtered = temp;
                    }
                    if (group.filter?.tag === 8) {
                        gpuDropShadow(this, encoder, filtered, destination, group, {
                            instances, surfaces, end: i, fadeStops: this.fadeStops
                        });
                    } else {
                        this.composite(encoder, destination.target, filtered, group.marker, destination.additive, group.filter);
                    }
                    if (!group.pending && group.marker[19] >= 0.5 && group.marker[19] < 1.5) this.cache.store(group.marker, filtered);
                    if (group.probe && !group.pending) this.cache.storeStrip(group.probe, filtered);
                    filtered.inUse = shaded.inUse = group.target.inUse = false;
                } else if (parent.target && kind === 12) {
                    if (this.effect(encoder, marker, stack, effectIndex, i)) ++effectIndex;
                } else if (parent.target && kind === 13 && marker[16] > 0 && marker[11] > 0) {
                    drawBackdrop(this, encoder, parent.target, marker, layerFilters?.get(i), parent.additive);
                }
            }
            flush(count);
            const used = new Set(surfaces.map(draw => draw.key));
            for (const [key, resident] of this.images) {
                if (used.has(key)) continue;
                this.retired.push(...resident.textures);
                this.images.delete(key);
            }
            for (const [key, kernel] of this.blurKernels) {
                if (!kernel.used) {
                    this.retired.push(kernel.buffer);
                    this.blurKernels.delete(key);
                }
            }
            this.targets = this.targets.filter(target => {
                if (!target.used) this.retired.push(target.texture);
                return target.used;
            });
            for (const page of this.pages) if (page.used) {
                this.device.queue.writeBuffer(page.buffer, 0, page.data, 0, page.used);
            }
            this.surfaceFrame = surfaces.length > 0;
            return root;
        } catch (error) {
            this.cache.clear();
            throw error;
        } finally {
            this.cache.endStrips();
            this.encoder = null;
            if (scene.prewarmShaders?.length) {
                this.shaders ??= new WebGPUElementShaders(this.driver);
                this.shaders.prewarm(scene.prewarmShaders, this.driver.layerFormat);
            }
        }
    }

    destroyRetired() {
        for (const texture of this.retired) retireGPU(texture);
        this.retired.length = 0;
    }

    takeCachedLayers(full = false) { return this.cache.takeChanges(full); }

    trim(mode) {
        const changed = this.cache.trim(mode);
        this.targets = trimLayerTargets(this.targets, mode, this.driver, target => retireGPU(target.texture));
        if (mode >= LayerTrim.idle) {
            for (const kernel of this.blurKernels.values()) retireGPU(kernel.buffer);
            this.blurKernels.clear();
        }
        this.pages = this.pages.filter(page => {
            if (mode < LayerTrim.idle && page.used) return true;
            retireGPU(page.buffer);
            return false;
        });
        this.pageIndex = 0;
        this.destroyRetired();
        return changed;
    }

    submitSurfaceTiming() {
        // Called after queue.submit. Resources used earlier in this frame can now be destroyed.
        this.destroyRetired();
        if (!this.surfaceFrame) return;
        this.surfaceFrame = false;
        const timing = this.driver.surfaceTiming;
        const token = timing?.submitted();
        if (!token) return;
        this.timings.add(token);
        this.waiting.push(token);
        this.fenceTimings();
    }

    fenceTimings() {
        if (this.pendingFence || !this.waiting.length) return;
        const batch = this.waiting;
        this.waiting = [];
        this.pendingFence = batch;
        // A burst of synchronous draws uses at most one outstanding fence. Submissions
        // arriving after this fence are acknowledged against the next queue watermark.
        const finish = success => {
            if (this.pendingFence !== batch) return;
            this.pendingFence = null;
            for (const token of batch) {
                if (this.timings.delete(token)) this.driver.surfaceTiming.completed(token, success);
            }
            this.fenceTimings();
        };
        this.device.queue.onSubmittedWorkDone().then(() => finish(true), () => finish(false));
    }

    cancelTimings() {
        this.surfaceFrame = false;
        this.pendingFence = null;
        this.waiting.length = 0;
        for (const token of this.timings) this.driver.surfaceTiming.completed(token, false);
        this.timings.clear();
    }

    dispose() {
        this.shaders?.dispose();
        this.cancelTimings();
        this.cache.clear();
        this.destroyRetired();
        for (const target of this.targets) retireGPU(target.texture);
        for (const kernel of this.blurKernels.values()) retireGPU(kernel.buffer);
        this.blurKernels.clear();
        for (const page of this.pages) retireGPU(page.buffer);
        for (const resident of this.images.values()) for (const texture of resident.textures) retireGPU(texture);
        this.targets.length = this.pages.length = 0;
        this.images.clear();
    }
}
