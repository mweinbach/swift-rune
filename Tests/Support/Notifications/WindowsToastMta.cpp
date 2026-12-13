// Deterministic version of the Windows dispatcher and cancellation tests.
// Uses the production dispatcher with a noncopyable mock apartment.
#include "../../../Sources/CRuneNotify/WindowsToastMta.hpp"
#include "../../../Sources/CRuneNotify/WindowsToastHistory.hpp"
#include "../../../Sources/CRuneNotify/WindowsToastRemoval.hpp"
#include <cassert>
#include <chrono>
#include <stdexcept>

using namespace rune_notify;
using namespace std::chrono_literals;
static std::atomic<int> opens{0}, closes{0};
static thread_local bool inside = false;
static bool allowEntry = true;

struct TestApartment {
    TestApartment() {
        assert(!inside);
        inside = true;
        ++opens;
    }
    ~TestApartment() {
        assert(inside);
        inside = false;
        ++closes;
    }
    TestApartment(const TestApartment&) = delete;
    TestApartment& operator=(const TestApartment&) = delete;
    explicit operator bool() const { return allowEntry; }
};

using Dispatcher = MtaDispatcher<TestApartment>;

static void lifetimeAndReentrancy() {
    std::thread::id caller = std::this_thread::get_id(), worker;
    const int initial = opens;
    std::atomic<unsigned> executed{0};
    {
        Dispatcher queue;
        assert(queue.runSync([&] {
            worker = std::this_thread::get_id();
            assert(inside && worker != caller);
            assert(queue.runSync([&] {
                assert(inside && worker == std::this_thread::get_id());
                ++executed;
            }));
            assert(executed == 1);
            assert(!queue.runSync([] { throw std::runtime_error("nested task"); }));
        }));
        assert(!inside && opens == initial + 1 && closes == initial);
        assert(!queue.runSync([] { throw std::runtime_error("synchronous task"); }));
        assert(queue.tryAsync([] { throw std::runtime_error("asynchronous task"); }));
        std::vector<std::thread> submitters;
        for (int i = 0; i < 12; ++i) {
            submitters.emplace_back([&] {
                assert(!inside);
                assert(queue.runSync([&] {
                    assert(inside && worker == std::this_thread::get_id());
                    ++executed;
                }));
                assert(!inside);
            });
        }
        for (auto& thread : submitters) thread.join();
        assert(opens == initial + 1 && closes == initial);
        assert(queue.tryAsync([&] {
            assert(inside && worker == std::this_thread::get_id());
            ++executed;
        }));
    }
    // Shutdown drains accepted work before leaving the apartment.
    assert(executed == 14 && closes == initial + 1);
}

static void startupFailures() {
    unsigned launched = 0;
    Dispatcher queue([&](Dispatcher::Task entry) -> std::thread {
        if (++launched <= 2) throw std::runtime_error("thread limit");
        return std::thread(std::move(entry));
    });
    unsigned ran = 0;
    Dispatcher::Task work = [&] { ++ran; };
    assert(!queue.runSync(std::move(work)) && work);
    assert(!queue.tryAsync(std::move(work)) && work);
    assert(ran == 0);
    assert(queue.runSync(std::move(work)));
    assert(launched == 3 && ran == 1);

    const int before = opens;
    allowEntry = false;
    Dispatcher disabled;
    assert(!disabled.runSync([&] { ++ran; }));
    allowEntry = true;
    assert(!disabled.runSync([&] { ++ran; }));
    assert(!disabled.tryAsync([&] { ++ran; }));
    assert(opens == before + 1 && ran == 1);
}

struct Toast {
    Name tag, group;
    ActivationGate gate{};
    bool matches(const wchar_t* app, const wchar_t* key) const {
        return Name(app) == L"app" && key == tag;
    }
    bool matches_group(const wchar_t* app, const wchar_t* key) const {
        return Name(app) == L"app" && key == group;
    }
};

static void suppressClickDuringAsyncDetachment() {
    ToastHistory<Toast> history;
    Toast one{L"first", L"g1"}, two{L"second", L"g2"};
    auto listener = one.gate;
    assert(!history.insert(L"app", L"first", &one));
    assert(!history.insert(L"app", L"second", &two));
    assert(!history.remove_tag_in_group(L"app", L"first", L"g2"));
    assert(!history.remove_tag_in_group(L"other", L"first", L"g1"));
    assert(listener.isLive() && two.gate.isLive());

    Dispatcher queue;
    std::promise<void> waiting, resume;
    auto blocked = waiting.get_future(), resumed = resume.get_future();
    bool detached = false;
    assert(queue.tryAsync([&] {
        waiting.set_value();
        assert(resumed.wait_for(5s) == std::future_status::ready);
    }));
    assert(blocked.wait_for(5s) == std::future_status::ready);
    auto* removed = history.remove_tag_in_group(L"app", L"first", L"g1");
    assert(removed == &one);
    removed->gate.cancel();
    assert(queue.tryAsync([&] {
        assert(!listener.isLive() && inside);
        detached = true;
    }));
    assert(!listener.isLive() && !detached && two.gate.isLive());
    resume.set_value();
    assert(queue.runSync([&] { assert(detached && !listener.isLive()); }));
    assert(history.size() == 1 && history.find(L"app", L"second") == &two);
}

static void removalRetryAndFairness() {
    RemovalBatches queue;
    assert(queue.submit({L"app", {}, 1, {{L"a", L"chat", 1}}}));
    queue.unavailable(); // OS could not spawn the thread.
    assert(queue.submit({L"app", {}, 2, {{L"b", L"chat", 2}}}));
    assert(!queue.submit({L"other", {}, 3, {}}));
    RemovalQueue batch;
    queue.take(batch);
    assert(batch.size() == 2 && batch.front().targets.size() == 2);
    assert(!queue.submit({L"app", {}, 4, {{L"a", L"chat", 4}}}));
    assert(queue.finish(batch, true));
    batch.clear();
    queue.take(batch);
    assert(batch.size() == 2 && batch.front().targets.size() == 2);
    assert(batch.front().targets.front().seq == 4 && batch.front().targets.back().seq == 2);
    assert(queue.finish(batch, true));
    batch.clear();
    queue.take(batch);
    assert(!queue.submit({L"new", {}, 5, {}}));
    assert(queue.finish(batch, true)); // Exhausted batch is dropped, newer work remains.
    batch.clear();
    queue.take(batch);
    assert(batch.size() == 1 && batch.front().app == L"new");
    assert(!queue.finish(batch, false));
    assert(queue.submit({L"later", {}, 6, {}}));
}

int main() {
    lifetimeAndReentrancy();
    startupFailures();
    suppressClickDuringAsyncDetachment();
    removalRetryAndFairness();
    assert(opens == closes);
}
