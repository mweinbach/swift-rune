import { retireGPU, registerGuardedEncoder } from './rune-webgpu-owned.mjs';
import { syncOutlineStore, gpuOutlineBackend } from './rune-web-outlines.mjs';
import { atlasStorage, forEachAtlasUpload } from './rune-web-packet.mjs';
import { compactStride, compactStyleBlockBytes } from './rune-compact-glyphs.mjs';
import { RuneInstanceUploads } from './rune-instance-uploads.mjs';
import { RuneCycleScene } from './rune-web-cycles.mjs';
import { acquireCanvasTexture, SurfaceConfigurationError, compilePipeline, gpuSummary, isSoftwareAdapter, scopedGPU } from './rune-webgpu-health.mjs';
import { acquirePageGPU } from './rune-webgpu-page.mjs';
import { RuneWebGPUFrame } from './rune-webgpu-layers.mjs';

const stride = 128;
const sharedOutlines = new WeakMap();
const compactAttributes = [
    {shaderLocation: 0, offset: 0, format: 'float32x4'},
    {shaderLocation: 1, offset: 16, format: 'uint16x2'},
    {shaderLocation: 2, offset: 20, format: 'uint32'}
];
const attributes = Array.from({length: 8}, (_, location) => ({
    shaderLocation: location, offset: location * 16, format: location === 7 ? 'uint32x4' : 'float32x4'
}));

async function shaderSource(name) {
    const url = new URL(name, import.meta.url);
    const response = await fetch(url);
    if (!response.ok) throw Error('Rune shader ' + url + ' returned HTTP ' + response.status);
    return response.text();
}

// Canvas compositing expects premultiplied sRGB. Linear translucent roots must unpremultiply
// before the transfer function and premultiply again. Opaque roots can draw straight to canvas.
const presentShader = `
@group(0) @binding(0) var root: texture_2d<f32>;
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    let xy = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
    return vec4f(xy * 2.0 - 1.0, 0.0, 1.0);
}
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
    let color = textureLoad(root, vec2i(p.xy), 0);
    if (color.a <= 0.0) { return vec4f(0.0); }
    let x = clamp(color.rgb / color.a, vec3f(0.0), vec3f(1.0));
    let rgb = select(1.055 * pow(x, vec3f(1.0 / 2.4)) - 0.055, 12.92 * x, x <= vec3f(0.0031308));
    return vec4f(rgb * color.a, color.a);
}`;

export class RuneWebGPU {
    static async create(canvas, { createDemo, drawGPUEffect, surfaceTiming, onLost, page, powerPreference, deviceLimits, rejectSoftware = false, terminalLoss = false,
                                  transparent = false, compactGlyphs = true, promoteUnitImages = true, surfaceCovered } = {}) {
        const api = navigator.gpu;
        if (!api) throw Error('WebGPU is unavailable');
        const shared = await acquirePageGPU(api, page, {powerPreference, deviceLimits, rejectSoftware, terminal: terminalLoss});
        const {device, adapter} = shared;
        let driver;
        try {
            driver = new RuneWebGPU(device, api.getPreferredCanvasFormat(), adapter);
            driver.releaseDevice = shared.release;
            driver.configureDevice = shared.configure;
            driver.drawGPUEffect = drawGPUEffect;
            driver.compactGlyphsEnabled = compactGlyphs;
            driver.promoteUnitImages = promoteUnitImages;
            driver.surfaceTiming = surfaceTiming;
            const programs = await shared.programs(() => driver.compilePrograms());
            Object.assign(driver, programs.draw);
            // Everything writable (texture targets, caches, draws, atlases and
            // active queries) remains local to each canvas.
            driver.frameRenderer ??= new RuneWebGPUFrame(driver);
            Object.assign(driver.frameRenderer, programs.layers);
            if (createDemo) driver.demo = await createDemo(driver, shaderSource);
            // Taking a canvas context locks its API. Finish compilation first to allow WebGL fallback.
            driver.context = canvas.getContext('webgpu');
            if (!driver.context) throw Error('WebGPU is unavailable for this canvas');
            driver.configuration = {device, format: driver.format, viewFormats: [driver.srgbFormat],
                usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST,
                alphaMode: transparent ? 'premultiplied' : 'opaque'};
            await shared.configure(() => scopedGPU(device, () => {
                if (!surfaceCovered?.()) driver.ensureSurface();
            }));
            shared.watch(reason => {
                driver.lostReason = reason;
                onLost?.(driver, reason);
            });
            return driver;
        } catch (error) {
            if (driver) driver.dispose(); else shared.release();
            throw error;
        }
    }

