"""ISA v0 firmware: UART TX, UART RX, SPI controller, I2C controller,
auto-baud UART, 1-Wire controller.

Each function returns the program as a list of 16-bit words, for address 0.
The host talks to a program through the two FIFOs (docs/isa.md, "Host port").

Pins. A line that idles high is on an IO pin: after reset the engine
releases every IO pin, so an external pull-up holds the line high before the
program starts. OUT pins are low after reset.

| Program | Pins |
|---|---|
| uart_tx | TX = IO3 |
| uart_rx | RX = IN0 |
| spi_ctrl | SCK = OUT1, MOSI = OUT2, CS_N = IO2, MISO = IN1 |
| i2c_ctrl | SDA = IO0, SCL = IO1, open drain |
| autobaud | RX = IN0, TX = IO3 |
| onewire_ctrl | DQ = IO4, open drain |

Host words for each program are in its docstring.

FIFO underrun. When the FIFO from the host is empty, a program finishes the
current frame or bit, waits for a word with PULL, and then starts its
timeline again from NOW. So a slow host gives a longer idle time on the line,
never a late edge.
"""

from . import isa
from .isa import (ADD, AND, C_E, C_NE, C_NFE, FALL, HIGH, LOW, MOV, OR,
                  RELEASE, RISE, SHL, SHR, XOR)
from .prog import Prog

CLK_HZ = 50_000_000

UART_TX_PIN = 11      # IO3
UART_RX_PIN = 0       # IN0
SPI_SCK, SPI_MOSI, SPI_CS_N, SPI_MISO = 1, 2, 10, 1   # OUT1, OUT2, IO2, IN1
I2C_SDA, I2C_SCL = 8, 9                               # IO0, IO1

OW_DQ = 12                                            # IO4

RESYNC = 24           # cycles from TNOW to the first edge after an underrun


def period(clk_hz, rate_hz):
    """The 16.8 fixed-point period clk_hz / rate_hz as (integer, fraction)."""
    v = round(clk_hz * 256 / rate_hz)
    if not 0 < v < (1 << 24):
        raise ValueError(f"period {clk_hz}/{rate_hz} does not fit 16.8")
    return v >> 8, v & 0xFF


def _ldp(p, q, clk_hz, rate_hz, rx=1, ry=2):
    i, f = period(clk_hz, rate_hz)
    p.emit(isa.li(rx, i), isa.li(ry, f), isa.ldp(q, rx, ry))


def _fetch(p, reg=1):
    """Labels 'idle' and 'next', then 'disp' with the host word in reg.

    'idle' finishes the timeline (WAITT), waits for a word, and restarts T
    from NOW. 'next' takes a word that is already in the FIFO and keeps T.
    """
    p.label("idle")
    p.emit(isa.waitt(), isa.pull(reg), isa.tnow(), isa.dly(RESYNC))
    p.jmp("disp")
    p.label("next")
    p.emit(isa.pull(reg))
    p.label("disp")


def _loop(p):
    """Go to 'next' if the FIFO from the host has a word, else to 'idle'."""
    p.bf(C_NFE, "next")
    p.jmp("idle")


def uart_tx(baud, clk_hz=CLK_HZ):
    """UART 8N1 transmit on IO3.

    Host words: 0x00dd sends byte dd. A word with bit 8 set ends the program
    after the last stop bit. Bytes that are in the FIFO go back to back.
    """
    p = Prog()
    tx = UART_TX_PIN
    _ldp(p, 0, clk_hz, baud)                    # P0 = bit time
    p.emit(isa.li(7, 0x0100))
    p.emit(isa.pin(tx, HIGH), isa.tnow())       # idle high
    _fetch(p)
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 7, AND))
    p.bnz(2, "done")
    p.emit(isa.ldi(3, 8))
    p.emit(isa.pin(tx, LOW, at=True, d=True))   # start bit
    p.label("bit")
    p.emit(isa.put(1, tx, at=True, d=True))     # data, LSB first
    p.djnz(3, "bit")
    p.emit(isa.pin(tx, HIGH, at=True, d=True))  # stop bit
    _loop(p)
    p.label("done")
    p.emit(isa.waitt(), isa.halt())
    return p.words()


