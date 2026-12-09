#include "../LGShadeGeometry.h"
#include <assert.h>
#include <stdio.h>

static void near(double actual, double expected) {
    assert(fabs(actual - expected) < 0.000001);
}

int main(void) {
    // Recorded iOS 16 Cover Sheet positions in a 375 x 812 viewport.
    near(LGShadeProgressForFrame(-812.0, 812.0, 0.0, 812.0), 0.0);
    near(LGShadeProgressForFrame(-406.0, 812.0, 0.0, 812.0), 0.5);
    near(LGShadeProgressForFrame(-374.3333333333, 812.0, 0.0, 812.0), 437.6666666667 / 812.0);
    near(LGShadeProgressForFrame(0.0, 812.0, 0.0, 812.0), 1.0);

    // Overscroll, an offset viewport, rotation, and invalid geometry.
    near(LGShadeProgressForFrame(24.0, 812.0, 0.0, 812.0), 1.0);
    near(LGShadeProgressForFrame(-900.0, 812.0, 0.0, 812.0), 0.0);
    near(LGShadeProgressForFrame(-356.0, 812.0, 50.0, 812.0), 0.5);
    near(LGShadeProgressForFrame(-187.5, 375.0, 0.0, 375.0), 0.5);
    near(LGShadeProgressForFrame(0.0, 812.0, 0.0, 0.0), 0.0);
    near(LGShadeProgressForFrame(NAN, 812.0, 0.0, 812.0), 0.0);

    near(LGShadeEdgeVisibility(0.0), 0.0);
    near(LGShadeEdgeVisibility(0.5), 1.0);
    near(LGShadeEdgeVisibility(0.90), 1.0);
    near(LGShadeEdgeVisibility(0.95), 0.5);
    near(LGShadeEdgeVisibility(1.0), 0.0);

    // Follow the same native animation in either direction, including cancel.
    near(LGShadeProgressForNativeTransition(0.4, 1.0, 0.2, 1.0, 0.6), 0.7);
    near(LGShadeProgressForNativeTransition(0.7, 0.0, 0.8, 0.0, 0.4), 0.35);
    near(LGShadeProgressForNativeTransition(0.75, 0.0, 80.0, 0.0, 20.0), 0.1875);
    near(LGShadeProgressForNativeTransition(0.4, 1.0, 1.0, 1.0, 1.0), 1.0);
    near(LGShadeProgressForNativeTransition(0.7, 0.0, 0.8, 0.0, -0.2), 0.0);
    for (int i = 0; i <= 1000; ++i) {
        double visibility = LGShadeEdgeVisibility(i / 1000.0);
        assert(visibility >= 0.0 && visibility <= 1.0);
    }
    puts("shade geometry: passed");
}
