// rc3 的 moonrun 只提供完整文件读写。此适配器保留两种 Wasm CLI 的用法。
// 自定义宿主可直接用 Image::from_reader 和 File::copy_to 对接分块 I/O。

///|
pub fn open(path : String) -> Result[Input, String] {
  let bytes = @fs.read_file_to_bytes(path) catch {
    _ => return Err("cannot read " + path)
  }
  let image = @block.Image::from_bytes(bytes) catch {
    err => return Err(@block.reason_of(err))
  }
  Ok({ image, release: fn() { () }, })
}

///|
pub fn export_file(
  dest : String,
  file : @vfs.File,
  offset : Int64,
  limit : Int64,
) -> Result[Int64, String] {
  if @fs.path_exists(dest) {
    return Err("cannot write " + dest + ": output already exists")
  }
  let data = file.read_at(offset, limit) catch {
    err => return Err(@vfs.describe_error(err))
  }
  @fs.write_bytes_to_file(dest, data) catch {
    _ => return Err("cannot write " + dest)
  }
  Ok(data.length().to_int64())
}
