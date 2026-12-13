"""Timing tests: compare units, capture units, WAITE, GET, WAITT, HALT
(docs/isa.md, "Cycles and pin levels", "Compare units", "Capture units",
"WAITE", "Cycle counts").

Every program starts with TNOW at cycle c and the marker PIN OUT0 HIGH at
c + 1, which fires at e = c + 2. Expected cycles are written relative to e.
The test drives input pins at cycles relative to e: a value set at the start
of cycle k is the bus level at cycle k.
"""

import random

import cocotb
from cocotb.triggers import ClockCycles, ReadOnly, RisingEdge

from pe import Chip, Trace, isa
from protoemu.isa import ANY, FALL, HIGH, LOW, RELEASE, RISE, TOGGLE
from test_isa import BASE, EPILOGUE, run_prog

HEAD = [isa.tnow(), isa.pin(0, HIGH)]   # TNOW at c, marker fires at e = c + 2


async def drive_from_marker(dut, sched, n):
    """Wait for OUT0 to go high (cycle e). Then for j in 0..n-1, set the
    input pins at the start of cycle e + j from sched(j) -> (in_pins, io_ext)
    or None for no change."""
    for _ in range(100000):
        await RisingEdge(dut.clk)
        await ReadOnly()
        if (int(dut.uo_out.value) >> 2) & 1:
            break
    else:
        raise AssertionError("marker OUT0 never rose")
    # now in cycle e (read-only). j = 0 is cycle e itself, already running,
    # so schedules start at j = 1.
    for j in range(1, n):
        await RisingEdge(dut.clk)
        v = sched(j)
        if v is not None:
            dut.in_pins.value, dut.io_ext.value = v


async def run_traced(chip, body, sched=None, n=0, regs=False):
    """Run body with a trace and an optional input schedule. Returns
    (trace, status, e, r1..r7 or None)."""
    dut = chip.dut
    tr = Trace(dut).start()
    if sched is not None:
        cocotb.start_soon(drive_from_marker(dut, sched, n))
    st = await run_prog(chip, body + (EPILOGUE if regs else [isa.halt()]))
    tr.stop()
    assert st["ILL"] == 0, f"ILL at pc {st['PC']}"
    rises = [k for k, v in tr.edges(0) if v == 1]
    assert len(rises) >= 1, "marker did not fire"
    r = await chip.read_mem(25, 7) if regs else None
    return tr, st, rises[0], r


def rel(edges, e):
    return [(k - e, v) for k, v in edges]


# ------------------------------------------------------------------ compare units

@cocotb.test()
async def test_pin_timed(dut):
    """A timed PIN fires at floor(T). LATE stays 0."""
    chip = Chip(dut)
    await chip.start()
    tr, st, e, _ = await run_traced(chip, HEAD + [isa.dly(40), isa.pin(1, HIGH, at=True)])
    assert rel(tr.edges(1), e) == [(38, 1)]
    assert st["LATE"] == 0


@cocotb.test()
async def test_pin_late_boundary(dut):
    """floor(T) = c + L fires at c + L, not late. floor(T) = c + L - 1 fires
    at c + L and sets LATE."""
    chip = Chip(dut)
    await chip.start()
    got = []
    for d in (4, 3):
        tr, st, e, _ = await run_traced(chip, HEAD + [isa.dly(d), isa.pin(1, HIGH, at=True)])
        got.append((rel(tr.edges(1), e), st["LATE"]))
    # Run 2 starts with OUT1 high from run 1. RUN rising sets it low: the
    # start cycle is e - 5 (JMP BASE takes 2 cycles, then TNOW, marker).
    assert got == [([(2, 1)], 0), ([(-5, 0), (2, 1)], 1)]


@cocotb.test()
async def test_compare_stall(dut):
    """An action on a pin with a pending action stalls until the fire cycle,
    then loads. Two changes on one pin are 1 cycle apart."""
    chip = Chip(dut)
    await chip.start()
    body = HEAD + [isa.dly(100), isa.pin(1, HIGH, at=True), isa.pin(1, LOW), isa.pin(2, HIGH)]
    tr, _, e, _ = await run_traced(chip, body)
    assert rel(tr.edges(1), e) == [(98, 1), (99, 0)]
    assert rel(tr.edges(2), e) == [(100, 1)]


@cocotb.test()
async def test_same_fire_cycle(dut):
    """Compare units with the same fire cycle change in the same cycle."""
    chip = Chip(dut)
    await chip.start()
    body = HEAD + [isa.dly(20)] + [isa.pin(p, HIGH, at=True) for p in (1, 2, 3, 8, 15)]
    tr, _, e, _ = await run_traced(chip, body)
    assert [rel(tr.edges(p), e) for p in (1, 2, 3, 8, 15)] == [[(18, 1)]] * 5


