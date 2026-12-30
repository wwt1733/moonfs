// 命令行负责参数、宿主文件读写和显示。可读卷编号由 VFS 提供。

///|
fn usage() -> Unit {
  println("moonfs — read-only filesystem image inspector")
  println("")
  println("usage:")
  println(
    "  moonfs info <image>                 volume geometry and partition count",
  )
  println("  moonfs partitions <image>           partition table entries")
  println("  moonfs ls <image> [path]            list a directory (default /)")
  println("  moonfs stat <image> <path>          one entry: sizes, type, flags")
  println(
    "  moonfs cat <image> <path>[:stream]   print the default or a named stream",
  )
  println(
    "  moonfs streams <image> [path]       list named streams (default /)",
  )
  println("  moonfs export <image> <path>[:stream] <out>  extract to disk")
  println("")
  println(
    "  --volume <n>  ls/stat/cat/streams/export use volume #n from info (default 0)",
  )
  println(
    "  --out <file>  (cat) write the bytes unchanged instead of printing them",
  )
  println("  export and cat --out require a new output file")
}

///|
fn format_size(bytes : Int64) -> String {
  if bytes >= 1073741824L {
    (bytes.to_double() / 1073741824.0).to_string() + " GiB"
  } else if bytes >= 1048576L {
    (bytes.to_double() / 1048576.0).to_string() + " MiB"
  } else if bytes >= 1024L {
    (bytes.to_double() / 1024.0).to_string() + " KiB"
  } else {
    bytes.to_string() + " B"
  }
}

///|
fn scheme_name(part : @partition.Partition) -> String {
  match part.scheme {
    Mbr => "mbr"
    Gpt => "gpt"
  }
}

///|
fn describe_partition(part : @partition.Partition) -> String {
  let mut line = "  partition #" +
    part.index.to_string() +
    "  " +
    scheme_name(part)
  if part.scheme is Gpt {
    line = line + "  " + part.type_guid
    if part.name != "" {
      line = line + "  \"" + part.name + "\""
    }
  } else {
    line = line +
      "  type=0x" +
      part.mbr_type.to_int().to_byte().to_hex() +
      (if part.bootable { "  [active]" } else { "" })
  }
  line +
  "  start=" +
  part.start_lba.to_string() +
  "  sectors=" +
  part.sector_count.to_string() +
  "  size=" +
  format_size(part.sector_count * 512L)
}

///|
fn read_image(path : String) -> @block.Image {
  let bytes = @fs.read_file_to_bytes(path) catch {
    _ => exit_error("cannot read " + path)
  }
  @block.Image::from_bytes(bytes) catch {
    err => exit_error(@block.reason_of(err))
  }
}

///|
fn[T] exit_error(message : String) -> T {
  println("error: " + message)
  @env.exit(1)
}

///|
fn pad_right(text : String, width : Int32) -> String {
  let mut out = text
  while out.length() < width {
    out = out + " "
  }
  out
}

///|
/// 低 12 位按八进制打印，固定四位：`0644` / `4755`。
fn octal4(value : Int32) -> String {
  let v = value & 0xFFF
  let mut out = ""
  for shift in [9, 6, 3, 0] {
    out = out + ((v >> shift) & 7).to_string()
  }
  out
}

///|
/// `ls -l` 那种十字符号串。`setuid` / `setgid` / `sticky` 覆盖了执行位，
/// 单独标出来——`4755` 打印成 `-rwsr-xr-x` 才和 `chmod` 对得上。
fn mode_text(mode : Int32) -> String {
  let kind = match mode & 0xF000 {
    0x4000 => "d"
    0xA000 => "l"
    0x8000 => "-"
    0x1000 => "p"
    0x2000 => "c"
    0x6000 => "b"
    0xC000 => "s"
    _ => "?"
  }
  let mut out = kind
  out = out + bit_text(mode, 0x100, "r")
  out = out + bit_text(mode, 0x80, "w")
  out = out + special_text(mode, 0x40, 0x800, "s", "S", "x")
  out = out + bit_text(mode, 0x20, "r")
  out = out + bit_text(mode, 0x10, "w")
  out = out + special_text(mode, 0x8, 0x400, "s", "S", "x")
  out = out + bit_text(mode, 0x4, "r")
  out = out + bit_text(mode, 0x2, "w")
  out = out + special_text(mode, 0x1, 0x200, "t", "T", "x")
  out
}

///|
fn bit_text(mode : Int32, bit : Int32, ch : String) -> String {
  if (mode & bit) != 0 {
    ch
  } else {
    "-"
  }
}

///|
/// 执行位被 `setuid` / `setgid` / `sticky` 占用时的写法：有执行位是小写
/// 字母，没有执行位是大写字母。
fn special_text(
  mode : Int32,
  exec_bit : Int32,
  special_bit : Int32,
  lower : String,
  upper : String,
  exec_letter : String,
) -> String {
  let has_special = (mode & special_bit) != 0
  let has_exec = (mode & exec_bit) != 0
  if has_special {
    if has_exec {
      lower
    } else {
      upper
    }
  } else if has_exec {
    exec_letter
  } else {
    "-"
  }
}

