#pragma once
#include "RuneAccessibility.h"
#include <algorithm>
#include <cmath>

// All values are in document points. A raw (unclipped) viewport extent must
// use the same units as the scroll travel, even on scaled displays.
struct RuneScrollAxis {
    RuneUiaScrollAxis axis{};

    bool active() const {
        return (axis.decrement || axis.increment || axis.settable) &&
               std::isfinite(axis.minimum) && std::isfinite(axis.maximum) && axis.minimum < axis.maximum;
    }

    bool accepts(int steps) const {
        return !steps || (active() && (steps < 0 ? axis.decrement : axis.increment));
    }

    double percent() const {
        if (!active()) return -1;
        const double position = axis.offset;
        if (!std::isfinite(position) || position <= axis.minimum) return 0;
        if (position >= axis.maximum) return 100;
        double extent = axis.maximum - axis.minimum;
        const double fraction = std::isfinite(extent)
            ? (position - axis.minimum) / extent
            : (position * 0.5 - axis.minimum * 0.5) / (axis.maximum * 0.5 - axis.minimum * 0.5);
        return std::max(0.0, std::min(100.0, 100.0 * fraction));
    }

    double size() const {
        if (!active()) return 100;
        double view = axis.viewport;
        if (!std::isfinite(view) || !(view > 0)) return 0;
        double travel = axis.maximum - axis.minimum;
        if (!std::isfinite(travel)) {
            travel = axis.maximum * 0.5 - axis.minimum * 0.5;
            view *= 0.5;
        }
        // Normalize first so neither the sum nor multiplication by 100
        // overflows when the travel and viewport are both close to DBL_MAX.
        const double divisor = std::max(view, travel);
        const double normalized = view / divisor;
        return 100.0 * (normalized / (normalized + travel / divisor));
    }

    static bool validPercent(double percent) {
        return percent == -1 || (percent >= 0 && percent <= 100);
    }

    double offsetForPercent(double percent) const {
        if (percent <= 0) return axis.minimum;
        if (percent >= 100) return axis.maximum;
        const double fraction = percent / 100.0;
        const double travel = axis.maximum - axis.minimum;
        const double offset = std::isfinite(travel)
            ? axis.minimum + fraction * travel
            : (1 - fraction) * axis.minimum + fraction * axis.maximum;
        return std::max(axis.minimum, std::min(axis.maximum, offset));
    }

    bool differs(const RuneScrollAxis &old) const {
        return active() != old.active() || percent() != old.percent() || size() != old.size();
    }
};

struct RuneScrollMetrics {
    RuneScrollAxis x, y;
    bool available() const { return x.active() || y.active(); }
    bool differs(const RuneScrollMetrics &old) const { return x.differs(old.x) || y.differs(old.y); }
};
