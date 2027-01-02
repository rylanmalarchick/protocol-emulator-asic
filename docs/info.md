<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

**Status:** the ISA v0 engine RTL is in `src/`. The UART, SPI, and I2C
programs are in `sw/protoemu/firmware.py`. The instruction set is in
`docs/isa.md`.

## How it works

The chip is a programmable protocol emulator. A small engine runs a program
that drives and samples the protocol pins. UART, SPI, and I2C run as programs,
not as fixed hardware, so a new program adds a new protocol after fabrication.

Time is an operand in the instruction set. An output instruction names the
clock cycle at which a pin edge happens. A capture instruction records the
clock cycle at which an input edge arrives. A branch can test a captured value,
for example an I2C ACK bit, and pick the next part of the program.

An off-chip assembler turns a protocol description into a program. Before it
emits the program, it checks every timing requirement of the protocol, such as
setup time, hold time, and bit period, against the cycle counts of the
instructions.

Pin groups:

| Group | Pins | Use |
|---|---|---|
| Program load | `LOAD_CS_N`, `LOAD_SCK`, `LOAD_MOSI`, `LOAD_MISO` | SPI target port. The host writes the program and reads status. |
| Control | `RUN`, `STATUS` | `RUN` high starts the engine. `STATUS` reports the engine state. |
| Inputs | `IN0` to `IN3` | Sampled and timestamped protocol inputs, for example UART RX or SPI MISO. |
| Outputs | `OUT0` to `OUT5` | Driven protocol outputs, for example UART TX, SPI SCK, MOSI, and CS. |
| Bidirectional | `IO0` to `IO7` | Pins with program-controlled direction, for example I2C SDA and SCL as open-drain lines. |

The design runs from a 50 MHz clock. It has `N_ENG` engines (`N_ENG` = 2 in
`src/project.v`). Each engine runs a program from its own 512 x 16 SRAM
(IHP `RM_IHPSG13_1P_512x16_c2_bm_bist`), with its own FIFOs, compare units, and
capture units. Each output pin has a compare unit that changes the pin at a set
cycle. Each input pin has a capture unit that records the cycle of an edge.
Inputs go through a 2-flip-flop synchronizer.

Two protocols can therefore run at the same time. Every engine that the run
mask enables starts in the same cycle, so their cycle numbers and timestamps
agree. The host assigns pins with the CONFIG command (`0x20`): an engine that
drives a pin it does not own halts with `ILL`, and two owners on one `IO` pin
give an open-drain line that is low when either owner drives it low.
`docs/isa.md`, "Engines", gives the rules and the tests for each rule.

Timing sign-off covers all three corners: typical (1.2 V, 25 C), slow
(1.08 V, 125 C), and fast (1.32 V, -40 C). The instruction set counts clock
cycles, so the chip also runs at a lower clock: assemble the programs for
that clock.

### Firmware

`sw/protoemu/firmware.py` builds each program for a given clock and bit
rate. The host sends data and commands through the FIFO from the host
(`PUSH`) and reads results from the FIFO to the host (`POP`).

| Program | Pins | Rates tested in simulation |
|---|---|---|
| UART TX, 8N1 | TX = `IO3` | 115200 baud |
| UART RX, 8N1 | RX = `IN0` | 115200 baud, sender 3 percent fast or slow |
| SPI controller, mode 0 | SCK = `OUT1`, MOSI = `OUT2`, CS_N = `IO2`, MISO = `IN1` | 1 MHz, 2.5 MHz |
| I2C controller, clock stretching | SDA = `IO0`, SCL = `IO1` | 100 kHz, 400 kHz |
| Auto-baud UART | RX = `IN0`, TX = `IO3` | 9600, 115200, 1.03 M baud, 14 cycles per bit |
| 1-Wire controller | DQ = `IO4` | Standard speed, 70 us slots |

Auto-baud measures the bit period from a 0x55 sync byte on RX. Then it
sends the host bytes on TX at that period and pushes the measured value
(8 bit periods, in cycles) to the host. Bit periods from 13 to 8191 cycles
work: about 6.1 k baud to 3.8 M baud at 50 MHz.

A Lean theorem (`autobaud_reply` in `lean/ProtoEmu/Isa/Autobaud.lean`)
covers every rate in this range and every byte list. The program sends each
byte as an 8N1 frame at bit period `d / 8`, where `d` is the measured span
of 8 bit periods. Edge `k` of byte `j` comes at
`e0 + floor((10 + 10 j + k) * d / 8)`, with `e0` the first sync edge. No pin
action is late. The theorem is about the Lean ISA model. A cocotb test
compares that model with the RTL in every cycle. That comparison is a
simulation test, not a proof.

The timing units have proofs at the gate level too. `scripts/gen-net.sh`
converts the yosys netlists of the compare unit (`src/pe_cmp.v`) and the
capture unit (`src/pe_cap.v`) to Lean. For all 16-bit values, Lean proves that
a timed pin action fires in cycle `floor(T)` and that a capture unit keeps
the timestamp of the first edge after `ARM`. `scripts/net-cosim.py` checks
the generated models against iverilog on the RTL.

Two programs run at once on two engines.
`test_fw.test_two_engines_uart_and_spi` sends UART bytes on engine 0 while engine
1 clocks an SPI frame, and checks the exact edge cycles of both.
`sw/protoemu/owners.py` checks on the host that each program names only pins its
engine owns.

A line that idles high (UART TX, CS_N, SDA, SCL) is on an `IO` pin. The
chip releases every `IO` pin after reset, so an external pull-up holds the
line high until the program starts.

Each engine has two FIFOs. The FIFO to the host holds 4 words. The host must
keep at most 4 result words outstanding for that engine, or the chip drops a
result and sets `OVF`.

## How to test

1. Hold `RUN` low.
2. Write a program into the chip through the program-load SPI port (SPI
   mode 0, at most 6.25 MHz, command `0x02` WRITE). The RP2040 on the Tiny
   Tapeout demo board can act as the SPI host. `docs/isa.md`, "Host port",
   gives every command.
3. If you use more than one engine, send CONFIG (command `0x20`) with the output
   pin owner masks and the run mask. The reset value gives every pin to engine 0
   and runs only engine 0.
4. Connect the protocol pins to the target device, for example a USB-UART
   adapter on `IO3` (TX) and `IN0` (RX), with a pull-up on `IO3`.
5. Set `RUN` high. Each engine whose run-mask bit is 1 runs its program.
6. Check the traffic on the target device or with a logic analyzer.
7. Read an engine's flags and program counter with command `0x05` STATUS, or the
   flags of another engine with the engine field in the command byte (bits 7..6).

`test/test_fw.py` runs each program in simulation against independent
peer models (cocotbext-uart, cocotbext-spi, cocotbext-i2c).
`test/test_onewire.py` runs the 1-Wire program against a DS18B20 model in the
same file. That model checks each pulse against the datasheet limits.

## External hardware

None is required. For protocol tests, use any of these:

- A USB-UART adapter for UART.
- An SPI flash or SPI sensor PMOD for SPI.
- An I2C sensor PMOD, with pull-up resistors on `IO0` and `IO1`, for I2C.
- A DS18B20 temperature sensor, with a 4.7 kOhm pull-up resistor on `IO4`, for
  1-Wire.
