"""Measure JS release RSS and validate release CLI file offsets without mounting.

Build cmd/main first. Pass --target native to exercise the native host instead.
The >4 GiB sparse container check uses a Linux temporary filesystem.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import statistics
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "testdata"
MIB = 1 << 20

# Node starts the CLI in the same process. Measure the high-water mark at exit,
# including startup, the JS runtime and all CLI buffers, not the Python harness.
NODE_RSS = """
process.on('exit', () => console.error(process.resourceUsage().maxRSS));
require(process.argv[1]);
"""


def command(target):
    folder = ROOT / "_build" / target / "release/build/cmd/main"
    if target == "js":
        return ["node", folder / "main.js"]
    return [folder / "main.exe"]


def run(cmd, *args):
    proc = subprocess.run([*cmd, *args], cwd=ROOT, capture_output=True, timeout=90)
    assert proc.returncode == 0, (args, proc.stderr[:500])
    return proc.stdout


def measure_stat(cmd, tmp):
    sizes = (16, 64, 128)
    samples = {size: [] for size in sizes}
    for size in sizes:
        path = tmp / f"{size}.img"
        shutil.copyfile(DATA / "ext4.img", path)
        with path.open("r+b") as image:
            image.truncate(size * MIB)
    baseline = run(cmd, "stat", tmp / "16.img", "/hello.txt")
    assert b"inode 12" in baseline and b"14 B" in baseline
    for repeat in range(6):  # one warm-up per size, then five rotated rounds
        start = repeat % len(sizes)
        for size in sizes[start:] + sizes[:start]:
            proc = subprocess.run(
                ["node", "-e", NODE_RSS, cmd[1], "stat", tmp / f"{size}.img", "/hello.txt"],
                cwd=ROOT, capture_output=True, check=True, timeout=60,
            )
            assert proc.stdout == baseline, (size, proc.stdout)
            if repeat:
                samples[size].append(int(proc.stderr.strip()) / 1024)
    rss = {size: round(statistics.median(values), 2) for size, values in samples.items()}
    print("JS stat /hello.txt, container MiB -> median peak RSS MiB:", rss, flush=True)
    # The original whole-image implementation grew by ~112 MiB here. Allow
    # substantial runtime variation without accepting growth with input size.
    assert max(rss.values()) - min(rss.values()) < 32, rss


def check_large_offset(cmd, tmp):
    # The file is sparse on Linux. A valid MBR points to NTFS beyond 4 GiB.
    raw = (DATA / "synth-ntfs.img").read_bytes()
    start = (1 << 23) + 37
    sectors = (len(raw) + 511) // 512
    mbr = bytearray(512)
    mbr[510:] = b"\x55\xaa"
    struct.pack_into("<B3xII", mbr, 446 + 4, 7, start, sectors)
    disk = tmp / "distant-partition.img"
    with disk.open("wb") as image:
        image.write(mbr)
        image.seek(start * 512)
        image.write(raw)
        image.truncate((start + sectors) * 512)
    assert disk.stat().st_blocks * 512 < MIB, "expected a sparse test container"
    info = json.loads(run(cmd, "info", disk, "--json"))
    assert info["size"] == disk.stat().st_size
    assert info["volumes"][0]["start_lba"] == start
    assert run(cmd, "cat", disk, "/hello.txt") == b"hello, moonfs\n"
    assert run(cmd, "cat", disk, "/hello.txt:meta", "--offset", "4") == b"meta\n"
    print("NTFS partition opened at byte", start * 512)


def check_exports(cmd, tmp):
    # The ext4 sparse file has an empty extent tree. Increase only its logical
    # length. A full read will not fit into an Int32 buffer.
    image = tmp / "sparse.img"
    shutil.copyfile(DATA / "ext4.img", image)
    with image.open("r+b") as disk:
        disk.seek(4096 + 8)
        table, = struct.unpack("<I", disk.read(4))
        inode = table * 4096 + (16 - 1) * 256
        disk.seek(inode + 40)
        assert disk.read(4) == b"\x0a\xf3\x00\x00"
        disk.seek(inode + 4)
        disk.write(struct.pack("<I", 8193))
        disk.seek(inode + 108)
        disk.write(struct.pack("<I", 1))
    window = tmp / "区间 tail.bin"
    run(cmd, "export", image, "/sparse.bin", window, "--offset", "4294967295", "--length", "9999999")
    assert window.read_bytes() == bytes(8194)
    if sys.platform == "linux":
        # The first 64 KiB reach disk. A one-byte short write follows, then EFBIG.
        # A full in-memory read of the 4 GiB file would fail before reaching the sink.
        import resource
        import signal

        def limit_file():
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_FSIZE, (65537, 65537))

        partial = tmp / "limited.bin"
        failed = subprocess.run([*cmd, "export", image, "/sparse.bin", partial],
                                preexec_fn=limit_file, cwd=ROOT, capture_output=True, timeout=30)
        assert failed.returncode == 1 and b"cannot write" in failed.stderr, failed
        assert not partial.exists() and not failed.stdout
    # Reference SHA-256 values were recorded on Windows when creating the image.
    manifest = (DATA / "win-ntfs.manifest.txt").read_text(encoding="utf-8").splitlines()
    checked = 0
    for row in manifest:
        if row.startswith("#"):
            continue
        name, size, _, expected = row.split("\t")
        path = tmp / name
        run(cmd, "export", DATA / "win-ntfs.img", "/" + name, path)
        data = path.read_bytes()
        assert len(data) == int(size) and hashlib.sha256(data).hexdigest() == expected, row
        checked += 1
        if len(data) > 65536:
            clipped = tmp / (name + ".clip")
            run(cmd, "cat", DATA / "win-ntfs.img", "/" + name, "--out", clipped,
                "--offset", "65529", "--length", "65553")
            assert clipped.read_bytes() == data[65529:65529 + 65553]
    assert checked == 4
    print("Large logical range, 4 Windows file hashes and cross-unit exports verified")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=["js", "native"], default="js")
    target = parser.parse_args().target
    cmd = command(target)
    with tempfile.TemporaryDirectory(prefix="moonfs-io-") as folder:
        tmp = Path(folder)
        if target == "js":
            measure_stat(cmd, tmp)
        check_exports(cmd, tmp)
        if sys.platform == "linux":
            check_large_offset(cmd, tmp)


if __name__ == "__main__":
    main()
