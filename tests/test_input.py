# tests/test_input.py  (έλεγχος μετάφρασης πλήκτρων: python3 tests/test_input.py /διαδρομή/gd-input)
import struct, subprocess, sys
def fr(*e): return struct.pack('<H', len(e)) + b''.join(struct.pack('<IIi', *x) for x in e)
data = (fr((7,0xe1,1),(7,4,1)) + fr((7,4,0),(7,0xe1,0)) + fr((1,0x30,-5),(1,0x31,7)) + fr((9,1,1)) + fr((1,0x38,-1))
        + fr((7,5,1),(7,5,1),(0x0c,0xe9,1)) + fr((0xffff,1,0)) + fr((7,0xffffffff,1),(7,1,1),(9,99,1)))
out = subprocess.run([sys.argv[1], '--dry'], input=data, capture_output=True).stdout.decode().split('--\n')
want = ['K 1 42 1\nK 1 30 1\nK 0 0 0\n', 'K 1 30 0\nK 1 42 0\nK 0 0 0\n', 'M 2 0 -5\nM 2 1 7\nM 0 0 0\n', 'M 1 272 1\nM 0 0 0\n',
        'M 2 11 -120\nM 2 8 -1\nM 0 0 0\n', 'K 1 48 1\nK 1 115 1\nK 0 0 0\n', 'K 1 48 0\nK 1 115 0\nM 1 272 0\nK 0 0 0\nM 0 0 0\n', '', '']
assert out == want, out
print('OK gd-input')
