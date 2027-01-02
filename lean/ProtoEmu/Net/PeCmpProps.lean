import ProtoEmu.Net.PeCmp

/-!
# Properties of the generated `pe_cmp` netlist model

`ProtoEmu.Net.PeCmp` is generated from the yosys gate netlist of
`src/pe_cmp.v`, the compare unit of every output pin (`scripts/gen-net.sh`).
These proofs cover all 16-bit values of `floor(T)`, `NOW`, and the stored fire
cycle.

Main results:

* `fires_at`: a deferred load in cycle `c` with `floor(T) = F` changes the pin
  in cycle `F` and not before, for every `F` from `c + 2` to `c + 65536`.
* `fires_now`: an immediate load in cycle `c` changes the pin in cycle `c + 1`.

These are the fire cycles of `pinAct` in `ProtoEmu.Isa.Model` (`L = 1`).

Trust base: yosys (front end, `techmap`, `opt`) and `scripts/yosys2lean.py`.
`scripts/net-cosim.py` checks the generated model against iverilog on the RTL.
Not covered here: the decode logic in `pe_core.v` that drives `ld`, `ld_now`,
and `ti`. The sby properties and cocotb tests cover that logic.
-/

namespace ProtoEmu.Net.PeCmp

/-- Value of a little-endian bit list. -/
def bv : List Bool → Nat
  | [] => 0
  | b :: bs => (if b then 1 else 0) + 2 * bv bs

def St.dueL (s : St) : List Bool :=
  [s.due_0, s.due_1, s.due_2, s.due_3, s.due_4, s.due_5, s.due_6, s.due_7,
   s.due_8, s.due_9, s.due_10, s.due_11, s.due_12, s.due_13, s.due_14, s.due_15]
def In.tiL (i : In) : List Bool :=
  [i.ti_0, i.ti_1, i.ti_2, i.ti_3, i.ti_4, i.ti_5, i.ti_6, i.ti_7,
   i.ti_8, i.ti_9, i.ti_10, i.ti_11, i.ti_12, i.ti_13, i.ti_14, i.ti_15]
def In.nowL (i : In) : List Bool :=
  [i.now_0, i.now_1, i.now_2, i.now_3, i.now_4, i.now_5, i.now_6, i.now_7,
   i.now_8, i.now_9, i.now_10, i.now_11, i.now_12, i.now_13, i.now_14, i.now_15]

/-- The stored fire cycle minus 1, `floor(T)`, and `NOW` as numbers. -/
def St.due (s : St) : Nat := bv s.dueL
def In.ti (i : In) : Nat := bv i.tiL
def In.now (i : In) : Nat := bv i.nowL

theorem bv_inj : ∀ (a b : List Bool), a.length = b.length → (bv a = bv b ↔ a = b) := by
  intro a
  induction a with
  | nil => intro b hb; cases b <;> simp_all [bv]
  | cons x xs ih =>
    intro b hb
    cases b with
    | nil => simp at hb
    | cons y ys =>
      simp only [List.length_cons, Nat.add_right_cancel_iff] at hb
      simp only [bv, List.cons.injEq]
      rw [← ih ys hb]
      cases x <;> cases y <;> simp <;> omega

/-- The unit runs: reset high, no `start`, `RUN` high. -/
def In.running (i : In) : Prop := i.rst_n = true ∧ i.start = false ∧ i.run = true

/-- The action code `act_in` (0 low, 1 high, 2 release, 3 toggle). -/
def In.act (i : In) : Nat := (if i.act_in_0 then 1 else 0) + (if i.act_in_1 then 2 else 0)
def St.act (s : St) : Nat := (if s.act_r_0 then 1 else 0) + (if s.act_r_1 then 2 else 0)

/-- Pin level and output enable after action `a` (docs/isa.md, "Compare units"). -/
def actLvl (a : Nat) (lvl : Bool) : Bool := if a = 0 then false else if a = 1 then true
  else if a = 2 then lvl else !lvl
def actOe (a : Nat) : Bool := a ≠ 2

/-! ## One clock edge -/

set_option maxRecDepth 100000 in
set_option maxHeartbeats 0 in
/-- A deferred load stores `floor(T) - 1` (modulo 2^16), for every `floor(T)`. -/
theorem step_load_due (s : St) (i : In) (hr : i.running) (h4 : i.ld = true) (h5 : i.ld_now = false) :
    (step s i).due = (i.ti + 65535) % 65536 := by
  obtain ⟨h1, h2, h3⟩ := hr
  obtain ⟨rst_n, start, run, ld, ld_now, a0, a1, t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11,
    t12, t13, t14, t15, n0, n1, n2, n3, n4, n5, n6, n7, n8, n9, n10, n11, n12, n13, n14, n15⟩ := i
  simp only at h1 h2 h3 h4 h5
  subst h1 h2 h3 h4 h5
  simp [step, St.due, St.dueL, In.ti, In.tiL]
  revert t0 t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13 t14 t15
  decide +kernel

