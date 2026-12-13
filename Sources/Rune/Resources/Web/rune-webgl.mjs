import { syncOutlineStore, glOutlineBackend } from './rune-web-outlines.mjs';
import { webGLBlend } from './rune-webgl-layers.mjs';
import { atlasStorage, forEachAtlasUpload, forEachAtlasPageRun } from './rune-web-packet.mjs';
import { compactStride, compactStyleBlockBytes } from './rune-compact-glyphs.mjs';
import { RuneInstanceUploads } from './rune-instance-uploads.mjs';
import { RuneCycleScene } from './rune-web-cycles.mjs';
import { RuneWebFrameRenderer } from './rune-webgl-frame.mjs';

// The WASI reactor retains layout and input. Each packet contains the same device-pixel
// RenderInstance stream used by Metal and desktop GL. Unchanged atlases stay on the GPU.
const stride = 128;
const shaderBase = Symbol('Rune shader source URL');
const loadedFrameShaders = Symbol('Rune frame shaders');
const optionalShaders = ['compact_glyph.vert', 'common_frame.frag'];
const shaderFiles = ['frame.vert', 'frame.frag', 'fullscreen.vert', 'layer.frag', 'surface.vert', 'surface.frag', 'frame_blur.frag'];

export async function loadRuneShaders(directory = new URL('../GL/', import.meta.url)) {
    const base = new URL(directory, import.meta.url);
    const sources = Object.fromEntries(await Promise.all([...shaderFiles, ...optionalShaders].map(async name => {
        const url = new URL(name, base);
        const response = await fetch(url);
        if (!response.ok && optionalShaders.includes(name)) return [name, null];
        if (!response.ok) throw new Error(`Rune shader ${url} returned HTTP ${response.status}`);
        return [name, await response.text()];
    })));
    Object.defineProperty(sources, shaderBase, {value: base});
    Object.defineProperty(sources, loadedFrameShaders, {value: [sources['frame.vert'], sources['frame.frag']]});
    return sources;
}

// Starts compiling and linking a WebGL2 program without synchronously querying COMPILE_STATUS
// or LINK_STATUS so drivers supporting KHR_parallel_shader_compile can link off the main thread.
export function startProgram(gl, vertex, fragment) {
    const program = gl.createProgram();
    if (!program) throw Error('Could not create Rune WebGL program');
    const sources = [vertex, fragment];
    const shaders = [];
    try {
        for (const [i, type] of [gl.VERTEX_SHADER, gl.FRAGMENT_SHADER].entries()) {
            const shader = gl.createShader(type);
            if (!shader) throw Error('Could not create Rune WebGL shader');
            shaders.push(shader);
            // WebGL requires an active per-vertex attribute even for procedural quads.
            const vertexID = i === 0 ? 'layout(location=9) in float runeVertexID;\n#define RUNE_VERTEX_ID int(runeVertexID)\n' : '';
            gl.shaderSource(shader, '#version 300 es\nprecision highp float;\nprecision highp int;\n' + vertexID + sources[i]);
            gl.compileShader(shader);
            gl.attachShader(program, shader);
        }
        gl.linkProgram(program);
        return { program, shaders };
    } catch (error) {
        for (const shader of shaders) gl.deleteShader(shader);
        gl.deleteProgram(program);
        throw error;
    }
}

export function finishProgram(gl, pending) {
    const { program, shaders } = pending;
    try {
        if (!gl.getProgramParameter(program, gl.LINK_STATUS)) {
            for (const shader of shaders) {
                if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) {
                    throw new Error('Rune WebGL shader compilation failed: ' + gl.getShaderInfoLog(shader));
                }
            }
            throw new Error('Rune WebGL program link failed: ' + gl.getProgramInfoLog(program));
        }
        const uniforms = {};
        for (let i = 0; i < gl.getProgramParameter(program, gl.ACTIVE_UNIFORMS); ++i) {
            const name = gl.getActiveUniform(program, i).name;
            uniforms[name] = gl.getUniformLocation(program, name);
        }
        for (const shader of shaders) gl.deleteShader(shader);
        return { program, uniforms };
    } catch (error) {
        for (const shader of shaders) gl.deleteShader(shader);
        gl.deleteProgram(program);
        throw error;
    }
}

