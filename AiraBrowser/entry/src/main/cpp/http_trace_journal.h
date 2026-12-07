#pragma once

#include <cstdint>
#include <string>

namespace aira::http_trace {
// All calls are serialized by the native bridge.
bool Open(const std::string& localFile, const std::string& mergeFile, bool mirror,
          uint32_t lastCrashPid = 0, int64_t lastCrashTime = 0);
void Record(uint32_t id, const char* source, const char* phase, uint32_t active);
std::string Snapshot();
void Clear();
}
