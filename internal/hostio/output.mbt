// cat 必须保留原文的换行。宿主输出仅在命令行层使用，解析包不依赖这些接口。

///|
#cfg(target="js")
extern "js" fn write_js(text : String) -> Unit =
  #| (text) => { process.stdout.write(text); }

///|
#cfg(any(target="wasm", target="wasm-gc"))
fn print_unit(unit : Int32) -> Unit = "spectest" "print_char"

///|
#cfg(any(target="wasm", target="wasm-gc"))
fn print_text(text : String) -> Result[Unit, String] {
  // moonrun 的 print_char 接收 UTF-16 码元，包括代理对。
  for i in 0..<text.length() {
    print_unit(text.code_unit_at(i).to_int())
  }
  Ok(())
}

///|
#cfg(target="native")
extern "C" fn put_byte(byte : Int32) -> Int32 = "putchar"

///|
#cfg(target="native")
fn print_text(text : String) -> Result[Unit, String] {
  for byte in @utf8.encode(text) {
    if put_byte(byte.to_int()) < 0 {
      return Err("cannot write to stdout")
    }
  }
  Ok(())
}

///|
#cfg(target="js")
fn print_text(text : String) -> Result[Unit, String] {
  write_js(text)
  Ok(())
}

///|
/// cat 的文本模式先验证整个请求区间，避免在错误前输出残缺的 UTF-8。
pub fn write_text(path : String, data : Bytes) -> Result[Unit, String] {
  let msg = path +
    " is not text (" +
    data.length().to_string() +
    " bytes, contains NUL or invalid UTF-8); use cat --out <file> or export to keep the bytes unchanged"
  for byte in data {
    if byte == Byte::default() {
      return Err(msg)
    }
  }
  let text = @utf8.decode(data) catch { _ => return Err(msg) }
  print_text(text)
}
