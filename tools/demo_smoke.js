// 直接验证 JS 构建产物。加载器、自动回退和页面交互另由 browser_smoke.py 验证。
//
//   moon build web/api --target js --release
//   node tools/demo_smoke.js

const fs = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "..");
require(path.join(root, "_build/js/release/build/web/api/api.js"));

function describe(file) {
  const data = new Uint8Array(fs.readFileSync(path.join(root, file)));
  return JSON.parse(globalThis.moonfsDescribe(data));
}

function list(file, volume, p) {
  const data = new Uint8Array(fs.readFileSync(path.join(root, file)));
  return JSON.parse(globalThis.moonfsList(data, volume, p));
}

function read(file, volume, p, max) {
  const data = new Uint8Array(fs.readFileSync(path.join(root, file)));
  return JSON.parse(globalThis.moonfsRead(data, volume, p, max));
}

let failed = 0;

function check(label, cond, detail) {
  if (cond) {
    console.log(`  ok   ${label}`);
  } else {
    failed++;
    console.log(`  FAIL ${label}${detail ? " — " + detail : ""}`);
  }
}

console.log("synth-ntfs.img（裸卷）");
{
  const d = describe("testdata/synth-ntfs.img");
  check("ok", d.ok === true, JSON.stringify(d).slice(0, 120));
  check("一个卷", d.volumes.length === 1, String(d.volumes.length));
  check("裸卷无分区号", d.volumes[0].partition === null);
  check("类型是 ntfs", d.volumes[0].fs === "ntfs", d.volumes[0].fs);
  const names = d.volumes[0].root.map((e) => e.n);
  check("根目录有 hello.txt", names.includes("hello.txt"), names.join(","));
  check("根目录有 compressed.txt", names.includes("compressed.txt"));
  check("目录条目带 d 标记", d.volumes[0].root.some((e) => e.d === false));
  const hello = d.volumes[0].root.find((e) => e.n === "hello.txt");
  check("hello.txt 是 14 B", hello.s === 14, String(hello && hello.s));

  const body = read("testdata/synth-ntfs.img", 0, "/hello.txt", 4096);
  check("读出文本", body.ok && body.kind === "text", body.kind);
  check("内容是 hello, moonfs", body.data.trim() === "hello, moonfs", JSON.stringify(body.data));

  const sub = list("testdata/synth-ntfs.img", 0, "/");
  check("list 与 describe 的根一致", sub.entries.length === d.volumes[0].root.length);
}

console.log("win-ntfs.img（MBR 分区内的卷）");
{
  const d = describe("testdata/win-ntfs.img");
  check("ok", d.ok === true, JSON.stringify(d).slice(0, 120));
  check("找到一个卷", d.volumes.length === 1, String(d.volumes.length));
  check("卷起点不是 0", d.volumes[0].start > 0, String(d.volumes[0].start));
  const big = d.volumes[0].root.find((e) => e.n === "big.txt");
  check("big.txt 是 204847 B", big && big.s === 204847, big && String(big.s));
  const windows = fs.readFileSync(path.join(root, "testdata/win-ntfs.img"));
  const stat = JSON.parse(moonfsStat(windows, 0, "/big.txt")).entry;
  check("压缩属性保留真实分配和逻辑大小", stat.size === 204847 && stat.allocated === 28672 &&
    stat.flags.includes("compressed") && stat.permissions === null && stat.mode === null);
  const split = fs.readFileSync(path.join(root, "testdata/synth-mft-split.img"));
  const link = JSON.parse(moonfsStat(split, 0, "/link.txt")).entry;
  check("NTFS 重解析点显示目标", link.flags.includes("reparse:symlink") &&
    link.link_target === "\\??\\C:\\Windows\\notepad.exe");
  const encrypted = JSON.parse(moonfsStat(split, 0, "/secret.bin")).entry;
  check("EFS 内容不可读时属性仍可查", encrypted.flags.includes("encrypted"));
  const body = read("testdata/win-ntfs.img", 0, "/big.txt", 32);
  check("压缩文件按请求解出 32 B", body.ok && body.size === 204847 && body.shown === 32 &&
    body.data === "moonfs compression fixture line -".slice(0, 32), JSON.stringify(body));
  const empty = read("testdata/win-ntfs.img", 0, "/$Extend/$RmMetadata/$Repair", 32);
  check("空的非常驻文件可预览", empty.ok && empty.size === 0 && empty.shown === 0 &&
    empty.data === "", JSON.stringify(empty));
  const secret = read("testdata/synth-mft-split.img", 0, "/secret.bin", 16);
  check("EFS 文件明确报错", secret.ok === false && /encrypt/i.test(secret.error), JSON.stringify(secret));
}

