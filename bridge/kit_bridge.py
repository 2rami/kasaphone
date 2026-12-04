"""키트를 다른 컴퓨터에 꽂았을 때 그 USB 시리얼을 TCP 로 내준다. 앱은 SSH 터널로 붙는다(127.0.0.1 만 연다).

  python kit_bridge.py COM3 [8799]

포트를 여는 순간 키트가 한 번 리셋된다. 그래서 다리는 계속 떠 있고 앱이 몇 번 다시 붙어도 포트는 안 다시 연다.
"""
import socket
import sys
import threading

import serial

port = sys.argv[1]
tcp = int(sys.argv[2]) if len(sys.argv) > 2 else 8799
ser = serial.Serial(port, 115200, timeout=None)
client = None


def from_kit():
    global client
    while True:
        # 한 바이트를 기다렸다 쌓인 만큼 — 시간 제한으로 모으면 소리 틀이 그만큼 늦는다
        b = ser.read(1)
        b += ser.read(ser.in_waiting)
        c = client
        if c is None:
            continue  # 붙은 앱이 없으면 버린다. 쌓아 두면 다음에 붙은 앱이 옛 소리부터 받는다
        try:
            c.sendall(b)
        except OSError:
            pass


threading.Thread(target=from_kit, daemon=True).start()
srv = socket.create_server(("127.0.0.1", tcp))
print(f"kit bridge {port} -> 127.0.0.1:{tcp}", flush=True)
while True:
    c, _ = srv.accept()
    c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    client = c
    print("app connected", flush=True)
    try:
        while True:
            b = c.recv(4096)
            if not b:
                break
            ser.write(b)
    except OSError:
        pass
    finally:
        if client is c:
            client = None
        c.close()
        print("app gone", flush=True)
