# MoonFS · 用统一卷接口读取 NTFS 和 ext4

- **参赛者**：王文挺｜联系方式见报名问卷（公开仓库不放手机号）
- **项目仓库**　[GitHub](https://github.com/wwt1733/moonfs) · [GitLink 镜像](https://gitlink.org.cn/wwt1733/moonfs)
- **交付版本**　[Mooncakes 0.4.1](https://mooncakes.io/docs/wwt1733/moonfs) · [12 月 30 日仓库修订](https://github.com/wwt1733/moonfs/tree/main) · [双卷在线演示](https://wwt1733.github.io/moonfs/demo/#mixed) · [持续集成](https://github.com/wwt1733/moonfs/actions/workflows/ci.yml)
- **申报方向**　存储基础设施 / 文件系统解析，原创实现，Apache-2.0
- **项目类别**　已有项目。11 月以 MoonFS 通过初审，本次按 12 月赛的实质新增工作申报。

## 一、要解决的问题

一张 GPT 镜像可以同时有 NTFS 和 ext4 分区。两个分区里都可能有 `/big.bin`，选错卷仍会读到一个看似正常的文件。MoonFS 让使用者先看清可读卷和原分区的对应关系，再用同一套接口查看目录、核对元数据和提取内容。解析直接使用镜像字节，无需挂载或管理员权限。

本期新增的核心是 [统一卷接口](../src/vfs/vfs.mbt)。命令行、递归遍历示例和浏览器共用卷探测、路径解析与文件读取。打开[双卷演示](https://wwt1733.github.io/moonfs/demo/#mixed)，页面会自动选中 NTFS 卷的 `/big.bin`。点击“对照 ext4 的 /big.bin”后，路径不变，卷号、属性和预览随之切换。内置样本来自仓库的[混合镜像](../testdata/mixed-gpt.img)，可用以下数据核对。

| 选择 | 格式及位置 | 路径 | 逻辑大小 `size` | 数据占用 `allocated` | 底层标识 |
| --- | --- | --- | ---: | ---: | --- |
| 默认 `#0` | NTFS，LBA 40 | `/big.bin` | 1000 B | 1024 B | `record 7` |
| `--volume 1` | ext4，LBA 85 | `/big.bin` | 300000 B | 258048 B | `inode 13` |

## 二、已有成果与本期贡献

| 阶段 | 可核对的工作 |
| --- | --- |
| 11 月 25 日，0.3.0 版本提交 `6942c7b` | 已有 NTFS 3.1 与 ext4 的只读解析核心、78 项测试。当时 CLI 只打开 NTFS 卷。 |
| 11 月 26 日，`faa9788` | 新增 JS 网页，能浏览 ext4。到 [11 月底](https://github.com/wwt1733/moonfs/tree/c940e13b9380e0776b8ca5f2d0e5ac5fe7d8d684)，网页与 CLI 各自探测卷和解析路径，支持范围不同。 |
| 12 月，`f85b260`、`dfd2160` | 新增 `src/vfs`，接通两个格式的 CLI、网页和示例。加入 `stat`、按卷选择、ext4 权限显示和混合 GPT 样本。 |
| 12 月，`89674cc`、`95ff595`、`82aa5ac` | 增加二进制导出检查、浏览器 wasm-gc 入口与浏览器构建验证。 |
| 12 月 5 日，0.4.0 | 已发布到 [Mooncakes](https://mooncakes.io/docs/wwt1733/moonfs)，发布记录见 `acef2b4`。该基线有 87 项测试。 |
| 12 月 19 日，0.4.1 | 统一跨入口卷号和错误处理，修复 NTFS 有效数据长度、ext4 文件标志和混合镜像生成脚本的 GPT 备份表位置，完善浏览器回退与限长预览，新增 14 项 MoonBit 回归测试。 |
| 12 月 30 日，仓库修订 | 增加导出覆盖保护，修复 Windows 空数据流解析、超大偏移和遍历报错的退出码。新增 7 项 MoonBit 测试，CI 检查 moonc 不低于 1.0.0-rc3。 |
| 12 月 30 日，交互与回归 | 网页内置混合 GPT 镜像，增加文件属性与同路径切卷对照。Wasm-GC 复用解码结果。五个 CLI 查询支持 JSON，逐条报告目录项错误。新增 8 项 MoonBit 测试，累计 116 项。 |

已发布的库可用 `moon add wwt1733/moonfs@0.4.1` 安装，对应 [12 月 19 日的提交](https://github.com/wwt1733/moonfs/commit/ca7f62c70729df4d0ee0fa5fbc4bea3e8f5a80ad)。12 月 30 日的修订尚未发布到 Mooncakes。仓库版新增 `Volume::list_with_status` 和 `ListedEntry`，原有 `list` 与 `Entry` 签名保留。以下核验步骤以 GitHub 仓库源码为准。已有的 MFT、LZNT1、extent 树和 htree 目录读取能力归入前期成果。

## 三、设计与交付

| 模块 | 职责 |
| --- | --- |
| [字节与校验](../src/block/block.mbt) | `block` 在内存字节上提供按偏移量和扇区读取的视图，`binio` 处理定长字段，`checksum` 提供 CRC。 |
| [分区](../src/partition/gpt.mbt) | 读取 MBR 与 GPT 主表，检查 GPT 主头和分区项数组的 CRC，提供原始槽号和起始 LBA。 |
| [NTFS](../src/ntfs/stream.mbt) 与 [ext4](../src/ext4/stream.mbt) | 由各格式的解析器读取记录、目录和数据。解析核心用 MoonBit 编写，无需调用外部文件系统库。 |
| [统一卷接口](../src/vfs/scan.mbt) | `scan` 先试偏移 0 的裸卷，再查分区。结果分别保存可读卷、分区和诊断。`Volume` 提供 `list`、`list_with_status`、`stat`、`read`、`read_prefix`、`streams` 和 `read_stream`。 |

新增格式需实现其结构解析、探测、几何信息和各项卷操作的适配。现有三个入口可复用 VFS 的逻辑，各自负责参数、展示和宿主输入输出。

- [命令行](../cmd/main/main.mbt) 提供七个子命令。`info` 和 `partitions` 查看整张镜像，拒绝 `--volume`。`ls`、`stat`、`cat`、`streams`、`export` 支持按卷选择。`stat` 给出类型、两种大小、底层标识及标志，ext4 另显示 `i_mode`。[JSON 输出](../cmd/main/json.mbt)覆盖 `info`、`partitions`、`ls`、`stat` 和 `streams`。成功时 stdout 仅输出一个 JSON 对象，失败时以非零状态退出并向 stderr 写诊断。
- [递归示例](../examples/walk/main.mbt) 依次列出所有可读卷的目录树、文件大小、标志、命名流和可取得的链接目标，深度上限为 32，链接不跟随。损坏的目录项标为 `?`，其余条目继续遍历。参数不正确、镜像打不开、没有可读卷或遍历失败时，示例返回非零退出码。
- [浏览器](demo/index.html) 通过 [web/core](../web/core/core.mbt) 探测卷、列目录、查看属性和预览文件。网页与 CLI 共享[权限、标志及属性格式](../internal/presentation/entry.mbt)。文件与目录可查看逻辑大小、数据占用、记录号或 inode、标志、适用的权限与可读链接目标。
- [浏览器加载器](demo/moonfs.js) 默认使用 Wasm-GC，初始化失败时回退到 JS。前者首次接收镜像时解码一次，之后通过同一个只读字节数组对应的 Wasm GC 引用访问，关闭时清除引用。JS 后端直接使用字节。页面请求文件开头 8 KiB，接口上限为 64 KiB。预览只读取必要的数据块或压缩单元，整张输入镜像仍需装入内存。

## 四、关键行为与应用

**从混合镜像提取文件。** 可读卷从 `#0` 连续编号，跳过空槽和未识别的分区。命令行与网页都保留原分区号和起始 LBA。省略卷号选择第一个可读卷，非法、溢出、越界的卷号均报错。分区表可读而文件系统打不开时，`info` 可显示分区信息和诊断，文件操作仍会失败。

**核对镜像构建结果。** 例如可以在 CI 中校验文件权限和数据分配。ext4 样本的 `/hello.txt` 显示 `0644 (-rw-r--r--)`，`/sub` 显示 `0755 (drwxr-xr-x)`。`/sparse.bin` 有 100000 B 的逻辑长度，数据占用为 0 B，标为稀疏。`/unwritten.bin` 有 40000 B，已分配 40960 B，读出全零，不标为稀疏。遇到坏的 extent 树，`stat` 报错。

**按原始字节导出。** NTFS 非常驻数据只在有效数据长度内读取，超过该位置、仍在逻辑文件长度内的部分补零。`cat` 只向终端输出无 NUL 的合法 UTF-8，不追加换行。`cat --out` 和 `export` 可保存二进制与命名流。缺参数、把目录当文件导出或写入失败均以非零状态退出。仓库版导出前会检查目标是否已存在，拒绝覆盖已有文件。复现导出时请使用新的目标路径。

**区分目录、路径和格式错误。** 目录不存在或无法解析会返回错误。单项元数据损坏时，目录仍保留可读的兄弟项。`list_with_status` 返回逐项诊断，CLI 文本列表用 `?` 标注，JSON 将无法核实的大小写成 `null` 并填入 `issue`，网页显示“未知”。原有 `list` 仍可能返回目录索引值或 0 占位。ext4 的 `streams` 对已存在的路径返回空列表，路径不存在时报错。NTFS 重解析点可显示类型和目标，ext4 符号链接读出目标字节，均不跟随。

## 五、评审核验步骤

安装 [MoonBit 工具链](https://www.moonbitlang.com/download)、Git 和 Node.js。`moon version --all` 中的 `moonc` 版本应为 1.0.0-rc3 或更高。仓库内已有测试镜像，以下命令不需要挂载镜像或安装 C 编译器。

```sh
git clone https://github.com/wwt1733/moonfs.git
cd moonfs
moon version --all
moon update
moon check --deny-warn
moon build cmd/main examples/walk --target js --release --deny-warn
moon run cmd/main --target js -- info testdata/mixed-gpt.img
moon run cmd/main --target js -- stat testdata/mixed-gpt.img /big.bin
moon run cmd/main --target js -- stat testdata/mixed-gpt.img /big.bin --volume 1 --json
moon run examples/walk --target js -- testdata/synth-ntfs.img
moon test --target js --deny-warn
```

核对两次 `stat` 的结果。默认卷应显示 `record 7` 和 1000 B。第二条命令的 JSON 中，`volume` 为 1，`entry.reference` 为 `inode 13`，`entry.size` 为 300000，`entry.allocated` 为 258048，`entry.mode` 为 `0644`，`entry.flags` 含 `sparse`。

- **构建与测试。** 12 月 19 日发布的 0.4.1 有 101 项 MoonBit 测试。当前仓库有 116 项，包括 [VFS 基础测试](../tests/e2e/vfs_test.mbt)、[卷与错误回归](../tests/e2e/volume_regression_test.mbt) 和[固定种子的性质测试](../tests/e2e/properties_test.mbt)。随机样本检查扇区与字节切片、前缀与完整读取、裸卷与分区卷的一致性。[GPT 回归](../src/partition/gpt_test.mbt)还检查单比特改动、截断与填充区。Linux 工作流逐一构建和测试 `native`、`wasm`、`wasm-gc`、`js`，检查非零测试数和零失败。Linux、macOS、Windows 还对 JS 发布版执行 [README 示例检查](../tools/readme_smoke.py)。脚本与浏览器检查另计。
- **样本与命令行。** ext4 样本由 e2fsprogs 创建，覆盖 400 个子项的 htree 目录。NTFS 使用合成样本和 [Windows 生成的镜像](verification-windows.md)。[命令行回归](../tools/cli_regression.py) 核验五个查询的 JSON、损坏条目、两卷导出的文件内容、带空槽的 MBR、GPT 主备表位置及 CRC、有效长度、覆盖保护、错误退出码和文本字节。[CI](../.github/workflows/ci.yml) 还在四个目标上检查 JSON 与 stderr，比对跨后端输出及真实 `$AttrDef` 的固定摘要。在 Windows 样本中，`/$Extend/$RmMetadata/$Repair` 的默认流是 0 B，命名流 `$Config` 是 8 B。两者均可读取。
- **浏览器。** [Chrome 回归](../tools/browser_smoke.py) 对仓库演示文件和重新构建的演示文件分别验证默认 wasm-gc 和强制 JS 回退，检查[自检页](https://wwt1733.github.io/moonfs/demo/selftest.html)、内置样本冷启动、文件选择、属性、链接、混合卷切换、卷号和预览边界，以及关闭后重开。Wasm-GC 通过连续 36 次查询核对整镜像转换次数。可用 `python tools/browser_smoke.py --benchmark` 对比首次打开、复用引用和反复解码时读取同一前缀的耗时。功能断言失败会中止 CI，跨平台构建产生的字节差异仅提示。更多命令见 [README](../README.md)。

**0.4.1 发布前的反向验证。** 在临时源码副本中分别引入五种旧行为，逐次运行 JS 测试。忽略 NTFS 有效数据长度、用逻辑大小代替分配大小、跳过 ext4 命名流的路径检查、取消卷号溢出检查、隐藏稀疏标志，均触发了相应断言。恢复修订后 101 项测试全部通过。

## 六、支持边界与原创性

本期可识别 NTFS 与 ext4，未接入 FAT。GPT 解析使用主表，不提供备份表恢复。只读解析不写回镜像，不恢复删除文件，不重放日志，也不解密 NTFS EFS 或 ext4 加密内容。ext4 遇到 `RECOVER` 会提示日志待恢复，读到的状态可能与重放后不同。`META_BG`、`INLINE_DATA`、`DIRDATA`、`CASEFOLD` 等不支持的布局或语义会给出诊断。htree 目录按目录记录线性扫描，未实现哈希查找。

本项目依据 Microsoft 文件系统与压缩格式公开规范、Linux 内核 ext4 文档等编写。模块设计参考 Rust 的 [ntfs](https://github.com/ColinFinck/ntfs/blob/master/Cargo.toml) 和 [ext4-view](https://github.com/nicholasbishop/ext4-view-rs/blob/main/Cargo.toml) 的分层思路。解析核心为原创 MoonBit 实现，CLI 的宿主输出和浏览器的 JS 桥接位于核心之外。项目按 [Apache-2.0](../LICENSE) 许可发布，依赖与参考资料见 [README](../README.md#参考与许可)。