    async compilePrograms() {
        const [clip, frame] = await Promise.all([shaderSource('rune-clip.wgsl'), shaderSource('rune-frame.wgsl')]);
        this.clipSource = clip;
        await scopedGPU(this.device, async () => {
            await Promise.all([this.prepare(clip + '\n' + frame), RuneWebGPUFrame.create(this)
                .then(renderer => { this.frameRenderer = renderer; })]);
        });
        const {frameModule, layout, styleLayout, pipelines, present, clipSource} = this;
        return {draw: {frameModule, layout, styleLayout, pipelines, present, clipSource},
            layers: {programs: this.frameRenderer.programs, pipelines: this.frameRenderer.pipelines}};
    }

    constructor(device, format, adapter) {
        this.device = device;
        this.format = format;
        this.srgbFormat = format + '-srgb';
        this.layerFormat = 'rgba16float';
        this.maxSize = device.limits.maxTextureDimension2D;
        this.sampler = device.createSampler({minFilter: 'linear', magFilter: 'linear'});
        this.info = {api: 'WebGPU', renderer: gpuSummary(device, adapter), vendor: adapter.info?.vendor ?? '',
            layerTarget: this.layerFormat, maxTextureSize: this.maxSize, software: isSoftwareAdapter(adapter, device)};
        this.pipelines = new Map();
        this.outlineSupport = 0;
        this.outlineBackend = gpuOutlineBackend(device);
        this.uniforms = [];
        this.glyphPages = [];
        this.instanceUploads = new RuneInstanceUploads();
        this.imagePages = [];
        // WebGPU initializes new textures to zero. Empty/out-of-range image pages sample
        // this transparent texel independently of the glyph atlas or the real first image.
        this.emptyPage = device.createTexture({ size: [1, 1], format: 'rgba8unorm-srgb',
            viewFormats: ['rgba8unorm'], usage: GPUTextureUsage.TEXTURE_BINDING });
        this.emptyPageView = this.emptyPage.createView();
        this.emptyPlainView = this.emptyPage.createView({format: 'rgba8unorm'});
    }

    async compileFramePrograms(code, outline) {
        const d = this.device;
        const module = d.createShaderModule({label: outline ? 'Rune outline glyphs' : 'Rune uber-quad', code});
        const pipelines = new Map();
        const entries = [
            {binding: 0, visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT, buffer: {type: 'uniform'}},
            {binding: 1, visibility: GPUShaderStage.FRAGMENT, texture: {sampleType: 'unfilterable-float'}},
            {binding: 2, visibility: GPUShaderStage.FRAGMENT, texture: {}},
            {binding: 3, visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT, buffer: {type: 'uniform'}},
            {binding: 4, visibility: GPUShaderStage.FRAGMENT, sampler: {type: 'filtering'}}
        ];
        if (outline) entries.push({binding: 5, visibility: GPUShaderStage.FRAGMENT, texture: {sampleType: 'uint'}});
        entries.push({binding: 6, visibility: GPUShaderStage.FRAGMENT, texture: {}});
        const group = d.createBindGroupLayout({entries});
        const layout = d.createPipelineLayout({bindGroupLayouts: [group]});
        // An island can enable compact glyphs after another canvas disabled
        // them. Warm immutable layouts once, with per-canvas buffers allocated
        // only when the first compact run arrives.
        const compact = !outline && compactStyleBlockBytes % d.limits.minUniformBufferOffsetAlignment === 0 &&
            d.limits.maxUniformBufferBindingSize >= compactStyleBlockBytes;
        const styleLayout = compact ? d.createBindGroupLayout({entries: [{
            binding: 0, visibility: GPUShaderStage.VERTEX,
            buffer: {type: 'uniform', hasDynamicOffset: true, minBindingSize: compactStyleBlockBytes}
        }]}) : null;
        const compactLayout = compact ? d.createPipelineLayout({bindGroupLayouts: [group, styleLayout]}) : null;
        const jobs = [];
        for (const format of [this.format, this.srgbFormat, this.layerFormat]) {
            for (const additive of [false, true]) {
                const blend = {operation: 'add', srcFactor: 'one', dstFactor: additive ? 'one' : 'one-minus-src-alpha'};
                const key = format + Number(additive);
                const fragment = {module, entryPoint: 'fs', targets: [{format, blend: {color: blend, alpha: blend}}]};
                const primitive = {topology: 'triangle-strip'};
                jobs.push(compilePipeline(d, {label: 'Rune ' + format, layout, fragment, primitive,
                    vertex: {module, entryPoint: 'vs', buffers: [{arrayStride: stride, stepMode: 'instance', attributes}]}
                }).then(pipeline => pipelines.set(key, pipeline)));
                if (compact) {
                    jobs.push(compilePipeline(d, {label: 'Rune compact glyphs ' + format, layout: compactLayout,
                        fragment, primitive, vertex: {module, entryPoint: 'vs_glyph_compact',
                            buffers: [{arrayStride: compactStride, stepMode: 'instance', attributes: compactAttributes}]}
                    }).then(pipeline => pipelines.set('compact' + key, pipeline)));
                }
            }
        }
        await Promise.all(jobs);
        return {frameModule: module, layout: group, styleLayout, pipelines};
    }

