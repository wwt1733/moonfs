#!/usr/bin/env bash
# 生成 docs/demo 的三块产物：
#   api.wasm    —— wasm-gc 后端（页面默认用它）
#   api.js      —— js 后端（浏览器不支持 js-string builtins 时的退路）
#   samples.js  —— 内置示例镜像（NTFS 原样，ext4 gzip 后 base64）
#
# 两个后端是同一份 `web/core`，页面通过 moonfs.js 选后端，所以这里两个都要出。
# api.js 是普通脚本（没有 import，双击也能跑）；api.wasm 由 moonfs.js 用
# `WebAssembly.instantiate` 加载。
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"
export PATH="$HOME/.moon/bin:$PATH"

moon build web/wasm --target wasm-gc --release
cp _build/wasm-gc/release/build/web/wasm/wasm.wasm docs/demo/api.wasm

moon build web/api --target js --release
cp _build/js/release/build/web/api/api.js docs/demo/api.js

# Windows 的 python3 可能只是商店占位程序，检查解释器能否实际执行。
if python -c 'import sys; sys.exit(sys.version_info.major != 3)' >/dev/null 2>&1; then
  python3_bin=python
else
  python3_bin=python3
fi
"$python3_bin" - <<'PY'
import base64, gzip, io

ntfs = base64.b64encode(open("testdata/synth-ntfs.img", "rb").read()).decode()
# GzipFile 固定时间戳和 OS 字段，避免平台改变 gzip 头。
buffer = io.BytesIO()
with gzip.GzipFile(fileobj=buffer, mode="wb", compresslevel=9, mtime=0) as gz:
    with open("testdata/ext4.img", "rb") as image:
        gz.write(image.read())
ext4 = base64.b64encode(buffer.getvalue()).decode()
with io.open("docs/demo/samples.js", "w", encoding="utf-8", newline="\n") as f:
    f.write("// 由 tools/build_demo.sh 生成，不要手改。\n")
    f.write("// ntfs 是原始字节的 base64；ext4gz 是 gzip 之后再做 base64（16 MiB 压到几十 KB）。\n")
    f.write("window.SAMPLES = {\n  ntfs: \"%s\",\n  ext4gz: \"%s\"\n};\n" % (ntfs, ext4))
print("samples.js: ntfs %d chars, ext4gz %d chars" % (len(ntfs), len(ext4)))
PY

ls -la docs/demo/