def uart_rx(baud, clk_hz=CLK_HZ):
    """UART 8N1 receive on IN0.

    Host words: one word N >= 1, the number of bytes. The program pushes one
    word per byte: 0x00dd, or 0x01dd if the stop bit is 0. Then it halts.

    WAITE puts T on the start edge, so every sample point follows the
    sender's clock. The capture unit is off during a frame, so the falling
    edges inside the frame do not set M.
    """
    p = Prog()
    rx = UART_RX_PIN
    _ldp(p, 0, clk_hz, baud)                    # P0 = bit time
    _ldp(p, 1, clk_hz, baud / 1.5)              # P1 = 1.5 bit times
    p.emit(isa.li(7, 8), isa.li(5, 0x0100))
    p.emit(isa.li(4, isa.cfg(rx, FALL)))
    p.emit(isa.arm(4), isa.pull(6))
    p.label("wait")
    p.emit(isa.tnow(), isa.dly(4000), isa.waite(1, rx, t=True))
    p.bf(C_NE, "wait")                          # timeout: wait again
    p.emit(isa.arm(0))                          # IN0 capture off
    p.emit(isa.dlyp(1), isa.ldi(3, 8))          # T = middle of bit 0
    p.label("bit")
    p.emit(isa.get(1, rx, at=True, d=True))     # LSB first, into r1[15:8]
    p.djnz(3, "bit")
    p.emit(isa.alu(2, 2, XOR), isa.get(2, rx, at=True, msb=True))   # stop bit
    p.emit(isa.arm(4))                          # IN0 capture on
    p.emit(isa.alu(1, 7, SHR))
    p.bnz(2, "ok")
    p.emit(isa.alu(1, 5, OR))                   # framing error
    p.label("ok")
    p.emit(isa.push(1))
    p.djnz(6, "wait")
    p.emit(isa.halt())
    return p.words()


# Smallest SCK half period in cycles. Byte-to-byte path, from the last SCK
# rise r of a byte: GET ends at r + S + 1 = r + 3. Then PIN (fall), DJNZ,
# PUSH, BF (taken, 2), PULL, ALU, ALU, BZ (taken, 2), BNZ (taken, 2), DLYP,
# ALU, ALU, LDI: the next MOSI PUT issues at r + 19 and fires at r + 2 * half.
# It needs r + 2 * half >= r + 19 + L, so half >= 10. test_fw.test_spi_max
# runs at half = 10.
SPI_MIN_HALF = 10


def spi_ctrl(sck_hz, clk_hz=CLK_HZ):
    """SPI controller, mode 0, MSB first, full duplex.

    Host words: 0x00dd sends byte dd and pushes the byte read on MISO. CS_N
    goes low before the first byte of a frame. 0x0100 ends the frame: CS_N
    goes high. 0x0200 halts. SCK has a 50 percent duty cycle at sck_hz.
    """
    half = round(clk_hz / sck_hz / 2)
    if half < SPI_MIN_HALF:
        raise ValueError(f"SCK half period {half} cycles is below {SPI_MIN_HALF}")
    p = Prog()
    p.emit(isa.li(1, half), isa.ldp(0, 1, 0))  # P0 = half period
    p.emit(isa.li(6, 8))
    p.emit(isa.pin(SPI_CS_N, HIGH), isa.tnow())
    _fetch(p)
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 6, SHR))
    p.bz(2, "xbyte")
    p.emit(isa.addi(2, -1))
    p.bz(2, "endf")
    p.emit(isa.waitt(), isa.halt())             # 0x0200
    p.label("endf")                             # 0x0100
    p.bz(5, "endf2")
    p.emit(isa.dlyp(0), isa.pin(SPI_CS_N, HIGH, at=True, d=True))
    p.emit(isa.alu(5, 5, XOR))
    p.label("endf2")
    _loop(p)
    p.label("xbyte")
    p.bnz(5, "cont")
    p.emit(isa.pin(SPI_CS_N, LOW, at=True))     # CS_N low, first bit half a period later
    p.emit(isa.ldi(5, 1))
    p.label("cont")
    p.emit(isa.dlyp(0))
    p.emit(isa.alu(1, 6, SHL), isa.alu(4, 4, XOR), isa.ldi(3, 8))
    p.label("bit")
    p.emit(isa.put(1, SPI_MOSI, at=True, msb=True))     # MOSI at T
    p.emit(isa.dlyp(0), isa.pin(SPI_SCK, HIGH, at=True))   # SCK rises
    p.emit(isa.get(4, SPI_MISO, at=True, msb=True, d=True))  # MISO at the rise
    p.emit(isa.pin(SPI_SCK, LOW, at=True))      # SCK falls
    p.djnz(3, "bit")
    p.emit(isa.push(4))
    _loop(p)
    return p.words()


I2C_TMO = 4000        # cycles a target may stretch SCL before the program stops


