import ProtoEmu.Isa.Model

/-!
# Engines (docs/isa.md, "Engines")

The chip holds `n` engines. They share `NOW`, the host port, and `RUN`, and
each engine has its own state (rules 1 and 2). This file models that and states
proof target G4.

Two facts drive the model:

* `src/project.v` passes the same `in_lvl` to every engine. The resolved pad
  levels are therefore one function of the system state, not one per engine.
* An engine reads the pad level of an `IO` pin, so it sees its own drive and
  another engine's drive (rule 6). That is the only channel between engines.

`docs/isa.md` states G4 as: an engine's run depends only on its own memory, its
FIFO from the host, and the input pin levels it sees.

* `g4_cycle` is the statement for one cycle: each engine moves by `Isa.step` of
  its own state, under the levels it sees.
* `g4_disjoint` is the case where no engine drives an `IO` pin: the levels are
  then the external levels, so the environment is the standalone one.
* `g4_run_disjoint` is the whole-run form of that case, on the pair model
  (`SysP`, `sysStepP`, `sysRunP`): the states of each engine in the system are
  its own standalone ISA run on its own host events and its own memory.

Open: the whole-run form with engines that drive `IO` pins. The levels an engine
sees then depend on the other engines, so the statement needs a trace
equivalence, not a closed-form run.

Engines are a list, engine 0 first. The run mask (rule 3) is outside the model:
an engine that must not run gets no host environment and no pin.
-/

namespace ProtoEmu.Isa

/-- Owner mask of one output pin: one bit per engine, engine 0 first. CONFIG
bits `8 + 4k + e` in `docs/isa.md`. -/
abbrev PinOwn := List Bool

/-- Owner masks by output pin (compare index: `OUT0`..`OUT5` are 0..5,
`IO0`..`IO7` are 6..13). -/
abbrev Own := Nat → PinOwn

/-- What compare unit `o` drives in cycle `c`: `(lvl, oe)`. Before the first
action the pin is low and released, as after reset. -/
def drive (s : St) (o c : Nat) : Bool × Bool :=
  s.evs.foldl (fun a e => if e.o == o && e.cyc ≤ c then (e.lvl, e.oe) else a) (false, false)

/-- Some engine owns a pin: one owner bit is 1. -/
def anyOwn : List Bool → Bool
  | [] => false
  | o :: os => o || anyOwn os

/-- Rule 5: the AND over owners of (drives high, or releases). -/
def andOwners : List Bool → List St → Nat → Nat → Bool
  | [], _, _, _ => true
  | _ :: _, [], _, _ => true
  | o :: os, s :: ss, k, c =>
      (!o || (drive s k c).1 || !(drive s k c).2) && andOwners os ss k c

/-- Rule 5: an `IO` pin is enabled when any owner enables it. -/
def orOwnersOe : List Bool → List St → Nat → Nat → Bool
  | [], _, _, _ => false
  | _ :: _, [], _, _ => false
  | o :: os, s :: ss, k, c => (o && (drive s k c).2) || orOwnersOe os ss k c

/-- Some engine owns output pin `k`. -/
def hasOwn (own : Own) (k : Nat) : Bool := anyOwn (own k)

/-- Rule 5: the pin level is the AND of the levels its owners drive. An owner
that releases the pin counts as 1. A pin with no owner is low. `src/project.v`
builds the same value in its `pin_lvl` block. The pad then reports the external
level on a released pin, which `sysBus` does. -/
def resLvl (own : Own) (ss : List St) (k c : Nat) : Bool :=
  hasOwn own k && andOwners (own k) ss k c

/-- Rule 5: an `IO` pin is enabled when any owner enables it. -/
def resOe (own : Own) (ss : List St) (k c : Nat) : Bool := orOwnersOe (own k) ss k c

/-- Input unit `u` reads output pin `u + 2`. Units 4..11 are `IO0`..`IO7`, which
are compare indices 6..13. Units 0..3 are `IN0`..`IN3` and read no pin. -/
def ioPin (u : Nat) : Bool := 4 ≤ u && u < 12

/-- Rule 6: the level of input unit `u` in bus cycle `x`. An `IO` unit takes the
pad level when some engine drives the pin, else the external level. The same
function serves every engine, because `src/project.v` shares `in_lvl`. -/
def sysBus (own : Own) (ext : Nat → Nat → Bool) (ss : List St) (u x : Nat) : Bool :=
  if _h : ioPin u then
    if resOe own ss (u + 2) x then resLvl own ss (u + 2) x else ext u x
  else ext u x

