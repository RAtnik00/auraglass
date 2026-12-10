#pragma once

#ifndef LG_ENABLE_DIAGNOSTICS
#define LG_ENABLE_DIAGNOSTICS 0
#endif

// Keep format checking in all builds without evaluating diagnostic arguments
// or scheduling diagnostic work unless explicitly enabled by the developer.
#define LG_DEBUG_LOG(...) do { if (LG_ENABLE_DIAGNOSTICS) NSLog(__VA_ARGS__); } while (0)
