// 编码只跨边界一次。open_b64 返回不透明的 Wasm GC 引用，JS 按镜像
// 保存引用并在后续操作中交还。没有全局的“当前镜像”，不同调用者互不覆盖。

///|
#export_name("open_b64")
pub fn open_b64(b64 : String) -> Bytes? {
  Some(@base64.decode(b64) catch { _ => return None })
}

///|
fn bad_b64() -> String {
  "{\"ok\":false,\"error\":\"镜像数据不是合法的 base64\"}"
}

///|
#export_name("describe_opened")
pub fn describe_opened(data : Bytes?) -> String {
  match data {
    None => bad_b64()
    Some(bytes) => @core.describe(bytes)
  }
}

///|
#export_name("list_opened")
pub fn list_opened(data : Bytes?, volume : Int32, path : String) -> String {
  match data {
    None => bad_b64()
    Some(bytes) => @core.list(bytes, volume, path)
  }
}

///|
#export_name("stat_opened")
pub fn stat_opened(data : Bytes?, volume : Int32, path : String) -> String {
  match data {
    None => bad_b64()
    Some(bytes) => @core.stat(bytes, volume, path)
  }
}

///|
#export_name("read_opened")
pub fn read_opened(
  data : Bytes?,
  volume : Int32,
  path : String,
  max : Int32,
) -> String {
  match data {
    None => bad_b64()
    Some(bytes) => @core.read(bytes, volume, path, max)
  }
}

// 保持旧版直接调用 api.wasm 的三个单次入口可用。

///|
#export_name("describe_b64")
pub fn describe_b64(b64 : String) -> String {
  describe_opened(open_b64(b64))
}

///|
#export_name("list_b64")
pub fn list_b64(b64 : String, volume : Int32, path : String) -> String {
  list_opened(open_b64(b64), volume, path)
}

///|
#export_name("read_b64")
pub fn read_b64(
  b64 : String,
  volume : Int32,
  path : String,
  max : Int32,
) -> String {
  read_opened(open_b64(b64), volume, path, max)
}