def i2c_ctrl(scl_hz, clk_hz=CLK_HZ):
    """I2C controller with clock stretching. SDA = IO0, SCL = IO1.

    Host words:
      0x00dd  write byte dd. On a NACK, push 0x01dd.
      0x01dd  START (a repeated START if the bus is active), then write dd.
      0x0200  read a byte and send ACK. Push the byte.
      0x0201  read a byte and send NACK. Push the byte.
      0x0300  STOP, then halt.
    If a target holds SCL low for more than I2C_TMO cycles, the program
    releases both lines, pushes 0x0400, and halts.

    SCL is low for 55 percent of the period and high for 45 percent. After
    each SCL release, WAITE puts T on the cycle that SCL is high, so a target
    that stretches the clock moves the rest of the timeline with it.
    """
    per = round(clk_hz / scl_hz)
    lo = -(-per * 11 // 20)
    hi = per - lo
    hl = lo // 2          # SDA changes this long after SCL falls
    hh = hi // 2          # sample point after SCL rises
    sda, scl = I2C_SDA, I2C_SCL
    p = Prog()
    n = [0]

    def rise():
        """Release SCL at T and wait until it is high. Then T = the rise."""
        n[0] += 1
        ok = f"r{n[0]}"
        p.emit(isa.pin(scl, RELEASE, at=True), isa.dly(I2C_TMO), isa.waite(0, scl, t=True))
        p.bf(C_E, ok)
        p.jmp("tmo")
        p.label(ok)

    def fall():
        p.emit(isa.pin(scl, LOW, at=True), isa.dly(hl))

    p.emit(isa.li(6, 8), isa.li(7, 0x80))
    p.emit(isa.li(2, isa.cfg(scl, RISE)), isa.arm(2), isa.tnow())
    _fetch(p)
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 6, SHR))
    p.bz(2, "wr")
    p.emit(isa.addi(2, -1))
    p.bz(2, "st")
    p.emit(isa.addi(2, -1))
    p.bz(2, "rd")
    # 0x0300: STOP.
    p.bz(5, "end")
    p.emit(isa.pin(sda, LOW, at=True), isa.dly(lo - hl))
    rise()
    p.emit(isa.dly(hi), isa.pin(sda, RELEASE, at=True), isa.dly(lo))
    p.label("end")
    p.emit(isa.waitt(), isa.halt())

    # 0x01dd: START or repeated START, then write.
    p.label("st")
    p.bnz(5, "rst")
    p.emit(isa.dly(lo))                         # bus free time
    p.jmp("sta")
    p.label("rst")
    p.emit(isa.pin(sda, RELEASE, at=True), isa.dly(lo - hl))
    rise()
    p.emit(isa.dly(lo))                         # START setup time
    p.label("sta")
    p.emit(isa.pin(sda, LOW, at=True), isa.dly(hi))
    fall()
    p.emit(isa.ldi(5, 1))

    # 0x00dd: write 8 bits, MSB first, then read ACK.
    p.label("wr")
    p.emit(isa.ldi(3, 8), isa.alu(4, 1, MOV))
    p.label("wbit")
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 7, AND))
    p.bz(2, "w0")
    p.emit(isa.pin(sda, RELEASE, at=True))
    p.jmp("w1")
    p.label("w0")
    p.emit(isa.pin(sda, LOW, at=True))
    p.label("w1")
    p.emit(isa.alu(1, 1, ADD), isa.dly(lo - hl))
    rise()
    p.emit(isa.dly(hi))
    fall()
    p.djnz(3, "wbit")
    p.emit(isa.pin(sda, RELEASE, at=True), isa.dly(lo - hl))
    rise()
    p.emit(isa.dly(hh), isa.alu(2, 2, XOR), isa.get(2, sda, at=True, msb=True))
    p.emit(isa.dly(hi - hh))
    fall()
    p.bz(2, "wdone")
    p.emit(isa.ldi(4, 1, high=True), isa.push(4))   # NACK: 0x01dd
    p.label("wdone")
    _loop(p)

    # 0x020a: read 8 bits, MSB first, then send ACK (a = 0) or NACK (a = 1).
    p.label("rd")
    p.emit(isa.alu(4, 1, MOV), isa.pin(sda, RELEASE, at=True))
    p.emit(isa.alu(1, 1, XOR), isa.ldi(3, 8))
    p.label("rbit")
    p.emit(isa.dly(lo - hl))
    rise()
    p.emit(isa.dly(hh), isa.get(1, sda, at=True, msb=True), isa.dly(hi - hh))
    fall()
    p.djnz(3, "rbit")
    p.emit(isa.li(2, 1), isa.alu(2, 4, AND))
    p.bnz(2, "nack")
    p.emit(isa.pin(sda, LOW, at=True))
    p.jmp("ack9")
    p.label("nack")
    p.emit(isa.pin(sda, RELEASE, at=True))
    p.label("ack9")
    p.emit(isa.dly(lo - hl))
    rise()
    p.emit(isa.dly(hi))
    fall()
    p.emit(isa.push(1))
    _loop(p)

    p.label("tmo")
    p.emit(isa.pin(scl, RELEASE), isa.pin(sda, RELEASE))
    p.emit(isa.li(2, 0x0400), isa.push(2), isa.halt())
    return p.words()


