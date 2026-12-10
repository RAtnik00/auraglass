#include "../LiveRenderer/LGArm64Decode.h"
#include <assert.h>
#include <stdio.h>

static uint32_t adrp(uint32_t immediate) {
    return 0x90000000 | ((immediate & 3) << 29) | (((immediate >> 2) & 0x7ffff) << 5);
}

int main(void) {
    assert(LGArm64AdrpPageOffset(adrp(0)) == 0);
    assert(LGArm64AdrpPageOffset(adrp(1)) == 4096);
    assert(LGArm64AdrpPageOffset(adrp(0x1fffff)) == -4096);
    assert(LGArm64AdrpPageOffset(adrp(0x100000)) == -INT64_C(4294967296));
    assert(LGArm64AdrpPageOffset(adrp(0x0fffff)) == INT64_C(4294963200));
    assert(LGArm64BranchOffset(0x94000001) == 4);
    assert(LGArm64BranchOffset(0x97ffffff) == -4);
    assert(LGArm64BranchOffset(0x96000000) == -134217728);
    assert(LGArm64BranchOffset(0x95ffffff) == 134217724);
    uint32_t instruction = 1;
    for (unsigned i = 0; i < 100000; ++i) {
        instruction = instruction * 1664525u + 1013904223u;
        int64_t branch = LGArm64BranchOffset(instruction);
        int64_t page = LGArm64AdrpPageOffset(instruction);
        assert(branch >= -134217728 && branch <= 134217724 && branch % 4 == 0);
        assert(page >= -INT64_C(4294967296) && page <= INT64_C(4294963200) && page % 4096 == 0);
    }
    puts("arm64 decode: passed");
}