/-- The environment one engine gets: the levels it sees, plus its own FIFO
events from the host. -/
def sysEnv (own : Own) (ext : Nat → Nat → Bool) (host : Env) (ss : List St) : Env :=
  { bus := sysBus own ext ss, fin := host.fin, pops := host.pops }

/-- An empty environment: no levels and no host words. -/
def noEnv : Env := { bus := fun _ _ => false, fin := [], pops := [] }

/-- One system cycle over `(host environment, engine state)` pairs. Every engine
steps on the same snapshot, so all engines resolve the pin levels of the cycle
before. -/
def sysStepAux (own : Own) (ext : Nat → Nat → Bool) (snap : List St) :
    List (Env × St) → List St :=
  List.map fun p => step (sysEnv own ext p.1 snap) p.2

/-- One system cycle of every engine. `List.zip` stops at the shorter list, so
an engine with no host environment does not run: that is the run mask of
rule 3. -/
def sysStep (own : Own) (ext : Nat → Nat → Bool) (hosts : List Env) (ss : List St) :
    List St :=
  sysStepAux own ext ss (List.zip hosts ss)

/-- `k` system cycles. -/
def sysRun (own : Own) (ext : Nat → Nat → Bool) (hosts : List Env) :
    Nat → List St → List St
  | 0, ss => ss
  | k + 1, ss => sysRun own ext hosts k (sysStep own ext hosts ss)

/-! ## Pin resolution facts (rule 5) -/

/-- A pin with no owner is low (rule 5). -/
theorem resLvl_none (own : Own) (ss : List St) (k c : Nat) (h : anyOwn (own k) = false) :
    resLvl own ss k c = false := by
  rw [resLvl, hasOwn, h]
  exact Bool.false_and _

/-- With one owner, the pin follows that engine: its level while the engine
drives, and 1 while the engine releases (rule 5). -/
theorem resLvl_one (own : Own) (k c : Nat) (s : St)
    (ho : own k = [true]) :
    resLvl own [s] k c = (drive s k c).1 || !(drive s k c).2 := by
  rw [resLvl, hasOwn, ho]
  simp only [anyOwn, andOwners]
  by_cases h1 : (drive s k c).1 <;> by_cases h2 : (drive s k c).2 <;> simp [h1, h2]

/-- With one owner that drives the pin, the pin is that engine's level. This is
the "with one owner, the pin is that engine's pin" case of rule 5. -/
theorem resLvl_one_driven (own : Own) (k c : Nat) (s : St) (ho : own k = [true])
    (hd : (drive s k c).2 = true) : resLvl own [s] k c = (drive s k c).1 := by
  rw [resLvl, hasOwn, ho]
  simp only [anyOwn, andOwners]
  rw [hd]
  by_cases h1 : (drive s k c).1 <;> simp [h1]

/-! ## G4 -/

/-- Proof target G4, one cycle. The system maps each engine over `Isa.step` of
that engine's own state, under the levels it sees and its own host events.
Nothing else enters: the other engines reach an engine only through `sysBus`,
the levels it sees. -/
theorem g4_cycle {own : Own} {ext : Nat → Nat → Bool} {snap : List St}
    {pairs : List (Env × St)} :
    sysStepAux own ext snap pairs =
      pairs.map fun p => step (sysEnv own ext p.1 snap) p.2 := rfl

/-- Proof target G4, one cycle, one engine. The first engine of the list steps
by `Isa.step` with its own host events and its own state. The list is uniform,
so any engine can be put first. -/
theorem g4_step_engine {own : Own} {ext : Nat → Nat → Bool} {host : Env}
    {hosts : List Env} {s : St} {ss : List St} :
    (sysStep own ext (host :: hosts) (s :: ss)).head? =
      some (step (sysEnv own ext host (s :: ss)) s) := by
  simp [sysStep, sysStepAux]

