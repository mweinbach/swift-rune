/// Scene names on the command line and in the playground identify their
/// exact UTF-8 bytes. Swift dictionaries fold canonically equivalent strings,
/// so keep extra spellings beside the original dictionary API.
struct SceneRegistry<State> {
    typealias Action = (inout State, inout Tx) -> Void

    var order: [String]
    private var variants: [TextUTF8Key: Action] = [:]
    var dictionary: [String: Action] {
        didSet {
            // Direct mutation of the Swift dictionary can remove a whole
            // family. Never apply a stale preset after that key is gone.
            guard !variants.isEmpty else { return }
            variants = variants.filter { key, _ in
                guard let old = oldValue.index(forKey: key.source),
                      let new = dictionary.index(forKey: key.source) else { return false }
                return TextUTF8Key.equalBytes(oldValue[old].key, dictionary[new].key)
            }
        }
    }

    init(_ handlers: [String: Action] = [:], order: [String] = []) {
        self.dictionary = handlers
        self.order = order
    }

    var isEmpty: Bool { dictionary.isEmpty }

    subscript(_ name: String) -> Action? {
        guard let index = dictionary.index(forKey: name) else { return nil }
        let entry = dictionary[index]
        if TextUTF8Key.equalBytes(entry.key, name) { return entry.value }
        return variants[TextUTF8Key(name)]
    }

    mutating func register(_ name: String, _ action: @escaping Action) {
        if let index = dictionary.index(forKey: name),
           !TextUTF8Key.equalBytes(dictionary[index].key, name) {
            variants[TextUTF8Key(name)] = action
        } else {
            dictionary[name] = action
        }
        if !order.contains(where: { TextUTF8Key.equalBytes($0, name) }) { order.append(name) }
    }

    /// Builders preserve registration order. A direct dictionary assignment
    /// may introduce unordered names, listed after the explicitly ordered ones.
    var names: [String] {
        var seen = Set<TextUTF8Key>()
        var result = order.filter { self[$0] != nil && seen.insert(TextUTF8Key($0)).inserted }
        var remainder = dictionary.keys.filter { !seen.contains(TextUTF8Key($0)) }
        remainder.append(contentsOf: variants.keys.filter { !seen.contains($0) }.map(\.source))
        result.append(contentsOf: remainder.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        return result
    }
}
