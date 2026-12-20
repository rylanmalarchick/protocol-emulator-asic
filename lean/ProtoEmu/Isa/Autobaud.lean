import ProtoEmu.Isa.Model

/-!
# Auto-baud firmware: timing proof

The program is `firmware.autobaud()` from `sw/protoemu/firmware.py`, word for
word (`sw/tests/test_lean_autobaud.py` checks the copy). The main theorem
`autobaud_reply` states: for every sync input whose five falling edges are
`8 * p̂` cycles apart in total, with `p̂` from 13 to 8191.875 cycles, and for
every list of bytes from the host, the program sends each byte as a UART 8N1
frame at bit period `p̂`, back to back. Edge `k` (0 .. 9) of byte `j` is at
bus cycle `e0 + floor((10 + 10 * j + k) * p̂)`, with `e0` the bus cycle of the
first sync edge. No pin action is late.

Scope (the hypotheses of `SyncIn` and `autobaud_reply`):

* The first sync edge comes inside the first `WAITE` window (4000 cycles).
  The theorem does not cover the resync loop after a timeout.
* No other falling edge on IN0 from the first `ARM` to the last sync edge.
  Gaps between sync edges are from 6 to 19998 cycles.
* The host words are in the FIFO by the last sync edge. The list ends with
  the end word 0x100.
* The theorem is about the ISA model in `Model.lean`. `test/test_model.py`
  compares the model with the RTL in simulation. That link is tested, not
  proved.

`AutobaudExample.lean` shows that the hypotheses hold for a real 0x55 sync
byte at 13 cycles per bit.
-/

namespace ProtoEmu.Isa.Autobaud
open ProtoEmu.Isa

/-- `firmware.autobaud()`, 51 words. -/
def abWords : List Nat :=
  [0x7d00, 0x7c50, 0x7b4e, 0x7a20, 0x7f01, 0x7e00, 0x320b, 0x0660, 0x0200, 0x1fa0,
   0x6100, 0xb2fc, 0x7604, 0x0300, 0x2a00, 0x6200, 0xb2f7, 0xc3fb, 0x0600, 0x8448,
   0xfa00, 0x7807, 0x8890, 0x7605, 0x88e8, 0x7603, 0x84f0, 0x0828, 0x0300, 0x0c00,
   0x0c00, 0xbe06, 0xd021, 0x0700, 0xf100, 0x0200, 0x1018, 0xd027, 0xf100, 0x8478,
   0x85d0, 0xaa07, 0x7608, 0x384b, 0x494b, 0xc3fe, 0x3a4b, 0xbef6, 0xd021, 0x0700,
   0x0100]

def abMem (a : Nat) : Nat := abWords.getD a 0

/-! ## Decoded program -/

@[simp] theorem dec0 : decode (abMem 0) = some (.ldi 6 true 0) := by decide
@[simp] theorem dec1 : decode (abMem 1) = some (.ldi 6 false 80) := by decide
@[simp] theorem dec2 : decode (abMem 2) = some (.ldi 5 true 78) := by decide
@[simp] theorem dec3 : decode (abMem 3) = some (.ldi 5 false 32) := by decide
@[simp] theorem dec4 : decode (abMem 4) = some (.ldi 7 true 1) := by decide
@[simp] theorem dec5 : decode (abMem 5) = some (.ldi 7 false 0) := by decide
@[simp] theorem dec6 : decode (abMem 6) = some (.pin false 1 false 0 11) := by decide
@[simp] theorem dec7 : decode (abMem 7) = some (.arm 6) := by decide
@[simp] theorem dec8 : decode (abMem 8) = some (.tnow) := by decide
@[simp] theorem dec9 : decode (abMem 9) = some (.dly 4000) := by decide
@[simp] theorem dec10 : decode (abMem 10) = some (.waite false 1 0) := by decide
@[simp] theorem dec11 : decode (abMem 11) = some (.bf 1 252) := by decide
@[simp] theorem dec12 : decode (abMem 12) = some (.ldi 3 false 4) := by decide
@[simp] theorem dec13 : decode (abMem 13) = some (.tcap) := by decide
@[simp] theorem dec14 : decode (abMem 14) = some (.dlyr 5) := by decide
@[simp] theorem dec15 : decode (abMem 15) = some (.waite false 2 0) := by decide
@[simp] theorem dec16 : decode (abMem 16) = some (.bf 1 247) := by decide
@[simp] theorem dec17 : decode (abMem 17) = some (.djnz 3 251) := by decide
@[simp] theorem dec18 : decode (abMem 18) = some (.arm 0) := by decide
@[simp] theorem dec19 : decode (abMem 19) = some (.alu 2 1 1) := by decide
@[simp] theorem dec20 : decode (abMem 20) = some (.push 2) := by decide
@[simp] theorem dec21 : decode (abMem 21) = some (.ldi 4 false 7) := by decide
@[simp] theorem dec22 : decode (abMem 22) = some (.alu 4 2 2) := by decide
@[simp] theorem dec23 : decode (abMem 23) = some (.ldi 3 false 5) := by decide
@[simp] theorem dec24 : decode (abMem 24) = some (.alu 4 3 5) := by decide
@[simp] theorem dec25 : decode (abMem 25) = some (.ldi 3 false 3) := by decide
@[simp] theorem dec26 : decode (abMem 26) = some (.alu 2 3 6) := by decide
@[simp] theorem dec27 : decode (abMem 27) = some (.ldp 0 2 4) := by decide
@[simp] theorem dec28 : decode (abMem 28) = some (.tcap) := by decide
@[simp] theorem dec29 : decode (abMem 29) = some (.dlyp 0) := by decide
@[simp] theorem dec30 : decode (abMem 30) = some (.dlyp 0) := by decide
@[simp] theorem dec31 : decode (abMem 31) = some (.bf 7 6) := by decide
@[simp] theorem dec32 : decode (abMem 32) = some (.jmp 33) := by decide
@[simp] theorem dec33 : decode (abMem 33) = some (.waitt) := by decide
@[simp] theorem dec34 : decode (abMem 34) = some (.pull 1) := by decide
@[simp] theorem dec35 : decode (abMem 35) = some (.tnow) := by decide
@[simp] theorem dec36 : decode (abMem 36) = some (.dly 24) := by decide
@[simp] theorem dec37 : decode (abMem 37) = some (.jmp 39) := by decide
@[simp] theorem dec38 : decode (abMem 38) = some (.pull 1) := by decide
@[simp] theorem dec39 : decode (abMem 39) = some (.alu 2 1 7) := by decide
@[simp] theorem dec40 : decode (abMem 40) = some (.alu 2 7 2) := by decide
@[simp] theorem dec41 : decode (abMem 41) = some (.bz true 2 7) := by decide
@[simp] theorem dec42 : decode (abMem 42) = some (.ldi 3 false 8) := by decide
@[simp] theorem dec43 : decode (abMem 43) = some (.pin true 0 true 0 11) := by decide
@[simp] theorem dec44 : decode (abMem 44) = some (.put true 1 false true 0 11) := by decide
@[simp] theorem dec45 : decode (abMem 45) = some (.djnz 3 254) := by decide
@[simp] theorem dec46 : decode (abMem 46) = some (.pin true 1 true 0 11) := by decide
@[simp] theorem dec47 : decode (abMem 47) = some (.bf 7 246) := by decide
@[simp] theorem dec48 : decode (abMem 48) = some (.jmp 33) := by decide
@[simp] theorem dec49 : decode (abMem 49) = some (.waitt) := by decide
@[simp] theorem dec50 : decode (abMem 50) = some (.halt) := by decide

