// 统一入口。moonfsReady 返回实际后端名，所有读取均返回 JSON 字符串。
// 一次打开期间请将 Uint8Array 视为只读，复用数组写入其他内容前先 moonfsClose(bytes)。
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

  function toBase64(bytes) {
    if (typeof bytes.toBase64 === "function") return bytes.toBase64();
    let s = "";
    const chunk = 0x8000; // 一次展开 32K 个码元，再大就爆调用栈
    for (let i = 0; i < bytes.length; i += chunk) {
      s += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
    }
    return btoa(s);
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
    for (const name of ["open_b64", "describe_opened", "list_opened", "stat_opened", "read_opened"]) {
      if (typeof e[name] !== "function") throw new Error("wasm 缺少导出 " + name);
    }
    // 只保留不透明的 GC 引用，不保留大段 base64。显式关闭或键被回收后即可释放。
    const handles = new WeakMap();
    function open(bytes) {
      if (handles.has(bytes)) return handles.get(bytes);
      const handle = e.open_b64(toBase64(bytes));
      if (handle != null) handles.set(bytes, handle);
      return handle;
    }
    return {
      backend: "wasm-gc",
      describe: (b) => e.describe_opened(open(b)),
      list: (b, vol, path) => e.list_opened(open(b), vol, path),
      stat: (b, vol, path) => e.stat_opened(open(b), vol, path),
      read: (b, vol, path, max) => e.read_opened(open(b), vol, path, max),
      close: (b) => { handles.delete(b); },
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
    const { moonfsDescribe: describe, moonfsList: list, moonfsStat: stat, moonfsRead: read } = globalThis;
    if (![describe, list, stat, read].every((fn) => typeof fn === "function")) {
      throw new Error("api.js 未提供完整的读卷接口");
    }
    return { backend: "js", describe, list, stat, read, close() {} };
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
    globalThis.moonfsClose = api.close;
    globalThis.moonfsStat = (bytes, volume, path) =>
      validVolume(volume) ? api.stat(bytes, volume, path) : badVolume;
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
