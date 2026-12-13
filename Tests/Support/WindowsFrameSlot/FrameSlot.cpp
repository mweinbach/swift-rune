// crates/rune/src/window/win32/slot{,_tp}_tests.rs
#include "FrameSlot.hpp"
#include "FrameIdleWait.hpp"
#include <stdio.h>
#include <stdlib.h>

#define CHECK(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "Line %d: %s (last error %lu)\n", __LINE__, #expr, GetLastError()); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

using Slot = RuneWinFrameSlot;
using State = Slot::State;
constexpr UINT frameReady = WM_APP + 99;

static HANDLE semaphore(LONG value = 0) {
    HANDLE result = CreateSemaphoreW(nullptr, value, 200, nullptr);
    CHECK(result);
    return result;
}

static ULONG_PTR receive(HWND window) {
    ULONGLONG begin = GetTickCount64();
    MSG message{};
    do {
        if (PeekMessageW(&message, window, frameReady, frameReady, PM_REMOVE))
            return message.wParam;
        MsgWaitForMultipleObjects(0, nullptr, FALSE, 10, QS_POSTMESSAGE);
    } while (GetTickCount64() - begin < 3000);
    fprintf(stderr, "Frame-slot callback did not deliver a ticket\n");
    exit(EXIT_FAILURE);
}

static LONGLONG ticks(FILETIME value) {
    LARGE_INTEGER result{};
    result.LowPart = value.dwLowDateTime;
    result.HighPart = static_cast<LONG>(value.dwHighDateTime);
    return result.QuadPart;
}

static void deadlines() {
    FILETIME result{};
    CHECK(!Slot::relativeFiletime(INFINITE, result));
    CHECK(Slot::relativeFiletime(0, result) && ticks(result) == 0);
    CHECK(Slot::relativeFiletime(100, result) && ticks(result) == -1000000LL);
    CHECK(Slot::relativeFiletime(INFINITE - 1, result) && ticks(result) == -42949672940000LL);
    CHECK(Slot::timeoutBudget(0) == 50);
    CHECK(Slot::timeoutBudget(1) == 100);
    CHECK(Slot::timeoutBudget(26) == 3355443200U);
    CHECK(Slot::timeoutBudget(27) == MAXDWORD);
    CHECK(Slot::timeoutBudget(MAXDWORD) == MAXDWORD);
}

