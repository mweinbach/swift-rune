extension Runecap.SemanticSnapshot {
    public func jsonBytes() -> [UInt8] {
        var out = RunecapJSONWriter(capacity: 256)
        out.semanticSnapshot(self)
        return out.bytes
    }

    public static func decodeJSON(_ bytes: [UInt8]) throws -> Self {
        guard bytes.count <= Runecap.maxDecodeBytes else {
            throw RunecapError.payloadTooLarge(size: bytes.count, limit: Runecap.maxDecodeBytes)
        }
        var json = try RunecapJSONReader(bytes[...])
        let snapshot = try json.semanticSnapshot()
        try json.finish()
        return snapshot
    }
}

extension Runecap.SemanticDelta {
    public func jsonBytes() -> [UInt8] {
        var out = RunecapJSONWriter(capacity: 256)
        out.semanticDelta(self)
        return out.bytes
    }
}

extension ReplayPlan {
    public func jsonBytes() -> [UInt8] {
        var out = RunecapJSONWriter(capacity: 1_024)
        out.raw("{\"effects\":")
        out.replayEffects(effects)
        out.raw(",\"expectedBuildId\":")
        if let expectedBuildID { out.string(expectedBuildID) } else { out.raw("null") }
        out.raw(",\"expectedRevisions\":")
        out.array(expectedRevisions) { $0.semanticSnapshot($1) }
        out.raw(",\"fixtureId\":")
        out.string(fixtureID)
        out.raw(",\"schemaVersion\":")
        out.int(schemaVersion)
        out.raw(",\"steps\":")
        out.array(steps) { out, step in
            out.raw("{\"params\":")
            out.replayValue(step.params)
            out.raw(",\"tag\":")
            out.string(step.tag)
            out.raw("}")
        }
        out.raw("}")
        return out.bytes
    }

    public static func decodeJSON(_ bytes: [UInt8]) throws -> ReplayPlan {
        guard bytes.count <= Runecap.maxDecodeBytes else {
            throw RunecapError.payloadTooLarge(size: bytes.count, limit: Runecap.maxDecodeBytes)
        }
        var json = try RunecapJSONReader(bytes[...])
        var plan = ReplayPlan(fixtureID: "", effects: .init(), steps: [], expectedRevisions: [])
        var remaining = 1 << 20
        try json.object("plan", required: ["schemaVersion", "fixtureId", "steps", "expectedRevisions"],
                        optional: ["expectedBuildId", "effects"]) { key, json in
            switch key {
            case "schemaVersion": plan.schemaVersion = try json.int()
            case "fixtureId": plan.fixtureID = try json.string()
            case "expectedBuildId": plan.expectedBuildID = try json.optional { try $0.string() }
            case "effects": plan.effects = try json.replayEffects()
            case "steps":
                plan.steps = try json.array("steps", max: Self.maxSteps) { json in
                    var step = ReplayStep.tick()
                    try json.object("step", required: ["tag"], optional: ["params"]) { key, json in
                        if key == "tag" { step.tag = try json.string() }
                        else { step.params = try json.replayValue(remaining: &remaining) }
                    }
                    return step
                }
            case "expectedRevisions":
                plan.expectedRevisions = try json.array("expectedRevisions", max: Self.maxSteps) {
                    try $0.semanticSnapshot()
                }
            default: throw RunecapError.invalidPayload("unknown plan key")
            }
        }
        try json.finish()
        return plan
    }
}

private extension RunecapJSONWriter {
    mutating func replayValue(_ value: ReplayValue) {
        switch value {
        case .null: raw("null")
        case .bool(let b): bool(b)
        case .integer(let n): int(n)
        case .unsigned(let n): int(n)
        case .double(let d): double(d)
        case .string(let s): string(s)
        case .array(let values): array(values) { $0.replayValue($1) }
        case .object(let fields):
            raw("{")
            for (i, field) in fields.enumerated() {
                if i != 0 { raw(",") }
                string(field.key)
                raw(":")
                replayValue(field.value)
            }
            raw("}")
        }
    }

    mutating func responses(_ values: [SyntheticResponse]) {
        array(values) { out, response in
            out.raw("{\"body\":")
            out.array(response.body) { $0.int($1) }
            out.raw(",\"key\":")
            out.string(response.key)
            out.raw(",\"status\":")
            out.int(response.status)
            out.raw("}")
        }
    }

    mutating func replayEffects(_ effects: ExternalEffects) {
        raw("{")
        var comma = ""
        if let values = effects.assets {
            raw("\"assets\":")
            array(values) { out, asset in
                out.raw("{\"blake3\":")
                out.string(asset.blake3Hex)
                out.raw(",\"id\":")
                out.string(asset.id)
                out.raw("}")
            }
            comma = ","
        }
        if let values = effects.clockDTSeconds {
            raw(comma + "\"clock_dt_s\":")
            array(values) { $0.double($1) }
            comma = ","
        }
        if let values = effects.ipcResponses {
            raw(comma + "\"ipc_responses\":")
            responses(values)
            comma = ","
        }
        if let values = effects.networkResponses {
            raw(comma + "\"network_responses\":")
            responses(values)
            comma = ","
        }
        if let seed = effects.seed {
            raw(comma + "\"seed\":")
            int(seed)
        }
        raw("}")
    }
}

private extension RunecapJSONReader {
    mutating func responses() throws -> [SyntheticResponse] {
        try array("responses", max: ReplayPlan.maxResponses) { json in
            var item = SyntheticResponse(key: "", status: 0)
            try json.object("response", required: ["key", "status", "body"]) { field, json in
                switch field {
                case "key": item.key = try json.string()
                case "status": item.status = try json.int()
                default: item.body = try json.array("body", max: Runecap.maxDecodeBytes) { try $0.int() }
                }
            }
            return item
        }
    }

    mutating func replayEffects() throws -> ExternalEffects {
        var effects = ExternalEffects()
        try object("effects", required: [],
                   optional: ["assets", "clock_dt_s", "ipc_responses", "network_responses", "seed"]) { key, json in
            switch key {
            case "assets":
                effects.assets = try json.optional { json in
                    try json.array("assets", max: ReplayPlan.maxAssets) { json in
                        var asset = DeclaredAsset(id: "", blake3Hex: "")
                        try json.object("asset", required: ["id", "blake3"]) { field, json in
                            if field == "id" { asset.id = try json.string() }
                            else { asset.blake3Hex = try json.string() }
                        }
                        return asset
                    }
                }
            case "clock_dt_s":
                effects.clockDTSeconds = try json.optional { json in
                    try json.array("clock_dt_s", max: ReplayPlan.maxSteps) { try $0.double() }
                }
            case "ipc_responses": effects.ipcResponses = try json.optional { try $0.responses() }
            case "network_responses": effects.networkResponses = try json.optional { try $0.responses() }
            case "seed": effects.seed = try json.optional { try $0.int() }
            default: throw Error.invalidPayload("unknown effect key")
            }
        }
        return effects
    }
}
