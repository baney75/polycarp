"""Run from spaces after swift build. All settings writes go to a temporary folder."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as directory:
    file = Path(directory) / "missing" / "surfaces.json"
    env = dict(os.environ, POLYCARP_SURFACES_FILE=str(file))

    def apply(*args, status=0):
        result = subprocess.run(
            [".build/debug/baneyspaces-cli", "surfaces", "apply", *args, "--json"],
            env=env, capture_output=True, text=True, check=False,
        )
        assert result.returncode == status, result
        reply = json.loads(result.stdout)
        assert reply["ok"] == (status == 0), reply
        return reply["error"]["code"] if status else reply["data"]["preview"]

    edits = ["bar.style=glass", "bar.height=30"]
    assert apply("--dry-run", *edits)
    assert apply(*edits[:1], "bar.height=99", status=1) == "invalid_value"
    assert not file.parent.exists()
    assert not apply(*edits)
    assert json.loads(file.read_bytes())["bar"] == {"style": "glass", "height": 30}
    before = file.read_bytes()
    assert apply("bar.height=24", "--dry-run")
    assert file.read_bytes() == before
    for bad in [[], ["bar.height"], ["bar.height="], ["bar.style=\"glass"], ["bar.modules.left=["]]:
        assert apply(*bad, status=2) == "invalid_args"
        assert file.read_bytes() == before
    print("surfaces apply CLI passed")