static void reserve(HWND window) {
    // A second release can already be available when the first draw starts.
    HANDLE sem = semaphore(2);
    Slot slot;
    slot.setWake(window, frameReady);
    CHECK(slot.take(sem) && slot.state() == State::Claimed);
    CHECK(slot.take(sem) && slot.state() == State::Claimed); // Quiet skip leaves the claim intact.
    slot.presented(sem);
    CHECK(slot.state() == State::Owed && slot.unpaidCount() == 0);
    CHECK(slot.armAfterPresent(sem) && slot.state() == State::Ready);
    CHECK(WaitForSingleObject(sem, 0) == WAIT_TIMEOUT);
    CHECK(slot.armAfterPresent(sem) && slot.state() == State::Ready);
    CHECK(slot.take(sem) && slot.state() == State::Claimed);
    slot.presented(sem);
    CHECK(!slot.take(sem, INFINITE)); // A third frame must wait.
    CHECK(ReleaseSemaphore(sem, 2, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::Ready);
    CHECK(slot.take(sem) && slot.state() == State::Claimed);
    CHECK(WaitForSingleObject(sem, 0) == WAIT_OBJECT_0); // Wait did not drain the second release.

    CHECK(ReleaseSemaphore(sem, 80, nullptr));
    slot.presented(sem);
    CHECK(slot.take(sem));
    LONG previous = -1;
    CHECK(ReleaseSemaphore(sem, 1, &previous));
    CHECK(previous == 79);
    slot.presented(sem);
    CHECK(slot.take(sem));
    CHECK(ReleaseSemaphore(sem, 1, &previous));
    CHECK(previous == 79);
    CHECK(CloseHandle(sem));
}

static void latencyOne(HWND window) {
    Slot slot;
    slot.setWake(window, frameReady);
    HANDLE sem = semaphore(1);
    CHECK(slot.take(sem) && slot.state() == State::Claimed);
    slot.presented(sem);
    CHECK(!slot.take(sem, INFINITE));
    CHECK(ReleaseSemaphore(sem, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::Ready);
    slot.presented(sem);
    CHECK(!slot.take(sem, INFINITE));
    slot.reset();
    CHECK(CloseHandle(sem));
}

static void directPresent(HWND window) {
    Slot slot;
    slot.setWake(window, frameReady);
    HANDLE sem = semaphore(2);
    slot.presented(sem); // First handover frame bypassed take.
    CHECK(slot.unpaidCount() == 0 && slot.state() == State::Owed);
    CHECK(slot.take(sem) && slot.state() == State::Claimed);
    slot.presented(sem);
    CHECK(!slot.take(sem, INFINITE));
    CHECK(ReleaseSemaphore(sem, 1, nullptr));
    ULONG_PTR alreadySignalled = receive(window);
    slot.presented(sem); // Its release was already consumed on the wait thread.
    CHECK(slot.unpaidCount() == 0 && slot.cameBack(alreadySignalled) == Slot::Stale);
    CHECK(!slot.take(sem, INFINITE));
    ULONG_PTR abandoned = slot.activeTicket();
    slot.presented(sem); // No release yet. The IO callback can no longer run.
    CHECK(slot.unpaidCount() == 1 && slot.cameBack(abandoned) == Slot::Stale);
    CHECK(!slot.take(sem, INFINITE));
    CHECK(ReleaseSemaphore(sem, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::DebtPaid);
    CHECK(slot.unpaidCount() == 0 && slot.afterDebt() && slot.state() == State::Owed);
    for (int i = 0; i < 5; ++i) {
        CHECK(!slot.take(sem, 0));
        CHECK(slot.cameBack(receive(window)) == (i == 4 ? Slot::RecreateSurface : Slot::TimedOut));
    }
    CHECK(!slot.afterDebt() && slot.state() == State::Owed);
    ULONGLONG waited = 0;
    CHECK(slot.takeLastWaitUs(waited) && !slot.takeLastWaitUs(waited));
    CHECK(CloseHandle(sem));
}

static void timedWait(HWND window) {
    Slot slot;
    slot.setWake(window, frameReady);
    HANDLE sem = semaphore();
    slot.presented();
    CHECK(!slot.take(sem, 0));
    CHECK(slot.cameBack(receive(window)) == Slot::TimedOut);
    ULONGLONG waited = 0;
    CHECK(!slot.takeLastWaitUs(waited));
    Sleep(20);
    CHECK(!slot.take(sem, INFINITE));
    CHECK(ReleaseSemaphore(sem, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::Ready);
    CHECK(slot.take(sem) && slot.takeLastWaitUs(waited) && waited >= 10000);
    CHECK(!slot.takeLastWaitUs(waited));
    slot.presented(sem);
    CHECK(ReleaseSemaphore(sem, 1, nullptr));
    CHECK(slot.take(sem) && !slot.takeLastWaitUs(waited));
    CHECK(CloseHandle(sem));
}

static void largeDebtAndReplacement(HWND window) {
    Slot slot;
    slot.setWake(window, frameReady);
    HANDLE sem = semaphore();
    for (int i = 0; i < 70; ++i) slot.presented(sem);
    CHECK(slot.unpaidCount() == 70);
    CHECK(ReleaseSemaphore(sem, 72, nullptr));
    CHECK(!slot.take(sem, INFINITE));
    CHECK(slot.unpaidCount() == 70 - Slot::maxDrain);
    CHECK(slot.cameBack(receive(window)) == Slot::Ready);
    CHECK(!slot.unpaidCount());
    CHECK(WaitForSingleObject(sem, 0) == WAIT_OBJECT_0);
    CHECK(WaitForSingleObject(sem, 0) == WAIT_TIMEOUT);
    CHECK(slot.take(sem) && slot.state() == State::Claimed);
    HANDLE other = semaphore(1);
    CHECK(slot.take(other) && slot.matches(other) && slot.state() == State::Claimed);
    CHECK(WaitForSingleObject(other, 0) == WAIT_TIMEOUT);
    slot.presented(other);
    slot.presented(other);
    CHECK(slot.unpaidCount() == 1);
    CHECK(!slot.take(sem, INFINITE) && slot.matches(sem) && !slot.unpaidCount());
    CHECK(ReleaseSemaphore(sem, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::Ready);
    CHECK(CloseHandle(sem) && CloseHandle(other));
}

static void reuseAndTickets(HWND window) {
    HANDLE sem = semaphore();
    HANDLE copy = nullptr;
    CHECK(DuplicateHandle(GetCurrentProcess(), sem, GetCurrentProcess(), &copy, 0, FALSE, DUPLICATE_SAME_ACCESS));
    Slot slot;
    slot.setWake(window, frameReady);
    PTP_WAIT registration = nullptr;
    ULONG_PTR last = 0;
    for (int i = 0; i < 8; ++i) {
        slot.presented();
        CHECK(!slot.armAfterPresent(i % 2 == 0 ? sem : copy, INFINITE));
        CHECK(slot.matches(sem) && slot.matches(copy));
        if (!registration) registration = slot.waitHandle();
        CHECK(registration && slot.waitHandle() == registration);
        ULONG_PTR current = slot.activeTicket();
        CHECK(current > last);
        CHECK(slot.cameBack(current) == Slot::Stale);
        CHECK(slot.cameBack(0) == Slot::Stale);
        CHECK(slot.cameBack(last) == Slot::Stale);
        CHECK(slot.cameBack(current + 1) == Slot::Stale);
        CHECK(!slot.take(sem) && slot.activeTicket() == current);
        slot.reconfigured(copy);
        CHECK(slot.activeTicket() == current);
        CHECK(ReleaseSemaphore(copy, 1, nullptr));
        ULONG_PTR delivered = receive(window);
        CHECK(delivered == current);
        CHECK(WaitForSingleObject(sem, 0) == WAIT_TIMEOUT);
        CHECK(slot.cameBack(current + 1) == Slot::Stale);
        CHECK(slot.cameBack(delivered) == Slot::Ready);
        CHECK(slot.cameBack(delivered) == Slot::Stale);
        CHECK(slot.state() == State::Ready && slot.take(copy));
        CHECK(slot.state() == State::Claimed);
        last = current;
    }
    CHECK(CloseHandle(copy));
    CHECK(CloseHandle(sem));
}

static void replacement(HWND window) {
    Slot slot;
    slot.setWake(window, frameReady);
    HANDLE first = semaphore();
    slot.presented();
    CHECK(!slot.take(first, 0));
    ULONG_PTR old = receive(window);
    CHECK(old == slot.activeTicket());
    CHECK(CloseHandle(first));
    HANDLE replacement = semaphore();
    CHECK(!slot.matches(replacement));
    slot.reconfigured(replacement);
    CHECK(slot.state() == State::Free && !slot.waitHandle());
    CHECK(slot.cameBack(old) == Slot::Stale);
    slot.presented();
    CHECK(!slot.take(replacement, 0));
    CHECK(slot.matches(replacement));
    ULONG_PTR current = receive(window);
    CHECK(current != old && current == slot.activeTicket());
    CHECK(slot.cameBack(old) == Slot::Stale);
    CHECK(slot.cameBack(current) == Slot::TimedOut);
    CHECK(slot.state() == State::Owed && slot.timeoutCount() == 1);
    CHECK(!slot.take(replacement, INFINITE));
    CHECK(slot.take(nullptr) && !slot.waitHandle());
    CHECK(slot.state() == State::Free);
    slot.presented();
    CHECK(!slot.take(replacement, INFINITE));
    slot.reset();
    CHECK(slot.state() == State::Free && !slot.activeTicket());
    CHECK(CloseHandle(replacement));
    slot.presented();
    CHECK(slot.take(replacement) && slot.state() == State::Free);
}

static void probes(HWND window) {
    Slot slot;
    slot.setWake(window, frameReady);
    HANDLE never = semaphore();
    PTP_WAIT registration = nullptr;
    slot.presented();
    for (DWORD p = 0; p < 2; ++p) {
        DWORD budget = Slot::timeoutBudget(p);
        for (DWORD i = 0; i < budget; ++i) {
            CHECK(!slot.take(never, 0));
            if (!registration) registration = slot.waitHandle();
            CHECK(registration && registration == slot.waitHandle());
            Slot::CameBack outcome = slot.cameBack(receive(window));
            if (i + 1 == budget) {
                CHECK(outcome == Slot::Probe && slot.state() == State::Probing);
                CHECK(slot.probeCount() == p + 1);
            } else {
                CHECK(outcome == Slot::TimedOut && slot.state() == State::Owed);
                CHECK(slot.timeoutCount() == i + 1);
            }
        }
        CHECK(slot.take(never));
        slot.presented();
        CHECK(slot.probeCount() == p + 1);
    }
    CHECK(slot.unpaidCount() == 2);
    CHECK(!slot.take(never, INFINITE));
    CHECK(ReleaseSemaphore(never, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::DebtPaid && slot.unpaidCount() == 1);
    CHECK(!slot.take(never, INFINITE));
    CHECK(ReleaseSemaphore(never, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::DebtPaid && slot.afterDebt());
    CHECK(!slot.take(never, INFINITE));
    CHECK(ReleaseSemaphore(never, 1, nullptr));
    CHECK(slot.cameBack(receive(window)) == Slot::Ready);
    CHECK(slot.take(never) && slot.state() == State::Claimed);
    CHECK(slot.probeCount() == 0 && slot.timeoutCount() == 0);
    CHECK(CloseHandle(never));
}

// crates/rune/src/window/host/park_gpu_tests.rs
static void oneWaitPerFrame() {
    RuneFrameIdleWait wait;
    int polls = 0, checks = 0;
    auto poll = [&] { ++polls; return true; };
    bool alive = true;
    auto live = [&] { ++checks; return alive; };
    for (int gate = 0; gate < 4; ++gate) CHECK(wait.waitLive(poll, live));
    CHECK(polls == 1 && checks == 4);
    alive = false;
    CHECK(!wait.waitLive(poll, live));
    CHECK(polls == 1 && checks == 5);

    RuneFrameIdleWait failed;
    for (int gate = 0; gate < 4; ++gate) CHECK(!failed.waitLive([&] { ++polls; return false; }, live));
    CHECK(polls == 2 && checks == 5);
    failed = {};
    alive = true;
    CHECK(failed.waitLive(poll, live) && polls == 3 && checks == 6);
}

int main() {
    oneWaitPerFrame();
    HWND window = CreateWindowExW(0, L"STATIC", L"Rune frame slot", 0, 0, 0, 0, 0,
                                  HWND_MESSAGE, nullptr, GetModuleHandleW(nullptr), nullptr);
    CHECK(window);
    deadlines();
    reserve(window);
    latencyOne(window);
    directPresent(window);
    timedWait(window);
    largeDebtAndReplacement(window);
    reuseAndTickets(window);
    replacement(window);
    probes(window);
    CHECK(DestroyWindow(window));
    puts("Frame-slot deadlines, permits, debt, direct presents, wait timing, replacement and probes passed");
    return EXIT_SUCCESS;
}