console.log("ext4.img（裸卷）");
{
  const d = describe("testdata/ext4.img");
  check("ok", d.ok === true, JSON.stringify(d).slice(0, 120));
  check("类型是 ext4", d.volumes[0].fs === "ext4", d.volumes[0].fs);
  const names = d.volumes[0].root.map((e) => e.n);
  check("根目录有 hello.txt", names.includes("hello.txt"), names.join(","));
  check("根目录有 many/", names.includes("many"));
  const many = d.volumes[0].root.find((e) => e.n === "many");
  check("many 是目录", many && many.d === true);

  const sub = list("testdata/ext4.img", 0, "/many");
  check("htree 目录 400 个文件", sub.entries.length === 400, String(sub.entries.length));

  const body = read("testdata/ext4.img", 0, "/hello.txt", 4096);
  check("hello.txt 文本", body.ok && body.kind === "text", body.kind);
  check("内容是 hello, moonfs", body.data.trim() === "hello, moonfs", JSON.stringify(body.data));

  const big = read("testdata/ext4.img", 0, "/big.bin", 16);
  check("big.bin 300000 B", big.ok && big.size === 300000, String(big && big.size));
  // big.bin 的载荷是文本（"moonfs-ext4-fixture" 重复），按文本给是对的；
  // 未初始化段那个文件全是零，必须判成二进制。
  const unwritten = read("testdata/ext4.img", 0, "/unwritten.bin", 64);
  check("unwritten.bin 是二进制", unwritten.ok && unwritten.kind === "binary", unwritten.kind);

  const link = read("testdata/ext4.img", 0, "/link.txt", 64);
  check("快符号链接读出目标", link.ok && link.data === "target-of-link", JSON.stringify(link).slice(0, 80));
}

