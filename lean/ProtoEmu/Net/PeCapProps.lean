import ProtoEmu.Net.PeCap
import ProtoEmu.Net.PeCmpProps

/-!
# Properties of the generated `pe_cap` netlist model

`ProtoEmu.Net.PeCap` is generated from the yosys gate netlist of
`src/pe_cap.v`, the capture unit of every input pin (`scripts/gen-net.sh`).
These proofs cover all 16-bit timestamps.

Main result, `first_edge`: after `ARM`, the unit stores the timestamp input of
the first edge of its mode and keeps it, whatever edges follow, until the
next `ARM` or take. In `pe_core.v` the timestamp input is `NOW - S`, so this
is `stored` and `CAP = y - S` in `ProtoEmu.Isa.Model`.

Trust base and limits: as in `ProtoEmu.Net.PeCmpProps`.
-/

namespace ProtoEmu.Net.PeCap

open ProtoEmu.Net.PeCmp (bv)

def St.tsL (s : St) : List Bool :=
  [s.ts_0, s.ts_1, s.ts_2, s.ts_3, s.ts_4, s.ts_5, s.ts_6, s.ts_7,
   s.ts_8, s.ts_9, s.ts_10, s.ts_11, s.ts_12, s.ts_13, s.ts_14, s.ts_15]
def In.tsNowL (i : In) : List Bool :=
  [i.ts_now_0, i.ts_now_1, i.ts_now_2, i.ts_now_3, i.ts_now_4, i.ts_now_5, i.ts_now_6, i.ts_now_7,
   i.ts_now_8, i.ts_now_9, i.ts_now_10, i.ts_now_11, i.ts_now_12, i.ts_now_13, i.ts_now_14,
   i.ts_now_15]

/-- The stored timestamp and the timestamp input as numbers. -/
def St.ts (s : St) : Nat := bv s.tsL
def In.tsNow (i : In) : Nat := bv i.tsNowL

/-- Edge mode (0 rise, 1 fall, 2 or 3 any). -/
def St.mode (s : St) : Nat := (if s.mode_0 then 1 else 0) + (if s.mode_1 then 2 else 0)
def In.mode (i : In) : Nat := (if i.cfg_mode_0 then 1 else 0) + (if i.cfg_mode_1 then 2 else 0)

/-- An edge of mode `m` in this cycle. -/
def edge (m : Nat) (r f : Bool) : Bool := if m = 0 then r else if m = 1 then f else r || f

/-- The unit runs: reset high, no `start`. -/
def In.running (i : In) : Prop := i.rst_n = true ∧ i.start = false

theorem hit_eq (s : St) (i : In) : out_hit s i = (s.en && edge s.mode i.rise i.fall) := by
  obtain ⟨en, m0, m1, _⟩ := s
  cases m0 <;> cases m1 <;> simp [out_hit, St.mode, edge]

/-! ## One clock edge -/

/-- `ARM` sets enable and mode and clears `seen`. -/
theorem step_arm (s : St) (i : In) (hr : i.running) (ha : i.arm = true) :
    (step s i).en = i.cfg_en ∧ (step s i).mode = i.mode ∧ (step s i).seen = false := by
  obtain ⟨h1, h2⟩ := hr
  obtain ⟨rst_n, start, arm, take, live, ce, c0, c1, rs, fl, _⟩ := i
  simp only at h1 h2 ha
  subst h1 h2 ha
  cases c0 <;> cases c1 <;> simp [step, St.mode, In.mode]

/-- The first edge of the mode after `ARM` (not taken): `seen` becomes 1 and
the unit stores the timestamp input, for every 16-bit timestamp. -/
theorem step_first (s : St) (i : In) (hr : i.running) (ha : i.arm = false) (ht : i.take = false)
    (hs : s.seen = false) (hh : out_hit s i = true) :
    (step s i).seen = true ∧ (step s i).tsL = i.tsNowL ∧ (step s i).en = s.en ∧
      (step s i).mode = s.mode := by
  obtain ⟨h1, h2⟩ := hr
  obtain ⟨rst_n, start, arm, take, live, ce, c0, c1, rs, fl, _⟩ := i
  simp only at h1 h2 ha ht
  subst h1 h2 ha ht
  obtain ⟨en, m0, m1, seen, _⟩ := s
  simp only at hs
  subst hs
  simp only [out_hit] at hh
  cases en <;> cases m0 <;> cases m1 <;> cases rs <;> cases fl <;>
    simp_all [step, St.tsL, In.tsNowL, St.mode]

