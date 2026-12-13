// rune-light render.rs. The frame uniforms, material flags, light records
// and output color space are produced by Swift's LightFrameUniforms.
export const lightShaders = ['common', 'gbuffer', 'field', 'shadow', 'gi', 'composite'].map(s => 'light-' + s);

function module(r, name) {
    const key = 'light-' + name;
    if (r.modules.has(key)) return r.modules.get(key);
    let source = r.sources.get(key);
    if (!source) {
        // gi.wgsl has three separately compiled sections with overlapping
        // bindings. Only the header is shared by the three entry points.
        const [header, ...parts] = r.sources.get('light-gi').split('// ---- ');
        source = header + '\n// ---- ' + parts.find(part => part.startsWith(name));
    }
    return r.module(key, r.sources.get('light-common') + '\n' + source);
}

export function light(r, encoder, {u, f}) {
    const [base, text, destination] = u;
    const [w, h, fw, fh, gw, gh] = f.subarray(3, 9);
    const [count, , cascades, flags] = u.subarray(15, 19);
    const frame = r.upload(u.subarray(3, 39));
    const prims = r.storage(u.subarray(39, 39 + count * 24), 24);
    const lights = r.storage(u.subarray(39 + count * 24), 16);
    const tex = (name, x, y, format, layers) => r.texture('light ' + name, x, y, format, layers).view;
    const gb0 = tex('surfaces', w, h);
    const gb1 = tex('indices', w, h, 'r32uint');
    const field = tex('field', fw, fh);
    const vis = tex('visibility', fw, fh, 'rgba16float', 2);
    const air = tex('air', fw, fh, 'rgba16float', 2);
    const sampler = r.driver.sampler;
    const black = r.driver.emptyPageView;

    const surface = r.pipeline('light-gbuffer', () => {
        const shader = module(r, 'gbuffer');
        return r.device.createRenderPipeline({label: 'Rune light surfaces', layout: 'auto',
            vertex: {module: shader, entryPoint: 'vs'}, primitive: {topology: 'triangle-strip'},
            fragment: {module: shader, entryPoint: 'fs', targets: [{format: 'rgba16float'}, {format: 'r32uint'}]}});
    });
    const raster = encoder.beginRenderPass({colorAttachments: [
        {view: gb0, loadOp: 'clear', storeOp: 'store', clearValue: [1e4, 0, 0, 0]},
        {view: gb1, loadOp: 'clear', storeOp: 'store', clearValue: [0, 0, 0, 0]}
    ]});
    if (count) {
        raster.setPipeline(surface);
        raster.setBindGroup(0, r.group(surface, 0, [frame, prims]));
        raster.draw(4, count);
    }
    raster.end();

    function compute(name, entryPoint, groups, x, y, size = 8) {
        const pipeline = r.pipeline('light-' + name, () => r.device.createComputePipeline({
            label: 'Rune light ' + name, layout: 'auto', compute: {module: module(r, name), entryPoint}
        }));
        const pass = encoder.beginComputePass();
        pass.setPipeline(pipeline);
        groups.forEach((resources, i) => pass.setBindGroup(i, r.group(pipeline, i, resources)));
        pass.dispatchWorkgroups(Math.ceil(x / size), Math.ceil(y / size));
        pass.end();
    }
    compute('field', 'main', [[frame, prims, field]], fw, fh, 16);
    compute('shadow', 'main', [[frame, lights, field, sampler, gb0, vis, air]], fw, fh);
    let fluence = black;
    if (flags & 1) {
        const emit = tex('emission', gw, gh);
        const occ = tex('occlusion', gw, gh);
        compute('scene', 'scene', [[frame], [prims, lights, vis, black, sampler, emit, occ]], gw, gh);
        let upper = black;
        for (let level = cascades - 1; level >= 0; --level) {
            const merged = tex('cascade ' + level, 2 * gw, 2 * gh);
            const params = r.upload(new Uint32Array([level, cascades, 1, 0]));
            compute('cascades', 'cascade', [[frame], [params, emit, occ, field, sampler, upper, merged, gb0]], 2 * gw, 2 * gh);
            upper = merged;
        }
        fluence = tex('fluence', gw, gh);
        compute('fluence', 'fluence', [[frame], [upper, fluence]], gw, gh);
    }
    const {view, format} = r.plane(destination);
    module(r, 'composite');
    r.fullscreen(encoder, 'light-composite', 'fs', view, format,
        [frame, prims, lights, r.plane(base).view, r.plane(text).view, gb0, gb1, vis, air, fluence, field, sampler]);
}
