"""Tests for LinuxRfcommTransport round-trip behavior."""

import socket
import sys
import time

import pytest

if sys.platform == "darwin":
    pytest.skip("Linux transport only", allow_module_level=True)

from pybmap.errors import BmapConnectionError, BmapTimeoutError
from pybmap.transport import LinuxRfcommTransport


class FakeSocket:
    """In-memory stand-in for a connected RFCOMM socket."""

    def __init__(self, replies=()):
        self.sent = []
        self.replies = list(replies)
        self.timeout = None
        self.closed = False

    def send(self, data):
        self.sent.append(data)
        return len(data)

    def recv(self, size):
        action = self.replies.pop(0)
        if isinstance(action, Exception):
            raise action
        return action

    def settimeout(self, timeout):
        self.timeout = timeout

    def close(self):
        self.closed = True


def connected_transport(sock):
    transport = LinuxRfcommTransport.__new__(LinuxRfcommTransport)
    transport._sock = sock
    transport.timeout = 3.0
    return transport


def test_send_recv_reads_reply_without_fixed_delay(monkeypatch):
    """The round-trip path must not sleep: recv already blocks for the reply."""
    sleeps = []
    monkeypatch.setattr(time, "sleep", sleeps.append)
    sock = FakeSocket([b"pong"])
    transport = connected_transport(sock)

    assert transport.send_recv(b"ping") == b"pong"

    assert sock.sent == [b"ping"]
    assert sleeps == []


def test_send_recv_requires_connection():
    transport = connected_transport(None)

    with pytest.raises(BmapConnectionError, match="Not connected"):
        transport.send_recv(b"ping")


def test_send_recv_timeout_without_response():
    sock = FakeSocket([socket.timeout()])
    transport = connected_transport(sock)

    with pytest.raises(BmapTimeoutError, match="No response"):
        transport.send_recv(b"ping")


def test_send_recv_drain_collects_pending_data_and_restores_timeout():
    sock = FakeSocket([b"a", b"b", socket.timeout()])
    transport = connected_transport(sock)

    assert transport.send_recv(b"ping", drain=True) == b"ab"
    assert sock.timeout == 3.0
