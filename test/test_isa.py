"""Per-instruction tests: cycle counts, register effects, and ILL
(docs/isa.md, "Instruction encoding", "Cycle counts").

Cycle counts: a program toggles OUT5 (immediate, fires at issue + L), runs
the instructions under test, and toggles OUT5 again. The distance between the
two OUT5 edges is 1 + the cycles of the instructions under test.

Register effects: programs start at address 32 (address 0 holds JMP 32).
The epilogue stores r1..r7 at addresses 25..31 and halts. The host reads
them back with READ.
"""

import cocotb

from pe import Chip, Trace, isa
from protoemu.isa import (ADD, AND, MOV, OR, SHL, SHR, SUB, XOR, HIGH, LOW, RELEASE,
                          TOGGLE, RISE, ANY)

BASE = 32
EPILOGUE = [isa.stm(x, 0, 24 + x) for x in range(1, 8)] + [isa.halt()]


async def run_prog(chip, body):
    """Load body at BASE behind JMP BASE, run to halt, return status."""
    await chip.write_mem(0, [isa.jmp(BASE)])
    await chip.load(body, BASE)
    await chip.run_until_halt()
    st = await chip.status()
    await chip.stop()
    return st


async def regs(chip, body):
    """Run body + epilogue. Return ([r1..r7], status)."""
    st = await run_prog(chip, body + EPILOGUE)
    assert st["ILL"] == 0, f"unexpected ILL at pc {st['PC']}"
    return await chip.read_mem(25, 7), st


async def cycles_of(chip, pre, mid):
    """Cycles that the instructions in mid take (see the module doc)."""
    marker = isa.pin(5, TOGGLE)
    tr = Trace(chip.dut).start()
    st = await run_prog(chip, pre + [marker] + mid + [marker, isa.halt()])
    tr.stop()
    assert st["ILL"] == 0, f"unexpected ILL at pc {st['PC']}"
    e = [k for k, _ in tr.edges(5)]
    assert len(e) == 2, f"OUT5 edges: {tr.edges(5)}"
    return e[1] - e[0] - 1


# ------------------------------------------------------------------ cycle counts

@cocotb.test()
async def test_cycles_one(dut):
    """Every instruction with Next = c + 1 takes 1 cycle."""
    chip = Chip(dut)
    await chip.start()
    pre = isa.li(1, 0x0041) + isa.li(2, 3)        # r1: ARM/ABRT config IN1 rise
    cases = {
        "NOP": [isa.nop()], "TNOW": [isa.tnow()], "TCAP": [isa.tcap()],
        "CLRF": [isa.clrf()], "ABRT": [isa.abrt(1)], "ARM": [isa.arm(1)],
        "LDP": [isa.ldp(2, 1, 2)], "DLYP": [isa.dlyp(0)], "DLY": [isa.dly(7)],
        "DLYR": [isa.dlyr(2)], "LDI": [isa.ldi(3, 9)], "ALU": [isa.alu(3, 2, ADD)],
        "ADDI": [isa.addi(3, -5)], "BZ not taken": [isa.bz(2, 5)],
        "BNZ not taken": [isa.bnz(0, 5)], "BF not taken": [isa.bf(isa.C_E, 5)],
        "DJNZ not taken": isa.li(4, 1) + [isa.djnz(4, 5)],
        "PUSH": [isa.push(1)],
    }
    got = {}
    for name, mid in cases.items():
        got[name] = await cycles_of(chip, pre, mid)
    want = {k: 1 for k in cases}
    want["DJNZ not taken"] = 3                     # 2 x LDI + DJNZ
    assert got == want


@cocotb.test()
async def test_cycles_two(dut):
    """Taken branches, JMP, LDM, STM take 2 cycles."""
    chip = Chip(dut)
    await chip.start()
    pre = isa.li(2, 5)
    n = BASE + len(pre) + 1                        # address of the first mid word
    cases = {
        "BZ taken": [isa.bz(0, 0)], "BNZ taken": [isa.bnz(2, 0)],
        "BF taken": [isa.bf(isa.C_NE, 0)], "DJNZ taken": [isa.djnz(2, 0)],
        "JMP": [isa.jmp(n + 1)], "LDM": [isa.ldm(3, 0, 20)], "STM": [isa.stm(2, 0, 20)],
    }
    got = {}
    for name, mid in cases.items():
        got[name] = await cycles_of(chip, pre, mid)
    assert got == {k: 2 for k in cases}


@cocotb.test()
async def test_cycles_pull(dut):
    """PULL with a word in the FIFO takes 1 cycle."""
    chip = Chip(dut)
    await chip.start()
    await chip.push([0x1234])
    assert await cycles_of(chip, [], [isa.pull(1)]) == 1


# ------------------------------------------------------------------ register effects

