"""1-Wire firmware test (sw/protoemu/firmware.py, onewire_ctrl).

No cocotb 1-Wire model was found on PyPI or GitHub, so this file holds one.
`Ds18b20` follows the limits of the DS18B20 datasheet, not the constants of the
firmware. It sees only the line level, and it records every pulse or slot that
breaks a limit. Each test also asserts the exact edge cycles.
"""

import cocotb
from cocotb.triggers import ClockCycles, FallingEdge, RisingEdge, Timer
from cocotb.utils import get_sim_time

from pe import CLK_PS
from protoemu import firmware as fw
from test_fw import assert_clean, host_loop, setup, wait_halt

RESET, READ, HALT = 0x0100, 0x0200, 0x0300
PRESENT, SHORTED, ABSENT = 0x0101, 0x0100, 0x0103


US = 10**6        # one microsecond in ps. Times are integers, so a limit is exact.


def now():
    return get_sim_time("ps")


def crc8(data):
    """Dallas CRC: X^8 + X^5 + X^4 + 1, LSB first, start value 0."""
    c = 0
    for b in data:
        for k in range(8):
            fb = (c ^ (b >> k)) & 1
            c = (c >> 1) ^ (0x8C if fb else 0)
    return c


class Ds18b20:
    """One DS18B20 on dut.ow_dq. Commands: Read ROM, Skip ROM, Convert T,
    Write Scratchpad, Read Scratchpad."""

    SERIAL = [0x28, 0x4B, 0x46, 0x7F, 0xFF, 0x0C, 0x10]

    def __init__(self, dut, busy_slots=8):
        self.dut = dut
        self.scratch = [0x50, 0x05, 0x4B, 0x46, 0x7F, 0xFF, 0x0C, 0x10]
        self.busy_slots = busy_slots      # read slots that return 0 in a conversion
        self.errors = []
        self.resets = 0
        self.tx, self.rx, self.busy = [], [], 0
        self.level = None                 # None, "rom", or "function"
        cocotb.start_soon(self._run())

    def _check(self, ok, text):
        if not ok:
            self.errors.append(f"{now() / US:.2f} us: {text}")

    async def _pull(self, t_us):
        self.dut.ow_o.value = 0
        await Timer(t_us, unit="us")
        self.dut.ow_o.value = 1

    async def _run(self):
        dq = self.dut.ow_dq
        slot0 = rise = None               # start of the last slot, last rise
        ready = 0                         # no slot may start before this time
        while True:
            await FallingEdge(dq)
            t0 = now()
            if slot0 is not None:
                self._check(t0 - slot0 >= 61 * US, f"slot after {(t0 - slot0) / US} us")
                self._check(t0 - rise >= US, f"recovery {(t0 - rise) / US} us")
            self._check(t0 >= ready, "slot starts before tRSTH ends")
            bit = None
            if self.busy:
                bit = 0
                self.busy -= 1
            elif self.tx:
                bit = self.tx.pop(0)
            if bit == 0:
                cocotb.start_soon(self._pull(30))
            await RisingEdge(dq)
            rise = now()
            w = rise - t0
            if w >= 480 * US:
                self._check(w <= 960 * US, f"reset pulse {w / US} us")
                self.resets += 1
                self.tx, self.rx, self.busy, self.level = [], [], 0, "rom"
                ready = rise + 480 * US
                await Timer(30, unit="us")
                await self._pull(120)
                slot0 = None
                continue
            slot0 = t0
            if bit is not None:
                if bit == 1:
                    self._check(US <= w <= 15 * US, f"read slot low {w / US} us")
            elif US <= w <= 15 * US:
                self._bit(1)
            elif 60 * US <= w <= 120 * US:
                self._bit(0)
            else:
                self._check(False, f"low time {w / US} us is no slot")

    def _bit(self, b):
        """One bit from the controller. A device with no command idles."""
        if self.level is None:
            return
        self.rx.append(b)
        if len(self.rx) % 8:
            return
        by = [sum(self.rx[8 * i + k] << k for k in range(8)) for i in range(len(self.rx) // 8)]
        if self.level == "rom":
            self.rx = []
            self.level = "function"
            if by[0] == 0x33:
                self._send(self.SERIAL + [crc8(self.SERIAL)])
            elif by[0] != 0xCC:
                self.errors.append(f"ROM command {by[0]:#x}")
        elif by[0] == 0x44:
            # Read slots return 0 during the conversion, then 1 until a reset.
            self.rx, self.busy, self.level = [], self.busy_slots, None
        elif by[0] == 0xBE:
            self.rx = []
            self._send(self.scratch + [crc8(self.scratch)])
        elif by[0] == 0x4E:
            if len(by) == 4:
                self.scratch[2:5] = by[1:]
                self.level = None
        else:
            self.errors.append(f"function command {by[0]:#x}")

    def _send(self, data):
        self.tx = [(b >> k) & 1 for b in data for k in range(8)]


class LowRec:
    """(start cycle, length) of every low pulse that the chip drives on DQ."""

    def __init__(self, dut):
        self.pulses = []
        cocotb.start_soon(self._rec(dut.ow_chip_low))

    async def _rec(self, sig):
        while True:
            await RisingEdge(sig)
            a = get_sim_time("ps")
            await FallingEdge(sig)
            b = get_sim_time("ps")
            self.pulses.append((a // CLK_PS, (b - a) // CLK_PS))


def want_lows(words):
    """Low time in cycles of every pulse for the host words, at 50 MHz."""
    out = []
    for w in words:
        if w < 0x100:
            out += [300 if (w >> k) & 1 else 3000 for k in range(8)]
        elif w == RESET:
            out.append(24000)
        elif w == READ:
            out += [300] * 8
    return out


async def run_case(dut, words, want, device=True):
    """Run the host words. Check the pushed words, the low pulses, the slot
    spacing, and the device's own limit checks."""
    chip = await setup(dut, fw.onewire_ctrl())
    dev = Ds18b20(dut) if device else None
    rec = LowRec(dut)
    await chip.push(words[:4])
    await chip.set_run(1)
    owed = sum(1 for w in words[:4] if w in (RESET, READ))
    got = await host_loop(chip, words[4:] + [HALT], len(want), max_polls=6000,
                          makes=lambda w: int(w in (RESET, READ)), owed=owed)
    st = await wait_halt(chip, max_polls=1000)
    assert_clean(st)
    assert got == want, ([hex(w) for w in got], [hex(w) for w in want])
    assert [n for _, n in rec.pulses] == want_lows(words)
    # Inside a byte, slots start exactly 70 us = 3500 cycles apart.
    i = 0
    for w in words:
        n = 1 if w == RESET else 8
        starts = [s for s, _ in rec.pulses[i:i + n]]
        assert [b - a for a, b in zip(starts, starts[1:])] == [3500] * (n - 1), hex(w)
        i += n
    if dev:
        assert dev.errors == []
    return dev, rec


@cocotb.test()
async def test_ow_scratchpad(dut):
    """Write TH, TL, and the configuration, then read the scratchpad with its
    CRC. The first four words are in the FIFO, so their slots follow each
    other with no gap."""
    assert crc8(b"123456789") == 0xA1     # CRC-8/MAXIM check value
    new = [0x55, 0xA3, 0x1F]
    scratch = [0x50, 0x05] + new + [0xFF, 0x0C, 0x10]
    words = [RESET, 0xCC, 0x4E] + new + [RESET, 0xCC, 0xBE] + [READ] * 9
    dev, rec = await run_case(dut, words,
                              [PRESENT, PRESENT] + scratch + [crc8(scratch)])
    assert dev.scratch == scratch and dev.resets == 2
    # Reset: 480 us low, 480 us high, then the first slot, exactly.
    starts = [s for s, _ in rec.pulses]
    assert starts[1] - starts[0] == 48000
    assert starts[9] - starts[1] == 8 * 3500


@cocotb.test()
async def test_ow_rom_and_convert(dut):
    """Read the 64-bit ROM code, start a conversion, and poll until the device
    sends ones."""
    rom = Ds18b20.SERIAL + [crc8(Ds18b20.SERIAL)]
    words = [RESET, 0x33] + [READ] * 8 + [0x44, READ, READ]
    dev, _ = await run_case(dut, words, [PRESENT] + rom + [0x00, 0xFF])
    assert dev.resets == 1


@cocotb.test()
async def test_ow_no_device(dut):
    """No device: the line is high at both samples."""
    await run_case(dut, [RESET], [ABSENT], device=False)


@cocotb.test()
async def test_ow_short(dut):
    """The line is held low: both samples are 0."""
    dut.ow_o.value = 0
    await run_case(dut, [RESET], [SHORTED], device=False)
    dut.ow_o.value = 1
    await ClockCycles(dut.clk, 2)
