"""Pin ownership check for one engine (docs/isa.md, "Engines").

A `PIN` or `PUT` on an output pin that the engine does not own halts with `ILL`
(rule 4). The assembler knows which pins a program names, so it can reject that
before the chip does.

`owners[k]` is the CONFIG owner mask of output pin `k` (compare index:
`OUT0`..`OUT5` are 0..5, `IO0`..`IO7` are 6..13), and `eng` is the engine index.
"""

from . import isa

# Opcodes of the instructions that name an output pin (docs/isa.md, "Instruction
# encoding"). GET and WAITE name input pins, so they need no owner.
OP_PIN, OP_PUT = 0x3, 0x4


def out_index(p):
    """Compare index of instruction pin index `p` (src/pe_core.v, f_oidx)."""
    return p - 2 if p in isa.IO else p


def out_pins(words):
    """Sorted compare indices of the output pins that PIN and PUT name.

    `words` must be the program, not program plus data: a data word whose top
    nibble is 3 or 4 looks like a timed action.
    """
    out = set()
    for w in words:
        if (w >> 12) & 0xF in (OP_PIN, OP_PUT):
            p = w & 0xF
            if p in isa.OUT or p in isa.IO:
                out.add(out_index(p))
    return sorted(out)


def unowned(words, owners, eng):
    """Compare indices the program names but engine `eng` does not own.

    A non-empty result means the program halts with `ILL` at that pin.
    """
    bad = []
    for k in out_pins(words):
        if k >= len(owners) or not (owners[k] >> eng) & 1:
            bad.append(k)
    return bad
