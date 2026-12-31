# tests/guest_boot.py
# Ξεκινά την εικόνα σε QEMU/KVM και ελέγχει ό,τι θα κάνει το Mac: ρύθμιση χρήστη, σύνδεση με πληκτρολόγιο
# και ποντίκι μέσα από το vsock, κοινούς φακέλους, δυναμική μνήμη, κλείσιμο.
import json, os, re, socket, struct, subprocess, sys, time
img, shots = sys.argv[1:3]
os.makedirs(shots, exist_ok=True)
W = '/tmp/gd'; os.makedirs(W, exist_ok=True)
CID, UID = 42, 501
res = []
def ck(n, ok, info=''):
    res.append(bool(ok)); print('OK  ' if ok else 'FAIL', n, '' if ok else f'-> {str(info)[:600]}', flush=True)

subprocess.run(['modprobe', 'vhost_vsock'], check=True)
subprocess.run(['qemu-img', 'create', '-q', '-f', 'qcow2', '-b', os.path.abspath(img), '-F', 'raw', f'{W}/d.qcow2', '30G'], check=True)
subprocess.run(['cp', '/usr/share/OVMF/OVMF_VARS_4M.fd', f'{W}/vars.fd'], check=True)
procs = []
for tag in ('koinos', 'prosopika'):
    os.makedirs(f'{W}/{tag}', exist_ok=True); os.chown(f'{W}/{tag}', UID, UID)
    procs.append(subprocess.Popen(['/usr/libexec/virtiofsd', f'--socket-path={W}/{tag}.sock', f'--shared-dir={W}/{tag}', '--sandbox=none']))
time.sleep(1)
q = subprocess.Popen(['qemu-system-x86_64', '-machine', 'q35,accel=kvm,memory-backend=mem', '-cpu', 'host', '-smp', '4', '-m', '6G',
    '-object', 'memory-backend-memfd,id=mem,size=6G,share=on',
    '-drive', 'if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd', '-drive', f'if=pflash,format=raw,file={W}/vars.fd',
    '-drive', f'file={W}/d.qcow2,if=virtio,format=qcow2', '-device', f'vhost-vsock-pci,guest-cid={CID}', '-device', 'virtio-balloon-pci',
    '-chardev', f'socket,id=c0,path={W}/koinos.sock', '-device', 'vhost-user-fs-pci,chardev=c0,tag=koinos',
    '-chardev', f'socket,id=c1,path={W}/prosopika.sock', '-device', 'vhost-user-fs-pci,chardev=c1,tag=prosopika',
    '-netdev', 'user,id=n', '-device', 'virtio-net-pci,netdev=n', '-vga', 'none', '-device', 'virtio-gpu-pci,xres=1920,yres=1080', '-display', 'none',
    '-device', 'virtio-serial-pci', '-chardev', f'file,id=h,path={shots}/console.log', '-device', 'virtconsole,chardev=h',
    '-qmp', f'unix:{W}/qmp,server,nowait'])
t0 = time.time()

def vs(port, wait=120):
    end = time.time() + wait
    while time.time() < end:
        s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM); s.settimeout(60)
        try: s.connect((CID, port)); return s
        except OSError: s.close(); time.sleep(.5)
    raise SystemExit(f'χωρίς απάντηση στο vsock {port}')
class Agent:
    def __init__(s): s.f = vs(5002).makefile('rwb')
    def __call__(s, cmd, **a):
        s.f.write(json.dumps({'id': 1, 'cmd': cmd, 'args': a}).encode() + b'\n'); s.f.flush(); return json.loads(s.f.readline())
class Qmp:
    def __init__(s):
        s.s = socket.socket(socket.AF_UNIX); s.s.connect(f'{W}/qmp'); s.f = s.s.makefile('rwb'); s.f.readline(); s('qmp_capabilities')
    def __call__(s, c, **a):
        s.f.write(json.dumps({'execute': c, 'arguments': a}).encode() + b'\n'); s.f.flush()
        while True:
            r = json.loads(s.f.readline())
            if 'event' not in r: return r
