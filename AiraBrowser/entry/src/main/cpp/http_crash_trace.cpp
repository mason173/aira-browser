#include <napi/native_api.h>
#include <hiappevent/hiappevent.h>
#include <hiappevent/hiappevent_event.h>
#include <hiappevent/hiappevent_param.h>

#include "http_trace_journal.h"
#include <cstring>
#include <mutex>
#include <string>
#include <limits.h>

namespace {
std::mutex journalMutex;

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

bool ConfigureMerge()
{
    auto* config = OH_HiAppEvent_CreateConfig();
    if (config == nullptr) {
        return false;
    }
    const bool configured = OH_HiAppEvent_SetConfigItem(config, OH_APP_CRASH_PARAM_MERGE_CPPCRASH_APP_LOG, "true") == 0 &&
                            OH_HiAppEvent_SetEventConfig(EVENT_APP_CRASH, config) == 0;
    OH_HiAppEvent_DestroyConfig(config);
    return configured;
}

napi_value Initialize(napi_env env, napi_callback_info info)
{
    size_t argc = 4;
    napi_value args[4];
    uint32_t lastCrashPid = 0;
    int64_t lastCrashTime = 0;
    char bundle[160]{}, directory[PATH_MAX]{};
    size_t length = 0;
    bool ready = false;
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) == napi_ok && argc == 4 &&
        napi_get_value_uint32(env, args[2], &lastCrashPid) == napi_ok &&
        napi_get_value_int64(env, args[3], &lastCrashTime) == napi_ok &&
        ReadString(env, args[0], bundle, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.") &&
        napi_get_value_string_utf8(env, args[1], directory, sizeof(directory), &length) == napi_ok &&
        directory[0] == '/' && length < sizeof(directory) - 1 && length == std::strlen(directory)) {
        std::lock_guard<std::mutex> lock(journalMutex);
        ready = aira::http_trace::Open(std::string(directory) + "/aira-http-trace.log",
            std::string("/data/storage/el2/log/") + bundle + "_CppCrash_AppMerge.log", ConfigureMerge(),
            lastCrashPid, lastCrashTime);
    }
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
    aira::http_trace::Record(id, source, phase, active);
    return nullptr;
}

napi_value Snapshot(napi_env env, napi_callback_info)
{
    std::lock_guard<std::mutex> lock(journalMutex);
    const auto text = aira::http_trace::Snapshot();
    napi_value result;
    napi_create_string_utf8(env, text.data(), text.size(), &result);
    return result;
}

napi_value Clear(napi_env, napi_callback_info)
{
    std::lock_guard<std::mutex> lock(journalMutex);
    aira::http_trace::Clear();
    return nullptr;
}

napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor methods[] = {
        {"initialize", nullptr, Initialize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"snapshot", nullptr, Snapshot, nullptr, nullptr, nullptr, napi_default, nullptr},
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
