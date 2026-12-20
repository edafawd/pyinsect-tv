"""Fails unless the app's answers (Swift + Core ML) match the reference (Python + ONNX).

    python compare.py reference.jsonl app.jsonl classes.json
"""

import json
import sys

reference, app = ([json.loads(line) for line in open(p) if line.strip()] for p in sys.argv[1:3])
classes = json.load(open(sys.argv[3]))
problems = 0
if len(reference) != len(app):
    sys.exit(f"{len(reference)} reference answers but {len(app)} app answers")
for ref, got in zip(reference, app):
    (ref_top, ref_conf), (got_top, got_conf) = ref["top3"][0], got["top3"][0]
    ok = (
        ref["photo"] == got["photo"]
        and ref["lowRes"] == got["lowRes"]
        and ref_top == got_top
        # JPEGs decode a little differently with Apple's ImageIO than with libjpeg (Pillow),
        # like Safari vs Chrome; PNGs match within 0.1 point. Weak guesses can move a few points.
        and abs(ref_conf - got_conf) <= 5.0
        and abs(ref["sim"] - got["sim"]) <= 0.01
    )
    problems += not ok
    print(
        "OK  " if ok else "BAD ",
        got["photo"],
        classes[got_top]["id"],
        f"app {got_conf:.2f}% sim {got['sim']:.4f} | reference {classes[ref_top]['id']} "
        f"{ref_conf:.2f}% sim {ref['sim']:.4f} | {got.get('verdict')}",
    )
sys.exit(f"{problems} photo(s) differ" if problems else 0)
