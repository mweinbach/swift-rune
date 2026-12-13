#pragma once
#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

// crates/rune/src/window/win32/slot.rs. The UI thread owns the swap chain.
// The thread-pool callback publishes a ticket and posts one message without
// touching window state, the original HANDLE, or a device object.
class RuneWinFrameSlot {
public:
    enum class State { Free, Ready, Claimed, Owed, Waiting, Probing };
    enum CameBack { Stale = 0, Ready = 1, TimedOut = 2, Probe = 3, Failed = 4, DebtPaid = 5, RecreateSurface = 6 };
    static constexpr DWORD waitMilliseconds = 100;
    static constexpr DWORD initialProbeTimeouts = 50;
    static constexpr int maxDrain = 64;

    RuneWinFrameSlot() = default;
    ~RuneWinFrameSlot() { releaseWait(); }
    RuneWinFrameSlot(const RuneWinFrameSlot &) = delete;
    RuneWinFrameSlot &operator=(const RuneWinFrameSlot &) = delete;

    void setWake(HWND window, UINT message) {
        if (owner != window || wake != message) reset();
        owner = window;
        wake = message;
    }

    State state() const { return phase; }
    ULONG_PTR activeTicket() const { return phase == State::Waiting ? ticket : 0; }
    PTP_WAIT waitHandle() const { return wait; }
    DWORD probeCount() const { return probes; }
    DWORD timeoutCount() const { return timeouts; }

    static DWORD timeoutBudget(DWORD probes) {
        if (probes >= 32) return MAXDWORD;
        const ULONGLONG value = static_cast<ULONGLONG>(initialProbeTimeouts) << probes;
        return value > MAXDWORD ? MAXDWORD : static_cast<DWORD>(value);
    }

    static FILETIME *relativeFiletime(DWORD ms, FILETIME &out) {
        if (ms == INFINITE) return nullptr;
        LARGE_INTEGER relative{};
        relative.QuadPart = -static_cast<LONGLONG>(ms) * 10000LL;
        out.dwLowDateTime = relative.LowPart;
        out.dwHighDateTime = static_cast<DWORD>(relative.HighPart);
        return &out;
    }

    bool matches(HANDLE object) const {
        if (!dup || !object) return false;
        // A successful ResizeBuffers can return another handle to the same
        // kernel semaphore. A numeric handle can also have been recycled.
        using Compare = BOOL(WINAPI *)(HANDLE, HANDLE);
        static const auto compare = [] {
            HMODULE system = GetModuleHandleW(L"kernelbase.dll");
            return system ? reinterpret_cast<Compare>(GetProcAddress(system, "CompareObjectHandles")) : nullptr;
        }();
        return compare && compare(dup, object);
    }

    // A successful in-place resize retains the wait or reservation. A lost
    // or different object invalidates pending notifications from the old one.
    void reconfigured(HANDLE object) {
        if (!object || (dup && !matches(object))) reset();
    }

    DWORD unpaidCount() const { return surplus; }
    bool afterDebt() const { return debtCleared; }

    bool takeLastWaitUs(ULONGLONG &out) {
        if (!hasLastWait) return false;
        out = lastWaitUs;
        hasLastWait = false;
        return true;
    }

    void reset() {
        releaseWait();
        phase = State::Free;
        probes = timeouts = surplus = 0;
        debtCleared = hasLastWait = false;
        started = 0;
        ticket = 0;
    }

    // A direct handover or hidden present can bypass take(). Debit exactly one
    // permit. A thread-pool wait may have consumed it before its message arrives.
    void presented(HANDLE object) {
        if (object && dup && !matches(object)) reset();
        if (object && !ensureBound(object)) { reset(); return; }
        switch (phase) {
        case State::Ready:
        case State::Claimed:
            probes = surplus = 0;
            break;
        case State::Probing:
            if (surplus != MAXDWORD) ++surplus;
            break;
        case State::Free:
            if (!object) return;
            surplus = 0;
            if (!directDebit(object)) return;
            break;
        case State::Owed:
            probes = 0;
            if (!directDebit(object)) return;
            break;
        case State::Waiting:
            probes = 0;
            if (!disarm() && !directDebit(object)) return;
            break;
        }
        phase = State::Owed;
        timeouts = 0;
        started = 0;
        debtCleared = false;
    }

