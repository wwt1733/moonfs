///|
/// 一个文件描述符对应一份镜像，回调不保存已读取的数据。
pub fn open(path : String) -> Result[Input, String] {
  let problem = "cannot read " + path
  let fd = open_fd(path, 0)
  if fd < 0 {
    return Err(problem)
  }
  let size = file_size(fd)
  let mut closed = false
  fn release() -> Unit {
    if !closed {
      closed = true
      ignore(close_fd(fd))
    }
  }
  if size < 0L {
    release()
    return Err(problem)
  }
  let image = @block.Image::from_reader(size, fn(offset, count) {
    if closed {
      return Err("image is closed")
    }
    let data = Bytes::make(count, Byte::default())
    if read_exact(fd, offset, data, count) != 0 {
      return Err(problem)
    }
    Ok(data)
  }) catch {
    err => {
      release()
      return Err(@block.reason_of(err))
    }
  }
  Ok({ image, release, })
}

///|
/// 以独占创建方式打开目标，避免检查路径和打开之间的竞态。只在本次成功
/// 创建了文件后才会清理失败的导出。关闭也可能报告延迟写入错误。
pub fn export_file(
  dest : String,
  file : @vfs.File,
  offset : Int64,
  limit : Int64,
) -> Result[Int64, String] {
  let problem = "cannot write " + dest
  let fd = open_fd(dest, 1)
  if fd == -2 {
    return Err(problem + ": output already exists")
  }
  if fd < 0 {
    return Err(problem)
  }
  let result = Ok(
    file.copy_to(
      fn(data) {
        if write_all(fd, data, data.length()) == 0 {
          Ok(())
        } else {
          Err(problem)
        }
      },
      offset~,
      limit~,
    ),
  ) catch {
    err => Err(@vfs.describe_error(err))
  }
  let closed = close_fd(fd)
  if closed == 0 && result is Ok(_) {
    return result
  }
  let message = match result {
    Err(reason) => reason
    Ok(_) => problem
  }
  @fs.remove_file(dest) catch {
    _ =>
      return Err(message + " (cannot remove incomplete output: " + dest + ")")
  }
  Err(message)
}
