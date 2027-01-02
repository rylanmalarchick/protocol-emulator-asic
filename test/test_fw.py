"""Firmware tests: UART, SPI, and I2C programs from sw/protoemu/firmware.py
against independent peer models (cocotbext-uart, cocotbext-spi,
cocotbext-i2c). Each test also asserts the exact edge cycles that the ISA
timing gives, and that the program never sets LATE.
"""

import cocotb
from cocotb.triggers import ClockCycles, ReadOnly, RisingEdge, Timer
from cocotbext.i2c import I2cMemory
from cocotbext.spi import SpiBus, SpiConfig
from cocotbext.spi.devices.generic import SpiSlaveLoopback
from cocotbext.uart import UartSink, UartSource

from pe import CLK_PS, Chip, Trace, flatten
from protoemu import firmware as fw, owners as own

BAUD = 115200


async def setup(dut, prog):
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0xF          # pass the peer lines through
    await chip.load(prog)
    return chip


async def host_loop(chip, words, n_out, max_polls=400, makes=lambda w: 0, owed=0,
                    eng=0):
    """Push words when the FIFO from the host has room. Pop words from the
    FIFO to the host. Return the n_out popped words. eng: the engine to serve.

    makes(w) is the number of words that host word w makes the program push.
    The loop keeps at most 4 such words outstanding, so the FIFO to the host
    never overflows (docs/isa.md: PUSH drops a word when that FIFO is full).
    """
    got = []
    words = list(words)
    for _ in range(max_polls):
        if not words and len(got) >= n_out:
            return got
        st = await chip.status(eng)
        room = 4 - st["FIN"]
        k = 0
        while k < min(room, len(words)) and owed + makes(words[k]) <= 4:
            owed += makes(words[k])
            k += 1
        if k:
            await chip.push(words[:k], eng)
            words = words[k:]
        if st["FOUT"]:
            new = await chip.pop(st["FOUT"], eng)
            owed -= len(new)
            got += new
    st = await chip.status(eng)
    raise AssertionError(f"host loop: {len(words)} words not sent, {len(got)}/{n_out} received {got} {st}")


async def wait_halt(chip, max_polls=200, eng=0):
    for _ in range(max_polls):
        st = await chip.status(eng)
        if st["HALTED"]:
            return st
        await ClockCycles(chip.dut.clk, 200)
    raise AssertionError("program did not halt")


def assert_clean(st):
    assert st["ILL"] == 0 and st["LATE"] == 0 and st["OVF"] == 0, st


# ---------------------------------------------------------------- UART TX


def uart_levels(data):
    """Line level per bit time for back-to-back 8N1 frames."""
    out = []
    for b in data:
        out += [0] + [(b >> k) & 1 for k in range(8)] + [1]
    return out


@cocotb.test()
async def test_uart_tx(dut):
    """Four bytes back to back. Edges at s + floor(k * P0) exactly."""
    data = [0x55, 0xA3, 0x00, 0xFF]
    chip = await setup(dut, fw.uart_tx(BAUD))
    sink = UartSink(dut.uart_tx, baud=BAUD, bits=8)
    await chip.push(data)
    tr = Trace(dut).start()
    await chip.set_run(1)
    await host_loop(chip, [0x100], 0)
    st = await wait_halt(chip)
    tr.stop()
    assert_clean(st)
    assert list(await sink.read(len(data))) == data

    pin = fw.UART_TX_PIN
    edges = tr.edges(pin)
    assert edges[0][1] == 1          # released, then driven high
    i, f = fw.period(fw.CLK_HZ, BAUD)
    pfix = (i << 8) | f
    s = edges[1][0]                  # start bit of the first frame
    levels = uart_levels(data)
    want = []
    prev = 1
    for k, lv in enumerate(levels):
        if lv != prev:
            want.append((s + (k * pfix >> 8), lv))
        prev = lv
    assert edges[1:] == want


