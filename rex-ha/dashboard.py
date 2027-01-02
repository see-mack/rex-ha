"""Reads dashboards from Home Assistant, which only gives them out over a WebSocket.

Rex has no WebSocket and macOS's curl can't open one, so this is a small client
with nothing to install. Standard input is a JSON object with the address, the
token and the commands to run. The token is never printed. Every command here
only reads: anything not in READS is refused.
"""
import base64, json, os, socket, ssl, struct, sys
from urllib.parse import urlsplit

READS = {
    "auth/current_user", "config/entity_registry/get_entries", "frontend/get_system_data", "frontend/get_user_data", "get_config",
    "lovelace/config", "lovelace/dashboards/list", "recorder/statistic_during_period",
    "recorder/statistics_during_period", "test_condition",
}
TIMEOUT = 8


class Socket:
    def __init__(self, url):
        parts = urlsplit(url)
        secure = parts.scheme == "https"
        port = parts.port or (443 if secure else 80)
        self.sock = socket.create_connection((parts.hostname, port), TIMEOUT)
        if secure:
            self.sock = ssl.create_default_context().wrap_socket(self.sock, server_hostname=parts.hostname)
        self.file = self.sock.makefile("rb")
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((
            f"GET {parts.path.rstrip('/')}/api/websocket HTTP/1.1\r\nHost: {parts.netloc}\r\nUpgrade: websocket\r\n"
            f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        if b" 101 " not in self.file.readline():
            raise OSError("no WebSocket")
        while self.file.readline().strip():
            pass

    def frame(self, opcode, data):
        size, mask = len(data), os.urandom(4)
        head = bytes([0x80 | opcode])
        if size < 126: head += bytes([0x80 | size])
        elif size < 65536: head += bytes([0x80 | 126]) + struct.pack(">H", size)
        else: head += bytes([0x80 | 127]) + struct.pack(">Q", size)
        self.sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def send(self, message):
        self.frame(1, json.dumps(message).encode())

    def read(self, count):
        data = self.file.read(count)
        if len(data) < count:
            raise OSError("closed")
        return data

    def receive(self):
        whole = b""
        while True:
            first, size = self.read(2)
            size &= 127
            if size == 126: size = struct.unpack(">H", self.read(2))[0]
            elif size == 127: size = struct.unpack(">Q", self.read(8))[0]
            data, opcode = self.read(size), first & 15
            if opcode == 8: raise OSError("closed")
            if opcode == 9: self.frame(10, data)
            elif opcode < 3:
                whole += data
                if first & 128: return json.loads(whole)


def main():
    asked = json.load(sys.stdin)
    if any(command["type"] not in READS for command in asked["commands"]):
        return {"error": "not a command that only reads"}
    try:
        ws = Socket(asked["url"])
        ws.receive()
        ws.send({"type": "auth", "access_token": asked["token"]})
        if ws.receive().get("type") != "auth_ok":
            return {"error": "Home Assistant rejected the token", "rejected": True}
        results = []
        for number, command in enumerate(asked["commands"], 1):
            ws.send({**command, "id": number})
            answer = ws.receive()
            while answer.get("id") != number: answer = ws.receive()
            # A missing dashboard is an answer too, so it doesn't stop the rest.
            results.append(answer.get("result") if answer.get("success") else False)
        return {"results": results}
    except (OSError, ValueError):
        return {"error": "Can't read the dashboard"}


print(json.dumps(main()))
