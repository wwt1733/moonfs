"""Exercise the actual CLI exit status and bytes against temporary fixture variants."""
import argparse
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
    def run(*args, error=None, package="cmd/main"):
        proc = subprocess.run(
            ["moon", "run", package, "--target", target, "--frozen", "--", *args],
            cwd=ROOT, capture_output=True, timeout=120,
        )
        if error is None:
            assert proc.returncode == 0, (args, proc.stdout[:500], proc.stderr[:500])
        else:
            assert proc.returncode != 0, f"unexpected success: {args}"
            assert error in proc.stdout + proc.stderr, (args, proc.stdout[-500:], proc.stderr[-500:])
        return proc.stdout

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

    sample = tmp / "sample.img"
    # Keep the root directory readable, but break the stream of one child.
    broken = bytearray(original)
    struct.pack_into("<q", broken, data_attr(broken, 7) + 0x18, -1)
    sample.write_bytes(broken)
    run(sample, package="examples/walk", error=b"walk stopped:")

    attr = data_attr(original, 6)
    value = attr + struct.unpack_from("<H", original, attr + 20)[0]
    for text in [b"", b"x", b"\n\n", "中🦊".encode(), b"a\x00b", b"\xff\xfe"]:
        image = bytearray(original)
        struct.pack_into("<I", image, attr + 16, len(text))
        image[value:value + len(text)] = text
        sample.write_bytes(image)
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
        assert dest.read_bytes() == pattern[:valid] + bytes(len(pattern) - valid), name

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
    partial = run("info", sample)
    assert b"partition 3: unsupported ext4 feature: INLINE_DATA 0x00008000" in partial
    assert b"#0 ntfs" in partial and b"#1 ext4" not in partial
    assert b"record 7" in run("stat", sample, "/big.bin")
    for index, path in [("0", NTFS), ("1", EXT4)]:
        dest = tmp / ("volume-" + index)
        run("export", MIXED, "/big.bin", dest, "--volume", index)
        expected = tmp / ("expected-" + index)
        run("export", path, "/big.bin", expected)
        assert dest.read_bytes() == expected.read_bytes()
    print(f"{target}: walk, no overwrite, arguments, exit status, text, binary, ADS, valid length and volume selection passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=["js", "wasm", "wasm-gc", "native"], default="js")
    options = parser.parse_args()
    (ROOT / "_build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "_build") as folder:
        check_gpt(Path(folder))
        check_cli(options.target, Path(folder))
