import ProtoEmu.Isa.Autobaud

/-!
# Engines (docs/isa.md, "Engines")

The chip holds `n` engines that share `NOW` and the input pin levels. Each
engine has its own state, memory, and FIFOs (rules 1 and 2).

`Isa.step` is one instruction, and instructions take different numbers of
cycles. The engines therefore do not step together in this model. Time is the
bus cycle instead. A system (`Sys`) is a level for every input in every bus
cycle and a drive for every output pin in every bus cycle. `Sys.Ok` ties them
together:

* each engine runs by `Isa.run` on the levels in `bus` and its own host events,
* `drv` is what that run drives, in every cycle that the run has reached,
* `bus` is the resolved pad level (rules 5 and 6) in every cycle.

Proved here:

* `settled`: the drive in a cycle that the run has reached does not change later,
  so `drv` is well defined.
* `resLvl_iff`, `res_unowned`, `res_sole`: pin resolution (rule 5) for any
  number of owners.
* `view_congr`: an engine's run depends only on its start state, its host
  events, and the levels it sees (proof target G4).
* `view_standalone`: if no engine owns an `IO` pin, each engine's environment is
  the standalone one.
* `driveAt_causal`: the drive in cycle `x` depends only on levels before `x`.
* `ok_exists`, `ok_unique`: every owner map, external input, host, and set of
  programs has exactly one system, also when engines share `IO` pins.
* `autobaud_in_system`: the auto-baud theorem holds for an engine in a system,
  whatever programs the other engines run, if it is the sole owner of IO3.

Not in the model: the `ILL` halt on a pin that the engine does not own (rule 4).
The model ignores such a drive. `sw/protoemu/owners.py` rejects such programs,
and `test_engines.test_eng_owner_ill` tests the RTL.
-/

namespace ProtoEmu.Isa

/-! ## Pin drive of one engine -/

/-- What compare unit `o` drives in bus cycle `x`: `(lvl, oe)`. Before the first
action the pin is low and released, as after reset. -/
def drive (s : St) (o x : Nat) : Bool × Bool :=
  s.evs.foldl (fun a e => if e.o == o && decide (e.cyc ≤ x) then (e.lvl, e.oe) else a)
    (false, false)

/-- The run of an engine has reached bus cycle `x`. Its drive in cycle `x` is
final, because a new action fires at `now + 1` or later. -/
def St.passed (s : St) (x : Nat) : Prop := s.halted = true ∨ x ≤ s.now

