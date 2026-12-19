// 统一入口：优先 wasm-gc，浏览器不支持时退回 js 后端。
//
// 两个后端的实现是同一份 `@core`（`web/core`），差别只在字节怎么过边界：
// js 直接把 `Uint8Array` 递进去，wasm-gc 只能递字符串，所以先 base64。
//
// 页面只认 `globalThis.moonfsDescribe / moonfsList / moonfsRead` 三个函数，
// 因此换后端不需要改页面。`moonfsReady` 解析为实际用上的后端名。
(function () {
  // 相对本脚本而不是相对页面：页面被放到别的路径下（比如嵌进一篇文章）
  // 时，用页面路径去 fetch 会 404。
  const SELF = (document.currentScript && document.currentScript.src) || location.href;
  // 发布时同步切换解析器与页面，避免浏览器复用旧版本接口。
  function asset(name) {
    const url = new URL(name, SELF);
    const version = new URL(SELF).searchParams.get("v");
    if (version) url.searchParams.set("v", version);
    return url.href;
  }
  const WASM_URL = asset("api.wasm");
  const JS_URL = asset("api.js");

  // 同一张镜像会被 describe / list / read 调很多次，每次重新编码 16 MB
  // 是纯浪费；以数组对象本身为键缓存。
  const encodings = new WeakMap();

  function toBase64(bytes) {
    if (encodings.has(bytes)) return encodings.get(bytes);
    let s = "";
    const chunk = 0x8000; // 一次展开 32K 个码元，再大就爆调用栈
    for (let i = 0; i < bytes.length; i += chunk) {
      s += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
    }
    const encoded = btoa(s);
    encodings.set(bytes, encoded);
    return encoded;
  }

  async function tryWasm() {
    const res = await fetch(WASM_URL);
    if (!res.ok) throw new Error("fetch " + WASM_URL + " -> " + res.status);
    const buf = await res.arrayBuffer();
    // 必须把 buffer 交给 instantiate：传已编译的 module 时 Chrome 不认第三个
    // 参数，会把 `_`（imported string constants）当成普通模块去找，报
    // "module is not an object or function"。
    const { instance } = await WebAssembly.instantiate(buf, {}, {
      builtins: ["js-string"],
      importedStringConstants: "_",
    });
    const e = instance.exports;
    for (const name of ["describe_b64", "list_b64", "read_b64"]) {
      if (typeof e[name] !== "function") throw new Error("wasm 缺少导出 " + name);
    }
    return {
      backend: "wasm-gc",
      describe: (b) => e.describe_b64(toBase64(b)),
      list: (b, vol, path) => e.list_b64(toBase64(b), vol, path),
      read: (b, vol, path, max) => e.read_b64(toBase64(b), vol, path, max),
    };
  }

  function loadScript(src) {
    return new Promise((resolve, reject) => {
      const s = document.createElement("script");
      s.src = src;
      s.onload = resolve;
      s.onerror = () => reject(new Error("加载 " + src + " 失败"));
      document.head.appendChild(s);
    });
  }

  async function tryJs() {
    await loadScript(JS_URL);
    // 保存原函数。下面会重新绑定全局名字，延迟查找会调用包装器自身。
    const { moonfsDescribe: describe, moonfsList: list, moonfsRead: read } = globalThis;
    if (![describe, list, read].every((fn) => typeof fn === "function")) {
      throw new Error("api.js 未提供完整的读卷接口");
    }
    return { backend: "js", describe, list, read };
  }

  // 在 WebAssembly 转换为 i32 前校验。否则 2^32、NaN 或小数可能变成卷 0。
  const badVolume = JSON.stringify({ ok: false, error: "invalid volume number" });
  function validVolume(n) {
    return Number.isInteger(n) && n >= 0 && n <= 0x7fffffff;
  }

  globalThis.moonfsReady = (async () => {
    let api;
    try {
      api = await tryWasm();
    } catch (err) {
      console.warn("[moonfs] wasm-gc 入口不可用，退回 js 后端：", err);
      api = await tryJs();
    }
    globalThis.moonfsBackend = api.backend;
    globalThis.moonfsDescribe = api.describe;
    globalThis.moonfsList = (bytes, volume, path) =>
      validVolume(volume) ? api.list(bytes, volume, path) : badVolume;
    globalThis.moonfsRead = (bytes, volume, path, max = 0) => {
      if (!validVolume(volume)) return badVolume;
      if (!Number.isInteger(max)) return JSON.stringify({ ok: false, error: "invalid preview length" });
      // 预览上限及非正值的默认长度由 web/core 统一决定。
      return api.read(bytes, volume, path, Math.min(0x7fffffff, Math.max(0, max)));
    };
    return api.backend;
  })();
})();
