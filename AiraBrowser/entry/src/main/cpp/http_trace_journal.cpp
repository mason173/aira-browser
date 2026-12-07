#include "http_trace_journal.h"

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <ctime>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

namespace aira::http_trace {
namespace {
constexpr size_t ROW_BYTES = 104;
constexpr size_t ROW_COUNT = 128;
constexpr size_t SESSIONS = 3;
constexpr size_t MAX_BYTES = SESSIONS * (1 + ROW_COUNT) * ROW_BYTES;
constexpr char HEADER[] = "AIRA_HTTP_TRACE v2 ";
std::string localPath, mergePath;
int owner = -1, local = -1, merged = -1;
size_t startOfRows = 0;
uint64_t sequence = 0;

int64_t NowMillis()
{
    return std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
}

bool WriteAt(int fd, const char* bytes, size_t length, off_t offset)
{
    while (length > 0) {
        const ssize_t n = pwrite(fd, bytes, length, offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        bytes += n;
        offset += n;
        length -= n;
    }
    return true;
}

// Rows have fixed width, including the trailing newline. Ignore an interrupted final append.
std::string ReadJournal(const std::string& path)
{
    int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return {};
    std::string bytes(MAX_BYTES, '\0');
    size_t used = 0;
    while (used < bytes.size()) {
        const ssize_t n = read(fd, &bytes[used], bytes.size() - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        used += n;
    }
    close(fd);
    bytes.resize(used - used % ROW_BYTES);
    return bytes;
}

std::string PreviousSessions(const std::string& path)
{
    auto bytes = ReadJournal(path);
    size_t sessions = 0;
    for (size_t end = bytes.size(); end >= ROW_BYTES; end -= ROW_BYTES) {
        const size_t offset = end - ROW_BYTES;
        if (bytes.compare(offset, sizeof(HEADER) - 1, HEADER) == 0 && ++sessions == SESSIONS - 1) {
            return bytes.substr(offset);
        }
    }
    return bytes;
}

int Replace(const std::string& path, const std::string& contents)
{
    const std::string tmp = path + ".tmp";
    const int fd = open(tmp.c_str(), O_CREAT | O_TRUNC | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return -1;
    if (WriteAt(fd, contents.data(), contents.size(), 0) && rename(tmp.c_str(), path.c_str()) == 0) return fd;
    close(fd);
    unlink(tmp.c_str());
    return -1;
}

bool FinishRow(std::array<char, ROW_BYTES>& row, int used)
{
    if (used < 0 || static_cast<size_t>(used) >= ROW_BYTES) return false;
    std::fill(row.begin() + used, row.end(), ' ');
    row.back() = '\n';
    return true;
}

void Close(int& fd)
{
    if (fd >= 0) close(fd);
    fd = -1;
}
} // namespace

bool Open(const std::string& localFile, const std::string& mergeFile, bool mirror,
          uint32_t lastCrashPid, int64_t lastCrashTime)
{
    if (owner >= 0) return local >= 0;
    owner = open((localFile + ".lock").c_str(), O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (owner < 0) return false;
    if (flock(owner, LOCK_EX | LOCK_NB) != 0) {
        Close(owner);
        return false;
    }
    localPath = localFile;
    mergePath = mergeFile;
    const int64_t start = NowMillis();
    const time_t seconds = start / 1000;
    struct tm deviceTime{};
    char zone[8]{};
    if (!localtime_r(&seconds, &deviceTime) || !strftime(zone, sizeof(zone), "%z", &deviceTime)) return false;

    std::array<char, ROW_BYTES> header{};
    std::string previousCrash;
    if (lastCrashPid > 0 && lastCrashTime > 0 && lastCrashTime <= start) {
        previousCrash = " cpp=" + std::to_string(lastCrashPid) + "@" + std::to_string(lastCrashTime);
    }
    const int used = snprintf(header.data(), header.size(),
        "AIRA_HTTP_TRACE v2 pid=%d start_ms=%lld tz=%s |%s",
        getpid(), static_cast<long long>(start), zone, previousCrash.c_str());
    if (!FinishRow(header, used)) return false;
    auto history = PreviousSessions(localPath);
    history.append(header.data(), header.size());
    startOfRows = history.size();
    local = Replace(localPath, history);
    if (local < 0) return false;
    if (mirror) merged = Replace(mergePath, history);
    return true;
}

void Record(uint32_t id, const char* source, const char* phase, uint32_t active)
{
    if (local < 0 && merged < 0) return;
    std::array<char, ROW_BYTES> row{};
    const auto offset = startOfRows + (sequence % ROW_COUNT) * ROW_BYTES;
    const int used = snprintf(row.data(), row.size(), "%llu %lld %u %s %s %u",
        static_cast<unsigned long long>(++sequence), static_cast<long long>(NowMillis()), id, source, phase, active);
    if (!FinishRow(row, used)) return;
    if (local >= 0 && !WriteAt(local, row.data(), row.size(), offset)) Close(local);
    if (merged >= 0 && !WriteAt(merged, row.data(), row.size(), offset)) Close(merged);
}

std::string Snapshot()
{
    return local >= 0 ? ReadJournal(localPath) : std::string();
}

void Clear()
{
    if (owner < 0) return;
    // A reporter may already hold an open descriptor to the merge file.
    for (const auto& path : {localPath, mergePath}) {
        const int fd = open(path.c_str(), O_WRONLY | O_CLOEXEC | O_NOFOLLOW);
        if (fd >= 0) {
            ftruncate(fd, 0);
            close(fd);
        }
        unlink(path.c_str());
        unlink((path + ".tmp").c_str());
    }
    Close(local);
    Close(merged);
}
} // namespace aira::http_trace
