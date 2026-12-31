// MoonFS 的公共接口按包组织。读取镜像时导入 src/block 和 src/vfs，
// 用 @block.Image::from_bytes 或 @block.Image::from_reader 构造镜像，再用 @vfs.scan 探测卷。
// 可运行的遍历示例见 examples/walk/main.mbt，完整镜像测试见 tests/e2e。
