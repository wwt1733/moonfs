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

    section = readme.split("## 按需读取与分块接口（仓库源码）\n", 1)[1].split("\n## ", 1)[0]
    window_source = re.search(r"^\x60\x60\x60moonbit\n(.*?)^\x60\x60\x60$", section, re.M | re.S)[1]
    section = readme.split("### 供脚本使用的 JSON\n", 1)[1].split("\n### ", 1)[0]
    expected_json = json.loads(re.search(r"^```json\n(.*?)^```$", section, re.M | re.S)[1])
    proposal = (ROOT / "docs/proposal.md").read_text(encoding="utf-8")
    for document in (readme, proposal):
        assert "https://wwt1733.github.io/moonfs/demo/#mixed" in document
        assert "stat testdata/mixed-gpt.img /big.bin --volume 1 --json" in document
        assert "cat testdata/ext4.img /hello.txt --offset 7 --length 6" in document
        assert "Image::from_reader" in document and "copy_to" in document
        assert "Mooncakes 0.4.1" in document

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
    assert output("node", cli, "cat", "testdata/ext4.img", "/hello.txt",
                  "--offset", "7", "--length", "6") == b"moonfs"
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
        # Compile the callback example exactly as documented. Feed it the memory
        # fixture and verify its output independently against the original pattern.
        harness = """
///|
fn main raise {
  let bytes = @fs.read_file_to_bytes("testdata/mixed-gpt.img")
  let image = @block.Image::from_bytes(bytes)
  let mut parts = 0
  let mut actual = b""
  let written = extract_window(image.size(), fn(at, n) {
    Ok(image.read(at, n)) catch { err => Err(@block.reason_of(err)) }
  }, fn(chunk) {
    if chunk.length() != 64 { return Err("unexpected chunk length") }
    parts += 1
    actual = actual + chunk
    Ok(())
  })
  let expected = Bytes::makei(128, i => (((i + 512) * 37 + 11) % 256).to_byte())
  println(parts.to_string() + "/" + written.to_string() + "/" + (actual == expected).to_string())
}
"""
        (package / "main.mbt").write_text(window_source + harness, encoding="utf-8")
        actual = output("moon", "run", package.name, "--target", "js", "--frozen")
        assert actual.decode().splitlines() == ["2/128/true"], actual
    print("README verified: mixed GPT, text and JSON, stderr, both volumes, 14-byte text, walk, ntfs 64/1000 and two 64-byte chunks")


if __name__ == "__main__":
    main()
