"""Exercise the native relay with real sockets and an isolated SOCKS5 peer."""
import ctypes
import os
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import unittest
from pathlib import Path

from proxy_lab import recv_exact

CPP = Path(__file__).resolve().parents[2] / 'AiraBrowser/entry/src/main/cpp'
GREET = bytes([5, 1, 0])
TARGET = b'example.invalid'
CONNECT = bytes([5, 1, 0, 3, len(TARGET)]) + TARGET + bytes([1, 187])
CONNECTED = bytes([5, 0, 0, 1, 0, 0, 0, 0, 0, 0])
PASSWORD = '代理 password'.encode()


class Upstream(socketserver.BaseRequestHandler):
    def handle(self):
        sock = self.request
        sock.settimeout(5)
        if recv_exact(sock, 3) != bytes([5, 1, 2]):
            return
        sock.sendall(bytes([5, 2]))
        version, size = recv_exact(sock, 2)
        user = recv_exact(sock, size)
        size, = recv_exact(sock, 1)
        password = recv_exact(sock, size)
        accepted = version == 1 and user == b'user' and password == PASSWORD
        sock.sendall(bytes([1, 0 if accepted else 1]))
        if not accepted or recv_exact(sock, len(CONNECT)) != CONNECT:
            return
        sock.sendall(CONNECTED)
        while data := sock.recv(8192):
            sock.sendall(data)
        sock.sendall(b'finished')


class RelayTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        driver = Path(tmp.name) / 'driver.cpp'
        driver.write_text('''
#include "socks5_relay.h"
using aira::network::Socks5Relay;
extern "C" Socks5Relay* start(int port, const char* password) {
  return Socks5Relay::Start("localhost", port, "user", password).release();
}
extern "C" int port(Socks5Relay* relay) { return relay->Port(); }
extern "C" void stop(Socks5Relay* relay) { delete relay; }
''')
        so = Path(tmp.name) / 'relay.so'
        subprocess.run([os.environ.get('CXX', 'c++'), '-std=c++17', '-pthread', '-fPIC', '-shared',
                        '-I', str(CPP), str(driver), str(CPP / 'socks5_relay.cpp'), '-o', str(so)], check=True)
        cls.lib = ctypes.CDLL(str(so))
        cls.lib.start.argtypes = [ctypes.c_int, ctypes.c_char_p]
        cls.lib.start.restype = ctypes.c_void_p
        cls.lib.port.argtypes = cls.lib.stop.argtypes = [ctypes.c_void_p]
        cls.lib.stop.restype = None
        cls.server = socketserver.ThreadingTCPServer(('127.0.0.1', 0), Upstream)
        cls.server.daemon_threads = True
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.server.server_close)
        cls.addClassCleanup(cls.server.shutdown)

    def start(self, password=PASSWORD):
        self.handle = self.lib.start(self.server.server_address[1], password)
        self.assertTrue(self.handle)
        self.port = self.lib.port(self.handle)
        self.addCleanup(self.stop)

    def stop(self):
        if self.handle:
            self.lib.stop(self.handle)
            self.handle = None

    def client(self):
        sock = socket.create_connection(('127.0.0.1', self.port), timeout=4)
        self.addCleanup(sock.close)
        sock.sendall(GREET)
        return sock

    def test_authenticated_tunnels_and_half_close(self):
        self.start()
        clients = [self.client() for _ in range(4)]
        for sock in clients:
            self.assertEqual(recv_exact(sock, 2), bytes([5, 0]))
            sock.sendall(CONNECT)
            self.assertEqual(recv_exact(sock, len(CONNECTED)), CONNECTED)
        payload = bytes(range(256)) * 1024
        for sock in clients:
            sock.sendall(payload)
            sock.shutdown(socket.SHUT_WR)
            self.assertEqual(recv_exact(sock, len(payload)), payload)
            self.assertEqual(recv_exact(sock, 8), b'finished')

    def test_bad_password(self):
        self.start(b'wrong')
        self.assertEqual(recv_exact(self.client(), 2), bytes([5, 255]))

    def test_stop_cancels_active_tunnel(self):
        self.start()
        sock = self.client()
        self.assertEqual(recv_exact(sock, 2), bytes([5, 0]))
        sock.sendall(CONNECT)
        self.assertEqual(recv_exact(sock, len(CONNECTED)), CONNECTED)
        self.stop()
        self.assertEqual(sock.recv(1), b'')

    def test_other_process_cannot_use_relay(self):
        self.start()
        probe = """
import socket, sys
s = socket.create_connection(('127.0.0.1', int(sys.argv[1])), timeout=3)
try:
    s.sendall(bytes([5, 1, 0]))
    assert s.recv(2) == b''
except ConnectionResetError:
    pass
"""
        subprocess.run([sys.executable, '-c', probe, str(self.port)], check=True)


if __name__ == '__main__':
    unittest.main()
