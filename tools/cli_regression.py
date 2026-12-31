"""Exercise the actual CLI exit status and bytes against temporary fixture variants."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "testdata"
NTFS = DATA / "synth-ntfs.img"
EXT4 = DATA / "ext4.img"
MIXED = DATA / "mixed-gpt.img"


def check_gpt(tmp):
    copy = tmp / "mixed.img"
    subprocess.run([sys.executable, ROOT / "tools/make_mixed_image.py", copy], check=True)
    image = copy.read_bytes()
    assert image == MIXED.read_bytes(), "regenerate testdata/mixed-gpt.img"
    last = len(image) // 512 - 1
    for lba, peer, entries_lba in [(1, last, 2), (last, 1, last - 32)]:
        header = bytearray(image[lba * 512:lba * 512 + 92])
        assert header[:8] == b"EFI PART"
        assert struct.unpack_from("<QQ", header, 24) == (lba, peer)
        crc, = struct.unpack_from("<I", header, 16)
        struct.pack_into("<I", header, 16, 0)
        assert zlib.crc32(header) == crc
        start, count, size, array_crc = struct.unpack_from("<QIII", header, 72)
        assert start == entries_lba, f"GPT header at {lba} points to wrong entry array"
        entries = image[start * 512:start * 512 + count * size]
        assert entries == image[1024:1024 + 32 * 512]
        assert zlib.crc32(entries) == array_crc


def data_attr(image, record):
    # synth-ntfs.img has a contiguous MFT starting at LCN 1.
    base = 512 + record * 1024
    offset = base + struct.unpack_from("<H", image, base + 0x14)[0]
    while offset < base + 1024:
        kind, length = struct.unpack_from("<II", image, offset)
        if kind == 0x80:
            return offset
        assert length > 0 and kind != 0xffffffff
        offset += length
    raise AssertionError(f"missing $DATA in record {record}")


def check_cli(target, tmp):
    def run(*args, error=None, warning=None, package="cmd/main"):
        proc = subprocess.run(
            ["moon", "run", package, "--target", target, "--frozen", "--", *args],
            cwd=ROOT, capture_output=True, timeout=120,
        )
        if error is None:
            assert proc.returncode == 0, (args, proc.stdout[:500], proc.stderr[:500])
        else:
            assert proc.returncode != 0, f"unexpected success: {args}"
            if package == "cmd/main":
                assert not proc.stdout, (args, "partial output on failure", proc.stdout[:500])
            assert error in proc.stderr, (args, proc.stderr[-500:])
        if warning:
            assert warning in proc.stderr, (args, proc.stderr[-500:])
            assert warning not in proc.stdout
        return proc.stdout

    def report(*args):
        raw = run(*args, "--json")
        assert len(raw.splitlines()) == 1, (args, raw[:500])
        return json.loads(raw)

    # Keep output machine-readable, with one shape per metadata command.
    assert b"--json" in run("--help")
    info = report("info", MIXED)
    assert info["size"] == MIXED.stat().st_size == info["sector_size"] * info["sector_count"]
    assert info["warnings"] == []
    assert [(v["index"], v["fs"], v["partition"], v["start_lba"]) for v in info["volumes"]] == [
        (0, "ntfs", 0, 40), (1, "ext4", 1, 85)
    ]
    assert report("partitions", MIXED)["partitions"] == info["partitions"]
    assert report("partitions", NTFS)["partitions"] == []
    assert report("info", NTFS)["volumes"][0]["partition"] is None
    for i, expected in enumerate([
        (1000, 1024, "record 7", None, None, []),
        (300000, 258048, "inode 13", "0644", "-rw-r--r--", ["sparse"]),
    ]):
        options = ["--volume", str(i)]
        listing = report("ls", MIXED, *options)
        stat = report("stat", MIXED, "/big.bin", *options)
        assert listing["volume"] == stat["volume"] == i
        assert listing["path"] == "/" and stat["path"] == "/big.bin"
        entry = stat["entry"]
        assert entry == next(e for e in listing["entries"] if e["name"] == "big.bin")
        assert entry["type"] == "file" and entry["issue"] is None
        assert tuple(entry[k] for k in ("size", "allocated", "reference", "mode", "permissions", "flags")) == expected
    assert report("stat", EXT4, "/link.txt")["entry"]["link_target"] == "target-of-link"
    assert report("stat", EXT4, "/")["entry"]["type"] == "directory"
    assert report("streams", NTFS, "/hello.txt")["streams"] == [
        dict(name="meta", size=9, allocated=9, compressed=False, sparse=False, encrypted=False)
    ]
    assert report("streams", EXT4, "/hello.txt")["streams"] == []
    run("--json", "ls", NTFS, "--json", error=b"duplicate --json")
    run("cat", NTFS, "/hello.txt", "--json", error=b"--json is not supported")
    rejected = tmp / "invalid-json-output"
    run("export", NTFS, "/hello.txt", rejected, "--json", error=b"--json is not supported")
    assert not rejected.exists()
    run("stat", NTFS, "/missing", "--json", error=b"no such file")
    run("stat", NTFS, "/不存在", "--json", error="/不存在".encode())
    if target == "wasm-gc":
        # Exceed one WASI scratch page and include a non-BMP character.
        name = "/" + "中" * 22000 + "📁"
        run("stat", NTFS, name, "--json", error=name.encode())
    run("--json", "info", tmp / "not-there.img", error=b"cannot read")

    run(package="examples/walk", error=b"usage:")
    run("extra", NTFS, package="examples/walk", error=b"usage:")
    run(tmp / "missing.img", package="examples/walk", error=b"cannot read")
    run(DATA / "mbr-ntfs.img", package="examples/walk", error=b"no readable volume")
    assert b":meta  9 B" in run(NTFS, package="examples/walk")

    for bad in ("4294967296", "4294967297", "2147483648", "-1", "abc"):
        run("ls", NTFS, "/", "--volume", bad, error=b"invalid volume")
    for name in ("info", "partitions"):
        run(name, NTFS, "--volume", "5", error=b"does not accept --volume")
    for name in ("stat", "cat", "export"):
        run(name, NTFS, error=b"wrong number")
    run("unknown", NTFS, error=b"unknown command")
    dest = tmp / "file"
    bad = tmp / "no-such-directory" / "file"
    run("cat", NTFS, "/hello.txt", "--out", bad, error=b"cannot write")
    run("export", NTFS, "/hello.txt", bad, error=b"cannot write")
    run("export", NTFS, "/", dest, error=b"is a directory")
    run("export", EXT4, "/sub", dest, error=b"is a directory")
    run("cat", NTFS, "/", "--out", dest, error=b"is a directory")
    run("cat", EXT4, "/sub", "--out", dest, error=b"is a directory")
    assert not dest.exists()
    # Use a disposable image even when testing aliases of the input.
    image_copy = tmp / "input.img"
    original = NTFS.read_bytes()
    image_copy.write_bytes(original)
    alias = str(tmp) + "/./input.img"
    existing = tmp / "existing.txt"
    existing.write_bytes(b"keep me")
    for output in (image_copy, alias, existing):
        run("export", image_copy, "/hello.txt", output, error=b"output already exists")
        run("cat", image_copy, "/hello.txt", "--out", output, error=b"output already exists")
        assert image_copy.read_bytes() == original
        assert existing.read_bytes() == b"keep me"
    for volume in [NTFS, EXT4]:
        run("ls", volume, "/hello.txt", error=b"is not a directory")
        run("stat", volume, "/hello.txt/child", error=b"no such file")
    run("streams", EXT4, "/missing", error=b"no such file")
    assert run("cat", EXT4, "/link.txt") == b"target-of-link"
    assert run("cat", NTFS, "/hello.txt") == b"hello, moonfs\n"
    run("export", NTFS, "/hello.txt:meta", dest)
    assert dest.read_bytes() == b"ads:meta\n"
    dest = tmp / "cat-meta"
    run("cat", NTFS, "/hello.txt:meta", "--out", dest)
    assert dest.read_bytes() == b"ads:meta\n"

    # File offsets are logical bytes, for both the default stream and ADS.
    for image in (NTFS, EXT4):
        assert run("cat", image, "/hello.txt", "--offset", "7", "--length", "6") == b"moonfs"
        assert run("cat", image, "/hello.txt", "--offset", "13", "--length", "99") == b"\n"
        assert run("cat", image, "/hello.txt", "--offset", "4294967297") == b""
    assert run("cat", NTFS, "/hello.txt:meta", "--offset", "4", "--length", "4") == b"meta"
    for opt in ("--offset", "--length"):
        run("stat", NTFS, "/hello.txt", opt, "1", error=b"only valid for cat and export")
        run("cat", NTFS, "/hello.txt", opt, "-1", error=b"invalid " + opt.encode())
        run("cat", NTFS, "/hello.txt", opt, "9223372036854775808", error=b"invalid " + opt.encode())
    empty = tmp / "empty"
    run("export", NTFS, "/hello.txt", empty, "--length", "0")
    assert empty.read_bytes() == b""
    run("cat", NTFS, "/hello.txt", "--out", empty, "--length", "0", error=b"output already exists")

    sample = tmp / "sample.img"
    # A bad record or inode must not look like a verified empty file.
    for path in (NTFS, EXT4):
        damaged = bytearray(path.read_bytes())
        if path == NTFS:
            damaged[512 + 7 * 1024] = 0
        else:
            offset = damaged.index(b"big.bin") - 8
            assert struct.unpack_from("<I", damaged, offset) == (13,)
            struct.pack_into("<I", damaged, offset, 4097)
        sample.write_bytes(damaged)
        entries = {e["name"]: e for e in report("ls", sample)["entries"]}
        assert entries["big.bin"]["issue"]
        assert all(entries["big.bin"][k] is None for k in ("size", "allocated", "type", "flags", "mode"))
        assert entries["hello.txt"]["size"] == 14 and entries["hello.txt"]["issue"] is None
        plain = run("ls", sample, warning=b"warning: big.bin")
        assert b"?" in next(line for line in plain.splitlines() if line.startswith(b"big.bin"))
        run("stat", sample, "/big.bin", "--json", error=b"error:")
        walk = run(sample, package="examples/walk", error=b"walk incomplete: /big.bin:")
        assert b"/big.bin  ?" in walk and b"/hello.txt  14 B" in walk
        assert b"walk incomplete:" not in walk
    # Keep the root directory readable, but break the stream of one child.
    broken = bytearray(original)
    struct.pack_into("<q", broken, data_attr(broken, 7) + 0x18, -1)
    sample.write_bytes(broken)
    walk = run(sample, package="examples/walk", error=b"walk incomplete: /big.bin:")
    assert b"/big.bin  ?" in walk and b"/hello.txt  14 B" in walk

    attr = data_attr(original, 6)
    value = attr + struct.unpack_from("<H", original, attr + 20)[0]
    for text in [b"", b"x", b"\n\n", "中🦊".encode(), b"a\x00b", b"\xff\xfe"]:
        image = bytearray(original)
        struct.pack_into("<I", image, attr + 16, len(text))
        image[value:value + len(text)] = text
        sample.write_bytes(image)
        if text == "中🦊".encode():
            # The second byte of a UTF-8 character is not valid text on its own.
            run("cat", sample, "/hello.txt", "--offset", "1", "--length", "1", error=b"is not text")
            window = tmp / "byte"
            run("cat", sample, "/hello.txt", "--offset", "1", "--length", "1", "--out", window)
            assert window.read_bytes() == text[1:2]
        if text in (b"a\x00b", b"\xff\xfe"):
            message = run("cat", sample, "/hello.txt", error=b"is not text")
            assert text not in message
            dest = tmp / ("raw-" + text.hex())
            run("cat", sample, "/hello.txt", "--out", dest)
            assert dest.read_bytes() == text
        else:
            assert run("cat", sample, "/hello.txt") == text

    # The valid length of the first extent takes precedence over continuation headers.
    for record, name, valid, pattern in [
        (7, "/big.bin", 512, bytes((i * 37 + 11) % 256 for i in range(1000))),
        (8, "/compressed.txt", 511, b"A" * 1024),
        (10, "/split.bin", 1100, bytes((i * 7 + 3) % 256 for i in range(2000))),
        (12, "/deep.bin", 0, bytes((i * 13 + 5) % 256 for i in range(2000))),
    ]:
        image = bytearray(original)
        struct.pack_into("<Q", image, data_attr(image, record) + 0x38, valid)
        sample.write_bytes(image)
        dest = tmp / f"record-{record}"
        run("export", sample, name, dest)
        expected_data = pattern[:valid] + bytes(len(pattern) - valid)
        assert dest.read_bytes() == expected_data, name
        offset = max(0, valid - 3)
        clipped = tmp / f"record-{record}-range"
        run("export", sample, name, clipped, "--offset", str(offset), "--length", "9")
        assert clipped.read_bytes() == expected_data[offset:offset + 9]

    # Give the existing two-cluster stream a name. Make space before the runlist,
    # keeping the end marker and the record's used length in sync.
    image = bytearray(original)
    base = 512 + 7 * 1024
    attr = data_attr(image, 7)
    used, = struct.unpack_from("<I", image, base + 0x18)
    length, = struct.unpack_from("<I", image, attr + 4)
    assert image[attr + 8] == 1 and used + 8 < 510
    image[attr + 72:base + used + 8] = image[attr + 64:base + used]
    image[attr + 64:attr + 72] = "meta".encode("utf-16-le")
    struct.pack_into("<I", image, base + 0x18, used + 8)
    struct.pack_into("<I", image, attr + 4, length + 8)
    struct.pack_into("<BH", image, attr + 9, 4, 64)
    struct.pack_into("<H", image, attr + 0x20, 72)
    struct.pack_into("<Q", image, attr + 0x38, 513)
    sample.write_bytes(image)
    assert b"meta" in run("streams", sample, "/big.bin")
    dest = tmp / "big-meta"
    run("export", sample, "/big.bin:meta", dest)
    assert dest.read_bytes() == bytes((i * 37 + 11) % 256 for i in range(513)) + bytes(487)

    # Exercise CLI diagnostics on a known format, including the read-only recovery flag.
    image = bytearray(EXT4.read_bytes()[:2048])
    image[1024 + 0x60] |= 0x04
    sample.write_bytes(image)
    assert b"journal recovery pending" in run("info", sample)
    image[1024 + 0x60] |= 0x10
    sample.write_bytes(image)
    run("info", sample, error=b"META_BG 0x00000010")
    run("info", sample, "--json", error=b"META_BG 0x00000010")
    run("ls", sample, error=b"META_BG 0x00000010")

    # Move both volumes into MBR slots after a partition with no recognized filesystem.
    image = bytearray(MIXED.read_bytes())
    image[:40 * 512] = bytes(40 * 512)
    image[510:512] = b"\x55\xaa"
    for slot, kind, start, count in [(0, 0x83, 1, 39), (1, 7, 40, 45), (3, 0x83, 85, 32768)]:
        struct.pack_into("<B3xII", image, 446 + slot * 16 + 4, kind, start, count)
    sample.write_bytes(image)
    info = run("info", sample)
    assert b"#0 ntfs" in info and b"partition=1  start_lba=40" in info
    assert b"#1 ext4" in info and b"partition=3  start_lba=85" in info
    assert b"record 7" in run("stat", sample, "/big.bin")
    assert b"inode 13" in run("stat", sample, "/big.bin", "--volume", "1")
    run("ls", sample, "--volume", "2", error=b"no volume #2")
    image[85 * 512 + 1024 + 0x61] |= 0x80
    sample.write_bytes(image)
    issue = "partition 3: unsupported ext4 feature: INLINE_DATA 0x00008000"
    partial = run("info", sample, warning=issue.encode())
    structured = report("info", sample)
    assert structured["warnings"] == [issue]
    assert [v["partition"] for v in structured["volumes"]] == [1]
    assert [p["index"] for p in structured["partitions"]] == [0, 1, 3]
    assert b"#0 ntfs" in partial and b"#1 ext4" not in partial
    assert b"record 7" in run("stat", sample, "/big.bin")
    for index, path in [("0", NTFS), ("1", EXT4)]:
        dest = tmp / ("volume-" + index)
        run("export", MIXED, "/big.bin", dest, "--volume", index)
        expected = tmp / ("expected-" + index)
        run("export", path, "/big.bin", expected)
        assert dest.read_bytes() == expected.read_bytes()
    # Fail beyond the first successful 64 KiB without invalidating the directory.
    # ext4.img uses a 4096-byte block and 256-byte inodes in group 0.
    damaged = bytearray(EXT4.read_bytes())
    table, = struct.unpack_from("<I", damaged, 4096 + 8)
    root = table * 4096 + 12 * 256 + 40
    assert struct.unpack_from("<HHHH", damaged, root) == (0xf30a, 4, 4, 0)
    third = root + 12 + 2 * 12
    assert struct.unpack_from("<I", damaged, third) == (24,)
    struct.pack_into("<I", damaged, third + 8, 5000)
    sample.write_bytes(damaged)
    complete = (tmp / "expected-1").read_bytes()
    head = tmp / "range-head"
    run("export", sample, "/big.bin", head, "--length", "65536")
    assert head.read_bytes() == complete[:65536]
    partial = tmp / "must-not-survive"
    run("export", sample, "/big.bin", partial, error=b"cannot read data block")
    assert not partial.exists()
    run("cat", sample, "/big.bin", "--out", partial, "--offset", "98304", error=b"cannot read data block")
    assert not partial.exists()
    tail = tmp / "range-tail"
    run("cat", sample, "/big.bin", "--out", tail, "--offset", "167936")
    assert tail.read_bytes() == complete[167936:]
    if target in ("native", "js") and sys.platform != "win32":
        # Exclusive creation must reject even a link whose target does not exist.
        missing = tmp / "absent"
        alias = tmp / "dangling"
        alias.symlink_to(missing)
        run("export", NTFS, "/hello.txt", alias, error=b"output already exists")
        assert alias.is_symlink() and not missing.exists()
    print(f"{target}: JSON, diagnostics, damaged entries, walk, no overwrite, arguments, exit status, text, binary, ADS, valid length, ranges, cleanup and volume selection passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=["js", "wasm", "wasm-gc", "native"], default="js")
    options = parser.parse_args()
    (ROOT / "_build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "_build") as folder:
        check_gpt(Path(folder))
        check_cli(options.target, Path(folder))
