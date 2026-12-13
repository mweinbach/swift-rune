/// Shader counts occupy Float lanes. Above this limit adjacent integer
/// counts can no longer be distinguished.
let maxShaderCount = 1 << 24
let initialGlassCapacity = 8
let initialGlassLightCapacity = 32

/// The draw was rejected before mutating storage or encoding any passes.
public struct GlassCapacityError: Error, Sendable, Equatable, CustomStringConvertible {
    public let glass: Int
    public let maxGlass: Int
    public let lights: Int
    public let maxLights: Int

    public var description: String {
        "glass render input exceeds capacity: \(glass) slabs (max \(maxGlass)), \(lights) lights (max \(maxLights))"
    }
}

func maxStorageItems(bufferSize: UInt64, bindingSize: UInt64, stride: Int) -> Int {
    guard stride > 0 else { return 0 }
    return Int(min(UInt64(maxShaderCount), min(bufferSize, bindingSize) / UInt64(stride)))
}

func nextStorageCapacity(current: Int, needed: Int, maxCapacity: Int) -> Int? {
    guard needed >= 0, needed <= maxCapacity else { return nil }
    if needed <= current { return current }
    let shift = Int.bitWidth - (needed - 1).leadingZeroBitCount
    return shift >= Int.bitWidth - 1 ? maxCapacity : min(1 << shift, maxCapacity)
}

struct GlassCapacities: Sendable, Equatable {
    let glass, lights: Int

    func accommodating(glass count: Int, lights lightCount: Int, maximum: Self) throws(GlassCapacityError) -> Self {
        guard let next = nextStorageCapacity(current: glass, needed: count, maxCapacity: maximum.glass),
              let nextLights = nextStorageCapacity(current: lights, needed: lightCount, maxCapacity: maximum.lights)
        else {
            throw GlassCapacityError(glass: count, maxGlass: maximum.glass, lights: lightCount, maxLights: maximum.lights)
        }
        return Self(glass: next, lights: nextLights)
    }
}

func glassPyramidDimensions(width: UInt32, height: UInt32) -> (width: UInt32, height: UInt32, levels: UInt32) {
    let w = max(width / 2 + width % 2, 1)
    let h = max(height / 2 + height % 2, 1)
    return (w, h, min(glassPyramidLevels, UInt32(32 - max(w, h).leadingZeroBitCount)))
}
