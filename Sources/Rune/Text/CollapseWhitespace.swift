@inline(__always)
private func collapsible(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0xA0, 0x2007, 0x202F: false
    default: scalar.properties.isWhitespace
    }
}

@inline(__always)
private func isCombiningMark(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark: true
    default: false
    }
}

/// A normalized label contains no breaking whitespace other than isolated
/// ASCII spaces. A leading space is allowed as a combining mark's base.
internal func isWhitespaceCollapsed(_ text: String) -> Bool {
    guard let first = text.utf8.first else { return true }
    if first == 32 { return isCollapsedUnicode(text) }
    var previousSpace = false
    for b in text.utf8 {
        if b >= 128 { return isCollapsedUnicode(text) }
        if b == 32 {
            if previousSpace { return false }
            previousSpace = true
        } else {
            if b >= 9 && b <= 13 { return false }
            previousSpace = false
        }
    }
    return !previousSpace
}

private func isCollapsedUnicode(_ text: String) -> Bool {
    var scalars = text.unicodeScalars.makeIterator()
    guard let first = scalars.next() else { return true }
    if collapsible(first) {
        guard first == " ", let next = scalars.next(), isCombiningMark(next) else { return false }
    }
    var previousSpace = false
    while let c = scalars.next() {
        if collapsible(c) {
            guard c == " ", !previousSpace else { return false }
            previousSpace = true
        } else {
            previousSpace = false
        }
    }
    return !previousSpace
}

internal func collapseWhitespaceRuns(_ text: String) -> String {
    let scalars = text.unicodeScalars
    var out = String()
    out.reserveCapacity(text.utf8.count)
    var chunkStart = scalars.startIndex
    var pending = false
    var hasBase = false
    for index in scalars.indices {
        let scalar = scalars[index]
        if collapsible(scalar) {
            if chunkStart < index { out.unicodeScalars.append(contentsOf: scalars[chunkStart..<index]) }
            chunkStart = scalars.index(after: index)
            pending = true
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: hasBase = false
            default: hasBase = true
            }
        } else if pending {
            if !out.isEmpty || hasBase && isCombiningMark(scalar) { out.append(" ") }
            pending = false
        }
    }
    if chunkStart < scalars.endIndex { out.unicodeScalars.append(contentsOf: scalars[chunkStart...]) }
    return out
}

/// Make a one-line preview by reducing breaking whitespace to one ASCII
/// space and trimming the edges. Nonbreaking spaces, figure spaces, joiners
/// and combining-mark sequences keep their original UTF-8 representation.
public func collapseWhitespace(_ text: String) -> String {
    isWhitespaceCollapsed(text) ? text : collapseWhitespaceRuns(text)
}

/// Consume a label, retaining its original storage when already normalized.
public func collapseWhitespaceOwned(_ text: consuming String) -> String {
    if isWhitespaceCollapsed(text) { return text }
    return collapseWhitespaceRuns(text)
}