    prepareOutlines() {
        return this.outlineWarm ??= this.compileOutlines().catch(error => {
            this.info.outlineError = String(error);
            this.outlineSupport = -1;
            return false;
        });
    }

    async compileOutlines() {
        if (this.disposed) return false;
        // Immutable pipelines can be shared by islands. Store textures and
        // bind groups remain private to each canvas.
        let shared = sharedOutlines.get(this.frameModule);
        if (!shared) {
            shared = Promise.all([shaderSource('rune-outline.wgsl'), shaderSource('rune-frame.wgsl')])
                .then(([glyphs, frame]) => {
                    const marker = '/* RUNE_OUTLINE_BRANCH */';
                    if (!frame.includes(marker)) throw Error('Outline shader branch unavailable');
                    const branch = 'if i.radii.w > 0.0 { cov = outline_glyph(i, select(screen, i.p, rotated)); } else';
                    const source = this.clipSource + '\n' + glyphs + '\n' + frame.replace(marker, branch);
                    const compile = () => scopedGPU(this.device, () => this.compileFramePrograms(source, true));
                    return this.configureDevice ? this.configureDevice(compile) : compile();
                });
            sharedOutlines.set(this.frameModule, shared);
        }
        const programs = await shared;
        if (this.disposed) return false;
        this.outline = programs;
        this.outlineSupport = 1;
        return true;
    }

    async prepare(code) {
        const d = this.device;
        const jobs = [this.compileFramePrograms(code, false).then(programs => Object.assign(this, programs))];
        const present = d.createShaderModule({label: 'Rune translucent presentation', code: presentShader});
        jobs.push(compilePipeline(d, {layout: 'auto', vertex: {module: present, entryPoint: 'vs'},
            fragment: {module: present, entryPoint: 'fs', targets: [{format: this.format}]}
        }).then(pipeline => { this.present = pipeline; }));
        await Promise.all(jobs);
    }