@cocotb.test()
async def test_ldi_addi_alu(dut):
    chip = Chip(dut)
    await chip.start()
    body = (isa.li(1, 0xF0F0) + isa.li(2, 0x0FF3)
            + [isa.alu(3, 1, MOV), isa.alu(3, 2, ADD)]              # r3 = 0x00E3 (wraps)
            + [isa.alu(4, 1, MOV), isa.alu(4, 2, SUB)]              # r4 = 0xE0FD
            + [isa.alu(5, 1, MOV), isa.alu(5, 2, AND)]              # r5 = 0x00F0
            + [isa.alu(6, 1, MOV), isa.alu(6, 2, OR)]               # r6 = 0xFFF3
            + [isa.alu(7, 1, MOV), isa.alu(7, 2, XOR)]              # r7 = 0xFF03
            + [isa.ldi(1, 0xAB, high=True)]                         # r1 = 0xABF0
            + [isa.addi(2, -4)])                                    # r2 = 0x0FEF
    r, _ = await regs(chip, body)
    assert r == [0xABF0, 0x0FEF, 0x00E3, 0xE0FD, 0x00F0, 0xFFF3, 0xFF03]


@cocotb.test()
async def test_shifts_r0(dut):
    """SHL and SHR use rY[3:0]. r0 reads 0 and ignores writes."""
    chip = Chip(dut)
    await chip.start()
    body = (isa.li(1, 0x8421) + isa.li(2, 0x0014)                  # shift 4 (bits 3:0)
            + [isa.alu(3, 1, MOV), isa.alu(3, 2, SHL)]              # 0x4210
            + [isa.alu(4, 1, MOV), isa.alu(4, 2, SHR)]              # 0x0842
            + [isa.addi(0, 5), isa.alu(5, 0, MOV)]                  # r5 = r0 = 0
            + [isa.ldi(0, 7), isa.alu(6, 0, ADD)]                   # r6 = 0
            + [isa.addi(7, 255), isa.addi(7, -256)])               # r7 = 0xFFFF
    r, _ = await regs(chip, body)
    assert r[2:] == [0x4210, 0x0842, 0x0000, 0x0000, 0xFFFF]


@cocotb.test()
async def test_branches(dut):
    """BZ, BNZ, BF, DJNZ, JMP: each taken branch skips one ADDI."""
    chip = Chip(dut)
    await chip.start()
    body = ([isa.bz(0, 1), isa.addi(1, 1)]          # taken: r1 stays 0
            + [isa.bnz(0, 1), isa.addi(1, 2)]        # not taken: r1 = 2
            + isa.li(3, 5)
            + [isa.addi(2, 1), isa.djnz(3, -2)]      # r2 = 5, r3 = 0
            + [isa.bf(isa.C_NE, 1), isa.addi(4, 1)]  # E = 0: taken, r4 = 0
            + [isa.bf(isa.C_E, 1), isa.addi(4, 3)]   # not taken: r4 = 3
            + [isa.jmp(BASE + 14), isa.addi(5, 1)]   # skip
            + [isa.addi(6, -1)])                     # address BASE + 14
    assert len(body) == 15
    r, _ = await regs(chip, body)
    assert r == [2, 5, 0, 3, 0, 0xFFFF, 0]


@cocotb.test()
async def test_branch_backward_wrap(dut):
    """pc wraps from 511 to 0. Branch offsets are signed."""
    chip = Chip(dut)
    await chip.start()
    # 0: JMP BASE. BASE: if r1 != 0 go to the epilogue, else JMP 511.
    # 511: ADDI r1, 7, then pc wraps to 0, which jumps to BASE again.
    await chip.write_mem(0, [isa.jmp(BASE)])
    await chip.load([isa.bnz(1, 1), isa.jmp(511)] + EPILOGUE, BASE)
    await chip.write_mem(511, [isa.addi(1, 7)])
    await chip.run_until_halt()
    await chip.stop()
    assert await chip.read_mem(25, 1) == [7]
    # BASE: JMP 510. 510: BZ r0, -100 goes to 510 + 1 - 100 = 411.
    await chip.load([isa.jmp(510)], BASE)
    await chip.write_mem(510, [isa.bz(0, -100)])
    await chip.write_mem(411, [isa.addi(1, 9)] + EPILOGUE)
    await chip.run_until_halt()
    await chip.stop()
    assert await chip.read_mem(25, 1) == [9]


@cocotb.test()
async def test_ldm_stm(dut):
    """LDM and STM address rY + imm5 and wrap at 512."""
    chip = Chip(dut)
    await chip.start()
    await chip.write_mem(3, [0x5A5A])
    body = (isa.li(1, 510)
            + [isa.ldm(2, 1, 5)]                     # [515 mod 512 = 3] -> r2
            + isa.li(3, 0xC3C3)
            + [isa.stm(3, 1, 6)]                     # r3 -> [4]
            + [isa.ldm(4, 1, 6)])                    # [4] -> r4
    r, _ = await regs(chip, body)
    assert (r[1], r[3]) == (0x5A5A, 0xC3C3)
    assert await chip.read_mem(3, 2) == [0x5A5A, 0xC3C3]


