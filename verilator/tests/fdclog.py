#!/usr/bin/env python3
"""Summarise FDC traffic from a sim --io-log: one line per command with its
parameter bytes, the number of data bytes moved, the result bytes."""
import sys, re
latch = 0; cur = None; out = []
def flush():
    global cur
    if cur: print(cur['f'], 'cmd', ' '.join(cur['c']), '| data', cur['n'], '| res', ' '.join(cur['r']), '| ctl', ' '.join(cur['l']))
    cur = None
for ln in open(sys.argv[1]):
    m = re.match(r'f(\d+) io ([RW]) ([0-9A-F]{2}) (?:<-|->) ([0-9A-F]{2})', ln)
    if not m: continue
    f, d, p, v = m.groups(); p = int(p, 16); v = int(v, 16)
    if d == 'W' and p == 0x90: latch = v; cur and cur['l'].append('%02X' % v); continue
    if p != 0x8D: continue
    if (latch & 1) and cur and cur.get('exec'):
        cur['n'] += 1; continue
    if d == 'W':
        if cur is None or cur.get('exec') or cur['r']: flush(); cur = {'f': f, 'c': [], 'n': 0, 'r': [], 'l': []}
        cur['c'].append('%02X' % v)
        if len(cur['c']) == 1 + {3:2,4:1,5:8,6:8,2:8,7:1,8:0,10:1,13:5,15:2}.get(cur['c'][0] and int(cur['c'][0],16) & 0x1F, 0): cur['exec'] = True
    else:
        if cur is None: cur = {'f': f, 'c': ['?'], 'n': 0, 'r': [], 'l': []}
        cur['exec'] = False; cur['r'].append('%02X' % v)
flush()
