#!/usr/bin/env python3
"""Lists the UVC extension-unit (XU) calls in a disassembly of CZUR Scanner's CZCommand class.

Re-run after a CZUR Scanner update to see whether the command set changed.

    B="/Applications/CZUR Scanner.app/Contents/MacOS/CZUR Scanner"
    $(xcrun -f llvm-objdump) --macho -d "$B" > /tmp/czur.s
    # CZCommand's methods live in one block; find its range with `otool -ov "$B"` (class CZCommand, imp addresses)
    awk '/^100090d48:/{p=1} /^100094400:/{p=0} p' /tmp/czur.s > cmd_range.s
    python3 -I scripts/czur-xu-decode.py cmd_range.s

The three targets below are objc_msgSend selector stubs of CZUR Scanner 5.5.1 (arm64):
  0x10020bde8 setData:withLength:forSelector:at:        (x2 data, w3 length, w4 XU selector, w5 unit)
  0x10020be28 setDataWithoutWait:withLength:forSelector:at:
  0x100200848 getData:for:withLength:fromSelector:at:   (w3 request 0x81 = GET_CUR, w4 length, w5 selector, w6 unit)
They change with every CZUR build: find them again by the selector names in `otool -ov`.
The function name printed is the last "-[CZCommand ...]" log string seen, which is logged AFTER the call,
so a call is often labelled with the previous method's name. Read the address, not the label.
Stack bytes are what the method stored on its stack frame before the call (the 5-byte frames 7a .. a7).
"""
import re
import sys

lines = open(sys.argv[1], encoding='latin-1').read().splitlines()
F = {'10020bde8': 'SET', '10020be28': 'SET_nowait', '100200848': 'GET'}
regs = {}
stack = {}
func = '?'
for ln in lines:
    m = re.match(r'^([0-9a-f]+):\s+(?:[0-9a-f]{2}\s){4}\s*(\S+)\s*(.*)$', ln)
    if not m:
        continue
    addr, op, args = m.groups()
    if 'literal pool for: "-[' in args:
        func = args.split('"')[1]
    if op == 'sub' and args.startswith('sp, sp'):
        stack = {}
        regs = {}
    mm = re.match(r'w(\d+), #(-?0x[0-9a-f]+|-?\d+)(?:, lsl #(\d+))?', args)
    if op == 'mov' and mm:
        regs[mm.group(1)] = int(mm.group(2), 0) & 0xffffffff
    if op == 'movk' and mm:
        r = mm.group(1)
        sh = int(mm.group(3) or 0)
        regs[r] = (regs.get(r, 0) & ~(0xffff << sh)) | (int(mm.group(2), 0) << sh)
    ms = re.match(r'(w|x)(\d+|zr), \[sp, #(0x[0-9a-f]+)\]', args)
    if op in ('str', 'strb', 'strh') and ms:
        v = 0 if ms.group(2) == 'zr' else regs.get(ms.group(2))
        n = {'strb': 1, 'strh': 2, 'str': 4}[op]
        off = int(ms.group(3), 16)
        if v is not None:
            for i in range(n):
                stack[off + i] = (v >> (8 * i)) & 0xff
    if op == 'bl':
        t = args.split()[0][2:]
        if t in F:
            kind = F[t]
            if kind == 'GET':
                s = f"GET req=0x{regs.get('3', 0):x} len={regs.get('4')} sel=0x{regs.get('5', 0):x} unit={regs.get('6')}"
            else:
                s = (f"{kind} len={regs.get('3', 0)} sel=0x{regs.get('4', 0):x} unit={regs.get('5')} stackbytes="
                     + ' '.join(f'{o:x}:{b:02x}' for o, b in sorted(stack.items())))
            print(addr, func, s)
