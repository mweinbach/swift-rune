#if canImport(CRuneGL)
import CRuneGL

/// Shader-readable arrays on GL 3.3 and GLES 3. Each record is a sequence of
/// RGBA32F texels. Keep one record per row for small arrays, then pack columns
/// on demand so a scene can exceed the device's single-axis texture limit.
struct GLRecordTexture {
    let words: Int
    private(set) var texture: UInt32 = 0
    private(set) var capacity: Int = 0
    private(set) var recordsPerRow = 1

    init(words: Int) { self.words = words }

    func maximum(dimension: Int) -> Int {
        guard dimension >= words else { return 0 }
        return Int(min(UInt64(maxShaderCount), UInt64(dimension / words) * UInt64(dimension)))
    }

    mutating func reserve(_ count: Int, dimension: Int, device: OpaquePointer) throws {
        guard count > capacity else { return }
        guard let next = nextStorageCapacity(current: capacity, needed: count, maxCapacity: maximum(dimension: dimension))
        else { throw LightGLRenderer.RenderError("Lighting records exceed GL data texture limits") }
        let perRow = (next + dimension - 1) / dimension
        let rows = (next + perRow - 1) / perRow
        var error = [CChar](repeating: 0, count: 512)
        let data = rune_gl_pass_texture(device, RuneGLPassRGBA32F, Int32(words * perRow), Int32(rows),
                                        nil, 0, &error, 512)
        guard data != 0 else { throw LightGLRenderer.error(error) }
        rune_gl_pass_delete_texture(device, texture)
        texture = data
        capacity = next
        recordsPerRow = perRow
    }

    func upload<Record>(_ records: [Record], device: OpaquePointer) throws {
        guard !records.isEmpty else { return }
        guard MemoryLayout<Record>.stride == words * 16, records.count <= capacity else {
            throw LightGLRenderer.RenderError("Invalid lighting record size or storage capacity")
        }
        let rows = records.count / recordsPerRow
        let tail = records.count % recordsPerRow
        try records.withUnsafeBytes { data in
            guard let start = data.baseAddress else { return }
            var error = [CChar](repeating: 0, count: 512)
            if rows > 0 {
                guard rune_gl_pass_update_texture(device, texture, RuneGLPassRGBA32F, Int32(words * recordsPerRow),
                                                  Int32(rows), start, &error, 512) != 0 else {
                    throw LightGLRenderer.error(error)
                }
            }
            if tail > 0 {
                let last = start.advanced(by: rows * recordsPerRow * MemoryLayout<Record>.stride)
                guard rune_gl_pass_update_texture_region(device, texture, RuneGLPassRGBA32F, 0, Int32(rows),
                                                          Int32(words * tail), 1, last, &error, 512) != 0 else {
                    throw LightGLRenderer.error(error)
                }
            }
        }
    }

    mutating func release(_ device: OpaquePointer?) {
        rune_gl_pass_delete_texture(device, texture)
        texture = 0
        capacity = 0
    }
}
#endif
