#include "socks5_relay.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <fcntl.h>
#include <netdb.h>
#include <poll.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <thread>
#include <vector>

namespace aira::network {
namespace {

class Fd {
 public:
  explicit Fd(int fd = -1) : fd_(fd) {
    if (fd_ >= 0) fcntl(fd_, F_SETFD, FD_CLOEXEC);
  }
  ~Fd() {
    if (fd_ >= 0) close(fd_);
  }
  Fd(Fd&& other) noexcept : fd_(other.Release()) {}
  int Get() const { return fd_; }
  int Release() {
    int fd = fd_;
    fd_ = -1;
    return fd;
  }

 private:
  int fd_;
};

using Clock = std::chrono::steady_clock;
using Deadline = Clock::time_point;
constexpr int kMaxConnections = 96;

struct Session {
  Fd cancel;
  std::string host;
  std::string service;
  std::vector<uint8_t> credentials;
  std::atomic<int> active{0};

  Session(Fd fd, std::string host, int port, const std::string& username, const std::string& password)
      : cancel(std::move(fd)), host(std::move(host)), service(std::to_string(port)) {
    credentials = {1, static_cast<uint8_t>(username.size())};
    credentials.insert(credentials.end(), username.begin(), username.end());
    credentials.push_back(static_cast<uint8_t>(password.size()));
    credentials.insert(credentials.end(), password.begin(), password.end());
  }
};

bool SetNonblocking(int fd) {
  int flags = fcntl(fd, F_GETFL);
  return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}

bool Wait(int fd, short events, int cancel, Deadline deadline = Deadline::max()) {
  pollfd fds[] = {{fd, events, 0}, {cancel, POLLIN, 0}};
  for (;;) {
    int timeout = -1;
    if (deadline != Deadline::max()) {
      auto left = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
      if (left <= 0) return false;
      timeout = static_cast<int>(left);
    }
    int count = poll(fds, 2, timeout);
    if (count < 0 && errno == EINTR) continue;
    return count > 0 && !fds[1].revents && (fds[0].revents & (events | POLLHUP | POLLERR));
  }
}

bool IsLoopbackPort(const sockaddr_storage& addr, uint16_t port) {
  if (addr.ss_family == AF_INET) {
    auto& ip = reinterpret_cast<const sockaddr_in&>(addr);
    return ip.sin_port == port && ip.sin_addr.s_addr == htonl(INADDR_LOOPBACK);
  }
  if (addr.ss_family == AF_INET6) {
    auto& ip = reinterpret_cast<const sockaddr_in6&>(addr);
    const uint32_t loopback = htonl(INADDR_LOOPBACK);
    return ip.sin6_port == port && IN6_IS_ADDR_V4MAPPED(&ip.sin6_addr) &&
           std::memcmp(&ip.sin6_addr.s6_addr[12], &loopback, sizeof(loopback)) == 0;
  }
  return false;
}

bool SocketMatches(int fd, uint16_t port, bool peer) {
  sockaddr_storage addr{};
  socklen_t size = sizeof(addr);
  int result = peer ? getpeername(fd, reinterpret_cast<sockaddr*>(&addr), &size)
                    : getsockname(fd, reinterpret_cast<sockaddr*>(&addr), &size);
  return result == 0 && IsLoopbackPort(addr, port);
}

// A loopback listener is visible to other apps. Only admit connections whose
// reverse TCP tuple belongs to a socket held by ArkWeb in this process.
bool IsOwnClient(uint16_t client, uint16_t listener) {
#ifdef __APPLE__
  DIR* dir = opendir("/dev/fd");
#else
  DIR* dir = opendir("/proc/self/fd");
#endif
  auto ownsConnection = [client, listener](int fd) {
    if (!SocketMatches(fd, client, false)) return false;
    Fd pinned(dup(fd));
    return SocketMatches(pinned.Get(), client, false) && SocketMatches(pinned.Get(), listener, true);
  };
  if (!dir) {
    // Some sandboxes hide procfs even for the current process.
    rlimit limit{};
    if (getrlimit(RLIMIT_NOFILE, &limit) != 0) return false;
    const int upper = static_cast<int>(std::min<rlim_t>(limit.rlim_cur, 65536));
    for (int fd = 0; fd < upper; ++fd) {
      if (ownsConnection(fd)) return true;
    }
    return false;
  }
  bool found = false;
  while (dirent* entry = readdir(dir)) {
    char* end = nullptr;
    long number = std::strtol(entry->d_name, &end, 10);
    if (!*end && number >= 0 && ownsConnection(static_cast<int>(number))) {
      found = true;
      break;
    }
  }
  closedir(dir);
  return found;
}

Fd Connect(const Session& session, Deadline deadline) {
  addrinfo hints{};
  hints.ai_socktype = SOCK_STREAM;
  addrinfo* addresses = nullptr;
  if (getaddrinfo(session.host.c_str(), session.service.c_str(), &hints, &addresses) != 0) return Fd();
  std::unique_ptr<addrinfo, decltype(&freeaddrinfo)> owner(addresses, freeaddrinfo);
  for (addrinfo* address = addresses; address; address = address->ai_next) {
    Fd fd(socket(address->ai_family, SOCK_STREAM, 0));
    if (!SetNonblocking(fd.Get())) continue;
    int result = connect(fd.Get(), address->ai_addr, address->ai_addrlen);
    if (result < 0 && errno != EINPROGRESS) continue;
    if (!Wait(fd.Get(), POLLOUT, session.cancel.Get(), deadline)) break;
    int error = 0;
    socklen_t length = sizeof(error);
    if (getsockopt(fd.Get(), SOL_SOCKET, SO_ERROR, &error, &length) == 0 && !error) return fd;
  }
  return Fd();
}

template <typename Operation>
bool TransferAll(int fd, short events, int cancel, Deadline deadline, size_t size, Operation operation) {
  size_t offset = 0;
  while (offset < size && Wait(fd, events, cancel, deadline)) {
    ssize_t count = operation(offset, size - offset);
    if (count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
    if (count <= 0) return false;
    offset += static_cast<size_t>(count);
  }
  return offset == size;
}

bool ReadAll(int fd, int cancel, Deadline deadline, uint8_t* data, size_t size) {
  return TransferAll(fd, POLLIN, cancel, deadline, size, [fd, data](size_t offset, size_t remaining) {
    return recv(fd, data + offset, remaining, 0);
  });
}

bool WriteAll(int fd, int cancel, Deadline deadline, const uint8_t* data, size_t size) {
  return TransferAll(fd, POLLOUT, cancel, deadline, size, [fd, data](size_t offset, size_t remaining) {
    return send(fd, data + offset, remaining, MSG_NOSIGNAL);
  });
}

struct Direction {
  uint8_t data[16384];
  size_t begin = 0;
  size_t end = 0;
  bool eof = false;
};

bool Forward(int from, int to, short readable, short writable, Direction& buf) {
  if (buf.begin == buf.end && !buf.eof && readable) {
    ssize_t count = recv(from, buf.data, sizeof(buf.data), 0);
    if (count < 0) return errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK;
    buf.begin = 0;
    buf.end = static_cast<size_t>(count);
    if (count == 0) {
      buf.eof = true;
      shutdown(to, SHUT_WR);
    }
  }
  if (buf.begin < buf.end && writable) {
    ssize_t count = send(to, buf.data + buf.begin, buf.end - buf.begin, MSG_NOSIGNAL);
    if (count < 0) return errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK;
    if (!count) return false;
    buf.begin += static_cast<size_t>(count);
  }
  return true;
}

short Interests(const Direction& read, const Direction& write) {
  return (!read.eof && read.begin == read.end ? POLLIN : 0) | (write.begin < write.end ? POLLOUT : 0);
}

void Tunnel(int client, int upstream, int cancel) {
  Direction outbound, inbound;
  while (!outbound.eof || !inbound.eof) {
    short cf = Interests(outbound, inbound), uf = Interests(inbound, outbound);
    pollfd fds[] = {{cf ? client : -1, cf, 0}, {uf ? upstream : -1, uf, 0}, {cancel, POLLIN, 0}};
    if (poll(fds, 3, -1) < 0) {
      if (errno == EINTR) continue;
      return;
    }
    if (fds[2].revents || ((fds[0].revents | fds[1].revents) & (POLLERR | POLLNVAL))) return;
    short c = fds[0].revents, u = fds[1].revents;
    if (!Forward(client, upstream, c & (POLLIN | POLLHUP), u & (POLLOUT | POLLHUP), outbound) ||
        !Forward(upstream, client, u & (POLLIN | POLLHUP), c & (POLLOUT | POLLHUP), inbound))
      return;
  }
}

void Serve(int client, const Session& session) {
  const auto deadline = Clock::now() + std::chrono::seconds(15);
  const int cancel = session.cancel.Get();
  uint8_t header[2], methods[255];
  if (!SetNonblocking(client) || !ReadAll(client, cancel, deadline, header, 2) || header[0] != 5 ||
      !ReadAll(client, cancel, deadline, methods, header[1]) ||
      std::find(methods, methods + header[1], 0) == methods + header[1])
    return;

  Fd upstream = Connect(session, deadline);
  uint8_t greet[] = {5, 1, 2};  // Only RFC 1929 when the user specified credentials.
  uint8_t response[2];
  const auto& credentials = session.credentials;
  bool authenticated =
      upstream.Get() >= 0 && WriteAll(upstream.Get(), cancel, deadline, greet, sizeof(greet)) &&
      ReadAll(upstream.Get(), cancel, deadline, response, 2) && response[0] == 5 && response[1] == 2 &&
      WriteAll(upstream.Get(), cancel, deadline, credentials.data(), credentials.size()) &&
      ReadAll(upstream.Get(), cancel, deadline, response, 2) && response[0] == 1 && response[1] == 0;
  uint8_t reply[] = {5, static_cast<uint8_t>(authenticated ? 0 : 255)};
  if (!WriteAll(client, cancel, deadline, reply, 2) || !authenticated) return;
  // From the CONNECT command onwards both sides speak the same protocol.
  Tunnel(client, upstream.Get(), cancel);
}

void Listen(Fd listener, std::shared_ptr<Session> session, uint16_t port) {
  while (Wait(listener.Get(), POLLIN, session->cancel.Get())) {
    sockaddr_in peer{};
    socklen_t size = sizeof(peer);
    Fd client(accept(listener.Get(), reinterpret_cast<sockaddr*>(&peer), &size));
    if (client.Get() < 0 || session->active >= kMaxConnections ||
        peer.sin_addr.s_addr != htonl(INADDR_LOOPBACK) || !IsOwnClient(peer.sin_port, port))
      continue;
    ++session->active;
    try {
      std::thread([session, client = std::move(client)] {
        try {
          Serve(client.Get(), *session);
        } catch (...) {
        }
        --session->active;
      }).detach();
    } catch (...) {
      --session->active;
    }
  }
}

}  // namespace

std::unique_ptr<Socks5Relay> Socks5Relay::Start(std::string host, int port, const std::string& username,
                                                const std::string& password) {
  if (host.empty() || host.find('\0') != std::string::npos || port <= 0 || port > 65535 || username.empty() ||
      username.size() > 255 || password.empty() || password.size() > 255)
    return nullptr;
  if (host.front() == '[' && host.back() == ']') host = host.substr(1, host.size() - 2);
  Fd listener(socket(AF_INET, SOCK_STREAM, 0));
  sockaddr_in local{};
  local.sin_family = AF_INET;
  local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t size = sizeof(local);
  if (!SetNonblocking(listener.Get()) || bind(listener.Get(), reinterpret_cast<sockaddr*>(&local), size) != 0 ||
      listen(listener.Get(), 64) != 0 ||
      getsockname(listener.Get(), reinterpret_cast<sockaddr*>(&local), &size) != 0)
    return nullptr;
  int ends[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) < 0) return nullptr;
  Fd reader(ends[0]), writer(ends[1]);
  auto session = std::make_shared<Session>(std::move(reader), host, port, username, password);
  auto relay = std::unique_ptr<Socks5Relay>(new Socks5Relay(ntohs(local.sin_port), writer.Release()));
  std::thread(Listen, std::move(listener), std::move(session), local.sin_port).detach();
  return relay;
}

void Socks5Relay::Close() {
  if (cancel_writer_ >= 0) {
    shutdown(cancel_writer_, SHUT_RDWR);
    close(cancel_writer_);
    cancel_writer_ = -1;
  }
}

Socks5Relay::~Socks5Relay() { Close(); }

}  // namespace aira::network
