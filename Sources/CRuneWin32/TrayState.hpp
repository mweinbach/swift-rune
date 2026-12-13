#pragma once

#include <cstdint>

// Shell notifications are reentrant during TrackPopupMenu. Do not present a
// second menu there or dispatch a stale command from a cancelled popup.
namespace rune_tray {
enum class Anchor { Cursor, IconOrCursor };
enum class Phase { Idle, Preparing, Tracking, Cancelling, ReopenPosted, Closing };
enum class Open { Start, Coalesced, CancelActive };
enum class Finish { AcceptCommand, DiscardAndPostReopen, Discard };

struct MenuPhase {
    Phase phase = Phase::Idle;
    Anchor anchor = Anchor::Cursor;

    Open request(Anchor where) {
        if (phase == Phase::Closing) return Open::Coalesced;
        anchor = where;
        if (phase == Phase::Tracking) {
            phase = Phase::Cancelling;
            return Open::CancelActive;
        }
        if (phase != Phase::Idle) return Open::Coalesced;
        phase = Phase::Preparing;
        return Open::Start;
    }

    void abortPrepare() {
        if (phase == Phase::Preparing) phase = Phase::Idle;
    }

    bool beginTracking() {
        if (phase != Phase::Preparing) return false;
        phase = Phase::Tracking;
        return true;
    }

    Finish finish() {
        if (phase == Phase::Closing) return Finish::Discard;
        if (phase == Phase::Cancelling) {
            phase = Phase::ReopenPosted;
            return Finish::DiscardAndPostReopen;
        }
        bool accept = phase == Phase::Tracking;
        phase = Phase::Idle;
        return accept ? Finish::AcceptCommand : Finish::Discard;
    }

    bool takeReopen() {
        if (phase != Phase::ReopenPosted) return false;
        phase = Phase::Idle;
        return true;
    }
};

enum class Callback { Ignore, Primary, Context };
struct Action { Callback kind; Anchor anchor; };

constexpr Action classify(std::uintptr_t received, std::uint32_t expected, std::uintptr_t msg) {
    if (received == expected) {
        switch (msg) {
        case 0x0202: return { Callback::Primary, Anchor::Cursor };      // WM_LBUTTONUP
        case 0x0401: return { Callback::Primary, Anchor::IconOrCursor }; // NIN_KEYSELECT
        case 0x0205: return { Callback::Context, Anchor::Cursor };      // WM_RBUTTONUP
        case 0x007b: return { Callback::Context, Anchor::IconOrCursor }; // WM_CONTEXTMENU
        }
    }
    return { Callback::Ignore, Anchor::Cursor };
}
} // namespace rune_tray
