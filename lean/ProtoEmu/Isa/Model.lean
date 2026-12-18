/-!
# ISA v0 execution model

One engine, as in `docs/isa.md`. One rule per instruction. `exec` takes an
instruction that issues at cycle `now` and gives the state at the cycle in
which the next instruction issues ("Cycle counts" in `docs/isa.md`).

Time model:

* Time values (`now`, `T`, `CAP`, fire cycles, edge cycles) are unbounded
  `Nat` cycle numbers. The RTL keeps them modulo 2^16 and compares them with a
  signed 16-bit difference. The two agree while every compared pair is less
  than 2^15 cycles apart. The assembler checks this ("Time arithmetic").
* `T` and `P0`..`P3` are in units of 1/256 cycle. `floor(T)` is `T / 256`.
* Registers `r1`..`r7` are 16-bit values. A timestamp that goes into a
  register is reduced modulo 2^16.

The capture units are lazy. A unit stores the first cycle from which it
counts edges (`since`). Its `seen` bit and timestamp follow from the input
waveform. `WAITE` and `ARM` read them when they issue.

The environment gives the input bus levels for every cycle, the words that
the host puts into the FIFO from the host, and the cycles at which the host
takes words from the FIFO to the host.
-/

namespace ProtoEmu.Isa

/-- Synchronizer stages: an input edge at bus cycle `e` reaches the engine
in cycle `e + S`. -/
def S : Nat := 2
/-- Load-to-pin latency of a compare unit. -/
def L : Nat := 1

/-- Bits `lo .. lo + n - 1` of `w`. -/
def fld (w lo n : Nat) : Nat := w / 2 ^ lo % 2 ^ n
/-- Bit `i` of `w`. -/
def bt (w i : Nat) : Bool := w / 2 ^ i % 2 == 1

/-- `v` modulo 2^16. -/
def w16 (v : Nat) : Nat := v % 65536

/-! ## Instructions -/

inductive Instr where
  | nop | halt | tnow | tcap | clrf
  | abrt (x : Nat) | arm (x : Nat) | waitt
  | ldp (q x y : Nat) | dlyp (q : Nat)
  | dly (imm : Nat) | dlyr (x : Nat)
  /-- `a`: 0 low, 1 high, 2 release, 3 toggle. -/
  | pin (timed : Bool) (a : Nat) (d : Bool) (q p : Nat)
  | put (timed : Bool) (x : Nat) (msb d : Bool) (q p : Nat)
  | get (timed : Bool) (x : Nat) (msb d : Bool) (q p : Nat)
  | waite (t : Bool) (x p : Nat)
  | ldi (x : Nat) (h : Bool) (imm : Nat)
  /-- `f`: add, sub, and, or, xor, shl, shr, mov. -/
  | alu (x y f : Nat)
  /-- `imm`: the 9-bit field, two's complement. -/
  | addi (x imm : Nat)
  /-- `n` = false: `BZ`. `n` = true: `BNZ`. `off`: the 8-bit field. -/
  | bz (n : Bool) (x off : Nat)
  | bf (c off : Nat)
  | djnz (x off : Nat)
  | jmp (a : Nat)
  | ldm (x y imm : Nat)
  | stm (x y imm : Nat)
  | pull (x : Nat)
  | push (x : Nat)
  deriving Repr, DecidableEq

/-- The pin index names an output pin. -/
def isOut (p : Nat) : Bool := p < 6 || 8 ≤ p
/-- The pin index names an input pin. -/
def isIn (p : Nat) : Bool := p < 4 || 8 ≤ p
/-- Compare unit index of an output pin: OUT0..OUT5, then IO0..IO7. -/
def oIdx (p : Nat) : Nat := if 8 ≤ p then p - 2 else p
/-- Capture unit index of an input pin: IN0..IN3, then IO0..IO7. -/
def iIdx (p : Nat) : Nat := if 8 ≤ p then p - 4 else p

