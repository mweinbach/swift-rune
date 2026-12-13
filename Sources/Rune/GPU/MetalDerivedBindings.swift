/// One declared resource that an entry point reaches. An unbounded or
/// override-sized binding array needs an explicit pipeline layout.
public struct MetalShaderBinding: Sendable, Hashable {
    public enum Extent: Sendable, Hashable {
        case single
        case fixed(UInt32)
        case unbounded
        case overrideSized
    }

    public let group: UInt32
    public let binding: UInt32
    public let type: GpuBindingType
    public let extent: Extent

    public init(group: UInt32, binding: UInt32, type: GpuBindingType, extent: Extent = .single) {
        self.group = group
        self.binding = binding
        self.type = type
        self.extent = extent
    }
}

public extension MetalDerivedLayout {
    /// Derive types and visibility from active entry points only. A gap
    /// between referenced groups contributes an empty layout in that slot.
    static func bindingLayout(
        label: String = "derived pipeline layout", uses: [StageUse],
        features: GpuRequiredFeatures, limits: GpuDeviceLimits = .defaults
    ) throws -> MetalBindingLayout {
        var groups: [[UInt32: GpuBindGroupLayoutEntry]] = []
        var immediates: UInt32 = 0
        for use in uses {
            let entry = try use.module.resolveEntry(stage: use.stage, named: use.entry).get()
            let visibility: GpuShaderStages = switch use.stage {
            case .vertex: .vertex
            case .fragment: .fragment
            case .compute: .compute
            }
            immediates = max(immediates, entry.immediateSize)
            for group in entry.bindGroups {
                guard group < MetalBindingLayout.groupCountLimit else {
                    throw MetalShaderError(reporting: "\(label): bind group \(group) exceeds maximum (8)")
                }
                while groups.count <= Int(group) { groups.append([:]) }
            }
            for binding in entry.resources {
                let index = Int(binding.group)
                let count: UInt32?
                switch binding.extent {
                case .single: count = nil
                case .fixed(let n) where n > 0: count = n
                case .fixed: throw MetalShaderError(reporting: "\(label): zero binding array length")
                case .unbounded, .overrideSized:
                    let kind = binding.extent == .unbounded ? "unbounded" : "override-sized"
                    throw MetalShaderError(reporting: "\(label): \(kind) binding_array requires an explicit pipeline layout")
                }
                if var previous = groups[index][binding.binding] {
                    guard previous.type == binding.type, previous.count == count else {
                        throw MetalShaderError(reporting: "\(label): @group(\(index)) @binding(\(binding.binding)) has conflicting types or counts")
                    }
                    previous.visibility.formUnion(visibility)
                    groups[index][binding.binding] = previous
                } else {
                    groups[index][binding.binding] = .init(binding: binding.binding, visibility: visibility,
                                                           type: binding.type, count: count)
                }
            }
        }
        return try MetalBindingLayout(groups: groups.map { Array($0.values) }, features: features,
                                      deviceLimits: limits, immediateSize: immediates, label: label)
    }
}
