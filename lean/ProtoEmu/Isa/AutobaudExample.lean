import ProtoEmu.Isa.Autobaud

/-!
# Auto-baud: a concrete instance

The hypotheses of `autobaud_reply` hold for a real input: a 0x55 sync byte
with a bit period of 13 cycles (the minimum), first falling edge at bus cycle
98, and the host byte 0x41. This shows that the theorem is not vacuous.
-/

namespace ProtoEmu.Isa.Autobaud
open ProtoEmu.Isa

/-- IN0 carries 0x55 in UART 8N1, 13 cycles per bit, start bit at bus cycle
98: low for 13 cycles from 98, 124, 150, 176, and 202. Idle high otherwise. -/
def exEnv : Env where
  bus := fun u e => if u = 0 then !(decide (98 ≤ e ∧ e < 228 ∧ (e - 98) % 26 < 13)) else true
  fin := [(0, 0x41), (0, 256)]
  pops := []

theorem exSync : SyncIn exEnv 0 100 126 152 178 204 := by
  have hb : (List.range 204).all (fun z =>
      !(decide (8 ≤ z) && z != 100 && z != 126 && z != 152 && z != 178) || !fall exEnv z) = true := by
    decide
  have hq : ∀ z, z < 204 → 8 ≤ z → z ≠ 100 → z ≠ 126 → z ≠ 152 → z ≠ 178 →
      fall exEnv z = false := by
    intro z hz h8 h0 h1 h2 h3
    have := List.all_eq_true.mp hb z (List.mem_range.mpr hz)
    simpa [h8, h0, h1, h2, h3] using this
  exact { f0 := by decide, f1 := by decide, f2 := by decide, f3 := by decide, f4 := by decide,
          quiet := fun z h1 h2 => hq z h2 h1,
          s0 := by decide, s1 := by decide, g1 := by decide, g2 := by decide, g3 := by decide,
          g4 := by decide, h1 := by decide, h2 := by decide, h3 := by decide, h4 := by decide,
          dlo := by decide, dhi := by decide }

/-- The reply to the example: 0x41 at 13 cycles per bit (`d = 104`), the start
bit at bus cycle `98 + floor(10 * 104 / 8) = 228`. -/
theorem ex_reply : ∃ N, (run exEnv N (start abMem 0)).halted = true ∧
    (run exEnv N (start abMem 0)).fIll = false ∧ (run exEnv N (start abMem 0)).fLate = false ∧
    (run exEnv N (start abMem 0)).pushed = [(209, 104)] ∧
    (run exEnv N (start abMem 0)).evs = ev0 0 :: uartLine 98 104 10 [0x41] :=
  autobaud_reply exEnv 0 100 126 152 178 204 [0x41] exSync (by decide) rfl (by decide)

end ProtoEmu.Isa.Autobaud