@cocotb.test()
async def test_toggle_release(dut):
    """TOGGLE drives the inverse of the last driven level. RELEASE on an IO
    pin disables uio_oe. TOGGLE after RELEASE drives the inverse of the last
    driven level."""
    chip = Chip(dut)
    await chip.start()
    body = HEAD + [isa.pin(2, TOGGLE), isa.pin(2, TOGGLE), isa.pin(8, HIGH),
                   isa.pin(8, RELEASE), isa.pin(8, TOGGLE)]
    tr, _, e, _ = await run_traced(chip, body)
    assert rel(tr.edges(2), e) == [(1, 1), (2, 0)]
    assert rel(tr.edges(8), e) == [(3, 1), (4, "z"), (5, 0)]


@cocotb.test()
async def test_put(dut):
    """Timed PUT with d: one bit per period. LSB first and MSB first. The
    register shifts."""
    chip = Chip(dut)
    await chip.start()
    pre = isa.li(1, 10) + [isa.ldp(0, 1, 0)] + isa.li(2, 0x00B5) + isa.li(3, 0xB5C3)
    body = (pre + HEAD + [isa.dly(20)]
            + [isa.put(2, 1, at=True, d=True)] * 8
            + [isa.put(3, 2, at=True, msb=True, d=True)] * 4)
    tr, st, e, r = await run_traced(chip, body, regs=True)
    lsb = [(0xB5 >> i) & 1 for i in range(8)]
    msb = [1, 0, 1, 1]
    # T starts at c + 20 = e + 18. Bit i of OUT1 holds from e + 18 + 10 i.
    want1 = [(18 + 10 * i, b) for i, b in enumerate(lsb)]
    want1 = [w for k, w in enumerate(want1) if k == 0 or w[1] != want1[k - 1][1]]
    want2 = [(98 + 10 * i, b) for i, b in enumerate(msb)]
    want2 = [w for k, w in enumerate(want2) if k == 0 or w[1] != want2[k - 1][1]]
    assert rel(tr.edges(1), e) == want1
    assert rel(tr.edges(2), e) == want2
    assert (r[1], r[2], st["LATE"]) == (0x0000, 0x5C30, 0)


@cocotb.test()
async def test_fraction(dut):
    """P1 = 10.5: timed toggles at floor(T) give spacings 10, 11, 10."""
    chip = Chip(dut)
    await chip.start()
    pre = isa.li(1, 10) + isa.li(2, 0x80) + [isa.ldp(1, 1, 2)]
    body = pre + HEAD + [isa.dly(20)] + [isa.pin(3, TOGGLE, at=True, d=True, q=1)] * 4
    tr, _, e, _ = await run_traced(chip, body)
    assert rel(tr.edges(3), e) == [(18, 1), (28, 0), (39, 1), (49, 0)]


@cocotb.test()
async def test_dlyr_dlyp_tcap(dut):
    """TCAP sets T to CAP. DLYR adds rX. DLYP adds Pq."""
    chip = Chip(dut)
    await chip.start()
    pre = (isa.li(1, isa.cfg(1, RISE)) + [isa.arm(1)] + isa.li(4, 25)
           + isa.li(5, 7) + [isa.ldp(2, 5, 0)])
    body = pre + HEAD + [isa.dly(1000), isa.waite(2, 1), isa.tcap(), isa.dlyr(4),
                         isa.dlyp(2), isa.pin(2, HIGH, at=True)]
    tr, st, e, _ = await run_traced(chip, body, lambda j: (0b0010, 0xFF) if j == 20 else None, 30)
    assert rel(tr.edges(2), e) == [(20 + 32, 1)]
    assert (st["E"], st["LATE"]) == (1, 0)


# ------------------------------------------------------------------ GET

def seq_bits(n, seed):
    rng = random.Random(seed)
    return [rng.randint(0, 1) for _ in range(n)]


@cocotb.test()
async def test_get_timed(dut):
    """Timed GET samples the bus level at floor(T). LSB and MSB first."""
    chip = Chip(dut)
    await chip.start()
    s0, s1 = seq_bits(40, 1), seq_bits(40, 2)
    pre = isa.li(1, 1) + [isa.ldp(0, 1, 0)]
    body = (pre + HEAD + [isa.dly(10)]
            + [isa.get(3, 0, at=True, d=True)] * 8
            + [isa.get(4, 1, at=True, msb=True, d=True)] * 4)
    sched = lambda j: (s0[j] | (s1[j] << 1), 0xFF)  # noqa: E731
    _, st, e, r = await run_traced(chip, body, sched, 40, regs=True)
    # T starts at c + 10 = e + 8: GET i samples bus cycle e + 8 + i.
    want3 = sum(s0[8 + i] << (8 + i) for i in range(8))
    want4 = sum(s1[16 + i] << (3 - i) for i in range(4))
    assert (r[2], r[3], st["LATE"]) == (want3, want4, 0)