    syncAtlases(scene) {
        const unchanged = (pages, old) => pages.length === old.length && pages.every(({ width, height, update }, i) =>
            !update && (width === 0 ? !old[i] : width === old[i]?.width && height === old[i].height));
        if (unchanged(scene.glyphPages, this.glyphPages) && unchanged(scene.imagePages, this.imagePages)) return;
        const allocated = [];
        const prepare = (old, pages, format) => pages.map(({ width, height, update }, i) => {
            if (!width || !height) return null;
            if (old[i]?.width === width && old[i].height === height) return old[i];
            if (!update?.full) throw Error('Missing full Rune atlas after a resize');
            const storage = atlasStorage(width, height, this.maxSize);
            const image = format === 'rgba8unorm-srgb';
            const texture = this.device.createTexture({ size: [storage.width, storage.height], format,
                viewFormats: image ? ['rgba8unorm'] : [],
                usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST });
            allocated.push(texture);
            return {width, height, texture, view: texture.createView(),
                plainView: image ? texture.createView({format: 'rgba8unorm'}) : null,
                folded: storage.folded, storageWidth: storage.width};
        });
        let glyphPages, imagePages;
        try {
            // A resized image page can fail after staging glyph pages, or vice versa.
            // Validate both banks before changing the textures the last frame references.
            glyphPages = prepare(this.glyphPages, scene.glyphPages, 'r8unorm');
            imagePages = prepare(this.imagePages, scene.imagePages, 'rgba8unorm-srgb');
        } catch (error) {
            for (const texture of allocated) retireGPU(texture);
            throw error;
        }
        const upload = (old, next, pages, channels) => {
            for (const [i, {update}] of pages.entries()) {
                if (next[i] && update) {
                    next[i].contentID = Symbol();
                    forEachAtlasUpload(next[i], update, channels, (x, y, w, h, data) =>
                        this.device.queue.writeTexture({texture: next[i].texture, origin: [x, y]},
                            data, {bytesPerRow: w * channels}, [w, h]));
                }
            }
            for (let i = 0; i < old.length; ++i) {
                if (old[i] !== next[i]) retireGPU(old[i]?.texture);
            }
        };
        upload(this.glyphPages, glyphPages, scene.glyphPages, 1);
        upload(this.imagePages, imagePages, scene.imagePages, 4);
        this.glyphPages = glyphPages;
        this.imagePages = imagePages;
        this.hasFoldedAtlas = glyphPages.some(page => page?.folded) || imagePages.some(page => page?.folded);
    }

    syncCompact(plan, previous) {
        const d = this.device;
        const vertices = plan.glyphCount * compactStride, styles = plan.blocks * compactStyleBlockBytes;
        if (!this.styleLayout || Math.max(vertices, styles) > d.limits.maxBufferSize) return false;
        let grew = false;
        if (vertices > (this.compactVertices?.size ?? 0)) {
            const bytes = Math.max(256 * compactStride, 2 ** Math.ceil(Math.log2(vertices)));
            retireGPU(this.compactVertices);
            this.compactVertices = d.createBuffer({label: 'Rune compact glyphs',
                size: Math.min(bytes, d.limits.maxBufferSize), usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST});
            grew = true;
        }
        if (styles > (this.compactStyles?.size ?? 0)) {
            retireGPU(this.compactStyles);
            this.compactStyles = d.createBuffer({label: 'Rune glyph styles',
                size: Math.min(2 ** Math.ceil(Math.log2(styles)), d.limits.maxBufferSize),
                usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST});
            this.styleGroup = d.createBindGroup({layout: this.styleLayout, entries: [
                {binding: 0, resource: {buffer: this.compactStyles, size: compactStyleBlockBytes}}
            ]});
            grew = true;
        }
        plan.sync(grew ? null : previous, (style, source, first, count) =>
            d.queue.writeBuffer(style ? this.compactStyles : this.compactVertices, first * 4, source, first, count));
        return true;
    }

    compactPipeline(format, additive) {
        const pipeline = this.pipelines.get('compact' + format + Number(additive));
        if (!pipeline) throw Error('Unsupported Rune compact glyph pipeline ' + format);
        return pipeline;
    }

    drawPose(encoder, scene, root, first = 0) {
        const {pose: {start, end, scissor, projection}, count} = scene;
        this.poseProjection ??= this.device.createBuffer({label: 'Rune retained projection', size: 16,
            usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST});
        this.device.queue.writeBuffer(this.poseProjection, 0, projection);
        this.drawInstances(encoder, first, start - first, root, 0, false, scene);
        this.drawInstances(encoder, start, end - start, root, 0, false, scene, scissor);
        this.drawInstances(encoder, end, count - end, root, 0, false, scene);
    }

