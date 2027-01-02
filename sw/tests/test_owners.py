"""Tests for the pin ownership check (protoemu/owners.py)."""

from protoemu import isa, owners


def words(*ws):
    return [w for w in ws if isinstance(w, int)]


def test_out_index_matches_core():
    assert [owners.out_index(p) for p in isa.OUT] == [0, 1, 2, 3, 4, 5]
    assert [owners.out_index(p) for p in isa.IO] == [6, 7, 8, 9, 10, 11, 12, 13]


def test_out_pins_reads_pin_and_put():
    prog = [isa.tnow(), isa.pin(isa.IO[3], isa.HIGH), isa.put(1, isa.OUT[2]), isa.halt()]
    assert owners.out_pins(prog) == [2, 9]          # OUT2, IO3


def test_input_instructions_need_no_owner():
    prog = [isa.get(1, isa.IN[0]), isa.waite(2, isa.IO[0], t=True), isa.halt()]
    assert owners.out_pins(prog) == []


def test_unowned_reports_the_engine_that_stops():
    prog = [isa.pin(isa.IO[3], isa.LOW), isa.halt()]
    own = [0b0001] * 14
    assert owners.unowned(prog, own, 0) == []       # engine 0 owns every pin
    assert owners.unowned(prog, own, 1) == [9]      # engine 1 owns nothing


def test_owned_after_config():
    prog = [isa.pin(isa.IO[3], isa.LOW), isa.halt()]
    own = [0b0001] * 14
    own[9] = 0b0010
    assert owners.unowned(prog, own, 1) == []
    assert owners.unowned(prog, own, 0) == [9]      # engine 0 lost IO3


def test_missing_owner_entry_counts_as_unowned():
    assert owners.unowned([isa.pin(8, isa.LOW)], [0b0001] * 6, 0) == [6]


def test_firmware_programs_are_covered_by_their_own_pins():
    from protoemu import firmware as fw

    uart = list(fw.uart_tx(115200))
    spi = list(fw.spi_ctrl(1e6))
    io3, pins = owners.out_pins(uart), owners.out_pins(spi)
    assert io3 == [owners.out_index(fw.UART_TX_PIN)]
    own = [0b0010] * 14                 # every pin to engine 1
    own[owners.out_index(fw.UART_TX_PIN)] = 0b0001
    assert owners.unowned(spi, own, 1) == []
    assert owners.unowned(uart, own, 0) == []
