// moonfs 命令行入口。
//
// 这一层只做三件事：读镜像、按子命令取数、打印。文件系统的差异全部
// 收敛在 `@vfs` 里，所以下面没有任何一处判断"这是 NTFS 还是 ext4"。
//
// 用法：
//   moonfs info <image>
//   moonfs partitions <image>
//   moonfs ls <image> [path]
//   moonfs stat <image> <path>
//   moonfs cat <image> <path>[:stream]
//   moonfs streams <image> <path>
//   moonfs export <image> <path> <out>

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
  println("  moonfs streams <image> <path>       list named data streams (ADS)")
  println("  moonfs export <image> <path> <out>  extract a file to disk")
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
fn partition_error_text(err : @partition.PartitionError) -> String {
  match err {
    Io(reason~) => "cannot read partition table: " + reason
    BadSignature(found~) =>
      "no MBR signature at end of sector 0 (found 0x" + found.to_string() + ")"
    Corrupt(reason~) => reason
  }
}

///|
fn describe_partition(part : @partition.Partition) -> String {
  let mut line = "  #" + part.index.to_string() + "  " + scheme_name(part)
  if part.scheme is Gpt {
    line = line + "  " + part.type_guid
    if part.name != "" {
      line = line + "  \"" + part.name + "\""
    }
  } else {
    line = line +
      "  type=0x" +
      part.mbr_type.to_string() +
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
/// 读入镜像文件。失败时返回一句人能看懂的话，而不是抛到调用栈上。
fn read_image(path : String) -> Result[@block.Image, String] {
  let bytes = @fs.read_file_to_bytes(path) catch {
    _ => return Err("cannot read " + path)
  }
  let img = @block.Image::from_bytes(bytes) catch {
    err => return Err(@block.reason_of(err))
  }
  Ok(img)
}

///|
/// 打印错误并以非零状态退出。
///
/// 退出码不是装饰：CI 和脚本靠它判断成败。只打印不退出会让调用方以为
/// 命令成功了，而实际上什么都没读到。
fn fail(message : String) -> Unit {
  println("error: " + message)
  let _ : Unit = @env.exit(1)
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
/// 拿镜像里的第一个卷；拿不到就打印原因并退出。
///
/// 返回 `Option` 而不是直接退出，是为了让 `match` 显式处理"没有卷"这一支，
/// 而不是靠调用方记得检查返回码。
fn first_volume(img : @block.Image) -> @vfs.Volume? {
  let found = @vfs.detect(img)
  if found.is_empty() {
    fail("no NTFS or ext4 volume found in this image")
    return None
  }
  Some(found[0])
}

///|
fn cmd_partitions(path : String) -> Unit {
  match read_image(path) {
    Err(message) => fail(message)
    Ok(img) => {
      let result = Ok(@partition.read(img)) catch { e => Err(e) }
      match result {
        Err(err) => fail(partition_error_text(err))
        Ok(parts) =>
          if parts.length() == 0 {
            println("no partitions found")
          } else {
            for part in parts {
              println(describe_partition(part))
            }
          }
      }
    }
  }
}

///|
/// 卷在 `info` 里的序号：跟着分区表走，裸卷记 0。
fn volume_index(
  vol : @vfs.Volume,
  parts : Array[@partition.Partition],
) -> Int32 {
  if vol.start_lba == 0L {
    return 0
  }
  let mut i = 0
  for part in parts {
    if part.start_lba == vol.start_lba {
      return i
    }
    i = i + 1
  }
  0
}

///|
fn cmd_info(path : String) -> Unit {
  match read_image(path) {
    Err(message) => fail(message)
    Ok(img) => {
      println("image:      " + path)
      println("size:       " + format_size(img.size()))
      println(
        "sectors:    " +
        img.sector_count().to_string() +
        " x " +
        img.sector_size().to_string() +
        " B",
      )
      let parts = @partition.read(img) catch { _ => [] }
      println("partitions: " + parts.length().to_string())
      let found = @vfs.detect(img)
      if found.is_empty() {
        println("volumes:    0 (no NTFS or ext4 volume found)")
        return
      }
      for vol in found {
        let mut line = "  #" +
          volume_index(vol, parts).to_string() +
          " " +
          vol.describe()
        let note = vol.notes()
        if note != "" {
          line = line + "  [" + note + "]"
        }
        println(line)
      }
    }
  }
}

///|
fn cmd_ls(image_path : String, sub_path : String) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match first_volume(img) {
        None => ()
        Some(vol) => {
          let entries = vol.list(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          for entry in entries {
            println(
              pad_right(entry.name, 28) +
              pad_right(entry.size.to_string() + " B", 14) +
              entry.marks(),
            )
          }
        }
      }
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
fn cmd_stat(image_path : String, sub_path : String) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match first_volume(img) {
        None => ()
        Some(vol) => {
          let entry = vol.stat(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          println("path:       " + sub_path)
          println("name:       " + entry.name)
          println("type:       " + entry_type(entry))
          println("size:       " + entry.size.to_string() + " B")
          println("allocated:  " + entry.allocated.to_string() + " B")
          println("reference:  " + entry.reference)
          println("flags:      " + flags_text(entry))
        }
      }
  }
}

///|
fn cmd_cat(image_path : String, sub_path : String) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match first_volume(img) {
        None => ()
        Some(vol) => {
          // `path:stream` 表示读命名数据流；冒号后没有内容就是默认流
          let pieces : Array[String] = []
          for piece in sub_path.split(":") {
            pieces.push(piece.to_owned())
          }
          let file_part = if pieces.length() > 0 { pieces[0] } else { "" }
          let stream = if pieces.length() > 1 { pieces[1] } else { "" }
          let data = if stream == "" {
            vol.read(file_part) catch {
              err => {
                fail(@vfs.describe_error(err))
                return
              }
            }
          } else {
            vol.read_stream(file_part, stream) catch {
              err => {
                fail(@vfs.describe_error(err))
                return
              }
            }
          }
          println(@utf8.decode_lossy(data))
        }
      }
  }
}

///|
fn cmd_streams(image_path : String, sub_path : String) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match first_volume(img) {
        None => ()
        Some(vol) => {
          let streams = vol.streams(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          if streams.length() == 0 {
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
      }
  }
}

///|
fn cmd_export(
  image_path : String,
  sub_path : String,
  out_path : String,
) -> Unit {
  match read_image(image_path) {
    Err(message) => fail(message)
    Ok(img) =>
      match first_volume(img) {
        None => ()
        Some(vol) => {
          let data = vol.read(sub_path) catch {
            err => {
              fail(@vfs.describe_error(err))
              return
            }
          }
          @fs.write_bytes_to_file(out_path, data) catch {
            _ => {
              println("error: cannot write " + out_path)
              return
            }
          }
          println(
            "wrote " + out_path + " (" + data.length().to_string() + " bytes)",
          )
        }
      }
  }
}

///|
fn is_command(name : String) -> Bool {
  match name {
    "info" | "partitions" | "ls" | "stat" | "cat" | "export" | "streams" => true
    _ => false
  }
}

///|
fn main {
  // 不同后端对 argv 的处理不一样：js 下 `process.argv` 会把解释器与脚本
  // 路径都带进来，wasm-gc 下只有程序名。所以要找子命令本身，而不是假定
  // 它固定在 args[1]——否则同一份源码在 js 上第一条命令就报 unknown。
  let args = @env.args()
  let mut start = 0
  let mut found = false
  while start < args.length() {
    if is_command(args[start]) {
      found = true
      break
    }
    start = start + 1
  }
  if !found || args.length() < start + 2 {
    usage()
    return
  }
  let command = args[start]
  let path = args[start + 1]
  match command {
    "info" => cmd_info(path)
    "partitions" => cmd_partitions(path)
    "ls" => {
      let sub = if args.length() > start + 2 { args[start + 2] } else { "/" }
      cmd_ls(path, sub)
    }
    "stat" =>
      if args.length() > start + 2 {
        cmd_stat(path, args[start + 2])
      } else {
        usage()
      }
    "streams" => {
      let sub = if args.length() > start + 2 { args[start + 2] } else { "/" }
      cmd_streams(path, sub)
    }
    "cat" =>
      if args.length() > start + 2 {
        cmd_cat(path, args[start + 2])
      } else {
        usage()
      }
    "export" =>
      if args.length() > start + 3 {
        cmd_export(path, args[start + 2], args[start + 3])
      } else {
        usage()
      }
    _ => usage()
  }
}
