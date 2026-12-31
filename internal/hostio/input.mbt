///|
/// CLI 和遍历示例持有的宿主资源。解析库本身不打开或关闭文件。
pub struct Input {
  image : @block.Image
  priv release : () -> Unit
}

///|
pub fn Input::close(self : Input) -> Unit {
  (self.release)()
}