@cocotb.test()
async def test_get_immediate_and_late(dut):
    """Immediate GET at cycle c' samples bus cycle c' - S. A timed GET with
    floor(T) before c' - S samples c' - S and sets LATE."""
    chip = Chip(dut)
    await chip.start()
    s0 = seq_bits(30, 3)
    # c + 2 .. c + 6: 5 NOPs. GETs issue at c + 7 .. c + 10 = e + 5 .. e + 8.
    body = HEAD + [isa.nop()] * 5 + [isa.get(3, 0)] * 3 + [isa.get(4, 0, at=True)]
    _, st, e, r = await run_traced(chip, body, lambda j: (s0[j], 0xFF), 30, regs=True)
    want3 = (s0[3] << 13) | (s0[4] << 14) | (s0[5] << 15)
    want4 = s0[6] << 15
    assert (r[2], r[3], st["LATE"]) == (want3, want4, 1)


# ------------------------------------------------------------------ WAITE

ARM_IN1 = isa.li(1, isa.cfg(1, RISE)) + [isa.arm(1)]


@cocotb.test()
async def test_waite_live_edge(dut):
    """WAITE waiting when the edge arrives: exit at e_bus + S + 1. CAP is the
    bus cycle. t = 1 sets T to it. The live edge does not set seen."""
    chip = Chip(dut)
    await chip.start()
    body = (ARM_IN1 + HEAD + [isa.dly(1000), isa.waite(2, 1, t=True), isa.pin(1, HIGH),
                              isa.dly(50), isa.pin(2, HIGH, at=True), isa.waite(4, 1)])
    sched = lambda j: (0b0010, 0xFF) if j == 20 else None  # noqa: E731
    tr, st, e, r = await run_traced(chip, body, sched, 30, regs=True)
    # bus edge at e + 20, synchronizer output at e + 22, WAITE exits there,
    # PIN issues at e + 23 and fires at e + 24. T = e + 20, + 50.
    assert rel(tr.edges(1), e) == [(24, 1)]
    assert rel(tr.edges(2), e) == [(70, 1)]
    # The last WAITE times out at once (T is in the past): E = 0, r4 = 0.
    assert (st["E"], st["M"], r[3]) == (0, 0, 0)


@cocotb.test()
async def test_waite_seen_before(dut):
    """An edge before WAITE issues is kept. WAITE takes it in 1 cycle."""
    chip = Chip(dut)
    await chip.start()
    body = (ARM_IN1 + HEAD + [isa.nop()] * 30
            + [isa.waite(2, 1, t=True), isa.pin(1, HIGH), isa.dly(50), isa.pin(2, HIGH, at=True)])
    sched = lambda j: (0b0010, 0xFF) if j == 5 else None  # noqa: E731
    tr, st, e, _ = await run_traced(chip, body, sched, 10)
    # NOPs issue at e .. e + 29, WAITE at e + 30, PIN at e + 31, fires e + 32.
    assert rel(tr.edges(1), e) == [(32, 1)]
    assert rel(tr.edges(2), e) == [(55, 1)]
    assert st["E"] == 1


@cocotb.test()
async def test_waite_timeout(dut):
    """No edge: WAITE exits at max(c, floor(T)) + 1 with E = 0."""
    chip = Chip(dut)
    await chip.start()
    body = ARM_IN1 + HEAD + [isa.dly(40), isa.waite(2, 1), isa.pin(1, HIGH)]
    tr, st, e, r = await run_traced(chip, body, regs=True)
    # T = c + 40 = e + 38. Next issues e + 39, fires e + 40.
    assert rel(tr.edges(1), e) == [(40, 1)]
    assert (st["E"], r[1]) == (0, 0)


@cocotb.test()
async def test_waite_abort(dut):
    """The abort pin ends WAITE at a + S + 1 with A = 1, E = 0. rX does not
    change."""
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0b0100                       # IN2 high before RUN
    pre = ARM_IN1 + isa.li(3, isa.cfg(2, FALL)) + [isa.abrt(3)] + isa.li(2, 0x1234)
    body = pre + HEAD + [isa.dly(1000), isa.waite(2, 1), isa.pin(1, HIGH)]
    sched = lambda j: (0b0000, 0xFF) if j == 15 else None  # noqa: E731
    tr, st, e, r = await run_traced(chip, body, sched, 20, regs=True)
    assert rel(tr.edges(1), e) == [(19, 1)]
    assert (st["A"], st["E"], r[1]) == (1, 0, 0x1234)