/-- Decode one 16-bit word. `none`: the word halts with `ILL` whatever the
state ("Instruction encoding" and its reserved fields). -/
def decode (w : Nat) : Option Instr :=
  let op := fld w 12 4
  let x11 := fld w 9 3     -- xxx at bits 11..9
  let x10 := fld w 8 3     -- xxx at bits 10..8
  let p := fld w 0 4
  let timed := bt w 11
  let d := bt w 6
  let q := fld w 4 2
  if op = 0 then
    let s := fld w 8 4
    let xs := fld w 4 3
    let ys := fld w 1 3
    if bt w 7 || bt w 0 then none
    else if s = 5 || s = 6 then
      if ys ≠ 0 then none else some (if s = 5 then .abrt xs else .arm xs)
    else if 8 ≤ s ∧ s < 12 then some (.ldp (s - 8) xs ys)
    else if fld w 1 6 ≠ 0 then none
    else match s with
      | 0 => some .nop | 1 => some .halt | 2 => some .tnow | 3 => some .tcap
      | 4 => some .clrf | 7 => some .waitt
      | _ => some (.dlyp (s - 12))
  else if op = 1 then some (.dly (fld w 0 12))
  else if op = 2 then
    if fld w 0 9 ≠ 0 then none else some (.dlyr x11)
  else if op = 3 then
    let a := fld w 9 2
    if !isOut p || (!d && q ≠ 0) || bt w 8 || bt w 7 || (a = 2 && p < 8) then none
    else some (.pin timed a d q p)
  else if op = 4 then
    if !isOut p || (!d && q ≠ 0) then none
    else some (.put timed x10 (bt w 7) d q p)
  else if op = 5 then
    if !isIn p || (!d && q ≠ 0) then none
    else some (.get timed x10 (bt w 7) d q p)
  else if op = 6 then
    if fld w 4 4 ≠ 0 || !isIn p then none else some (.waite timed x10 p)
  else if op = 7 then some (.ldi x11 (bt w 8) (fld w 0 8))
  else if op = 8 then
    if fld w 0 3 ≠ 0 then none else some (.alu x11 (fld w 6 3) (fld w 3 3))
  else if op = 9 then some (.addi x11 (fld w 0 9))
  else if op = 10 then some (.bz (bt w 11) x10 (fld w 0 8))
  else if op = 11 then
    if bt w 8 then none else some (.bf (fld w 9 3) (fld w 0 8))
  else if op = 12 then
    if bt w 11 then none else some (.djnz x10 (fld w 0 8))
  else if op = 13 then
    if fld w 9 3 ≠ 0 then none else some (.jmp (fld w 0 9))
  else if op = 14 then
    if bt w 11 then some (.stm x10 (fld w 5 3) (fld w 0 5))
    else some (.ldm x10 (fld w 5 3) (fld w 0 5))
  else
    if fld w 0 8 ≠ 0 then none
    else if bt w 11 then some (.push x10) else some (.pull x10)

/-! ## Environment and state -/

structure Env where
  /-- `bus u e`: level of input `u` (capture unit index) at bus cycle `e`. -/
  bus : Nat → Nat → Bool
  /-- Words in the FIFO from the host, in order, with the first cycle in
  which the engine sees each word at the head of the FIFO. -/
  fin : List (Nat × Nat)
  /-- Cycles in which the host takes a word from the FIFO to the host. -/
  pops : List Nat

/-- Level of input `u` that the engine sees in cycle `y`. -/
def Env.lvl (env : Env) (u y : Nat) : Bool := env.bus u (y - S)

/-- Input `u` has an edge of kind `mode` (0 rise, 1 fall, 2 any) that
reaches the engine in cycle `y`. -/
def Env.edge (env : Env) (u mode y : Nat) : Bool :=
  let a := env.lvl u (y - 1)
  let b := env.lvl u y
  0 < y && (if mode = 0 then b && !a else if mode = 1 then a && !b else a != b)

