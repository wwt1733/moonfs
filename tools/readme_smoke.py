"""Check the README recipe with the release JS artifacts and the literal example."""
import json
from pathlib import Path
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build/js/release/build"
MIXED = "testdata/mixed-gpt.img"


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, timeout=120)


def main():
    readme = (ROOT / "README.md").read_text(encoding="utf-8")
    section = readme.split("## 在 MoonBit 中使用\n", 1)[1].split("\n## ", 1)[0]
    manifest, source, expected_walk = re.findall(
        r"^```(?:text|moonbit)\n(.*?)^```$", section, re.MULTILINE | re.DOTALL
    )

    section = readme.split("### 供脚本使用的 JSON\n", 1)[1].split("\n### ", 1)[0]
    expected_json = json.loads(re.search(r"^```json\n(.*?)^```$", section, re.M | re.S)[1])
    proposal = (ROOT / "docs/proposal.md").read_text(encoding="utf-8")
    for document in (readme, proposal):
        assert "https://wwt1733.github.io/moonfs/demo/#mixed" in document
        assert "stat testdata/mixed-gpt.img /big.bin --volume 1 --json" in document

    # Exercise the files produced by moon build, without recompiling a debug CLI.
    cli = BUILD / "cmd/main/main.js"
    info = output("node", cli, "info", MIXED)
    assert b"#0 ntfs" in info and b"#1 ext4" in info, info
    for options, expected in [
        ([], ("1000 B", "1024 B", "record 7")),
        (["--volume", "1"], ("300000 B", "258048 B", "inode 13")),
    ]:
        stat = output("node", cli, "stat", MIXED, "/big.bin", *options)
        fields = dict(line.split(": ", 1) for line in stat.decode().splitlines())
        data = json.loads(output("node", cli, "stat", MIXED, "/big.bin", *options, "--json"))
        if options:
            assert data == expected_json, (data, expected_json)
        entry = data["entry"]
        assert (str(entry["size"]) + " B", str(entry["allocated"]) + " B", entry["reference"]) == expected
        assert tuple(fields[k].strip() for k in ("size", "allocated", "reference")) == expected, stat
    assert output("node", cli, "cat", "testdata/ext4.img", "/hello.txt") == b"hello, moonfs\n"
    failure = subprocess.run(["node", cli, "stat", MIXED, "/missing", "--json"],
                             cwd=ROOT, capture_output=True, timeout=120)
    assert failure.returncode != 0 and not failure.stdout and b"no such file" in failure.stderr
    walk = output("node", BUILD / "examples/walk/walk.js", "testdata/synth-ntfs.img")
    assert walk.decode().splitlines() == expected_walk.splitlines(), walk

    # Create a fresh package under the module without touching an existing readme/ directory.
    with tempfile.TemporaryDirectory(dir=ROOT, prefix="readme_") as directory:
        package = Path(directory)
        (package / "moon.pkg").write_text(manifest, encoding="utf-8")
        (package / "main.mbt").write_text(source, encoding="utf-8")
        actual = output("moon", "run", package.name, "--target", "js", "--frozen")
        assert actual.decode().splitlines() == ["ntfs 64/1000"], actual
    print("README verified: mixed GPT, text and JSON, stderr, both volumes, 14-byte text, walk and ntfs 64/1000")


if __name__ == "__main__":
    main()
