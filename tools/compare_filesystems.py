"""Compare release CLI output with e2fsprogs and ntfs-3g, without mounting."""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import tempfile

from streaming_regression import DATA, command, run


def moon_list(cmd, image, path):
    rows = json.loads(run(cmd, "ls", image, path, "--json"))["entries"]
    assert all(row["issue"] is None for row in rows)
    result = {row["name"]: row for row in rows}
    assert len(result) == len(rows), "duplicate names"
    return result


def compare_ext4(cmd, tmp):
    disk = DATA / "ext4.img"
    for path in ("/", "/sub", "/many"):
        entries = moon_list(cmd, disk, path)
        rows = run(["debugfs"], "-R", f"ls -p {path}", disk).decode().splitlines()
        names = set()
        for row in rows:
            if not row.strip():
                continue
            _, inode, mode, _, _, name, length, _ = row.split("/")
            if name in (".", ".."):
                continue
            assert name not in names
            names.add(name)
            entry = entries[name]
            assert entry["reference"] == "inode " + inode, entry
            assert entry["mode"] == mode[-4:], entry
            if length:
                assert entry["size"] == int(length), entry
        assert entries.keys() == names, (path, names ^ entries.keys())
        if path == "/many":
            assert len(names) == 400
    for path in ("/hello.txt", "/sub/nested.txt", "/big.bin", "/sparse.bin", "/unwritten.bin"):
        expected = run(["debugfs"], "-R", f"cat {path}", disk)
        out = tmp / Path(path).name
        run(cmd, "export", disk, path, out)
        assert expected and out.read_bytes() == expected, path
        print("debugfs", path, len(expected), hashlib.sha256(expected).hexdigest())
    print("debugfs: 3 directories including 400 entries under /many")


def compare_ntfs(cmd, tmp):
    # ntfs-3g expects a volume. Decode the fixture's MBR independently.
    disk = DATA / "win-ntfs.img"
    partition = tmp / "windows.ntfs"
    with disk.open("rb") as source:
        header = source.read(512)
        assert header[510:] == b"\x55\xaa" and header[450] == 7
        lba, count = struct.unpack_from("<II", header, 454)
        assert 0 < lba < lba + count <= disk.stat().st_size // 512
        source.seek(lba * 512)
        partition.write_bytes(source.read(count * 512))
    expected_names = set(run(["ntfsls"], partition).decode().splitlines())
    entries = moon_list(cmd, disk, "/")
    assert expected_names == {name for name in entries if not name.startswith("$")}
    for name in ("big.txt", "mixed.bin", "plain.txt", "small.txt"):
        expected = run(["ntfscat"], partition, "/" + name)
        out = tmp / name
        run(cmd, "export", disk, "/" + name, out)
        assert entries[name]["size"] == len(expected) > 0, name
        assert out.read_bytes() == expected, name
        print("ntfscat", name, len(expected), hashlib.sha256(expected).hexdigest())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=["native", "js"], default="native")
    cmd = command(parser.parse_args().target)
    with tempfile.TemporaryDirectory(prefix="moonfs-compare-") as folder:
        tmp = Path(folder)
        compare_ext4(cmd, tmp)
        compare_ntfs(cmd, tmp)


if __name__ == "__main__":
    main()