export function makeProgram(gl, vertex, fragment) {
    return finishProgram(gl, startProgram(gl, vertex, fragment));
}

// Link asynchronously in 8 ms increments, even in a hidden tab where RAF
// does not run. A busy driver has up to one minute per independent batch.
// finishProgram consumes a completed program, including its failure path.
export async function linkWebGLPrograms(gl, sources, {
    isAborted = () => false, now = () => performance.now(),
    wait = delay => new Promise(resolve => setTimeout(resolve, delay))
} = {}) {
    const pending = new Map(), linked = {};
    const parallel = gl.getExtension('KHR_parallel_shader_compile');
    let delivered = false;
    try {
        if (isAborted()) return null;
        for (const [key, [vertex, fragment]] of Object.entries(sources)) {
            pending.set(key, startProgram(gl, vertex, fragment));
        }
        const deadline = now() + 60_000;
        let delay = 0;
        while (pending.size) {
            if (parallel) await wait(delay);
            if (isAborted()) return null;
            if (gl.isContextLost()) throw Error('WebGL2 context lost while compiling shaders');
            for (const [key, item] of pending) {
                if (parallel && !gl.getProgramParameter(item.program, parallel.COMPLETION_STATUS_KHR)) continue;
                pending.delete(key);
                linked[key] = finishProgram(gl, item);
            }
            if (pending.size) {
                const remaining = deadline - now();
                if (remaining <= 0) throw Error('WebGL2 shader compilation timed out');
                delay = Math.min(8, remaining);
            }
        }
        delivered = true;
        return linked;
    } finally {
        if (!delivered) {
            for (const { program } of Object.values(linked)) gl.deleteProgram(program);
            for (const item of pending.values()) {
                for (const shader of item.shaders) gl.deleteShader(shader);
                gl.deleteProgram(item.program);
            }
        }
    }
}

function createWebGLContext(canvas, transparent) {
    // RuneApp always supplies a Boolean for an opaque or premultiplied window.
    // Direct users of the low-level renderer also read back straight RGBA.
    // With no window policy, retain the alpha channel without premultiplying it.
    const gl = canvas.getContext('webgl2', {
        alpha: transparent !== false, premultipliedAlpha: Boolean(transparent), depth: false, stencil: false, antialias: false
    });
    if (!gl) throw new Error('WebGL 2 is unavailable for this canvas');
    return gl;
}

function layerFragment(sources, transparent) {
    return (transparent ? '#define RUNE_PREMULTIPLIED_CANVAS 1\n' : '') + sources['layer.frag'];
}

function setSampling(gl) {
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
}

export class RuneWebGL {
    // Asynchronous constructor that uses KHR_parallel_shader_compile when available to poll
    // shader links across browser turns (upstream #1843 / #2607) without blocking CPU frames.
    static async create(canvas, sources, options = {}) {
        const gl = createWebGLContext(canvas, options.transparent);
        const programs = await linkWebGLPrograms(gl, {
            primitive: [sources['frame.vert'], sources['frame.frag']],
            layer: [sources['fullscreen.vert'], layerFragment(sources, options.transparent)]
        }, options);
        if (!programs) return null;
        return new RuneWebGL(canvas, sources, { ...options, gl, programs });
    }

    // Fallback frames can still use primitive while the distinct, larger
    // outline shader is pending. A rejection retires only the pending batch.
    prepareOutlines() {
        return this.outlineWarm ??= this.compileOutlines().catch(error => {
            this.info.outlineError = String(error);
            this.outlineSupport = -1;
            return false;
        });
    }

    async compileOutlines() {
        if (this.disposed || this.outlineSupport < 0) return false;
        const sources = this.outlineSources;
        let source = sources['outline.frag'];
        if (!source) {
            const response = await fetch(new URL('outline.frag', sources[shaderBase]));
            if (!response.ok) throw Error('Rune outline shader returned HTTP ' + response.status);
            source = await response.text();
        }
        const linked = await linkWebGLPrograms(this.gl, {
            outline: [sources['frame.vert'], source + '\n' + sources['frame.frag']]
        }, {isAborted: () => this.disposed});
        if (!linked) return false;
        if (this.disposed) {
            this.gl.deleteProgram(linked.outline.program);
            return false;
        }
        this.outline = linked.outline;
        this.outlineSupport = 1;
        return true;
    }