console.log("目录错误、限长预览与卷号");
{
  const bytes = fs.readFileSync(path.join(root, "testdata/synth-ntfs.img"));
  const missing = JSON.parse(moonfsList(bytes, 0, "/missing"));
  check("路径错误不会变成空目录", !missing.ok && missing.error.includes("/missing"));
  const notDir = JSON.parse(moonfsList(bytes, 0, "/hello.txt"));
  check("文件不能列成空目录", !notDir.ok && notDir.error.includes("not a directory"));
  check("目录不能作为文件读取", !JSON.parse(moonfsRead(bytes, 0, "/", 32)).ok);
  const invalid = JSON.parse(moonfsList(bytes, 0, "/bad\u0001name"));
  check("路径控制字符仍能通过 JSON 往返", !invalid.ok && invalid.error.includes("\u0001"));
  bytes[512 + 7 * 1024] = 0; // /big.bin 的记录损坏，索引项仍有效
  const fallback = JSON.parse(moonfsList(bytes, 0, "/"));
  check("NTFS 单项损坏时保留索引中的大小和其他文件", fallback.ok &&
    fallback.entries.some(e => e.n === "big.bin" && e.s === 1000 && e.issue) &&
    fallback.entries.some(e => e.n === "hello.txt" && e.s === 14 && e.issue === null));
  check("NTFS 单项损坏时 stat 有诊断", !JSON.parse(moonfsStat(bytes, 0, "/big.bin")).ok);
  check("NTFS 单项损坏后读取仍报错", !JSON.parse(moonfsRead(bytes, 0, "/big.bin", 8)).ok);
  bytes[512 + 5 * 1024] = 0; // 根目录记录签名错误
  check("根目录损坏有诊断", !JSON.parse(moonfsDescribe(bytes)).ok);

  const ext4 = fs.readFileSync(path.join(root, "testdata/ext4.img"));
  const empty = JSON.parse(moonfsList(ext4, 0, "/lost+found"));
  check("真正空目录返回空表", empty.ok && empty.entries.length === 0);
  const dirent = ext4.indexOf("big.bin") - 8;
  if (dirent < 0 || ext4.readUInt32LE(dirent) !== 13) throw new Error("ext4 fixture: missing inode 13");
  ext4.writeUInt32LE(4097, dirent); // 合法目录项指向卷范围之外的 inode
  const degraded = JSON.parse(moonfsList(ext4, 0, "/"));
  check("ext4 的 0 B 占位携带诊断，正常兄弟项无诊断", degraded.ok &&
    degraded.entries.some(e => e.n === "big.bin" && e.s === 0 && e.issue) &&
    degraded.entries.some(e => e.n === "hello.txt" && e.s === 14 && e.issue === null));
  check("ext4 读不到 inode 时 stat 有诊断", !JSON.parse(moonfsStat(ext4, 0, "/big.bin")).ok);
  check("ext4 单项损坏后读取仍报错", !JSON.parse(moonfsRead(ext4, 0, "/big.bin", 8)).ok);
  ext4.writeUInt32LE(13, dirent);
  const inode16 = ext4.readUInt32LE(4096 + 8) * 4096 + 15 * 256;
  ext4.writeUInt32LE(1, inode16 + 4);
  ext4.writeUInt32LE(1, inode16 + 0x6c);
  const preview = JSON.parse(moonfsRead(ext4, 0, "/sparse.bin", 8));
  check("4 GiB 以上的逻辑文件只读取 8 B", preview.ok && preview.size === 4294967297 &&
    preview.shown === 8 && preview.data === "00".repeat(8));
  const capped = JSON.parse(moonfsRead(ext4, 0, "/sparse.bin", 999999));
  check("预览上限为 64 KiB", capped.ok && capped.shown === 65536);
  ext4[1024 + 0x60] |= 0x10;
  const feature = JSON.parse(moonfsDescribe(ext4));
  check("保留不支持的特性名与位值", !feature.ok && feature.error.includes("META_BG 0x00000010"));

  const mbr = fs.readFileSync(path.join(root, "testdata/mixed-gpt.img"));
  mbr.fill(0, 0, 40 * 512);
  mbr.writeUInt16LE(0xAA55, 510);
  for (const [slot, type, start, count] of [[0, 0x83, 1, 39], [1, 7, 40, 45], [3, 0x83, 85, 32768]]) {
    const at = 446 + slot * 16;
    mbr[at + 4] = type;
    mbr.writeUInt32LE(start, at + 8);
    mbr.writeUInt32LE(count, at + 12);
  }
  const d = JSON.parse(moonfsDescribe(mbr));
  check("跳过未知分区和空槽后保留原分区号", d.ok && d.volumes.length === 2 &&
    d.volumes[0].i === 0 && d.volumes[0].partition === 1 && d.volumes[0].start === 40 &&
    d.volumes[1].i === 1 && d.volumes[1].partition === 3 && d.volumes[1].start === 85);
  check("卷号与 CLI 一致", JSON.parse(moonfsRead(mbr, 0, "/big.bin", 8)).size === 1000 &&
    JSON.parse(moonfsRead(mbr, 1, "/big.bin", 8)).size === 300000);
  check("分区槽号不能当卷号", !JSON.parse(moonfsList(mbr, 3, "/")).ok);
  mbr[40 * 512 + 512 + 5 * 1024] = 0;
  const damagedRoot = JSON.parse(moonfsDescribe(mbr));
  check("单卷根目录错误不影响其他卷", damagedRoot.ok && damagedRoot.volumes[0].root === null &&
    damagedRoot.volumes[0].root_error && damagedRoot.volumes[1].root.some(e => e.n === "unwritten.bin"));
  mbr[85 * 512 + 1024 + 0x60] |= 0x10;
  mbr[40 * 512 + 512 + 5 * 1024] = 0x46;
  const partial = JSON.parse(moonfsDescribe(mbr));
  check("不支持的分区保留诊断和其他卷", partial.ok && partial.volumes.length === 1 &&
    partial.volumes[0].partition === 1 && partial.warnings.some(w => w.includes("partition 3:") &&
      w.includes("META_BG")));
}

if (failed > 0) {
  console.log(`\n${failed} 项失败`);
  process.exit(1);
}
console.log("\n全部通过");