# Auto-baud bit period range, in cycles. AB_MAX_PERIOD: 8 periods must fit
# in a 16-bit timestamp difference.
# AB_MIN_PERIOD: the last sync edge e4 reaches the engine at e4 + S, so its
# WAITE ends at e4 + 3. Then BF, DJNZ, ARM, ALU, PUSH, LDI, ALU, LDI, ALU,
# LDI, ALU, LDP, TCAP, DLYP, DLYP, BF (taken, 2), PULL, ALU, ALU, BNZ, LDI:
# the start bit PIN issues at e4 + 25 and needs floor(T) >= e4 + 26, with
# T = e4 + 2 * P0. So P0 >= 13. The bit loop needs P0 >= 3 and the stop to
# start path P0 >= 9.
AB_MAX_PERIOD = 8191
AB_MIN_PERIOD = 13
AB_EDGE_TIMEOUT = 20000   # cycles from one sync edge to the next, at most


def autobaud():
    """Auto-baud UART: measure the bit period from a 0x55 sync byte on IN0,
    then send UART 8N1 on IO3 at the measured period.

    The sync byte 0x55 has falling edges at s, s + 2p, s + 4p, s + 6p, and
    s + 8p (start bit, then bits 1, 3, 5, 7). The program takes the five
    timestamps and sets P0 = (t4 - t0) / 8 in 16.8 fixed point. This is
    exact: (t4 - t0) / 8 has 3 fraction bits.

    The program pushes d = t4 - t0 (8 bit periods) to the host. Then it
    sends the host words as in uart_tx: 0x00dd sends byte dd, a word with
    bit 8 set ends the program. The first start bit begins at t0 + 10 * P0,
    the end of the sync byte's stop bit, if a host word is in the FIFO then.

    If the next falling edge does not come within AB_EDGE_TIMEOUT cycles,
    the program waits for a new sync byte. Bit periods from AB_MIN_PERIOD
    to AB_MAX_PERIOD cycles work.
    """
    p = Prog()
    rx, tx = UART_RX_PIN, UART_TX_PIN
    p.emit(isa.li(6, isa.cfg(rx, FALL)), isa.li(5, AB_EDGE_TIMEOUT), isa.li(7, 0x0100))
    p.emit(isa.pin(tx, HIGH), isa.arm(6))       # idle high, capture falls
    p.label("sync")
    p.emit(isa.tnow(), isa.dly(4000), isa.waite(1, rx))
    p.bf(C_NE, "sync")                          # timeout: wait again
    p.emit(isa.ldi(3, 4))
    p.label("edge")
    p.emit(isa.tcap(), isa.dlyr(5), isa.waite(2, rx))
    p.bf(C_NE, "sync")                          # lost sync: start again
    p.djnz(3, "edge")
    p.emit(isa.arm(0))                          # IN0 capture off
    p.emit(isa.alu(2, 1, isa.SUB), isa.push(2))  # r2 = d = t4 - t0
    p.emit(isa.ldi(4, 7), isa.alu(4, 2, isa.AND))   # r4 = d & 7
    p.emit(isa.ldi(3, 5), isa.alu(4, 3, SHL))       # fraction = (d & 7) << 5
    p.emit(isa.ldi(3, 3), isa.alu(2, 3, SHR))       # integer = d >> 3
    p.emit(isa.ldp(0, 2, 4))
    p.emit(isa.tcap(), isa.dlyp(0), isa.dlyp(0))    # T = t4 + 2 * P0
    p.bf(C_NFE, "next")
    p.jmp("idle")
    _fetch(p)
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 7, AND))
    p.bnz(2, "done")
    p.emit(isa.ldi(3, 8))
    p.emit(isa.pin(tx, LOW, at=True, d=True))   # start bit
    p.label("bit")
    p.emit(isa.put(1, tx, at=True, d=True))     # data, LSB first
    p.djnz(3, "bit")
    p.emit(isa.pin(tx, HIGH, at=True, d=True))  # stop bit
    _loop(p)
    p.label("done")
    p.emit(isa.waitt(), isa.halt())
    return p.words()


