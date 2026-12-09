#pragma once

#include <math.h>

static inline double LGShadeClampProgress(double progress) {
    return isfinite(progress) ? fmax(0.0, fmin(1.0, progress)) : 0.0;
}

static inline double LGShadeProgressForFrame(double sheetY, double sheetHeight,
                                            double viewportY, double viewportHeight) {
    if (!isfinite(sheetY) || !isfinite(sheetHeight) || !isfinite(viewportY) ||
        !isfinite(viewportHeight) || sheetHeight <= 0.0 || viewportHeight <= 0.0) return 0.0;
    return LGShadeClampProgress((sheetY + sheetHeight - viewportY) / viewportHeight);
}

static inline double LGShadeSmoothStep(double start, double end, double progress) {
    double t = LGShadeClampProgress((progress - start) / (end - start));
    return t * t * (3.0 - 2.0 * t);
}

// Keep a single native background and fade only the added edge near endpoints.
static inline double LGShadeEdgeVisibility(double progress) {
    return LGShadeSmoothStep(0.0, 0.03, progress) * (1.0 - LGShadeSmoothStep(0.90, 1.0, progress));
}

static inline double LGShadeProgressForNativeTransition(double startProgress, double targetProgress,
                                                        double startValue, double endValue, double currentValue) {
    if (!isfinite(startValue) || !isfinite(endValue) || !isfinite(currentValue) ||
        fabs(endValue - startValue) < 0.000001) return LGShadeClampProgress(targetProgress);
    double fraction = LGShadeClampProgress((currentValue - startValue) / (endValue - startValue));
    return LGShadeClampProgress(startProgress + (targetProgress - startProgress) * fraction);
}
