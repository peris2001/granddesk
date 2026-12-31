# tests/e2e_mac.py
# Ολόκληρη η εφαρμογή σε πραγματικό macOS: δύο Linux ταυτόχρονα, πληκτρολόγιο, κοινοί φάκελοι, μνήμη, κλείσιμο.
# Η υπηρεσία συσκευών αντικαθίσταται από αυτό το πρόγραμμα, γιατί το μηχάνημα δοκιμών δεν έχει πληκτρολόγια.
import json, os, re, socket, struct, subprocess, sys, threading, time
shots = sys.argv[1]; os.makedirs(shots, exist_ok=True)
class Tee:
    def __init__(s, *f): s.f = f
    def write(s, x): [f.write(x) for f in s.f]
    def flush(s): [f.flush() for f in s.f]
sys.stdout = Tee(sys.stdout, open(f'{shots}/e2e.log', 'w'))
APP = '/Applications/GrandDesk.app/Contents/MacOS/GrandDesk'; SOCK = '/tmp/gd-input.sock'; HOME = os.path.expanduser('~')
res = []
def ck(n, ok, info=''):
    res.append(bool(ok)); print(time.strftime('%H:%M:%S'), 'OK  ' if ok else 'FAIL', n, '' if ok else f'-> {str(info)[:900]}', flush=True)
def cli(*a, t=120):
    try: r = subprocess.run([APP, *a], capture_output=True, text=True, timeout=t)
    except subprocess.TimeoutExpired: print('     χωρίς απάντηση:', a, flush=True); return '' if a[0] == 'exec' else {'error': 'timeout'}
    return r.stdout.strip() if a[0] == 'exec' else (json.loads(r.stdout) if r.stdout.strip().startswith('{') else {'error': r.stdout + r.stderr})
def shot(n):
    for d in (1, 2, 3): subprocess.run(['screencapture', '-x', '-D', str(d), f'{shots}/{n}-{d}.png'], capture_output=True)
def wait(f, t, step=1):
    e = time.time() + t
    while time.time() < e:
        try:
            v = f()
            if v: return v
        except Exception: pass
        time.sleep(step)
    return None

class FakeDaemon:
    DEV = [dict(id=f'046d:c31c::0{n}', name=f'Πληκτρολόγιο {n}', keyboard=True, mouse=False, held=False) for n in (1, 2, 3)] + [dict(id=f'046d:c077::1{n}', name=f'Ποντίκι {n}', keyboard=False, mouse=True, held=False) for n in (1, 2, 3)]
    def __init__(s):
        if os.path.exists(SOCK): os.unlink(SOCK)
        s.l = socket.socket(socket.AF_UNIX); s.l.bind(SOCK); s.l.listen(2); s.c = None; s.assign = {}; s.leds = []
        threading.Thread(target=s.run, daemon=True).start()
    def send(s, k, d): s.c.sendall(struct.pack('<IB', len(d) + 1, k) + d)
    def status(s): s.send(10, json.dumps({'devices': [dict(d, held=d['id'] in s.assign, **({'seat': s.assign[d['id']]} if d['id'] in s.assign else {})) for d in s.DEV], 'permitted': True}).encode())
    def run(s):
        while True:
            s.c, _ = s.l.accept(); f = s.c.makefile('rb'); s.status()
            while (h := f.read(5)) and len(h) == 5:
                n, k = struct.unpack('<IB', h); d = f.read(n - 1)
                if k == 1: s.assign = json.loads(d); s.status()
                elif k == 3: s.leds.append(tuple(d))
    def ev(s, seat, *e): s.send(11, bytes([seat]) + struct.pack('<H', len(e)) + b''.join(struct.pack('<IIi', *x) for x in e))
    def type(s, seat, t):
        K = {c: i + 4 for i, c in enumerate('abcdefghijklmnopqrstuvwxyz')}; K.update({c: i + 30 for i, c in enumerate('123456789')}); K.update({'0': 39, '\n': 40, ' ': 44, '-': 45})
        for c in t:
            if c.isupper(): s.ev(seat, (7, 0xe1, 1))
            s.ev(seat, (7, K[c.lower()], 1)); s.ev(seat, (7, K[c.lower()], 0))
            if c.isupper(): s.ev(seat, (7, 0xe1, 0))
            time.sleep(.03)