/-- A deferred load: the unit becomes pending with the action, and the pin
does not change in this edge (the unit had no pending action). -/
theorem step_load (s : St) (i : In) (hr : i.running) (h4 : i.ld = true) (h5 : i.ld_now = false)
    (hp : s.pend = false) :
    (step s i).pend = true ∧ (step s i).act = i.act ∧ (step s i).lvl = s.lvl ∧
      (step s i).oe = s.oe := by
  obtain ⟨h1, h2, h3⟩ := hr
  obtain ⟨rst_n, start, run, ld, ld_now, a0, a1, t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11,
    t12, t13, t14, t15, n0, n1, n2, n3, n4, n5, n6, n7, n8, n9, n10, n11, n12, n13, n14, n15⟩ := i
  simp only at h1 h2 h3 h4 h5
  subst h1 h2 h3 h4 h5
  simp [step, St.act, In.act, hp]

/-- An immediate load does its action in this edge: the pin changes in the
next cycle. -/
theorem step_now (s : St) (i : In) (hr : i.running) (h4 : i.ld = true) (h5 : i.ld_now = true)
    (hp : s.pend = false) :
    (step s i).pend = false ∧ (step s i).lvl = actLvl i.act s.lvl ∧ (step s i).oe = actOe i.act := by
  obtain ⟨h1, h2, h3⟩ := hr
  obtain ⟨rst_n, start, run, ld, ld_now, a0, a1, t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11,
    t12, t13, t14, t15, n0, n1, n2, n3, n4, n5, n6, n7, n8, n9, n10, n11, n12, n13, n14, n15⟩ := i
  simp only at h1 h2 h3 h4 h5
  subst h1 h2 h3 h4 h5
  cases a0 <;> cases a1 <;> simp [step, In.act, actLvl, actOe, hp]

/-- The unit fires in this edge: pending and `NOW = due`. -/
def fire (s : St) (i : In) : Bool := s.pend && decide (s.dueL = i.nowL)

theorem fire_iff (s : St) (i : In) : fire s i = true ↔ s.pend = true ∧ s.due = i.now := by
  simp only [fire, Bool.and_eq_true, decide_eq_true_eq, St.due, In.now]
  rw [bv_inj _ _ (by simp [St.dueL, In.nowL])]

/-- An edge with no load, for every `due` and `NOW`. -/
theorem step_idle (s : St) (i : In) (hr : i.running) (h4 : i.ld = false) :
    (step s i).pend = (s.pend && !fire s i) ∧
      (step s i).lvl = (if fire s i then actLvl s.act s.lvl else s.lvl) ∧
      (step s i).oe = (if fire s i then actOe s.act else s.oe) ∧
      (step s i).dueL = s.dueL ∧ (step s i).act = s.act := by
  obtain ⟨h1, h2, h3⟩ := hr
  obtain ⟨rst_n, start, run, ld, ld_now, a0, a1, t0, t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11,
    t12, t13, t14, t15, n0, n1, n2, n3, n4, n5, n6, n7, n8, n9, n10, n11, n12, n13, n14, n15⟩ := i
  simp only at h1 h2 h3 h4
  subst h1 h2 h3 h4
  obtain ⟨r0, r1, d0, d1, d10, d11, d12, d13, d14, d15, d2, d3, d4, d5, d6, d7, d8, d9, hi, lv, oe, pd⟩ := s
  cases pd <;> cases r0 <;> cases r1 <;>
    simp [step, fire, St.dueL, In.nowL, St.act, actLvl, actOe, Bool.or_assoc]

/-! ## Timing -/

/-- The unit state in cycle `t`, from state `s0` in cycle 0 and input `inp t`
in cycle `t`. -/
def tr (inp : Nat → In) (s0 : St) : Nat → St
  | 0 => s0
  | t + 1 => step (tr inp s0 t) (inp t)

