#if canImport(CRuneOffscreenGL) && canImport(CRuneGL) && !canImport(Metal)
import Testing
@testable import Rune

@MainActor
func testGLFunction<T>(_ name: String, as: T.Type) throws -> T {
    let pointer = name.withCString(OffscreenGLContext.resolve)
    let address = try #require(pointer, "Missing OpenGL entry point \(name)")
    return unsafeBitCast(address, to: T.self)
}
#endif
