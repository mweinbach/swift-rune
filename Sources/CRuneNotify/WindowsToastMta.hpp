#pragma once

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <future>
#include <memory>
#include <mutex>
#include <thread>
#include <utility>

namespace rune_notify {

// Activated can be delivered after a cancellation, even if remove_Activated
// has already returned. The handler keeps its own copy of this shared flag.
class ActivationGate {
    std::shared_ptr<std::atomic<bool>> live = std::make_shared<std::atomic<bool>>(true);
public:
    void cancel() const noexcept { live->store(false, std::memory_order_release); }
    bool isLive() const noexcept { return live->load(std::memory_order_acquire); }
};

// Every operation on a retained toast runs on the thread that initialized its
// apartment. The worker never holds its mutex during a task or task destruction.
// Apartment is a scoped, thread-confined guard, also used by the portable tests.
template<class Apartment>
class MtaDispatcher {
public:
    using Task = std::function<void()>;
    using Spawn = std::function<std::thread(Task)>;
private:
    using Reply = std::shared_ptr<std::promise<bool>>;
    struct Work { Task task; Reply done; };
    enum State { idle, starting, running, failed, stopping };
    State state = idle;
    std::mutex mutex;
    std::condition_variable changed;
    std::deque<Work> pending;
    std::thread worker;
    Spawn spawn;

    static bool invoke(Task& task) noexcept {
        try {
            task();
            return true;
        } catch (...) { return false; }
    }

    void run() noexcept {
        try {
            Apartment apartment;
            const bool ready = static_cast<bool>(apartment);
            {
                std::lock_guard<std::mutex> lock(mutex);
                state = ready ? running : failed;
            }
            changed.notify_all();
            if (!ready) return;
            for (;;) {
                Work work;
                {
                    std::unique_lock<std::mutex> lock(mutex);
                    changed.wait(lock, [&] { return state == stopping || !pending.empty(); });
                    if (pending.empty()) return;
                    work = std::move(pending.front());
                    pending.pop_front();
                }
                const bool ok = invoke(work.task);
                work.task = nullptr;
                if (work.done) work.done->set_value(ok);
            }
        } catch (...) {
            // An unavailable apartment disables this instance permanently.
            // Dropping outstanding replies unblocks synchronous callers.
            std::deque<Work> abandoned;
            {
                std::lock_guard<std::mutex> lock(mutex);
                state = failed;
                abandoned.swap(pending);
            }
            changed.notify_all();
        }
    }

    bool start(std::unique_lock<std::mutex>& lock) {
        if (state == idle) {
            state = starting;
            try {
                Task entry = [this] { run(); };
                worker = spawn ? spawn(std::move(entry)) : std::thread(std::move(entry));
            } catch (...) {
                state = idle;
                return false;
            }
            if (!worker.joinable()) {
                state = idle;
                return false;
            }
        }
        changed.wait(lock, [&] { return state != starting; });
        return state == running;
    }

public:
    explicit MtaDispatcher(Spawn launch = {}) : spawn(std::move(launch)) {}
    MtaDispatcher(const MtaDispatcher&) = delete;
    MtaDispatcher& operator=(const MtaDispatcher&) = delete;
    ~MtaDispatcher() {
        {
            std::lock_guard<std::mutex> lock(mutex);
            state = stopping;
        }
        changed.notify_all();
        if (worker.joinable()) worker.join();
    }

    // On startup failure the task has not been moved from. In particular,
    // callers must never fall back to detaching a COM object on a UI thread.
    bool tryAsync(Task&& task) noexcept {
        try {
            std::unique_lock<std::mutex> lock(mutex);
            if (!start(lock)) return false;
            pending.emplace_back();
            pending.back().task = std::move(task);
            lock.unlock();
            changed.notify_one();
            return true;
        } catch (...) { return false; }
    }

    bool runSync(Task&& task) noexcept {
        try {
            std::unique_lock<std::mutex> lock(mutex);
            if (!start(lock)) return false;
            if (worker.get_id() == std::this_thread::get_id()) {
                lock.unlock();
                return invoke(task);
            }
            auto done = std::make_shared<std::promise<bool>>();
            auto reply = done->get_future();
            pending.emplace_back();
            pending.back().task = std::move(task);
            pending.back().done = std::move(done);
            lock.unlock();
            changed.notify_one();
            return reply.get();
        } catch (...) { return false; }
    }
};
}
