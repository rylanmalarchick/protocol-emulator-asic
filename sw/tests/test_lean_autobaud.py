"""The Lean auto-baud proof (lean/ProtoEmu/Isa/Autobaud.lean) is about a copy
of the firmware words. This test checks that the copy matches autobaud()."""

import re
from pathlib import Path

from protoemu import firmware

LEAN_FILE = Path(__file__).resolve().parents[2] / "lean" / "ProtoEmu" / "Isa" / "Autobaud.lean"


def lean_ab_words():
    text = LEAN_FILE.read_text()
    m = re.search(r"def abWords : List Nat :=\s*\[([^\]]*)\]", text)
    assert m, "abWords not found in Autobaud.lean"
    return [int(w, 16) for w in re.findall(r"0x[0-9a-fA-F]+", m.group(1))]


def test_lean_copy_matches_firmware():
    assert lean_ab_words() == firmware.autobaud()
