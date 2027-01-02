![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg) ![](../../workflows/formal/badge.svg) ![](../../workflows/lean/badge.svg)

# Programmable protocol emulator (ISA v0)

A Tiny Tapeout chip for the Jane Street protocol emulator competition. It
emulates low-speed protocols (UART, SPI, I2C) as programs, so a new program adds
a new protocol after fabrication.

The design is one 8 x 4 tile block on IHP 130 nm CMOS5L (`ihp-sg13cmos5l`), with
a 50 MHz clock, 12586 std cells, 1133 registers, and one 512 x 16 SRAM
(`RM_IHPSG13_1P_512x16_c2_bm_bist`).

## How it works

Time is an operand. An output instruction names the clock cycle at which a pin
edge happens. A capture instruction records the cycle at which an input edge
arrives. A branch tests a captured value and picks the next instruction. Each
output pin has a compare unit, each input pin a capture unit, and inputs pass a
2-flip-flop synchronizer.

The host port is an SPI target on `LOAD_CS_N`, `LOAD_SCK`, `LOAD_MOSI`, and
`LOAD_MISO`. It writes the program, pushes and pops data, and reads flags and
the program counter. `RUN` (`ui[3]`) starts the engine and `STATUS` (`uo[1]`)
reports it.

Protocol pins: `IN0`..`IN3` inputs, `OUT0`..`OUT5` outputs, `IO0`..`IO7`
bidirectional with program-controlled direction. `docs/info.md` is the datasheet
and gives the pin map. `docs/isa.md` is the instruction set contract: encodings,
cycle counts, host commands, and the proof targets.

An off-chip assembler in `sw/` builds programs and checks their timing before it
emits them. `sw/protoemu/firmware.py` holds the UART, SPI, I2C, and auto-baud
programs.

## Run the checks

```sh
verify                      # cocotb sim, pytest, SymbiYosys, Lean. Prints PASS, FAIL, or NO GATE
cd test && make -B          # cocotb RTL simulation only
make -C formal              # SymbiYosys jobs (formal/*.sby)
cd lean && lake build       # Lean models and proofs
scripts/harden-setup.sh     # once: PDK, venv, LibreLane image
scripts/harden.sh --fast    # RTL to GDS without Magic DRC (about 30 min). CI signs off
```

## Evidence

Every row names the checker. A simulation is a simulation. A proof is a proof.

| Claim | Checker | CI workflow |
|---|---|---|
| Each instruction matches its encoding, cycle count, and pin behaviour | cocotb: `test_isa` (12), `test_timing` (20), `test_host` (7) | `test.yaml` |
| The core obeys its instruction rules in every reachable state, with a free memory input so every instruction word is covered. The top keeps synchronizer depth, output mapping, `STATUS`, `LOAD_MISO` idle, and memory ownership | SymbiYosys `prove` (k-induction) and `cover`, `formal/core.sby` and `formal/top.sby`, on the `` `ifdef FORMAL `` blocks in the RTL | `formal.yaml` |
| RTL and the Lean ISA model agree in every cycle, on the protocol tests and 40 seeded random programs | cocotb `test_model` (6), through `protoemu-sim` | `test.yaml` |
| UART, SPI, and I2C programs meet their protocol timing with exact edge cycles | cocotb `test_fw` (19) against cocotbext-uart, cocotbext-spi, cocotbext-i2c | `test.yaml` |
| Auto-baud replies are valid frames at the measured rate, for every rate in range and every byte list | Lean `autobaud_reply` (`lean/ProtoEmu/Isa/Autobaud.lean`), checked against the RTL by a cocotb test | `lean.yaml`, `test.yaml` |
| For all 16-bit values, a timed pin action fires in cycle `floor(T)`, and a capture unit keeps the timestamp of the first edge after `ARM` | Lean `ProtoEmu.Net.PeCmpProps` and `PeCapProps`, on the yosys netlists of the two units (not the layout netlist), in the model that `scripts/gen-net.sh` and `scripts/yosys2lean.py` generate from `src/pe_cmp.v` and `src/pe_cap.v`. `verify` regenerates both files and fails on any diff | `lean.yaml`, `verify` |
| The Lean netlist models track the RTL on random inputs | `scripts/net-cosim.py 3000 1` | `test.yaml` |
| No Lean proof rests on `sorry`, `native_decide`, or a custom axiom | axiom audit of `ProtoEmu` on `lake build` | `lean.yaml` |
| Layout passes LVS, KLayout DRC, and the Tiny Tapeout precheck. Magic DRC is off: it reports false errors on the SRAM abstract (`src/config.json`) | LibreLane and `tt-gds-action` | `gds.yaml` |
| Gate-level netlist simulation passes | `gl_test` with the PDK cell models | `gds.yaml` |
| Timing meets at all three corners | `stats/metrics.csv` from the gds job | `gds.yaml` |

`docs/isa.md`, "Proof targets", lists G1 to G3 and what each covers. Not proved:
pad electrical timing.

## Timing and layout

From the gds job of the current build, at a 50 MHz clock.

| Corner | setup WS | hold WS |
|---|---|---|
| nom_slow_1p08V_125C | +0.789 ns | +0.637 ns |
| nom_typ_1p20V_25C | +8.146 ns | +0.306 ns |
| nom_fast_1p32V_m40C | +12.402 ns | +0.108 ns |

Setup and hold TNS and WNS are 0 at every corner. Worst IR drop is 0.17 mV, and
power is 5.02 mW. The die is 1724.16 x 710.64 um.

## Layout of this repo

| Path | Contents |
|---|---|
| `src/` | RTL |
| `test/` | cocotb testbench and tests |
| `formal/` | SymbiYosys jobs. Properties live in the RTL, in `` `ifdef FORMAL `` blocks |
| `lean/` | Lean ISA model, auto-baud proof, and netlist proofs |
| `sw/` | assembler, timing checker, firmware library, and their pytest suite |
| `docs/isa.md` | instruction set contract |
| `docs/info.md` | Tiny Tapeout datasheet |