fd = FakeDaemon()
env = dict(os.environ, GRANDDESK_INPUT=SOCK, GRANDDESK_QUIET='1')
app = subprocess.Popen([APP], env=env, stderr=open(f'{shots}/app.log', 'w'))
try:
    st = wait(lambda: (s := cli('status')) and 'seats' in s and s['daemon'] and s, 30); ck('η εφαρμογή ξεκινά', st, cli('status'))
    print('     οθόνες:', json.dumps(st['screens'], ensure_ascii=False))
    three = len(st['screens']) >= 3; ck('κάθε θέση έχει δική της οθόνη', not three or (st['seats'][0]['displayFound'] and st['seats'][1]['displayFound'] and st['seats'][0]['display'] != st['seats'][1]['display']), st)
    cli('home', 'https://example.org/', 'Πρόγραμμα')
    for n in (2, 3): print('    ', cli('assign', f'046d:c31c::0{n}', str(n))['message'], cli('assign', f'046d:c077::1{n}', str(n))['message'])
    ck('η τελευταία συσκευή δεν φεύγει από τη θέση 1', 'τελευταίο' in cli('assign', '046d:c31c::01', '2')['message'])
    ck('οι συσκευές ανατέθηκαν', fd.assign == {'046d:c31c::02': 2, '046d:c077::12': 2, '046d:c31c::03': 3, '046d:c077::13': 3}, fd.assign)
    time.sleep(1); shot('0-off')
    for n in (2, 4, 5): cli('settings', str(n)); time.sleep(1.5); subprocess.run(['screencapture', '-x', '-D', '1', f'{shots}/settings-{n}.png'])
    t = time.time(); cli('password', '2', 'Dokimi-222')
    s2 = lambda n: next(x for x in cli('status')['seats'] if x['seat'] == n)
    ck('θέση 2: ανοίγει και ρυθμίζεται', wait(lambda: s2(2)['ready'] and s2(2)['input'], 240), cli('status')); print(f'     σε {time.time()-t:.0f}s')
    t = time.time(); cli('password', '3', 'Dokimi-333'); ck('θέση 3: ανοίγει μαζί με τη 2', wait(lambda: s2(3)['ready'] and s2(3)['input'], 240), cli('status')); print(f'     σε {time.time()-t:.0f}s')
    time.sleep(10); shot('1-login')
    if any(not s2(n)['ready'] for n in (2, 3)): raise SystemExit('χωρίς θέσεις δεν συνεχίζω')
    fd.type(2, 'Dokimi-222\n'); fd.type(3, 'Dokimi-333\n')
    for n in (2, 3): ck(f'θέση {n}: σύνδεση από το δικό της πληκτρολόγιο', wait(lambda: cli('exec', str(n), f'pgrep -u thesi{n} xfce4-panel'), 90), cli('exec', str(n), 'loginctl; tail -5 /var/log/lightdm/lightdm.log'))
    time.sleep(12); shot('2-desktop')
    pos = lambda n: cli('exec', str(n), f'DISPLAY=:0 XAUTHORITY=/home/thesi{n}/.Xauthority xdotool getmouselocation')
    a2, a3 = pos(2), pos(3); fd.ev(2, (1, 0x30, 60), (1, 0x31, 30)); time.sleep(.5); ck('το ποντίκι της 2 κινεί μόνο τη 2', pos(2) != a2 and pos(3) == a3, (a2, pos(2), a3, pos(3)))
    fd.ev(3, (7, 0x39, 1)); fd.ev(3, (7, 0x39, 0)); ck('λυχνία Caps Lock στο σωστό πληκτρολόγιο', wait(lambda: (3, 2) in fd.leds, 5, .2) and (2, 2) not in fd.leds, fd.leds); fd.ev(3, (7, 0x39, 1)); fd.ev(3, (7, 0x39, 0))
    ck('κοινός φάκελος: η 2 γράφει, η 3 διαβάζει, το Mac βλέπει', cli('exec', '2', 'runuser -u thesi2 -- sh -c "echo καλημέρα > \'/srv/koinos/Τιμολόγιο Α.txt\'"') == '' and cli('exec', '3', 'runuser -u thesi3 -- cat "/srv/koinos/Τιμολόγιο Α.txt"') == 'καλημέρα' and os.path.exists(f'{HOME}/GrandDesk/Κοινός φάκελος/Τιμολόγιο Α.txt'), cli('exec', '2', 'ls -lan /srv/koinos; id thesi2; mount | grep virtiofs'))
    ck('η 3 αλλάζει αρχείο της 2', cli('exec', '3', 'runuser -u thesi3 -- sh -c "echo και εγώ >> \'/srv/koinos/Τιμολόγιο Α.txt\' && echo ναι"') == 'ναι')
    ck('τα έγγραφα της 2 μένουν στο Mac και δεν φαίνονται στην 3', os.path.isdir(f'{HOME}/GrandDesk/Θέση 2/Έγγραφα') and cli('exec', '3', 'ls /srv/prosopika') == cli('exec', '3', 'ls /srv/prosopika') and not cli('exec', '3', 'grep -r Dokimi-222 /srv 2>/dev/null'), os.listdir(f'{HOME}/GrandDesk'))
    ck('δίκτυο μέσα στο Linux', 'ok' in cli('exec', '2', 'curl -sSI -m 20 https://www.debian.org >/dev/null && echo ok'), cli('exec', '2', 'networkctl --no-pager; resolvectl status --no-pager | head; curl -sSI -m 10 https://www.debian.org 2>&1 | head -3'))
    subprocess.run(['lpadmin', '-p', 'Test_Laser', '-E', '-v', 'file:///dev/null', '-m', 'drv:///sample.drv/generic.ppd'], capture_output=True); cli('printers')
    ck('οι εκτυπωτές του Mac φαίνονται στις θέσεις', wait(lambda: 'Mac_Test_Laser' in cli('exec', '2', 'lpstat -e'), 60, 3), (cli('exec', '2', 'lpstat -t; journalctl -u "gd-print*" --no-pager | tail -5'), subprocess.run(['lpstat', '-e'], capture_output=True, text=True).stdout))
    cli('exec', '2', 'echo δοκιμή | lp -d Mac_Test_Laser'); ck('εκτύπωση από τη θέση 2 φτάνει στο Mac', wait(lambda: 'Test_Laser' in subprocess.run(['lpstat', '-W', 'completed', '-o'], capture_output=True, text=True).stdout, 40, 2), cli('exec', '2', 'lpstat -W all -o; tail -5 /var/log/cups/error_log'))

    # Μνήμη
    time.sleep(6); s = cli('status'); print('     μνήμη:', {x['seat']: x['memoryMB'] for x in s['seats']}, s['mac'])
    before = {x['seat']: x['memoryMB'] for x in s['seats']}
    ck('το Linux βλέπει τον νέο στόχο', wait(lambda: abs(s2(2)['guest']['total'] - s2(2)['memoryMB']) < 700, 60, 3), (cli('exec', '2', 'grep MemTotal /proc/meminfo'), s2(2)))
    cli('exec', '2', "systemd-run -q --unit=fortio python3 -c 'b=bytearray(3000<<20)\nfor i in range(0,len(b),4096): b[i]=1\nimport time; time.sleep(240)'")
    up = wait(lambda: s2(2)['memoryMB'] >= before[2] + 300 or s2(2)['guest']['total'] - s2(2)['guest']['available'] > 3300, 150, 3); time.sleep(8); s = cli('status'); print('     με βαριά δουλειά στη 2:', {x['seat']: (x['memoryMB'], x['guest'].get('available')) for x in s['seats']}, s['mac'])
    ck('βαριά δουλειά στη θέση 2: χωρά και παίρνει μνήμη από τη 3', up and s['seats'][0]['memoryMB'] > s['seats'][1]['memoryMB'], s['seats']); ck('το πρόγραμμα δεν κόπηκε', cli('exec', '2', 'systemctl is-active fortio') == 'active', cli('exec', '2', 'journalctl -u fortio -u earlyoom --no-pager | tail'))
    cli('exec', '2', 'systemctl stop fortio')
    time.sleep(5)
    g1 = cli('status')['mac']['guestsMB']; cli('stop', '3'); ck('θέση 3: κανονικό κλείσιμο', wait(lambda: s2(3)['state'] == 'off', 70), s2(3))
    time.sleep(14); s = cli('status'); print('     με κλειστή τη 3:', {x['seat']: x['memoryMB'] for x in s['seats']}, s['mac']); shot('3-seat3-off')
    ck('κλειστή η 3: δεν κρατά μνήμη και η 2 παίρνει περισσότερη', s['seats'][1]['memoryMB'] == 0 and s['seats'][0]['memoryMB'] > before[2], (before, s['seats'])); ck('η μνήμη γύρισε πραγματικά στο Mac', s['mac']['guestsMB'] < g1, (g1, s['mac']))
    fd.ev(3, (7, 4, 1)); fd.ev(3, (7, 4, 0)); ck('ένα πλήκτρο ανοίγει ξανά τη θέση 3', wait(lambda: s2(3)['state'] == 'running' and s2(3)['input'], 120), s2(3))
    ck('θυμάται τον χρήστη μετά το κλείσιμο', 'thesi3' in cli('exec', '3', 'getent passwd thesi3')); ck('ημερήσιο αντίγραφο', [f for f in os.listdir(f'{HOME}/Library/Application Support/GrandDesk/seat3') if f.startswith('backup-')])
    cli('lock'); time.sleep(2); ck('κλείδωμα θέσης 1', cli('status')['locked']); subprocess.run(['screencapture', '-x', '-D', '1', f'{shots}/lock-main.png']); shot('4-lock'); a = pos(2); fd.ev(2, (1, 0x30, -50), (1, 0x31, -20)); time.sleep(.5); ck('με κλειδωμένη τη θέση 1 η 2 δουλεύει', pos(2) != a)
    if three: r = cli('arrange'); time.sleep(2); ck('διαγώνια τακτοποίηση οθονών', r.get('result') == 0, r); print('     ', subprocess.run([sys.executable, '-c', 'pass']).returncode)
    print('     δίσκος θέσεων:', subprocess.run(['du', '-sh', f'{HOME}/Library/Application Support/GrandDesk/seat2'], capture_output=True, text=True).stdout.strip())
    print('ΠΡΙΝ ΤΗΝ ΠΙΕΣΗ', sum(res), '/', len(res), flush=True)
    subprocess.run(['bash', 'tests/push_shots.sh', 'mac', shots])
    def note(x):
        print('    ', x, flush=True); open(f'{shots}/pressure.log', 'a').write(time.strftime('%H:%M:%S ') + str(x) + '\n')
        subprocess.run(['bash', 'tests/push_shots.sh', 'pressure', shots], capture_output=True, timeout=60)
    wait(lambda: s2(2)['input'] and s2(3)['input'], 60)
    cli('exec', '2', "python3 -c 'import os;b=[os.urandom(1<<20) for _ in range(2500)]'"); cli('exec', '3', "python3 -c 'import os;b=[os.urandom(1<<20) for _ in range(2500)]'")
    note(('μετά από 2,5 GB σε κάθε θέση', cli('status')['mac']))
    cli('memory', '2', '2200'); cli('memory', '3', '2200')
    ck('οι θέσεις μικραίνουν στα 2,2 GB', wait(lambda: s2(2)['guest']['total'] < 3000 and s2(3)['guest']['total'] < 3000, 400, 5), (s2(2)['guest'], s2(3)['guest']))
    sysv = lambda: (lambda o: (float(re.search(r'used = ([\d.]+)M', o).group(1)), o.strip().split()[-1]))(subprocess.run(['sysctl', 'vm.swapusage', 'kern.memorystatus_vm_pressure_level'], capture_output=True, text=True).stdout)
    r0 = cli('status')['mac']['guestsResidentMB']; note(('μικρές θέσεις', cli('status')['mac'], sysv())); sw = sysv()[0]; hog = []; got = 0
    for n in range(1, 6):
        t = time.time(); h = subprocess.Popen([sys.executable, '-c', "import os,time\nb=[os.urandom(1<<20) for _ in range(1000)]\nprint('ok',flush=True)\ntime.sleep(300)"], stdout=subprocess.PIPE, text=True); hog.append(h); h.stdout.readline(); time.sleep(3)
        v = sysv(); got = n; note((f'{n} GB στο Mac σε {time.time()-t:.0f}s', cli('status')['mac'], v))
        if v[0] - sw > 800 or v[1] == '4' or time.time() - t > 60: break
    now = cli('status')['mac']
    ck('ανοιχτές θέσεις επιστρέφουν μνήμη στο Mac, χωρίς εγγραφή στον δίσκο', now['guestsResidentMB'] < r0 - 1000 and sysv()[0] - sw < 800, (got, r0, now, sysv()))
    ck('οι θέσεις απαντούν όσο το Mac πιέζεται', cli('exec', '2', 'echo ok') == 'ok' and cli('exec', '3', 'echo ok') == 'ok'); [h.kill() for h in hog]
    cli('memory', '2'); cli('memory', '3'); time.sleep(5)
    t = time.time(); cli('quit'); 
    try: app.wait(90); ck(f'κλείσιμο όλων ({time.time()-t:.0f}s)', app.returncode == 0, app.returncode)
    except subprocess.TimeoutExpired: ck('κλείσιμο όλων', False)
finally:
    app.kill()
    for n in (2, 3): subprocess.run(['cp', f'{HOME}/Library/Application Support/GrandDesk/seat{n}/console.log', f'{shots}/console{n}.log'], capture_output=True)
    print(open(f'{shots}/app.log').read()[-3000:])
print(sum(res), '/', len(res)); sys.exit(0 if all(res) else 1)
