# ISA v0

This document is the contract between the chip side (RTL) and the program
side (assembler, timing checker, firmware). A change to this document needs a
PR that the owner approves. See `AGENTS.md`, "ISA contract".

Until the Lean model of v0 exists, this document is the specification. After
it exists, the Lean `exec` function is the specification, and this document
describes it.

## Design rules

| Rule | Statement |
|---|---|
| P1 | Total semantics. Every 16-bit word has a defined meaning. An undefined encoding, a set reserved bit, or a bad pin index halts the engine and sets `ILL`. |
| P2 | Fixed cycle counts. The only variable waits are the stalls listed in [Cycle counts](#cycle-counts). Each one is a function of the program and the input pins only. |
| P3 | No hidden shared state. The engine reads only its own state, `NOW`, the input pin levels, and the FIFO from the host. |
| P4 | One source of truth. The RTL is proved against the specification. The assembler encodes from the same table. |
| P5 | Timed actions. A timed action fires at `max(c + L, floor(T))`, where `c` is the cycle the engine loads the compare unit. If `floor(T) < c + L`, the action fires late and sets `LATE`. The timing checker shows that an accepted program never sets `LATE`. |

## Constants

| Name | Value | Meaning |
|---|---|---|
| `S` | 2 | Input synchronizer depth in cycles. |
| `L` | 1 | Cycles from loading a compare unit to the earliest pin change. |
| `N_ENG` | 2 | Number of engines. See [Engines](#engines). |
| Clock | 50 MHz | One cycle is 20 ns. |

The cocotb tests assert `S` and `L` exactly. A change to either value is a
change to this document.

### Cycles and pin levels

Cycle `c` is the clock cycle in which `NOW` = `c` mod 2^16.

1. Output: a pin change at cycle `f` means that the pad has the new level
   during cycle `f`. The output register loads the level at the end of cycle
   `f - 1`.
2. Input: the bus level at cycle `t` is the level that the first synchronizer
   flip-flop samples at the end of cycle `t`. The engine sees that level
   during cycle `t + S`.

## Machine state

Global:

| Name | Width | Meaning |
|---|---|---|
| `NOW` | 16 | Cycle counter. Increments every cycle and wraps. |

Engine (each engine has its own copy):

| Name | Width | Meaning |
|---|---|---|
| `pc` | 9 | Program counter. |
| `r0` | 16 | Reads 0. Writes are discarded. |
| `r1` to `r7` | 16 | General registers. |
| `T` | 16.8 | Timeline cursor: 16 integer bits, 8 fraction bits. Timed actions use `floor(T)`. |
| `P0` to `P3` | 16.8 | Period registers. Same format as `T`. |
| `CAP` | 16 | Timestamp of the last captured edge. |
| Memory | 512 x 16 | Program and data. |
| Flags | 1 each | `E` edge seen, `A` abort pin fired, `LATE`, `OVF` FIFO overflow, `M` missed edge, `ILL` illegal instruction. |
| `FE` | 1 | Status, not a flag: the FIFO from the host is empty. |

Per output pin: one compare unit. Per input pin: one capture unit. See
[Compare units](#compare-units) and [Capture units](#capture-units).

### Time arithmetic

`NOW` and `floor(T)` are 16-bit values. Every comparison between them uses
the signed 16-bit difference `d(a, b) = (a - b) mod 2^16`, read as a signed
number. "`a` is before `b`" means `d(a, b) < 0`. The assembler checks that
every timed action and every wait targets a time less than 2^15 cycles from
the cycle it issues. This makes the wrap safe.

## Pins

Pin index field `pppp`:

| Index | Output pin | Input pin |
|---|---|---|
| 0 to 3 | `OUT0` to `OUT3` (`uo[2..5]`) | `IN0` to `IN3` (`ui[4..7]`) |
| 4, 5 | `OUT4`, `OUT5` (`uo[6..7]`) | none |
| 6, 7 | none | none |
| 8 to 15 | `IO0` to `IO7` (`uio[0..7]`) | `IO0` to `IO7` (`uio[0..7]`) |

An instruction that names "none" halts with `ILL`. A `PIN` or `PUT` on an
output pin that the engine does not own halts with `ILL` (see
[Engines](#engines)).

After reset, every `OUT` pin is low and every `IO` pin is released.

An `IO` pin drives `uio_out` and enables `uio_oe` when the engine drives it
low or high. The `release` action disables `uio_oe`. A pin that is only
driven low or released acts as an open-drain line. `release` on an `OUT`
pin halts with `ILL`.


## Compare units

Each output pin has one compare unit. A compare unit holds at most one
pending action: a fire cycle and a level (low, high, release, or toggle).

1. A timed action (`@` = 1) loads the compare unit with fire cycle
   `max(c + L, floor(T))`. `c` is the cycle of the load.
2. An immediate action (`@` = 0) loads the compare unit with fire cycle
   `c + L`.
3. The pin has the new level from the fire cycle on. `toggle` drives the
   inverse of the last level the compare unit drove (low or high). Before
   the first drive, that level is low.
4. If the compare unit has a pending action with a fire cycle after `c`, the
   engine stalls until the fire cycle. Then it loads the unit. So two
   changes on one pin are at least 1 cycle apart.
5. Two compare units with the same fire cycle change their pins in the same
   cycle. This gives an atomic change on more than one pin.

After the load, the engine continues with the next instruction. It does not
wait for the fire cycle.

## Capture units

Each input pin has one capture unit. It holds an edge mode (rise, fall, or
any), an enable bit, a `seen` bit, and a 16-bit timestamp.

1. `ARM rX` sets the mode and the enable bit of one capture unit and clears
   its `seen` bit.
2. When the unit is enabled, `seen` is 0, and a matching edge reaches the
   synchronizer output, the unit sets `seen` and stores the timestamp. The
   timestamp is the bus cycle of the edge: the synchronizer output cycle
   minus `S`.
3. When `seen` is 1 and another matching edge arrives, the unit keeps the
   first timestamp and sets the `M` flag.
4. `WAITE` on the pin reads the timestamp and clears `seen`. The unit stays
   enabled with the same mode.
5. `WAITE` also sees a matching edge in the cycle that the edge reaches the
   synchronizer output. Then `WAITE` takes that edge, and `seen` stays 0.
6. If `seen` is 1 and a matching edge reaches the synchronizer output in the
   cycle that `WAITE` reads the unit, `WAITE` takes the stored timestamp.
   The unit stores the new edge and `seen` stays 1. `M` does not change.

An edge that arrives before `WAITE` issues is not lost. `WAITE` finds `seen`
set and completes without a stall.

## Abort pin

The engine has one abort setting: an input pin index, an edge (rise, fall,
or any), and an enable bit. `ABRT rX` loads it. While it is enabled, `WAITE`
also ends when the abort pin sees its edge. The abort pin has its own edge
detector. It does not use a capture unit. Timed actions do not check the
abort pin.

## Host port

The host port is an SPI target on `LOAD_CS_N` (`ui[0]`), `LOAD_SCK`
(`ui[1]`), `LOAD_MOSI` (`ui[2]`), and `LOAD_MISO` (`uo[0]`).

1. SPI mode 0: the host samples `LOAD_MISO` and the chip samples `LOAD_MOSI`
   on the rising edge of `LOAD_SCK`. Bytes are MSB first.
2. Each `LOAD_SCK` high time and low time is at least 4 cycles. At 50 MHz,
   `LOAD_SCK` is at most 6.25 MHz. `LOAD_CS_N` falls at least 4 cycles
   before the first rising edge of `LOAD_SCK`, rises at least 4 cycles
   after the last falling edge, and stays high for at least 4 cycles
   between frames.
3. `LOAD_CS_N` low starts a frame. The first byte is the command. A frame
   ends when `LOAD_CS_N` goes high. A partial byte at the end is discarded.
4. `LOAD_MISO` is 0 outside a frame and during the command and address
   bytes.
5. Words go high byte first.

6. Command byte bits 7..6 select the engine (0 to `N_ENG` - 1). Bits 5..0
   select the operation. WRITE, READ, STATUS, PUSH, and POP act on the
   memory, FIFOs, and state of the selected engine. Engine 0 uses the
   command values in the table. Engine `e` uses the value plus `0x40 * e`.

| Command | Bytes from the host | Bytes to the host | Operation |
|---|---|---|---|
| `0x02` WRITE | `a_hi`, `a_lo`, then 2 bytes per word | none | Write words to memory from word address `a` (`a[8:0]`). The address increments after each word and wraps at 512. Ignored while the engine runs. |
| `0x03` READ | `a_hi`, `a_lo`, 1 dummy byte | 2 bytes per word, after the dummy byte | Read words from memory from word address `a`. The address increments after each word. Returns 0 while the engine runs. |
| `0x05` STATUS | none | 4 bytes | Byte 0: `RUNNING`, `HALTED`, `ILL`, `LATE`, `OVF`, `M`, `E`, `A` (bit 7 to bit 0). Byte 1: bits 7..5 words in the FIFO from the host, bits 4..2 words in the FIFO to the host, bits 1..0 are 0. Bytes 2 and 3: `pc`, zero-extended to 16 bits. |
| `0x10` PUSH | 2 bytes per word | none | Put each word into the FIFO from the host. A word that arrives when the FIFO is full is dropped. |
| `0x11` POP | 1 dummy byte | 2 bytes per word, after the dummy byte | Take words from the FIFO to the host. The port takes a word from the FIFO when the host has clocked its high byte. A frame that ends before that leaves the word in the FIFO. If the FIFO is empty, the word is 0 and the FIFO does not change. |
| `0x20` CONFIG | bytes of the configuration word, high byte first | none | Shift each byte into the 64-bit configuration word (see [Engines](#engines)). Only the value `0x20` (engine field 0) acts. Send it before `RUN`. |

Any other command byte: the port ignores the rest of the frame.

Each engine has two FIFOs. Each FIFO holds 4 words of 16 bits. Reset clears
the FIFOs. `RUN` does
not clear them, so the host can fill the FIFO from the host before `RUN`.

## Run control

`RUN` is `ui[3]`. It goes through an `S`-stage synchronizer.

Each step below applies to each engine whose run-mask bit is 1 (see
[Engines](#engines)). An engine with run-mask bit 0 does not start.

1. When the synchronized `RUN` goes from 0 to 1, the engine starts. It sets
   `pc`, `r1` to `r7`, `T`, `P0` to `P3`, `CAP`, and every flag to 0. It
   clears every compare unit, every capture unit, and the abort setting.
   Every `OUT` pin goes low and every `IO` pin is released. The instruction
   at address 0 issues 2 cycles after the cycle in which the synchronized
   `RUN` is first 1.
2. The engine runs until `HALT`, an illegal instruction, or `RUN` low.
3. When the synchronized `RUN` is 0, the engine stops. The pins keep their
   levels. Pending compare actions are dropped. `pc` and the flags keep
   their values, so the host can read them with STATUS.
4. After `HALT` or an illegal instruction, the engine is halted. The
   compare units keep running. `RUN` must go low and then high again to
   restart.

`STATUS` (`uo[1]`) is 1 while any engine runs: synchronized `RUN` is 1, the
engine's run-mask bit is 1, and the engine is not halted.

`rst_n` low resets every register. Every `OUT` pin is low and every `IO` pin
is released.

## Instruction encoding

Bit 15 is on the left. `xxx`, `yyy`: register index. `pppp`: pin index.
`qq`: period register index. `-`: reserved, must be 0.

| Op | Mnemonic | Encoding | Operation |
|---|---|---|---|
| 0 | `SYS` | `0000 ssss -xxx yyy-` | See [SYS sub-operations](#sys-sub-operations). |
| 1 | `DLY imm12` | `0001 iiii iiii iiii` | `T <- T + imm12` (integer part, unsigned). |
| 2 | `DLYR rX` | `0010 xxx- ---- ----` | `T <- T + rX` (integer part, unsigned). |
| 3 | `PIN` | `0011 @aa- -dqq pppp` | Action `aa` on pin `p`: 00 low, 01 high, 10 release, 11 toggle. |
| 4 | `PUT` | `0100 @xxx mdqq pppp` | Drive one bit of `rX` on pin `p`, then shift `rX`. |
| 5 | `GET` | `0101 @xxx mdqq pppp` | Sample pin `p`, then shift the bit into `rX`. |
| 6 | `WAITE` | `0110 txxx ---- pppp` | Wait for the capture unit of pin `p`, the abort pin, or `floor(T)`. |
| 7 | `LDI` | `0111 xxxh iiii iiii` | Load one byte of `rX`. `h` = 1: bits 15..8. `h` = 0: bits 7..0. The other byte is kept. |
| 8 | `ALU` | `1000 xxxy yyff f---` | `rX <- rX op rY`. `fff`: add, sub, and, or, xor, shl, shr, mov. `shl` and `shr` shift by `rY[3:0]`. |
| 9 | `ADDI` | `1001 xxxi iiii iiii` | `rX <- rX + simm9`. |
| A | `BZ` / `BNZ` | `1010 nxxx oooo oooo` | Branch if `rX == 0` (`n` = 0) or `rX != 0` (`n` = 1). |
| B | `BF` | `1011 ccc- oooo oooo` | Branch on `ccc`: 000 `E`, 001 not `E`, 010 `A`, 011 not `A`, 100 `LATE`, 101 `OVF`, 110 `FE`, 111 not `FE`. |
| C | `DJNZ` | `1100 -xxx oooo oooo` | `rX <- rX - 1`. Branch if the result is not 0. |
| D | `JMP` | `1101 ---a aaaa aaaa` | `pc <- a` (9 bits, absolute). |
| E | `MEM` | `1110 sxxx yyyi iiii` | `s` = 0: `LDM rX, [rY + imm5]`. `s` = 1: `STM rX, [rY + imm5]`. The address wraps at 512. |
| F | `FIFO` | `1111 dxxx ---- ----` | `d` = 0: `PULL rX`. `d` = 1: `PUSH rX`. |

Branch targets for `BZ`, `BNZ`, `BF`, and `DJNZ`: `pc + 1 + sext(oooo oooo)`.

### Timed action fields

`PIN`, `PUT`, and `GET` share these fields:

| Field | Meaning |
|---|---|
| `@` | 1: timed, at `floor(T)`. 0: immediate. |
| `d` | 1: after the action, `T <- T + Pq`. 0: `T` is unchanged. |
| `qq` | The period register for `d`. Must be 00 when `d` = 0. |
| `m` | `PUT` and `GET` only. 0: LSB first. 1: MSB first. |

`PUT`, `m` = 0: drive `rX[0]`, then `rX <- rX >> 1`.
`PUT`, `m` = 1: drive `rX[15]`, then `rX <- rX << 1`.
`GET`, `m` = 0: `rX <- (rX >> 1) | (b << 15)`.
`GET`, `m` = 1: `rX <- (rX << 1) | b`.

A timed `GET` samples the bus level at cycle `floor(T)`. If `floor(T)` is
before `c - S`, the sample is the bus level at `c - S`, and the instruction
sets `LATE`.

### WAITE

`WAITE` ends at the first of these events. If two happen in the same cycle,
the first in this list wins.

1. Abort: the abort pin sees its edge. `A <- 1`, `E <- 0`. `CAP` and `rX` do
   not change.
2. Edge: the capture unit of pin `p` has `seen` = 1. `E <- 1`,
   `CAP <- timestamp`, `rX <- timestamp`. If `t` = 1, also
   `T <- timestamp` with fraction 0.
3. Timeout: `floor(T)` is not after `NOW`. `E <- 0`.

`WAITE` on a pin whose capture unit is not enabled, or not owned by the
engine, halts with `ILL`.

### SYS sub-operations

| `ssss` | Mnemonic | Operation |
|---|---|---|
| 0000 | `NOP` | No operation. |
| 0001 | `HALT` | Stall until every compare unit the engine owns has no pending action. Then halt. |
| 0010 | `TNOW` | `T <- NOW`, fraction 0. |
| 0011 | `TCAP` | `T <- CAP`, fraction 0. |
| 0100 | `CLRF` | Clear `E`, `A`, `LATE`, `OVF`, `M`. |
| 0101 | `ABRT rX` | Abort setting from `rX[6:0]`: bits 3..0 pin, 5..4 edge, 6 enable. |
| 0110 | `ARM rX` | Capture unit setting from `rX[6:0]`: bits 3..0 pin, 5..4 edge, 6 enable. |
| 0111 | `WAITT` | Stall until `floor(T)` is not after `NOW`. |
| 10qq | `LDP Pq, rX, rY` | `Pq` integer part `<- rX`, fraction `<- rY[7:0]`. |
| 11qq | `DLYP Pq` | `T <- T + Pq`. |

Edge field: 00 rise, 01 fall, 10 any, 11 halts with `ILL`.

`SYS` fields that a sub-operation does not use must be 0. `xxx` is used by
`ABRT`, `ARM`, and `LDP`. `yyy` is used by `LDP` only.

### FIFO

`PULL rX` stalls while the FIFO from the host is empty. Then it moves one
word into `rX`. Use `BF` with `FE` to test for an empty FIFO before `PULL`.

`PUSH rX` never stalls. If the FIFO to the host is full, the word is dropped
and `OVF <- 1`.

## Cycle counts

`c` is the cycle in which the instruction issues. "Next" is the cycle in
which the next instruction issues.

| Instruction | Next |
|---|---|
| `NOP`, `TNOW`, `TCAP`, `CLRF`, `ABRT`, `ARM`, `LDP`, `DLYP` | `c + 1` |
| `DLY`, `DLYR`, `LDI`, `ALU`, `ADDI` | `c + 1` |
| `BZ`, `BNZ`, `BF`, `DJNZ` | `c + 1` if not taken, `c + 2` if taken |
| `JMP`, `LDM`, `STM` | `c + 2` |
| `PUSH` | `c + 1` |
| `PULL` | `c + 1` if the FIFO has a word, else 1 cycle after a word arrives |
| `PIN`, `PUT` | `c' + 1`. `c'` is the load cycle: `c`, or the fire cycle of the pending action on that pin if it is after `c`. |
| `GET` (timed) | `max(c, floor(T) + S) + 1` |
| `GET` (immediate) | `c + 1`. The sample is the bus level at `c - S`. |
| `WAITE`, edge exit | `max(c, e + S) + 1`. `e` is the bus cycle of the edge. If `seen` was already 1 at `c`: `c + 1`. |
| `WAITE`, abort exit | `max(c, a + S) + 1`. `a` is the bus cycle of the abort edge. |
| `WAITE`, timeout exit | `max(c, floor(T)) + 1` |
| `WAITT` | `max(c, floor(T)) + 1` |
| `HALT` | No next instruction. |

## Proof targets

| Target | Statement | Tool |
|---|---|---|
| G1 | An accepted program never sets `LATE`. | Lean, ISA level |
| G2 | Each library firmware's pin trace meets its protocol specification for all inputs. | Lean |
| G3 | The RTL implements each instruction. | sby per instruction, later netlist to Lean |
| G4 | An engine's run depends only on its own memory, its FIFO from the host, and the input pin levels it sees (see [Engines](#engines)). | Lean, system model |

Not proved: pad electrical timing.

`WAITE` has three exits. A proof about a firmware that uses `WAITE` covers
every exit.

Target firmware with a G2 proof: UART TX, UART RX, SPI controller, SPI
target, I2C controller, I2C target with clock stretching, auto-baud.

## Status of each instruction

Every instruction needs an encoding, a cycle count, and a cocotb test
(`AGENTS.md`, "ISA contract"). This document gives the encoding and the cycle
count. The table gives the cocotb tests for each instruction. `test_isa`,
`test_timing`, `test_host`, and `test_engines` are files in `test/`.

| Instruction | Tests |
|---|---|
| `NOP` | `test_isa.test_cycles_one`, `test_host.test_status_pc_and_halt` |
| `HALT` | `test_timing.test_halt_waits_for_pending`, `test_host.test_status_pc_and_halt` |
| `TNOW` | `test_isa.test_cycles_one` (cycle count only) |
| `TCAP` | `test_isa.test_cycles_one`, `test_timing.test_dlyr_dlyp_tcap` |
| `CLRF` | `test_isa.test_cycles_one` (cycle count only) |
| `ABRT` | `test_isa.test_cycles_one`, `test_timing.test_waite_abort` |
| `ARM` | `test_isa.test_cycles_one`, `test_timing.test_missed_edge`, `test_timing.test_edge_in_take_cycle` |
| `WAITT` | `test_timing.test_waitt` |
| `LDP`, `DLYP` | `test_isa.test_cycles_one`, `test_timing.test_fraction`, `test_timing.test_dlyr_dlyp_tcap` |
| `DLY` | `test_isa.test_cycles_one`, `test_timing.test_pin_timed` |
| `DLYR` | `test_isa.test_cycles_one`, `test_timing.test_dlyr_dlyp_tcap` |
| `PIN` | `test_timing.test_pin_timed`, `test_pin_late_boundary`, `test_compare_stall`, `test_same_fire_cycle`, `test_toggle_release` |
| `PUT` | `test_timing.test_put` |
| `GET` | `test_timing.test_get_timed`, `test_timing.test_get_immediate_and_late` |
| `WAITE` | `test_timing.test_waite_live_edge`, `test_waite_seen_before`, `test_waite_timeout`, `test_waite_abort` |
| `LDI`, `ADDI` | `test_isa.test_cycles_one`, `test_isa.test_ldi_addi_alu` |
| `ALU` | `test_isa.test_ldi_addi_alu`, `test_isa.test_shifts_r0` |
| `BZ`, `BNZ`, `BF`, `DJNZ` | `test_isa.test_cycles_one`, `test_cycles_two`, `test_branches`, `test_branch_backward_wrap`, `test_bf_fifo_empty` |
| `JMP` | `test_isa.test_cycles_two`, `test_isa.test_branches` |
| `LDM`, `STM` | `test_isa.test_cycles_two`, `test_isa.test_ldm_stm` |
| `PULL` | `test_isa.test_cycles_pull`, `test_timing.test_pull_stall`, `test_host.test_fifo_push_pop` |
| `PUSH` | `test_isa.test_push_overflow`, `test_host.test_fifo_push_pop` |
| Illegal encodings | `test_isa.test_illegal`, `test_isa.test_legal_neighbors` |

The tests for `TNOW` and `CLRF` check the cycle count only. The firmware tests
in `test/test_fw.py` use `TNOW`. No test checks the effect of `CLRF`.

## Not in v0

| Item | Status |
|---|---|
| Event queue for output timing | Not used. Each output pin has a compare unit. |
| Multi-pin set instruction | Not needed. Two compare units with the same fire cycle change together. |
| Autopull FIFO | Not in v0. UART, SPI, and I2C work without it. |
| CRC unit | Not in v0. CAN and 1-Wire CRCs run in firmware. |

## Engines

The chip has `N_ENG` engines. Each engine follows every section of this
document by itself.

1. Each engine has its own state, its own 512 x 16 memory, its own two
   FIFOs, its own compare units, and its own capture units.
2. The engines share `NOW`, the input pin levels, the host port, and `RUN`.
   All engines whose run-mask bit is 1 start in the same cycle, so their
   cycle numbers and timestamps agree.
3. The configuration word (CONFIG) holds the owner masks and the run mask:

   | Bits | Field | Reset value |
   |---|---|---|
   | `8 + 4k + e` | Engine `e` owns output pin `k` (compare unit index `k`: `OUT0`..`OUT5` are 0..5, `IO0`..`IO7` are 6..13). | Engine 0 owns every pin. |
   | `e` (bits 3..0) | Run mask: engine `e` runs. | Only engine 0 runs. |
   | 7..4 | Reserved. Write 0. | 0 |

   Bits for engines at or above `N_ENG` have no effect. With the reset
   value, the chip acts as one engine.
4. A `PIN` or `PUT` on an output pin that the engine does not own halts
   with `ILL`.
5. Pin resolution. The pin level is the AND of the levels that its owners
   drive. An owner that releases the pin counts as 1. An `IO` pin is
   enabled when any owner enables it. A pin with no owner is low and
   released. With one owner, the pin is that engine's pin. With more than
   one owner, an `IO` pin acts as an open-drain line: it is low when any
   owner drives it low.
6. An engine sees every input pin, including an `IO` pin that another
   engine drives. The level comes from the pad through the `S`-stage
   synchronizer, as for any input.

Proof target G4: an engine's run depends only on its own memory, its FIFO
from the host, and the input pin levels it sees. It does not depend on the
other engines' state. `lean/ProtoEmu/Isa/Engines.lean` proves this on the ISA
model:

* `view_congr`: the same start state, host events, and input levels give the
  same run.
* `ok_exists`, `ok_unique`: every owner map, external input, and set of programs
  fixes one behaviour of the chip, also when engines share `IO` pins.
* `autobaud_in_system`: the auto-baud result holds for an engine that is the sole
  owner of its TX pin, whatever the other engines run.

`test/test_engines.py` holds the cocotb tests for these rules. Each test
asserts exact cycle counts and exact pin values. The file reads `N_ENG` from
`src/project.v` and needs `N_ENG` of 2 or more.

| Rule | Tests |
|---|---|
| The engine field of a host command selects that engine's memory and FIFOs (rules 1 and 3) | `test_engines.test_eng_memory`, `test_engines.test_eng_fifo` |
| Every engine with run-mask bit 1 starts in the same cycle (rule 2) | `test_engines.test_eng_same_cycle_start` |
| `PIN` or `PUT` on a pin the engine does not own halts with `ILL` (rule 4) | `test_engines.test_eng_owner_ill` |
| An engine with run-mask bit 0 does not start (rule 3) | `test_engines.test_eng_run_mask` |
| Pin resolution with two owners on one `IO` pin (rule 5) | `test_engines.test_eng_wired_and` |
| `STATUS` is 1 while any engine runs | `test_engines.test_eng_status_pin` |