@cocotb.test()
async def test_missed_edge(dut):
    """A second matching edge while seen = 1 sets M and keeps the first
    timestamp."""
    chip = Chip(dut)
    await chip.start()
    pre = isa.li(1, isa.cfg(1, ANY)) + [isa.arm(1)]
    body = (pre + HEAD + [isa.nop()] * 30
            + [isa.waite(2, 1, t=True), isa.dly(50), isa.pin(2, HIGH, at=True)])
    sched = lambda j: {5: (0b0010, 0xFF), 10: (0b0000, 0xFF)}.get(j)  # noqa: E731
    tr, st, e, _ = await run_traced(chip, body, sched, 15)
    assert rel(tr.edges(2), e) == [(55, 1)]
    assert (st["M"], st["E"]) == (1, 1)


@cocotb.test()
async def test_edge_in_take_cycle(dut):
    """Capture rule 6: seen = 1 and a new edge reaches the synchronizer in
    the cycle WAITE reads the unit. WAITE takes the stored edge, the unit
    keeps the new one, M stays 0."""
    chip = Chip(dut)
    await chip.start()
    pre = isa.li(1, isa.cfg(1, ANY)) + [isa.arm(1)]
    body = (pre + HEAD + [isa.nop()] * 30
            + [isa.waite(2, 1), isa.waite(3, 1, t=True), isa.dly(50), isa.pin(2, HIGH, at=True)])
    # First WAITE issues at e + 30. Edge 2 at bus cycle e + 28 reaches the
    # synchronizer output at e + 30.
    sched = lambda j: {5: (0b0010, 0xFF), 28: (0b0000, 0xFF)}.get(j)  # noqa: E731
    tr, st, e, r = await run_traced(chip, body, sched, 35, regs=True)
    assert rel(tr.edges(2), e) == [(78, 1)]
    assert ((r[2] - r[1]) & 0xFFFF, st["M"], st["E"]) == (23, 0, 1)


# ------------------------------------------------------------------ WAITT, HALT, PULL, RUN

@cocotb.test()
async def test_waitt(dut):
    """WAITT: next issues at max(c, floor(T)) + 1."""
    chip = Chip(dut)
    await chip.start()
    tr, _, e, _ = await run_traced(chip, HEAD + [isa.dly(30), isa.waitt(), isa.pin(1, HIGH)])
    assert rel(tr.edges(1), e) == [(30, 1)]


@cocotb.test()
async def test_halt_waits_for_pending(dut):
    """HALT stalls until no compare unit has a pending action. STATUS falls
    the cycle after HALT completes."""
    chip = Chip(dut)
    await chip.start()
    tr, st, e, _ = await run_traced(chip, HEAD + [isa.dly(60), isa.pin(1, HIGH, at=True)])
    assert rel(tr.edges(1), e) == [(58, 1)]
    status = [tr.status_pin(k) for k in range(e, e + 70)]
    assert status.index(0) == 59
    assert st["HALTED"] == 1


@cocotb.test()
async def test_pull_stall(dut):
    """PULL stalls while the FIFO is empty, then takes the word."""
    chip = Chip(dut)
    await chip.start()
    await chip.write_mem(0, [isa.jmp(BASE)])
    await chip.load([isa.pull(1), isa.pin(1, HIGH)] + EPILOGUE, BASE)
    await chip.set_run(1)
    await ClockCycles(dut.clk, 300)
    assert (await chip.status())["RUNNING"] == 1
    assert (int(dut.uo_out.value) >> 3) & 1 == 0
    await chip.push([0xCAFE])
    await ClockCycles(dut.clk, 20)
    st = await chip.status()
    await chip.stop()
    assert (st["HALTED"], (await chip.read_mem(25, 1))[0]) == (1, 0xCAFE)


@cocotb.test()
async def test_run_low_drops_pending(dut):
    """RUN low drops pending actions and keeps pin levels. RUN high again
    sets every OUT pin low."""
    chip = Chip(dut)
    await chip.start()
    await chip.load(HEAD + [isa.dly(2000), isa.pin(1, HIGH, at=True), isa.jmp(4)])
    tr = Trace(dut).start()
    await chip.set_run(1)
    await ClockCycles(dut.clk, 200)
    await chip.set_run(0)
    await ClockCycles(dut.clk, 2500)
    lv = [(tr.level(0, len(tr.rows) - 1)), tr.edges(1)]
    await chip.load([isa.halt()])
    await chip.set_run(1)
    await ClockCycles(dut.clk, 10)
    tr.stop()
    assert lv == [1, []]
    assert tr.level(0, len(tr.rows) - 1) == 0
