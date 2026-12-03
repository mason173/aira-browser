#pragma once

#include <memory>
#include <string>

namespace aira::network {

// Adapts ArkWeb's in-process, unauthenticated SOCKS5 client to RFC 1929.
// Destroying the handle or calling Close cancels the listener and open tunnels.
class Socks5Relay {
 public:
  static std::unique_ptr<Socks5Relay> Start(std::string host, int port, const std::string& username,
                                            const std::string& password);
  ~Socks5Relay();
  void Close();
  int Port() const { return port_; }
  Socks5Relay(const Socks5Relay&) = delete;
  Socks5Relay& operator=(const Socks5Relay&) = delete;

 private:
  Socks5Relay(int port, int cancel_writer) : port_(port), cancel_writer_(cancel_writer) {}
  int port_;
  int cancel_writer_;
};

}  // namespace aira::network
