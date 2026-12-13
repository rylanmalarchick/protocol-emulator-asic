"""ISA v0 encoder. One function per instruction, from the table in docs/isa.md.

Each function returns one 16-bit word. Registers are 0..7, pins are the
4-bit pin index, period registers are 0..3. Branch offsets are relative:
target = pc + 1 + off.
"""

# Pin indices (docs/isa.md, "Pins").
OUT = [0, 1, 2, 3, 4, 5]
IN = [0, 1, 2, 3]
IO = [8, 9, 10, 11, 12, 13, 14, 15]

# PIN actions.
LOW, HIGH, RELEASE, TOGGLE = 0, 1, 2, 3

# Edge modes for ARM and ABRT.
RISE, FALL, ANY = 0, 1, 2

# ALU functions.
ADD, SUB, AND, OR, XOR, SHL, SHR, MOV = range(8)

# BF conditions.
C_E, C_NE, C_A, C_NA, C_LATE, C_OVF, C_FE, C_NFE = range(8)


def _chk(v, bits, name):
    if not 0 <= v < (1 << bits):
        raise ValueError(f"{name}={v} does not fit {bits} bits")
    return v


def _off8(off):
    if not -128 <= off <= 127:
        raise ValueError(f"branch offset {off} out of range")
    return off & 0xFF


def _sys(sub, x=0, y=0):
    return (_chk(sub, 4, "sub") << 8) | (_chk(x, 3, "x") << 4) | (_chk(y, 3, "y") << 1)


def nop():
    return _sys(0b0000)


def halt():
    return _sys(0b0001)


def tnow():
    return _sys(0b0010)


def tcap():
    return _sys(0b0011)


def clrf():
    return _sys(0b0100)


def abrt(x):
    return _sys(0b0101, x)


def arm(x):
    return _sys(0b0110, x)


def waitt():
    return _sys(0b0111)


def ldp(q, x, y):
    return _sys(0b1000 | _chk(q, 2, "q"), x, y)


def dlyp(q):
    return _sys(0b1100 | _chk(q, 2, "q"))


def dly(imm):
    return 0x1000 | _chk(imm, 12, "imm12")


def dlyr(x):
    return 0x2000 | (_chk(x, 3, "x") << 9)


def _timed(opc, at, mid, d, q, p):
    if not d and q:
        raise ValueError("qq must be 0 when d = 0")
    return ((opc << 12) | (int(bool(at)) << 11) | mid
            | (int(bool(d)) << 6) | (_chk(q, 2, "q") << 4) | _chk(p, 4, "pin"))


def pin(p, action, at=False, d=False, q=0):
    return _timed(0x3, at, _chk(action, 2, "action") << 9, d, q, p)


def put(x, p, at=False, msb=False, d=False, q=0):
    return _timed(0x4, at, (_chk(x, 3, "x") << 8) | (int(bool(msb)) << 7), d, q, p)


def get(x, p, at=False, msb=False, d=False, q=0):
    return _timed(0x5, at, (_chk(x, 3, "x") << 8) | (int(bool(msb)) << 7), d, q, p)


def waite(x, p, t=False):
    return 0x6000 | (int(bool(t)) << 11) | (_chk(x, 3, "x") << 8) | _chk(p, 4, "pin")


def ldi(x, imm8, high=False):
    return 0x7000 | (_chk(x, 3, "x") << 9) | (int(bool(high)) << 8) | _chk(imm8, 8, "imm8")


def alu(x, y, f):
    return 0x8000 | (_chk(x, 3, "x") << 9) | (_chk(y, 3, "y") << 6) | (_chk(f, 3, "f") << 3)


def addi(x, simm):
    if not -256 <= simm <= 255:
        raise ValueError(f"simm9 {simm} out of range")
    return 0x9000 | (_chk(x, 3, "x") << 9) | (simm & 0x1FF)


def bz(x, off):
    return 0xA000 | (_chk(x, 3, "x") << 8) | _off8(off)


def bnz(x, off):
    return 0xA800 | (_chk(x, 3, "x") << 8) | _off8(off)


def bf(c, off):
    return 0xB000 | (_chk(c, 3, "c") << 9) | _off8(off)


def djnz(x, off):
    return 0xC000 | (_chk(x, 3, "x") << 8) | _off8(off)


def jmp(a):
    return 0xD000 | _chk(a, 9, "addr")


def ldm(x, y, imm5=0):
    return 0xE000 | (_chk(x, 3, "x") << 8) | (_chk(y, 3, "y") << 5) | _chk(imm5, 5, "imm5")


def stm(x, y, imm5=0):
    return 0xE800 | (_chk(x, 3, "x") << 8) | (_chk(y, 3, "y") << 5) | _chk(imm5, 5, "imm5")


def pull(x):
    return 0xF000 | (_chk(x, 3, "x") << 8)


def push(x):
    return 0xF800 | (_chk(x, 3, "x") << 8)


def li(x, v):
    """Two LDI words that load the 16-bit value v into rX."""
    v &= 0xFFFF
    return [ldi(x, v >> 8, high=True), ldi(x, v & 0xFF)]


def cfg(p, edge, enable=True):
    """The rX value for ARM and ABRT: pin, edge, enable."""
    return (int(bool(enable)) << 6) | (_chk(edge, 2, "edge") << 4) | _chk(p, 4, "pin")
