// cat 必须保留原文的换行。宿主输出仅在命令行层使用，解析包不依赖这些接口。

///|
#cfg(target="js")
extern "js" fn write_text(text : String) -> Unit =
  #| (text) => { process.stdout.write(text); }

///|
#cfg(any(target="wasm", target="wasm-gc"))
fn print_unit(unit : Int32) -> Unit = "spectest" "print_char"

///|
#cfg(any(target="wasm", target="wasm-gc"))
fn write_text(text : String) -> Unit {
  // moonrun 的 print_char 接收 UTF-16 码元，包括代理对。
  for i in 0..<text.length() {
    print_unit(text.code_unit_at(i).to_int())
  }
}

///|
#cfg(target="native")
extern "C" fn put_byte(byte : Int32) -> Int32 = "putchar"

///|
#cfg(target="native")
fn write_text(text : String) -> Unit {
  for byte in @utf8.encode(text) {
    if put_byte(byte.to_int()) < 0 {
      exit_error("cannot write to stdout")
    }
  }
}
