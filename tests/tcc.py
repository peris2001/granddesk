# tests/tcc.py
# Μόνο για το μηχάνημα δοκιμών του GitHub: δίνει την άδεια «Παρακολούθηση εισόδου», που στο γραφείο τη δίνει ο χρήστης.
import sqlite3
db = sqlite3.connect('/Library/Application Support/com.apple.TCC/TCC.db')
cols = [r[1] for r in db.execute('pragma table_info(access)')]
v = dict(service='kTCCServiceListenEvent', client='gr.grandsystems.granddesk', client_type=0, auth_value=2, auth_reason=4, auth_version=1, indirect_object_identifier='UNUSED', flags=0)
v = {k: x for k, x in v.items() if k in cols}
db.execute(f"insert or replace into access ({','.join(v)}) values ({','.join('?' * len(v))})", list(v.values())); db.commit()
print('άδεια δόθηκε', db.execute("select client,auth_value from access where service='kTCCServiceListenEvent'").fetchall())
