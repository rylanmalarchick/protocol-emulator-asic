"""Tests for the label builder (prog.py) and the 16.8 period helper."""

import pytest

from protoemu import firmware, isa
from protoemu.prog import MEM_WORDS, Prog


def test_branch_offsets():
    p = Prog()
    p.label("top")
    p.emit(isa.nop())
    p.djnz(3, "top")          # pc 1 -> 0: offset -2
    p.bz(1, "end")            # pc 2 -> 4: offset +1
    p.emit(isa.nop())
    p.label("end")
    p.jmp("top")              # absolute 0
    assert p.words() == [isa.nop(), isa.djnz(3, -2), isa.bz(1, 1), isa.nop(), isa.jmp(0)]


def test_li_emits_two_words():
    p = Prog()
    p.emit(isa.li(2, 0xBEEF), isa.halt())
    assert p.words() == isa.li(2, 0xBEEF) + [isa.halt()]


def test_unknown_label():
    p = Prog()
    p.jmp("nowhere")
    with pytest.raises(ValueError, match="unknown label"):
        p.words()


def test_duplicate_label():
    p = Prog()
    p.label("a")
    with pytest.raises(ValueError, match="duplicate label"):
        p.label("a")


def test_branch_out_of_range():
    p = Prog()
    p.label("top")
    p.emit(*[isa.nop()] * 128)
    p.bnz(1, "top")           # offset -129
    with pytest.raises(ValueError, match="out of range"):
        p.words()


def test_program_too_large():
    p = Prog()
    p.emit(*[isa.nop()] * (MEM_WORDS + 1))
    with pytest.raises(ValueError, match="memory has 512"):
        p.words()


def test_period():
    # 60 MHz / 115200 = 520.8333...: 520 + 213/256 (round(0.8333 * 256) = 213).
    assert firmware.period(60_000_000, 115200) == (520, 213)
    assert firmware.period(60_000_000, 1_000_000) == (60, 0)
    with pytest.raises(ValueError):
        firmware.period(60_000_000, 900)     # 66666 cycles: over 16 bits


def test_spi_rejects_fast_sck():
    firmware.spi_ctrl(firmware.CLK_HZ / (2 * firmware.SPI_MIN_HALF))
    with pytest.raises(ValueError):
        firmware.spi_ctrl(firmware.CLK_HZ / (2 * (firmware.SPI_MIN_HALF - 1)))


def test_autobaud_builds():
    words = firmware.autobaud()
    assert 0 < len(words) <= 512
    assert all(0 <= w < 1 << 16 for w in words)