    // Test and compatibility path when the caller does not own a surface handle.
    void presented() {
        if (phase == State::Free) phase = State::Owed;
        else presented(nullptr);
    }

    bool take(HANDLE object, DWORD ms = waitMilliseconds) {
        return pollOrArm(object, ms, false);
    }

    bool armAfterPresent(HANDLE object, DWORD ms = waitMilliseconds) {
        return pollOrArm(object, ms, true);
    }

    CameBack cameBack(ULONG_PTR messageTicket) {
        if (!messageTicket || messageTicket != activeTicket()) return Stale;
        ULONGLONG packed = static_cast<ULONGLONG>(InterlockedCompareExchange64(&completed, 0, 0));
        if ((packed >> 2) != messageTicket || (packed & 3) == Pending) return Stale;
        switch (packed & 3) {
        case Signalled:
            if (surplus) {
                --surplus; // The wait itself consumed one release.
                if (!repay()) return Failed;
                probes = timeouts = 0;
                if (!surplus) {
                    DWORD result = WaitForSingleObject(dup, 0);
                    if (result == WAIT_OBJECT_0) return grant();
                    if (result != WAIT_TIMEOUT) { reset(); return Failed; }
                    debtCleared = true;
                }
                phase = State::Owed;
                return DebtPaid;
            }
            return grant();
        case Timeout:
            if (timeouts != MAXDWORD) ++timeouts;
            if (debtCleared && timeouts >= 5) {
                // A latency-one chain can permanently lose its last signal. A new
                // chain is safer than issuing yet another unpaid fallback present.
                recordWait();
                debtCleared = false;
                phase = State::Owed;
                probes = timeouts = 0;
                return RecreateSurface;
            }
            if (!debtCleared && timeouts >= timeoutBudget(probes)) {
                phase = State::Probing;
                if (probes != MAXDWORD) ++probes;
                timeouts = 0;
                started = 0;
                return Probe;
            }
            phase = State::Owed;
            return TimedOut;
        default:
            reset();
            return Failed;
        }
    }

private:
    enum Outcome : ULONGLONG { Pending = 0, Signalled = 1, Timeout = 2, Unknown = 3 };
    HWND owner = nullptr;
    UINT wake = 0;
    State phase = State::Free;
    DWORD probes = 0, timeouts = 0, surplus = 0;
    bool debtCleared = false, hasLastWait = false;
    LONGLONG started = 0;
    ULONGLONG lastWaitUs = 0;
    PTP_WAIT wait = nullptr;
    HANDLE dup = nullptr;
    ULONG_PTR ticket = 0;
    alignas(8) volatile LONG64 armed = 0;
    alignas(8) volatile LONG64 completed = 0;

    static ULONG_PTR nextTicket() {
        // Sharing the sequence also prevents a queued message from an old
        // swap chain matching a newly created chain on the same HWND.
        alignas(8) static volatile LONG64 counter = 0;
        ULONG_PTR value;
        do {
            value = static_cast<ULONG_PTR>(static_cast<ULONGLONG>(InterlockedIncrement64(&counter)));
            value &= static_cast<ULONG_PTR>((1ULL << 62) - 1);
        } while (!value);
        return value;
    }

    static VOID CALLBACK notify(PTP_CALLBACK_INSTANCE, PVOID arg, PTP_WAIT, TP_WAIT_RESULT result) {
        auto self = static_cast<RuneWinFrameSlot *>(arg);
        const ULONGLONG active = static_cast<ULONGLONG>(InterlockedCompareExchange64(&self->armed, 0, 0));
        const Outcome outcome = result == WAIT_OBJECT_0 ? Signalled : result == WAIT_TIMEOUT ? Timeout : Unknown;
        InterlockedExchange64(&self->completed, static_cast<LONG64>((active << 2) | outcome));
        PostMessageW(self->owner, self->wake, static_cast<ULONG_PTR>(active), 0);
    }

    void releaseWait() {
        if (wait) {
            SetThreadpoolWait(wait, nullptr, nullptr);
            WaitForThreadpoolWaitCallbacks(wait, TRUE);
            CloseThreadpoolWait(wait);
            wait = nullptr;
        }
        if (dup) {
            CloseHandle(dup);
            dup = nullptr;
        }
    }

    bool ensureBound(HANDLE object) {
        if (dup) return true;
        return object && DuplicateHandle(GetCurrentProcess(), object, GetCurrentProcess(), &dup,
                                          0, FALSE, DUPLICATE_SAME_ACCESS);
    }