/-- The first `y` in `lo .. hi` with `f y`. -/
def firstIn (f : Nat → Bool) (lo hi : Nat) : Option Nat :=
  (List.range' lo (hi + 1 - lo)).find? f

/-- Some `y` in `lo .. hi` has `f y`. -/
def anyIn (f : Nat → Bool) (lo hi : Nat) : Bool :=
  (List.range' lo (hi + 1 - lo)).any f

/-- Compare unit: the last level it drove, the output enable, and the fire
cycle of its last action (pending while the fire cycle is after `now`). -/
structure Cmp where
  lvl : Bool := false
  oe : Bool := false
  fire : Nat := 0
  deriving Repr

/-- Capture unit (lazy): enable, edge mode, and the first engine cycle from
which it counts edges. -/
structure Cap where
  en : Bool := false
  mode : Nat := 0
  since : Nat := 0
  deriving Repr

/-- Abort setting. -/
structure Abort where
  en : Bool := false
  mode : Nat := 0
  idx : Nat := 0
  deriving Repr

/-- A pin change: from cycle `cyc` on, compare unit `o` drives `lvl` if `oe`,
else it releases the pin. -/
structure PinEv where
  cyc : Nat
  o : Nat
  oe : Bool
  lvl : Bool
  deriving Repr, DecidableEq

structure St where
  now : Nat
  pc : Nat := 0
  regs : Nat → Nat := fun _ => 0
  T : Nat := 0
  P : Nat → Nat := fun _ => 0
  cap : Nat := 0
  mem : Nat → Nat
  fE : Bool := false
  fA : Bool := false
  fLate : Bool := false
  fOvf : Bool := false
  fM : Bool := false
  fIll : Bool := false
  /-- The last cycle in which `CLRF` cleared `M` (edges after it set `M`). -/
  mClr : Nat := 0
  cmp : Nat → Cmp := fun _ => {}
  capu : Nat → Cap := fun _ => {}
  ab : Abort := {}
  /-- Number of words taken from the FIFO from the host. -/
  pulled : Nat := 0
  /-- Words put into the FIFO to the host, with the cycle of each `PUSH`. -/
  pushed : List (Nat × Nat) := []
  evs : List PinEv := []
  halted : Bool := false
  /-- 1 while `PULL` waits for a word that the host never sends. -/
  stuck : Bool := false

def St.reg (s : St) (x : Nat) : Nat := if x = 0 then 0 else s.regs x
def St.setReg (s : St) (x v : Nat) : St :=
  if x = 0 then s else { s with regs := fun i => if i = x then w16 v else s.regs i }
def St.floorT (s : St) : Nat := s.T / 256

/-! ## Helpers -/

/-- Sign-extend an 8-bit branch offset and give the target `pc + 1 + off`,
modulo 512. -/
def brTgt (pc off : Nat) : Nat := (pc + 1 + off + (if off < 128 then 0 else 512 - 256)) % 512

/-- Words in the FIFO to the host at the start of cycle `c`: pushes and
host takes before `c`, in time order. A take from an empty FIFO does
nothing. A push and a take in the same cycle: the take sees the FIFO
before the push. -/
def outCount (pushes : List Nat) (pops : List Nat) (c : Nat) : Nat :=
  let ev := (pushes.filter (· < c)).map (fun t => (t, true)) ++
            (pops.filter (· < c)).map (fun t => (t, false))
  let ev := ev.mergeSort (fun a b => a.1 < b.1 || (a.1 == b.1 && !a.2))
  ev.foldl (fun n e => if e.2 then n + 1 else n - 1) 0

/-- First edge that unit `k` counts, at or before cycle `hi`. -/
def stored (env : Env) (k : Cap) (u hi : Nat) : Option Nat :=
  if k.en then firstIn (env.edge u k.mode) k.since hi else none

/-- A second edge reached unit `k` while `seen` was 1, in a cycle after
`clr` and at or before `hi`. That sets `M`. -/
def secondEdge (env : Env) (k : Cap) (u clr hi : Nat) : Bool :=
  match stored env k u hi with
  | some y => anyIn (env.edge u k.mode) (max (y + 1) (clr + 1)) hi
  | none => false

/-- The abort pin sees its edge in cycle `y`. -/
def abortAt (env : Env) (s : St) (y : Nat) : Bool :=
  s.ab.en && env.edge s.ab.idx s.ab.mode y

/-- Load compare unit `o` with action `a` (0 low, 1 high, 2 release,
3 toggle). The instruction issues at `now`. -/
def pinAct (s : St) (timed : Bool) (o a : Nat) : St :=
  let u := s.cmp o
  let c' := max s.now u.fire
  let f := if !timed || s.floorT ≤ c' + L then c' + L else s.floorT
  let late := timed && decide (s.floorT < c' + L)
  let (oe, lv) :=
    if a = 0 then (true, false) else if a = 1 then (true, true)
    else if a = 2 then (false, u.lvl) else (true, !u.lvl)
  { s with now := c' + 1, pc := (s.pc + 1) % 512,
           fLate := s.fLate || late,
           cmp := fun i => if i = o then { lvl := lv, oe := oe, fire := f } else s.cmp i,
           evs := s.evs ++ [{ cyc := f, o := o, oe := oe, lvl := lv }] }

/-- `T ← T + Pq` if `d`. -/
def addP (s : St) (d : Bool) (q : Nat) : St :=
  if d then { s with T := s.T + s.P q } else s

def ill (s : St) : St := { s with fIll := true, halted := true }
def next (s : St) (n : Nat) : St := { s with now := s.now + n, pc := (s.pc + 1) % 512 }
def jump (s : St) (tgt : Nat) : St := { s with now := s.now + 2, pc := tgt % 512 }

/-! ## Execution -/

def aluOp (f a b : Nat) : Nat :=
  match f with
  | 0 => a + b
  | 1 => a + 65536 - b
  | 2 => Nat.land a b
  | 3 => Nat.lor a b
  | 4 => Nat.xor a b
  | 5 => a * 2 ^ (b % 16)
  | 6 => a / 2 ^ (b % 16)
  | _ => b

def exec (env : Env) (i : Instr) (s : St) : St :=
  let c := s.now
  match i with
  | .nop => next s 1
  | .halt =>
    let h := (List.range 14).foldl (fun m o => max m (s.cmp o).fire) c
    { s with now := h, halted := true }
  | .tnow => { next s 1 with T := c * 256 }
  | .tcap => { next s 1 with T := s.cap * 256 }
  | .clrf => { next s 1 with fE := false, fA := false, fLate := false, fOvf := false,
                             fM := false, mClr := c }
  | .abrt x =>
    let v := s.reg x
    let p := fld v 0 4
    if !isIn p || fld v 4 2 = 3 then ill s
    else { next s 1 with ab := { en := bt v 6, mode := fld v 4 2, idx := iIdx p } }
  | .arm x =>
    let v := s.reg x
    let p := fld v 0 4
    if !isIn p || fld v 4 2 = 3 then ill s
    else
      let u := iIdx p
      let m := secondEdge env (s.capu u) u s.mClr c
      { next s 1 with fM := s.fM || m,
                      capu := fun k => if k = u then
                        { en := bt v 6, mode := fld v 4 2, since := c + 1 } else s.capu k }
  | .waitt => { next s 1 with now := max c s.floorT + 1 }
  | .ldp q x y => { next s 1 with P := fun k => if k = q then s.reg x * 256 + s.reg y % 256 else s.P k }
  | .dlyp q => { next s 1 with T := s.T + s.P q }
  | .dly imm => { next s 1 with T := s.T + imm * 256 }
  | .dlyr x => { next s 1 with T := s.T + s.reg x * 256 }
  | .pin timed a d q p => addP (pinAct s timed (oIdx p) a) d q
  | .put timed x msb d q p =>
    let v := s.reg x
    let b := if msb then bt v 15 else bt v 0
    let s1 := pinAct s timed (oIdx p) (if b then 1 else 0)
    addP (s1.setReg x (if msb then v * 2 else v / 2)) d q
  | .get timed x msb d q p =>
    let y := if timed then max c (s.floorT + S) else c
    let late := timed && decide (s.floorT + S < c)
    let b := env.lvl (iIdx p) y
    let v := s.reg x
    let v' := if msb then v * 2 + (if b then 1 else 0)
              else v / 2 + (if b then 32768 else 0)
    let s1 := { (next s 1).setReg x v' with now := y + 1, fLate := s.fLate || late }
    addP s1 d q
  | .waite t x p =>
    let u := iIdx p
    let k := s.capu u
    if !k.en then ill s
    else
      match stored env k u (c - 1) with
      | some y0 =>
        if abortAt env s c then { next s 1 with fA := true, fE := false }
        else
          let ts := y0 - S
          let m := anyIn (env.edge u k.mode) (max (y0 + 1) (s.mClr + 1)) (c - 1)
          let s1 := { (next s 1).setReg x ts with
                      fE := true, cap := ts, fM := s.fM || m,
                      capu := fun j => if j = u then { k with since := c } else s.capu j }
          if t then { s1 with T := ts * 256 } else s1
      | none =>
        let hi := max c s.floorT
        let stop := fun y => abortAt env s y || env.edge u k.mode y || decide (s.floorT ≤ y)
        let y := (firstIn stop (max c k.since) hi).getD hi
        if abortAt env s y then { next s 1 with now := y + 1, fA := true, fE := false }
        else if env.edge u k.mode y && k.since ≤ y then
          let ts := y - S
          let s1 := { (next s 1).setReg x ts with
                      now := y + 1, fE := true, cap := ts,
                      capu := fun j => if j = u then { k with since := y + 1 } else s.capu j }
          if t then { s1 with T := ts * 256 } else s1
        else { next s 1 with now := y + 1, fE := false }
  | .ldi x h imm =>
    let v := s.reg x
    next (s.setReg x (if h then imm * 256 + v % 256 else v / 256 * 256 + imm)) 1
  | .alu x y f => next (s.setReg x (aluOp f (s.reg x) (s.reg y))) 1
  | .addi x imm => next (s.setReg x (s.reg x + imm + (if imm < 256 then 0 else 65536 - 512))) 1
  | .bz n x off =>
    if (s.reg x ≠ 0) = n then jump s (brTgt s.pc off) else next s 1
  | .bf cnd off =>
    let fe := match env.fin[s.pulled]? with
      | some (t, _) => decide (c < t)
      | none => true
    let tk := match cnd with
      | 0 => s.fE | 1 => !s.fE | 2 => s.fA | 3 => !s.fA
      | 4 => s.fLate | 5 => s.fOvf | 6 => fe | _ => !fe
    if tk then jump s (brTgt s.pc off) else next s 1
  | .djnz x off =>
    let v := w16 (s.reg x + 65535)
    let s1 := s.setReg x v
    if v ≠ 0 then jump s1 (brTgt s.pc off) else next s1 1
  | .jmp a => jump s a
  | .ldm x y imm =>
    { (next s 2).setReg x (s.mem ((s.reg y + imm) % 512)) with }
  | .stm x y imm =>
    let a := (s.reg y + imm) % 512
    { next s 2 with mem := fun j => if j = a then s.reg x else s.mem j }
  | .pull x =>
    match env.fin[s.pulled]? with
    | some (t, v) => { (next s 1).setReg x v with now := max c t + 1, pulled := s.pulled + 1 }
    | none => { s with stuck := true, halted := true }
  | .push x =>
    if outCount (s.pushed.map (·.1)) env.pops c ≥ 4 then { next s 1 with fOvf := true }
    else { next s 1 with pushed := s.pushed ++ [(c, s.reg x)] }

/-- One instruction. A halted engine does not change. -/
def step (env : Env) (s : St) : St :=
  if s.halted then s else
  match decode (s.mem s.pc) with
  | some i => exec env i s
  | none => ill s

def run (env : Env) : Nat → St → St
  | 0, s => s
  | n + 1, s => run env n (step env s)

/-- Start state: memory `mem`, first instruction issues at cycle `n`. -/
def start (mem : Nat → Nat) (n : Nat) : St := { now := n, mem := mem }

end ProtoEmu.Isa