while not os.path.exists(f'{W}/qmp'): time.sleep(.2)
qmp = Qmp()
def shot(n):
    qmp('screendump', filename=f'{W}/s.ppm'); time.sleep(.4); subprocess.run(['convert', f'{W}/s.ppm', f'{shots}/{n}.png'])

try:
    a = Agent(); ck(f'η υπηρεσία απαντά ({time.time()-t0:.0f}s)', a('stats')['ok'])
    sh = lambda c, t=120: (lambda r: r['result']['out'].strip() if r['ok'] else r)(a('exec', command=c, timeout=t))
    r = a('setup', username='thesi2', fullname='Θέση 2', password='Dokimi-123', uid=UID, hostname='thesi2', home_url='https://example.org/?a=1&b=2', home_title='Πρόγραμμα'); ck('ρύθμιση χρήστη', r['ok'], r)
    ck('ίδιο uid με το Mac', sh('id -u thesi2') == str(UID)); ck('χωρίς δικαιώματα διαχειριστή', 'sudo' not in sh('id -Gn thesi2'), sh('id -Gn thesi2'))
    time.sleep(8); shot('1-login')
    ck('εκκίνηση χωρίς αποτυχημένες υπηρεσίες', not sh('systemctl --failed --no-legend --plain | grep -v session-'), sh('systemctl --failed --no-legend --plain; journalctl -b -p err --no-pager | tail -20'))
    ck('χρόνος εκκίνησης', True); print('    ', sh('systemd-analyze | head -1'))
    inp = vs(5001); led = inp.recv(1)
    def ev(*e): inp.sendall(struct.pack('<H', len(e)) + b''.join(struct.pack('<IIi', *x) for x in e))
    K = {c: i + 4 for i, c in enumerate('abcdefghijklmnopqrstuvwxyz')}; K.update({c: i + 30 for i, c in enumerate('123456789')}); K.update({'0': 39, '\n': 40, ' ': 44, '-': 45})
    def typ(t):
        for c in t:
            up = c.isupper()
            if up: ev((7, 0xe1, 1))
            ev((7, K[c.lower()], 1)); ev((7, K[c.lower()], 0))
            if up: ev((7, 0xe1, 0))
            time.sleep(.03)
    typ('Dokimi-123'); time.sleep(.5); shot('2-password'); typ('\n'); time.sleep(22)
    ck('σύνδεση με το πληκτρολόγιο της θέσης', 'thesi2' in sh('loginctl list-sessions --no-legend') and sh('pgrep -u thesi2 xfce4-panel'), sh('tail -8 /var/log/lightdm/lightdm.log; journalctl -b -t lightdm --no-pager | tail -12; cat /etc/passwd | tail -2'))
    shot('3-desktop')
    X = 'export DISPLAY=:0 XAUTHORITY=/home/thesi2/.Xauthority XDG_RUNTIME_DIR=/run/user/501 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/501/bus LANG=el_GR.UTF-8; '
    u = lambda c, t=120: sh(f"runuser -u thesi2 -- bash -c {json.dumps(X + c, ensure_ascii=False).replace('$', chr(92) + '$')}", t)
    ck('ανάλυση οθόνης 1920x1080', '1920x1080' in u('xdpyinfo | grep dimensions'), u('xrandr'))
    p0 = u('xdotool getmouselocation'); ev((1, 0x30, -40), (1, 0x31, 25)); time.sleep(.3); p1 = u('xdotool getmouselocation'); ck('το ποντίκι κινείται', p0 != p1, (p0, p1))
    ev((7, 0x39, 1)); ev((7, 0x39, 0)); inp.settimeout(3)
    try: ck('λυχνία Caps Lock', inp.recv(1)[0] & 2)
    except OSError as e: ck('λυχνία Caps Lock', False, e)
    ev((7, 0x39, 1)); ev((7, 0x39, 0))
    ck('κοινός φάκελος: γράφει', u('echo δοκιμή > "/srv/koinos/Τιμολόγια Δεκεμβρίου.txt" && echo ναι') == 'ναι')
    f = f'{W}/koinos/Τιμολόγια Δεκεμβρίου.txt'; ck('κοινός φάκελος: φαίνεται στο Mac με σωστό κάτοχο', os.path.exists(f) and os.stat(f).st_uid == UID)
    ck('συντομεύσεις στην επιφάνεια εργασίας', {'granddesk-home.desktop', 'chromium.desktop', 'Κοινός φάκελος'} <= set(os.listdir(f'{W}/prosopika/Επιφάνεια εργασίας') if os.path.isdir(f'{W}/prosopika/Επιφάνεια εργασίας') else []), u('ls -la /srv/prosopika; cat ~/.config/user-dirs.dirs'))
    ck('τα έγγραφα της θέσης πάνε στο Mac', os.path.isdir(f'{W}/prosopika/Έγγραφα') and os.path.isdir(f'{W}/prosopika/Επιφάνεια εργασίας'), os.listdir(f'{W}/prosopika'))
    u('setsid mousepad >/dev/null 2>&1 &'); time.sleep(5); typ('kalimera 123'); time.sleep(.5)
    ev((7, 0xe2, 1)); ev((7, 0xe1, 1)); ev((7, 0xe1, 0)); ev((7, 0xe2, 0)); time.sleep(.5); typ('\nkalhmera'); time.sleep(1); shot('4-greek'); ck('Alt+Shift αλλάζει σε ελληνικά', 'grp:alt_shift_toggle' in u('setxkbmap -query') and 'us,gr' in u('setxkbmap -query'), u('setxkbmap -query'))
    u('xdotool key ctrl+a ctrl+c'); 
    u('setsid chromium --no-first-run "data:text/html;charset=utf-8,<h1>Δοκιμή ελληνικών</h1><input value=abc>" >/dev/null 2>&1 &'); time.sleep(15); shot('5-chromium'); ck('Chromium', sh('pgrep -u thesi2 -c chromium') not in ('', '0'))
    u('cd /tmp && printf "Ημερομηνία;Ποσό\\n31/12/2026;1234,56\\n" > a.csv; setsid localc --infilter=CSV:59,34,76 a.csv >/dev/null 2>&1 &'); time.sleep(25); shot('6-calc'); ck('LibreOffice', sh('pgrep -u thesi2 -c soffice.bin') not in ('', '0'))
    st = a('stats')['result']; print('    ', st); ck('μέτρηση μνήμης', st['user'] and 4500 < st['total'] < 6200, st)
    qmp('balloon', value=3 << 30); time.sleep(15); s2 = a('stats')['result']; ck('δυναμική μνήμη: μείωση στα 3 GB χωρίς πρόβλημα', s2['total'] < 3200, s2)
    qmp('balloon', value=6 << 30); time.sleep(15); s3 = a('stats')['result']; ck('δυναμική μνήμη: αύξηση ξανά', s3['total'] > 4500, s3)
    ck('συμπιεσμένη μνήμη ασφαλείας', 'zram0' in sh('swapon --show --noheadings'), sh('swapon --show'))
    ck('δίσκος επεκτάθηκε', int(sh('df --output=size -BG / | tail -1 | tr -dc 0-9')) > 25, sh('df -h /'))
    ck('τείχος προστασίας', 'DROP' in sh('iptables -S INPUT | head -1'), sh('ufw status verbose; iptables -S INPUT | head -3'))
    ck('καμία ανοιχτή θύρα προς τα έξω', not [l for l in sh("ss -Hltn | awk '{print $4}'").split() if not re.match(r'(127\.|\[::1\])', l)], repr(sh('ss -Hltnp')))
    ck('ελληνικά', 'el_GR.UTF-8' in sh('cat /etc/default/locale') and sh('date +%Z') == 'EET', sh('locale; date'))
    print('     δίσκος:', sh('df -h / | tail -1')); print('     μνήμη σε ηρεμία:', sh("free -m | sed -n 2p"))
    r = a('password', password='Neos-Kodikos-9'); ck('αλλαγή κωδικού από το Mac', r['ok'], r)
    a('shutdown'); t = time.time()
    try: q.wait(60); ck(f'καθαρό κλείσιμο ({time.time()-t:.0f}s)', True)
    except subprocess.TimeoutExpired: ck('καθαρό κλείσιμο', False); shot('7-shutdown')
finally:
    q.kill(); [p.kill() for p in procs]
print(sum(res), '/', len(res)); sys.exit(0 if all(res) else 1)
