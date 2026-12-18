"""Program builder for ISA v0: words from isa.py plus labels.

    p = Prog()
    p.emit(isa.tnow())
    p.label("loop")
    p.emit(isa.li(1, 0x1234))
    p.djnz(3, "loop")
    words = p.words()

Branches and JMP take a label. words() resolves every label and raises
ValueError for an unknown or duplicate label, a branch out of range, or a
program larger than the 512-word memory.
"""

from . import isa

MEM_WORDS = 512


class Prog:
    def __init__(self):
        self._items = []      # int, or (fn, label): fn(offset_or_addr) -> word
        self._labels = {}

    def __len__(self):
        return len(self._items)

    def label(self, name):
        if name in self._labels:
            raise ValueError(f"duplicate label {name!r}")
        self._labels[name] = len(self._items)

    def emit(self, *words):
        """Add words. Each argument is a word or a list of words (li)."""
        for w in words:
            if isinstance(w, list):
                self._items.extend(w)
            else:
                self._items.append(w)

    def _rel(self, fn, name):
        self._items.append(("rel", fn, name))

    def bz(self, x, name):
        self._rel(lambda off: isa.bz(x, off), name)

    def bnz(self, x, name):
        self._rel(lambda off: isa.bnz(x, off), name)

    def bf(self, c, name):
        self._rel(lambda off: isa.bf(c, off), name)

    def djnz(self, x, name):
        self._rel(lambda off: isa.djnz(x, off), name)

    def jmp(self, name):
        self._items.append(("abs", isa.jmp, name))

    def words(self):
        if len(self._items) > MEM_WORDS:
            raise ValueError(f"program has {len(self._items)} words, memory has {MEM_WORDS}")
        out = []
        for pc, it in enumerate(self._items):
            if isinstance(it, int):
                out.append(it)
                continue
            kind, fn, name = it
            if name not in self._labels:
                raise ValueError(f"unknown label {name!r}")
            dest = self._labels[name]
            out.append(fn(dest - (pc + 1)) if kind == "rel" else fn(dest))
        return out
