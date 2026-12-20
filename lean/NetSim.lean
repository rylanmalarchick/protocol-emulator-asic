import ProtoEmu.Net.PeCmp
import ProtoEmu.Net.PeCap

/-!
`protoemu-netsim`: run a generated netlist model on input vectors.

Input on stdin: the unit name (`pe_cmp` or `pe_cap`) on the first line, then
one line of `0`/`1` input bits per cycle, in `In` field order. Output: one
line of state bits per cycle, in `St` field order, after the clock edge.
The state starts from `init`. `scripts/net-cosim.py` compares the output with
iverilog on the RTL.
-/

def bits (s : String) : List Bool := s.toList.map (· == '1')
def str (l : List Bool) : String := String.ofList (l.map (fun b => if b then '1' else '0'))

def runCmp (ls : List String) : List String :=
  (ls.foldl (fun (acc : ProtoEmu.Net.PeCmp.St × List String) l =>
    let s := ProtoEmu.Net.PeCmp.step acc.1 (ProtoEmu.Net.PeCmp.In.ofList (bits l))
    (s, str s.toList :: acc.2)) (ProtoEmu.Net.PeCmp.init, [])).2.reverse

def runCap (ls : List String) : List String :=
  (ls.foldl (fun (acc : ProtoEmu.Net.PeCap.St × List String) l =>
    let s := ProtoEmu.Net.PeCap.step acc.1 (ProtoEmu.Net.PeCap.In.ofList (bits l))
    (s, str s.toList :: acc.2)) (ProtoEmu.Net.PeCap.init, [])).2.reverse

def main : IO UInt32 := do
  let input ← (← IO.getStdin).readToEnd
  match (input.splitOn "\n").filter (· ≠ "") with
  | "pe_cmp" :: ls => IO.println ("\n".intercalate (runCmp ls)); return 0
  | "pe_cap" :: ls => IO.println ("\n".intercalate (runCap ls)); return 0
  | _ => IO.eprintln "protoemu-netsim: first line must be pe_cmp or pe_cap"; return 1