@cocotb.test()
async def test_uart_tx_underrun(dut):
    """A slow host: the line idles high between frames. No late edge."""
    data = [0x12, 0x34]
    chip = await setup(dut, fw.uart_tx(BAUD))
    sink = UartSink(dut.uart_tx, baud=BAUD, bits=8)
    await chip.set_run(1)
    await chip.push([data[0]])
    await ClockCycles(dut.clk, 12 * 521)       # longer than one frame
    await chip.push([data[1], 0x100])
    st = await wait_halt(chip)
    assert_clean(st)
    assert list(await sink.read(2)) == data


# ---------------------------------------------------------------- UART RX


async def rx_case(dut, baud_peer, data):
    chip = await setup(dut, fw.uart_rx(BAUD))
    src = UartSource(dut.peer_rx, baud=baud_peer, bits=8)
    await chip.push([len(data)])
    await chip.set_run(1)
    await ClockCycles(dut.clk, 50)
    await src.write(bytes(data))
    got = await host_loop(chip, [], len(data), max_polls=2000)
    st = await wait_halt(chip)
    assert_clean(st)
    assert st["M"] == 0
    assert got == data


@cocotb.test()
async def test_uart_rx(dut):
    await rx_case(dut, BAUD, [0x55, 0xA3, 0x00, 0xFF, 0x81, 0x7E])


@cocotb.test()
async def test_uart_rx_fast_sender(dut):
    """Sender 3 percent fast. Each frame re-times from its start edge."""
    await rx_case(dut, BAUD * 1.03, [0x00, 0xFF, 0x0F, 0xF0])


@cocotb.test()
async def test_uart_rx_slow_sender(dut):
    """Sender 3 percent slow."""
    await rx_case(dut, BAUD * 0.97, [0x00, 0xFF, 0x0F, 0xF0])


@cocotb.test()
async def test_uart_rx_framing_error(dut):
    """A frame with stop bit 0 gives 0x01dd."""
    chip = await setup(dut, fw.uart_rx(BAUD))
    await chip.push([1])
    await chip.set_run(1)
    await ClockCycles(dut.clk, 50)
    bit_ps = round(1e12 / BAUD)
    for lv in [0] + [(0x5A >> k) & 1 for k in range(8)] + [0]:
        dut.peer_rx.value = lv
        await Timer(bit_ps, unit="ps")
    dut.peer_rx.value = 1
    got = await host_loop(chip, [], 1)
    st = await wait_halt(chip)
    assert_clean(st)
    assert got == [0x015A]


# ---------------------------------------------------------------- SPI


async def spi_case(dut, sck_hz):
    half = round(fw.CLK_HZ / sck_hz / 2)
    chip = await setup(dut, fw.spi_ctrl(sck_hz))
    bus = SpiBus.from_prefix(dut, "fw", cs_name="cs")
    peer = SpiSlaveLoopback(bus, SpiConfig(word_width=24, cpol=False, cpha=False,
                                           msb_first=True, cs_active_low=True))
    a, b = [0xA5, 0x3C, 0x0F], [0x11, 0x22, 0x33]
    words = a + [0x100] + b + [0x100, 0x200]
    # Preload the first frame, so its bytes go back to back: the
    # byte-to-byte path that sets SPI_MIN_HALF.
    await chip.push(words[:4])
    tr = Trace(dut).start()
    await chip.set_run(1)
    got = await host_loop(chip, words[4:], 6, max_polls=2000,
                          makes=lambda w: int(w < 0x100), owed=3)
    st = await wait_halt(chip)
    tr.stop()
    assert_clean(st)
    # The loopback target returns the previous frame.
    assert got == [0, 0, 0] + a
    assert await peer.get_contents() == 0x112233

    # Exact SCK timing inside each byte: high for half, period 2 * half.
    rises = [k for k, lv in tr.edges(fw.SPI_SCK) if lv == 1]
    falls = [k for k, lv in tr.edges(fw.SPI_SCK) if lv == 0]
    assert len(rises) == 48 and len(falls) == 48
    for r, f in zip(rises, falls):
        assert f - r == half
    for byte in range(6):
        rs = rises[8 * byte:8 * byte + 8]
        assert [y - x for x, y in zip(rs, rs[1:])] == [2 * half] * 7
    # Back to back in frame 1: last rise, fall at +half, MOSI at +2 * half,
    # next rise at +3 * half.
    assert [rises[8] - rises[7], rises[16] - rises[15]] == [3 * half] * 2
    # CS_N falls 2 * half before the first rise of each frame.
    cs_falls = [k for k, lv in tr.edges(fw.SPI_CS_N) if lv == 0]
    assert [rises[0] - cs_falls[0], rises[24] - cs_falls[1]] == [2 * half] * 2


