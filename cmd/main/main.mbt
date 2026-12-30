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
  println(
    "  --json        info/partitions/ls/stat/streams emit one JSON object",
  )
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
  @diagnostics.write_line("error: " + message)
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
    @diagnostics.write_line("warning: " + @vfs.describe_error(issue))
  }
}

///|
fn cmd_stat(path : String, entry : @vfs.Entry) -> Unit {
  println("path:       " + path)
  println("name:       " + entry.name)
  println("type:       " + @presentation.entry_type(entry))
  if entry.mode != 0 {
    println(
      "mode:       " +
      @presentation.octal4(entry.mode) +
      " (" +
      @presentation.mode_text(entry.mode) +
      ")",
    )
  }
  println("size:       " + entry.size.to_string() + " B")
  println("allocated:  " + entry.allocated.to_string() + " B")
  println("reference:  " + entry.reference)
  let flags = @presentation.flags(entry)
  println(
    "flags:      " + (if flags.is_empty() { "none" } else { flags.join(" ") }),
  )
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
  // 在写 stdout 之前完成错误检查，损坏的裸卷不能留下半份报告。
  if cmd.action == "info" || cmd.action == "partitions" {
    if scan.partitions.is_empty() && scan.issues.get(0) is Some(err) {
      raise err
    }
    if cmd.action == "info" {
      if cmd.json {
        println(info_json(cmd.image, img, scan).stringify())
      } else {
        cmd_info(cmd.image, img, scan)
      }
    } else if cmd.json {
      let result : Json = { "partitions": partitions_json(scan) }
      println(result.stringify())
    } else if scan.partitions.is_empty() {
      println("no partitions found")
    } else {
      for part in scan.partitions {
        println(describe_partition(part))
      }
    }
    return
  }
  let vol = scan.volume(cmd.volume)
  if cmd.json {
    println(volume_json(cmd, vol).stringify())
    return
  }
  match cmd.action {
    "ls" =>
      for item in vol.list_with_status(cmd.path) {
        let entry = item.entry
        let details = match item.issue {
          Some(err) => {
            @diagnostics.write_line(
              "warning: " + entry.name + ": " + @vfs.describe_error(err),
            )
            "?"
          }
          None => pad_right(entry.size.to_string() + " B", 14) + entry.marks()
        }
        println(pad_right(entry.name, 28) + details)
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
    Err(message) => exit_error(message + " (see --help)")
    Ok(cmd) => run(cmd) catch { err => exit_error(@vfs.describe_error(err)) }
  }
}
