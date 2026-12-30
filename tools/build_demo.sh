#!/usr/bin/env bash
# 生成 docs/demo 的三块产物：
#   api.wasm    —— wasm-gc 后端（页面默认用它）
#   api.js      —— js 后端（浏览器不支持 js-string builtins 时的退路）
#   samples.js  —— 内置示例镜像（NTFS 原样，ext4 与混合 GPT 经 gzip 后 base64）
#
# 两个后端是同一份 `web/core`，页面通过 moonfs.js 选后端，所以这里两个都要出。
# api.js 是普通脚本（没有 import，双击也能跑）；api.wasm 由 moonfs.js 用
# `WebAssembly.instantiate` 加载。
set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
cd "$here"
# 优先使用正在验证的工具链，避免覆盖调用者选择的 rc3 或后续版本。
if ! command -v moon >/dev/null 2>&1; then
  export PATH="${MOON_TOOLCHAIN_ROOT:-${MOON_HOME:-$HOME/.moon}}/bin:$PATH"
fi

moon build web/wasm --target wasm-gc --release --deny-warn
cp _build/wasm-gc/release/build/web/wasm/wasm.wasm docs/demo/api.wasm

moon build web/api --target js --release --deny-warn
cp _build/js/release/build/web/api/api.js docs/demo/api.js

# Windows 的 python3 可能只是商店占位程序，检查解释器能否实际执行。
if python -c 'import sys; sys.exit(sys.version_info.major != 3)' >/dev/null 2>&1; then
  python3_bin=python
else
  python3_bin=python3
fi
"$python3_bin" -B tools/demo_assets.py

ls -la docs/demo/
