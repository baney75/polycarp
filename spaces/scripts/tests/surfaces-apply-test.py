"""Run from spaces after swift build. All settings writes go to a temporary folder."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

check = unittest.TestCase()

with tempfile.TemporaryDirectory() as directory:
    file = Path(directory) / "missing" / "surfaces.json"
    env = dict(os.environ, POLYCARP_SURFACES_FILE=str(file))

    def apply(*args, status=0):
        result = subprocess.run(
            [".build/debug/baneyspaces-cli", "surfaces", "apply", *args, "--json"],
            env=env, capture_output=True, text=True, check=False,
        )
        check.assertEqual(result.returncode, status, result)
        reply = json.loads(result.stdout)
        check.assertEqual(reply["ok"], status == 0, reply)
        return reply["error"]["code"] if status else reply["data"]["preview"]

    edits = ["bar.style=glass", "bar.height=30"]
    check.assertTrue(apply("--dry-run", *edits))
    for flags in [[], ["--dry-run"]]:
        check.assertEqual(apply(*flags, edits[0], "bar.height=99", status=1), "invalid_value")
    check.assertFalse(file.parent.exists())
    check.assertFalse(apply(*edits))
    check.assertEqual(json.loads(file.read_bytes())["bar"], {"style": "glass", "height": 30})
    before = file.read_bytes()
    check.assertTrue(apply("bar.height=24", "--dry-run"))
    check.assertEqual(file.read_bytes(), before)
    for bad in [[], ["bar.height"], ["bar.height="], ["bar.style=\"glass"], ["bar.modules.left=["]]:
        check.assertEqual(apply(*bad, status=2), "invalid_args")
        check.assertEqual(file.read_bytes(), before)
    print("surfaces apply CLI passed")