/-- `s'` extends `s`: time does not go back, and every new pin event is
after the time of `s`. -/
def Extends (s s' : St) : Prop :=
  s.now ≤ s'.now ∧ ∃ l, s'.evs = s.evs ++ l ∧ ∀ e ∈ l, s.now < e.cyc

theorem Extends.refl (s : St) : Extends s s := ⟨Nat.le_refl _, [], by simp, by simp⟩

theorem Extends.trans {a b c : St} (h1 : Extends a b) (h2 : Extends b c) : Extends a c := by
  obtain ⟨n1, l1, e1, p1⟩ := h1
  obtain ⟨n2, l2, e2, p2⟩ := h2
  refine ⟨Nat.le_trans n1 n2, l1 ++ l2, by rw [e2, e1, List.append_assoc], ?_⟩
  intro e he
  rcases List.mem_append.1 he with h | h
  · exact p1 e h
  · exact Nat.lt_of_le_of_lt n1 (p2 e h)

/-- A state with the same events and a later or equal time. -/
theorem Extends.of_evs {s s' : St} (hn : s.now ≤ s'.now) (he : s'.evs = s.evs) :
    Extends s s' := ⟨hn, [], by simp [he], by simp⟩

@[simp] theorem setReg_now (s : St) (x v : Nat) : (s.setReg x v).now = s.now := by
  unfold St.setReg; split <;> rfl
@[simp] theorem setReg_evs (s : St) (x v : Nat) : (s.setReg x v).evs = s.evs := by
  unfold St.setReg; split <;> rfl
@[simp] theorem addP_now (s : St) (d : Bool) (q : Nat) : (addP s d q).now = s.now := by
  unfold addP; split <;> rfl
@[simp] theorem addP_evs (s : St) (d : Bool) (q : Nat) : (addP s d q).evs = s.evs := by
  unfold addP; split <;> rfl

theorem pinAct_extends (s : St) (timed : Bool) (o a : Nat) : Extends s (pinAct s timed o a) := by
  refine ⟨?_, ?_⟩
  · simp only [pinAct]; omega
  · refine ⟨_, rfl, ?_⟩
    intro e he
    simp only [List.mem_singleton] at he
    subst he
    simp only
    have hm := Nat.le_max_left s.now (s.cmp o).fire
    split
    · simp only [L]; omega
    · rename_i h
      have : ¬ s.floorT ≤ max s.now (s.cmp o).fire + L := fun hh => h (by simp [hh])
      omega

theorem foldl_max_ge (f : Nat → Nat) (l : List Nat) (c : Nat) :
    c ≤ l.foldl (fun m o => max m (f o)) c := by
  induction l generalizing c with
  | nil => exact Nat.le_refl _
  | cons a l ih => exact Nat.le_trans (Nat.le_max_left _ _) (ih _)

theorem firstIn_range (f : Nat → Bool) (lo hi y : Nat) (h : firstIn f lo hi = some y) :
    lo ≤ y := by
  unfold firstIn at h
  have := List.mem_of_find?_eq_some h
  simp [List.mem_range'] at this
  omega

theorem exec_extends (env : Env) (i : Instr) (s : St) : Extends s (exec env i s) := by
  cases i with
  | halt =>
    simp only [exec]
    generalize hl : List.range 14 = l
    refine Extends.of_evs ?_ ?_
    · exact foldl_max_ge (fun o => (s.cmp o).fire) l s.now
    · simp only
  | pin timed a d q p =>
    obtain ⟨h1, l, h2, h3⟩ := pinAct_extends s timed (oIdx p) a
    exact ⟨by simpa [exec] using h1, l, by simpa [exec] using h2, h3⟩
  | put timed x msb d q p =>
    obtain ⟨h1, l, h2, h3⟩ :=
      pinAct_extends s timed (oIdx p) (if (if msb then bt (s.reg x) 15 else bt (s.reg x) 0) then 1 else 0)
    exact ⟨by simpa [exec] using h1, l, by simpa [exec] using h2, h3⟩
  | waite t x p =>
    simp only [exec]
    split
    · exact Extends.of_evs (Nat.le_refl _) rfl
    · split
      · split
        · exact Extends.of_evs (by simp [next]) rfl
        · split <;> exact Extends.of_evs (by simp [next]) (by simp [next])
      · generalize hy : (firstIn _ _ _).getD _ = y
        have hc : s.now ≤ y := by
          rw [← hy]
          rcases h : firstIn _ _ _ with _ | z
          · simp only [Option.getD_none]; omega
          · simp only [Option.getD_some]
            have := firstIn_range _ _ _ _ h
            omega
        split
        · exact Extends.of_evs (by simp only; omega) rfl
        · split
          · split <;> exact Extends.of_evs (by simp only; omega) (by simp [next])
          · exact Extends.of_evs (by simp only; omega) rfl
  | _ =>
    simp only [exec]
    repeat' split
    all_goals
      refine Extends.of_evs ?_ ?_ <;> simp [next, jump, ill] <;> omega

theorem step_extends (env : Env) (s : St) : Extends s (step env s) := by
  unfold step
  split
  · exact Extends.refl s
  · split
    · exact exec_extends env _ s
    · exact Extends.of_evs (Nat.le_refl _) rfl

theorem run_extends (env : Env) (k : Nat) (s : St) : Extends s (run env k s) := by
  induction k generalizing s with
  | zero => exact Extends.refl s
  | succ k ih => exact (step_extends env s).trans (ih _)

/-- The drive in a cycle that the run has reached does not change later. -/
theorem Extends.drive_eq {s s' : St} (h : Extends s s') {x : Nat} (hx : x ≤ s.now) (o : Nat) :
    drive s' o x = drive s o x := by
  obtain ⟨_, l, he, hl⟩ := h
  unfold drive
  rw [he, List.foldl_append]
  generalize List.foldl _ (false, false) s.evs = a
  clear he
  induction l generalizing a with
  | nil => rfl
  | cons e l ih =>
    have : ¬ e.cyc ≤ x := by have := hl e (by simp); omega
    simp only [List.foldl_cons, this, decide_false, Bool.and_false, Bool.false_eq_true, ite_false]
    exact ih (fun e he => hl e (List.mem_cons_of_mem _ he)) _

theorem step_halted (env : Env) (s : St) (h : s.halted = true) : step env s = s := by
  simp [step, h]

theorem run_halted (env : Env) (k : Nat) (s : St) (h : s.halted = true) : run env k s = s := by
  induction k with
  | zero => rfl
  | succ k ih => rw [run, step_halted env s h, ih]

/-- Once a run has reached cycle `x`, its drive in cycle `x` is final. -/
theorem settled (env : Env) (s : St) {j k x : Nat} (hjk : j ≤ k)
    (hp : (run env j s).passed x) (o : Nat) :
    drive (run env k s) o x = drive (run env j s) o x := by
  obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le hjk
  rw [Autobaud.run_add]
  rcases hp with h | h
  · rw [run_halted _ _ _ h]
  · exact (run_extends env d _).drive_eq h o

/-! ## Causality -/

/-- Two environments with the same host events and the same levels in every cycle
before `m`. -/
structure AgreeTo (m : Nat) (a b : Env) : Prop where
  fin : a.fin = b.fin
  pops : a.pops = b.pops
  bus : ∀ u x, x < m → a.bus u x = b.bus u x

theorem AgreeTo.lvl {m : Nat} {a b : Env} (h : AgreeTo m a b) (hm : 0 < m) (u : Nat) {y : Nat}
    (hy : y ≤ m + 1) : a.lvl u y = b.lvl u y := h.bus u _ (by simp only [S]; omega)

theorem AgreeTo.edge {m : Nat} {a b : Env} (h : AgreeTo m a b) (hm : 0 < m) (u mode : Nat)
    {y : Nat} (hy : y ≤ m + 1) : a.edge u mode y = b.edge u mode y := by
  simp only [Env.edge, h.lvl hm u hy, h.lvl hm u (show y - 1 ≤ m + 1 by omega)]

theorem firstIn_congr {f g : Nat → Bool} {lo hi : Nat} (h : ∀ y, y ≤ hi → f y = g y) :
    firstIn f lo hi = firstIn g lo hi := by
  unfold firstIn
  have : ∀ l : List Nat, (∀ y ∈ l, y ≤ hi) → l.find? f = l.find? g := by
    intro l
    induction l with
    | nil => intro _; rfl
    | cons a l ih =>
      intro hl
      rw [List.find?_cons, List.find?_cons, h a (hl a (by simp)),
        ih fun y hy => hl y (List.mem_cons_of_mem _ hy)]
  apply this
  intro y hy
  simp [List.mem_range'] at hy
  omega

theorem anyIn_congr {f g : Nat → Bool} {lo hi : Nat} (h : ∀ y, y ≤ hi → f y = g y) :
    anyIn f lo hi = anyIn g lo hi := by
  rw [Bool.eq_iff_iff]
  simp only [anyIn, List.any_eq_true, List.mem_range']
  constructor <;> rintro ⟨y, hy, hf⟩ <;> refine ⟨y, hy, ?_⟩ <;>
    obtain ⟨i, hi, rfl⟩ := hy
  · rwa [← h _ (by omega)]
  · rwa [h _ (by omega)]

/-- The stop cycle of a wait: two conditions that agree up to `B` stop in the same
cycle, or both stop after `B`. -/
theorem stop_congr {f g : Nat → Bool} {lo hi B : Nat} (h : ∀ y, y ≤ B → f y = g y) :
    (firstIn f lo hi).getD hi = (firstIn g lo hi).getD hi ∨
      (B < (firstIn f lo hi).getD hi ∧ B < (firstIn g lo hi).getD hi) := by
  by_cases hB : hi ≤ B
  · exact Or.inl (by rw [firstIn_congr fun y hy => h y (Nat.le_trans hy hB)])
  have key : ∀ p q : Nat → Bool, (∀ y, y ≤ B → p y = q y) →
      (firstIn p lo hi).getD hi ≤ B → (firstIn q lo hi).getD hi = (firstIn p lo hi).getD hi := by
    intro p q hpq hle
    rcases hp : firstIn p lo hi with _ | y
    · rw [hp] at hle; simp at hle; omega
    · rw [hp] at hle
      simp only [Option.getD_some] at hle
      have hlo := firstIn_range _ _ _ _ hp
      unfold firstIn at hp
      rw [List.find?_range'_eq_some] at hp
      obtain ⟨hpy, hmem, hmin⟩ := hp
      simp [List.mem_range'] at hmem
      rw [Autobaud.firstIn_some q lo hi y hlo (by omega) (by rw [← hpq y hle]; exact hpy)
        (fun z hz1 hz2 => by
          rw [← hpq z (by omega)]
          have := hmin z hz1 hz2
          simpa using this)]
  by_cases h1 : (firstIn f lo hi).getD hi ≤ B
  · exact Or.inl (key f g h h1).symm
  · by_cases h2 : (firstIn g lo hi).getD hi ≤ B
    · exact Or.inl (key g f (fun y hy => (h y hy).symm) h2)
    · exact Or.inr ⟨by omega, by omega⟩

/-- `a` and `b` are equal, or both are later than `m` with the events of `s`. -/
def Same (m : Nat) (s a b : St) : Prop :=
  a = b ∨ (a.evs = s.evs ∧ b.evs = s.evs ∧ m < a.now ∧ m < b.now)

theorem exec_causal {m : Nat} {a b : Env} (h : AgreeTo m a b) (i : Instr) (s : St)
    (hs : s.now < m) : Same m s (exec a i s) (exec b i s) := by
  have hm : 0 < m := by omega
  cases i with
  | arm x =>
    left
    have h2 : ∀ u mode y, y ≤ s.now → a.edge u mode y = b.edge u mode y :=
      fun u mode y hy => h.edge hm u mode (by omega)
    have h3 : ∀ (k : Cap) (u clr : Nat),
        secondEdge a k u clr s.now = secondEdge b k u clr s.now := by
      intro k u clr
      simp only [secondEdge, stored, firstIn_congr (h2 u k.mode), anyIn_congr (h2 u k.mode)]
    simp only [exec, h3]
  | get timed x msb d q p =>
    simp only [exec]
    generalize hy : (if timed = true then max s.now (s.floorT + S) else s.now) = y
    by_cases hle : y ≤ m + 1
    · left; rw [h.lvl hm _ hle]
    · right; simp [next]; omega
  | waite t x p =>
    simp only [exec]
    split
    · exact Or.inl rfl
    · have h2 : ∀ u mode y, y ≤ s.now - 1 → a.edge u mode y = b.edge u mode y :=
        fun u mode y hy => h.edge hm u mode (by omega)
      have hst : stored a (s.capu (iIdx p)) (iIdx p) (s.now - 1) =
          stored b (s.capu (iIdx p)) (iIdx p) (s.now - 1) := by
        simp only [stored, firstIn_congr (h2 (iIdx p) (s.capu (iIdx p)).mode)]
      have hab : ∀ y, y ≤ m + 1 → abortAt a s y = abortAt b s y := fun y hy => by
        simp only [abortAt, h.edge hm _ _ hy]
      rw [hst]
      split
      · left
        simp only [hab s.now (by omega), anyIn_congr (h2 (iIdx p) (s.capu (iIdx p)).mode)]
      · have hc := stop_congr (lo := max s.now (s.capu (iIdx p)).since) (hi := max s.now s.floorT)
          (B := m + 1)
          (f := fun y => abortAt a s y || a.edge (iIdx p) (s.capu (iIdx p)).mode y ||
            decide (s.floorT ≤ y))
          (g := fun y => abortAt b s y || b.edge (iIdx p) (s.capu (iIdx p)).mode y ||
            decide (s.floorT ≤ y))
          (fun y hy => by simp only [hab y hy, h.edge hm _ _ hy])
        revert hc
        generalize (firstIn (fun y => abortAt a s y || _ || _) _ _).getD _ = y
        generalize (firstIn (fun y => abortAt b s y || _ || _) _ _).getD _ = z
        intro hc
        by_cases hle : y = z ∧ y ≤ m + 1
        · obtain ⟨rfl, hle⟩ := hle
          left
          simp only [hab y hle, h.edge hm _ _ hle]
        · have hy : m + 1 < y ∧ m + 1 < z := by omega
          right
          refine ⟨?_, ?_, ?_, ?_⟩ <;> (repeat' split) <;> simp [next] <;> omega
  | bf cnd off => left; simp only [exec, h.fin]
  | pull x => left; simp only [exec, h.fin]
  | push x => left; simp only [exec, h.pops]
  | _ => exact Or.inl rfl

theorem step_causal {m : Nat} {a b : Env} (h : AgreeTo m a b) (s : St) (hs : s.now < m) :
    Same m s (step a s) (step b s) := by
  unfold step
  split
  · exact Or.inl rfl
  · split
    · exact exec_causal h _ s hs
    · exact Or.inl rfl

/-! ## Pin resolution (rule 5) -/

/-- `own e k`: engine `e` owns output pin `k` (CONFIG bit `8 + 4k + e`). Pins are
compare indices: `OUT0`..`OUT5` are 0..5, `IO0`..`IO7` are 6..13. -/
abbrev Own := Nat → Nat → Bool

/-- `drv e k x`: what engine `e` drives on pin `k` in bus cycle `x`. -/
abbrev Drv := Nat → Nat → Nat → Bool × Bool

/-- The pin level: the AND of the levels that the owners drive. A released owner
counts as 1. A pin with no owner is low. `src/project.v`, `pin_lvl`. -/
def resLvl (n : Nat) (own : Own) (drv : Drv) (k x : Nat) : Bool :=
  (List.range n).any (own · k) &&
    (List.range n).all fun e => !own e k || ((drv e k x).1 || !(drv e k x).2)

/-- The pin is enabled when any owner enables it. `src/project.v`, `pin_oe`. -/
def resOe (n : Nat) (own : Own) (drv : Drv) (k x : Nat) : Bool :=
  (List.range n).any fun e => own e k && (drv e k x).2

/-- A pin is high exactly when it has an owner and no owner drives it low. -/
theorem resLvl_iff (n : Nat) (own : Own) (drv : Drv) (k x : Nat) :
    resLvl n own drv k x = true ↔
      (∃ e, e < n ∧ own e k = true) ∧ ∀ e, e < n → own e k = true → drv e k x ≠ (false, true) := by
  simp only [resLvl, Bool.and_eq_true, List.any_eq_true, List.all_eq_true, List.mem_range]
  refine and_congr Iff.rfl (forall_congr' fun e => forall_congr' fun _ => ?_)
  rcases own e k <;> rcases drv e k x with ⟨_ | _, _ | _⟩ <;> simp

/-- A pin with no owner is low and released. -/
theorem res_unowned (n : Nat) (own : Own) (drv : Drv) (k x : Nat)
    (h : ∀ e, e < n → own e k = false) :
    resLvl n own drv k x = false ∧ resOe n own drv k x = false := by
  constructor
  · simp only [resLvl, Bool.and_eq_false_iff, List.any_eq_false, List.mem_range]
    exact Or.inl fun e he => by simp [h e he]
  · simp only [resOe, List.any_eq_false, List.mem_range]
    exact fun e he => by simp [h e he]

/-- With one owner, the pin is that engine's pin: same enable, and the engine's
level while it drives. -/
theorem res_sole (n : Nat) (own : Own) (drv : Drv) (k x e : Nat) (he : e < n)
    (h : ∀ i, i < n → (own i k = true ↔ i = e)) :
    resOe n own drv k x = (drv e k x).2 ∧
      ((drv e k x).2 = true → resLvl n own drv k x = (drv e k x).1) := by
  have hoe : own e k = true := (h e he).2 rfl
  constructor
  · rw [Bool.eq_iff_iff]
    simp only [resOe, List.any_eq_true, List.mem_range, Bool.and_eq_true]
    constructor
    · rintro ⟨i, hi, ho, hd⟩
      rw [(h i hi).1 ho] at hd; exact hd
    · exact fun hd => ⟨e, he, hoe, hd⟩
  · intro hd
    rw [Bool.eq_iff_iff, resLvl_iff]
    constructor
    · rintro ⟨_, h2⟩
      have := h2 e he hoe
      rcases hq : drv e k x with ⟨a, b⟩
      rw [hq] at this hd
      cases a <;> simp_all
    · intro h1
      refine ⟨⟨e, he, hoe⟩, fun i hi ho hq => ?_⟩
      rw [(h i hi).1 ho, ] at hq
      rw [hq] at h1; cases h1

/-! ## Systems -/

/-- Input unit `u` is an `IO` pin. Units 4..11 are `IO0`..`IO7`, which are output
pins (compare indices) 6..13. Units 0..3 are `IN0`..`IN3`. -/
def ioPin (u : Nat) : Bool := decide (4 ≤ u) && decide (u < 12)

/-- The pad level of input `u` (rule 6): the resolved level when an owner enables
the `IO` pin, else the external level. -/
def pad (n : Nat) (own : Own) (ext : Nat → Nat → Bool) (drv : Drv) (u x : Nat) : Bool :=
  if ioPin u && resOe n own drv (u + 2) x then resLvl n own drv (u + 2) x else ext u x

/-- `n` engines: owner masks, external input levels, host events and start state of
each engine, the pad levels, and the drives. -/
structure Sys where
  n : Nat
  own : Own
  ext : Nat → Nat → Bool
  host : Nat → Env
  init : Nat → St
  bus : Nat → Nat → Bool
  drv : Drv

/-- The environment of engine `e`: the pad levels and its own host events. -/
def Sys.view (Y : Sys) (e : Nat) : Env :=
  { bus := Y.bus, fin := (Y.host e).fin, pops := (Y.host e).pops }

/-- Engine `e` after `k` instructions. -/
def Sys.at (Y : Sys) (e k : Nat) : St := run (Y.view e) k (Y.init e)

/-- The pad levels and the drives agree with the runs of all engines. -/
structure Sys.Ok (Y : Sys) : Prop where
  bus_eq : ∀ u x, Y.bus u x = pad Y.n Y.own Y.ext Y.drv u x
  drv_eq : ∀ e, e < Y.n → ∀ k x, (Y.at e k).passed x → ∀ o, Y.drv e o x = drive (Y.at e k) o x

/-! ## G4 -/

/-- Proof target G4: two engines, in any two systems, with the same start state,
the same host events, and the same levels at their inputs have the same run. The
other engines of the two systems can differ. -/
theorem view_congr (Y Z : Sys) (e f : Nat) (hi : Y.init e = Z.init f)
    (hf : (Y.host e).fin = (Z.host f).fin) (hp : (Y.host e).pops = (Z.host f).pops)
    (hb : ∀ u x, Y.bus u x = Z.bus u x) (k : Nat) : Y.at e k = Z.at f k := by
  have : Y.bus = Z.bus := funext fun u => funext (hb u)
  simp [Sys.at, Sys.view, hi, hf, hp, this]

/-- No other engine changes the level of an `IN` pin. -/
theorem Sys.Ok.bus_in {Y : Sys} (h : Y.Ok) {u : Nat} (hu : ioPin u = false) (x : Nat) :
    Y.bus u x = Y.ext u x := by
  rw [h.bus_eq, pad, hu]; simp

/-- An `IO` pin that no engine owns has the external level. -/
theorem Sys.Ok.bus_unowned {Y : Sys} (h : Y.Ok) {u : Nat}
    (hu : ∀ e, e < Y.n → Y.own e (u + 2) = false) (x : Nat) : Y.bus u x = Y.ext u x := by
  rw [h.bus_eq, pad, (res_unowned _ _ _ _ _ hu).2]; simp

/-- If no engine owns an `IO` pin, each engine runs as it does alone. -/
theorem view_standalone {Y : Sys} (h : Y.Ok)
    (hio : ∀ e u, e < Y.n → ioPin u = true → Y.own e (u + 2) = false) (e : Nat) :
    Y.view e = { Y.host e with bus := Y.ext } := by
  have : Y.bus = Y.ext := by
    funext u x
    cases hu : ioPin u with
    | false => exact h.bus_in hu x
    | true => exact h.bus_unowned (fun e he => hio e u he hu) x
  simp [Sys.view, this]

/-! ## Every system exists, and it is unique -/

theorem step_progress (env : Env) (s : St) :
    (step env s).halted = true ∨ s.now < (step env s).now := by
  unfold step
  split
  · left; assumption
  · split
    · rename_i i _
      cases i with
      | halt => left; rfl
      | pin timed a d q p => right; simp only [exec, addP_now, pinAct]; omega
      | put timed x msb d q p => right; simp only [exec, addP_now, setReg_now, pinAct]; omega
      | get timed x msb d q p => right; simp only [exec, addP_now]; split <;> omega
      | waite t x p =>
        simp only [exec]
        split
        · left; rfl
        · right
          split
          · (repeat' split) <;> simp [next]
          · generalize hy : (firstIn _ _ _).getD _ = y
            have hc : s.now ≤ y := by
              rw [← hy]
              rcases h : firstIn _ _ _ with _ | z
              · simp only [Option.getD_none]; omega
              · simp only [Option.getD_some]
                have := firstIn_range _ _ _ _ h
                omega
            (repeat' split) <;> simp <;> omega
      | _ =>
        simp only [exec]
        repeat' split
        all_goals simp [next, jump, ill] <;> omega
    · left; rfl

/-- After `k` instructions, a run has reached cycle `k`. -/
theorem run_passed (env : Env) (k : Nat) (s : St) : (run env k s).passed k := by
  have : ∀ k s, (run env k s).halted = true ∨ s.now + k ≤ (run env k s).now := by
    intro k
    induction k with
    | zero => intro s; right; exact Nat.le_refl _
    | succ k ih =>
      intro s
      rcases step_progress env s with h | h
      · left; rw [run, run_halted _ _ _ h]; exact h
      · rcases ih (step env s) with g | g
        · exact Or.inl g
        · right; rw [run]; omega
  rcases this k s with h | h
  · exact Or.inl h
  · exact Or.inr (by omega)

/-- The final drive of a run in cycle `x`. -/
def driveAt (env : Env) (s : St) (o x : Nat) : Bool × Bool := drive (run env x s) o x

theorem driveAt_eq (env : Env) (s : St) {k x : Nat} (hp : (run env k s).passed x) (o : Nat) :
    driveAt env s o x = drive (run env k s) o x := by
  rcases Nat.le_total x k with h | h
  · exact (settled env s h (run_passed env x s) o).symm
  · exact settled env s h hp o

/-- The drive in cycle `x` depends only on the levels in cycles before `x`. -/
theorem driveAt_causal {m : Nat} {a b : Env} (h : AgreeTo m a b) (s : St) {x : Nat} (hx : x ≤ m)
    (o : Nat) : driveAt a s o x = driveAt b s o x := by
  have key : ∀ k s, drive (run a k s) o x = drive (run b k s) o x ∨
      ¬ (run a k s).passed x ∨ ¬ (run b k s).passed x := by
    intro k
    induction k with
    | zero => intro s; exact Or.inl rfl
    | succ k ih =>
      intro s
      by_cases hp : s.passed x
      · left
        rw [settled a s (Nat.zero_le (k + 1)) hp o, settled b s (Nat.zero_le (k + 1)) hp o]; rfl
      · have hn : s.now < m := by
          have : ¬ x ≤ s.now := fun h => hp (Or.inr h)
          omega
        simp only [run]
        rcases step_causal h s hn with e | ⟨ea, eb, na, nb⟩
        · rw [e]; exact ih _
        · left
          have ha := settled a (step a s) (Nat.zero_le k) (Or.inr (show x ≤ (step a s).now by omega)) o
          have hb := settled b (step b s) (Nat.zero_le k) (Or.inr (show x ≤ (step b s).now by omega)) o
          simp only [run] at ha hb
          rw [ha, hb]
          simp only [drive, ea, eb]
  rcases key x s with h | h | h
  · exact h
  · exact absurd (run_passed a x s) h
  · exact absurd (run_passed b x s) h

/-- The pad levels that follow from the runs on the levels `bus`. -/
def nextBus (n : Nat) (own : Own) (ext : Nat → Nat → Bool) (host : Nat → Env) (init : Nat → St)
    (bus : Nat → Nat → Bool) : Nat → Nat → Bool :=
  pad n own ext fun e o x => driveAt { host e with bus := bus } (init e) o x

theorem any_range_congr {n : Nat} {f g : Nat → Bool} (h : ∀ e, e < n → f e = g e) :
    (List.range n).any f = (List.range n).any g := by
  rw [Bool.eq_iff_iff]
  simp only [List.any_eq_true, List.mem_range]
  exact ⟨fun ⟨e, he, hf⟩ => ⟨e, he, by rwa [← h e he]⟩, fun ⟨e, he, hf⟩ => ⟨e, he, by rwa [h e he]⟩⟩

theorem all_range_congr {n : Nat} {f g : Nat → Bool} (h : ∀ e, e < n → f e = g e) :
    (List.range n).all f = (List.range n).all g := by
  rw [Bool.eq_iff_iff]
  simp only [List.all_eq_true, List.mem_range]
  exact ⟨fun H e he => by rw [← h e he]; exact H e he, fun H e he => by rw [h e he]; exact H e he⟩

/-- The pad level in cycle `x` uses only the drives in cycle `x`. -/
theorem pad_congr {n : Nat} {own : Own} {ext : Nat → Nat → Bool} {d d' : Drv} {x : Nat}
    (h : ∀ e, e < n → ∀ o, d e o x = d' e o x) (u : Nat) :
    pad n own ext d u x = pad n own ext d' u x := by
  have h1 : ∀ k, resOe n own d k x = resOe n own d' k x := fun k =>
    any_range_congr fun e he => by rw [h e he]
  have h2 : ∀ k, resLvl n own d k x = resLvl n own d' k x := fun k => by
    unfold resLvl
    rw [all_range_congr fun e he => by rw [h e he]]
  simp only [pad, h1, h2]

theorem nextBus_causal (n : Nat) (own : Own) (ext : Nat → Nat → Bool) (host : Nat → Env)
    (init : Nat → St) {m : Nat} {b b' : Nat → Nat → Bool}
    (h : ∀ u x, x < m → b u x = b' u x) (u : Nat) {x : Nat} (hx : x ≤ m) :
    nextBus n own ext host init b u x = nextBus n own ext host init b' u x :=
  pad_congr (d := fun e o x => driveAt { host e with bus := b } (init e) o x)
    (d' := fun e o x => driveAt { host e with bus := b' } (init e) o x)
    (fun e _ o => driveAt_causal (a := { host e with bus := b })
      (b := { host e with bus := b' }) ⟨rfl, rfl, h⟩ (init e) hx o) u

/-- **Every system exists.** For every owner map, external levels, host events, and
programs, some pad levels and drives agree with the runs of all engines. -/
theorem ok_exists (n : Nat) (own : Own) (ext : Nat → Nat → Bool) (host : Nat → Env)
    (init : Nat → St) :
    ∃ Y : Sys, Y.Ok ∧ Y.n = n ∧ Y.own = own ∧ Y.ext = ext ∧ Y.host = host ∧ Y.init = init := by
  let F := nextBus n own ext host init
  let B : Nat → Nat → Nat → Bool := fun m => Nat.rec ext (fun _ b => F b) m
  have hB : ∀ m, B (m + 1) = F (B m) := fun _ => rfl
  have h1 : ∀ m u x, x < m → B m u x = B (m + 1) u x := by
    intro m
    induction m with
    | zero => intro u x hx; omega
    | succ m ih =>
      intro u x hx
      rw [hB, hB (m + 1)]
      exact nextBus_causal n own ext host init ih u (by omega)
  have h2 : ∀ d m u x, x < m → B m u x = B (m + d) u x := by
    intro d
    induction d with
    | zero => intro m u x _; rfl
    | succ d ih => intro m u x hx; rw [ih m u x hx]; exact h1 (m + d) u x (by omega)
  let bus : Nat → Nat → Bool := fun u x => B (x + 1) u x
  have h3 : ∀ m u x, x < m → bus u x = B m u x := by
    intro m u x hx
    obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le (show x + 1 ≤ m from hx)
    exact h2 d (x + 1) u x (by omega)
  refine ⟨⟨n, own, ext, host, init, bus, fun e o x => driveAt { host e with bus := bus } (init e) o x⟩,
    ⟨fun u x => ?_, fun e _ k x hp o => driveAt_eq _ _ hp o⟩, rfl, rfl, rfl, rfl, rfl⟩
  show B (x + 1) u x = F bus u x
  rw [hB]
  exact (nextBus_causal n own ext host init (h3 x) u (Nat.le_refl x)).symm

/-- The pad levels of a system are the ones that follow from its runs. -/
theorem Sys.Ok.bus_next {Y : Sys} (h : Y.Ok) (u x : Nat) :
    Y.bus u x = nextBus Y.n Y.own Y.ext Y.host Y.init Y.bus u x := by
  rw [h.bus_eq]
  exact pad_congr (fun e he o => h.drv_eq e he x x (run_passed _ _ _) o) u

/-- **The system is unique.** The owner map, the external levels, the host events,
and the programs fix every pad level, so they fix every run. -/
theorem ok_unique {Y Z : Sys} (hY : Y.Ok) (hZ : Z.Ok) (hn : Y.n = Z.n) (ho : Y.own = Z.own)
    (he : Y.ext = Z.ext) (hh : Y.host = Z.host) (hi : Y.init = Z.init) :
    Y.bus = Z.bus ∧ ∀ e k, Y.at e k = Z.at e k := by
  have key : ∀ m u x, x < m → Y.bus u x = Z.bus u x := by
    intro m
    induction m with
    | zero => intro u x hx; omega
    | succ m ih =>
      intro u x hx
      rw [hY.bus_next, hZ.bus_next, hn, ho, he, hh, hi]
      exact nextBus_causal _ _ _ _ _ ih u (by omega)
  have hb : Y.bus = Z.bus := funext fun u => funext fun x => key (x + 1) u x (by omega)
  exact ⟨hb, fun e k => view_congr Y Z e e (by rw [hi]) (by rw [hh]) (by rw [hh])
    (fun u x => by rw [hb]) k⟩

/-! ## Auto-baud in a system -/

open Autobaud in
/-- **Auto-baud with other engines.** Engine `e` runs the auto-baud program and is
the sole owner of IO3 (output pin 9). The sync input is on IN0. The other engines
run any programs, on any other pins, shared or not. Then engine `e` halts with no
`ILL` and no `LATE`, it reports the measured span, its events are the UART frames at
the measured rate, and the IO3 pad follows those events in every cycle. -/
theorem autobaud_in_system (Y : Sys) (hY : Y.Ok) (e n y0 y1 y2 y3 y4 : Nat) (bs : List Nat)
    (he : e < Y.n) (hi : Y.init e = start abMem n)
    (hown : ∀ i, i < Y.n → (Y.own i 9 = true ↔ i = e))
    (hS : SyncIn { Y.host e with bus := Y.ext } n y0 y1 y2 y3 y4) (hbs : ∀ b ∈ bs, b < 256)
    (hw : (Y.host e).fin.map Prod.snd = bs ++ [256]) (ht : ∀ p ∈ (Y.host e).fin, p.1 ≤ y4) :
    ∃ N, (Y.at e N).halted = true ∧ (Y.at e N).fIll = false ∧ (Y.at e N).fLate = false ∧
      (Y.at e N).pushed = [(y4 + 5, y4 - y0)] ∧
      (Y.at e N).evs = ev0 n :: uartLine (y0 - 2) (y4 - y0) 10 bs ∧
      ∀ x, resOe Y.n Y.own Y.drv 9 x = (drive (Y.at e N) 9 x).2 ∧
        ((drive (Y.at e N) 9 x).2 = true → Y.bus 7 x = (drive (Y.at e N) 9 x).1) := by
  have hfall : ∀ y, fall (Y.view e) y = fall { Y.host e with bus := Y.ext } y := by
    intro y
    have h0 : ∀ x, Y.bus 0 x = Y.ext 0 x := hY.bus_in rfl
    simp only [fall, Env.edge, Env.lvl, Sys.view, h0]
  have hS' : SyncIn (Y.view e) n y0 y1 y2 y3 y4 :=
    { hS with
      f0 := by rw [hfall]; exact hS.f0
      f1 := by rw [hfall]; exact hS.f1
      f2 := by rw [hfall]; exact hS.f2
      f3 := by rw [hfall]; exact hS.f3
      f4 := by rw [hfall]; exact hS.f4
      quiet := fun z a b c d f g => by rw [hfall]; exact hS.quiet z a b c d f g }
  obtain ⟨N, h1, h2, h3, h4, h5⟩ :=
    autobaud_reply (Y.view e) n y0 y1 y2 y3 y4 bs hS' hbs hw ht
  rw [← hi] at h1 h2 h3 h4 h5
  refine ⟨N, h1, h2, h3, h4, h5, fun x => ?_⟩
  have hd := hY.drv_eq e he N x (Or.inl h1) 9
  obtain ⟨r1, r2⟩ := res_sole Y.n Y.own Y.drv 9 x e he hown
  rw [hd] at r1 r2
  refine ⟨r1, fun hq => ?_⟩
  rw [hY.bus_eq, pad, r1, hq]
  exact r2 hq

end ProtoEmu.Isa
