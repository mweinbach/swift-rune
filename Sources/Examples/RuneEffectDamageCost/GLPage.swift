import Rune

/// The checker is opaque and axis-aligned. A linearly filtered framebuffer
/// blit has the same placement as sampling the texture with a fullscreen
/// triangle, and obeys the damage scissor already installed by the host.
final class GLPage {
    private typealias Generate = @convention(c) (Int32, UnsafeMutablePointer<UInt32>?) -> Void
    private typealias Delete = @convention(c) (Int32, UnsafePointer<UInt32>?) -> Void
    private typealias Bind = @convention(c) (UInt32, UInt32) -> Void
    private typealias Get = @convention(c) (UInt32, UnsafeMutablePointer<Int32>?) -> Void
    private typealias Parameter = @convention(c) (UInt32, UInt32, Int32) -> Void
    private typealias Upload = @convention(c) (
        UInt32, Int32, Int32, Int32, Int32, Int32, UInt32, UInt32, UnsafeRawPointer?
    ) -> Void
    private typealias Attach = @convention(c) (UInt32, UInt32, UInt32, UInt32, Int32) -> Void
    private typealias Check = @convention(c) (UInt32) -> UInt32
    private typealias Blit = @convention(c) (
        Int32, Int32, Int32, Int32, Int32, Int32, Int32, Int32, UInt32, UInt32
    ) -> Void

    private let bind: Bind
    private let blit: Blit
    private let get: Get
    private let dropTexture: Delete
    private let dropFramebuffer: Delete
    private var texture: UInt32 = 0
    private var framebuffer: UInt32 = 0
    private let side: Int32
    private let readFramebuffer: UInt32 = 0x8ca8
    private let texture2D: UInt32 = 0x0de1

    init(target: OpenGLCompositorTarget, side: Int, rgba: [UInt8]) throws {
        func load<T>(_ symbol: String) throws -> T {
            guard let proc = symbol.withCString(target.resolve) else {
                throw CompositorError.effectPassUnavailable
            }
            return unsafeBitCast(proc, to: T.self)
        }
        bind = try load("glBindFramebuffer")
        blit = try load("glBlitFramebuffer")
        get = try load("glGetIntegerv")
        dropTexture = try load("glDeleteTextures")
        dropFramebuffer = try load("glDeleteFramebuffers")
        let createTexture: Generate = try load("glGenTextures")
        let createFramebuffer: Generate = try load("glGenFramebuffers")
        let bindTexture: Bind = try load("glBindTexture")
        let configure: Parameter = try load("glTexParameteri")
        let upload: Upload = try load("glTexImage2D")
        let attach: Attach = try load("glFramebufferTexture2D")
        let check: Check = try load("glCheckFramebufferStatus")
        let size = Int32(side)
        self.side = size
        precondition(rgba.count == side * side * 4)
        var oldTexture: Int32 = 0
        var oldRead: Int32 = 0
        get(0x8069, &oldTexture) // GL_TEXTURE_BINDING_2D
        get(0x8caa, &oldRead) // GL_READ_FRAMEBUFFER_BINDING
        defer {
            bind(readFramebuffer, UInt32(bitPattern: oldRead))
            bindTexture(texture2D, UInt32(bitPattern: oldTexture))
        }
        createTexture(1, &texture)
        createFramebuffer(1, &framebuffer)
        guard texture != 0, framebuffer != 0 else {
            release()
            throw CompositorError.effectPassUnavailable
        }
        bindTexture(texture2D, texture)
        configure(texture2D, 0x2801, 0x2601) // linear minification
        configure(texture2D, 0x2800, 0x2601) // linear magnification
        rgba.withUnsafeBytes {
            upload(texture2D, 0, 0x8058, size, size, 0, 0x1908, 0x1401, $0.baseAddress)
        }
        bind(readFramebuffer, framebuffer)
        attach(readFramebuffer, 0x8ce0, texture2D, texture, 0)
        guard check(readFramebuffer) == 0x8cd5 else {
            release()
            throw CompositorError.effectPassUnavailable
        }
    }

    func draw(_ site: EffectSite) {
        let r = site.instance.rect
        let x = r.x - site.origin.x
        let y = r.y - site.origin.y
        let height = Int32(site.pixelSize.height)
        var oldRead: Int32 = 0
        get(0x8caa, &oldRead)
        bind(readFramebuffer, framebuffer)
        // Rune is top-down. OpenGL addresses its framebuffer from the bottom.
        blit(0, 0, side, side,
             Int32(x.rounded()), height - Int32(y.rounded()),
             Int32((x + r.z).rounded()), height - Int32((y + r.w).rounded()),
             0x4000, 0x2601)
        bind(readFramebuffer, UInt32(bitPattern: oldRead))
    }

    func release() {
        if framebuffer != 0 {
            dropFramebuffer(1, &framebuffer)
            framebuffer = 0
        }
        if texture != 0 {
            dropTexture(1, &texture)
            texture = 0
        }
    }
}
