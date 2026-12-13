#if os(Windows)
import CRuneWin32

/// Raise the priority of matching named threads in this process to a
/// Windows `THREAD_PRIORITY_*` floor. Returns the number actually raised.
/// The predicate is called synchronously only for threads below the floor.
@discardableResult
public func raiseThreads(named: (String) -> Bool, floor: Int32) -> Int {
    withoutActuallyEscaping(named) { predicate in
        var predicate = predicate
        return withUnsafeMutablePointer(to: &predicate) { context in
            Int(rune_win_raise_threads(context, { raw, name in
                guard let raw, let name else { return 0 }
                let matches = raw.assumingMemoryBound(to: ((String) -> Bool).self).pointee
                return matches(String(decodingCString: name, as: UTF16.self)) ? 1 : 0
            }, floor))
        }
    }
}
#endif

/// Keep the first observation order so successive watchdog reports can
/// identify repeated workers without listing one line per compiler thread.
struct Win32ThreadSummary {
    private struct Group: Hashable {
        var name: String
        var priority: Int32
    }
    private var order: [Group] = []
    private var counts: [Group: Int] = [:]

    mutating func record(_ name: String?, _ priority: Int32) {
        let key = Group(name: name.flatMap { $0.isEmpty ? nil : $0 } ?? "?", priority: priority)
        if counts[key] == nil { order.append(key) }
        counts[key, default: 0] += 1
    }

    var text: String {
        order.map { key in
            let count = counts[key] ?? 0
            let row = "\(key.name) (\(key.priority))"
            return count > 1 ? row + " x\(count)" : row
        }.joined(separator: ", ")
    }

    #if os(Windows)
    static func current() -> String {
        var report = Self()
        withUnsafeMutablePointer(to: &report) { context in
            rune_win_visit_threads(context) { raw, name, priority in
                guard let raw else { return }
                raw.assumingMemoryBound(to: Win32ThreadSummary.self).pointee.record(
                    name.map { String(decodingCString: $0, as: UTF16.self) }, priority)
            }
        }
        return report.text
    }
    #endif
}
