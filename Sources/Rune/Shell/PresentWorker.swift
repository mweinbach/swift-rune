#if !os(WASI)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif os(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

/// Moves a surface's finish, submit and present work to a dedicated thread.
/// A single owner must wait before acquiring, reconfiguring or dropping that
/// surface. Thread-affine renderers can keep their synchronous present path.
public final class PresentWorker {
    public typealias Job = @Sendable () throws -> Void

    private enum State {
        case idle, busy, inline
    }

    /// The worker captures this mailbox alone. An owner's final release can
    /// therefore finish and join a job even when that job is still executing.
    private final class Mailbox: @unchecked Sendable {
        let condition = NSCondition()
        let onStart: @Sendable () -> Void
        var job: Job?
        var completion: Result<Void, Error>?
        var closing = false
        var stopped = false
        #if os(Android)
        var tid: Int32?
        #endif

        init(_ onStart: @escaping @Sendable () -> Void) {
            self.onStart = onStart
        }

        func serve() {
            Thread.current.name = "rune present"
            #if os(macOS)
            _ = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
            #elseif os(Android)
            errno = 0
            let priority = getpriority(PRIO_PROCESS, 0)
            _ = PresentWorker.raiseAndroidPriority(current: priority == -1 && errno != 0 ? nil : priority) {
                setpriority(PRIO_PROCESS, 0, $0) == 0
            }
            condition.withLock { tid = gettid() }
            #endif
            onStart()
            condition.lock()
            defer {
                stopped = true
                condition.broadcast()
                condition.unlock()
            }
            while true {
                while job == nil && !closing { condition.wait() }
                guard let next = job else { return }
                job = nil
                condition.unlock()
                let result: Result<Void, Error>
                #if canImport(ObjectiveC)
                result = autoreleasepool { Result(catching: next) }
                #else
                result = Result(catching: next)
                #endif
                condition.lock()
                completion = result
                condition.signal()
            }
        }
    }

    private let mailbox: Mailbox
    private var state: State = .idle
    #if canImport(Darwin) || os(Android) || canImport(Glibc)
    private let thread: pthread_t
    #endif

    private init?(_ onStart: @escaping @Sendable () -> Void) {
        let mailbox = Mailbox(onStart)
        self.mailbox = mailbox
        #if canImport(Darwin) || os(Android) || canImport(Glibc)
        let any = Unmanaged.passRetained(mailbox)
        #if canImport(Darwin)
        var thread: pthread_t?
        #else
        var thread = pthread_t()
        #endif
        let error = pthread_create(&thread, nil, { raw in
            let context: UnsafeMutableRawPointer? = raw
            guard let context else { return nil }
            let mailbox = Unmanaged<Mailbox>.fromOpaque(context).takeRetainedValue()
            mailbox.serve()
            return nil
        }, any.toOpaque())
        guard error == 0 else {
            any.release()
            return nil
        }
        #if canImport(Darwin)
        self.thread = thread!
        #else
        self.thread = thread
        #endif
        #else
        Thread.detachNewThread { mailbox.serve() }
        #endif
    }

    /// Returns nil if the native thread could not be started.
    public static func spawn() -> PresentWorker? {
        PresentWorker({})
    }

    public static func spawnWithInit(_ onStart: @escaping @Sendable () -> Void) -> PresentWorker? {
        PresentWorker(onStart)
    }

    #if os(Android)
    public var androidTID: Int32? { mailbox.condition.withLock { mailbox.tid } }
    #endif

    @discardableResult
    static func raiseAndroidPriority(current: Int32?, set: (Int32) -> Bool) -> Int32? {
        for target: Int32 in [-8, -4] {
            guard current.map({ $0 > target }) ?? true else { return nil }
            if set(target) { return target }
        }
        return nil
    }

    /// Blocks for the previous job, then returns as soon as this one is sent.
    /// Once a job has failed, subsequent jobs run on the caller's thread.
    public func run(_ job: @escaping Job) throws {
        try wait()
        guard case .idle = state else { return try job() }
        mailbox.condition.lock()
        mailbox.job = job
        state = .busy
        mailbox.condition.signal()
        mailbox.condition.unlock()
    }

    /// Delivers a failed job's original error once, on the owner's thread.
    public func wait() throws {
        guard case .busy = state else { return }
        mailbox.condition.lock()
        while mailbox.completion == nil { mailbox.condition.wait() }
        let result = mailbox.completion!
        mailbox.completion = nil
        mailbox.condition.unlock()
        switch result {
        case .success: state = .idle
        case .failure(let error):
            state = .inline
            throw error
        }
    }

    /// Explicit close reports an outstanding error. Destruction always joins,
    /// but Swift destructors cannot propagate errors to the caller.
    public func close() throws {
        defer { finish() }
        try wait()
    }

    private func finish() {
        state = .inline
        mailbox.condition.lock()
        guard !mailbox.closing else {
            mailbox.condition.unlock()
            return
        }
        mailbox.closing = true
        mailbox.condition.signal()
        #if canImport(Darwin) || os(Android) || canImport(Glibc)
        mailbox.condition.unlock()
        pthread_join(thread, nil)
        #else
        while !mailbox.stopped { mailbox.condition.wait() }
        mailbox.condition.unlock()
        #endif
    }

    deinit { finish() }
}
#endif
