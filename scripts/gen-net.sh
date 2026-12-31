#!/usr/bin/env bash
# Regenerate the Lean netlist models of the compare and capture units
# (lean/ProtoEmu/Net/PeCmp.lean, PeCap.lean) from src/pe_cmp.v, src/pe_cap.v.
# Needs yosys (OSS CAD Suite) and python3. CI runs this and fails on a diff.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for pair in pe_cmp:PeCmp pe_cap:PeCap; do
    mod=${pair%%:*}
    name=${pair##*:}
    yosys -q -p "read_verilog src/$mod.v; prep -top $mod; flatten; proc; opt -full; techmap; opt -full; dffunmap; setundef -zero; opt_clean -purge; write_json $tmp/$mod.json"
    python3 scripts/yosys2lean.py "$tmp/$mod.json" "$mod" "ProtoEmu.Net.$name" > "lean/ProtoEmu/Net/$name.lean"
done
