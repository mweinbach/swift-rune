#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace rune_input_pane {

struct Rect {
    int32_t left{}, top{}, right{}, bottom{};

    static Rect corners(int32_t x, int32_t y, int32_t u, int32_t v) {
        return {std::min(x,u), std::min(y,v), std::max(x,u), std::max(y,v)};
    }
    bool empty() const { return right <= left || bottom <= top; }
};

inline float scale(uint32_t dpi, float fallback) {
    if (dpi) return static_cast<float>(dpi) / 96.0f;
    return std::isfinite(fallback) && fallback > 0 ? fallback : 1;
}

// Screen coordinates can span monitors on opposite sides of the origin.
// Once the pane intersects the client area, make room from its top edge
// to the bottom of the client, including any gap beneath a floating pane.
inline float overlap(Rect client, Rect pane, float dpiScale) {
    if (!std::isfinite(dpiScale) || dpiScale <= 0 || client.empty() || pane.empty()) return 0;
    const auto top = std::max(client.top, pane.top);
    if (std::min(client.right, pane.right) <= std::max(client.left, pane.left) ||
        std::min(client.bottom, pane.bottom) <= top) return 0;
    const float pixels = static_cast<float>(static_cast<int64_t>(client.bottom) - top);
    const float result = pixels / dpiScale;
    return std::isfinite(result) && result > 0 ? result : 0;
}

enum class Visibility { hidden, showing, automatic, manual, hiding };

struct State {
    Visibility visibility{Visibility::hidden};
    Rect pane{};
    float inset{};
    bool hardware{};

    bool invoked() const {
        return visibility == Visibility::automatic || visibility == Visibility::showing;
    }

    void showing(Rect rect) {
        visibility = invoked() ? Visibility::automatic : Visibility::manual;
        pane = rect;
        hardware = false;
    }
    void hiding() {
        pane = {};
        inset = 0;
        visibility = Visibility::hidden;
    }
    void hardwareKey() {
        if (!invoked() && visibility != Visibility::manual) hardware = true;
    }
    void tabletMode() { hardware = false; }

    bool needsLocation(bool focused, bool editable, bool tap) const {
        if (!focused) return false;
        return editable ? (tap && !hardware && visibility == Visibility::hidden)
                        : (visibility == Visibility::automatic);
    }

    // A missing live location is a failed COM query. Never toggle in that
    // case, since ITipInvocation.Toggle is symmetric and could invert intent.
    bool sync(bool focused, bool editable, bool tap, const Rect *live, Rect client, float dpiScale) {
        if (!focused || !editable) {
            if (visibility == Visibility::showing) visibility = Visibility::hidden;
            if (focused && !editable && visibility == Visibility::automatic && live) {
                if (live->empty()) hiding();
                else {
                    visibility = Visibility::hiding;
                    return true;
                }
            }
        } else if (tap && !hardware && live) {
            if (!live->empty()) {
                visibility = invoked() ? Visibility::automatic : Visibility::manual;
                pane = *live;
                inset = overlap(client, pane, dpiScale);
            } else if (visibility == Visibility::hidden) {
                visibility = Visibility::showing;
                return true;
            }
        }
        return false;
    }

    void toggleFailed() {
        if (visibility == Visibility::showing) visibility = Visibility::hidden;
        else if (visibility == Visibility::hiding) visibility = Visibility::automatic;
    }
};

} // namespace rune_input_pane
