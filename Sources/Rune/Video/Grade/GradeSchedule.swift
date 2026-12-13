internal enum GradeStep {
    case input
    case builtin(BuiltInPass, GradeUniforms)
    case lut(LUTStage)
    case custom(CustomPass)
}

extension GradeChain {
    /// Native and web encoders preserve declaration order, elide identity
    /// stages and lower each blur to independent horizontal and vertical draws.
    internal func schedule(size: SIMD2<UInt32>, ingestPrimary: Bool) throws -> [GradeStep] {
        var steps: [GradeStep] = []
        if ingestPrimary || isIdentity { steps.append(.input) }
        for stage in activeStages {
            switch stage {
            case .primary(let p): steps.append(.builtin(.primary, .primary(p)))
            case .cdl(let p): steps.append(.builtin(.cdl, .cdl(p)))
            case .lut3D(let lut): steps.append(.lut(lut))
            case .grain(let p): steps.append(.builtin(.grain, .grain(p, size: size)))
            case .blur(let p):
                steps.append(.builtin(.blur, .blur(p, size: size, horizontal: true)))
                steps.append(.builtin(.blur, .blur(p, size: size, horizontal: false)))
            case .wipe(let p): steps.append(.builtin(.wipe, .wipe(p)))
            case .custom(let p):
                try p.validateDefines()
                steps.append(.custom(p))
            }
        }
        return steps
    }
}
