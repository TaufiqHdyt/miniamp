"""Exercise the Swift client against a private Unix socket, without opening Discord."""
import json
import socket
import struct
import subprocess
import tempfile
from pathlib import Path


def receive(stream, opcode):
    code, size = struct.unpack("<II", stream.read(8))
    assert code == opcode
    return json.loads(stream.read(size))


def send(stream, opcode, frame):
    data = json.dumps(frame).encode()
    stream.write(struct.pack("<II", opcode, len(data)) + data)
    stream.flush()


def handshake(server):
    conn, _ = server.accept()
    conn.settimeout(5)
    stream = conn.makefile("rwb")
    assert receive(stream, 0) == {"client_id": "123456789012345678", "v": 1}
    send(stream, 1, {"evt": "READY"})
    return conn, stream


def activity(stream):
    message = receive(stream, 1)
    assert message["cmd"] == "SET_ACTIVITY"
    send(stream, 1, {"nonce": message["nonce"], "cmd": message["cmd"]})
    return message["args"]["activity"]


with tempfile.TemporaryDirectory(dir="/private/tmp") as folder, socket.socket(socket.AF_UNIX) as server:
    path = str(Path(folder) / "discord-test.sock")
    server.bind(path)
    server.listen()
    server.settimeout(6)
    with subprocess.Popen(["build/check-discord", path]) as process:
        try:
            conn, stream = handshake(server)
            with conn, stream:
                first = activity(stream)
                assert first["assets"] == {"large_image": "miniamp"}
                assert first["type"] == 2 and first["status_display_type"] == 2
                assert first["details"] == "Artist - First" and first["state"] == "Album"
                assert first["timestamps"] == {"start": 975, "end": 1075}
            conn, stream = handshake(server)
            with conn, stream:
                send(stream, 3, {"ping": 1})
                assert activity(stream) == first
                assert receive(stream, 4) == {"ping": 1}
                assert activity(stream) is None
                assert activity(stream)["details"] == "Next"
                assert receive(stream, 1)["args"]["activity"] is None
            assert process.wait(timeout=3) == 0
        finally:
            if process.poll() is None:
                process.kill()
print("Discord IPC checks passed")
