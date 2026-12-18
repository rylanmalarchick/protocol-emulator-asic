"""Host port tests (docs/isa.md, "Host port" and "Run control")."""

import cocotb
from cocotb.triggers import ClockCycles, ReadOnly, RisingEdge

from pe import Chip, Trace, isa


@cocotb.test()
async def test_reset_state(dut):
    """After reset: OUT pins low, IO pins released, STATUS 0, MISO 0."""
    chip = Chip(dut)
    await chip.start()
    await ReadOnly()
    assert int(dut.uo_out.value) == 0
    assert int(dut.uio_oe.value) == 0
    await RisingEdge(dut.clk)
    st = await chip.status()
    assert {k: st[k] for k in ("RUNNING", "HALTED", "ILL", "LATE", "OVF", "M", "E", "A")} == \
        dict.fromkeys(("RUNNING", "HALTED", "ILL", "LATE", "OVF", "M", "E", "A"), 0)
    assert (st["FIN"], st["FOUT"], st["LOW2"], st["PC"]) == (0, 0, 0, 0)


@cocotb.test()
async def test_write_read_memory(dut):
    """WRITE then READ returns the same words. The address wraps at 512."""
    chip = Chip(dut)
    await chip.start()
    words = [0x1234, 0xABCD, 0x0000, 0xFFFF, 0x8001, 0x7FFE]
    await chip.write_mem(509, words)          # 509, 510, 511, 0, 1, 2
    assert await chip.read_mem(509, 6) == words
    assert await chip.read_mem(0, 3) == words[3:]
    assert await chip.read_mem(511, 1) == [words[2]]


@cocotb.test()
async def test_fifo_push_pop(dut):
    """PUSH fills the FIFO from the host (4 words, then drops). POP of an
    empty FIFO returns 0. STATUS reports the FIFO counts."""
    chip = Chip(dut)
    await chip.start()
    await chip.push([0x1111, 0x2222, 0x3333, 0x4444, 0x5555])
    st = await chip.status()
    assert (st["FIN"], st["FOUT"]) == (4, 0)
    # A program pulls 4 words and pushes them back in order, then halts.
    prog = [isa.pull(1), isa.push(1)] * 4 + [isa.halt()]
    await chip.load(prog)
    await chip.run_until_halt()
    st = await chip.status()
    assert (st["FIN"], st["FOUT"], st["HALTED"], st["RUNNING"]) == (0, 4, 1, 0)
    assert await chip.pop(5) == [0x1111, 0x2222, 0x3333, 0x4444, 0x0000]
    st = await chip.status()
    assert st["FOUT"] == 0


@cocotb.test()
async def test_memory_locked_while_running(dut):
    """While the engine runs, WRITE is ignored and READ returns 0."""
    chip = Chip(dut)
    await chip.start()
    await chip.load([isa.jmp(0)])             # runs until RUN goes low
    await chip.write_mem(100, [0xBEEF])
    await chip.set_run(1)
    await ClockCycles(dut.clk, 8)
    assert (await chip.status())["RUNNING"] == 1
    await chip.write_mem(100, [0x1234])
    assert await chip.read_mem(100, 1) == [0x0000]
    await chip.stop()
    assert (await chip.status())["RUNNING"] == 0
    assert await chip.read_mem(100, 1) == [0xBEEF]


@cocotb.test()
async def test_status_pc_and_halt(dut):
    """STATUS reports HALTED and pc of the HALT instruction. STATUS pin is 0
    after HALT. RUN low then high restarts from address 0."""
    chip = Chip(dut)
    await chip.start()
    await chip.load([isa.nop(), isa.nop(), isa.nop(), isa.halt()])
    await chip.run_until_halt()
    st = await chip.status()
    assert (st["RUNNING"], st["HALTED"], st["ILL"], st["PC"]) == (0, 1, 0, 3)
    await chip.stop()
    await chip.load([isa.halt()])
    await chip.run_until_halt()
    assert (await chip.status())["PC"] == 0


@cocotb.test()
async def test_run_start_latency(dut):
    """The instruction at address 0 issues 2 cycles after the synchronized
    RUN is first 1. RUN set in cycle r: synchronized RUN is 1 in r + S, the
    first instruction issues in r + S + 2, its immediate PIN fires at
    r + S + 3 (L = 1)."""
    chip = Chip(dut)
    await chip.start()
    await chip.load([isa.pin(0, isa.HIGH), isa.halt()])
    tr = Trace(dut).start()
    await RisingEdge(dut.clk)
    await ReadOnly()
    await RisingEdge(dut.clk)      # leave the read-only phase
    r = len(tr.rows)               # RUN is set during cycle r
    dut.run.value = 1
    await ClockCycles(dut.clk, 12)
    tr.stop()
    assert tr.edges(0) == [(r + 2 + 2 + 1, 1)]


@cocotb.test()
async def test_pop_takes_only_sent_words(dut):
    """A POP frame for n words takes n words from the FIFO to the host. The
    port takes a word only after the host has clocked its high byte."""
    chip = Chip(dut)
    await chip.start()
    prog = isa.li(1, 0x1111) + isa.li(2, 0x2222) + isa.li(3, 0x3333) + \
        [isa.push(1), isa.push(2), isa.push(3), isa.halt()]
    await chip.load(prog)
    await chip.run_until_halt()
    assert (await chip.status())["FOUT"] == 3
    assert await chip.pop(1) == [0x1111]
    assert (await chip.status())["FOUT"] == 2
    # A frame that ends after the dummy byte takes no word.
    await chip.frame([0x11, 0x00])
    assert (await chip.status())["FOUT"] == 2
    assert await chip.pop(2) == [0x2222, 0x3333]
    assert (await chip.status())["FOUT"] == 0
