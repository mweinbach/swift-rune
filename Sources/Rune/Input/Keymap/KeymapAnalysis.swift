// crates/rune/src/input/keymap/analysis.rs

/// One possible next key. A shorter action and a longer continuation can coexist.
public struct ChordContinuation: Equatable, Sendable {
    public var chord: Chord
    public var action: String?
    public var hasMore: Bool
}

public enum KeyConflictKind: Equatable, Sendable {
    case exact, prefixOfSecond, prefixOfFirst
}

public struct KeyConflict: Equatable, Sendable {
    public let first: Int
    public let second: Int
    public let kind: KeyConflictKind
    public var isPrefix: Bool { kind != .exact }
}

extension Keymap {
    public func continuations(
        _ prefix: [Chord], context: KeyContext = KeyContext(), rootToLeaf: [KeyContext]? = nil
    ) -> [ChordContinuation] {
        let platform = effectivePlatform
        return continuations(length: prefix.count, context: context, chain: rootToLeaf ?? [context]) {
            $0.starts(with: prefix, on: platform)
        }
    }

    public func pendingContinuations(
        _ machine: ChordMachine, context: KeyContext = KeyContext(), rootToLeaf: [KeyContext]? = nil
    ) -> [ChordContinuation] {
        let keys = machine.pendingKeys
        let platform = effectivePlatform
        return continuations(length: keys.count, context: context, chain: rootToLeaf ?? [context]) { sequence in
            zip(keys, sequence.chords).allSatisfy { $0.stroke.matches($1, on: platform) }
        }
    }

    private func continuations(
        length: Int, context: KeyContext, chain: [KeyContext], matches: (KeySequence) -> Bool
    ) -> [ChordContinuation] {
        guard length > 0, !isEmpty else { return [] }
        let platform = effectivePlatform
        let entries = activeCandidates(on: platform, in: context, chain: chain) { $0.count > length && matches($0) }
        // Keep insertion order but resolve the winner for each complete sequence first.
        var winners: [Candidate] = []
        for entry in entries {
            if let i = winners.firstIndex(where: { $0.binding.sequence.sameKeys(entry.binding.sequence, on: platform) }) {
                if entry.precedes(winners[i]) { winners[i] = entry }
            } else {
                winners.append(entry)
            }
        }
        var result: [ChordContinuation] = []
        for item in winners {
            guard let action = item.binding.action else { continue }
            let chord = item.binding.sequence.chords[length]
            let ends = item.binding.sequence.count == length + 1
            if let index = result.firstIndex(where: { $0.chord.sameKeys(chord, on: platform) }) {
                if ends { result[index].action = action }
                else { result[index].hasMore = true }
            } else {
                result.append(ChordContinuation(chord: chord, action: ends ? action : nil, hasMore: !ends))
            }
        }
        return result
    }

    /// Potential conflicts for a platform, including conditions that may overlap.
    public func detectConflicts(on platform: KeyPlatform? = nil) -> [KeyConflict] {
        let platform = platform ?? effectivePlatform
        let unbinds = bindings.indices.filter { bindings[$0].action == nil && bindings[$0].active(on: platform) }
        let active = bindings.indices.filter { index in
            let entry = bindings[index]
            guard entry.action != nil, entry.active(on: platform) else { return false }
            return !unbinds.contains { other in
                let unbind = bindings[other]
                guard unbind.sequence.sameKeys(entry.sequence, on: platform) else { return false }
                if unbind.predicate == nil && unbind.priorityValue > entry.priorityValue { return true }
                return unbind.predicate == entry.predicate &&
                    (unbind.priorityValue, other) > (entry.priorityValue, index)
            }
        }
        return conflicts(active, platform: platform)
    }

    /// Conflicts remaining after predicates and unbindings in a specific focus chain.
    public func detectConflicts(in context: KeyContext, rootToLeaf: [KeyContext]? = nil) -> [KeyConflict] {
        let platform = effectivePlatform
        let matching = activeCandidates(on: platform, in: context, chain: rootToLeaf ?? [context])
        let active = matching.filter {
            $0.binding.action != nil && !$0.shadowed(by: matching, on: platform, unbindOnly: true)
        }
        return conflicts(active.map(\.index), platform: platform)
    }

    private func conflicts(_ indices: [Int], platform: KeyPlatform) -> [KeyConflict] {
        var result: [KeyConflict] = []
        for (offset, first) in indices.enumerated() {
            let a = bindings[first]
            for second in indices.dropFirst(offset + 1) {
                let b = bindings[second]
                guard a.sequence.clashes(with: b.sequence, on: platform) else { continue }
                let kind: KeyConflictKind
                if a.sequence.count == b.sequence.count {
                    guard a.action != b.action else { continue }
                    kind = .exact
                } else {
                    kind = a.sequence.count < b.sequence.count ? .prefixOfSecond : .prefixOfFirst
                }
                result.append(KeyConflict(first: first, second: second, kind: kind))
            }
        }
        return result
    }
}
