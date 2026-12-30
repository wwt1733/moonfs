"""Build the sample data and give each set of demo files a shared cache key."""
import base64
import gzip
import hashlib
import io
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parent.parent
DEMO = ROOT / "docs/demo"
VERSION = re.search(r'^version\s*=\s*"([^"]+)"', (ROOT / "moon.mod").read_text(encoding="utf-8"), re.M)[1]


def asset_version():
    # A repository fix can change the browser build without a new Mooncakes release.
    digest = hashlib.sha256()
    for name in ("api.js", "api.wasm", "moonfs.js", "samples.js"):
        data = (DEMO / name).read_bytes()
        if name.endswith(".js"):
            data = data.replace(b"\r\n", b"\n")
        digest.update(hashlib.sha256(data).digest())
    return VERSION + "-" + digest.hexdigest()[:12]


def compressed_sample(name):
    # 固定时间戳和 OS 字段，避免不同平台改变 gzip 头。
    buffer = io.BytesIO()
    with gzip.GzipFile(fileobj=buffer, mode="wb", compresslevel=9, mtime=0) as gz:
        with (ROOT / "testdata" / name).open("rb") as image:
            gz.write(image.read())
    return base64.b64encode(buffer.getvalue()).decode("ascii")


def build_samples():
    samples = {
        "ntfs": base64.b64encode((ROOT / "testdata/synth-ntfs.img").read_bytes()).decode("ascii"),
        "ext4gz": compressed_sample("ext4.img"),
        "mixedgz": compressed_sample("mixed-gpt.img"),
    }
    with (DEMO / "samples.js").open("w", encoding="utf-8", newline="\n") as f:
        f.write("// 由 tools/build_demo.sh 生成，不要手改。后缀 gz 表示先 gzip 再 base64。\n")
        f.write("window.SAMPLES = {\n")
        f.write(",\n".join(f'  {key}: "{data}"' for key, data in samples.items()))
        f.write("\n};\n")
    print("samples.js:", ", ".join(f"{k} {len(v)} chars" for k, v in samples.items()))


def update_pages():
    key = asset_version()
    for page in ("index.html", "selftest.html"):
        path = DEMO / page
        content = path.read_text(encoding="utf-8")
        for name in ("samples.js", "moonfs.js"):
            content, count = re.subn(
                re.escape(name) + r'\?v=[^"]+', name + "?v=" + key, content
            )
            if count != 1:
                raise ValueError(f"Expected one {name} script in {page}")
        path.write_text(content, encoding="utf-8", newline="\n")
    print("demo assets", key)


if __name__ == "__main__":
    build_samples()
    update_pages()
