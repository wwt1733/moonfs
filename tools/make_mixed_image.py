#!/usr/bin/env python3
"""拼一块 GPT 混合镜像：一个 NTFS 分区 + 一个 ext4 分区。

两个来源镜像都是现成的单卷 fixture（synth-ntfs.img 与 ext4.img），这里
只做搬运与封装，不重新编码文件系统内容——所以这个脚本在任何机器上都
能跑，不需要 mke2fs、debugfs 或 root。

    python3 tools/make_mixed_image.py testdata/mixed-gpt.img

产物的语义只有一条：两个分区各自从自己的起始 LBA 开始是一块完整的卷，
把起始 LBA 加回偏移就能读。所以它能同时验证两件事——卷探测的多卷循环，
以及"卷基址 = start_lba × 扇区大小"在两种文件系统上都成立。
"""

import struct
import sys
import uuid
import zlib
from pathlib import Path

SECTOR = 512
ENTRY_COUNT = 128
ENTRY_SIZE = 128
ENTRIES_SECTORS = ENTRY_COUNT * ENTRY_SIZE // SECTOR  # 32

# 标准 GPT 类型 GUID；uuid.bytes_le 给出的正是 GPT 需要的混合端序
TYPE_BASIC_DATA = uuid.UUID("EBD0A0A2-B9E5-4433-87C0-68B6B72699C7")
TYPE_LINUX_FS = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4")


def align_up(n: int, unit: int = SECTOR) -> int:
    return (n + unit - 1) // unit * unit


def gpt_header(
    my_lba: int,
    alt_lba: int,
    first_usable: int,
    last_usable: int,
    disk_guid: uuid.UUID,
    entries_lba: int,
    entries_crc: int,
) -> bytes:
    """92 字节的 GPT 头，CRC 覆盖前 92 字节、校验和字段按 0 计算。"""
    head = bytearray(b"EFI PART")
    head += struct.pack("<I", 0x00010000)  # revision 1.0
    head += struct.pack("<I", 92)  # header size
    head += struct.pack("<I", 0)  # crc32 placeholder
    head += struct.pack("<I", 0)  # reserved
    head += struct.pack("<Q", my_lba)
    head += struct.pack("<Q", alt_lba)
    head += struct.pack("<Q", first_usable)
    head += struct.pack("<Q", last_usable)
    head += disk_guid.bytes_le
    head += struct.pack("<Q", entries_lba)
    head += struct.pack("<I", ENTRY_COUNT)
    head += struct.pack("<I", ENTRY_SIZE)
    head += struct.pack("<I", entries_crc)
    assert len(head) == 92, len(head)
    crc = zlib.crc32(bytes(head)) & 0xFFFFFFFF
    struct.pack_into("<I", head, 16, crc)
    return bytes(head)


def partition_entry(index: int, type_guid: uuid.UUID, first: int, last: int, name: str) -> bytes:
    entry = bytearray(ENTRY_SIZE)
    entry[0:16] = type_guid.bytes_le
    # 唯一 GUID 由序号派生，保证两次生成的结果一致（可复现）
    entry[16:32] = uuid.UUID(int=0xA5A5_0000_0000_0000_0000_0000_0000_0000 + index).bytes_le
    struct.pack_into("<Q", entry, 32, first)
    struct.pack_into("<Q", entry, 40, last)
    struct.pack_into("<Q", entry, 48, 0)  # attributes
    raw_name = name.encode("utf-16-le")
    assert len(raw_name) <= 72
    entry[56 : 56 + len(raw_name)] = raw_name
    return bytes(entry)


def main() -> int:
    out_path = Path(sys.argv[1] if len(sys.argv) > 1 else "testdata/mixed-gpt.img")
    root = Path(__file__).resolve().parent.parent
    ntfs = (root / "testdata/synth-ntfs.img").read_bytes()
    ext4 = (root / "testdata/ext4.img").read_bytes()

    # 分区 1 从 LBA 40 起（前 34 个扇区留给主 GPT），分区 2 紧随其后
    ntfs_first = 40
    ntfs_sectors = align_up(len(ntfs)) // SECTOR
    ext4_first = ntfs_first + ntfs_sectors
    ext4_sectors = align_up(len(ext4)) // SECTOR
    last_usable = ext4_first + ext4_sectors - 1

    total_sectors = last_usable + 1 + ENTRIES_SECTORS + 1  # 末尾留备份 GPT
    disk_guid = uuid.UUID("6D4F5346-0000-4000-8000-000000000001")  # "mOFS"

    entries = bytearray(ENTRY_COUNT * ENTRY_SIZE)
    entries[0:ENTRY_SIZE] = partition_entry(0, TYPE_BASIC_DATA, ntfs_first, ntfs_first + ntfs_sectors - 1, "moonfs ntfs")
    entries[ENTRY_SIZE : 2 * ENTRY_SIZE] = partition_entry(1, TYPE_LINUX_FS, ext4_first, last_usable, "moonfs ext4")
    entries_crc = zlib.crc32(bytes(entries)) & 0xFFFFFFFF

    image = bytearray(total_sectors * SECTOR)

    # 保护性 MBR：一条 0xEE 表项覆盖除本扇区外的整个磁盘
    pmbr = bytearray(SECTOR)
    pmbr[0x1BE] = 0x00
    pmbr[0x1BE + 1 : 0x1BE + 4] = b"\x00\x02\x00"
    pmbr[0x1BE + 4] = 0xEE
    struct.pack_into("<I", pmbr, 0x1BE + 8, 1)
    struct.pack_into("<I", pmbr, 0x1BE + 12, total_sectors - 1)
    pmbr[510:512] = b"\x55\xAA"
    image[0:SECTOR] = pmbr

    primary = gpt_header(1, total_sectors - 1, 34, last_usable, disk_guid, 2, entries_crc)
    image[1 * SECTOR : 1 * SECTOR + len(primary)] = primary
    image[2 * SECTOR : 2 * SECTOR + len(entries)] = entries

    # 备份头指向盘尾自己的分区项数组。位置也在头的 CRC 覆盖范围内。
    backup_entries_lba = total_sectors - 1 - ENTRIES_SECTORS
    backup = gpt_header(total_sectors - 1, 1, 34, last_usable, disk_guid, backup_entries_lba, entries_crc)
    image[(total_sectors - 1) * SECTOR : (total_sectors - 1) * SECTOR + len(backup)] = backup
    image[backup_entries_lba * SECTOR : backup_entries_lba * SECTOR + len(entries)] = entries

    image[ntfs_first * SECTOR : ntfs_first * SECTOR + len(ntfs)] = ntfs
    image[ext4_first * SECTOR : ext4_first * SECTOR + len(ext4)] = ext4

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_bytes(bytes(image))
    print(
        f"{out_path}: {len(image)} B, {total_sectors} sectors\n"
        f"  #0 ntfs  LBA {ntfs_first}..{ntfs_first + ntfs_sectors - 1} ({len(ntfs)} B)\n"
        f"  #1 ext4  LBA {ext4_first}..{last_usable} ({len(ext4)} B)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
