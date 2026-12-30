///|
/// 低 12 位按八进制打印，固定四位：`0644` / `4755`。
pub fn octal4(value : Int32) -> String {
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
pub fn mode_text(mode : Int32) -> String {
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
pub fn entry_type(entry : @vfs.Entry) -> String {
  if entry.directory {
    "directory"
  } else if entry.symlink {
    "symlink"
  } else {
    "file"
  }
}

///|
/// CLI 与浏览器按相同顺序展示属性。
pub fn flags(entry : @vfs.Entry) -> Array[String] {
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
  parts
}

///|
/// 避免 Int64 默认变成 JSON 字符串，也不让 Double 的舍入改写原始整数。
pub fn number(value : Int64) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

///|
/// 目录项降级时只保留可供定位的字段，避免调用方把占位值当成真实大小。
pub fn entry_json(entry : @vfs.Entry, issue~ : @vfs.VfsError? = None) -> Json {
  let known = issue is None
  let has_mode = known && entry.mode != 0
  {
    "name": @json.to_json(entry.name),
    "type": if known {
      @json.to_json(entry_type(entry))
    } else {
      Json::null()
    },
    "size": if known {
      number(entry.size)
    } else {
      Json::null()
    },
    "allocated": if known {
      number(entry.allocated)
    } else {
      Json::null()
    },
    "mode": if has_mode {
      @json.to_json(octal4(entry.mode))
    } else {
      Json::null()
    },
    "permissions": if has_mode {
      @json.to_json(mode_text(entry.mode))
    } else {
      Json::null()
    },
    "reference": @json.to_json(entry.reference),
    "flags": if known {
      @json.to_json(flags(entry))
    } else {
      Json::null()
    },
    "link_target": if known && entry.link_target != "" {
      @json.to_json(entry.link_target)
    } else {
      Json::null()
    },
    "issue": match issue {
      Some(err) => @json.to_json(@vfs.describe_error(err))
      None => Json::null()
    },
  }
}