/-- Proof target G4, the disjoint case. No engine drives an `IO` pin, so every
level the engine sees is the external level, and its environment is the
standalone one. -/
theorem g4_disjoint {own : Own} {ext : Nat → Nat → Bool} {host : Env} {ss : List St}
    (h : ∀ u x, ioPin u → resOe own ss (u + 2) x = false) :
    sysEnv own ext host ss = { bus := ext, fin := host.fin, pops := host.pops } := by
  have hb : sysBus own ext ss = ext := by
    funext u x
    unfold sysBus
    split
    · rw [h u x ‹ioPin u›]
      simp
    · rfl
  simp [sysEnv, hb]

/-- The standalone environment of one engine when no engine drives an `IO` pin: the
external levels, plus its own FIFO events from the host. -/
def envExt (ext : Nat → Nat → Bool) (host : Env) : Env :=
  { bus := ext, fin := host.fin, pops := host.pops }

/-- `run env (k + 1) s` is one ISA step followed by `k` more. -/
theorem run_succ (env : Env) (k : Nat) (s : St) :
    run env k (step env s) = run env (k + 1) s := rfl

/-- A system state as pairs: one `(host environment, engine state)` pair per engine,
engine 0 first. The run mask (rule 3) is the absence of a pair. This is the form the
whole-run G4 needs, because each pair advances on its own. -/
abbrev SysP := List (Env × St)

/-- The engine states of a system. -/
def sysStates : SysP → List St := List.map Prod.snd

/-- One system cycle on pairs. -/
def sysStepP (own : Own) (ext : Nat → Nat → Bool) (ps : SysP) : SysP :=
  ps.map fun p => (p.1, step (sysEnv own ext p.1 (sysStates ps)) p.2)

/-- `k` system cycles on pairs. -/
def sysRunP (own : Own) (ext : Nat → Nat → Bool) : Nat → SysP → SysP
  | 0, ps => ps
  | k + 1, ps => sysRunP own ext k (sysStepP own ext ps)

/-- Proof target G4, whole run, disjoint case. No engine drives an `IO` pin, so the
levels every engine sees are the external ones. Then each engine's states in the
system are its own standalone ISA run on its own host events and its own memory:
nothing from a neighbour reaches it. -/
theorem g4_run_disjoint {own : Own} {ext : Nat → Nat → Bool}
    (h : ∀ (ss : List St) (u x : Nat), ioPin u → resOe own ss (u + 2) x = false) :
    ∀ (k : Nat) (ps : SysP),
      (sysRunP own ext k ps).map Prod.snd =
        ps.map (fun p => run (envExt ext p.1) k p.2) := by
  have henv : ∀ (host : Env) (ss : List St), sysEnv own ext host ss = envExt ext host :=
    fun host ss => g4_disjoint (h ss)
  -- One system cycle with every engine's environment replaced by its external one.
  have hsys : ∀ (ps : SysP), sysStepP own ext ps =
      List.map (fun p : Env × St => (p.1, step (envExt ext p.1) p.2)) ps := by
    intro ps
    induction ps with
    | nil => rfl
    | cons a ps ihp =>
      unfold sysStepP sysStates
      rw [show (fun p => (p.1, step (sysEnv own ext p.1 (List.map Prod.snd (a :: ps))) p.2)) =
          (fun p : Env × St => (p.1, step (envExt ext p.1) p.2)) from by
            funext p
            exact Prod.mk.injEq _ _ _ _ |>.mpr ⟨rfl,
              congrArg (fun e => step e p.2) (henv p.1 _)⟩]
  -- The two maps collapse into one more ISA run step.
  have hmap : ∀ (k : Nat) (ps : List (Env × St)),
      (List.map (fun p : Env × St => (p.1, step (envExt ext p.1) p.2)) ps).map
        (fun p : Env × St => run (envExt ext p.1) k p.2) =
      List.map (fun p : Env × St => run (envExt ext p.1) (k + 1) p.2) ps := by
    intro k ps
    induction ps generalizing k with
    | nil => rfl
    | cons a ps ihp =>
      rw [List.map_cons, List.map_cons, List.map_cons, ihp]
      exact congrArg (fun x => x :: List.map _ ps) (run_succ (envExt ext a.1) k a.2)
  intro k
  induction k with
  | zero => intro ps; simp [sysRunP, run]
  | succ k ih =>
    intro ps
    show (sysRunP own ext k (sysStepP own ext ps)).map Prod.snd =
      ps.map (fun p => run (envExt ext p.1) (k + 1) p.2)
    rw [ih (sysStepP own ext ps), hsys, hmap]