@cocotb.test()
async def test_spi_1mhz(dut):
    await spi_case(dut, 1e6)


@cocotb.test()
async def test_spi_max(dut):
    """The fastest SCK the program accepts: half = SPI_MIN_HALF cycles."""
    await spi_case(dut, fw.CLK_HZ / (2 * fw.SPI_MIN_HALF))


# ---------------------------------------------------------------- I2C


class PadRec:
    """Records the SDA and SCL pad levels every cycle."""

    def __init__(self, dut):
        self.dut = dut
        self.rows = []
        self.task = cocotb.start_soon(self._rec())

    async def _rec(self):
        while True:
            await RisingEdge(self.dut.clk)
            await ReadOnly()
            oe = int(self.dut.uio_oe.value)
            self.rows.append((int(self.dut.i2c_sda.value), int(self.dut.i2c_scl.value),
                              (oe >> 1) & 1))

    def stop(self):
        self.task.cancel()

    def runs(self, idx, level):
        """(start, length) of every run of `level` on line idx."""
        out, start = [], None
        for k, row in enumerate(self.rows):
            if row[idx] == level and start is None:
                start = k
            elif row[idx] != level and start is not None:
                out.append((start, k - start))
                start = None
        return out


def i2c_times(scl_hz):
    per = round(fw.CLK_HZ / scl_hz)
    lo = -(-per * 11 // 20)
    return lo, per - lo


I2C_WR_RD = [0x01A0, 0x0010, 0x00DE, 0x00AD, 0x00BE,     # write 3 bytes at 0x10
             0x01A0, 0x0010, 0x01A1,                      # pointer, then read
             0x0200, 0x0200, 0x0201, 0x0300]


async def i2c_case(dut, scl_hz, mem_cls=I2cMemory):
    lo, hi = i2c_times(scl_hz)
    chip = await setup(dut, fw.i2c_ctrl(scl_hz))
    mem = mem_cls(sda=dut.i2c_sda, sda_o=dut.i2c_sda_o, scl=dut.i2c_scl,
                  scl_o=dut.i2c_scl_o, addr=0x50, size=256)
    rec = PadRec(dut)
    await chip.set_run(1)
    got = await host_loop(chip, I2C_WR_RD, 3, max_polls=3000,
                          makes=lambda w: int(w >> 8 == 2))
    st = await wait_halt(chip)
    rec.stop()
    assert_clean(st)
    assert got == [0xDE, 0xAD, 0xBE]
    assert mem.read_mem(0x10, 3) == bytes([0xDE, 0xAD, 0xBE])
    return rec, lo, hi


@cocotb.test()
async def test_i2c_100k(dut):
    """Write, repeated START, read. SCL high phases are exact."""
    rec, lo, hi = await i2c_case(dut, 100e3)
    # runs() gives completed runs only, so the high run after STOP is not in
    # the list. Drop the idle run before START.
    highs = [n for _, n in rec.runs(1, 1)][1:]
    # 11 bytes on the bus, address bytes included: 8 data and 1 ACK high
    # phase each, hi cycles long. Each of the 2 repeated STARTs has one high
    # phase of lo + hi (setup, then hold).
    n_bytes = 5 + 2 + 4
    assert highs.count(hi) == 9 * n_bytes
    assert highs.count(lo + hi) == 2
    assert len(highs) == 9 * n_bytes + 2


@cocotb.test()
async def test_i2c_400k(dut):
    await i2c_case(dut, 400e3)


class StretchMemory(I2cMemory):
    """Holds SCL low for 20 us plus half a cycle after each data byte it
    receives. The half cycle puts the release between two clock edges."""

    async def handle_write(self, data):
        await Timer(20_000_000 + CLK_PS // 2, unit="ps")
        await super().handle_write(data)


@cocotb.test()
async def test_i2c_stretch(dut):
    """After a stretch, SCL falls exactly hi cycles after the bus cycle of
    the real rise."""
    rec, lo, hi = await i2c_case(dut, 100e3, StretchMemory)
    # Stretch: the chip releases SCL (oe 0) but the pad stays low.
    held, start = [], None
    for k, (_, scl, oe) in enumerate(rec.rows):
        if scl == 0 and oe == 0:
            start = k if start is None else start
        elif start is not None:
            held.append((start, k - start))
            start = None
    # The target stretches after the pointer byte and the 3 data bytes, and
    # after the pointer byte of the second transfer. After the third data
    # byte and after the second pointer byte, a repeated START comes next.
    assert len(held) == 5
    # The target releases SCL 20 us plus half a cycle after a clock edge:
    # 1000.5 cycles, so between two edges. The pad is high from row `rise`
    # on, and the first synchronizer flip-flop samples the high level at the
    # end of cycle rise - 1. That is the bus cycle of the edge (docs/isa.md, "Cycles and
    # pin levels"), so WAITE sets T = rise - 1 and SCL falls at rise - 1 + hi.
    # A repeated START holds SCL high for lo (setup), then hi (hold).
    gaps = []
    for s, n in held:
        rise = s + n
        nxt = next(k for k in range(rise, len(rec.rows)) if rec.rows[k][1] == 0)
        gaps.append(nxt - rise)
    assert gaps == [hi - 1] * 3 + [lo + hi - 1] * 2


@cocotb.test()
async def test_i2c_nack(dut):
    """No target at 0x51: the program pushes 0x01A2."""
    chip = await setup(dut, fw.i2c_ctrl(100e3))
    I2cMemory(sda=dut.i2c_sda, sda_o=dut.i2c_sda_o, scl=dut.i2c_scl,
              scl_o=dut.i2c_scl_o, addr=0x50, size=256)
    await chip.set_run(1)
    got = await host_loop(chip, [0x01A2, 0x0300], 1, max_polls=2000)
    st = await wait_halt(chip)
    assert_clean(st)
    assert got == [0x01A2]


@cocotb.test()
async def test_i2c_timeout(dut):
    """SCL held low: after I2C_TMO cycles the program pushes 0x0400 and halts."""
    chip = await setup(dut, fw.i2c_ctrl(100e3))
    await chip.set_run(1)
    await chip.push([0x01A0, 0x0300])
    await ClockCycles(dut.clk, 2000)                 # START is done, SCL is low
    dut.i2c_scl_o.value = 0
    got = await host_loop(chip, [], 1, max_polls=2000)
    st = await wait_halt(chip)
    dut.i2c_scl_o.value = 1
    assert_clean(st)
    assert got == [0x0400]


# ---------------------------------------------------------------- auto-baud


class LineRec:
    """Row k: the RX level that the edge k samples (bus cycle k - 1), and the
    TX level during cycle k."""

    def __init__(self, dut):
        self.dut = dut
        self.rows = []
        self.task = cocotb.start_soon(self._rec())

    async def _rec(self):
        while True:
            await RisingEdge(self.dut.clk)
            rx = int(self.dut.peer_rx_pad.value)
            await ReadOnly()
            self.rows.append((rx, int(self.dut.uart_tx.value)))

    def stop(self):
        self.task.cancel()

    def falls(self, idx):
        return [k for k in range(1, len(self.rows))
                if self.rows[k - 1][idx] == 1 and self.rows[k][idx] == 0]

    def edges(self, idx):
        return [(k, self.rows[k][idx]) for k in range(1, len(self.rows))
                if self.rows[k - 1][idx] != self.rows[k][idx]]


async def autobaud_case(dut, baud, reply=(0xA3, 0x00, 0xFF), glitch=False):
    chip = await setup(dut, fw.autobaud())
    src = UartSource(dut.peer_rx, baud=baud, bits=8)
    await chip.push(list(reply) + [0x100])
    rec = LineRec(dut)
    await chip.set_run(1)
    await ClockCycles(dut.clk, 100)
    if glitch:
        # One falling edge, then nothing: the program waits for a new sync.
        dut.peer_rx.value = 0
        await ClockCycles(dut.clk, 20)
        dut.peer_rx.value = 1
        await ClockCycles(dut.clk, fw.AB_EDGE_TIMEOUT + 500)
    sink = UartSink(dut.uart_tx, baud=baud, bits=8)
    await src.write(bytes([0x55]))
    st = await wait_halt(chip, max_polls=2000)
    rec.stop()
    assert_clean(st)
    assert st["M"] == 0, st
    assert list(await sink.read(len(reply))) == list(reply)
    [d] = await chip.pop(1)

    # d = t4 - t0 from the five falling edges of the sync byte, exactly.
    falls = rec.falls(0)[-5:]
    assert d == falls[4] - falls[0], (d, falls)
    t0 = falls[0] - 1                       # bus cycle of the start edge
    # Reply: start bit at floor(t0 + 10 * d / 8), then edges at
    # s + floor(k * d / 8) for the bit boundaries of the frames.
    want, prev = [], 1
    for k, lv in enumerate(uart_levels(reply)):
        if lv != prev:
            want.append((t0 + (80 * d + 8 * k * d) // 64, lv))
        prev = lv
    # The pad idles high (pull-up while released), so every TX edge is a
    # frame edge.
    got = rec.edges(1)
    assert got == want, (got[:6], want[:6])
    return d


@cocotb.test()
async def test_autobaud_115200(dut):
    await autobaud_case(dut, 115200)


@cocotb.test()
async def test_autobaud_9600(dut):
    await autobaud_case(dut, 9600, reply=(0x5A,))


@cocotb.test()
async def test_autobaud_1m_odd(dut):
    """A rate that is not a whole number of cycles per bit: 50e6 / 1.03e6."""
    await autobaud_case(dut, 1.03e6)


@cocotb.test()
async def test_autobaud_fast(dut):
    """About 14 cycles per bit, near AB_MIN_PERIOD."""
    await autobaud_case(dut, fw.CLK_HZ / 14)


@cocotb.test()
async def test_autobaud_glitch(dut):
    """A lone falling edge times out. The next sync byte works."""
    await autobaud_case(dut, 115200, glitch=True)


@cocotb.test()
async def test_autobaud_below_min(dut):
    """About 11 cycles per bit, below AB_MIN_PERIOD: the start bit is late."""
    chip = await setup(dut, fw.autobaud())
    src = UartSource(dut.peer_rx, baud=fw.CLK_HZ / 11, bits=8)
    await chip.push([0x00, 0x100])
    await chip.set_run(1)
    await ClockCycles(dut.clk, 100)
    await src.write(bytes([0x55]))
    st = await wait_halt(chip)
    assert st["LATE"] == 1 and st["ILL"] == 0, st


# ------------------------------------------------- two engines, two protocols


@cocotb.test()
async def test_two_engines_uart_and_spi(dut):
    """Engine 0 sends UART while engine 1 clocks one SPI frame. The programs
    share NOW, the host port, and the pads, not pins. Each keeps the exact
    edges it would have alone, so the two run at once, not in turn."""
    sck_hz = 1e6
    half = round(fw.CLK_HZ / sck_hz / 2)
    chip = Chip(dut)
    await chip.start()
    dut.in_pins.value = 0xF
    await chip.load(fw.uart_tx(BAUD), eng=0)
    await chip.load(fw.spi_ctrl(sck_hz), eng=1)
    owners = [0b0001] * 14                       # every pin to engine 0
    for k in (fw.SPI_SCK, fw.SPI_MOSI, fw.SPI_CS_N - 2):
        owners[k] = 0b0010                       # the SPI lines to engine 1
    # Rule 4 says a pin the engine does not own halts with ILL. The assembler
    # knows each program's pins, so it checks this before the chip does.
    assert own.unowned(flatten(fw.uart_tx(BAUD)), owners, 0) == []
    assert own.unowned(flatten(fw.spi_ctrl(sck_hz)), owners, 1) == []
    await chip.config(owners, run_mask=0b0011)

    uart_data, spi_data = [0x55, 0xA3, 0x3C], [0xA5, 0x3C, 0x0F]
    await chip.push(uart_data + [0x100], eng=0)  # four words: no host service
    await chip.push(spi_data + [0x100], eng=1)
    sink = UartSink(dut.uart_tx, baud=BAUD, bits=8)
    bus = SpiBus.from_prefix(dut, "fw", cs_name="cs")
    peer = SpiSlaveLoopback(bus, SpiConfig(word_width=24, cpol=False, cpha=False,
                                           msb_first=True, cs_active_low=True))
    tr = Trace(dut).start()
    await chip.set_run(1)
    await ClockCycles(dut.clk, 40)
    assert (await chip.status(0))["RUNNING"], "engine 0 did not start"
    assert (await chip.status(1))["RUNNING"], "engine 1 did not start"
    st0 = await wait_halt(chip, eng=0)
    await chip.push([0x200], eng=1)              # stop the SPI program
    st1 = await wait_halt(chip, eng=1)
    tr.stop()
    assert_clean(st0)
    assert_clean(st1)
    assert list(await sink.read(len(uart_data))) == uart_data
    assert await peer.get_contents() == int.from_bytes(bytes(spi_data), "big")

    # UART edges: the same list as a lone run (test_uart_tx).
    i, f = fw.period(fw.CLK_HZ, BAUD)
    pfix = (i << 8) | f
    ue = tr.edges(fw.UART_TX_PIN)
    start = ue[1][0]
    want, prev = [], 1
    for k, lv in enumerate(uart_levels(uart_data)):
        if lv != prev:
            want.append((start + (k * pfix >> 8), lv))
        prev = lv
    assert ue[1:] == want

    # SPI edges: SCK high for half. Inside a byte the period is 2 * half. At a
    # byte boundary the next rise follows 3 * half later (spi_case).
    rises = [k for k, lv in tr.edges(fw.SPI_SCK) if lv == 1]
    falls = [k for k, lv in tr.edges(fw.SPI_SCK) if lv == 0]
    assert len(rises) == 24 and len(falls) == 24, (len(rises), len(falls))
    assert [y - x for x, y in zip(rises, falls)] == [half] * 24
    for byte in range(3):
        rs = rises[8 * byte:8 * byte + 8]
        assert [y - x for x, y in zip(rs, rs[1:])] == [2 * half] * 7, byte
    assert [rises[8] - rises[7], rises[16] - rises[15]] == [3 * half] * 2
    cs_falls = [k for k, lv in tr.edges(fw.SPI_CS_N) if lv == 0]
    assert rises[0] - cs_falls[0] == 2 * half

    # The SPI frame sits inside the UART frame, so neither waited for the
    # other. Engine 1 also holds its own FIFO state: three words to the host.
    assert ue[1][0] < rises[0] < ue[-1][0]
    assert (await chip.status(1))["FOUT"] == 3
    assert (await chip.status(0))["FOUT"] == 0