    constructor(canvas, sources, { drawEffect, surfaceTiming, gl: providedGL, programs, transparent,
                                    compactGlyphs, promoteUnitImages } = {}) {
        const gl = providedGL ?? createWebGLContext(canvas, transparent);
        this.gl = gl;
        this.drawEffect = drawEffect;
        this.surfaceTiming = surfaceTiming;
        this.targets = [];
        this.imagePages = [];
        this.glyphPages = [];
        this.fadeStops = [0, 0];
        this.instanceUploads = new RuneInstanceUploads();
        const loaded = sources[loadedFrameShaders];
        const standard = !!loaded && loaded[0] === sources['frame.vert'] && loaded[1] === sources['frame.frag'];
        this.compactSources = [sources['compact_glyph.vert'],
            sources['frame.frag']?.replace('float kind = vParams.y;', 'const float kind = 2.0;')];
        this.compactGlyphsEnabled = (compactGlyphs ?? standard) && this.compactSources.every(Boolean);
        this.promoteUnitImages = promoteUnitImages ?? standard;
        this.standardFrameShaders = standard;
        this.outlineSources = sources;
        this.outlineSupport = (standard || sources['outline.frag']) ? 0 : -1;
        this.outlineBackend = glOutlineBackend(gl);
        this.maxSize = gl.getParameter(gl.MAX_TEXTURE_SIZE);
        this.floatTargets = !!gl.getExtension('EXT_color_buffer_float');
        const debug = gl.getExtension('WEBGL_debug_renderer_info');
        this.info = {
            api: 'WebGL 2',
            vendor: gl.getParameter(debug ? debug.UNMASKED_VENDOR_WEBGL : gl.VENDOR),
            renderer: gl.getParameter(debug ? debug.UNMASKED_RENDERER_WEBGL : gl.RENDERER),
            version: gl.getParameter(gl.VERSION),
            colorTarget: null,
            layerTarget: this.floatTargets ? 'RGBA16F' : null
        };
        try {
            this.primitive = programs?.primitive ?? makeProgram(gl, sources['frame.vert'], sources['frame.frag']);
            this.layer = programs?.layer ?? makeProgram(gl, sources['fullscreen.vert'], layerFragment(sources, transparent));
            this.instances = gl.createBuffer();
            this.vertices = gl.createBuffer();
            gl.bindBuffer(gl.ARRAY_BUFFER, this.vertices);
            gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 1, 2, 3]), gl.STATIC_DRAW);
            this.primitiveVAO = gl.createVertexArray();
            this.fullscreenVAO = gl.createVertexArray();
            for (const vao of [this.primitiveVAO, this.fullscreenVAO]) {
                gl.bindVertexArray(vao);
                gl.enableVertexAttribArray(9);
                gl.vertexAttribPointer(9, 1, gl.FLOAT, false, 0, 0);
            }
            gl.bindVertexArray(this.primitiveVAO);
            gl.bindBuffer(gl.ARRAY_BUFFER, this.instances);
            for (let i = 0; i < 8; ++i) {
                gl.enableVertexAttribArray(i);
                gl.vertexAttribDivisor(i, 1);
            }
            this.emptyImage = { texture: gl.createTexture() };
            this.atlas(this.emptyImage, 1, 1, gl.RGBA8, gl.RGBA, {full: true, data: new Uint8Array(4)});
            gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
            gl.disable(gl.DITHER);
            this.frameRenderer = new RuneWebFrameRenderer(this, sources);
        } catch (error) {
            this.dispose();
            throw error;
        }
    }

    get rootFormat() { return this.srgbBlend ? this.gl.RGBA8 : this.gl.SRGB8_ALPHA8; }
    get layerFormat() { return this.floatTargets ? this.gl.RGBA16F : this.rootFormat; }

    target(x = 0, y = 0, width = this.width, height = this.height, format = this.layerFormat) {
        const gl = this.gl;
        if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 ||
            width > this.maxSize || height > this.maxSize) throw new Error('Invalid WebGL layer dimensions');
        let target = this.targets.find(t => !t.inUse && t.width === width && t.height === height && t.format === format)
            ?? this.targets.find(t => !t.inUse);
        if (!target) {
            target = { fbo: gl.createFramebuffer(), texture: gl.createTexture() };
            this.targets.push(target);
        }
        if (target.width !== width || target.height !== height || target.format !== format) {
            gl.bindTexture(gl.TEXTURE_2D, target.texture);
            gl.texImage2D(gl.TEXTURE_2D, 0, format, width, height,
                0, format === gl.R8 ? gl.RED : gl.RGBA, format === gl.RGBA16F ? gl.HALF_FLOAT : gl.UNSIGNED_BYTE, null);
            setSampling(gl);
            gl.bindFramebuffer(gl.FRAMEBUFFER, target.fbo);
            gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, target.texture, 0);
            if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
                throw new Error('Could not allocate a WebGL render target');
            }
        }
        Object.assign(target, { x, y, width, height, format, inUse: true, used: true, blurPage: null });
        return target;
    }

    resize(width, height) {
        if (this.width === width && this.height === height) return;
        this.clearTargets();
        this.width = width;
        this.height = height;
        const canvas = this.gl.canvas;
        if (canvas.width !== width) canvas.width = width;
        if (canvas.height !== height) canvas.height = height;
    }

    clearTargets() {
        const gl = this.gl;
        for (const target of this.targets) {
            gl.deleteFramebuffer(target.fbo);
            gl.deleteTexture(target.texture);
        }
        this.targets.length = 0;
    }

    atlas(atlas, width, height, internal, format, update) {
        const gl = this.gl;
        if (!update && atlas.width === width && atlas.height === height && atlas.internal === internal) return;
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, atlas.texture);
        atlas.contentID = Symbol();
        if (atlas.width !== width || atlas.height !== height || atlas.internal !== internal) {
            if (!update?.full) throw new Error('Rune scene needs a complete atlas for this WebGL context');
            const storage = atlasStorage(width, height, this.maxSize);
            gl.texImage2D(gl.TEXTURE_2D, 0, internal, storage.width, storage.height, 0, format, gl.UNSIGNED_BYTE,
                storage.folded ? null : update.data);
            setSampling(gl);
            Object.assign(atlas, {width, height, internal, folded: storage.folded, storageWidth: storage.width});
            if (!storage.folded) return;
        }
        if (update) {
            forEachAtlasUpload(atlas, update, format === gl.RED ? 1 : 4, (x, y, w, h, data) =>
                gl.texSubImage2D(gl.TEXTURE_2D, 0, x, y, w, h, format, gl.UNSIGNED_BYTE, data));
        }
    }

    syncAtlases(glyphs, images) {
        const gl = this.gl;
        const allocated = [];
        const prepare = (resident, pages, internal, format) => pages.map((page, index) => {
            if (!page.width) return null;
            const old = resident[index];
            if (old?.width === page.width && old.height === page.height) return old;
            if (!page.update?.full) throw new Error('Rune texture page needs a complete atlas for this WebGL context');
            const texture = gl.createTexture();
            if (!texture) throw new Error('Could not allocate Rune WebGL atlas texture');
            allocated.push(texture);
            const atlas = {texture};
            this.atlas(atlas, page.width, page.height, internal, format, page.update);
            const error = gl.getError();
            if (error !== gl.NO_ERROR) throw new Error('Could not allocate Rune WebGL atlas storage (' + error + ')');
            return atlas;
        });
        let nextGlyphs, nextImages;
        try {
            // An allocation can fail after an earlier page succeeded. Keep the old banks
            // usable until replacements for both texture formats are ready.
            nextGlyphs = prepare(this.glyphPages, glyphs, gl.R8, gl.RED);
            nextImages = prepare(this.imagePages, images, gl.RGBA8, gl.RGBA);
        } catch (error) {
            for (const texture of allocated) gl.deleteTexture(texture);
            throw error;
        }
        const commit = (old, next, pages, internal, format) => {
            for (let i = 0; i < old.length; ++i) {
                const atlas = old[i];
                if (!atlas) continue;
                if (atlas !== next[i]) gl.deleteTexture(atlas.texture);
                else if (pages[i].update) this.atlas(atlas, atlas.width, atlas.height, internal, format, pages[i].update);
            }
        };
        commit(this.glyphPages, nextGlyphs, glyphs, gl.R8, gl.RED);
        commit(this.imagePages, nextImages, images, gl.RGBA8, gl.RGBA);
        this.glyphPages = nextGlyphs;
        this.imagePages = nextImages;
    }

    fullscreen(mode, destination, source, second = source, blendMode = 0) {
        const gl = this.gl;
        const { program, uniforms: u } = this.layer;
        gl.bindFramebuffer(gl.FRAMEBUFFER, destination?.fbo ?? null);
        gl.viewport(0, 0, destination?.width ?? this.width, destination?.height ?? this.height);
        gl.useProgram(program);
        gl.bindVertexArray(this.fullscreenVAO);
        if (u.uTargetRect) gl.uniform4f(u.uTargetRect, destination?.x ?? 0, destination?.y ?? 0,
            destination?.width ?? this.width, destination?.height ?? this.height);
        if (u.uSourceRect) gl.uniform4f(u.uSourceRect, source.x, source.y, source.width, source.height);
        gl.uniform1i(u.uMode, mode);
        if (u.uFilterSRGB) gl.uniform1i(u.uFilterSRGB, this.srgbBlend ? 1 : 0);
        gl.uniform1i(u.uSRGBBlend, this.srgbBlend ? 1 : 0);
        gl.uniform1i(u.uDisplaySRGB, 0);
        gl.uniform1i(u.uSource, 0);
        gl.uniform1i(u.uBlurred, 1);
        gl.activeTexture(gl.TEXTURE0);
        gl.bindTexture(gl.TEXTURE_2D, source.texture);
        gl.activeTexture(gl.TEXTURE1);
        gl.bindTexture(gl.TEXTURE_2D, second.texture);
        if (mode === 1 || mode === 10) {
            gl.enable(gl.BLEND);
            webGLBlend(gl, Number(blendMode));
        } else {
            gl.disable(gl.BLEND);
        }
        gl.drawArrays(gl.TRIANGLES, 0, 3);
        if (mode === 1 && (blendMode === 4 || blendMode === 5)) gl.blendEquation(gl.FUNC_ADD);
    }

    // Compile and allocate only after encountering a qualifying root run. A
    // custom/unsupported compact shader leaves the regular frame shader usable.
    syncCompact(plan, previous) {
        const gl = this.gl;
        if (!this.compact) {
            try {
                const alignment = gl.getParameter(gl.UNIFORM_BUFFER_OFFSET_ALIGNMENT);
                if (!alignment || compactStyleBlockBytes % alignment) throw Error('Unaligned compact glyph block');
                this.compact = makeProgram(gl, ...this.compactSources);
                const block = gl.getUniformBlockIndex(this.compact.program, 'GlyphStyleBlock');
                if (block === gl.INVALID_INDEX || block === 0xffffffff) throw Error('Missing glyph styles');
                gl.uniformBlockBinding(this.compact.program, block, 0);
                this.compactVAO = gl.createVertexArray();
                this.compactVertices = gl.createBuffer();
                this.compactStyles = gl.createBuffer();
                if (!this.compactVAO || !this.compactVertices || !this.compactStyles) throw Error('No glyph buffers');
                gl.bindVertexArray(this.compactVAO);
                gl.bindBuffer(gl.ARRAY_BUFFER, this.vertices);
                gl.enableVertexAttribArray(9);
                gl.vertexAttribPointer(9, 1, gl.FLOAT, false, 0, 0);
                for (let i = 0; i < 3; i++) {
                    gl.enableVertexAttribArray(i);
                    gl.vertexAttribDivisor(i, 1);
                }
                this.compactCapacity = 0;
                this.styleCapacity = 0;
            } catch (error) {
                this.compactGlyphsEnabled = false;
                this.info.compactGlyphError = String(error);
                return false;
            } finally {
                gl.bindBuffer(gl.ARRAY_BUFFER, this.instances);
            }
        }
        gl.bindBuffer(gl.ARRAY_BUFFER, this.compactVertices);
        gl.bindBuffer(gl.UNIFORM_BUFFER, this.compactStyles);
        try {
            const vertices = plan.glyphCount * compactStride, styles = plan.blocks * compactStyleBlockBytes;
            let grew = false;
            if (vertices > this.compactCapacity) {
                gl.bufferData(gl.ARRAY_BUFFER, Math.max(256 * compactStride, 2 ** Math.ceil(Math.log2(vertices))), gl.DYNAMIC_DRAW);
                this.compactCapacity = gl.getBufferParameter(gl.ARRAY_BUFFER, gl.BUFFER_SIZE);
                grew = true;
            }
            if (styles > this.styleCapacity) {
                gl.bufferData(gl.UNIFORM_BUFFER, 2 ** Math.ceil(Math.log2(styles)), gl.DYNAMIC_DRAW);
                this.styleCapacity = gl.getBufferParameter(gl.UNIFORM_BUFFER, gl.BUFFER_SIZE);
                grew = true;
            }
            if (this.compactCapacity < vertices || this.styleCapacity < styles) {
                this.compactGlyphsEnabled = false;
                return false;
            }
            plan.sync(grew ? null : previous, (style, source, first, count) =>
                gl.bufferSubData(style ? gl.UNIFORM_BUFFER : gl.ARRAY_BUFFER, first * 4, source, first, count));
        } finally {
            gl.bindBuffer(gl.ARRAY_BUFFER, this.instances);
            gl.bindBuffer(gl.UNIFORM_BUFFER, null);
        }
        return true;
    }

    drawPose(instances, count, root, pose, first = 0) {
        const gl = this.gl;
        const {start, end, projection, scissor: [x, y, w, h]} = pose;
        this.drawInstances(instances, first, start - first, root, 0, false);
        gl.enable(gl.SCISSOR_TEST);
        try {
            gl.scissor(x, root.height - y - h, w, h);
            this.drawInstances(instances, start, end - start, root, 0, false, projection);
        } finally {
            gl.disable(gl.SCISSOR_TEST);
        }
        this.drawInstances(instances, end, count - end, root, 0, false);
    }

    drawInstances(instances, first, count, destination, depth, additive, projection, atlasBuffer) {
        if (!count) return;
        const gl = this.gl;
        gl.bindFramebuffer(gl.FRAMEBUFFER, destination.fbo);
        gl.viewport(0, 0, destination.width, destination.height);
        gl.enable(gl.BLEND);
        gl.blendFunc(gl.ONE, additive ? gl.ONE : gl.ONE_MINUS_SRC_ALPHA);
        let active = null, preparedFrame = false, preparedGlyphs = false;
        const draw = (start, length, image, glyph, compactStart, block) => {
            const compact = compactStart !== undefined;
            const shader = compact ? this.compact : this.drawingOutlines ? this.outline : this.primitive;
            const u = shader.uniforms;
            if (active !== shader) {
                active = shader;
                gl.useProgram(shader.program);
                gl.bindVertexArray(compact ? this.compactVAO : this.primitiveVAO);
                gl.bindBuffer(gl.ARRAY_BUFFER, compact ? this.compactVertices : atlasBuffer ?? this.instances);
            }
            // Uniforms survive program changes. One retained range can
            // alternate between a card and its compact text hundreds of times.
            if (compact ? !preparedGlyphs : !preparedFrame) {
                if (compact) preparedGlyphs = true;
                else preparedFrame = true;
                gl.uniform2f(u.uViewport, destination.width, destination.height);
                if (!compact && u.uPoseProjection) {
                    if (projection) gl.uniform4fv(u.uPoseProjection, projection);
                    else gl.uniform4f(u.uPoseProjection, 0, 0, 0, 0);
                    gl.uniform2f(u.uOrigin, destination.x, destination.y);
                } else if (u.uOrigin) {
                    // Only the fragment stage of the compact program has
                    // uPoseProjection. Move both stages through uOrigin and
                    // leave that program's projection at its default zero.
                    gl.uniform2f(u.uOrigin, destination.x + (projection?.[0] ?? 0),
                        destination.y + (projection?.[1] ?? 0));
                }
                gl.uniform1i(u.uSRGBBlend, this.srgbBlend ? 1 : 0);
                gl.uniform1i(u.uInLayer, depth ? 1 : 0);
                if (u.uFadeStops) gl.uniform2f(u.uFadeStops, this.fadeStops?.[0] ?? 0, this.fadeStops?.[1] ?? 0);
                gl.uniform1i(u.uGlyphAtlas, 0);
                if (u.uImageAtlas) gl.uniform1i(u.uImageAtlas, 1);
                if (u.uImageLinear) gl.uniform1i(u.uImageLinear, 2);
                if (u.uOutlines) {
                    gl.activeTexture(gl.TEXTURE2);
                    gl.bindTexture(gl.TEXTURE_2D, this.outlineStore.texture);
                    gl.uniform1i(u.uOutlines, 2);
                }
            }
            if (compact) {
                const offset = compactStart * compactStride;
                gl.bindBufferRange(gl.UNIFORM_BUFFER, 0, this.compactStyles,
                    block * compactStyleBlockBytes, compactStyleBlockBytes);
                gl.vertexAttribPointer(0, 4, gl.FLOAT, false, compactStride, offset);
                gl.vertexAttribIPointer(1, 2, gl.UNSIGNED_SHORT, compactStride, offset + 16);
                gl.vertexAttribIPointer(2, 1, gl.UNSIGNED_INT, compactStride, offset + 20);
            } else {
                for (let i = 0; i < 7; ++i) gl.vertexAttribPointer(i, 4, gl.FLOAT, false, stride, start * stride + i * 16);
                gl.vertexAttribIPointer(7, 4, gl.UNSIGNED_INT, stride, start * stride + 112);
            }
            const glyphPage = this.glyphPages[glyph] ?? this.emptyImage;
            const imagePage = this.imagePages[image] ?? this.emptyImage;
            if (u.uFoldedAtlas) gl.uniform4i(u.uFoldedAtlas,
                glyphPage.folded ? glyphPage.width : 0, glyphPage.folded ? glyphPage.height : 0,
                imagePage.folded ? imagePage.width : 0, imagePage.folded ? imagePage.height : 0);
            gl.activeTexture(gl.TEXTURE0);
            gl.bindTexture(gl.TEXTURE_2D, glyphPage.texture);
            gl.activeTexture(gl.TEXTURE1);
            gl.bindTexture(gl.TEXTURE_2D, imagePage.texture);
            gl.drawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, length);
        };
        if (atlasBuffer) {
            forEachAtlasPageRun(instances, first, count, this.imagePages.length, this.glyphPages.length, draw);
        } else this.instanceUploads.forEachRun(first, count, draw);
    }

    draw(memory, pointer, length, repeatPass = 0) {
        this.cycleScene ??= new RuneCycleScene();
        const scene = this.cycleScene.decode(memory, pointer, length, this.maxSize, this.atlasSequence);
        const {width, height, count, sequence, duplicate, glyphPages, imagePages, surfaces, clear, instances, srgbBlend,
            damage, retainCycleTarget, fadeStops} = scene;
        const gl = this.gl;
        this.resize(width, height);
        this.srgbBlend = srgbBlend;
        this.fadeStops = fadeStops ?? [0, 0];
        this.drawingOutlines = !!scene.outlines;
        if (this.drawingOutlines) {
            if (!this.outline) throw Error('WebGL outline pipeline is unavailable');
            syncOutlineStore(this, scene.outlines, this.outlineBackend);
        }
        if (!duplicate && !repeatPass) {
            this.syncAtlases(glyphPages, imagePages);
            this.atlasSequence = sequence;
        }
        gl.viewport(0, 0, width, height);
        if (!repeatPass && (!scene.pose || scene.pose.arm)) {
            gl.bindBuffer(gl.ARRAY_BUFFER, this.instances);
            const bytes = instances.byteLength;
            const grow = bytes > (this.instanceCapacity ?? 0);
            if (grow) {
                const capacity = 2 ** Math.ceil(Math.log2(bytes));
                gl.bufferData(gl.ARRAY_BUFFER, capacity, gl.DYNAMIC_DRAW);
                this.instanceCapacity = gl.getBufferParameter(gl.ARRAY_BUFFER, gl.BUFFER_SIZE);
                if (this.instanceCapacity < bytes) throw Error('Could not allocate the Rune WebGL instance buffer');
            }
            this.instanceUploads.prepare(scene, grow, (first, end, source, offset) =>
                gl.bufferSubData(gl.ARRAY_BUFFER, first * stride, source, offset * 32, (end - first) * 32), this);
        }
        if (scene.pose && !repeatPass) {
            if (scene.pose.chrome.length) gl.bindBuffer(gl.ARRAY_BUFFER, this.instances);
            this.instanceUploads.applyPose(scene, (slot, data) =>
                gl.bufferSubData(gl.ARRAY_BUFFER, slot * stride, data));
        }
        for (const target of this.targets) target.used = false;
        // Metal stores each root blend in UNorm8. An sRGB attachment preserves linear blending.
        const root = this.target(0, 0, width, height, this.rootFormat);
        this.info.colorTarget = this.srgbBlend ? 'RGBA8' : 'SRGB8_ALPHA8';
        this.info.layerTarget = this.floatTargets ? 'RGBA16F' : this.info.colorTarget;
        gl.bindFramebuffer(gl.FRAMEBUFFER, root.fbo);
        gl.clearColor(clear[0], clear[1], clear[2], clear[3]);
        if (damage && this.cycleRoot === root) {
            gl.enable(gl.SCISSOR_TEST);
            try {
                for (const {area: [l,t,r,b], runs} of damage) {
                    gl.scissor(l, height - b, r - l, b - t);
                    gl.clear(gl.COLOR_BUFFER_BIT);
                    for (const [first, end] of runs)
                        this.drawInstances(instances, first, end - first, root, 0, false);
                }
            } finally {
                gl.disable(gl.SCISSOR_TEST);
                root.inUse = false;
            }
            this.fullscreen(6, null, root);
        } else {
            gl.clear(gl.COLOR_BUFFER_BIT);
            const first = this.standardFrameShaders && root.format === this.rootFormat
                && root.width === width && root.height === height ? this.instanceUploads.groundOffset(scene) : 0;
            this.frameRenderer.render({ instances, count, width, height, surfaces, root, clear, first,
                srgbBlend: this.srgbBlend, fadeStops: this.fadeStops, layerFilters: scene.layerFilters,
                elementShaders: scene.elementShaders, prewarmShaders: scene.prewarmShaders, pose: scene.pose });
        }
        this.cycleRoot = retainCycleTarget ? root : null;
        this.targets = this.targets.filter(target => {
            if (target.used) return true;
            gl.deleteFramebuffer(target.fbo);
            gl.deleteTexture(target.texture);
            return false;
        });
    }

    dispose() {
        this.disposed = true;
        this.instanceUploads = null;
        this.frameRenderer?.dispose();
        const gl = this.gl;
        this.clearTargets();
        for (const atlas of [this.emptyImage, ...this.glyphPages, ...this.imagePages]) {
            if (atlas) gl.deleteTexture(atlas.texture);
        }
        gl.deleteProgram(this.compact?.program ?? null);
        gl.deleteVertexArray(this.compactVAO ?? null);
        gl.deleteBuffer(this.compactVertices ?? null);
        gl.deleteBuffer(this.compactStyles ?? null);
        gl.deleteProgram(this.primitive?.program ?? null);
        if (this.outline) gl.deleteProgram(this.outline.program);
        if (this.outlineStore) this.outlineBackend.free(this.outlineStore);
        this.outline = this.outlineStore = this.outlineSources = null;
        gl.deleteProgram(this.layer?.program ?? null);
        gl.deleteBuffer(this.vertices ?? null);
        gl.deleteBuffer(this.instances ?? null);
        gl.deleteVertexArray(this.primitiveVAO ?? null);
        gl.deleteVertexArray(this.fullscreenVAO ?? null);
    }
}
