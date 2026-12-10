#pragma once
#include <stdint.h>

static inline int64_t LGArm64SignExtend(uint64_t value, unsigned bits) {
    if (!bits || bits > 63) return 0;
    uint64_t sign = UINT64_C(1) << (bits - 1);
    value &= (sign << 1) - 1;
    return (value & sign) ? (int64_t)(value & (sign - 1)) - (int64_t)sign : (int64_t)value;
}

static inline int64_t LGArm64AdrpPageOffset(uint32_t instruction) {
    uint64_t immlo = (instruction >> 29) & 3;
    uint64_t immhi = (instruction >> 5) & 0x7ffff;
    return LGArm64SignExtend((immhi << 2) | immlo, 21) * 4096;
}

static inline int64_t LGArm64BranchOffset(uint32_t instruction) {
    return LGArm64SignExtend(instruction & 0x03ffffff, 26) * 4;
}
