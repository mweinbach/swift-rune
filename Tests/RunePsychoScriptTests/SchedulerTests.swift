#if !RunePsychoScriptRuntimeOnly
import Testing
@testable import RunePsychoScript

@Suite("Rune script scheduling")
struct SchedulerTests {
    private func start(_ source: String, setup: ((Host) throws -> Void)? = nil,
                       log: @escaping (LogLevel, String) -> Void = { _, _ in }) throws -> ScriptVM {
        let queue = CompletionQueue()
        let vm = try ScriptVM(limits: .init(timeLimit: 3), queue: queue, setup: setup, log: log)
        queue.beginStaging(vm.id)
        try vm.load(Sources.single(source).compile(), clock: 0)
        queue.commit(vm.id)
        vm.scheduler.drainDefers(vm.ctx)
        return vm
    }
    private func state(_ vm: ScriptVM) throws -> ScriptData {
        ScriptData.fromVal(vm.ctx, try vm.ctx.callFnVal(vm.requireFunction("state")))
    }

    @Test func timersCancellationSignalsAndClock() throws {
        let vm = try start("""
            const output = [];
            const controller = new AbortController();
            const signal = AbortSignal.any([controller.signal, AbortSignal.timeout(40)]);
            signal.addEventListener("abort", () => output.push(signal.reason.name));
            task.delay(0.2, () => output.push("b1"));
            task.delay(0.1, () => output.push("a1"));
            task.delay(0.1, () => output.push("a2"));
            task.delay(0.2, () => output.push("b2"));
            const cancelled = task.delay(0.05, () => output.push("no"));
            task.cancel(cancelled);
            const cleared = setTimeout(() => output.push("cleared"), 50);
            clearTimeout(cleared);
            task.defer(() => output.push("first"));
            module.exports = {state: () => output};
            """)
        #expect(try state(vm) == ["first"])
        vm.scheduler.poll(vm.ctx, now: 0.35)
        #expect(try state(vm) == ["first", "TimeoutError", "a1", "a2", "b1", "b2"])
        #expect(vm.scheduler.errors.isEmpty && vm.scheduler.nextDeadline == nil)
    }

    @Test func periodsRescheduleAndCancelledTasksStayStopped() throws {
        let vm = try start("""
            let count = 0, cancelled = 0, elapsed = 0;
            const interval = setInterval(() => { if (++count === 3) clearInterval(interval); }, 50);
            const job = task.spawn(async () => { for (;;) { await task.wait(.1); cancelled++; } });
            task.cancel(job);
            task.spawn(async () => { elapsed = await task.wait(.1); });
            module.exports = { state: () => [count, cancelled, elapsed > 0.09] };
            """)
        for tick in 1...5 { vm.scheduler.poll(vm.ctx, now: Double(tick) * 0.15) }
        #expect(try state(vm) == [3, 0, true])
        #expect(vm.scheduler.nextDeadline == nil && vm.scheduler.errors.isEmpty)
    }

    @Test func timeoutsCannotCancelTasksAndChurnIsBounded() throws {
        let vm = try start("""
            let n = 0;
            task.delay(.1, () => n++);
            const id = setTimeout(() => n++, 100);
            task.cancel(id);
            for (let i = 0; i < 5000; i++) task.cancel(task.delay(2000+i, () => n++));
            module.exports = {state: () => n};
            """)
        #expect(vm.scheduler.timerCount <= vm.scheduler.parkedCount * 2 + 64)
        vm.scheduler.poll(vm.ctx, now: 1)
        #expect(try state(vm) == 2)
    }

    @Test func reentrantDefersPreserveOrderingAtBatchLimit() throws {
        let vm = try start("""
            let seen = [];
            module.exports = {
              start() {
                task.defer(() => { seen.push(1); task.defer(() => seen.push(4)); });
                task.defer(() => { seen.push(2); throw Error("still drain"); });
                task.cancel(task.defer(() => seen.push("cancelled")));
                task.defer(() => seen.push(3));
              },
              state() { return seen; }
            };
            """)
        vm.scheduler.deferBatchLimit = 2
        _ = try vm.ctx.callFnVal(vm.requireFunction("start"))
        #expect(vm.scheduler.drainDefers(vm.ctx) == 2)
        #expect(try state(vm) == [1,2])
        #expect(vm.scheduler.hasLiveDefers)
        #expect(vm.scheduler.drainDefers(vm.ctx) == 2)
        #expect(try state(vm) == [1,2,3,4])
        #expect(!vm.scheduler.hasDefers)
        #expect(vm.scheduler.errors.count(where: { $0.message.contains("remaining tasks") }) == 1)
        #expect(vm.scheduler.errors.contains { $0.message.contains("still drain") })
    }

    @Test func hostPromiseResumesOnlyOnPollAndAbortDisposesOnce() throws {
        var reply: Completer?
        var lines: [LogLine] = []
        let vm = try start("""
            const io = require("@test/io");
            const seen = [];
            io.work(5).then(n => seen.push(n));
            io.events.Connect(value => seen.push(value));
            task.signal.addEventListener("abort", () => console.warn(task.signal.reason.message));
            module.exports = { state: () => seen };
            """, setup: { host in
                let work = try host.asyncFunction("work") { _, args, done in
                    #expect(args.first?.asI64 == 5)
                    reply = done
                }
                let events = try host.signal("message")
                host.registerModule("@test/io", host.ctx.newObjectWith([("work", work), ("events", events)]))
            }, log: { lines.append(LogLine($0, $1)) })
        let done = try #require(reply)
        #expect(try vm.fire("message", ["event"]))
        done.complete(7)
        #expect(try state(vm) == ["event"])
        vm.scheduler.poll(vm.ctx, now: 1)
        #expect(try state(vm) == ["event",7])
        #expect(vm.scheduler.jobs.isEmpty)
        #expect(vm.dispose("reload").isEmpty)
        _ = vm.dispose("ignored")
        #expect(lines == [LogLine(.warn, "reload")])
    }

    @Test func unhandledRejectionsPreserveDiagnostic() throws {
        let vm = try start("Promise.reject(Error('lost')); module.exports = {};")
        #expect(vm.scheduler.errors.count == 1)
        #expect(vm.scheduler.errors.first?.message.contains("Unhandled promise rejection: Error: lost") == true)
        #expect(vm.scheduler.errors.first?.message.contains("init.js:1:") == true)
    }
}
#endif