/-! ## General lemmas -/

theorem run_one (env : Env) (s : St) : run env 1 s = step env s := rfl
theorem run_two (env : Env) (s : St) : run env 2 s = step env (step env s) := rfl

theorem run_add (env : Env) (a b : Nat) (s : St) :
    run env (a + b) s = run env b (run env a s) := by
  induction a generalizing s with
  | zero => simp [run]
  | succ a ih =>
    rw [show a + 1 + b = (a + b) + 1 by omega]
    exact ih (step env s)

theorem firstIn_some (f : Nat → Bool) (lo hi y : Nat) (h1 : lo ≤ y) (h2 : y ≤ hi) (hy : f y = true)
    (hb : ∀ z, lo ≤ z → z < y → f z = false) : firstIn f lo hi = some y := by
  unfold firstIn
  have : hi + 1 - lo = (y - lo) + (hi + 1 - y) := by omega
  rw [this, ← List.range'_append_1, List.find?_append]
  have hn : (List.range' lo (y - lo)).find? f = none := by
    rw [List.find?_eq_none]
    intro z hz
    rw [List.mem_range'_1] at hz
    simp [hb z hz.1 (by omega)]
  rw [hn]
  have : hi + 1 - y = (hi - y) + 1 := by omega
  rw [this, List.range'_succ]
  have : lo + (y - lo) = y := by omega
  simp [this, hy]

theorem firstIn_none (f : Nat → Bool) (lo hi : Nat)
    (hb : ∀ z, lo ≤ z → z ≤ hi → f z = false) : firstIn f lo hi = none := by
  unfold firstIn
  rw [List.find?_eq_none]
  intro z hz
  rw [List.mem_range'_1] at hz
  simp [hb z hz.1 (by omega)]

/-- `WAITE` (no `T` load) with no stored edge takes the first live edge `y`. -/
theorem waite_take (env : Env) (s : St) (x p y : Nat)
    (hk : (s.capu (iIdx p)).en = true) (hab : s.ab.en = false)
    (hq : ∀ z, (s.capu (iIdx p)).since ≤ z → z ≤ s.now - 1 →
      env.edge (iIdx p) (s.capu (iIdx p)).mode z = false)
    (h1 : s.now ≤ y) (h1' : (s.capu (iIdx p)).since ≤ y) (h2 : y ≤ s.floorT)
    (hy : env.edge (iIdx p) (s.capu (iIdx p)).mode y = true)
    (hb : ∀ z, s.now ≤ z → z < y → env.edge (iIdx p) (s.capu (iIdx p)).mode z = false) :
    exec env (.waite false x p) s =
      { (next s 1).setReg x (y - S) with
        now := y + 1, fE := true, cap := y - S,
        capu := fun j => if j = iIdx p then { (s.capu (iIdx p)) with since := y + 1 } else s.capu j } := by
  have hst : stored env (s.capu (iIdx p)) (iIdx p) (s.now - 1) = none := by
    simp only [stored, hk, ite_true]
    exact firstIn_none _ _ _ hq
  have hab' : ∀ z, abortAt env s z = false := by intro z; simp [abortAt, hab]
  have hf : firstIn (fun z => abortAt env s z || env.edge (iIdx p) (s.capu (iIdx p)).mode z ||
      decide (s.floorT ≤ z)) (max s.now (s.capu (iIdx p)).since) (max s.now s.floorT) = some y := by
    apply firstIn_some
    · omega
    · omega
    · simp [hy]
    · intro z hz hzy
      simp [hab', hb z (by omega) hzy]
      omega
  simp only [exec, hk, Bool.not_true, Bool.false_eq_true, ite_false, hst]
  rw [hf]
  simp only [Option.getD_some, hab', hy, Bool.true_and, decide_eq_true h1', ite_true, Bool.false_eq_true,
    ite_false]

theorem foldl_pops (l : List (Nat × Bool)) (hl : ∀ e ∈ l, e.2 = false) :
    l.foldl (fun n e => if e.2 then n + 1 else n - 1) 0 = 0 := by
  induction l with
  | nil => rfl
  | cons a t ih =>
    simp only [List.foldl, hl a (by simp)]
    simpa using ih (fun e he => hl e (by simp [he]))

theorem outCount_nil (pops : List Nat) (c : Nat) : outCount [] pops c = 0 := by
  unfold outCount
  apply foldl_pops
  intro e he
  rw [List.mem_mergeSort] at he
  simp at he
  obtain ⟨a, _, rfl⟩ := he
  rfl

theorem land7 (d : Nat) : 7 &&& d = d % 8 := by
  have h := Nat.and_two_pow_sub_one_eq_mod d 3
  have hc : 7 &&& d = d &&& 7 := Nat.and_comm 7 d
  rw [hc]
  simpa using h

/-! ## Sync phase -/

/-- The level event of the `PIN IO3, HIGH` at word 6. -/
def ev0 (n : Nat) : PinEv := { cyc := n + 7, o := 9, oe := true, lvl := true }

/-- Fields that stay fixed during the sync phase. -/
structure Base (n : Nat) (s : St) : Prop where
  halt : s.halted = false
  mem : s.mem = abMem
  r5 : s.regs 5 = 20000
  r6 : s.regs 6 = 80
  r7 : s.regs 7 = 256
  r4 : s.regs 4 = 0
  ab : s.ab.en = false
  late : s.fLate = false
  ill : s.fIll = false
  pulled : s.pulled = 0
  pushed : s.pushed = []
  evs : s.evs = [ev0 n]
  cmp : s.cmp 9 = { lvl := true, oe := true, fire := n + 7 }

theorem init_block (env : Env) (n : Nat) :
    let s := run env 10 (start abMem n)
    Base n s ∧ s.pc = 10 ∧ s.now = n + 10 ∧ s.floorT = n + 4008 ∧
      s.capu 0 = { en := true, mode := 1, since := n + 8 } ∧ s.regs 3 = 0 := by
  simp [run, step, start, exec, next, St.setReg, St.reg, pinAct, addP, w16, L, fld, bt, isIn, iIdx,
    oIdx, St.floorT]
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;> (try simp [ev0]) <;> omega

/-- Falling edge on IN0 that reaches the engine in cycle `y`. -/
abbrev fall (env : Env) (y : Nat) : Bool := env.edge 0 1 y

theorem waite0_block (env : Env) (n y0 : Nat) (s : St) (hB : Base n s) (hpc : s.pc = 10)
    (hnow : s.now = n + 10) (hT : s.floorT = n + 4008)
    (hk : s.capu 0 = { en := true, mode := 1, since := n + 8 }) (hr3 : s.regs 3 = 0)
    (hy0 : fall env y0 = true) (hq : ∀ z, n + 8 ≤ z → z < y0 → fall env z = false)
    (h1 : n + 10 ≤ y0) (h2 : y0 ≤ n + 4008) :
    let s' := run env 3 s
    Base n s' ∧ s'.pc = 13 ∧ s'.now = y0 + 3 ∧ s'.regs 1 = w16 (y0 - 2) ∧ s'.cap = y0 - 2 ∧
      s'.regs 3 = 4 ∧ s'.capu 0 = { en := true, mode := 1, since := y0 + 1 } := by
  have hs : step env s = exec env (.waite false 1 0) s := by simp [step, hB.halt, hB.mem, hpc]
  have hi : iIdx 0 = 0 := rfl
  have hw := waite_take env s 1 0 y0 (by simp [hi, hk]) hB.ab
    (by simp only [hi, hk]; intro z hz1 hz2; exact hq z hz1 (by omega))
    (by omega) (by simp [hi, hk]; omega) (by omega) (by simpa [hi, hk] using hy0)
    (by simp only [hi, hk]; intro z hz1 hz2; exact hq z (by omega) hz2)
  simp only [run, hs, hw]
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
    simp [step, exec, next, St.setReg, St.reg, hi, hpc, hB.mem, hB.halt, hk, hr3, w16, S, hB.r5,
      hB.r6, hB.r7, hB.r4, hB.ab, hB.late, hB.ill, hB.pulled, hB.pushed, hB.evs, hB.cmp] <;> omega

/-- One pass of the edge loop (`TCAP; DLYR r5; WAITE r2; BF C_NE; DJNZ r3`). -/
theorem edge_block (env : Env) (n y y' c r : Nat) (s : St) (hB : Base n s) (hpc : s.pc = 13)
    (hnow : s.now = c) (hcap : s.cap = y - 2) (hr3 : s.regs 3 = r + 1) (hr : r < 4)
    (hk : s.capu 0 = { en := true, mode := 1, since := y + 1 })
    (hy' : fall env y' = true) (hq : ∀ z, y + 1 ≤ z → z < y' → fall env z = false)
    (h0 : 2 ≤ y) (h1 : y + 1 ≤ c) (h2 : c + 2 ≤ y') (h3 : y' ≤ y + 19998) :
    let s' := run env 5 s
    Base n s' ∧ s'.pc = (if r = 0 then 18 else 13) ∧ s'.now = (if r = 0 then y' + 3 else y' + 4) ∧
      s'.regs 1 = s.regs 1 ∧ s'.regs 2 = w16 (y' - 2) ∧ s'.cap = y' - 2 ∧ s'.regs 3 = r ∧
      s'.capu 0 = { en := true, mode := 1, since := y' + 1 } := by
  have hi : iIdx 0 = 0 := rfl
  have hs2 : run env 2 s = { s with now := c + 2, pc := 15, T := (y - 2) * 256 + 20000 * 256 } := by
    simp [run, step, exec, next, St.reg, hpc, hB.mem, hB.halt, hB.r5, hnow, hcap]
  have hs : step env (run env 2 s) = exec env (.waite false 2 0) (run env 2 s) := by
    simp [hs2, step, hB.halt, hB.mem]
  have hw := waite_take env (run env 2 s) 2 0 y' (by simp [hs2, hi, hk]) (by simp [hs2, hB.ab])
    (by simp only [hs2, hi, hk]; intro z hz1 hz2; exact hq z hz1 (by omega))
    (by simp [hs2]; omega) (by simp [hs2, hi, hk]; omega) (by simp [hs2, St.floorT]; omega)
    (by simpa [hs2, hi, hk] using hy')
    (by simp only [hs2, hi, hk]; intro z hz1 hz2; exact hq z (by omega) hz2)
  rw [hs2] at hs hw
  rw [show (5 : Nat) = 2 + 3 from rfl, run_add, hs2]
  simp only [run, hs, hw]
  have hv : (r + 1 + 65535) % 65536 = r := by omega
  by_cases hr0 : r = 0
  · subst hr0
    refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
      simp [step, exec, next, St.setReg, St.reg, hi, hB.mem, hB.halt, hk, hr3, w16, S, hB.r5,
        hB.r6, hB.r7, hB.r4, hB.ab, hB.late, hB.ill, hB.pulled, hB.pushed, hB.evs, hB.cmp] <;> omega
  · refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
      simp [step, exec, next, jump, St.setReg, St.reg, hi, hB.mem, hB.halt, hk, hr3, w16, S,
        hB.r5, hB.r6, hB.r7, hB.r4, hB.ab, hB.late, hB.ill, hB.pulled, hB.pushed, hB.evs, hB.cmp, brTgt,
        hr0, hv] <;> omega

/-! ## Measurement -/

/-- Fields that stay fixed while the program sends. -/
structure Tx (d : Nat) (s : St) : Prop where
  halt : s.halted = false
  mem : s.mem = abMem
  r7 : s.regs 7 = 256
  ab : s.ab.en = false
  late : s.fLate = false
  ill : s.fIll = false
  p0 : s.P 0 = 32 * d

set_option maxRecDepth 4000 in
/-- `ARM r0` up to the `BF C_NFE` that goes to `next`: `P0 = d / 8` in
16.8 fixed point, `T = e4 + 2 * P0`, and `d` goes to the host. -/
theorem measure_block (env : Env) (n y0 y4 t v : Nat) (s : St) (hB : Base n s) (hpc : s.pc = 18)
    (hnow : s.now = y4 + 3) (hr1 : s.regs 1 = w16 (y0 - 2)) (hr2 : s.regs 2 = w16 (y4 - 2))
    (hcap : s.cap = y4 - 2) (hr3 : s.regs 3 = 0) (h0 : 2 ≤ y0) (h1 : y0 ≤ y4) (h2 : y4 ≤ y0 + 65535)
    (hfin : env.fin[0]? = some (t, v)) (ht : t ≤ y4 + 16) :
    let s' := run env 14 s
    Tx (y4 - y0) s' ∧ s'.pc = 38 ∧ s'.now = y4 + 18 ∧ s'.T = (y4 - 2) * 256 + 64 * (y4 - y0) ∧
      s'.regs 3 = 3 ∧ s'.pulled = 0 ∧ s'.pushed = [(y4 + 5, y4 - y0)] ∧ s'.evs = [ev0 n] ∧
      s'.cmp 9 = { lvl := true, oe := true, fire := n + 7 } := by
  have hd : ((y4 - 2) % 65536 + 65536 - (y0 - 2) % 65536) % 65536 = y4 - y0 := by omega
  have hp : (y4 - y0) / 8 * 256 + (y4 - y0) % 8 * 32 % 65536 % 256 = 32 * (y4 - y0) := by omega
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
    simp [run, step, exec, next, jump, St.setReg, St.reg, hpc, hB.mem, hB.halt, hnow, hr1, hr2, hcap,
      hr3, hB.r4, hB.r7, hB.ab, hB.late, hB.ill, hB.pulled, hB.pushed, hB.evs, hB.cmp, aluOp, land7,
      outCount_nil, hfin, brTgt, fld, bt, isIn, iIdx, w16, hd, Nat.add_assoc, ht] <;> omega

/-! ## Transmit -/

/-- A timed pin action that is not late fires at `floor(T)`. -/
theorem pinAct_ok (s : St) (o a : Nat) (h : max s.now (s.cmp o).fire + 1 ≤ s.floorT) :
    pinAct s true o a =
      let u := s.cmp o
      let (oe, lv) := if a = 0 then (true, false) else if a = 1 then (true, true)
        else if a = 2 then (false, u.lvl) else (true, !u.lvl)
      { s with now := max s.now u.fire + 1, pc := (s.pc + 1) % 512,
               cmp := fun i => if i = o then { lvl := lv, oe := oe, fire := s.floorT } else s.cmp i,
               evs := s.evs ++ [{ cyc := s.floorT, o := o, oe := oe, lvl := lv }] } := by
  have h1 : (if !true || s.floorT ≤ max s.now (s.cmp o).fire + L then max s.now (s.cmp o).fire + L
      else s.floorT) = s.floorT := by
    by_cases hc : s.floorT ≤ max s.now (s.cmp o).fire + 1
    · simp [L, hc]; omega
    · simp [L, hc]
  have h2 : (true && decide (s.floorT < max s.now (s.cmp o).fire + L)) = false := by
    simp only [L, Bool.true_and]; exact decide_eq_false (by omega)
  simp only [pinAct, h1, h2, Bool.or_false]

theorem oIdx11 : oIdx 11 = 9 := rfl

/-- One pass of the bit loop (`PUT r1, @IO3, +P0; DJNZ r3`). -/
theorem put_iter (env : Env) (d m v c f : Nat) (lv : Bool) (s : St) (hX : Tx d s) (hpc : s.pc = 44)
    (hnow : s.now = c) (hr3 : s.regs 3 = m + 1) (hm : m < 8) (hr1 : s.regs 1 = v) (hv : v < 65536)
    (hc : s.cmp 9 = { lvl := lv, oe := true, fire := f })
    (h1 : c ≤ f + 3) (h2 : f + 13 ≤ s.floorT) (_hd : 104 ≤ d) :
    let s' := run env 2 s
    Tx d s' ∧ s'.pc = (if m = 0 then 46 else 44) ∧ s'.now = max c f + (if m = 0 then 2 else 3) ∧
      s'.regs 3 = m ∧ s'.regs 1 = v / 2 ∧ s'.T = s.T + 32 * d ∧
      s'.cmp 9 = { lvl := bt v 0, oe := true, fire := s.floorT } ∧
      s'.evs = s.evs ++ [{ cyc := s.floorT, o := 9, oe := true, lvl := bt v 0 }] ∧
      s'.pulled = s.pulled ∧ s'.pushed = s.pushed := by
  have hs : step env s = exec env (.put true 1 false true 0 11) s := by
    simp [step, hX.halt, hX.mem, hpc]
  have hp0 := pinAct_ok s 9 0 (by rw [hc, hnow]; simp; omega)
  have hp1 := pinAct_ok s 9 1 (by rw [hc, hnow]; simp; omega)
  have hv' : (m + 1 + 65535) % 65536 = m := by omega
  simp only [run, hs]
  by_cases hm0 : m = 0
  · subst hm0
    cases hb : bt v 0 <;>
    refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
      simp [step, exec, next, St.setReg, St.reg, addP, hpc, hX.mem, hX.halt, hX.r7, hX.ab, hX.late,
        hX.ill, hX.p0, hr1, hr3, hnow, hc, hb, w16, hv', oIdx11, hp0, hp1] <;> omega
  · cases hb : bt v 0 <;>
    refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
      simp [step, exec, jump, St.setReg, St.reg, addP, hpc, hX.mem, hX.halt, hX.r7, hX.ab,
        hX.late, hX.ill, hX.p0, hr1, hr3, hnow, hc, hb, w16, brTgt, hv', hm0, oIdx11, hp0, hp1] <;> omega

theorem bt_div2 (v i : Nat) : bt (v / 2) i = bt v (i + 1) := by
  simp [bt, Nat.div_div_eq_div_mul, Nat.pow_succ, Nat.mul_comm]

/-- The bit event `i` of the loop that starts with `T = T0` and shift value `v`. -/
def bitEv (T0 d v i : Nat) : PinEv := { cyc := (T0 + 32 * d * i) / 256, o := 9, oe := true, lvl := bt v i }

theorem bitEv_shift (T d v i : Nat) : bitEv (T + 32 * d) d (v / 2) i = bitEv T d v (i + 1) := by
  simp only [bitEv, bt_div2, PinEv.mk.injEq, and_true]
  rw [Nat.mul_succ (32 * d) i]; congr 1; omega

/-- The whole bit loop: `m + 1` passes. -/
theorem put_loop (env : Env) (d : Nat) (hd : 104 ≤ d) : ∀ (m : Nat) (s : St) (v c f : Nat) (lv : Bool),
    m < 8 → Tx d s → s.pc = 44 → s.now = c → s.regs 3 = m + 1 → s.regs 1 = v → v < 65536 →
    s.cmp 9 = { lvl := lv, oe := true, fire := f } → c ≤ f + 3 → f + 13 ≤ s.floorT →
    Tx d (run env (2 * (m + 1)) s) ∧ (run env (2 * (m + 1)) s).pc = 46 ∧
      (run env (2 * (m + 1)) s).now + 8 ≤ (s.T + 32 * d * m) / 256 ∧
      (run env (2 * (m + 1)) s).regs 3 = 0 ∧
      (run env (2 * (m + 1)) s).regs 1 = v / 2 ^ (m + 1) ∧
      (run env (2 * (m + 1)) s).T = s.T + 32 * d * (m + 1) ∧
      (run env (2 * (m + 1)) s).cmp 9 = { lvl := bt v m, oe := true, fire := (s.T + 32 * d * m) / 256 } ∧
      (run env (2 * (m + 1)) s).evs = s.evs ++ (List.range (m + 1)).map (bitEv s.T d v) ∧
      (run env (2 * (m + 1)) s).pulled = s.pulled ∧ (run env (2 * (m + 1)) s).pushed = s.pushed := by
  intro m
  induction m with
  | zero =>
    intro s v c f lv hm hX hpc hnow hr3 hr1 hv hc h1 h2
    obtain ⟨hX', hpc', hnow', hr3', hr1', hT', hc', hevs', hpl', hpu'⟩ :=
      put_iter env d 0 v c f lv s hX hpc hnow hr3 (by omega) hr1 hv hc h1 h2 hd
    simp only [ite_true] at hpc' hnow'
    simp only [St.floorT] at h2
    rw [show 2 * (0 + 1) = 2 from rfl]
    refine ⟨hX', hpc', ?_, hr3', ?_, ?_, ?_, ?_, hpl', hpu'⟩
    · simp only [Nat.mul_zero, Nat.add_zero]; omega
    · simpa using hr1'
    · simpa using hT'
    · simpa [St.floorT] using hc'
    · simp [hevs', bitEv, St.floorT]
  | succ m ih =>
    intro s v c f lv hm hX hpc hnow hr3 hr1 hv hc h1 h2
    obtain ⟨hX', hpc', hnow', hr3', hr1', hT', hc', hevs', hpl', hpu'⟩ :=
      put_iter env d (m + 1) v c f lv s hX hpc hnow hr3 (by omega) hr1 hv hc h1 h2 hd
    simp only [Nat.add_one_ne_zero, ite_false] at hpc' hnow'
    simp only [St.floorT] at h2
    have hfl : (run env 2 s).floorT = (s.T + 32 * d) / 256 := by simp [St.floorT, hT']
    obtain ⟨hX2, hpc2, hnow2, hr32, hr12, hT2, hc2, hevs2, hpl2, hpu2⟩ :=
      ih (run env 2 s) (v / 2) (max c f + 3) s.floorT (bt v 0) (by omega) hX' hpc' hnow' hr3' hr1'
        (by omega) hc' (by simp only [St.floorT]; omega)
        (by rw [hfl]; simp only [St.floorT]; omega)
    have hm1 : 32 * d * (m + 1) = 32 * d * m + 32 * d := Nat.mul_succ _ _
    have hm2 : 32 * d * (m + 1 + 1) = 32 * d * (m + 1) + 32 * d := Nat.mul_succ _ _
    rw [show 2 * (m + 1 + 1) = 2 + 2 * (m + 1) by omega, run_add]
    rw [hT'] at hnow2 hT2 hc2 hevs2
    refine ⟨hX2, hpc2, ?_, hr32, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [hm1]; omega
    · rw [hr12, Nat.div_div_eq_div_mul, ← Nat.pow_succ']
    · rw [hT2]; omega
    · rw [hc2, bt_div2]
      simp only [Cmp.mk.injEq, true_and]
      congr 1; omega
    · have hshift : (List.range (m + 1)).map (bitEv (s.T + 32 * d) d (v / 2)) =
          (List.range (m + 1)).map (bitEv s.T d v ∘ Nat.succ) :=
        List.map_congr_left (fun i _ => bitEv_shift s.T d v i)
      have h0 : ({ cyc := s.floorT, o := 9, oe := true, lvl := bt v 0 } : PinEv) = bitEv s.T d v 0 := by
        simp [bitEv, St.floorT]
      rw [hevs2, hevs', hshift, List.range_succ_eq_map (n := m + 1), List.map_cons, ← List.map_map, h0,
        List.append_assoc, List.singleton_append]
    · rw [hpl2, hpl']
    · rw [hpu2, hpu']
theorem and256 (b : Nat) (h : b < 256) : b &&& 256 = 0 := by
  apply Nat.eq_of_testBit_eq
  intro i
  rw [Nat.testBit_and, show (256 : Nat) = 2 ^ 8 from rfl, Nat.testBit_two_pow, Nat.zero_testBit]
  by_cases hi : i = 8
  · subst hi; simp [Nat.testBit_lt_two_pow (show b < 2 ^ 8 by simpa using h)]
  · simp [Ne.symm hi]

/-- The events of one UART 8N1 frame of byte `b` whose start bit fires at
`floor(T0)`, with bit period `P0 = 32 * d` (units of 1/256 cycle). -/
def frame (T0 d b : Nat) : List PinEv :=
  [{ cyc := T0 / 256, o := 9, oe := true, lvl := false }] ++
  (List.range 8).map (bitEv (T0 + 32 * d) d b) ++
  [{ cyc := (T0 + 32 * d * 9) / 256, o := 9, oe := true, lvl := true }]

/-- One byte: from `next` (word 38) back to `next`. -/
theorem byte_block (env : Env) (d c f t t' b w : Nat) (lv : Bool) (s : St) (hX : Tx d s)
    (hpc : s.pc = 38) (hnow : s.now = c) (hr3 : s.regs 3 < 256)
    (hc : s.cmp 9 = { lvl := lv, oe := true, fire := f })
    (h1 : c + 6 ≤ s.floorT) (h2 : f + 1 ≤ s.floorT) (hd : 104 ≤ d)
    (hfin : env.fin[s.pulled]? = some (t, b)) (ht : t ≤ c) (hb : b < 256)
    (hfin' : env.fin[s.pulled + 1]? = some (t', w)) (ht' : t' ≤ c) :
    let s' := run env 24 s
    Tx d s' ∧ s'.pc = 38 ∧ s'.now = (s.T + 32 * d * 8) / 256 + 3 ∧ s'.regs 3 = 0 ∧
      s'.T = s.T + 32 * d * 10 ∧
      s'.cmp 9 = { lvl := true, oe := true, fire := (s.T + 32 * d * 9) / 256 } ∧
      s'.evs = s.evs ++ frame s.T d b ∧ s'.pulled = s.pulled + 1 ∧ s'.pushed = s.pushed := by
  simp only [St.floorT] at h1 h2
  -- PULL, MOV, AND, BNZ (not taken), LDI r3, 8
  have e5 : Tx d (run env 5 s) ∧ (run env 5 s).pc = 43 ∧ (run env 5 s).now = c + 5 ∧
      (run env 5 s).regs 1 = b ∧ (run env 5 s).regs 3 = 8 ∧ (run env 5 s).T = s.T ∧
      (run env 5 s).cmp 9 = s.cmp 9 ∧ (run env 5 s).evs = s.evs ∧
      (run env 5 s).pulled = s.pulled + 1 ∧ (run env 5 s).pushed = s.pushed := by
    have hmx : max c t = c := by omega
    have hb' : b % 65536 = b := by omega
    have h3 : s.regs 3 / 256 = 0 := by omega
    refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
      simp [run, step, exec, next, St.setReg, St.reg, hpc, hX.mem, hX.halt, hX.r7, hX.ab, hX.late,
        hX.ill, hX.p0, hnow, hfin, hmx, aluOp, w16, hb', and256 b hb, h3] <;> omega
  obtain ⟨hX5, hpc5, hnow5, hr15, hr35, hT5, hc5, hevs5, hpl5, hpu5⟩ := e5
  -- PIN @IO3, LOW, +P0 (start bit)
  have hs6 : step env (run env 5 s) = exec env (.pin true 0 true 0 11) (run env 5 s) := by
    simp [step, hX5.halt, hX5.mem, hpc5]
  have hp6 := pinAct_ok (run env 5 s) 9 0
    (by rw [hc5, hc, hnow5]; simp only [St.floorT, hT5]; omega)
  have e6 : run env 6 s = run env 1 (run env 5 s) := by rw [← run_add]
  have hX6 : Tx d (run env 6 s) ∧ (run env 6 s).pc = 44 ∧ (run env 6 s).now = max (c + 5) f + 1 ∧
      (run env 6 s).regs 1 = b ∧ (run env 6 s).regs 3 = 8 ∧ (run env 6 s).T = s.T + 32 * d ∧
      (run env 6 s).cmp 9 = { lvl := false, oe := true, fire := s.T / 256 } ∧
      (run env 6 s).evs = s.evs ++ [{ cyc := s.T / 256, o := 9, oe := true, lvl := false }] ∧
      (run env 6 s).pulled = s.pulled + 1 ∧ (run env 6 s).pushed = s.pushed := by
    rw [e6, run_one, hs6]
    refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
      simp [exec, addP, oIdx11, hp6, hX5.halt, hX5.mem, hX5.r7, hX5.ab, hX5.late, hX5.ill,
        hX5.p0, hpc5, hnow5, hr15, hr35, hT5, hc5, hc, hevs5, hpl5, hpu5, St.floorT]
  obtain ⟨hX6', hpc6, hnow6, hr16, hr36, hT6, hc6, hevs6, hpl6, hpu6⟩ := hX6
  -- the bit loop, 8 passes
  obtain ⟨hX22, hpc22, hnow22, hr322, hr122, hT22, hc22, hevs22, hpl22, hpu22⟩ :=
    put_loop env d hd 7 (run env 6 s) b (max (c + 5) f + 1) (s.T / 256) false (by omega) hX6' hpc6
      hnow6 hr36 hr16 (by omega) hc6 (by omega) (by simp only [St.floorT, hT6]; omega)
  rw [hT6] at hnow22 hT22 hc22 hevs22
  simp only [show 2 * (7 + 1) = 16 from rfl] at hX22 hpc22 hnow22 hr322 hT22 hc22 hevs22 hpl22 hpu22
  have e22 : run env 22 s = run env 16 (run env 6 s) := by rw [← run_add]
  rw [← e22] at hX22 hpc22 hnow22 hr322 hT22 hc22 hevs22 hpl22 hpu22
  -- PIN @IO3, HIGH, +P0 (stop bit), then BF C_NFE (taken)
  have hs23 : step env (run env 22 s) = exec env (.pin true 1 true 0 11) (run env 22 s) := by
    simp [step, hX22.halt, hX22.mem, hpc22]
  have hp23 := pinAct_ok (run env 22 s) 9 1
    (by rw [hc22]; simp only [St.floorT, hT22]; omega)
  have e24 : run env 24 s = run env 2 (run env 22 s) := by rw [← run_add]
  have hfe : ¬ (s.T + 32 * d * 8) / 256 + 1 < t' := by omega
  have hfold : s.T + 32 * d + 32 * d * 7 = s.T + 32 * d * 8 := by omega
  have hfold2 : s.T + 32 * d + 32 * d * 8 = s.T + 32 * d * 9 := by omega
  have hfold3 : s.T + 32 * d * 9 + 32 * d = s.T + 32 * d * 10 := by omega
  have hmx : max (run env 22 s).now ((s.T + 32 * d * 8) / 256) = (s.T + 32 * d * 8) / 256 := by
    rw [show s.T + 32 * d + 32 * d * 7 = s.T + 32 * d * 8 by omega] at hnow22; omega
  rw [e24, run_two, hs23]
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_⟩ <;>
    simp [exec, addP, oIdx11, hp23, step, jump, brTgt, hX22.halt, hX22.mem, hX22.r7,
      hX22.ab, hX22.late, hX22.ill, hX22.p0, hpc22, hr322, hT22, hc22, hevs22, hpl22, hpu22, hfin',
      St.floorT, hfold, hfold2, hfold3, hmx, hfe, hpl6, hevs6, frame] <;> omega

/-- The frames of the bytes `bs`, back to back, the first start bit at
`floor(T0)`. -/
def frames (T0 d : Nat) : List Nat → List PinEv
  | [] => []
  | b :: bs => frame T0 d b ++ frames (T0 + 32 * d * 10) d bs

/-- All bytes: from `next` with the first byte, to `next` with the end word. -/
theorem bytes_phase (env : Env) (d : Nat) (hd : 104 ≤ d) : ∀ (bs : List Nat) (s : St) (c f : Nat)
    (lv : Bool), Tx d s → s.pc = 38 → s.now = c → s.regs 3 < 256 →
    s.cmp 9 = { lvl := lv, oe := true, fire := f } → c + 6 ≤ s.floorT → f + 1 ≤ s.floorT →
    (∀ b ∈ bs, b < 256) →
    (∀ j, j ≤ bs.length → ∃ t, t ≤ c ∧ env.fin[s.pulled + j]? = some (t, (bs ++ [256]).getD j 0)) →
    ∃ N c' f' lv', Tx d (run env N s) ∧ (run env N s).pc = 38 ∧ (run env N s).now = c' ∧
      (run env N s).regs 3 < 256 ∧ (run env N s).cmp 9 = { lvl := lv', oe := true, fire := f' } ∧
      c' + 6 ≤ (run env N s).floorT ∧ f' + 1 ≤ (run env N s).floorT ∧ c ≤ c' ∧
      (run env N s).T = s.T + 32 * d * 10 * bs.length ∧
      (run env N s).evs = s.evs ++ frames s.T d bs ∧
      (run env N s).pulled = s.pulled + bs.length ∧ (run env N s).pushed = s.pushed := by
  intro bs
  induction bs with
  | nil =>
    intro s c f lv hX hpc hnow hr3 hc h1 h2 _ _
    exact ⟨0, c, f, lv, hX, hpc, hnow, hr3, hc, h1, h2, Nat.le_refl c, by simp [run],
      by simp [run, frames], by simp [run], by simp [run]⟩
  | cons b bs ih =>
    intro s c f lv hX hpc hnow hr3 hc h1 h2 hbs hfin
    obtain ⟨t, ht, hf0⟩ := hfin 0 (by simp)
    obtain ⟨t', ht', hf1⟩ := hfin 1 (by simp)
    simp only [List.cons_append, List.getD_cons_zero, List.getD_cons_succ, Nat.add_zero] at hf0 hf1
    obtain ⟨hX1, hpc1, hnow1, hr31, hT1, hc1, hevs1, hpl1, hpu1⟩ :=
      byte_block env d c f t t' b _ lv s hX hpc hnow hr3 hc h1 h2 hd hf0 ht (hbs b (by simp)) hf1 ht'
    simp only [St.floorT] at h1 h2
    have hm1 : 32 * d * 8 + 64 * d = 32 * d * 10 := by omega
    obtain ⟨N, c', f', lv', hX2, hpc2, hnow2, hr32, hc2, h12, h22, hcc, hT2, hevs2, hpl2, hpu2⟩ :=
      ih (run env 24 s) ((s.T + 32 * d * 8) / 256 + 3) ((s.T + 32 * d * 9) / 256) true hX1 hpc1
        hnow1 (by omega) hc1 (by simp only [St.floorT, hT1]; omega)
        (by simp only [St.floorT, hT1]; omega) (fun b hb => hbs b (by simp [hb]))
        (by
          intro j hj
          obtain ⟨u, hu, hfj⟩ := hfin (j + 1) (by simp; omega)
          refine ⟨u, by omega, ?_⟩
          rw [hpl1, Nat.add_assoc, Nat.add_comm 1 j]
          simpa using hfj)
    refine ⟨24 + N, c', f', lv', ?_⟩
    rw [run_add]
    refine ⟨hX2, hpc2, hnow2, hr32, hc2, h12, h22, by omega, ?_, ?_, ?_, ?_⟩
    · rw [hT2, hT1]; simp only [List.length_cons, Nat.mul_succ]; omega
    · rw [hevs2, hevs1, hT1, List.append_assoc]; rfl
    · rw [hpl2, hpl1]; simp; omega
    · rw [hpu2, hpu1]

/-- The end word (bit 8 set): `PULL`, `MOV`, `AND`, `BNZ done`, `WAITT`, `HALT`. -/
theorem end_block (env : Env) (d c t : Nat) (s : St) (hX : Tx d s) (hpc : s.pc = 38)
    (hnow : s.now = c) (hfin : env.fin[s.pulled]? = some (t, 256)) :
    (run env 6 s).halted = true ∧ (run env 6 s).fIll = false ∧ (run env 6 s).fLate = false ∧
      (run env 6 s).evs = s.evs ∧ (run env 6 s).pushed = s.pushed := by
  have h256 : (256 : Nat) &&& 256 = 256 := by decide
  refine ⟨?_, ?_, ?_, ?_, ?_⟩ <;>
    simp [run, step, exec, next, jump, St.setReg, St.reg, hpc, hX.mem, hX.halt, hX.r7, hX.late,
      hX.ill, hnow, hfin, aluOp, w16, h256, brTgt]

/-! ## Main theorem -/

/-- The sync input on IN0, in engine cycles (bus cycle + `S`): five falling
edges `y0 .. y4` and no other falling edge from the first `ARM` on. The first
edge comes inside the first `WAITE` window. Gaps are from 6 to 19998 cycles.
The measured span `d = y4 - y0` (8 bit periods) is from 104 to 65535 cycles. -/
structure SyncIn (env : Env) (n y0 y1 y2 y3 y4 : Nat) : Prop where
  f0 : fall env y0 = true
  f1 : fall env y1 = true
  f2 : fall env y2 = true
  f3 : fall env y3 = true
  f4 : fall env y4 = true
  quiet : ∀ z, n + 8 ≤ z → z < y4 → z ≠ y0 → z ≠ y1 → z ≠ y2 → z ≠ y3 → fall env z = false
  s0 : n + 10 ≤ y0
  s1 : y0 ≤ n + 4008
  g1 : y0 + 6 ≤ y1
  g2 : y1 + 6 ≤ y2
  g3 : y2 + 6 ≤ y3
  g4 : y3 + 6 ≤ y4
  h1 : y1 ≤ y0 + 19998
  h2 : y2 ≤ y1 + 19998
  h3 : y3 ≤ y2 + 19998
  h4 : y4 ≤ y3 + 19998
  dlo : y0 + 104 ≤ y4
  dhi : y4 ≤ y0 + 65535

theorem fifo_at (env : Env) (bs : List Nat) (y : Nat) (hw : env.fin.map Prod.snd = bs ++ [256])
    (ht : ∀ p ∈ env.fin, p.1 ≤ y) (j : Nat) (hj : j ≤ bs.length) :
    ∃ t, t ≤ y ∧ env.fin[j]? = some (t, (bs ++ [256]).getD j 0) := by
  have hl : env.fin.length = bs.length + 1 := by
    have := congrArg List.length hw; simpa using this
  have hj' : j < env.fin.length := by omega
  refine ⟨env.fin[j].1, ht _ (List.getElem_mem hj'), ?_⟩
  rw [List.getElem?_eq_getElem hj']
  have h2 : env.fin[j].2 = (bs ++ [256]).getD j 0 := by
    have := congrArg (fun l => l.getD j 0) hw
    rw [← this]
    simp [List.getD_eq_getElem?_getD, List.getElem?_eq_getElem hj']
  rw [← h2]

/-- Auto-baud: the program measures `d = y4 - y0` and sends every host byte as
a UART 8N1 frame at bit period `d / 8`, back to back, with no late pin action.
The first start bit fires at `floor(T0 / 256)` with
`T0 = 256 * (y4 - 2) + 64 * d`, that is bus cycle `e0 + floor(10 * d / 8)` for
the first sync edge at bus cycle `e0 = y0 - 2`. -/
theorem autobaud_frames (env : Env) (n y0 y1 y2 y3 y4 : Nat) (bs : List Nat)
    (hS : SyncIn env n y0 y1 y2 y3 y4) (hbs : ∀ b ∈ bs, b < 256)
    (hw : env.fin.map Prod.snd = bs ++ [256]) (ht : ∀ p ∈ env.fin, p.1 ≤ y4) :
    ∃ N, (run env N (start abMem n)).halted = true ∧ (run env N (start abMem n)).fIll = false ∧
      (run env N (start abMem n)).fLate = false ∧
      (run env N (start abMem n)).pushed = [(y4 + 5, y4 - y0)] ∧
      (run env N (start abMem n)).evs =
        ev0 n :: frames ((y4 - 2) * 256 + 64 * (y4 - y0)) (y4 - y0) bs := by
  obtain ⟨hf0, hf1, hf2, hf3, hf4, hq, s0, s1, g1, g2, g3, g4, h1, h2, h3, h4, dlo, dhi⟩ := hS
  -- start up to the first WAITE
  obtain ⟨hB10, hpc10, hnow10, hT10, hk10, hr310⟩ := init_block env n
  -- first sync edge
  obtain ⟨hB13, hpc13, hnow13, hr113, hcap13, hr313, hk13⟩ :=
    waite0_block env n y0 _ hB10 hpc10 hnow10 hT10 hk10 hr310 hf0
      (fun z hz1 hz2 => hq z hz1 (by omega) (by omega) (by omega) (by omega) (by omega))
      s0 s1
  -- edges 1 .. 4
  obtain ⟨hBa, hpca, hnowa, hr1a, hr2a, hcapa, hr3a, hka⟩ :=
    edge_block env n y0 y1 (y0 + 3) 3 _ hB13 hpc13 hnow13 hcap13 hr313 (by omega) hk13 hf1
      (fun z hz1 hz2 => hq z (by omega) (by omega) (by omega) (by omega) (by omega) (by omega))
      (by omega) (by omega) (by omega) h1
  simp only [show (3 : Nat) ≠ 0 by decide, ite_false] at hpca hnowa
  obtain ⟨hBb, hpcb, hnowb, hr1b, hr2b, hcapb, hr3b, hkb⟩ :=
    edge_block env n y1 y2 (y1 + 4) 2 _ hBa hpca hnowa hcapa hr3a (by omega) hka hf2
      (fun z hz1 hz2 => hq z (by omega) (by omega) (by omega) (by omega) (by omega) (by omega))
      (by omega) (by omega) (by omega) h2
  simp only [show (2 : Nat) ≠ 0 by decide, ite_false] at hpcb hnowb
  obtain ⟨hBc, hpcc, hnowc, hr1c, hr2c, hcapc, hr3c, hkc⟩ :=
    edge_block env n y2 y3 (y2 + 4) 1 _ hBb hpcb hnowb hcapb hr3b (by omega) hkb hf3
      (fun z hz1 hz2 => hq z (by omega) (by omega) (by omega) (by omega) (by omega) (by omega))
      (by omega) (by omega) (by omega) h3
  simp only [show (1 : Nat) ≠ 0 by decide, ite_false] at hpcc hnowc
  obtain ⟨hBd, hpcd, hnowd, hr1d, hr2d, hcapd, hr3d, hkd⟩ :=
    edge_block env n y3 y4 (y3 + 4) 0 _ hBc hpcc hnowc hcapc hr3c (by omega) hkc hf4
      (fun z hz1 hz2 => hq z (by omega) (by omega) (by omega) (by omega) (by omega) (by omega))
      (by omega) (by omega) (by omega) h4
  simp only [ite_true] at hpcd hnowd
  -- measurement
  obtain ⟨t0, ht0, hfin0⟩ := fifo_at env bs y4 hw ht 0 (by omega)
  obtain ⟨hXm, hpcm, hnowm, hTm, hr3m, hplm, hpum, hevsm, hcm⟩ :=
    measure_block env n y0 y4 t0 _ _ hBd hpcd hnowd (by rw [hr1d, hr1c, hr1b, hr1a, hr113]) hr2d
      hcapd hr3d (by omega) (by omega) dhi hfin0 (by omega)
  -- the bytes
  obtain ⟨N, c', f', lv', hXb, hpcb', hnowb', hr3b', hcb, h1b, h2b, hcc, hTb, hevsb, hplb, hpub⟩ :=
    bytes_phase env (y4 - y0) (by omega) bs _ (y4 + 18) (n + 7) true hXm hpcm hnowm (by omega) hcm
      (by simp only [St.floorT, hTm]; omega) (by simp only [St.floorT, hTm]; omega) hbs
      (by
        intro j hj
        obtain ⟨t, htj, hfj⟩ := fifo_at env bs y4 hw ht j hj
        exact ⟨t, by omega, by rw [hplm, Nat.zero_add]; exact hfj⟩)
  -- the end word
  obtain ⟨te, hte, hfe⟩ := fifo_at env bs y4 hw ht bs.length (Nat.le_refl _)
  have hfe' : env.fin[(run env N (run env 14 (run env 5 (run env 5 (run env 5 (run env 5
      (run env 3 (run env 10 (start abMem n))))))))).pulled]? = some (te, 256) := by
    rw [hplb, hplm, Nat.zero_add, hfe]; simp
  obtain ⟨hhe, hie, hle, heve, hpue⟩ := end_block env (y4 - y0) c' te _ hXb hpcb' hnowb' hfe'
  refine ⟨10 + 3 + 5 + 5 + 5 + 5 + 14 + N + 6, ?_⟩
  simp only [run_add]
  refine ⟨hhe, hie, hle, by rw [hpue, hpub, hpum], ?_⟩
  rw [heve, hevsb, hevsm, hTm]; rfl

/-! ## Closed form -/

/-- Level of bit `k` of a UART 8N1 frame of byte `b`: start (0), data LSB
first (1 .. 8), stop (9). -/
def uartBit (b k : Nat) : Bool := if k = 0 then false else if k ≤ 8 then bt b (k - 1) else true

/-- UART 8N1 frames of `bs`, back to back on IO3. Edge `k` of byte `j` is at
bus cycle `e0 + floor((M + 10 * j + k) * d / 8)`: bit period `d / 8`. -/
def uartLine (e0 d M : Nat) : List Nat → List PinEv
  | [] => []
  | b :: bs => (List.range 10).map (fun k =>
      { cyc := e0 + (M + k) * d / 8, o := 9, oe := true, lvl := uartBit b k }) ++
      uartLine e0 d (M + 10) bs

theorem cyc_eq (e0 d M k : Nat) : (256 * e0 + 32 * d * M + 32 * d * k) / 256 = e0 + (M + k) * d / 8 := by
  have h : 32 * d * M + 32 * d * k = 32 * ((M + k) * d) := by grind
  rw [Nat.add_assoc, h]
  omega

theorem frame_gen (T0 d b : Nat) :
    frame T0 d b = (List.range 10).map (fun k =>
      { cyc := (T0 + 32 * d * k) / 256, o := 9, oe := true, lvl := uartBit b k }) := by
  unfold frame
  rw [show List.range 10 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9] from rfl,
    show List.range 8 = [0, 1, 2, 3, 4, 5, 6, 7] from rfl]
  simp only [bitEv, uartBit, List.map, List.cons_append, List.nil_append]
  simp only [List.cons.injEq, PinEv.mk.injEq, and_true, true_and]
  simp
  and_intros <;> omega

theorem frame_eq (e0 d M b : Nat) :
    frame (256 * e0 + 32 * d * M) d b =
      (List.range 10).map (fun k => { cyc := e0 + (M + k) * d / 8, o := 9, oe := true, lvl := uartBit b k }) := by
  rw [frame_gen]
  apply List.map_congr_left
  intro k _
  rw [cyc_eq]

theorem frames_eq (e0 d : Nat) : ∀ (bs : List Nat) (M : Nat),
    frames (256 * e0 + 32 * d * M) d bs = uartLine e0 d M bs := by
  intro bs
  induction bs with
  | nil => intro M; rfl
  | cons b bs ih =>
    intro M
    simp only [frames, uartLine, frame_eq]
    congr 1
    rw [← ih (M + 10)]
    congr 1
    rw [Nat.mul_add, Nat.add_assoc]

/-- **Auto-baud reply.** For every sync input on IN0 with measured span
`d = y4 - y0` from 104 to 65535 cycles (bit period `d / 8` from 13 to
8191.875 cycles), and for every list of bytes from the host, the program:

* pushes `d` to the host,
* sends each byte as a UART 8N1 frame on IO3, back to back: edge `k` of byte
  `j` is at bus cycle `e0 + floor((10 + 10 * j + k) * d / 8)`, with `e0 = y0 - 2`
  the bus cycle of the first sync edge,
* sets no `LATE` flag and halts without `ILL`.

The first event is the idle-high `PIN` of word 6. -/
theorem autobaud_reply (env : Env) (n y0 y1 y2 y3 y4 : Nat) (bs : List Nat)
    (hS : SyncIn env n y0 y1 y2 y3 y4) (hbs : ∀ b ∈ bs, b < 256)
    (hw : env.fin.map Prod.snd = bs ++ [256]) (ht : ∀ p ∈ env.fin, p.1 ≤ y4) :
    ∃ N, (run env N (start abMem n)).halted = true ∧ (run env N (start abMem n)).fIll = false ∧
      (run env N (start abMem n)).fLate = false ∧
      (run env N (start abMem n)).pushed = [(y4 + 5, y4 - y0)] ∧
      (run env N (start abMem n)).evs = ev0 n :: uartLine (y0 - 2) (y4 - y0) 10 bs := by
  obtain ⟨N, h1, h2, h3, h4, h5⟩ := autobaud_frames env n y0 y1 y2 y3 y4 bs hS hbs hw ht
  refine ⟨N, h1, h2, h3, h4, ?_⟩
  have := hS.s0
  have := hS.dlo
  rw [h5, show (y4 - 2) * 256 + 64 * (y4 - y0) = 256 * (y0 - 2) + 32 * (y4 - y0) * 10 by omega,
    frames_eq]

end ProtoEmu.Isa.Autobaud
