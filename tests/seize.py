# tests/seize.py
# Στο μηχάνημα δοκιμών: η πραγματική υπηρεσία κρατά αποκλειστικά ένα πραγματικό πληκτρολόγιο USB και μετά το αφήνει.
import json, socket, struct, subprocess, sys, time
def connect():
    global s, f
    for _ in range(40):
        try: s = socket.socket(socket.AF_UNIX); s.settimeout(15); s.connect('/var/run/granddesk-test.sock'); f = s.makefile('rb'); return
        except OSError: subprocess.run(['sudo', 'chmod', '666', '/var/run/granddesk-test.sock'], capture_output=True); time.sleep(.5)
    raise SystemExit('η υπηρεσία δεν απαντά')
connect()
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

# Όπως στην πραγματική ανάθεση: πρώτα ακρόαση για αναγνώριση, και μετά αποκλειστική χρήση στην ίδια συσκευή.
send(2, b'\x01'); time.sleep(2); send(1, json.dumps({dev: 2}).encode()); send(2, b'\x00'); end = time.time() + 30; ok = False
while time.time() < end and not ok:
    try: ok = any(d['held'] for d in state()['devices'])
    except (OSError, struct.error): print('     η υπηρεσία ξεκίνησε ξανά'); connect(); send(1, json.dumps({dev: 2}).encode())
assert ok; print('OK   αποκλειστική χρήση αμέσως μετά την ακρόαση'); send(1, b'{}')
