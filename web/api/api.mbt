// 浏览器侧的三个入口。
//
// 这里不碰 DOM，也不读文件：JS 把 `Uint8Array` 递进来，这里返回一段 JSON，
// 由页面去渲染。保持无状态——每次调用都从字节重新解析，页面因此不会和
// 解析器持有的中间状态产生分歧。
//
// 卷探测与目录/内容读取全部走 `@vfs`，和 CLI、examples/walk 是同一条路径。
// 页面里看到的行为和命令行里看到的行为因此不会分叉。

///|
/// 把函数挂到 `globalThis` 上，页面直接调用。
extern "js" fn expose_describe(f : (Bytes) -> String) -> Unit = "(f) => { globalThis.moonfsDescribe = f }"

///|
extern "js" fn expose_list(f : (Bytes, Int32, String) -> String) -> Unit = "(f) => { globalThis.moonfsList = f }"

///|
extern "js" fn expose_read(f : (Bytes, Int32, String, Int32) -> String) -> Unit = "(f) => { globalThis.moonfsRead = f }"

///|
fn main {
  expose_describe(describe)
  expose_list(list)
  expose_read(read)
}

// ---------------------------------------------------------------------------
// 出口
// ---------------------------------------------------------------------------

///|
/// 探测镜像：裸卷优先，否则读分区表逐个试。返回卷列表与每个卷的根目录。
fn describe(data : Bytes) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ =>
      return err_json(
        "无法把这个文件当成磁盘镜像：长度或扇区大小不合法",
      )
  }
  let found = @vfs.detect(img)
  if found.is_empty() {
    return err_json(
      "没有找到 NTFS 或 ext4 卷。支持裸卷与 MBR / GPT 分区表镜像。",
    )
  }
  let mut out = "{\"ok\":true,\"size\":" +
    img.size().to_string() +
    ",\"volumes\":["
  for i, vol in found {
    if i > 0 {
      out = out + ","
    }
    out = out +
      "{\"i\":" +
      i.to_string() +
      ",\"start\":" +
      vol.start_lba.to_string() +
      ",\"fs\":" +
      quote(vol.kind()) +
      ",\"label\":" +
      quote(vol.describe()) +
      ",\"root\":" +
      entries_json(vol, "/") +
      "}"
  }
  out + "]}"
}

///|
/// 列出某个目录。`path` 用 `/` 分隔，根目录传 `/`。
fn list(data : Bytes, volume : Int32, path : String) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ => return err_json("镜像不合法")
  }
  let found = @vfs.detect(img)
  let vol = match nth(found, volume) {
    None => return err_json("卷序号越界")
    Some(v) => v
  }
  "{\"ok\":true,\"path\":" +
  quote(path) +
  ",\"entries\":" +
  entries_json(vol, path) +
  "}"
}

///|
/// 读一个文件的头部 `max` 字节。文本原样给，二进制给十六进制。
fn read(data : Bytes, volume : Int32, path : String, max : Int32) -> String {
  let img = @block.Image::from_bytes(data) catch {
    _ => return err_json("镜像不合法")
  }
  let found = @vfs.detect(img)
  let vol = match nth(found, volume) {
    None => return err_json("卷序号越界")
    Some(v) => v
  }
  let cap = if max <= 0 { 4096 } else if max > 65536 { 65536 } else { max }
  let body = vol.read(path) catch {
    err => return err_json(@vfs.describe_error(err))
  }
  let total = body.length()
  let shown = if total > cap { cap } else { total }
  let head = @binio.slice(body, 0, shown) catch { _ => body }
  let payload = if looks_text(head) {
    ("text", quote(@utf8.decode_lossy(head)))
  } else {
    ("binary", quote(hex(head)))
  }
  "{\"ok\":true,\"size\":" +
  total.to_string() +
  ",\"shown\":" +
  shown.to_string() +
  ",\"kind\":\"" +
  payload.0 +
  "\",\"data\":" +
  payload.1 +
  "}"
}

// ---------------------------------------------------------------------------
// 目录项
// ---------------------------------------------------------------------------

///|
/// 目录项的 JSON。字段压到一个字母是为了让页面少解析一点，不是随手起的：
/// `n` name / `s` size / `d` directory。
fn entries_json(vol : @vfs.Volume, path : String) -> String {
  let entries = vol.list(path) catch { _ => return "[]" }
  let mut out = "["
  for i, entry in entries {
    if i > 0 {
      out = out + ","
    }
    out = out +
      "{\"n\":" +
      quote(entry.name) +
      ",\"s\":" +
      entry.size.to_string() +
      ",\"d\":" +
      entry.directory.to_string() +
      "}"
  }
  out + "]"
}

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

///|
fn nth(found : Array[@vfs.Volume], i : Int32) -> @vfs.Volume? {
  if i < 0 || i >= found.length() {
    return None
  }
  Some(found[i])
}

///|
fn err_json(msg : String) -> String {
  "{\"ok\":false,\"error\":" + quote(msg) + "}"
}

///|
fn quote(s : String) -> String {
  let a = s.replace_all(old="\\", new="\\\\")
  let b = a.replace_all(old="\"", new="\\\"")
  let c = b.replace_all(old="\n", new="\\n")
  let d = c.replace_all(old="\r", new="\\r")
  let e = d.replace_all(old="\t", new="\\t")
  "\"" + e + "\""
}

///|
/// 二进制还是文本：出现 NUL 一律算二进制，控制字符超过 5% 也算。
fn looks_text(data : Bytes) -> Bool {
  let n = data.length()
  if n == 0 {
    return true
  }
  let mut bad = 0
  for b in data {
    let v = b.to_int()
    if v == 0 {
      return false
    }
    if v < 0x09 || (v > 0x0D && v < 0x20) {
      bad = bad + 1
    }
  }
  bad * 20 <= n
}

///|
fn hex(data : Bytes) -> String {
  let buf = StringBuilder()
  for b in data {
    buf.write_string(b.to_hex())
  }
  buf.to_string()
}
