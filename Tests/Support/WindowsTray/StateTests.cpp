// Platform-independent test of the production Win32 tray state reducer.
// clang++ -std=c++17 Tests/Support/WindowsTray/StateTests.cpp -o /tmp/tray-tests && /tmp/tray-tests
#include "../../../Sources/CRuneWin32/TrayState.hpp"
#include <cassert>

using namespace rune_tray;
static_assert(classify(3, 4, 0x0202).kind == Callback::Ignore);
static_assert(classify(4, 4, 0x0203).kind == Callback::Ignore);
static_assert(classify(4, 4, 0x0202).kind == Callback::Primary);
static_assert(classify(4, 4, 0x0401).kind == Callback::Primary);
static_assert(classify(4, 4, 0x0401).anchor == Anchor::IconOrCursor);
static_assert(classify(4, 4, 0x0205).kind == Callback::Context);
static_assert(classify(4, 4, 0x007b).kind == Callback::Context);
static_assert(classify(4, 4, 0x007b).anchor == Anchor::IconOrCursor);

int main() {
    MenuPhase phase;
    assert(phase.request(Anchor::Cursor) == Open::Start);
    phase.abortPrepare();
    assert(phase.phase == Phase::Idle);
    assert(phase.request(Anchor::Cursor) == Open::Start);
    assert(phase.request(Anchor::IconOrCursor) == Open::Coalesced);
    assert(phase.beginTracking() && phase.anchor == Anchor::IconOrCursor);
    assert(!phase.beginTracking());
    assert(phase.finish() == Finish::AcceptCommand);
    assert(!phase.takeReopen());

    assert(phase.request(Anchor::Cursor) == Open::Start);
    assert(phase.beginTracking());
    assert(phase.request(Anchor::Cursor) == Open::CancelActive);
    assert(phase.request(Anchor::IconOrCursor) == Open::Coalesced);
    assert(phase.finish() == Finish::DiscardAndPostReopen);
    assert(phase.request(Anchor::Cursor) == Open::Coalesced);
    assert(phase.takeReopen() && phase.anchor == Anchor::Cursor);
    assert(!phase.takeReopen());
    assert(phase.request(phase.anchor) == Open::Start);
    assert(phase.beginTracking());
    phase.phase = Phase::Closing;
    assert(phase.finish() == Finish::Discard);
    assert(phase.request(Anchor::Cursor) == Open::Coalesced);
    assert(!phase.takeReopen() && !phase.beginTracking());
}
