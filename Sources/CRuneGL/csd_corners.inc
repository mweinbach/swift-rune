// The final display buffer can include app compositor draws made after Rune's
// UI. Sample just the two corner squares from that buffer. The retained damage
// target stays square so repeated frames never accumulate successive fades.
int rune_gl_mask_bottom_corners(RuneGL *r, int width, int height, float radius,
                                int srgb_blend, char *error, size_t capacity) {
    if (!(radius > 0) || !isfinite(radius) || width < 2 || height < 1) return 1;
    if (!r) return fail(error, capacity, "Missing GL device for window corner pass");
    const RuneGLAPI *gl = &r->gl;
    radius = fminf(radius, (float)(width / 2 < height ? width / 2 : height));
    const int side = (int)ceilf(radius);
    if (!r->corner_program) {
        static const char vertex[] =
            "uniform vec4 box;\n"
            "void main() {\n"
            "  const vec2 quad[6] = vec2[6](vec2(0,0),vec2(1,0),vec2(0,1),"
            "                              vec2(1,0),vec2(1,1),vec2(0,1));\n"
            "  vec2 p = quad[gl_VertexID % 6] * box.w;\n"
            "  if (gl_VertexID >= 6) p.x += box.x - box.w;\n"
            "  gl_Position = vec4(p * 2.0 / box.xy - 1.0, 0, 1);\n"
            "}\n";
        static const char fragment[] =
            "uniform vec4 box;\n"
            "uniform sampler2D foot;\n"
            "uniform bool linearBlend;\n"
            "out vec4 color;\n"
            "vec3 decode(vec3 x) { return mix(x / 12.92, pow((x + 0.055) / 1.055, vec3(2.4)),"
            " greaterThan(x, vec3(0.04045))); }\n"
            "vec3 encode(vec3 x) { return mix(x * 12.92, 1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055,"
            " greaterThan(x, vec3(0.0031308))); }\n"
            "void main() {\n"
            "  vec2 p = gl_FragCoord.xy;\n"
            "  float x = min(p.x, box.x - p.x);\n"
            "  if (x >= box.z || p.y >= box.z) discard;\n"
            "  float d = length(vec2(x, p.y) - box.z);\n"
            "  float coverage = 1.0 - smoothstep(box.z - 0.5, box.z + 0.5, d);\n"
            "  if (coverage >= 1.0) discard;\n"
            "  if (p.x > box.x * 0.5) p.x -= box.x - 2.0 * box.w;\n"
            "  vec4 src = texelFetch(foot, ivec2(p), 0);\n"
            "  vec3 rgb = linearBlend ? encode(decode(src.rgb) * coverage) : src.rgb * coverage;\n"
            "  color = vec4(rgb, src.a * coverage);\n"
            "}\n";
        r->corner_program = rune_gl_program(gl, r->es, vertex, fragment, error, capacity);
        if (!r->corner_program) return 0;
        gl->GenVertexArrays(1, &r->corner_vao);
        gl->GenFramebuffers(1, &r->corner_fbo);
        gl->GenTextures(1, &r->corner_texture);
    }
    GLint destination, previous;
    gl->GetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, &destination);
    gl->GetIntegerv(GL_READ_FRAMEBUFFER_BINDING, &previous);
    gl->Disable(GL_SCISSOR_TEST);
    gl->Disable(GL_DEPTH_TEST);
    gl->Disable(GL_STENCIL_TEST);
    gl->Disable(GL_CULL_FACE);
    gl->Disable(GL_BLEND);
    if (!r->es) gl->Disable(GL_FRAMEBUFFER_SRGB);
    gl->ColorMask(1, 1, 1, 1);
    gl->ActiveTexture(GL_TEXTURE0);
    gl->BindTexture(GL_TEXTURE_2D, r->corner_texture);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, r->corner_fbo);
    if (r->corner_extent != side) {
        gl->TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, side * 2, side, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        gl->TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        gl->FramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, r->corner_texture, 0);
        if (gl->CheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) {
            gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
            r->corner_extent = 0;
            return fail(error, capacity, "Could not allocate the window corner samples");
        }
        r->corner_extent = side;
    }
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)destination);
    gl->BlitFramebuffer(0, 0, side, side, 0, 0, side, side, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    gl->BlitFramebuffer(width - side, 0, width, side, side, 0, 2 * side, side, GL_COLOR_BUFFER_BIT, GL_NEAREST);
    gl->BindFramebuffer(GL_READ_FRAMEBUFFER, (GLuint)previous);
    gl->BindFramebuffer(GL_DRAW_FRAMEBUFFER, (GLuint)destination);
    gl->Viewport(0, 0, width, height);
    gl->UseProgram(r->corner_program);
    gl->BindVertexArray(r->corner_vao);
    gl->Uniform4f(gl->GetUniformLocation(r->corner_program, "box"), width, height, radius, side);
    gl->Uniform1i(gl->GetUniformLocation(r->corner_program, "foot"), 0);
    gl->Uniform1i(gl->GetUniformLocation(r->corner_program, "linearBlend"), !srgb_blend);
    rune_gl_note_render_pass(gl);
    rune_gl_note_draw(gl);
    gl->DrawArrays(GL_TRIANGLES, 0, 12);
    gl->BindVertexArray(0);
    gl->BindTexture(GL_TEXTURE_2D, 0);
    return !r->check_errors || check_gl(gl, "Masking bottom window corners", error, capacity);
}
