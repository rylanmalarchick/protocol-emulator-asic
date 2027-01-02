"""Multi-engine tests (docs/isa.md, "Engines"): host addressing, owner masks,
run mask, pin resolution, and same-cycle start. Exact cycle counts."""

import re
from pathlib import Path

import cocotb
from cocotb.triggers import ClockCycles

from pe import Chip, Trace, isa
from protoemu.isa import HIGH, LOW, RELEASE

ALL_TO_0 = [0b0001] * 14


def n_eng():
    """Engine count from src/project.v. The gate-level netlist is flat, so the
    simulator hierarchy cannot give the count."""
    src = Path(__file__).resolve().parent.parent / "src" / "project.v"
    return int(re.search(r"localparam N_ENG = (\d+);", src.read_text())[1])


def owners(**pins):
    """Owner masks by compare index, default engine 0. owners(k=mask, ...)."""
    m = list(ALL_TO_0)
    for k, v in pins.items():
        m[int(k[1:])] = v
    return m


async def run_all(chip, cycles):
    tr = Trace(chip.dut).start()
    await chip.set_run(1)
    await ClockCycles(chip.dut.clk, cycles)
    tr.stop()
    return tr


@cocotb.test()
async def test_eng_memory(dut):
    """Each engine has its own memory: WRITE and READ with the engine field."""
    chip = Chip(dut)
    await chip.start()
    n = n_eng()
    assert n >= 2
    for e in range(n):
        await chip.write_mem(0x10, [0x1000 * (e + 1) + k for k in range(4)], eng=e)
    for e in range(n):
        assert await chip.read_mem(0x10, 4, eng=e) == [0x1000 * (e + 1) + k for k in range(4)]


@cocotb.test()
async def test_eng_same_cycle_start(dut):
    """All engines start in the same cycle: engine e drives OUTe high at
    floor(T) = start + 40 + 10e, so the edges are exactly 10 cycles apart."""
    chip = Chip(dut)
    await chip.start()
    n = n_eng()
    for e in range(n):
        prog = [isa.tnow(), isa.dly(40 + 10 * e), isa.pin(e, HIGH, at=True),
                isa.dly(5), isa.pin(e, LOW, at=True), isa.waitt(), isa.halt()]
        await chip.load(prog, eng=e)
    await chip.config(owners(**{f"k{e}": 1 << e for e in range(n)}), (1 << n) - 1)
    tr = await run_all(chip, 200)
    first = tr.edges(0)
    assert [v for _, v in first] == [1, 0]
    for e in range(n):
        ed = tr.edges(e)
        assert [v for _, v in ed] == [1, 0], (e, ed)
        assert ed[0][0] - first[0][0] == 10 * e
        assert ed[1][0] - ed[0][0] == 5
    for e in range(n):
        st = await chip.status(eng=e)
        assert st["HALTED"] == 1 and st["ILL"] == 0 and st["LATE"] == 0


@cocotb.test()
async def test_eng_owner_ill(dut):
    """PIN on a pin of another engine halts with ILL. The pin keeps engine
    0's level."""
    chip = Chip(dut)
    await chip.start()
    # The memories keep their words across tests (reset does not clear the
    # SRAM), so engine 0 gets a program here too.
    await chip.load([isa.halt()], eng=0)
    await chip.load([isa.pin(0, HIGH), isa.halt()], eng=1)
    await chip.config(ALL_TO_0, 0b0011)
    tr = await run_all(chip, 60)
    st = await chip.status(eng=1)
    assert st["ILL"] == 1 and st["HALTED"] == 1 and st["PC"] == 0
    assert tr.edges(0) == []


@cocotb.test()
async def test_eng_run_mask(dut):
    """An engine with run-mask bit 0 does not start."""
    chip = Chip(dut)
    await chip.start()
    await chip.load([isa.nop(), isa.halt()], eng=0)
    await chip.load([isa.nop(), isa.halt()], eng=1)
    await chip.config(ALL_TO_0, 0b0001)
    await run_all(chip, 40)
    s0, s1 = await chip.status(eng=0), await chip.status(eng=1)
    assert s0["HALTED"] == 1 and s0["PC"] == 1
    assert s1["HALTED"] == 0 and s1["RUNNING"] == 0 and s1["PC"] == 0


@cocotb.test()
async def test_eng_wired_and(dut):
    """IO0 (compare index 6) with owners 0 and 1 is an open-drain line: it is
    low while either engine drives it low, and released otherwise. A released
    owner counts as 1, so engine 1 can then drive the line high even though
    engine 0's last level was low."""
    chip = Chip(dut)
    await chip.start()
    a = [isa.tnow(), isa.dly(20), isa.pin(8, LOW, at=True), isa.dly(20),
         isa.pin(8, RELEASE, at=True), isa.waitt(), isa.halt()]
    b = [isa.tnow(), isa.dly(30), isa.pin(8, LOW, at=True), isa.dly(30),
         isa.pin(8, RELEASE, at=True), isa.dly(10), isa.pin(8, HIGH, at=True),
         isa.waitt(), isa.halt()]
    await chip.load(a, eng=0)
    await chip.load(b, eng=1)
    await chip.config(owners(k6=0b0011), 0b0011)
    tr = await run_all(chip, 160)
    ed = tr.edges(8)
    # z -> 0 when engine 0 pulls low (start + 20), 0 -> z when engine 1
    # releases (start + 60), z -> 1 when engine 1 drives high (start + 70).
    assert [v for _, v in ed] == [0, "z", 1], ed
    assert ed[1][0] - ed[0][0] == 40
    assert ed[2][0] - ed[1][0] == 10


@cocotb.test()
async def test_eng_status_pin(dut):
    """STATUS (uo[1]) is 1 while any engine runs."""
    chip = Chip(dut)
    await chip.start()
    await chip.load([isa.tnow(), isa.dly(10), isa.waitt(), isa.halt()], eng=0)
    await chip.load([isa.tnow(), isa.dly(60), isa.waitt(), isa.halt()], eng=1)
    await chip.config(ALL_TO_0, 0b0011)
    tr = await run_all(chip, 120)
    on = [k for k in range(len(tr.rows)) if tr.status_pin(k)]
    assert on, "STATUS never rose"
    # Engine 1 waits 50 cycles longer than engine 0, so STATUS stays 1 for
    # the run of engine 1, not engine 0.
    s0 = await chip.status(eng=0)
    s1 = await chip.status(eng=1)
    assert s0["HALTED"] == 1 and s1["HALTED"] == 1
    assert on == list(range(on[0], on[-1] + 1))
    assert on[-1] - on[0] + 1 > 60


@cocotb.test()
async def test_eng_fifo(dut):
    """Each engine has its own FIFOs: engine 1 echoes host words; engine 0's
    FIFOs stay empty."""
    chip = Chip(dut)
    await chip.start()
    echo = [isa.pull(1), isa.push(1), isa.pull(1), isa.push(1), isa.halt()]
    await chip.load(echo, eng=1)
    await chip.push([0xBEEF, 0x1234], eng=1)
    await chip.config(ALL_TO_0, 0b0010)
    await run_all(chip, 40)
    assert await chip.pop(2, eng=1) == [0xBEEF, 0x1234]
    s0 = await chip.status(eng=0)
    assert s0["FIN"] == 0 and s0["FOUT"] == 0