@cocotb.test()
async def test_push_overflow(dut):
    """PUSH to a full FIFO drops the word and sets OVF. BF OVF sees it."""
    chip = Chip(dut)
    await chip.start()
    body = ([isa.addi(1, 1), isa.push(1)] * 5
            + [isa.bf(isa.C_OVF, 1), isa.addi(2, 1)])  # taken: r2 = 0
    r, st = await regs(chip, body)
    assert st["OVF"] == 1 and r[1] == 0
    assert await chip.pop(4) == [1, 2, 3, 4]


@cocotb.test()
async def test_bf_fifo_empty(dut):
    """BF FE and BF not FE test the FIFO from the host."""
    chip = Chip(dut)
    await chip.start()
    await chip.push([0x0042])
    body = ([isa.bf(isa.C_FE, 1), isa.addi(1, 1)]     # not empty: r1 = 1
            + [isa.bf(isa.C_NFE, 1), isa.addi(2, 1)]   # taken: r2 = 0
            + [isa.pull(3)]                            # r3 = 0x42
            + [isa.bf(isa.C_FE, 1), isa.addi(4, 1)])   # empty: taken, r4 = 0
    r, _ = await regs(chip, body)
    assert r[:4] == [1, 0, 0x42, 0]


# ------------------------------------------------------------------ ILL

ILLEGAL = {
    "SYS bit 7": [0x0080], "SYS bit 0": [0x0001],
    "NOP x": [0x0010], "HALT y": [0x0102], "DLYP x": [0x0C10], "ABRT y": [0x0502],
    "ARM y": [0x0602],
    "ABRT edge 11": isa.li(1, 0x70) + [isa.abrt(1)],
    "ABRT pin 4": isa.li(1, isa.cfg(4, RISE)) + [isa.abrt(1)],
    "ARM pin 5": isa.li(1, isa.cfg(5, RISE)) + [isa.arm(1)],
    "ARM pin 6": isa.li(1, isa.cfg(6, RISE)) + [isa.arm(1)],
    "ARM edge 11": isa.li(1, 0x78) + [isa.arm(1)],
    "DLYR reserved": [isa.dlyr(1) | 0x0001],
    "PIN bit 8": [isa.pin(0, HIGH) | 0x0100], "PIN bit 7": [isa.pin(0, HIGH) | 0x0080],
    "PIN qq without d": [isa.pin(0, HIGH) | 0x0010],
    "PIN pin 6": [isa.pin(6, HIGH)], "PIN pin 7": [isa.pin(7, LOW)],
    "PIN release OUT0": [isa.pin(0, RELEASE)],
    "PUT pin 6": [isa.put(1, 6)], "PUT qq without d": [isa.put(1, 0) | 0x0020],
    "GET pin 4": [isa.get(1, 4)], "GET pin 5": [isa.get(1, 5)], "GET pin 7": [isa.get(1, 7)],
    "WAITE reserved": [isa.waite(1, 0) | 0x0010], "WAITE pin 4": [isa.waite(1, 4)],
    "WAITE not armed": [isa.waite(1, 0)],
    "ALU reserved": [isa.alu(1, 2, ADD) | 0x0001],
    "BF bit 8": [isa.bf(0, 0) | 0x0100], "DJNZ bit 11": [isa.djnz(1, 0) | 0x0800],
    "JMP reserved": [isa.jmp(0) | 0x0200],
    "PULL reserved": [isa.pull(1) | 0x0001], "PUSH reserved": [isa.push(1) | 0x0080],
}


@cocotb.test()
async def test_illegal(dut):
    """Each illegal word halts the engine with ILL. pc is its address. An
    illegal PIN does not change the pin."""
    chip = Chip(dut)
    await chip.start()
    got = {}
    for name, body in ILLEGAL.items():
        tr = Trace(dut).start()
        st = await run_prog(chip, body)
        tr.stop()
        got[name] = (st["ILL"], st["HALTED"], st["PC"], tr.edges(0) + tr.edges(8))
    want = {name: (1, 1, BASE + len(body) - 1, []) for name, body in ILLEGAL.items()}
    assert got == want


@cocotb.test()
async def test_legal_neighbors(dut):
    """Words next to the ILL cases that are legal do not halt with ILL."""
    chip = Chip(dut)
    await chip.start()
    body = ([isa.pin(8, RELEASE), isa.pin(0, HIGH, d=True, q=1)]
            + [isa.get(1, 8), isa.get(1, 3), isa.put(1, 13)]
            + isa.li(1, isa.cfg(9, ANY)) + [isa.arm(1), isa.abrt(1), isa.waite(2, 9)])
    st = await run_prog(chip, body + [isa.halt()])
    assert (st["ILL"], st["HALTED"], st["PC"]) == (0, 1, BASE + len(body))
