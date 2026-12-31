# tests/seize.py
# Στο μηχάνημα δοκιμών: η πραγματική υπηρεσία κρατά αποκλειστικά ένα πραγματικό πληκτρολόγιο USB και μετά το αφήνει.
import json, socket, struct, sys, time
s = socket.socket(socket.AF_UNIX); s.connect('/var/run/granddesk-test.sock'); f = s.makefile('rb'); s.settimeout(15)
def send(k, d): s.sendall(struct.pack('<IB', len(d) + 1, k) + d)
def state():
    while True:
        n, k = struct.unpack('<IB', f.read(5)); d = f.read(n - 1)
        if k == 10: return json.loads(d)
def until(fn):
    while True:
        x = state()
        if fn(x): return x
x = state(); print(x); assert x['permitted'], 'χωρίς άδεια'
dev = x['devices'][0]['id']
send(1, json.dumps({dev: 2}).encode()); x = until(lambda x: x.get('error') or any(d['held'] for d in x['devices'])); print(x); assert x['devices'][0]['held'], x
print('OK   αποκλειστική χρήση πραγματικού πληκτρολογίου')
send(2, b'\x01'); send(2, b'\x00'); send(1, b'{}'); x = until(lambda x: not any(d['held'] for d in x['devices'])); print('OK   επιστροφή στο Mac')
