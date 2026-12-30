"""Run the shipped self-test and page twice, forcing a real JS fallback on pass two."""
import argparse
import base64
import gzip
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import queue
import re
import shutil
import subprocess
import tempfile
import threading
from urllib.parse import urlsplit

from demo_assets import DEMO, VERSION, asset_version

TOOLS = Path(__file__).resolve().parent
ASSET_VERSION = asset_version()
FILES = {"selftest.html", "index.html", "api.js", "api.wasm", "moonfs.js", "samples.js"}
TYPES = {".html": "text/html; charset=utf-8", ".js": "text/javascript",
         ".wasm": "application/wasm", ".img": "application/octet-stream"}


def check_samples():
    # Validate the checked-in payloads before any rebuild as well as after it.
    samples = (DEMO / "samples.js").read_text(encoding="utf-8")
    for key, name in (("ntfs", "synth-ntfs.img"), ("ext4gz", "ext4.img"), ("mixedgz", "mixed-gpt.img")):
        match = re.search(rf'^\s*{key}: "([^"]+)"', samples, re.M)
        if not match:
            raise ValueError(f"Missing {key} sample in samples.js")
        data = base64.b64decode(match[1], validate=True)
        if key.endswith("gz"):
            data = gzip.decompress(data)
        if data != (TOOLS.parent / "testdata" / name).read_bytes():
            raise ValueError(f"Embedded {name} differs from testdata/")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path != f"/{self.server.backend}/result":
            self.send_error(404)
            return
        message = self.rfile.read(min(4096, int(self.headers["Content-Length"])))
        self.send_response(204)
        self.end_headers()
        self.server.results.put(message.decode("utf-8", "replace"))

    def do_GET(self):
        url = urlsplit(self.path)
        _, _, name = url.path.rpartition("/")
        if name == "browser_smoke.html":
            source = TOOLS / name
        elif name == "mixed-gpt.img":
            source = TOOLS.parent / "testdata" / name
        elif name in FILES and url.path != "/js/api.wasm":
            if name.endswith((".js", ".wasm")) and url.query != "v=" + ASSET_VERSION:
                self.send_error(404, "Expected asset version " + ASSET_VERSION)
                return
            source = DEMO / name
        else:
            self.send_error(404)
            return
        data = source.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", TYPES[source.suffix])
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def check_page(chrome, server, backend, benchmark):
    # A virtual time budget can expire before a file read completes.
    # Wait in real time for an explicit success or failure from the page.
    server.backend = backend
    server.results = queue.Queue()
    origin = f"http://127.0.0.1:{server.server_port}"
    with tempfile.TemporaryDirectory(prefix="moonfs-chrome-", ignore_cleanup_errors=True) as profile:
        args = [chrome, "--headless=new", "--disable-gpu", "--disable-background-networking",
                "--no-first-run", "--no-default-browser-check", "--user-data-dir=" + profile]
        if os.environ.get("GITHUB_ACTIONS") == "true":
            args.append("--no-sandbox")
        query = f"version={VERSION}" + ("&benchmark" if benchmark else "")
        args.append(f"{origin}/{backend}/browser_smoke.html?{query}")
        with tempfile.TemporaryFile() as log, subprocess.Popen(args, stdout=log, stderr=log) as browser:
            try:
                for _ in range(100):
                    try:
                        message = server.results.get(timeout=1)
                        break
                    except queue.Empty:
                        if browser.poll() is not None:
                            raise RuntimeError(f"Chrome exited with {browser.returncode}")
                else:
                    log.seek(0)
                    raise TimeoutError(f"{backend} browser timeout: " + log.read().decode(errors="replace")[-800:])
                status, _, timing = message.partition("\n")
                if status != "ok " + backend:
                    raise RuntimeError(f"{backend} browser checks failed: {message}")
                if benchmark and backend == "wasm-gc":
                    if not timing.startswith("benchmark:"):
                        raise RuntimeError("Missing Wasm benchmark")
                    print(timing)
            finally:
                if browser.poll() is None:
                    browser.terminate()
                    try:
                        browser.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        browser.kill()
        print(f"{backend}: selftest, properties, cache lifetime, invalid files, mixed GPT deep link and switching passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--benchmark", action="store_true", help="report Wasm image reuse timings")
    options = parser.parse_args()
    check_samples()
    chrome = os.environ.get("CHROME_BIN") or next(
        (path for name in ("google-chrome", "chromium", "chromium-browser", "chrome")
         if (path := shutil.which(name))), None)
    if not chrome and os.name == "nt":
        chrome = str(Path(os.environ["ProgramFiles"]) / "Google/Chrome/Application/chrome.exe")
    if not chrome:
        raise SystemExit("Set CHROME_BIN to the Chrome/Chromium executable")
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            for backend in ("wasm-gc", "js"):
                check_page(chrome, server, backend, options.benchmark)
        finally:
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    main()