    drawInstances(encoder, first, count, target, depth, additive, scene, scissor, imageRun, glyphRun, compactRun, styleRun, atlasBuffer) {
        if (!count) return;
        // Keep the single uniform upload and render pass for ordinary pages.
        // Folded pages need logical dimensions tied to the current atlas pair.
        if (this.hasFoldedAtlas && imageRun === undefined) {
            this.instanceUploads.forEachRun(first, count, (start, length, image, glyph, compact, style) =>
                this.drawInstances(encoder, start, length, target, depth, additive, scene, scissor, image, glyph, compact, style));
            return;
        }
        const d = this.device;
        let slot = this.uniforms[this.nextUniform++];
        if (!slot) {
            // The projection binding must begin on a uniform-aligned offset.
            const offset = d.limits.minUniformBufferOffsetAlignment;
            const buffer = d.createBuffer({size: offset + 16, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST});
            this.uniforms.push(slot = {buffer, offset, values: new Float32Array((offset + 16) / 4)});
        }
        const {values, offset} = slot;
        const x = depth ? target.x : 0, y = depth ? target.y : 0;
        const w = depth ? target.width : 0, h = depth ? target.height : 0;
        const pos = offset / 4, srgb = Number(this.srgbBlend);
        const stopLo = scene?.fadeStops?.[0] ?? 0, stopHi = scene?.fadeStops?.[1] ?? 0;
        const glyph = this.glyphPages[glyphRun], image = this.imagePages[imageRun];
        const glyphWidth = glyph?.folded ? glyph.width : 0, imageWidth = image?.folded ? image.width : 0;
        if (values[0] !== this.width || values[1] !== this.height || values[4] !== srgb ||
            values[2] !== glyphWidth || values[3] !== imageWidth ||
            values[6] !== stopLo || values[7] !== stopHi ||
            values[pos] !== x || values[pos+1] !== y || values[pos+2] !== w || values[pos+3] !== h) {
            values[0] = this.width; values[1] = this.height; values[4] = srgb; values[5] = srgb;
            values[2] = glyphWidth; values[3] = imageWidth;
            values[6] = stopLo; values[7] = stopHi;
            values[pos] = x; values[pos+1] = y; values[pos+2] = w; values[pos+3] = h;
            d.queue.writeBuffer(slot.buffer, 0, values);
        }
        const projected = scene?.pose && scissor === scene.pose.scissor;
        const standardGroups = projected ? (slot.projectedGroups ??= new WeakMap()) : (slot.groups ??= new WeakMap());
        const outline = this.drawingOutlines ? this.outline : null;
        let outlineGroups;
        if (outline) {
            if (slot.outlineView !== this.outlineStore.view) {
                slot.outlineView = this.outlineStore.view;
                slot.outlineGroups = new WeakMap();
                slot.projectedOutlineGroups = new WeakMap();
            }
            outlineGroups = projected ? slot.projectedOutlineGroups : slot.outlineGroups;
        }
        const pass = encoder.beginRenderPass({colorAttachments: [{view: target.view, loadOp: 'load', storeOp: 'store'}]});
        if (scissor) pass.setScissorRect(...scissor);
        let lastCompact = null, lastAtlas = null, lastStyleBlock = null;
        const draw = (start, length, imagePage, glyphPage, compactStart, block) => {
            const compact = compactStart !== undefined;
            const direct = !compact && outline;
            const programs = direct || this;
            if (lastCompact !== compact) {
                pass.setPipeline(compact ? this.compactPipeline(target.format, additive) :
                    programs.pipelines.get(target.format + Number(additive)));
                pass.setVertexBuffer(0, compact ? this.compactVertices : atlasBuffer ?? this.instances);
                lastCompact = compact;
            }
            if (compact && lastStyleBlock !== block) {
                pass.setBindGroup(1, this.styleGroup, [block * compactStyleBlockBytes]);
                lastStyleBlock = block;
            }
            const glyph = this.glyphPages[glyphPage]?.view ?? this.emptyPageView;
            const image = this.imagePages[imagePage]?.view ?? this.emptyPageView;
            const groups = direct ? outlineGroups : standardGroups;
            let images = groups.get(glyph);
            if (!images) groups.set(glyph, images = new WeakMap());
            let group = images.get(image);
            if (!group) {
                const entries = [
                    {binding: 0, resource: {buffer: slot.buffer, size: 32}},
                    {binding: 1, resource: glyph}, {binding: 2, resource: image},
                    {binding: 3, resource: projected ? {buffer: this.poseProjection, size: 16} :
                        {buffer: slot.buffer, offset, size: 16}},
                    {binding: 4, resource: this.sampler}
                ];
                if (direct) entries.push({binding: 5, resource: slot.outlineView});
                entries.push({binding: 6, resource: this.imagePages[imagePage]?.plainView ?? this.emptyPlainView});
                group = d.createBindGroup({layout: programs.layout, entries});
                images.set(image, group);
            }
            if (lastAtlas !== group) {
                pass.setBindGroup(0, group);
                lastAtlas = group;
            }
            pass.draw(4, length, 0, compactStart ?? start);
        };
        if (imageRun === undefined) this.instanceUploads.forEachRun(first, count, draw);
        else draw(first, count, imageRun, glyphRun, compactRun, styleRun);
        pass.end();
    }