///|
fn cmd_info(path : String, img : @block.Image, scan : @vfs.Scan) -> Unit {
  println("image:      " + path)
  println("size:       " + format_size(img.size()))
  println(
    "sectors:    " +
    img.sector_count().to_string() +
    " x " +
    img.sector_size().to_string() +
    " B",
  )
  println("partitions: " + scan.partitions.length().to_string())
  if scan.volumes.is_empty() {
    println("volumes:    0 (no NTFS or ext4 volume found)")
    // 分区表本身仍能提供镜像信息。没有表的裸卷则报告具体的打开错误。
    if scan.partitions.is_empty() && scan.issues.get(0) is Some(err) {
      exit_error(@vfs.describe_error(err))
    }
  }
  for i, vol in scan.volumes {
    let mut line = "  #" + i.to_string() + " " + vol.describe()
    if scan.partition_index(vol) is Some(index) {
      line = line +
        "  partition=" +
        index.to_string() +
        "  start_lba=" +
        vol.start_lba.to_string()
    }
    let note = vol.notes()
    if note != "" {
      line = line + "  [" + note + "]"
    }
    println(line)
  }
  for issue in scan.issues {
    println("warning: " + @vfs.describe_error(issue))
  }
}

///|
fn entry_type(entry : @vfs.Entry) -> String {
  if entry.directory {
    "directory"
  } else if entry.symlink {
    "symlink"
  } else {
    "file"
  }
}

///|
/// `stat` 的 flags 行。不用 `Entry::marks`：那里带前导空格，是给 `ls`
/// 拼接用的，这里要的是能单独读的一行。
fn flags_text(entry : @vfs.Entry) -> String {
  let parts : Array[String] = []
  if entry.directory {
    parts.push("dir")
  }
  if entry.compressed {
    parts.push("compressed")
  }
  if entry.sparse {
    parts.push("sparse")
  }
  if entry.encrypted {
    parts.push("encrypted")
  }
  if entry.reparse != "" {
    parts.push("reparse:" + entry.reparse)
  } else if entry.symlink {
    parts.push("link")
  }
  if parts.is_empty() {
    return "none"
  }
  let mut out = ""
  for part in parts {
    if out != "" {
      out = out + " "
    }
    out = out + part
  }
  out
}

///|
fn cmd_stat(path : String, entry : @vfs.Entry) -> Unit {
  println("path:       " + path)
  println("name:       " + entry.name)
  println("type:       " + entry_type(entry))
  if entry.mode != 0 {
    println(
      "mode:       " + octal4(entry.mode) + " (" + mode_text(entry.mode) + ")",
    )
  }
  println("size:       " + entry.size.to_string() + " B")
  println("allocated:  " + entry.allocated.to_string() + " B")
  println("reference:  " + entry.reference)
  println("flags:      " + flags_text(entry))
  if entry.link_target != "" {
    println("target:     " + entry.link_target)
  }
}

///|
fn cmd_streams(streams : Array[@vfs.Stream]) -> Unit {
  if streams.is_empty() {
    println("no named data streams")
    return
  }
  for stream in streams {
    let mut marks = ""
    if stream.compressed {
      marks = marks + " compressed"
    }
    if stream.sparse {
      marks = marks + " sparse"
    }
    if stream.encrypted {
      marks = marks + " encrypted"
    }
    println(
      pad_right(stream.name, 28) +
      pad_right(stream.size.to_string() + " B", 14) +
      marks,
    )
  }
}

///|
/// 先完整验证文本，再向终端写任何内容。写文件时直接使用原始字节。
fn emit_file(path : String, data : Bytes, output : String?) -> Unit {
  if output is Some(dest) {
    // 不能只比较路径字符串，另一个路径也可能指向输入镜像。
    if @fs.path_exists(dest) {
      exit_error("cannot write " + dest + ": output already exists")
    }
    @fs.write_bytes_to_file(dest, data) catch {
      _ => exit_error("cannot write " + dest)
    }
    println("wrote " + dest + " (" + data.length().to_string() + " bytes)")
    return
  }
  let msg = path +
    " is not text (" +
    data.length().to_string() +
    " bytes, contains NUL or invalid UTF-8); use cat --out <file> or export to keep the bytes unchanged"
  for byte in data {
    if byte == Byte::default() {
      exit_error(msg)
    }
  }
  let text = @utf8.decode(data) catch { _ => exit_error(msg) }
  write_text(text)
}

///|
fn run(cmd : Command) -> Unit raise @vfs.VfsError {
  let img = read_image(cmd.image)
  let scan = @vfs.scan(img)
  if cmd.action == "info" {
    return cmd_info(cmd.image, img, scan)
  }
  if cmd.action == "partitions" {
    if scan.partitions.is_empty() {
      if scan.issues.get(0) is Some(err) {
        raise err
      }
      println("no partitions found")
    }
    for part in scan.partitions {
      println(describe_partition(part))
    }
    return
  }
  let vol = scan.volume(cmd.volume)
  match cmd.action {
    "ls" =>
      for entry in vol.list(cmd.path) {
        println(
          pad_right(entry.name, 28) +
          pad_right(entry.size.to_string() + " B", 14) +
          entry.marks(),
        )
      }
    "stat" => cmd_stat(cmd.path, vol.stat(cmd.path))
    "streams" => cmd_streams(vol.streams(cmd.path))
    "cat" | "export" => emit_file(cmd.path, vol.read_spec(cmd.path), cmd.output)
    _ => exit_error("unknown command: " + cmd.action)
  }
}

///|
fn main {
  let args = cli_args()
  if args is (["--help"] | ["-h"]) {
    usage()
    return
  }
  match parse_command(args) {
    Err(message) => {
      usage()
      exit_error(message)
    }
    Ok(cmd) => run(cmd) catch { err => exit_error(@vfs.describe_error(err)) }
  }
}
