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
* `drv` is what that run drives, in every cycle that the run has passed,
* `bus` is the resolved pad level (rules 5 and 6) in every cycle.

Proved here:

* `settled`: the drive in a cycle that the run has passed does not change later,
  so `drv` is well defined.
* `resLvl_iff`, `res_unowned`, `res_sole`: pin resolution (rule 5) for any
  number of owners.
* `view_congr`: an engine's run depends only on its start state, its host
  events, and the levels it sees (proof target G4).
* `view_standalone`: if no engine owns an `IO` pin, each engine's environment is
  the standalone one. `ok_exists` shows that such systems exist for every set of
  programs.
* `autobaud_in_system`: the auto-baud theorem holds for an engine in a system,
  whatever programs the other engines run, if it is the sole owner of IO3.

Not in the model: the `ILL` halt on a pin that the engine does not own (rule 4).
The model ignores such a drive. `sw/protoemu/owners.py` rejects such programs,
and `test_engines.test_eng_owner_ill` tests the RTL.

Open: existence of `Sys.Ok` when engines own `IO` pins. It needs the fact that a
run reads no level later than its own time. Until then, `autobaud_in_system`
holds for every system with `Sys.Ok`, but this file does not show that such a
system exists with an owner on IO3.
-/

namespace ProtoEmu.Isa

/-! ## Pin drive of one engine -/

/-- What compare unit `o` drives in bus cycle `x`: `(lvl, oe)`. Before the first
action the pin is low and released, as after reset. -/
def drive (s : St) (o x : Nat) : Bool × Bool :=
  s.evs.foldl (fun a e => if e.o == o && decide (e.cyc ≤ x) then (e.lvl, e.oe) else a)
    (false, false)

/-- The run of an engine has passed bus cycle `x`. -/
def St.passed (s : St) (x : Nat) : Prop := s.halted = true ∨ x < s.now

/-- `s'` extends `s`: time does not go back, and every new pin event is at or
after the time of `s`. -/
def Extends (s s' : St) : Prop :=
  s.now ≤ s'.now ∧ ∃ l, s'.evs = s.evs ++ l ∧ ∀ e ∈ l, s.now ≤ e.cyc

theorem Extends.refl (s : St) : Extends s s := ⟨Nat.le_refl _, [], by simp, by simp⟩

theorem Extends.trans {a b c : St} (h1 : Extends a b) (h2 : Extends b c) : Extends a c := by
  obtain ⟨n1, l1, e1, p1⟩ := h1
  obtain ⟨n2, l2, e2, p2⟩ := h2
  refine ⟨Nat.le_trans n1 n2, l1 ++ l2, by rw [e2, e1, List.append_assoc], ?_⟩
  intro e he
  rcases List.mem_append.1 he with h | h
  · exact p1 e h
  · exact Nat.le_trans n1 (p2 e h)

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
    split <;> rename_i h <;> simp at h <;> omega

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

/-- The drive in a cycle that the run has passed does not change later. -/
theorem Extends.drive_eq {s s' : St} (h : Extends s s') {x : Nat} (hx : x < s.now) (o : Nat) :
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

/-- Once a run has passed cycle `x`, its drive in cycle `x` is final. -/
theorem settled (env : Env) (s : St) {j k x : Nat} (hjk : j ≤ k)
    (hp : (run env j s).passed x) (o : Nat) :
    drive (run env k s) o x = drive (run env j s) o x := by
  obtain ⟨d, rfl⟩ := Nat.exists_eq_add_of_le hjk
  rw [Autobaud.run_add]
  rcases hp with h | h
  · rw [run_halted _ _ _ h]
  · exact (run_extends env d _).drive_eq h o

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

/-- Systems in which no engine owns an `IO` pin exist for every set of programs,
host events, and external levels. -/
theorem ok_exists (n : Nat) (own : Own) (ext : Nat → Nat → Bool) (host : Nat → Env)
    (init : Nat → St) (hio : ∀ e u, e < n → ioPin u = true → own e (u + 2) = false) :
    ∃ Y : Sys, Y.Ok ∧ Y.n = n ∧ Y.own = own ∧ Y.ext = ext ∧ Y.host = host ∧ Y.init = init := by
  classical
  let r : Nat → Nat → St := fun e k => run { host e with bus := ext } k (init e)
  let drv : Drv := fun e o x =>
    if h : ∃ k, (r e k).passed x then drive (r e h.choose) o x else (false, false)
  refine ⟨⟨n, own, ext, host, init, ext, drv⟩, ⟨?_, ?_⟩, rfl, rfl, rfl, rfl, rfl⟩
  · intro u x
    simp only [pad]
    cases hu : ioPin u with
    | false => simp
    | true => rw [(res_unowned n own drv (u + 2) x (fun e he => hio e u he hu)).2]; simp
  · intro e _ k x hp o
    have hp' : (r e k).passed x := hp
    have hex : ∃ k, (r e k).passed x := ⟨k, hp'⟩
    show drv e o x = drive (r e k) o x
    simp only [drv, hex, dite_true]
    rcases Nat.le_total hex.choose k with h | h
    · exact (settled _ _ h hex.choose_spec o).symm
    · exact settled _ _ h hp' o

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