    draw(memory, pointer, length, repeatPass = 0, demo = 0) {
        this.cycleScene ??= new RuneCycleScene();
        const s = this.cycleScene.decode(memory, pointer, length, this.maxSize, this.atlasSequence);
        const {device: d, context} = this;
        const {width, height, srgbBlend} = s;
        this.drawingOutlines = !!s.outlines;
        if (this.drawingOutlines) {
            if (!this.outline) throw Error('WebGPU outline pipeline is unavailable');
            syncOutlineStore(this, s.outlines, this.outlineBackend);
        }
        this.width = width; this.height = height; this.srgbBlend = srgbBlend;
        const canvas = context.canvas;
        if (canvas.width !== width) canvas.width = width;
        if (canvas.height !== height) canvas.height = height;
        if (!s.duplicate && !repeatPass) {
            this.syncAtlases(s);
            this.atlasSequence = s.sequence;
        }
        if (!repeatPass && (!s.pose || s.pose.arm)) {
            const bytes = s.instances.byteLength;
            const grow = bytes > (this.instances?.size ?? 0);
            if (grow) {
                if (bytes > d.limits.maxBufferSize) throw Error('Rune instance stream exceeds WebGPU buffer limit');
                const buffer = d.createBuffer({label: 'Rune instances', size: Math.min(d.limits.maxBufferSize, 2 ** Math.ceil(Math.log2(bytes))),
                    usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST});
                retireGPU(this.instances);
                this.instances = buffer;
            }
            this.instanceUploads.prepare(s, grow, (first, end, source, offset) =>
                d.queue.writeBuffer(this.instances, first * stride, source, offset * 32, (end - first) * 32), this);
        }
        if (s.pose && !repeatPass) {
            this.instanceUploads.applyPose(s, (slot, data) =>
                d.queue.writeBuffer(this.instances, slot * stride, data));
        }
        this.nextUniform = 0;
        const format = srgbBlend ? this.format : this.srgbFormat;
        const screen = acquireCanvasTexture(context, this.lostReason ? null : this.configuration);
        const translucent = !srgbBlend && s.clear[3] < 1;
        if (this.transparentRoot && (!translucent || this.transparentRoot.width !== width ||
            this.transparentRoot.height !== height)) {
            retireGPU(this.transparentRoot);
            this.transparentRoot = null;
        }
        if (translucent && !this.transparentRoot) {
            this.transparentRoot = d.createTexture({size:[width, height], format,
                usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST});
        }
        if (this.cycleRoot && (!s.retainCycleTarget || this.cycleRoot.width !== width || this.cycleRoot.height !== height)) {
            retireGPU(this.cycleRoot);
            this.cycleRoot = null;
            retireGPU(this.cycleClear);
            this.cycleClear = null;
        }
        if (s.retainCycleTarget && !this.cycleRoot) {
            this.cycleRoot = d.createTexture({size: [width, height], format: this.format, viewFormats: [this.srgbFormat],
                usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC | GPUTextureUsage.COPY_DST});
        }
        const texture = this.cycleRoot ?? this.transparentRoot ?? screen;
        const root = {texture, view: texture.createView({format}), format, x:0, y:0, width, height};
        this.info.colorTarget = format;
        const encoder = d.createCommandEncoder();
        const finishRecording = registerGuardedEncoder(encoder);
        try {
            if (s.damage?.length && !demo) {
                const w = Math.max(...s.damage.map(({area}) => area[2] - area[0]));
                const h = Math.max(...s.damage.map(({area}) => area[3] - area[1]));
                if (!this.cycleClear || this.cycleClear.width < w || this.cycleClear.height < h) {
                    retireGPU(this.cycleClear);
                    this.cycleClear = d.createTexture({size: [w, h], format: this.format, viewFormats: [this.srgbFormat],
                        usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_SRC});
                }
                encoder.beginRenderPass({colorAttachments: [{view: this.cycleClear.createView({format}),
                    loadOp: 'clear', storeOp: 'store', clearValue: s.clear}]}).end();
                for (const {area: [l,t,r,b], runs} of s.damage) {
                    encoder.copyTextureToTexture({texture: this.cycleClear}, {texture, origin: [l,t]}, [r-l,b-t]);
                    for (const [first, end] of runs)
                        this.drawInstances(encoder, first, end-first, root, 0, false, s, [l,t,r-l,b-t]);
                }
            } else {
                encoder.beginRenderPass({colorAttachments: [{view: root.view, loadOp:'clear', storeOp:'store',
                    clearValue: s.clear}]}).end();
                // A view may reinterpret unorm storage as sRGB. Only skip when
                // the texture itself has the declared pass format and transfer.
                const plain = texture.format === format && texture.dimension === '2d' &&
                    texture.width === width && texture.height === height &&
                    texture.mipLevelCount === 1 && texture.sampleCount === 1;
                const matching = srgbBlend ? format === 'rgba8unorm' || format === 'bgra8unorm'
                    : ['rgba8unorm-srgb', 'bgra8unorm-srgb', 'rgba16float', 'rgb10a2unorm'].includes(format);
                if (demo) this.demo.render(encoder, s, root, memory, demo);
                else this.frameRenderer.render(encoder, s, root, plain && matching ? this.instanceUploads.groundOffset(s) : 0);
            }
            if (this.cycleRoot) encoder.copyTextureToTexture({texture}, {texture: screen}, [width, height]);
            if (translucent) {
                const group = d.createBindGroup({layout: this.present.getBindGroupLayout(0), entries: [{binding:0, resource:root.view}]});
                const pass = encoder.beginRenderPass({colorAttachments:[{view: screen.createView(), loadOp:'clear',
                    clearValue: [0,0,0,0], storeOp:'store'}]});
                pass.setPipeline(this.present);
                pass.setBindGroup(0, group);
                pass.draw(3);
                pass.end();
            }
            d.queue.submit([encoder.finish()]);
            if (this.frameRenderer?.blurSubmission) this.frameRenderer.blurSubmission.submitted = true;
        } finally {
            if (this.frameRenderer) this.frameRenderer.blurSubmission = null;
            finishRecording();
            this.frameRenderer?.destroyRetired?.();
        }
    }

