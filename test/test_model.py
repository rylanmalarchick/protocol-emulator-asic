"""The RTL against the Lean ISA model (lean/ProtoEmu/Isa/Model.lean).

Each test runs a program on the RTL with a Recorder, then runs the Lean
model on the same memory and the same input bus, and compares every pin in
every cycle, the halt cycle, and the final registers and flags
(test/model_check.py).

Random programs: legal instructions from every opcode, with random input
edges. Branches go forward only, so every program halts. The programs keep
T within a few thousand cycles of NOW (docs/isa.md, "Time arithmetic").
"""

import random

import cocotb
from cocotb.triggers import ClockCycles, RisingEdge, Timer
from cocotbext.uart import UartSource

from model_check import Recorder
from pe import CLK_PS, Chip, flatten, isa
from protoemu import firmware as fw
from protoemu.isa import ANY, FALL, RISE

N_RANDOM = 40
OUTS = [0, 1, 2, 3, 4, 5] + list(range(8, 16))
INS = [0, 1, 2, 3] + list(range(8, 16))
DATA = 0x1C0                    # LDM and STM use 0x1C0..0x1FF


def random_program(rng, n=40):
    """A list of 16-bit words that ends in HALT."""
    prog = [isa.tnow()]
    armed = rng.sample(INS, 4)
    for p in armed:
        prog += isa.li(6, isa.cfg(p, rng.choice([RISE, FALL, ANY])))
        prog.append(isa.arm(6))
    if rng.random() < 0.7:
        prog += isa.li(6, isa.cfg(rng.choice(INS), rng.choice([RISE, FALL, ANY])))
        prog.append(isa.abrt(6))
    for x in range(1, 6):
        prog += isa.li(x, rng.randrange(1 << 16))
    pulls = 0
    for _ in range(n):
        k = rng.randrange(24)
        r = lambda: rng.randrange(1, 6)
        if k == 0:
            prog.append(rng.choice([isa.nop(), isa.tnow(), isa.clrf(), isa.waitt()]))
        elif k == 1:
            prog.append(isa.dly(rng.randrange(61)))
        elif k == 2:
            prog += isa.li(6, rng.randrange(61)) + [isa.dlyr(6)]
        elif k == 3:
            q = rng.randrange(4)
            prog += isa.li(6, rng.randrange(31)) + isa.li(7, rng.randrange(256))
            prog += [isa.ldp(q, 6, 7), isa.dlyp(q)]
        elif k == 4:
            prog += isa.li(r(), rng.randrange(1 << 16))
        elif k == 5:
            prog.append(isa.alu(r(), r(), rng.randrange(8)))
        elif k == 6:
            prog.append(isa.addi(r(), rng.randrange(-256, 256)))
        elif k == 7:
            prog.append(isa.ldi(r(), rng.randrange(256), high=rng.random() < 0.5))
        elif k in (8, 9):
            p = rng.choice(OUTS)
            acts = [isa.LOW, isa.HIGH, isa.TOGGLE] + ([isa.RELEASE] if p >= 8 else [])
            d = rng.random() < 0.3
            prog.append(isa.pin(p, rng.choice(acts), at=rng.random() < 0.6, d=d,
                                q=rng.randrange(4) if d else 0))
        elif k == 10:
            d = rng.random() < 0.5
            prog.append(isa.put(r(), rng.choice(OUTS), at=rng.random() < 0.6,
                                msb=rng.random() < 0.5, d=d, q=rng.randrange(4) if d else 0))
        elif k == 11:
            d = rng.random() < 0.5
            prog.append(isa.get(r(), rng.choice(INS), at=rng.random() < 0.6,
                                msb=rng.random() < 0.5, d=d, q=rng.randrange(4) if d else 0))
        elif k in (12, 13):
            prog += isa.li(6, rng.randrange(400)) + [isa.dlyr(6)]
            prog.append(isa.waite(r(), rng.choice(armed), t=rng.random() < 0.5))
            if rng.random() < 0.3:
                # TCAP only after an edge exit: CAP is 0 before the first
                # capture, which is outside the time window.
                prog += [isa.bf(isa.C_NE, 1), isa.tcap()]
        elif k == 14:
            prog.append(isa.bf(rng.randrange(8), rng.randrange(4)))
        elif k == 15:
            prog.append(rng.choice([isa.bz, isa.bnz])(r(), rng.randrange(4)))
        elif k == 16:
            prog.append(isa.djnz(r(), rng.randrange(4)))
        elif k == 17:
            prog.append(isa.jmp(len(prog) + 1 + rng.randrange(4)))
        elif k == 18:
            prog.append(isa.push(r()))
        elif k == 19 and pulls < 3:
            prog.append(isa.pull(r()))
            pulls += 1
        elif k == 20:
            prog += isa.li(6, DATA + rng.randrange(32))
            prog.append(isa.stm(r(), 6, rng.randrange(32)))
        elif k == 21:
            prog += isa.li(6, DATA + rng.randrange(32))
            prog.append(isa.ldm(r(), 6, rng.randrange(32)))
        elif k in (22, 23):
            # Re-arm an armed unit with a new edge mode, mid-program.
            prog += isa.li(6, isa.cfg(rng.choice(armed), rng.choice([RISE, FALL, ANY])))
            prog.append(isa.arm(6))
    prog += [isa.halt()] * 4             # forward branches land on a HALT
    return flatten(prog)


