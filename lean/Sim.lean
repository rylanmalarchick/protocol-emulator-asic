import Lean.Data.Json
import ProtoEmu.Isa.Model

/-!
# protoemu-sim: run the ISA v0 model on one input

Reads one JSON object on stdin and prints one JSON object on stdout. The
cocotb test `test/test_model.py` uses it to compare the model with the RTL.

Input:

* `mem`: memory words, from address 0.
* `now0`: the cycle in which the instruction at address 0 issues.
* `steps`: the most instructions to run.
* `bus`: for each input (capture unit index 0..11), `{"init": l, "ch": [[e, l], ...]}`.
  The level is `init` before the first change, and from cycle `e` on it is `l`.
* `fin`: `[[t, w], ...]`, a word `w` that is in the FIFO from the host from cycle `t` on.
* `pops`: cycles in which the host takes a word from the FIFO to the host.
-/

open Lean ProtoEmu.Isa

structure Wave where
  init : Bool
  ch : List (Nat × Bool)

def Wave.at (w : Wave) (e : Nat) : Bool :=
  w.ch.foldl (fun acc c => if c.1 ≤ e then c.2 else acc) w.init

def getNat (j : Json) (k : String) : Except String Nat := do
  (← j.getObjVal? k).getNat?

def getArr (j : Json) (k : String) : Except String (Array Json) := do
  (← j.getObjVal? k).getArr?

def toNat (j : Json) : Except String Nat := j.getNat?

def pair (j : Json) : Except String (Nat × Nat) := do
  let a ← j.getArr?
  if h : a.size = 2 then pure (← toNat a[0], ← toNat a[1])
  else throw "expected a pair"

def wave (j : Json) : Except String Wave := do
  let init ← getNat j "init"
  let ch ← (← getArr j "ch").toList.mapM pair
  pure { init := init == 1, ch := ch.map (fun (e, l) => (e, l == 1)) }

def b (v : Bool) : Json := if v then 1 else 0

def simulate (j : Json) : Except String Json := do
  let mem ← (← getArr j "mem").toList.mapM toNat
  let now0 ← getNat j "now0"
  let steps ← getNat j "steps"
  let waves ← (← getArr j "bus").toList.mapM wave
  let fin ← (← getArr j "fin").toList.mapM pair
  let pops ← (← getArr j "pops").toList.mapM toNat
  let memA := mem.toArray
  let wavesA := waves.toArray
  let env : Env := {
    bus := fun u e => match wavesA[u]? with | some w => w.at e | none => false,
    fin := fin, pops := pops }
  let s0 := start (fun a => memA.getD a 0) now0
  let s := run env steps s0
  -- Optional per-instruction trace: [pc, issue cycle, floor(T)].
  let tr := if (getNat j "trace").toOption == some 1 then
      (List.range (min steps 5000)).foldl (fun (acc : List Json × St) _ =>
        let (l, st) := acc
        if st.halted then acc
        else (l ++ [Json.arr #[st.pc, st.now, st.floorT]], step env st)) ([], s0) |>.1
    else []
  -- M also counts second edges up to the halt cycle.
  let m := s.fM || (List.range 12).any (fun u => secondEdge env (s.capu u) u s.mClr s.now)
  pure <| Json.mkObj [
    ("halted", b s.halted), ("ill", b s.fIll), ("stuck", b s.stuck),
    ("now", s.now), ("pc", s.pc),
    ("regs", Json.arr ((List.range 7).map (fun i => (s.reg (i + 1) : Json))).toArray),
    ("T", s.T), ("P", Json.arr ((List.range 4).map (fun q => (s.P q : Json))).toArray),
    ("cap", w16 s.cap),
    ("E", b s.fE), ("A", b s.fA), ("LATE", b s.fLate), ("OVF", b s.fOvf), ("M", b m),
    ("evs", Json.arr (s.evs.map (fun e =>
        Json.arr #[e.cyc, e.o, b e.oe, b e.lvl])).toArray),
    ("trace", Json.arr tr.toArray),
    ("pushed", Json.arr (s.pushed.map (fun (c, w) => Json.arr #[c, w])).toArray)]

def main : IO UInt32 := do
  let inp ← (← IO.getStdin).readToEnd
  match Json.parse inp >>= simulate with
  | .ok out => IO.println out.compress; pure 0
  | .error e => IO.eprintln s!"protoemu-sim: {e}"; pure 1
