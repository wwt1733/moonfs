# moonfs

**Read-only NTFS 3.1 and ext4 image parsing in MoonBit.**

MoonFS 直接读取磁盘镜像，无需挂载或管理员权限。可以在命令行查分区、列目录、核对文件大小和权限、提取文件，也可以在浏览器中预览内容。解析核心由 MoonBit 编写，不依赖外部文件系统库。

[打开双卷演示](https://wwt1733.github.io/moonfs/demo/#mixed) · [申报书](docs/proposal.md) · [Windows 验证记录](docs/verification-windows.md) · [CI 运行记录](https://github.com/wwt1733/moonfs/actions/workflows/ci.yml) · [Apache-2.0](LICENSE)

**先用同一路径核对两个卷。** 打开演示会选中 NTFS 上的 `/big.bin`，逻辑大小为 1000 B，内容以 `0b 30 55 7a` 开头。点击“对照 ext4 的 /big.bin”，同一路径变为 300000 B 的稀疏文件，开头是 `moonfs-ext4-fixture`。两份文件都来自仓库的 [混合 GPT 镜像](testdata/mixed-gpt.img)。

**版本范围**　[Mooncakes 0.4.1](https://mooncakes.io/docs/wwt1733/moonfs) 对应 [12 月 19 日的发布提交](https://github.com/wwt1733/moonfs/commit/ca7f62c70729df4d0ee0fa5fbc4bea3e8f5a80ad)，已提供 `Image::from_bytes`、`scan` 和 `read_prefix`。本文按 12 月 31 日的仓库源码说明。按需镜像读取、文件区间和分块接口、`list_with_status`、命令行 JSON、导出保护、空数据流与偏移边界修复，以及演示页改进尚未发布到 Mooncakes。复现这些功能请使用下方的源码步骤。

## 11 月与 12 月的变化

| 核对项 | [11 月末源码](https://github.com/wwt1733/moonfs/tree/c940e13b9380e0776b8ca5f2d0e5ac5fe7d8d684) | 12 月仓库源码 |
| --- | --- | --- |
| 解析与选卷 | 已有 NTFS、ext4 解析核心。CLI 只打开 NTFS，网页单独探测卷 | CLI、递归示例和网页共用 [VFS](src/vfs/vfs.mbt)，可读卷按连续序号选择，保留原分区槽号和 LBA |
| 查看属性 | CLI 没有 `stat` | 可核对逻辑大小、数据占用、底层标识、ext4 权限、标志和链接目标。五个查询命令支持 `--json` |
| 内容与提取 | 已有二进制导出。`cat` 有损解码并追加换行 | `cat` 保留文本换行，拒绝二进制。支持指定偏移和长度，Node.js 与原生 CLI 按需读镜像，分块导出到新文件 |
| 在线演示 | JS 解析，内置两个单卷示例 | 默认 Wasm-GC，支持 JS 回退、按镜像复用解码结果、混合 GPT 同路径对照和属性面板 |
| MoonBit 测试 | 78 项 | 127 项，另有 CLI、跨工具比对、内存、示例和浏览器端到端检查 |

## 安装与快速上手

使用 [MoonBit 官方工具链](https://www.moonbitlang.com/download)，要求 **`moonc` 1.0.0-rc3 或更高版本**。运行 `moon version --all`，查看 `moonc` 所在行。构建工具 `moon` 有独立的版本号。下面的 JS 命令还需要 Node.js，已在 Node.js 18 和 24 上验证。

**安装库。** 在已有 MoonBit 项目根目录运行以下命令。代码中按需导入 `wwt1733/moonfs/src/block` 和 `wwt1733/moonfs/src/vfs`。

```sh
moon add wwt1733/moonfs@0.4.1
```

**从源码运行。** 仓库自带测试镜像和示例。首次使用时克隆仓库，已有源码可以从 `moon version --all` 开始。JS 版 CLI 和示例使用 CommonJS，无需安装 C 编译器。

```sh
git clone https://github.com/wwt1733/moonfs.git
cd moonfs
moon version --all
moon update
moon check --deny-warn
moon build cmd/main examples/walk --target js --release --deny-warn
moon run cmd/main --target js -- info testdata/mixed-gpt.img
moon run cmd/main --target js -- stat testdata/mixed-gpt.img /big.bin
moon run cmd/main --target js -- stat testdata/mixed-gpt.img /big.bin --volume 1
moon run cmd/main --target js -- cat testdata/ext4.img /hello.txt
moon run examples/walk --target js -- testdata/synth-ntfs.img
moon test --target js --deny-warn
```

混合镜像有两个同名文件。上面两次 `stat` 应得到以下结果。

| 卷号 | 格式 | 原分区槽号 | 起始 LBA | `size` 逻辑大小 | `allocated` 数据占用 | `reference` |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| `#0`（默认） | NTFS | 0 | 40 | 1000 B | 1024 B | `record 7` |
| `#1` | ext4 | 1 | 85 | 300000 B | 258048 B | `inode 13` |

ext4 的 `/big.bin` 在第 30 到 40 个逻辑块之间有洞（从 0 编号，含两端）。实际分配了 63 个 4096 B 的数据块，`flags` 显示 `sparse`。

## 命令行

下面用 `moonfs` 简写 `moon run cmd/main --target js --`。`moon add` 安装库，运行仓库中的命令行程序请用 `moon run`。

| 命令 | 用途 |
| --- | --- |
| `moonfs info <image>` | 显示镜像大小、分区数、可读卷、几何信息及诊断 |
| `moonfs partitions <image>` | 列出 MBR 或 GPT 分区表的原始槽号、位置和大小 |
| `moonfs ls <image> [path]` | 列一层目录，默认 `/` |
| `moonfs stat <image> <path>` | 查看类型、逻辑大小、数据占用、底层标识、标志及可取得的链接目标，ext4 另显示权限 |
| `moonfs cat <image> <path>[:stream] [--offset n] [--length n] [--out <file>]` | 输出文本，或将原始字节写到文件 |
| `moonfs streams <image> [path]` | 列出命名数据流，默认 `/` |
| `moonfs export <image> <path>[:stream] <file> [--offset n] [--length n]` | 将默认流或 NTFS 命名流的全部或指定区间导出到本地 |

### 供脚本使用的 JSON

在 `info`、`partitions`、`ls`、`stat`、`streams` 上加 `--json`，成功时 stdout 仅有一行 JSON。失败时退出码非零，诊断写入 stderr。脚本应先检查退出码，再解析 stdout。`cat` 和 `export` 不接受 `--json`。用 `--` 保护后面以双横线开头的文件名。

```sh
moon run cmd/main --target js -- stat testdata/mixed-gpt.img /big.bin --volume 1 --json
```

该命令输出以下对象，为便于阅读在此换行。

```json
{
  "volume": 1,
  "path": "/big.bin",
  "entry": {
    "name": "big.bin", "type": "file",
    "size": 300000, "allocated": 258048,
    "mode": "0644", "permissions": "-rw-r--r--",
    "reference": "inode 13", "flags": ["sparse"],
    "link_target": null, "issue": null
  }
}
```

| 命令 | 主要字段 |
| --- | --- |
| `info` | `image`、`size`、`sector_size`、`sector_count`、`partitions`、`volumes` 与扫描诊断 `warnings`。裸卷的 `partition` 为 `null` |
| `partitions` | `partitions` 数组，保留原索引、分区方案、起始扇区、扇区数及方案特有字段 |
| `ls`、`stat`、`streams` | 均含 `volume` 和 `path`，分别返回 `entries` 数组、`entry` 对象和 `streams` 数组 |

大小是以字节为单位的整数。读取超过 2⁵³−1 的数值时，调用方应使用保留大整数精度的 JSON 解析器。NTFS 的 `mode` 和 `permissions` 为 `null`。未取得链接目标时 `link_target` 为 `null`。

### 选卷与错误

- `info` 和 `partitions` 查看整张镜像，不接受 `--volume`。另外五个命令都支持 `--volume <n>`，省略时选 `#0`。无效数字、负数、溢出、卷号越界、参数缺失或重复选项会以非零状态退出。
- `info` 的 `#n` 是从 0 开始的可读卷序号。空槽、未知格式和无法打开的分区不占用卷号。`partition` 是从 0 开始的原表项槽号，`start_lba` 是起始扇区。裸卷从 LBA 0 开始，没有分区号。CLI 和网页使用同一套编号。
- 扫描先检查偏移 0 处的裸卷，再尝试分区表。找到有效分区表但打不开卷时，`info` 仍可显示分区数、0 个可读卷和相关诊断。文件操作需要能打开的卷。遇到已识别的 ext4 不支持特性会保留名称或位值。
- 按目录项名称精确匹配路径。`ls` 跳过 `.` 和 `..`。单个条目的元数据损坏时，其他条目仍可列出。文本列表用 `?` 标注该项并向 stderr 写警告。`ls --json` 保留名称和底层标识，在 `issue` 中说明原因，无法核实的大小、类型、权限和标志为 `null`。针对损坏条目的 `stat` 会报错。

### 文本、二进制和命名流

`cat` 先验证所选区间，全部为不含 NUL 的合法 UTF-8 才会输出，保留原有换行。截在多字节字符中间也会被拒绝。空区间输出 0 字节。使用 `--out` 或 `export` 可保存任意原始字节。目录不能作为普通文件导出，目标写入失败也会返回非零。

**导出请使用新文件名。** 原生和 Node.js CLI 以独占创建方式打开目标，拒绝覆盖已有文件（包括输入镜像和指向其他路径的链接），读写失败会尝试删除本次创建的残缺文件。标准 `moonrun` 仅在写入前检查路径是否存在，需避免其他进程并发创建目标。12 月 19 日的 0.4.1 源码没有这项保护，切勿把输入镜像用作输出。

```sh
moon run cmd/main --target js -- streams testdata/synth-ntfs.img /hello.txt
moon run cmd/main --target js -- cat testdata/synth-ntfs.img /hello.txt:meta
moon run cmd/main --target js -- cat testdata/win-ntfs.img '/$AttrDef' --out attrdef.bin
moon run cmd/main --target js -- export testdata/mixed-gpt.img /big.bin ext4-big.bin --volume 1
```

NTFS 样本的 `/hello.txt` 默认流为 14 B，`:meta` 流为 9 B。ext4 文件名里的冒号按原名处理。对已有的 ext4 路径，`streams` 显示 `no named data streams`，VFS 返回空数组。路径不存在会报错，显式调用 `read_stream` 读取 ext4 命名流会返回 `Unsupported`。

### 按字节提取区间

`--offset` 是从文件或命名流起点计算的字节偏移，缺省为 0。`--length` 是最多读取的字节数，缺省读到末尾。两者均接受 0 到 9223372036854775807 的十进制整数。超出末尾会截短，起点已到达或超过末尾则输出空内容。

```sh
moon run cmd/main --target js -- cat testdata/ext4.img /hello.txt --offset 7 --length 6
moon run cmd/main --target js -- export testdata/win-ntfs.img /big.txt window.bin --offset 65529 --length 65553
```

第一条命令输出 `moonfs`，没有末尾换行。第二条从 Windows 压缩文件的第一个 64 KiB 单元末尾开始，跨过第二个单元，生成 65553 B 的 `window.bin`。重复运行时请更换文件名。

## 在 MoonBit 中使用

下面的示例从首卷读取 `/big.bin` 的前 64 B。`read_prefix` 同时返回预览字节和原文件的逻辑长度。在当前源码根目录下新建一个示例包，如 `readme/`，将下列内容保存为该包的 `moon.pkg`。

```text
import {
  "wwt1733/moonfs/src/block",
  "wwt1733/moonfs/src/vfs",
  "moonbitlang/x/fs",
}

pkgtype(kind: "executable")

options(
  link: { "js": { "format": "cjs" } },
)
```

将以下代码保存为同一目录的 `main.mbt`。在项目根目录运行 `moon run readme --target js`，应输出 `ntfs 64/1000`。

```moonbit
///|
fn show_header(img : @block.Image) -> Unit raise @vfs.VfsError {
  let scan = @vfs.scan(img)
  for issue in scan.issues {
    eprintln(@vfs.describe_error(issue))
  }
  let vol = scan.volume(0)
  let (head, total) = vol.read_prefix("/big.bin", 64L)
  println(vol.kind() + " " + head.length().to_string() + "/" + total.to_string())
}

///|
fn main raise {
  let bytes = @fs.read_file_to_bytes("testdata/mixed-gpt.img")
  show_header(@block.Image::from_bytes(bytes))
}
```

在独立项目里复现时，先安装上文的库，再执行 `moon add moonbitlang/x@0.5.7` 以使用 `@fs`。将仓库的 [mixed-gpt.img](testdata/mixed-gpt.img) 放在该项目的 `testdata/` 下，沿用同一份 `readme/` 示例和运行命令。

`@vfs.open(img)` 打开第一个可读卷，`@vfs.detect(img)` 只返回卷数组。需要检查原分区或部分失败时用 `@vfs.scan(img)`。完整内容可调用 `vol.read(path)`，命名流可调用 `vol.read_stream(path, name)`。`VfsError` 区分 `NotFound`、`Unsupported` 和 `Corrupt`，仓库版另有用于写入回调的 `WriteFailed`。

仓库版的 `vol.list_with_status(path)` 返回 `ListedEntry` 数组，逐项提供 `entry` 和可选错误 `issue`。已有的 `vol.list(path)` 仍返回 `Entry` 数组，NTFS 记录损坏时可回退到目录索引值，ext4 无法读取 inode 时大小可能以 0 占位。需要区分空文件与损坏条目时，检查 `issue` 或使用 `stat`。

[可运行示例](examples/walk/main.mbt) 依次遍历每个可读卷，打印路径、文件大小、标志、命名流和能取得的链接目标。深度上限为 32，链接不跟随。单个条目损坏时标为 `?`，继续访问可读的兄弟项。示例只接受一个镜像路径。参数错误、镜像读取失败、无可读卷或卷遍历失败时，进程以非零状态退出。

```sh
moon run examples/walk --target js -- testdata/synth-ntfs.img
moon run examples/walk --target js -- testdata/mixed-gpt.img
```

第一条命令的输出如下。

```text
#0 /  (22 KiB, ntfs)
/big.bin  1000 B
/compressed.txt  1024 B compressed
/deep.bin  2000 B
/hello.txt  14 B
    :meta  9 B
/sparse.bin  512 B sparse
/split.bin  2000 B
```

## 按需读取与分块接口（仓库源码）

宿主可以给 `Image::from_reader` 传入一个固定长度和同步读取函数。偏移使用 `Int64`，单次字节数使用 `Int32`。下面的函数可放进上方的示例包，调用者提供读取和写入回调。它从第一个可读卷导出 `/big.bin` 的第 512 至 639 字节（从 0 编号）。

```moonbit
///|
fn extract_window(
  size : Int64,
  read_at : (Int64, Int32) -> Result[Bytes, String],
  write : (Bytes) -> Result[Unit, String],
) -> Int64 raise {
  let image = @block.Image::from_reader(size, read_at)
  let file = @vfs.open(image).open_file("/big.bin")
  file.copy_to(write, offset=512L, limit=128L, chunk_size=64)
}
```

- **镜像读取**　回调必须返回精确的请求长度，失败返回 `Err(message)`。短读、超长和宿主错误产生 `BlockError::ReadFailed`。镜像越界请求直接报错，零长度请求不调用回调。使用卷及文件时保持底层数据源打开且内容不变。可参考 [CLI 的读取器](internal/hostio/disk.mbt)。
- **文件读取**　一次查询可用 `vol.read_at(path, offset, limit)`。多次读取可用 `vol.open_file(path)`，或 `vol.open_spec("/hello.txt:meta")` 打开命名流，随后访问 `file.size`、`file.read_at(offset, limit)`。首次打开解析路径及布局，后续只读涉及的 extent、簇或压缩单元。文件区间遇到 EOF 会截断，拒绝负数。
- **分块导出**　`file.copy_to(write)` 默认每次交付至多 65536 B，返回实际字节数。可选 `chunk_size` 必须为正。空区间不调用写入回调。写入回调返回 `Err(message)` 后立即停止，已写数据由调用者处理。
- **迁移说明**　`Image::from_bytes` 和内存镜像的 `data()` 行为保持不变。`Image` 新增私有读取器字段，直接用结构体字面量构造的代码需改用构造函数。外部读取器的 `is_memory()` 为 `false`，`data()` 返回空字节，不会隐式读取整张镜像。穷举错误类型的代码还需处理 `InvalidSize`、`ReadFailed` 和 `WriteFailed`。

## 项目结构

| 位置 | 职责 |
| --- | --- |
| [src/block](src/block/block.mbt)、[src/binio](src/binio/binio.mbt)、[src/checksum](src/checksum/checksum.mbt) | 内存镜像与外部读取器、按扇区或偏移量读取、定长整数、CRC32 与 CRC32C |
| [src/partition](src/partition/gpt.mbt) | MBR 与 GPT 主表，检查 GPT 主头与表项数组的 CRC |
| [src/ntfs](src/ntfs/stream.mbt) | 引导扇区、MFT、USA 修复、属性及其扩展记录、目录索引、数据流与 LZNT1 |
| [src/ext4](src/ext4/stream.mbt) | 超级块、块组描述符、inode、extent 树、目录、符号链接与文件数据 |
| [src/vfs](src/vfs/vfs.mbt) | [卷扫描](src/vfs/scan.mbt)、[路径](src/vfs/path.mbt)、[目录项](src/vfs/entry.mbt)、[文件区间与导出](src/vfs/file.mbt)、[NTFS](src/vfs/ntfs.mbt) 和 [ext4](src/vfs/ext4.mbt) 适配 |
| [internal/hostio](internal/hostio) | CLI、遍历示例的文件句柄、磁盘读写和终端文本输出 |
| [internal/presentation](internal/presentation/entry.mbt)、[internal/diagnostics](internal/diagnostics/stderr.mbt) | CLI 与网页共用的元数据格式，以及 CLI 和遍历示例的标准错误输出 |
| [cmd/main](cmd/main/main.mbt)、[examples/walk](examples/walk/main.mbt)、[web/core](web/core/core.mbt) | 共用 VFS 的命令行、递归示例与浏览器接口 |

增加文件系统需要实现相应的结构解析、卷探测和各项 VFS 操作。`src/` 解析核心不使用 FFI。宿主文件接口位于核心之外，Node.js 使用 `node:fs`，原生目标通过[小型 C 适配器](internal/hostio/file.c)访问文件描述符，标准 `moonrun` 使用 `moonbitlang/x/fs`。rc3 的 Wasm-GC 命令行通过 `moonrun` 的 WASI `fd_write` 写 stderr，网页无需该接口。

## 支持范围

| 能力 | NTFS 3.1 | ext4 |
| --- | --- | --- |
| 卷与目录 | 从 `$VOLUME_INFORMATION` 读取版本，解析 `$I30` 目录索引 | 按超级块特性位判断，按 `rec_len` 线性读取普通和 htree 目录 |
| 文件数据 | 常驻与非常驻数据、runlist、跨记录 `$ATTRIBUTE_LIST`、稀疏段、LZNT1 压缩 | extent 树、洞和已分配未初始化段，支持读出内嵌于 `i_block` 的快符号链接 |
| 占用与标志 | 非常驻默认流按实际分配的非稀疏簇计算，常驻流按值的长度计。压缩、加密、稀疏标志来自属性 | 按 extent 覆盖的数据块计算，包含未初始化的预分配块。普通文件逻辑范围有洞时标记 `sparse`，按 inode 标识加密 |
| 权限与标识 | `record N`，不提供 POSIX 模式行 | `inode N` 和 `i_mode`，如 `0644 (-rw-r--r--)` |
| 链接 | 显示可解析的重解析点信息，读取无默认流的链接会报告目标 | 读取符号链接得到目标本身 |
| 加密内容 | 拒绝读取 EFS 加密流 | 拒绝读取 fscrypt 加密 inode 的内容 |

`allocated` 只统计这里描述的文件数据，不代表完整文件系统元数据开销。例如 Windows 样本的 `/big.txt` 逻辑大小为 204847 B，压缩后占 28672 B。NTFS 非常驻流以首段的文件长度与有效数据长度为准，超出有效长度至文件末尾的字节补零。普通流、命名流和压缩流共用这一规则。参见 Microsoft 的 [有效数据长度说明](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/fsutil-file#remarks) 和 [属性记录头](https://learn.microsoft.com/en-us/windows/win32/devnotes/attribute-record-header)。

**当前限制**

- 只读镜像，不挂载、不写回、不恢复删除文件、不重放日志、不跟随链接。没有 FAT 适配器。GPT 解析器读取主表，未提供备份表恢复功能。
- ext4 拒绝未经支持的 `incompat` 位，包括 `META_BG`、`INLINE_DATA`、`DIRDATA` 和 `CASEFOLD`。未实现旧式间接块映射和 htree 哈希查找。`RECOVER` 会使 `needs_recovery` 为真，`info` 和页面提示待恢复，看到的数据可能与日志重放后的状态不同。特性位定义见 [Linux ext4 超级块文档](https://docs.kernel.org/filesystems/ext4/super.html)。
- CLI、遍历示例与网页默认使用 512 B 扇区。Node.js 与原生 CLI 从普通文件按需读取镜像，`export` 和 `cat --out` 分块写入。纯文本 `cat` 先将所选区间读入内存再验证。目录、文件布局和压缩单元仍需占用内存，单次返回 `Bytes` 的读取长度最多为 2147483647 B，实际还受运行时内存限制。
- 库的读取回调、区间和分块接口在四个目标上均可用。rc3 标准 `moonrun` 的 Wasm、Wasm-GC CLI 仍整镜像读入，导出时需容纳所选内容。浏览器也需装入整张镜像，预览只解析所选文件前缀需要的数据块或压缩单元。处理大镜像建议显式选择 `--target js` 或 `--target native`。

## 浏览器演示

[混合 GPT](https://wwt1733.github.io/moonfs/demo/#mixed) 会自动选中 `/big.bin`，切卷后仍选中这个路径。也可以打开 [NTFS](https://wwt1733.github.io/moonfs/demo/#ntfs)、[ext4](https://wwt1733.github.io/moonfs/demo/#ext4) 或拖入本地镜像。属性面板与内容预览分开，切换文件时仍可看到卷号、原分区槽号和起始 LBA。文件在浏览器内解析，不上传。可用[自检页](https://wwt1733.github.io/moonfs/demo/selftest.html)查看后端和读卷结果。

在项目根目录执行下列命令后，打开 [本地双卷示例](http://127.0.0.1:8765/#mixed)。

```sh
bash tools/build_demo.sh
python -m http.server 8765 --bind 127.0.0.1 --directory docs/demo
```

[构建脚本](tools/build_demo.sh) 生成 `docs/demo/api.wasm`、`api.js` 和 `samples.js`。[资源脚本](tools/demo_assets.py) 根据模块版本和资源内容更新主页与自检页的缓存标识。内置的 NTFS 样本约 22 KiB，ext4 和混合 GPT 样本约为 16 MiB，均经 gzip 压缩后嵌入。只需查看现有演示文件时可以省略构建步骤。

[加载器](docs/demo/moonfs.js) 先初始化 [wasm-gc 入口](web/wasm)，失败时加载 [JS 入口](web/api/api.mbt)。页面等待 `moonfsReady` 后再打开示例，页脚显示实际后端。四个查询接口都调用 `web/core` 并返回 JSON 字符串。

Wasm-GC 在首次读取时解码一次整张镜像，加载器以 `Uint8Array` 对象为键，通过 `WeakMap` 保存 Wasm GC 引用。后续操作复用解码后的字节。JS 后端直接使用传入的数组。在一次打开期间请保持数组内容不变，关闭或原地改写前调用 `moonfsClose(bytes)`。关闭会解除引用，实际回收时间由运行时决定。

| 接口 | 返回信息 |
| --- | --- |
| `moonfsDescribe(bytes)` | 可读卷、原分区号、起始 LBA、根目录及诊断。裸卷分区号为 `null` |
| `moonfsList(bytes, volume, path)` | 目录项。单项损坏时 `issue` 非空，页面显示“未知”。目录读取失败时 `ok=false`，空目录成功返回空数组 |
| `moonfsStat(bytes, volume, path)` | `entry` 与 CLI 的 `stat --json` 使用相同的属性字段，不跟随链接 |
| `moonfsRead(bytes, volume, path, max)` | 逻辑长度、实际显示字节数、文本或十六进制。页面请求 8192 B，整数 `max` 省略或非正时取 4096 B，最多 65536 B |
| `moonfsClose(bytes)` | 清除该数组的 Wasm 引用，可重复调用，无返回值。JS 后端无需缓存 |

通过 `moonfs.js` 调用时，`volume` 取自 `moonfsDescribe` 返回的卷序号 `i`。两个后端都会先检查非负整数和 32 位有符号数上限，再由 VFS 按镜像中的实际卷数校验。错误返回 `ok=false`，不会改选默认卷。

## 测试与复现

### 编译和回归

```sh
moon check --target all --deny-warn
moon build cmd/main examples/walk --target js --release --deny-warn
moon build cmd/main examples/walk --target native --release --deny-warn
moon test --target native --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon fmt --check
```

`moon.mod` 的默认目标为 `wasm`。原生构建需要 C 工具链。Windows 上的 rc3 原生运行时要求 MSVC，只有 MinGW 时可在装有 GCC 和 Linux 版 MoonBit 的 WSL 里运行 native 命令，或先按快速上手验证 JS 目标。

仓库有 **127 项 MoonBit 测试**。11 月末有 78 项，0.4.1 发布时有 101 项。此后 26 项新增测试覆盖字节与扇区边界、GPT、跨卷读取、NTFS 空流与重解析点、JSON 选项及大整数等。[区间与分块回归](tests/e2e/range_test.mbt)还检查随机切片、ADS、压缩单元边界、读写失败和提前终止。可从 [VFS 基础](tests/e2e/vfs_test.mbt)、[卷与错误回归](tests/e2e/volume_regression_test.mbt)、[Windows 样本](tests/e2e/windows_test.mbt) 开始核对。固定 PCG 种子的[性质测试](tests/e2e/properties_test.mbt)比较随机扇区与原始切片、限长与完整读取、裸卷与 GPT 内同一卷，[GPT 检查](src/partition/gpt_test.mbt)覆盖随机单比特改动、截断和头部填充。

以下独立检查另用 Python 3.10 或更新版本、Node.js、Bash 和 Chrome 或 Chromium。`CHROME_BIN` 可指定浏览器可执行文件。先完成上面的检查和 JS 发布构建。

```sh
python tools/check_moonc.py
python tools/readme_smoke.py
python tools/cli_regression.py --target js
python tools/cli_regression.py --target native
python tools/streaming_regression.py --target js
python tools/streaming_regression.py --target native
python tools/browser_smoke.py
bash tools/build_demo.sh
node tools/demo_smoke.js
python tools/browser_smoke.py
```

- [快速上手检查](tools/readme_smoke.py) 运行 JS 发布构建产物，核对双卷元数据、JSON 示例、失败时的 stderr、文本字节和遍历输出。它将本页的 MoonBit 示例复制到临时包中，编译运行并验证 `ntfs 64/1000` 以及两块各 64 B 的区间导出。
- [CLI 回归](tools/cli_regression.py) 在临时文件上检查五个 JSON 命令、错误退出、损坏条目、拒绝覆盖、文本与二进制、命名流、有效数据长度、分区空槽、逐卷导出，以及重建后的 GPT 主备头和表项 CRC。也可以传入 `--target wasm` 或 `--target wasm-gc`。
- [Node 检查](tools/demo_smoke.js) 调用重建的 JS 接口，覆盖路径与根目录错误、单项损坏时的列表行为、卷号、符号链接、预览上限和超过 4 GiB 的逻辑稀疏文件。[Chrome 检查](tools/browser_smoke.py) 用本机 HTTP 服务分别验证默认 wasm-gc 和强制 JS 回退，包括分享链接冷启动、文件选择、目录与属性、损坏条目、双卷切换、关闭重开、卷号溢出和预览长度。连续执行 36 次查询时，Wasm-GC 加载器只转换一次镜像。
- 可选命令 `python tools/browser_smoke.py --benchmark` 从 16 MiB 的 `ext4.img` 读取 `/hello.txt` 的前 8 B。分别报告首次调用、复用镜像 31 次的中位耗时，以及每次从已编码字符串重新解码 5 次的中位耗时。各次都校验内容，CI 不设置耗时阈值。
- [流式读写回归](tools/streaming_regression.py) 验证跨 4 GiB 的稀疏文件区间、Windows 文件摘要和跨压缩单元导出。Linux 另查 4 GiB 以外的实际分区与写入配额耗尽后的清理。JS 版在独立 Node.js 进程轮换查询同一个 ext4 卷，容器尾部补零，每种尺寸预热一次、测五次。2026 年 12 月 31 日在 Windows、Node.js 24.15.0 上，16、64、128 MiB 输入的进程峰值 RSS 中位数分别为 39.28、41.96、39.14 MiB。此值含运行时，CI 只要求三组中位数的极差小于 32 MiB。
- [独立工具比对](tools/compare_filesystems.py) 在装有 `e2fsprogs` 和 `ntfs-3g` 的 Linux 上运行 `python3 -B tools/compare_filesystems.py --target native`。脚本用 `debugfs` 核对 3 个 ext4 目录（含 400 个子项的 `/many`）及 5 个文件，用 `ntfsls` 与 `ntfscat` 核对 Windows 卷根目录的普通条目及 4 个文件，直接比较导出字节。两组工具只用于测试。
- [CI](.github/workflows/ci.yml) 在 Linux、macOS、Windows 检查 `moonc` 最低版本和四目标源码，构建并测试 `js`、`native`、`wasm`、`wasm-gc` 发布版，复现本页示例并检查 Node.js 和原生 CLI。Linux 还运行四目标调试版测试、格式、独立工具、CLI 和浏览器回归，核验 JSON、stderr、区间、导出字节与 `$AttrDef` 的固定 SHA-256。演示文件在重建前后都经过 Chrome 检查。功能失败会中止任务，跨平台构建的文件差异只产生警告。

### 镜像与预期结果

| 样本 | 来源与检查点 |
| --- | --- |
| `synth-ntfs.img` | [合成脚本](tools/make_test_image.py)。六个文件覆盖常驻、非常驻、LZNT1、稀疏和跨记录数据。`split.bin` 与 `deep.bin` 的属性列表分别为常驻和非常驻，均核对完整 2000 B |
| `synth-mft-split.img` | [分段 MFT 脚本](tools/make_split_mft_image.py)。根目录在第二段，另有重解析点和带 EFS 标志的样本 |
| `win-ntfs.img` | [Windows 制作记录](docs/verification-windows.md)。24 MiB，MBR 分区从 LBA 128 开始。[端到端测试](tests/e2e/windows_test.mbt) 逐字节验证 Windows 写入和压缩的文件 |
| `mbr-ntfs.img` | 仅 2048 B，含分区表和 NTFS 引导扇区，缺少完整 MFT。`info` 显示 1 个分区、0 个可读卷 |
| `ext4.img` | 16 MiB，由 [e2fsprogs 脚本](tools/make_ext4_image.sh) 建卷、写文件及重排目录，覆盖下表场景 |
| `mixed-gpt.img` | 16837632 B，约 16.06 MiB。由 [混合镜像脚本](tools/make_mixed_image.py) 拼接 `synth-ntfs.img` 与 `ext4.img`，主、备表项数组分别从 LBA 2 和 32853 开始 |

| ext4 路径 | 预期结果 |
| --- | --- |
| `/hello.txt` | `hello, moonfs\n`，14 B，模式 `0644 (-rw-r--r--)` |
| `/big.bin` | 300000 B，洞内为零，洞外逐字节匹配生成图案 |
| `/sparse.bin` | 100000 B，数据占用 0 B，标记稀疏，内容全零 |
| `/unwritten.bin` | 40000 B，占用 40960 B，预分配且未初始化，内容全零，无稀疏标记 |
| `/sub/nested.txt` | 文件长 100 B，父目录模式 `0755 (drwxr-xr-x)` |
| `/link.txt` | 快符号链接，目标为 `target-of-link`，14 B，无末尾换行 |
| `/many` | htree 目录，VFS 与 CLI 列出 400 个子项，不计 `.` 和 `..` |

如需重新制作样本，在 Linux 或 WSL 中用 `bash tools/make_ext4_image.sh` 生成 ext4 卷，再用 `python3 tools/make_mixed_image.py` 更新混合镜像。这些命令会重写相应的样本文件，建议在单独的源码副本中运行。ext4 的 UUID 和时间等字段可随生成环境变化。仅运行测试无需重建样本。

## 参考与许可

MoonFS 按 [Apache License 2.0](LICENSE) 发布。解析核心用 MoonBit 编写，结构解析参考 [linux-ntfs 文档](https://flatcap.github.io/linux-ntfs/ntfs/)、[Microsoft NTFS 属性记录头](https://learn.microsoft.com/en-us/windows/win32/devnotes/attribute-record-header)、Microsoft `[MS-FSCC]`、`[MS-DOS]`、`[MS-XCA]` 与 [Linux 内核 ext4 文档](https://docs.kernel.org/filesystems/ext4/)。

模块划分参考 Rust 的 [ntfs](https://github.com/ColinFinck/ntfs/blob/master/Cargo.toml) 和 [ext4-view](https://github.com/nicholasbishop/ext4-view-rs/blob/main/Cargo.toml)，两个上游均提供 MIT 或 Apache-2.0 许可。项目未引入其 Rust 源码。Wasm 命令行与示例、端到端测试通过 [moonbitlang/x](https://mooncakes.io/docs/moonbitlang/x) 0.5.7 读取宿主文件，该模块采用 Apache-2.0 许可。测试镜像的生成方法见上表。