/-- No `ARM`, no take, and no new first edge: the unit keeps its state. -/
theorem step_hold (s : St) (i : In) (hr : i.running) (ha : i.arm = false) (ht : i.take = false)
    (hh : out_hit s i = false ∨ s.seen = true) : step s i = s := by
  obtain ⟨h1, h2⟩ := hr
  obtain ⟨rst_n, start, arm, take, live, ce, c0, c1, rs, fl, _⟩ := i
  simp only at h1 h2 ha ht
  subst h1 h2 ha ht
  obtain ⟨en, m0, m1, seen, t0, t1, t10, t11, t12, t13, t14, t15, t2, t3, t4, t5, t6, t7, t8, t9⟩ := s
  simp only [out_hit] at hh
  cases en <;> cases m0 <;> cases m1 <;> cases rs <;> cases fl <;> cases seen <;>
    simp_all [step]

/-! ## Timing -/

/-- The unit state in cycle `t`. -/
def tr (inp : Nat → In) (s0 : St) : Nat → St
  | 0 => s0
  | t + 1 => step (tr inp s0 t) (inp t)

/-- **First edge.** `ARM` in cycle `a` enables the unit with mode `m`. No
`ARM` and no take after `a`. If the first edge of mode `m` after `a` comes in
cycle `y`, then from cycle `y + 1` on the unit holds `seen = 1` and the
timestamp input of cycle `y`, whatever edges follow. Before `y + 1`, `seen`
is 0. -/
theorem first_edge (inp : Nat → In) (s0 : St) (a y : Nat)
    (hrun : ∀ t, (inp t).running) (harm : (inp a).arm = true) (hen : (inp a).cfg_en = true)
    (hq : ∀ t, a < t → (inp t).arm = false ∧ (inp t).take = false)
    (hay : a < y) (hy : edge (inp a).mode (inp y).rise (inp y).fall = true)
    (hb : ∀ t, a < t → t < y → edge (inp a).mode (inp t).rise (inp t).fall = false) :
    (∀ t, a < t → t ≤ y → (tr inp s0 t).seen = false) ∧
    (∀ t, y < t → (tr inp s0 t).seen = true ∧ (tr inp s0 t).ts = (inp y).tsNow) := by
  obtain ⟨ae, am, as⟩ := step_arm (tr inp s0 a) (inp a) (hrun a) harm
  -- before the first edge: no change, so en and mode stay as ARM set them
  have pre : ∀ k, a + 1 + k ≤ y →
      (tr inp s0 (a + 1 + k)).seen = false ∧ (tr inp s0 (a + 1 + k)).en = true ∧
      (tr inp s0 (a + 1 + k)).mode = (inp a).mode := by
    intro k
    induction k with
    | zero => intro _; exact ⟨as, by rw [← hen]; exact ae, am⟩
    | succ k ih =>
      intro hk
      obtain ⟨ps, pe, pm⟩ := ih (by omega)
      obtain ⟨qa, qt⟩ := hq (a + 1 + k) (by omega)
      have hh : out_hit (tr inp s0 (a + 1 + k)) (inp (a + 1 + k)) = false := by
        rw [hit_eq, pe, pm, hb _ (by omega) (by omega)]; rfl
      have e := step_hold _ _ (hrun _) qa qt (Or.inl hh)
      rw [show a + 1 + (k + 1) = (a + 1 + k) + 1 by omega]
      simp only [tr]
      rw [e]; exact ⟨ps, pe, pm⟩
  -- the first edge, then hold
  obtain ⟨ys, ye, ym⟩ := pre (y - a - 1) (by omega)
  rw [show a + 1 + (y - a - 1) = y by omega] at ys ye ym
  obtain ⟨qa, qt⟩ := hq y hay
  have hh : out_hit (tr inp s0 y) (inp y) = true := by rw [hit_eq, ye, ym, hy]; rfl
  obtain ⟨fs, fts, _, _⟩ := step_first _ _ (hrun y) qa qt ys hh
  have post : ∀ k, (tr inp s0 (y + 1 + k)).seen = true ∧
      (tr inp s0 (y + 1 + k)).ts = (inp y).tsNow := by
    intro k
    induction k with
    | zero => exact ⟨fs, by simp only [St.ts, In.tsNow]; exact congrArg bv fts⟩
    | succ k ih =>
      obtain ⟨qa', qt'⟩ := hq (y + 1 + k) (by omega)
      have e := step_hold _ _ (hrun _) qa' qt' (Or.inr ih.1)
      rw [show y + 1 + (k + 1) = (y + 1 + k) + 1 by omega]
      simp only [tr]
      rw [e]; exact ih
  refine ⟨?_, ?_⟩
  · intro t h1 h2
    have := (pre (t - a - 1) (by omega)).1
    rwa [show a + 1 + (t - a - 1) = t by omega] at this
  · intro t ht
    have := post (t - y - 1)
    rwa [show y + 1 + (t - y - 1) = t by omega] at this

end ProtoEmu.Net.PeCap
