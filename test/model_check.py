"""Compare the RTL with the Lean ISA model (lean/ProtoEmu/Isa/Model.lean).

A Recorder logs, for each clock cycle, NOW, the pin outputs, the input bus,
the FIFO strobes, and the engine state. When the engine halts, check() runs
the Lean model (lean/.lake/build/bin/protoemu-sim) on the same memory, the
same input bus, and the same FIFO traffic. Then it compares the pin levels
in every cycle, the cycle of the halt, and the final registers and flags.

Model time is NOW without the 16-bit wrap: the cycle in which address 0
issues has model time NOW mod 2^16, and each cycle after it adds 1.
"""

import json
import os
import subprocess

import cocotb
from cocotb.triggers import ReadOnly, RisingEdge

SIM = os.path.join(os.path.dirname(__file__), "..", "lean", ".lake", "build", "bin",
                   "protoemu-sim")

ST_EXEC, ST_HALT = 2, 4


def _sim(inp):
    r = subprocess.run([SIM], input=json.dumps(inp), capture_output=True, text=True,
                       timeout=600, check=True)
    return json.loads(r.stdout)


def _v(sig):
    return int(sig.value)


class Recorder:
    def __init__(self, dut):
        self.dut = dut
        # Bus levels and pin outputs stay at the top level. Engine 0 state
        # (src/project.v, block g_e0) lives in its own instance.
        self.top = dut.user_project
        self.eng = dut.user_project.g_e0.u_eng
        self.core = self.eng.core
        self.rows = []
        self.k0 = None
        self.kh = None
        self._task = None

    def start(self):
        self._task = cocotb.start_soon(self._rec())
        return self

    async def _rec(self):
        top, eng, core = self.top, self.eng, self.core
        for k in range(10_000_000):
            await RisingEdge(self.dut.clk)
            # The inputs at this edge are the bus levels of the cycle before.
            bus_prev = (_v(top.ui_in), _v(top.uio_in))
            if self.rows:
                self.rows[-1]["bus"] = bus_prev
            await ReadOnly()
            st = _v(core.st)
            row = {
                "now": _v(core.now), "st": st, "pc": _v(core.pc),
                "uo": _v(top.uo_out), "uio": _v(top.uio_out), "oe": _v(top.uio_oe),
                "fin_push": _v(eng.fin.do_push), "fout_push": _v(eng.fout.do_push),
                "fout_pop": _v(eng.fout.do_pop),
                "bus": None,
            }
            # din is X when no push happens, so read it only on a push.
            row["fin_din"] = _v(eng.fin.din) if row["fin_push"] else 0
            row["fout_din"] = _v(eng.fout.din) if row["fout_push"] else 0
            self.rows.append(row)
            idx = len(self.rows) - 1
            if self.k0 is None and st == ST_EXEC:
                self.k0 = idx
            if self.k0 is not None and st == ST_HALT:
                self.kh = idx
                self.final = self._final()
                return
        raise AssertionError("recorder: no halt")

    def _final(self):
        c = self.core
        return {
            "pc": _v(c.pc),
            "regs": [_v(c.rf[i]) for i in range(1, 8)],
            "T": _v(c.tc),
            "P": [_v(c.pr[q]) for q in range(4)],
            "cap": _v(c.cap),
            "ILL": _v(c.f_ill), "LATE": _v(c.f_late), "OVF": _v(c.f_ovf),
            "M": _v(c.f_m), "E": _v(c.f_e), "A": _v(c.f_a),
        }

    async def done(self):
        await self._task

    # -------------------------------------------------------------- model input

    def t(self, k):
        """Model time of recorder row k."""
        return self.rows[self.k0]["now"] + (k - self.k0)

    def model_input(self, mem, fin_before=()):
        rows = self.rows
        kh = self.kh
        # Input bus per capture unit: IN0..IN3 = ui[4..7], IO0..IO7 = uio[0..7].
        def unit_bit(bus, u):
            ui, uio = bus
            return (ui >> (4 + u)) & 1 if u < 4 else (uio >> (u - 4)) & 1
        known = [k for k in range(kh) if rows[k]["bus"] is not None]
        bus = []
        for u in range(12):
            init = unit_bit(rows[known[0]]["bus"], u)
            ch, last = [], init
            for k in known:
                lv = unit_bit(rows[k]["bus"], u)
                if lv != last:
                    ch.append([self.t(k), lv])
                    last = lv
            bus.append({"init": init, "ch": ch})
        # A word pushed in cycle k is in the FIFO from cycle k + 1 on.
        fin = [[0, w] for w in fin_before]
        fin += [[self.t(k) + 1, rows[k]["fin_din"]] for k in range(kh) if rows[k]["fin_push"]]
        pops = [self.t(k) for k in range(kh) if rows[k]["fout_pop"]]
        return {"mem": list(mem) + [0] * (512 - len(mem)), "now0": self.t(self.k0),
                "steps": 2_000_000, "bus": bus, "fin": fin, "pops": pops}

    # -------------------------------------------------------------- compare

    def check(self, mem, fin_before=()):
        """Run the model and compare. fin_before: words in the FIFO from the
        host before RUN."""
        assert self.kh is not None, "engine did not halt"
        inp = self.model_input(mem, fin_before)
        m = _sim(inp)
        try:
            self._compare(m)
        except AssertionError as e:
            raise AssertionError(f"{e}; {self._divergence(inp)}") from None
        return m

    def _divergence(self, inp):
        """The first instruction that issues in a different cycle or at a
        different pc in the RTL and in the model."""
        tr = _sim(dict(inp, trace=1))["trace"]
        for j, (pc, t, ft) in enumerate(tr):
            k = self.k0 + (t - self.t(self.k0))
            if k > self.kh or self.rows[k]["st"] != ST_EXEC or self.rows[k]["pc"] != pc:
                prev = tr[max(0, j - 3):j]
                got = self.rows[k] if k <= self.kh else None
                return (f"first divergence at model step {j}: model pc {pc} issues at {t} "
                        f"(floor T {ft}); RTL row {got and (got['st'], got['pc'])}; "
                        f"previous model steps {prev}; words {inp['mem'][max(0, pc - 3):pc + 2]}")
        return "no issue divergence"

    def _compare(self, m):
        f = self.final
        assert m["halted"] == 1 and m["stuck"] == 0, m
        # The model halts in cycle m.now. The RTL is in ST_HALT from the next cycle.
        assert m["now"] + 1 == self.t(self.kh), (m["now"], self.t(self.kh))
        assert m["pc"] == f["pc"], (m["pc"], f["pc"])
        assert m["regs"] == f["regs"], (m["regs"], f["regs"])
        assert m["T"] % (1 << 24) == f["T"], (m["T"], f["T"])
        assert [p % (1 << 24) for p in m["P"]] == f["P"], (m["P"], f["P"])
        assert m["cap"] == f["cap"], (m["cap"], f["cap"])
        for fl in ("LATE", "OVF", "M", "E", "A"):
            assert m[fl] == f[fl], (fl, m[fl], f[fl])
        assert m["ill"] == f["ILL"], (m["ill"], f["ILL"])
        pushed = [[self.t(k), self.rows[k]["fout_din"]]
                  for k in range(self.kh) if self.rows[k]["fout_push"]]
        assert m["pushed"] == pushed, (m["pushed"], pushed)
        self._check_pins(m["evs"])

    def _check_pins(self, evs):
        """Pin outputs in every cycle from the first issue to the halt."""
        state = [[0, 0] for _ in range(14)]     # [oe, lvl] per compare unit
        evs = sorted(evs, key=lambda e: e[0])   # stable: same-unit order kept
        j = 0
        for k in range(self.k0, self.kh + 1):
            t = self.t(k)
            while j < len(evs) and evs[j][0] <= t:
                _, o, oe, lv = evs[j]
                state[o] = [oe, lv]
                j += 1
            row = self.rows[k]
            for o in range(14):
                oe, lv = state[o]
                if o < 6:
                    got = (row["uo"] >> (2 + o)) & 1
                    assert got == lv, f"OUT{o} at model cycle {t}: rtl {got}, model {lv}"
                else:
                    b = o - 6
                    g_oe = (row["oe"] >> b) & 1
                    g_lv = (row["uio"] >> b) & 1
                    assert g_oe == oe, f"IO{b} oe at model cycle {t}: rtl {g_oe}, model {oe}"
                    if oe:
                        assert g_lv == lv, f"IO{b} at model cycle {t}: rtl {g_lv}, model {lv}"
        assert j == len(evs), f"model events after the halt: {evs[j:]}"