    // Wait for an already submitted callback to publish its result before
    // accounting for a direct present. Its posted ticket becomes stale.
    bool disarm() {
        if (!wait) return false;
        SetThreadpoolWait(wait, nullptr, nullptr);
        WaitForThreadpoolWaitCallbacks(wait, FALSE);
        ULONGLONG packed = static_cast<ULONGLONG>(InterlockedCompareExchange64(&completed, 0, 0));
        bool consumed = (packed >> 2) == ticket && (packed & 3) == Signalled;
        ticket = 0;
        return consumed;
    }

    bool directDebit(HANDLE object) {
        if (!object) return true;
        switch (WaitForSingleObject(object, 0)) {
        case WAIT_OBJECT_0: return true;
        case WAIT_TIMEOUT:
            if (surplus != MAXDWORD) ++surplus;
            return true;
        default: reset(); return false;
        }
    }

    // Limit work on the event thread. Every remaining permit belongs to a
    // future frame, except the debt explicitly accrued by unpaced presents.
    bool repay() {
        for (int i = 0; i < maxDrain && surplus; ++i) {
            switch (WaitForSingleObject(dup, 0)) {
            case WAIT_OBJECT_0: --surplus; break;
            case WAIT_TIMEOUT: return true;
            default: reset(); return false;
            }
        }
        return true;
    }

    void recordWait() {
        LARGE_INTEGER end{}, frequency{};
        hasLastWait = started > 0 && QueryPerformanceCounter(&end) && end.QuadPart >= started &&
                      QueryPerformanceFrequency(&frequency) && frequency.QuadPart > 0;
        if (hasLastWait) {
            ULONGLONG ticks = static_cast<ULONGLONG>(end.QuadPart - started);
            ULONGLONG hz = static_cast<ULONGLONG>(frequency.QuadPart);
            lastWaitUs = ticks / hz * 1000000ULL + ticks % hz * 1000000ULL / hz;
        }
    }

    CameBack grant() {
        recordWait();
        phase = State::Ready;
        debtCleared = false;
        started = 0;
        probes = timeouts = 0;
        return Ready;
    }

    bool arm(DWORD ms) {
        if (!wait && owner && wake) wait = CreateThreadpoolWait(notify, this, nullptr);
        if (!wait) { reset(); return true; }
        if (!started) {
            LARGE_INTEGER clock{};
            if (QueryPerformanceCounter(&clock)) started = clock.QuadPart;
        }
        ticket = nextTicket();
        InterlockedExchange64(&armed, static_cast<LONG64>(ticket));
        InterlockedExchange64(&completed, 0);
        phase = State::Waiting;
        FILETIME timeout{};
        SetThreadpoolWait(wait, dup, relativeFiletime(ms, timeout));
        return false;
    }

    bool pollOrArm(HANDLE object, DWORD ms, bool preserveReady) {
        if (!object) { reset(); return true; }
        if (dup && !matches(object)) {
            bool owed = !preserveReady && phase == State::Owed;
            reset();
            if (owed) phase = State::Owed;
        }
        switch (phase) {
        case State::Free:
            if (preserveReady) return true;
            hasLastWait = false;
            if (!ensureBound(object)) { reset(); return true; }
            // Launch is never blocked. When the first permit already exists,
            // claim it now so a later present cannot debit a second one.
            if (WaitForSingleObject(dup, 0) == WAIT_OBJECT_0) phase = State::Claimed;
            else reset();
            return true;
        case State::Claimed:
        case State::Probing: return true;
        case State::Ready:
            if (!preserveReady) phase = State::Claimed;
            return true;
        case State::Waiting: return false;
        case State::Owed: break;
        }
        if (!ensureBound(object)) { reset(); return true; }
        DWORD before = surplus;
        if (!repay()) return true;
        if (before != surplus) {
            timeouts = probes = 0;
            debtCleared = surplus == 0;
        }
        if (surplus) return arm(ms);
        switch (WaitForSingleObject(dup, 0)) {
        case WAIT_OBJECT_0:
            grant();
            if (!preserveReady) phase = State::Claimed;
            return true;
        case WAIT_TIMEOUT:
            return arm(ms);
        default:
            reset();
            return true;
        }
    }
};
#endif