async def drive_random(dut, rng, n):
    """Toggle random input bits at random cycles."""
    ins, io = rng.randrange(16), rng.randrange(256)
    dut.in_pins.value, dut.io_ext.value = ins, io
    for _ in range(n):
        await ClockCycles(dut.clk, rng.randrange(1, 12))
        if rng.random() < 0.5:
            ins ^= 1 << rng.randrange(4)
        else:
            io ^= 1 << rng.randrange(8)
        await RisingEdge(dut.clk)
        dut.in_pins.value, dut.io_ext.value = ins, io


@cocotb.test()
async def test_model_random(dut):
    """N_RANDOM random programs: the RTL and the model agree in every cycle."""
    chip = Chip(dut)
    await chip.start()
    for seed in range(N_RANDOM):
        rng = random.Random(seed)
        prog = random_program(rng)
        assert len(prog) <= DATA, len(prog)
        # Write all 512 words: the sim SRAM model reads X from a word that
        # was never written.
        mem = prog + [0] * (DATA - len(prog)) + [rng.randrange(1 << 16) for _ in range(512 - DATA)]
        await chip.load(mem)
        fin = [rng.randrange(1 << 16) for _ in range(4)]
        await chip.push(fin)
        drv = cocotb.start_soon(drive_random(dut, rng, 100000))
        rec = Recorder(dut).start()
        await ClockCycles(dut.clk, rng.randrange(1, 9))
        await chip.set_run(1)
        await rec.done()
        drv.cancel()
        try:
            rec.check(mem, fin_before=fin)
        except AssertionError as e:
            raise AssertionError(f"seed {seed}: {e}") from None
        await chip.stop()
        # Empty both FIFOs for the next program.
        st = await chip.status()
        if st["FOUT"]:
            await chip.pop(st["FOUT"])
        if st["FIN"]:
            await chip.load([isa.pull(1)] * st["FIN"] + [isa.halt()])
            await chip.run_until_halt()
            await chip.stop()


