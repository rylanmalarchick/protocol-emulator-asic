"""Test helpers: clock, reset, the host port through the cocotbext-spi master,
and a per-cycle pin recorder.

Cycle numbers in a Trace count rising clock edges from the start of the
recorder. Trace.level(pin, k) is the pad level during cycle k.
"""

import os
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, ReadOnly, RisingEdge, Timer
from cocotbext.spi import SpiBus, SpiConfig, SpiMaster

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw"))
from protoemu import isa  # noqa: E402

CLK_PS = 20000            # 50 MHz
SCK_HZ = 5e6              # host port SCK, below the 6.25 MHz limit
S = 2                     # synchronizer depth (docs/isa.md)
L = 1                     # compare load to earliest pin change

CMD_WRITE, CMD_READ, CMD_STATUS, CMD_PUSH, CMD_POP = 0x02, 0x03, 0x05, 0x10, 0x11
CMD_CONFIG = 0x20

STATUS_BITS = ["RUNNING", "HALTED", "ILL", "LATE", "OVF", "M", "E", "A"]


class Chip:
    def __init__(self, dut):
        self.dut = dut
        self.spi = None

    async def start(self, sck_hz=SCK_HZ):
        dut = self.dut
        cocotb.start_soon(Clock(dut.clk, CLK_PS, unit="ps").start())
        dut.ena.value = 1
        dut.spi_cs.value = 1
        dut.spi_sclk.value = 0
        dut.spi_mosi.value = 0
        dut.run.value = 0
        dut.in_pins.value = 0
        dut.io_ext.value = 0xFF
        dut.rst_n.value = 0
        await ClockCycles(dut.clk, 10)
        dut.rst_n.value = 1
        await ClockCycles(dut.clk, 2)
        bus = SpiBus.from_prefix(dut, "spi", cs_name="cs")
        self.spi = SpiMaster(bus, SpiConfig(sclk_freq=sck_hz, frame_spacing_ns=200))

    async def frame(self, data):
        self.spi.read_nowait()
        await self.spi.write(bytes(data), burst=True)
        return list(self.spi.read_nowait())

    async def write_mem(self, addr, words, eng=0):
        data = [CMD_WRITE | eng << 6, (addr >> 8) & 1, addr & 0xFF]
        for w in words:
            data += [(w >> 8) & 0xFF, w & 0xFF]
        await self.frame(data)

    async def read_mem(self, addr, n, eng=0):
        rx = await self.frame([CMD_READ | eng << 6, (addr >> 8) & 1, addr & 0xFF, 0] + [0] * (2 * n))
        rx = rx[4:]
        return [(rx[2 * i] << 8) | rx[2 * i + 1] for i in range(n)]

    async def status(self, eng=0):
        rx = (await self.frame([CMD_STATUS | eng << 6, 0, 0, 0, 0]))[1:]
        st = {name: (rx[0] >> (7 - i)) & 1 for i, name in enumerate(STATUS_BITS)}
        st["FIN"] = rx[1] >> 5
        st["FOUT"] = (rx[1] >> 2) & 7
        st["LOW2"] = rx[1] & 3
        st["PC"] = (rx[2] << 8) | rx[3]
        return st

    async def push(self, words, eng=0):
        data = [CMD_PUSH | eng << 6]
        for w in words:
            data += [(w >> 8) & 0xFF, w & 0xFF]
        await self.frame(data)

    async def pop(self, n, eng=0):
        rx = (await self.frame([CMD_POP | eng << 6, 0] + [0] * (2 * n)))[2:]
        return [(rx[2 * i] << 8) | rx[2 * i + 1] for i in range(n)]

    async def config(self, owners, run_mask):
        """CONFIG (docs/isa.md, "Engines"). owners[k]: owner mask of output pin k
        (compare index, OUT0..OUT5 = 0..5, IO0..IO7 = 6..13). run_mask: bit e runs
        engine e."""
        word = run_mask & 0xF
        for k, m in enumerate(owners):
            word |= (m & 0xF) << (8 + 4 * k)
        await self.frame([CMD_CONFIG] + list(word.to_bytes(8, "big")))

    async def load(self, prog, addr=0, eng=0):
        await self.write_mem(addr, flatten(prog), eng)

    async def set_run(self, on):
        await RisingEdge(self.dut.clk)
        self.dut.run.value = int(on)

    async def run_until_halt(self, max_cycles=20000):
        """Set RUN and wait for STATUS (uo[1]) to fall. Returns the cycles waited."""
        await self.set_run(1)
        await ClockCycles(self.dut.clk, 8)
        for k in range(max_cycles):
            await RisingEdge(self.dut.clk)
            await ReadOnly()
            if not (int(self.dut.uo_out.value) >> 1) & 1:
                break
        else:
            raise AssertionError(f"engine still runs after {max_cycles} cycles")
        await RisingEdge(self.dut.clk)
        return k

    async def stop(self):
        await self.set_run(0)
        await ClockCycles(self.dut.clk, 4)


def flatten(prog):
    out = []
    for w in prog:
        if isinstance(w, list):
            out += w
        else:
            out.append(w)
    return out


class Trace:
    """Records uo_out, uio_out, and uio_oe every cycle."""

    def __init__(self, dut):
        self.dut = dut
        self.rows = []
        self._task = None

    def start(self):
        self._task = cocotb.start_soon(self._rec())
        return self

    async def _rec(self):
        dut = self.dut
        while True:
            await RisingEdge(dut.clk)
            await ReadOnly()
            self.rows.append((_int(dut.uo_out.value), _int(dut.uio_out.value),
                              _int(dut.uio_oe.value)))

    def stop(self):
        self._task.cancel()

    def level(self, p, k):
        """Pad level of pin index p during cycle k. IO released reads as 'z'."""
        uo, uio, oe = self.rows[k]
        if p < 6:
            return (uo >> (2 + p)) & 1
        b = p - 8
        if not (oe >> b) & 1:
            return "z"
        return (uio >> b) & 1

    def edges(self, p):
        """List of (cycle, new level) for every change of pin p."""
        out = []
        for k in range(1, len(self.rows)):
            a, b = self.level(p, k - 1), self.level(p, k)
            if a != b:
                out.append((k, b))
        return out

    def status_pin(self, k):
        return (self.rows[k][0] >> 1) & 1


def _int(v):
    return int(v) if v.is_resolvable else -1


async def wait_cycles(dut, n):
    await ClockCycles(dut.clk, n)


async def settle(dut):
    await Timer(1, unit="ns")
