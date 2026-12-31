#!/usr/bin/python3 -I
# guest/gd-agent.py
# Υπηρεσία διαχείρισης μέσα στο Linux. Το Mac συνδέεται στο vsock 5002 και στέλνει μία εντολή JSON ανά γραμμή.
# Μόνο ο κεντρικός υπολογιστής (CID 2) γίνεται δεκτός.
import json, os, pwd, re, socket, subprocess, sys, threading, time

PORT, HOST_CID = 5002, 2
ETC = '/etc/granddesk'


def run(*cmd, stdin=None, check=True, timeout=120):
    r = subprocess.run(cmd, input=stdin, capture_output=True, text=True, timeout=timeout)
    if check and r.returncode:
        raise RuntimeError(f'{cmd[0]}: {(r.stderr or r.stdout).strip()[:400]}')
    return r.stdout


def meminfo(text):
    v = {k: int(n) for k, n in re.findall(r'^(\w+(?:\(\w+\))?):\s+(\d+)', text, re.M)}
    return {'total': v['MemTotal'] // 1024, 'available': v['MemAvailable'] // 1024,
            'swap': (v.get('SwapTotal', 0) - v.get('SwapFree', 0)) // 1024}


def psi(text):
    m = re.search(r'some avg10=([\d.]+)', text)
    return float(m.group(1)) if m else 0.0


def balloon_mb():
    """Μνήμη που έχει γυρίσει στο Mac. Με το deflate-on-oom ο πυρήνας δεν την αφαιρεί από το MemTotal."""
    try:
        base = '/sys/bus/virtio/drivers/virtio_balloon'
        if not any(open(f'{base}/{d}/features').read()[2:3] == '1' for d in os.listdir(base) if d.startswith('virtio')):
            return 0
        v = dict(l.split() for l in open('/proc/vmstat') if l.startswith('balloon_'))
        return max(0, int(v['balloon_inflate']) - int(v['balloon_deflate'])) * 4 // 1024
    except (OSError, KeyError, ValueError):
        return 0


def used_mb(text):
    """Μνήμη που δεν μπορεί να ελευθερωθεί: προγράμματα και πυρήνας, χωρίς την κρυφή μνήμη αρχείων."""
    v = {k: int(n) for k, n in re.findall(r'^(\w+):\s+(\d+)', text, re.M)}
    kb = sum(v.get(k, 0) for k in ('AnonPages', 'Shmem', 'SUnreclaim', 'KernelStack', 'PageTables', 'Percpu', 'Mlocked'))
    try:
        kb += int(open('/sys/block/zram0/mm_stat').read().split()[2]) // 1024
    except (OSError, IndexError, ValueError):
        pass
    return kb // 1024 + 150


def cmd_stats(_):
    text = open('/proc/meminfo').read()
    s = meminfo(text)
    s['balloon'] = balloon_mb()
    s['total'] -= s['balloon']
    s['available'] = max(0, s['total'] - used_mb(text))
    try:
        s['psi'] = psi(open('/proc/pressure/memory').read())
    except OSError:
        s['psi'] = 0.0
    s['load'] = os.getloadavg()[0]
    s['user'] = bool([d for d in os.listdir('/run/user') if d.isdigit() and int(d) != LIGHTDM_UID]) if os.path.isdir('/run/user') else False
    return s


def seat_user():
    try:
        return json.load(open(f'{ETC}/seat.json')).get('username')
    except (OSError, ValueError):
        return None


def set_password(user, password):
    if not password or '\n' in password or ':' in user:
        raise ValueError('άκυρος κωδικός')
    run('chpasswd', stdin=f'{user}:{password}\n')


def set_full_name(user, full):
    full = re.sub(r'[:,\n]', ' ', full).strip()
    run('usermod', '-c', full, user)


def cmd_setup(a):
    """Δημιουργεί ή ενημερώνει τον χρήστη της θέσης. Το uid είναι ίδιο με του Mac, ώστε οι κοινοί φάκελοι να γράφονται."""
    user, uid = a['username'], int(a['uid'])
    if not re.fullmatch(r'[a-z][a-z0-9_-]{0,30}', user) or uid < 500:
        raise ValueError('άκυρο όνομα χρήστη')
    host = re.sub(r'[^a-z0-9-]', '', a.get('hostname', 'granddesk')) or 'granddesk'
    open('/etc/hostname', 'w').write(host + '\n')
    run('hostname', host)
    hosts = [l for l in open('/etc/hosts').read().splitlines() if not l.startswith('127.0.1.1')]
    open('/etc/hosts', 'w').write('\n'.join(hosts + [f'127.0.1.1 {host}']) + '\n')
    try:
        cur = pwd.getpwnam(user)
        if cur.pw_uid != uid:
            raise RuntimeError('ο χρήστης υπάρχει με άλλο uid')
    except KeyError:
        old = seat_user()
        if old and old != user:
            run('usermod', '-l', user, '-d', f'/home/{user}', '-m', old)
        else:
            run('useradd', '-m', '-u', str(uid), '-U', '-s', '/bin/bash', user)
        for g in ('audio', 'video', 'plugdev', 'netdev', 'scanner', 'lpadmin'):
            run('usermod', '-aG', g, user, check=False)
    set_full_name(user, a.get('fullname') or user)
    # Με uid κάτω από 1000 η οθόνη σύνδεσης θα έκρυβε τον χρήστη.
    d = '/var/lib/AccountsService/users'
    os.makedirs(d, exist_ok=True)
    for n in os.listdir(d):
        if n != user:
            os.unlink(f'{d}/{n}')
    open(f'{d}/{user}', 'w').write('[User]\nSession=xfce\nXSession=xfce\nLanguage=el_GR.UTF-8\nSystemAccount=false\n')
    run('systemctl', 'restart', 'accounts-daemon', check=False)
    if a.get('password'):
        set_password(user, a['password'])
    os.makedirs(ETC, exist_ok=True)
    url = a.get('home_url') or 'https://www.google.gr'
    if not re.fullmatch(r'https?://[^\s"\'<>]+', url):
        raise ValueError('άκυρη αρχική σελίδα')
    json.dump({'username': user, 'home_url': url, 'home_title': (a.get('home_title') or 'Αρχική σελίδα')[:40]},
              open(f'{ETC}/seat.json', 'w'), ensure_ascii=False)
    write_browser_policy(url)
    write_home_launcher(url, (a.get('home_title') or 'Αρχική σελίδα')[:40])
    if not cmd_stats(None)['user']:
        run('systemctl', 'restart', 'lightdm', check=False)
    return {'username': user}


def write_browser_policy(url):
    pol = {'HomepageLocation': url, 'HomepageIsNewTabPage': False, 'ShowHomeButton': True, 'RestoreOnStartup': 4,
           'RestoreOnStartupURLs': [url], 'DefaultBrowserSettingEnabled': False, 'MetricsReportingEnabled': False,
           'BackgroundModeEnabled': False, 'PromotionalTabsEnabled': False}
    d = '/etc/chromium/policies/managed'
    os.makedirs(d, exist_ok=True)
    json.dump(pol, open(f'{d}/granddesk.json', 'w'), indent=1)
    d = '/etc/firefox/policies'
    os.makedirs(d, exist_ok=True)
    json.dump({'policies': {'Homepage': {'URL': url, 'StartPage': 'homepage'}, 'DontCheckDefaultBrowser': True,
                            'DisableTelemetry': True, 'OverrideFirstRunPage': ''}}, open(f'{d}/policies.json', 'w'), indent=1)


def write_home_launcher(url, title):
    title = title.replace('\n', ' ')
    open('/usr/share/applications/granddesk-home.desktop', 'w').write(
        '[Desktop Entry]\nType=Application\nVersion=1.0\n'
        f'Name={title}\nExec=chromium --app={url.replace("%", "%%")}\nIcon=applications-office\n'
        'Categories=Office;\nStartupNotify=true\n')


def cmd_password(a):
    user = seat_user()
    if not user:
        raise RuntimeError('η θέση δεν έχει ρυθμιστεί')
    set_password(user, a['password'])
    return {}


def cmd_printers(a):
    """Συγχρονίζει τους εκτυπωτές του Mac. Η εκτύπωση περνά από το ιδιωτικό κανάλι (127.0.0.1:6310), όχι από το δίκτυο."""
    want = {}
    for p in a.get('printers', []):
        if re.fullmatch(r'[^\s/#?]{1,120}', p['queue']):
            want['Mac_' + re.sub(r'[^A-Za-z0-9_-]', '_', p['queue'])] = p
    have = set(re.findall(r'^(Mac_\S+)', run('lpstat', '-e', check=False), re.M))
    errors = {}
    for name in have - set(want):
        run('lpadmin', '-x', name, check=False)
    from urllib.parse import quote
    for name, p in want.items():
        if name in have:
            continue
        try:
            run('lpadmin', '-p', name, '-E', '-v', f'ipp://127.0.0.1:6310/printers/{quote(p["queue"])}',
                '-m', 'everywhere', '-D', p.get('title') or p['queue'], '-o', 'printer-error-policy=retry-job')
        except Exception as e:
            errors[p['queue']] = str(e)
    d = a.get('default')
    if d:
        run('lpadmin', '-d', 'Mac_' + re.sub(r'[^A-Za-z0-9_-]', '_', d), check=False)
    return {'printers': sorted(set(want) - {'Mac_' + re.sub(r'[^A-Za-z0-9_-]', '_', q) for q in errors}), 'errors': errors}


def cmd_shutdown(_):
    subprocess.Popen(['sh', '-c', 'sleep 0.3; systemctl poweroff'])
    return {}


def cmd_reboot(_):
    subprocess.Popen(['sh', '-c', 'sleep 0.3; systemctl reboot'])
    return {}


SCRUB = """
import mmap, sys
open('/proc/self/oom_score_adj', 'w').write('1000')
n = int(sys.argv[1]); m = mmap.mmap(-1, n << 20); z = bytes(2 << 20)
for i in range(0, n << 20, len(z)): m[i:i + len(z)] = z
"""


def cmd_scrub(a):
    """Μηδενίζει μνήμη που πρόκειται να επιστραφεί. Οι μηδενικές σελίδες συμπιέζονται από το macOS σχεδόν στο τίποτα."""
    v = meminfo(open('/proc/meminfo').read())
    mb = min(int(a['mb']), v['available'] - 400) // 2 * 2
    if mb >= 64:
        run('/usr/bin/python3', '-I', '-c', SCRUB, str(mb), check=False, timeout=60)
    return {'mb': max(0, mb)}


def cmd_exec(a):
    r = subprocess.run(['bash', '-c', a['command']], capture_output=True, text=True, timeout=float(a.get('timeout', 600)))
    return {'code': r.returncode, 'out': r.stdout[-200000:], 'err': r.stderr[-50000:]}


COMMANDS = {n[4:]: f for n, f in list(globals().items()) if n.startswith('cmd_')}
LIGHTDM_UID = -1


def handle(line):
    try:
        q = json.loads(line)
        return {'id': q.get('id'), 'ok': True, 'result': COMMANDS[q['cmd']](q.get('args') or {})}
    except Exception as e:
        return {'id': q.get('id') if isinstance(locals().get('q'), dict) else None, 'ok': False, 'error': f'{type(e).__name__}: {e}'}


def client(c):
    with c, c.makefile('rwb') as f:
        for line in f:
            f.write(json.dumps(handle(line), ensure_ascii=False).encode() + b'\n')
            f.flush()


def main():
    global LIGHTDM_UID
    try:
        LIGHTDM_UID = pwd.getpwnam('lightdm').pw_uid
    except KeyError:
        pass
    s = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
    s.bind((socket.VMADDR_CID_ANY, PORT))
    s.listen(8)
    print('gd-agent: έτοιμο', file=sys.stderr, flush=True)
    while True:
        c, (cid, _) = s.accept()
        if cid != HOST_CID:
            c.close()
            continue
        threading.Thread(target=client, args=(c,), daemon=True).start()


if __name__ == '__main__':
    main()
