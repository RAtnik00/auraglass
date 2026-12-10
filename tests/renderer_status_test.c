#include "../LiveRenderer/RendererStatus.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

int main(void) {
    assert(LGValidRendererVersion(0) == 0);
    for (unsigned long long version = LGRendererDockAndFoldersVersion; version <= LGRendererProtocolVersion; ++version)
        assert(LGValidRendererVersion(version) == version);
    assert(LGValidRendererVersion(LGRendererProtocolVersion + 1) == 0);
    assert(LGValidRendererVersion(UINT64_MAX) == 0);
    // A renderer restart invalidates the previously supported state.
    unsigned long long current = LGValidRendererVersion(LGRendererProtocolVersion);
    current = LGValidRendererVersion(0);
    assert(current == 0);
    puts("renderer status: passed");
}
