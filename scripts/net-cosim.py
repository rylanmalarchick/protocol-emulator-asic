#!/usr/bin/env python3
"""Co-simulate the generated Lean netlist models with iverilog on the RTL.

For pe_cmp and pe_cap: drive random inputs for N cycles into both the Lean
model (protoemu-netsim) and the RTL module (iverilog), and compare every state
bit after every clock edge. Exit 1 on the first mismatch.

Usage: net-cosim.py [cycles] [seed]
Needs: iverilog, vvp, and lean/.lake/build/bin/protoemu-netsim (lake build).
"""

import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
NETSIM = ROOT / "lean" / ".lake" / "build" / "bin" / "protoemu-netsim"


def fields(lean_file, struct):
    text = (ROOT / "lean" / "ProtoEmu" / "Net" / lean_file).read_text()
    body = re.search(rf"structure {struct} where\n(.*?)\n  deriving", text, re.S).group(1)
    return re.findall(r"^\s+(\w+) : Bool", body, re.M)


def vname(field):
    """Lean field `ti_3` -> Verilog `ti[3]`; `pend` -> `pend`."""
    m = re.fullmatch(r"(\w+?)_(\d+)", field)
    if m and m.group(1) not in ("rst",):
        return f"{m.group(1)}[{m.group(2)}]"
    return field


def vectors(unit, ins, n, rng):
    rows = []
    for t in range(n):
        v = {f: rng.random() < 0.5 for f in ins}
        v["rst_n"] = t > 0 and rng.random() > 0.01
        v["start"] = rng.random() < 0.01
        if unit == "pe_cmp":
            v["run"] = rng.random() > 0.02
            v["ld"] = rng.random() < 0.15
            now = t % 65536
            ti = (now + rng.randrange(0, 12)) % 65536    # fire soon, so fires happen
            for k in range(16):
                v[f"now_{k}"] = bool(now >> k & 1)
                v[f"ti_{k}"] = bool(ti >> k & 1)
        else:
            v["arm"] = rng.random() < 0.05
            v["take"] = rng.random() < 0.1
            v["rise"] = rng.random() < 0.2
            v["fall"] = rng.random() < 0.2
        rows.append("".join("1" if v[f] else "0" for f in ins))
    return rows


def run_rtl(unit, ins, sts, rows, tmp):
    (tmp / "vec.txt").write_text("\n".join(rows) + "\n")
    ports = {}
    for k, f in enumerate(ins):
        ports.setdefault(re.sub(r"_\d+$", "", f) if vname(f) != f else f, []).append((f, k))
    decl, conn = [], []
    for p, bits in ports.items():
        width = len(bits)
        decl.append(f"  reg [{width - 1}:0] {p};" if width > 1 else f"  reg {p};")
        conn.append(f".{p}({p})")
    assign = [f"    {vname(f)} = v[{len(ins) - 1 - k}];" for k, f in enumerate(ins)]
    show = " ".join("%b" for _ in sts)
    args = ", ".join(f"dut.{vname(f)}" for f in sts)
    tb = f"""`timescale 1ns/1ps
module tb;
  reg clk = 0;
{chr(10).join(decl)}
  reg [{len(ins) - 1}:0] mem [0:{len(rows) - 1}];
  reg [{len(ins) - 1}:0] v;
  integer t;
  {unit} dut (.clk(clk), {", ".join(conn)});
  initial begin
    $readmemb("{tmp / 'vec.txt'}", mem);
    for (t = 0; t < {len(rows)}; t = t + 1) begin
      v = mem[t];
{chr(10).join(assign)}
      #1 clk = 1;
      #1 $display("{show}", {args});
      #1 clk = 0;
    end
    $finish;
  end
endmodule
"""
    (tmp / "tb.v").write_text(tb)
    out = tmp / "sim"
    subprocess.run(["iverilog", "-g2012", "-o", str(out), str(tmp / "tb.v"),
                    str(ROOT / "src" / f"{unit}.v")], check=True)
    res = subprocess.run(["vvp", "-n", str(out)], check=True, capture_output=True, text=True)
    return [ln.replace(" ", "") for ln in res.stdout.splitlines() if re.fullmatch(r"[01 ]+", ln)]


def main():
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 3000
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    rng = random.Random(seed)
    status = 0
    for unit, lean_file in (("pe_cmp", "PeCmp.lean"), ("pe_cap", "PeCap.lean")):
        ins, sts = fields(lean_file, "In"), fields(lean_file, "St")
        rows = vectors(unit, ins, n, rng)
        lean = subprocess.run([str(NETSIM)], input=unit + "\n" + "\n".join(rows) + "\n",
                              check=True, capture_output=True, text=True).stdout.split()
        with tempfile.TemporaryDirectory() as d:
            rtl = run_rtl(unit, ins, sts, rows, Path(d))
        if len(lean) != n or len(rtl) != n:
            print(f"{unit}: expected {n} rows, Lean {len(lean)}, RTL {len(rtl)}")
            status = 1
            continue
        bad = [t for t in range(n) if lean[t] != rtl[t]]
        changes = sum(lean[t] != lean[t - 1] for t in range(1, n))
        if bad:
            t = bad[0]
            diff = [sts[k] for k in range(len(sts)) if lean[t][k] != rtl[t][k]]
            print(f"{unit}: {len(bad)} of {n} cycles differ, first at cycle {t}: {diff}")
            status = 1
        else:
            print(f"{unit}: Lean model and RTL agree on {n} cycles, {changes} state changes")
    return status


if __name__ == "__main__":
    sys.exit(main())