@cocotb.test()
async def test_model_uart_rx(dut):
    """UART RX firmware with a cocotbext-uart sender: the RTL and the model agree."""
    data = [0x5A, 0x00, 0xFF, 0x81]
    mem = flatten(fw.uart_rx(115200))
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0xF
    await chip.load(mem)
    src = UartSource(dut.peer_rx, baud=115200, bits=8)
    rec = Recorder(dut).start()
    await chip.push([len(data)])
    await chip.set_run(1)
    await ClockCycles(dut.clk, 50)
    # Start between two clock edges. At 50 MHz the bit time (8680 ns) is
    # 434 cycles, so every UART edge then falls between two edges.
    await Timer(CLK_PS // 2, unit="ps")
    await src.write(bytes(data))
    got = []
    for _ in range(4000):
        st = await chip.status()
        if st["FOUT"]:
            got += await chip.pop(st["FOUT"])
        if len(got) == len(data):
            break
    assert got == data, got
    await rec.done()
    rec.check(mem)


async def run_checked(chip, mem, fin=()):
    """Run mem from address 0 with a Recorder and compare with the model."""
    await chip.load(mem)
    if fin:
        await chip.push(list(fin))
    rec = Recorder(chip.dut).start()
    await chip.set_run(1)
    await rec.done()
    rec.check(mem, fin_before=fin)
    await chip.stop()
    return rec


@cocotb.test()
async def test_model_time_boundaries(dut):
    """Every timed instruction with T from 6 cycles before its issue cycle
    to 6 cycles after it. This covers each LATE and stall boundary."""
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0x5
    ops = {
        "PIN": [isa.pin(1, isa.TOGGLE, at=True)],
        "PUT": isa.li(1, 0x00A5) + [isa.put(1, 2, at=True)],
        "GET": [isa.get(1, 0, at=True)],
        "GET msb": [isa.get(1, 1, at=True, msb=True)],
        "WAITT": [isa.waitt()],
        "WAITE": isa.li(2, isa.cfg(0, RISE)) + [isa.arm(2), isa.waite(1, 0)],
        "PIN twice": [isa.pin(3, isa.HIGH, at=True), isa.pin(3, isa.LOW, at=True)],
    }
    for name, op in ops.items():
        for dly in range(0, 7):
            for nops in range(0, 7):
                # TNOW at c, DLY: T = c + dly. The op issues after nops NOPs.
                mem = flatten([isa.tnow(), isa.dly(dly)] + [isa.nop()] * nops + op +
                              [isa.halt()])
                try:
                    await run_checked(chip, mem)
                except AssertionError as e:
                    raise AssertionError(f"{name} dly {dly} nops {nops}: {e}") from None


@cocotb.test()
async def test_model_spi(dut):
    """SPI controller firmware at the fastest SCK, with a loopback target."""
    from cocotbext.spi import SpiBus, SpiConfig
    from cocotbext.spi.devices.generic import SpiSlaveLoopback
    from test_fw import host_loop

    sck_hz = fw.CLK_HZ / (2 * fw.SPI_MIN_HALF)
    mem = flatten(fw.spi_ctrl(sck_hz))
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0xF
    await chip.load(mem)
    bus = SpiBus.from_prefix(dut, "fw", cs_name="cs")
    SpiSlaveLoopback(bus, SpiConfig(word_width=24, cpol=False, cpha=False,
                                    msb_first=True, cs_active_low=True))
    a, b = [0xA5, 0x3C, 0x0F], [0x11, 0x22, 0x33]
    words = a + [0x100] + b + [0x100, 0x200]
    rec = Recorder(dut).start()
    await chip.push(words[:4])
    await chip.set_run(1)
    got = await host_loop(chip, words[4:], 6, max_polls=2000,
                          makes=lambda w: int(w < 0x100), owed=3)
    assert got == [0, 0, 0] + a
    await rec.done()
    rec.check(mem)


@cocotb.test()
async def test_model_i2c_stretch(dut):
    """I2C controller firmware at 400 kHz with a target that stretches SCL."""
    from test_fw import I2C_WR_RD, StretchMemory, host_loop

    mem = flatten(fw.i2c_ctrl(400e3))
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0xF
    await chip.load(mem)
    StretchMemory(sda=dut.i2c_sda, sda_o=dut.i2c_sda_o, scl=dut.i2c_scl,
                  scl_o=dut.i2c_scl_o, addr=0x50, size=256)
    rec = Recorder(dut).start()
    await chip.set_run(1)
    got = await host_loop(chip, I2C_WR_RD, 3, max_polls=3000,
                          makes=lambda w: int(w >> 8 == 2))
    assert got == [0xDE, 0xAD, 0xBE]
    await rec.done()
    rec.check(mem)


@cocotb.test()
async def test_model_abort_and_edge(dut):
    """WAITE with the abort edge and the capture edge in the same cycle, and
    one cycle apart. The input edges come at cycles from before the WAITE
    issues to after it, so both the stored edge and the live edge exits run."""
    chip = Chip(dut)
    await chip.start()
    cases = {
        # abort pin, abort edge, capture pin, capture edge, input bits that rise
        "same pin": (0, ANY, 0, RISE, [0b0001]),
        "two pins": (1, RISE, 0, RISE, [0b0011]),
        "abort first": (1, RISE, 0, RISE, [0b0010, 0b0011]),
        "edge first": (1, RISE, 0, RISE, [0b0001, 0b0011]),
    }
    for name, (ap, ae, cp, ce, steps) in cases.items():
        mem = flatten([isa.tnow(), isa.dly(60)] +
                      isa.li(2, isa.cfg(ap, ae)) + [isa.abrt(2)] +
                      isa.li(3, isa.cfg(cp, ce)) + [isa.arm(3)] +
                      [isa.waite(1, cp), isa.waite(4, cp), isa.halt()])
        for start in range(4, 22):
            dut.in_pins.value = 0
            await ClockCycles(dut.clk, 4)

            async def sched(d, start=start, steps=steps):
                await ClockCycles(d.clk, start)
                for v in steps:
                    await RisingEdge(d.clk)
                    d.in_pins.value = v

            await chip.load(mem)
            rec = Recorder(dut).start()
            drv = cocotb.start_soon(sched(dut))
            await chip.set_run(1)
            await rec.done()
            drv.cancel()
            try:
                rec.check(mem)
            except AssertionError as e:
                raise AssertionError(f"{name} start {start}: {e}") from None
            await chip.stop()