    // Only the swap buffers belong to the canvas. Programs and the shared
    // page device remain valid across tab visibility and intersection changes.
    releaseSurface() {
        if (!this.surfaceConfigured) return;
        this.context.unconfigure();
        this.surfaceConfigured = false;
    }

    ensureSurface() {
        if (this.disposed || this.surfaceConfigured || this.lostReason) return false;
        try {
            this.context.configure(this.configuration);
        } catch (error) {
            throw new SurfaceConfigurationError(error);
        }
        this.surfaceConfigured = true;
        return true;
    }

    dispose() {
        if (this.disposed) return;
        this.disposed = true;
        this.instanceUploads = null;
        this.demo?.dispose();
        this.frameRenderer?.dispose();
        this.releaseSurface();
        retireGPU(this.transparentRoot);
        retireGPU(this.cycleRoot);
        retireGPU(this.cycleClear);
        retireGPU(this.instances);
        retireGPU(this.poseProjection);
        retireGPU(this.compactVertices);
        retireGPU(this.compactStyles);
        if (this.outlineStore) this.outlineBackend.free(this.outlineStore);
        this.outlineStore = this.outline = null;
        retireGPU(this.emptyPage);
        for (const atlas of this.glyphPages) retireGPU(atlas?.texture);
        for (const atlas of this.imagePages) retireGPU(atlas?.texture);
        for (const slot of this.uniforms) retireGPU(slot.buffer);
        if (this.releaseDevice) this.releaseDevice(); else this.device.destroy();
    }
}
