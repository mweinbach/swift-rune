#if !RuneKitCoreOnly || RuneKitCodeEditor
import Rune

/// A fold control's action and displayed line number, including any first-line offset.
public enum FoldLabel: Equatable, Sendable {
    case expand(Int)
    case collapse(Int)

    func resolve(_ labels: ((Self) -> String?)?) -> String {
        if let local = labels?(self).flatMap(kitNonblank) { return local }
        switch self {
        case let .expand(line):
            return kitNonblank(RuneLabels.shared.label(for: .expandFold(line))) ?? "Expand fold at line \(line)"
        case let .collapse(line):
            return kitNonblank(RuneLabels.shared.label(for: .collapseFold(line))) ?? "Collapse fold at line \(line)"
        }
    }
}
#endif