/-- **Fire at floor(T).** A deferred load in cycle `c` with `floor(T) = F`
(modulo 2^16) and no other load before `F`: the pin keeps its level and
enable up to cycle `F - 1` and takes the action in cycle `F`. This holds for
every `F` from `c + 2` to `c + 65536`. -/
theorem fires_at (inp : Nat → In) (s0 : St) (c F : Nat)
    (hrun : ∀ t, (inp t).running) (hnow : ∀ t, (inp t).now = t % 65536)
    (hld : (inp c).ld = true) (hdef : (inp c).ld_now = false) (hti : (inp c).ti = F % 65536)
    (hq : ∀ t, c < t → t < F → (inp t).ld = false)
    (hF : c + 2 ≤ F) (hF' : F ≤ c + 65536) (hp : (tr inp s0 c).pend = false) :
    (∀ t, c < t → t < F → (tr inp s0 t).lvl = (tr inp s0 c).lvl ∧
      (tr inp s0 t).oe = (tr inp s0 c).oe ∧ (tr inp s0 t).pend = true) ∧
    (tr inp s0 F).lvl = actLvl (inp c).act (tr inp s0 c).lvl ∧
    (tr inp s0 F).oe = actOe (inp c).act ∧ (tr inp s0 F).pend = false := by
  have hti' : (inp c).ti < 65536 := by rw [hti]; exact Nat.mod_lt _ (by decide)
  -- the edge at the end of cycle c
  obtain ⟨lp, la, ll, lo⟩ := step_load (tr inp s0 c) (inp c) (hrun c) hld hdef hp
  have ld := step_load_due (tr inp s0 c) (inp c) (hrun c) hld hdef
  -- invariant from c + 1 to F - 1
  have inv : ∀ k, c + 1 + k < F →
      (tr inp s0 (c + 1 + k)).pend = true ∧ (tr inp s0 (c + 1 + k)).act = (inp c).act ∧
      (tr inp s0 (c + 1 + k)).due = (F - 1) % 65536 ∧
      (tr inp s0 (c + 1 + k)).lvl = (tr inp s0 c).lvl ∧ (tr inp s0 (c + 1 + k)).oe = (tr inp s0 c).oe := by
    intro k
    induction k with
    | zero =>
      intro _
      refine ⟨lp, la, ?_, ll, lo⟩
      change (step (tr inp s0 c) (inp c)).due = _
      rw [ld, hti]; omega
    | succ k ih =>
      intro hk
      obtain ⟨ip, ia, id, il, io⟩ := ih (by omega)
      have hnf : fire (tr inp s0 (c + 1 + k)) (inp (c + 1 + k)) = false := by
        cases hf : fire (tr inp s0 (c + 1 + k)) (inp (c + 1 + k))
        · rfl
        · rw [fire_iff, id, hnow] at hf; omega
      obtain ⟨sp, sl, so, sd, sa⟩ :=
        step_idle (tr inp s0 (c + 1 + k)) (inp (c + 1 + k)) (hrun _) (hq _ (by omega) (by omega))
      rw [show c + 1 + (k + 1) = (c + 1 + k) + 1 by omega]
      simp only [tr]
      refine ⟨by rw [sp, ip, hnf]; rfl, by rw [sa, ia], by simp only [St.due] at id ⊢; rw [sd, id],
        by rw [sl, hnf, il]; rfl, by rw [so, hnf, io]; rfl⟩
  refine ⟨?_, ?_⟩
  · intro t h1 h2
    obtain ⟨ip, _, _, il, io⟩ := inv (t - c - 1) (by omega)
    rw [show c + 1 + (t - c - 1) = t by omega] at ip il io
    exact ⟨il, io, ip⟩
  · obtain ⟨ip, ia, id, il, io⟩ := inv (F - c - 2) (by omega)
    rw [show c + 1 + (F - c - 2) = F - 1 by omega] at ip ia id il io
    have hf : fire (tr inp s0 (F - 1)) (inp (F - 1)) = true := by
      rw [fire_iff, id, hnow]; exact ⟨ip, rfl⟩
    obtain ⟨sp, sl, so, _, _⟩ :=
      step_idle (tr inp s0 (F - 1)) (inp (F - 1)) (hrun _) (hq _ (by omega) (by omega))
    rw [show F = (F - 1) + 1 by omega]
    simp only [tr]
    refine ⟨by rw [sl, hf, ia, il]; rfl, by rw [so, hf, ia]; rfl, by rw [sp, hf]; simp⟩

/-- An immediate load in cycle `c` (untimed, or `T ≤ NOW + 1`): the pin takes
the action in cycle `c + 1`. -/
theorem fires_now (inp : Nat → In) (s0 : St) (c : Nat) (hrun : (inp c).running)
    (hld : (inp c).ld = true) (hnow : (inp c).ld_now = true) (hp : (tr inp s0 c).pend = false) :
    (tr inp s0 (c + 1)).lvl = actLvl (inp c).act (tr inp s0 c).lvl ∧
    (tr inp s0 (c + 1)).oe = actOe (inp c).act ∧ (tr inp s0 (c + 1)).pend = false := by
  obtain ⟨a, b, d⟩ := step_now (tr inp s0 c) (inp c) hrun hld hnow hp
  exact ⟨b, d, a⟩

end ProtoEmu.Net.PeCmp
