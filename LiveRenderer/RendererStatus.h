#pragma once

static const char LGRendererStatusNotification[] = "io.github.ratnik00.auraglass.live.status";
static const unsigned long long LGRendererDockAndFoldersVersion = 1;
static const unsigned long long LGRendererSystemHostsVersion = 2;
static const unsigned long long LGRendererControlCenterOpticsVersion = 3;
static const unsigned long long LGRendererProtocolVersion = 4;

static inline unsigned long long LGValidRendererVersion(unsigned long long version) {
    return version >= LGRendererDockAndFoldersVersion && version <= LGRendererProtocolVersion ? version : 0;
}
