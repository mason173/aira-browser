#include <napi/native_api.h>
#include <hiappevent/hiappevent.h>
#include <hiappevent/hiappevent_event.h>
#include <hiappevent/hiappevent_param.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <mutex>
#include <string>
#include <unistd.h>

namespace {
// One process owns the file. Sequence numbers order its fixed-size rows across wraparound.
// Write before dispatch/release. Buffered pwrite survives process death without a signal handler.
constexpr size_t ROW_BYTES = 104;
constexpr size_t ROW_COUNT = 128;
std::mutex journalMutex;
int journal = -1;
uint64_t sequence = 0;

template<size_t Size>
bool ReadString(napi_env env, napi_value value, char (&text)[Size], const char* alphabet)
{
    size_t length = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &length) != napi_ok || length == 0 || length >= Size) {
        return false;
    }
    return napi_get_value_string_utf8(env, value, text, Size, &length) == napi_ok &&
           std::strspn(text, alphabet) == length;
}

bool WriteAt(int fd, const char* bytes, size_t length, off_t offset)
{
    while (length > 0) {
        ssize_t written = pwrite(fd, bytes, length, offset);
        if (written < 0 && errno == EINTR) {
            continue;
        }
        if (written <= 0) {
            return false;
        }
        length -= written;
        offset += written;
        bytes += written;
    }
    return true;
}

bool OpenJournal(const char* bundle)
{
    std::lock_guard<std::mutex> lock(journalMutex);
    if (journal >= 0) {
        return true;
    }
    auto* config = OH_HiAppEvent_CreateConfig();
    if (config == nullptr) {
        return false;
    }
    const bool configured = OH_HiAppEvent_SetConfigItem(config, OH_APP_CRASH_PARAM_MERGE_CPPCRASH_APP_LOG, "true") == 0 &&
                            OH_HiAppEvent_SetEventConfig(EVENT_APP_CRASH, config) == 0;
    OH_HiAppEvent_DestroyConfig(config);
    if (!configured) {
        return false;
    }

    const std::string file = std::string("/data/storage/el2/log/") + bundle + "_CppCrash_AppMerge.log";
    const int fd = open(file.c_str(), O_CREAT | O_TRUNC | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return false;
    }
    std::array<char, ROW_BYTES> header{};
    int used = std::snprintf(header.data(), header.size(), "AIRA_HTTP_TRACE v1 pid=%d | seq epoch_ms req source event active", getpid());
    if (used < 0 || static_cast<size_t>(used) >= header.size()) {
        close(fd);
        return false;
    }
    std::fill(header.begin() + used, header.end(), ' ');
    header.back() = '\n';
    if (!WriteAt(fd, header.data(), header.size(), 0)) {
        close(fd);
        return false;
    }
    journal = fd;
    return true;
}

napi_value Initialize(napi_env env, napi_callback_info info)
{
    size_t argc = 1;
    napi_value arg;
    char bundle[160]{};
    bool ready = napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr) == napi_ok && argc == 1 &&
        ReadString(env, arg, bundle, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.") &&
        OpenJournal(bundle);
    napi_value value;
    napi_get_boolean(env, ready, &value);
    return value;
}

napi_value Record(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value args[4];
    uint32_t id = 0, active = 0;
    char source[32]{}, phase[24]{};
    constexpr const char* LABEL = "abcdefghijklmnopqrstuvwxyz_";
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4 ||
        napi_get_value_uint32(env, args[0], &id) != napi_ok || !ReadString(env, args[1], source, LABEL) ||
        !ReadString(env, args[2], phase, LABEL) || napi_get_value_uint32(env, args[3], &active) != napi_ok) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(journalMutex);
    if (journal < 0) {
        return nullptr;
    }
    const auto timestamp = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
    std::array<char, ROW_BYTES> row{};
    const auto slot = sequence % ROW_COUNT;
    const int used = std::snprintf(row.data(), row.size(), "%llu %lld %u %s %s %u",
        static_cast<unsigned long long>(++sequence), static_cast<long long>(timestamp), id, source, phase, active);
    if (used >= 0 && static_cast<size_t>(used) < row.size()) {
        std::fill(row.begin() + used, row.end(), ' ');
        row.back() = '\n';
        if (!WriteAt(journal, row.data(), row.size(), (1 + slot) * ROW_BYTES)) {
            close(journal);
            journal = -1;
        }
    }
    return nullptr;
}

napi_value Clear(napi_env, napi_callback_info)
{
    std::lock_guard<std::mutex> lock(journalMutex);
    if (journal >= 0) {
        ftruncate(journal, 0);
        close(journal);
        journal = -1;
    }
    return nullptr;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor methods[] = {
        {"initialize", nullptr, Initialize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"clear", nullptr, Clear, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"record", nullptr, Record, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods);
    return exports;
}
napi_module module = {1, 0, nullptr, Init, "aira_http_trace", nullptr, {0}};
} // namespace

extern "C" __attribute__((constructor)) void RegisterAiraHttpTrace()
{
    napi_module_register(&module);
}
