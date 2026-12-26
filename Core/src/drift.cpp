#include "llc_core.h"

#include <algorithm>
#include <cmath>

namespace {
// Gains give a critically damped loop near 0.3 rad/s at 48 kHz: settles in tens of seconds.
constexpr double kP = 0.6 / 48000.0;    // ratio per frame of error
constexpr double kI = 0.09 / 48000.0;   // ratio per frame-second
constexpr double kSmoothing = 1.0;      // seconds, hides block-sized fill jitter
constexpr double kMaxOffset = 0.005;
constexpr double kMaxSlew = 0.004;      // ratio change per second
constexpr double kMaxStep = 0.5;        // longest gap one update accounts for
}

extern "C" void llc_drift_init(llc_drift *d, double target_fill_frames) {
    if (!d) return;
    d->target_fill_frames = target_fill_frames;
    d->integral = 0;
    d->smoothed_fill = 0;
    d->ratio = 1;
    d->primed = false;
}

extern "C" double llc_drift_update(llc_drift *d, double fill_frames, double elapsed_seconds) {
    if (!d) return 1;
    if (!std::isfinite(fill_frames) || !std::isfinite(elapsed_seconds) || elapsed_seconds <= 0) return d->ratio;
    const double dt = std::min(elapsed_seconds, kMaxStep);
    if (!d->primed) {
        d->smoothed_fill = fill_frames;
        d->primed = true;
    } else {
        d->smoothed_fill += (fill_frames - d->smoothed_fill) * dt / (kSmoothing + dt);
    }
    const double error = d->smoothed_fill - d->target_fill_frames;
    const double integral = d->integral + error * dt;
    const double wanted = 1 + kP * error + kI * integral;
    const double step = kMaxSlew * dt;
    const double ratio = std::clamp(std::clamp(wanted, d->ratio - step, d->ratio + step), 1 - kMaxOffset, 1 + kMaxOffset);
    // Anti-windup: do not integrate further into a limit.
    if (!((wanted > ratio && error > 0) || (wanted < ratio && error < 0))) {
        d->integral = std::clamp(integral, -kMaxOffset / kI, kMaxOffset / kI);
    }
    d->ratio = ratio;
    return ratio;
}
