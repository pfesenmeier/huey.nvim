"""Drive a program in a pty from a step list and save an asciicast v2 file.

usage: record.py STEPS.py OUT.cast  (STEPS.py defines COLS, ROWS, CMD, STEPS)
Steps: ('sleep', s) | ('keys', str) typed at once | ('type', str) char by char
"""
import json, os, pty, select, struct, sys, time, fcntl, termios

ns = {}
exec(open(sys.argv[1]).read(), ns)
cols, rows, cmd, steps = ns['COLS'], ns['ROWS'], ns['CMD'], ns['STEPS']
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
t0 = time.time()
events = []

REPLIES = [  # answer the queries a real terminal would, so nvim does not wait
    (b'\x1b[5n', b'\x1b[0n'),
    (b'\x1b[c', b'\x1b[?62;22c'),
    (b'\x1b]11;?\x07', b'\x1b]11;rgb:1414/1616/1b1b\x07'),
]

def answer(data):
    for q, a in REPLIES:
        if q in data:
            os.write(fd, a)

def pump(dur):
    end = time.time() + dur
    while True:
        left = end - time.time()
        if left <= 0:
            return
        r, _, _ = select.select([fd], [], [], left)
        if r:
            try:
                data = os.read(fd, 65536)
            except OSError:
                return
            events.append([round(time.time() - t0, 4), 'o', data.decode('utf-8', 'replace')])
            answer(data)

for kind, arg in steps:
    if kind == 'sleep':
        pump(arg)
    elif kind == 'keys':
        os.write(fd, arg.encode()); pump(0.05)
    elif kind in ('type', 'typef'):
        for ch in arg:
            os.write(fd, ch.encode()); pump(0.09 if kind == 'type' else 0.035)
with open(sys.argv[2], 'w') as f:
    f.write(json.dumps({'version': 2, 'width': cols, 'height': rows}) + '\n')
    for e in events:
        f.write(json.dumps(e) + '\n')
os.kill(pid, 9)