# 1-Wire standard speed, in microseconds. The limits are in the DS18B20
# datasheet, "AC electrical characteristics"; the slot times are in Maxim
# application note 126, with one change: the note samples a read slot at
# 15 us, which is the tRDV limit, and this program samples at 13 us.
OW_RESET_LOW = 480        # tRSTL >= 480
OW_PRESENCE = 70          # release to presence sample: tPDHIGH is 15 to 60
OW_IDLE_CHECK = 390       # presence sample to idle sample, 460 after release
OW_RESET_TAIL = 20        # idle sample to the next slot: tRSTH >= 480 in all
OW_SLOT = 70              # slot start to slot start
OW_LOW1 = 6               # write 1 and read: low time, 1 to 15
OW_LOW0 = 60              # write 0: low time, 60 to 120
OW_SAMPLE = 13            # read: slot start to sample, tRDV <= 15


def onewire_ctrl(clk_hz=CLK_HZ):
    """1-Wire controller, standard speed. DQ = IO4, open drain.

    Host words:
      0x00dd  write byte dd, LSB first.
      0x0100  reset. Push 0x0101 if a device answers, 0x0103 if no device
              answers, 0x0100 if the line stays low (short to ground).
      0x0200  read a byte, LSB first. Push 0x00dd.
      0x0300  halt after the current slot ends.

    Reset pushes 0x0100 | (p << 1) | q. p is the line at 70 us after the
    release (0: presence pulse). q is the line at 460 us (1: idle again).
    Slots of words that are in the FIFO follow each other at 70 us.
    """
    def us(t):
        return round(t * clk_hz / 1e6)

    if us(OW_PRESENCE) >= 1 << 12 or us(OW_RESET_LOW + OW_PRESENCE) >= 1 << 15:
        raise ValueError(f"clock {clk_hz} Hz is too fast for the 1-Wire delays")
    p = Prog()
    dq = OW_DQ
    p.emit(isa.li(5, us(OW_RESET_LOW)), isa.li(6, us(OW_IDLE_CHECK)))
    p.emit(isa.ldi(4, 1), isa.ldi(7, 8), isa.tnow())
    _fetch(p)
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 7, SHR))
    p.bz(2, "wr")
    p.emit(isa.addi(2, -1))
    p.bz(2, "rst")
    p.emit(isa.addi(2, -1))
    p.bz(2, "rd")
    p.emit(isa.waitt(), isa.halt())             # 0x0300

    p.label("rst")                              # 0x0100
    p.emit(isa.pin(dq, LOW, at=True), isa.dlyr(5))
    p.emit(isa.pin(dq, RELEASE, at=True), isa.dly(us(OW_PRESENCE)))
    p.emit(isa.alu(1, 1, XOR), isa.get(1, dq, at=True, msb=True))
    p.emit(isa.dlyr(6), isa.get(1, dq, at=True, msb=True))
    p.emit(isa.dly(us(OW_RESET_TAIL)))
    p.emit(isa.ldi(1, 1, high=True), isa.push(1))
    _loop(p)

    p.label("wr")                               # 0x00dd
    p.emit(isa.ldi(3, 8))
    p.label("wbit")
    p.emit(isa.pin(dq, LOW, at=True))
    p.emit(isa.alu(2, 1, MOV), isa.alu(2, 4, AND))
    p.bz(2, "w0")
    p.emit(isa.dly(us(OW_LOW1)), isa.pin(dq, RELEASE, at=True))
    p.emit(isa.dly(us(OW_SLOT) - us(OW_LOW1)))
    p.jmp("wnext")
    p.label("w0")
    p.emit(isa.dly(us(OW_LOW0)), isa.pin(dq, RELEASE, at=True))
    p.emit(isa.dly(us(OW_SLOT) - us(OW_LOW0)))
    p.label("wnext")
    p.emit(isa.alu(1, 4, SHR))
    p.djnz(3, "wbit")
    _loop(p)

    p.label("rd")                               # 0x0200
    p.emit(isa.ldi(3, 8))
    p.label("rbit")
    p.emit(isa.pin(dq, LOW, at=True), isa.dly(us(OW_LOW1)))
    p.emit(isa.pin(dq, RELEASE, at=True), isa.dly(us(OW_SAMPLE) - us(OW_LOW1)))
    p.emit(isa.get(1, dq, at=True), isa.dly(us(OW_SLOT) - us(OW_SAMPLE)))
    p.djnz(3, "rbit")
    p.emit(isa.alu(1, 7, SHR), isa.push(1))
    _loop(p)
    return p.words()
