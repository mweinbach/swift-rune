#include "../../../Sources/CRuneWin32/InputPaneState.hpp"
#include <cassert>
#include <cstdio>
#include <limits>

using namespace rune_input_pane;

static const Rect client{100, 80, 1400, 1002}, pane{0, 600, 1920, 1080};
static const Rect empty{};
static void geometry() {
    assert(overlap(client, pane, scale(96, 1)) == 402);
    assert(std::abs(overlap(client, pane, scale(120, 1)) - 321.6f) < 1e-4f);
    assert(overlap(client, pane, scale(144, 1)) == 268);
    assert(overlap(client, pane, scale(192, 1)) == 201);
    assert(scale(0, 1.625f) == 1.625f);
    for (float bad : {-1.25f, 0.0f, NAN, INFINITY}) {
        assert(scale(0, bad) == 1 && scale(144, bad) == 1.5f);
        assert(overlap(client, pane, bad) == 0);
    }
    assert(overlap(client, pane, std::numeric_limits<float>::denorm_min()) == 0);
    assert(overlap(client, {0,400,99,700}, 1) == 0);
    assert(overlap(client, {0,600,100,1080}, 1) == 0);
    assert(overlap(client, {1400,600,1900,1080}, 1) == 0);
    assert(overlap(client, {500,800,200,600}, 1) == 0);
    assert(overlap(client, {100,20,500,80}, 1) == 0);
    assert(overlap(client, {100,1002,500,1080}, 1) == 0);
    assert(overlap(empty, pane, 1) == 0);
    assert(overlap(client, empty, 1) == 0);
    assert(overlap(client, {200,800,600,900}, 1) == 202);
    assert(overlap(client, {1399,800,1500,900}, 1) == 202);
    assert(overlap({-760,-150,-100,500}, {-850,100,-500,520}, 2) == 200);
    auto extreme = Rect::corners(INT32_MAX, INT32_MIN, INT32_MIN, INT32_MAX);
    assert(overlap(extreme, extreme, 1) == static_cast<float>(UINT32_MAX));
    assert(overlap(extreme, {0, INT32_MAX-2, 1, INT32_MAX}, 2) == 1);
    assert(overlap(client, extreme, 1) == 922);
    assert(overlap({100,80,1400,960}, pane, 1.5f) == 240);
}

static void focus() {
    State s;
    using V = Visibility;
    assert(!s.needsLocation(false, true, true));
    assert(!s.needsLocation(true, true, false));
    assert(!s.sync(true, true, false, &empty, client, 1));
    assert(s.needsLocation(true, true, true));
    assert(!s.sync(true, true, true, nullptr, client, 1));
    assert(s.visibility == V::hidden);
    assert(s.sync(true, true, true, &empty, client, 1));
    assert(!s.needsLocation(true, true, true));
    assert(!s.sync(true, true, true, &empty, client, 1));
    s.hardwareKey();
    assert(!s.hardware);
    s.toggleFailed();
    assert(s.visibility == V::hidden);
    assert(s.sync(true, true, true, &empty, client, 1));
    assert(!s.sync(false, true, false, nullptr, client, 1));
    assert(s.visibility == V::hidden);
    assert(s.sync(true, true, true, &empty, client, 1));
    assert(!s.sync(true, false, false, nullptr, client, 1));
    assert(s.visibility == V::hidden);
    assert(s.sync(true, true, true, &empty, client, 1));
    s.showing(pane);
    s.showing(pane);
    assert(s.visibility == V::automatic);
    assert(!s.sync(false, false, false, &pane, client, 1));
    assert(s.visibility == V::automatic);
    assert(s.needsLocation(true, false, false));
    assert(!s.sync(true, false, false, nullptr, client, 1));
    assert(s.visibility == V::automatic);
    assert(s.sync(true, false, false, &pane, client, 1));
    assert(s.visibility == V::hiding && !s.needsLocation(true, false, false));
    s.toggleFailed();
    assert(s.visibility == V::automatic);
    assert(!s.sync(true, false, false, &empty, client, 1));
    assert(s.visibility == V::hidden && s.pane.empty() && s.inset == 0);
    // A pane the OS or user opened is observed without taking ownership.
    assert(!s.sync(true, true, true, &pane, client, 2));
    assert(s.visibility == V::manual && s.inset == 201);
    assert(!s.sync(true, false, false, &pane, client, 1));
    assert(s.visibility == V::manual);
    s.hiding();
    assert(s.inset == 0 && s.pane.empty());
    s.hardwareKey();
    assert(s.hardware && !s.needsLocation(true, true, true));
    assert(!s.sync(true, true, true, &empty, client, 1));
    s.tabletMode();
    assert(s.needsLocation(true, true, true));
    s.hardwareKey();
    s.showing(pane);
    assert(s.visibility == V::manual && !s.hardware);
    s.hardwareKey();
    assert(!s.hardware);
    s.hiding();
    assert(s.sync(true, true, true, &empty, client, 1));
    s.showing(pane);
    assert(s.sync(true, false, false, &pane, client, 1));
    s.hiding();
    s.toggleFailed();
    assert(s.visibility == V::hidden);
}

int main() {
    geometry();
    focus();
    puts("Passed input pane geometry and touch invocation, tablet, hardware key, visibility and recovery.");
}
