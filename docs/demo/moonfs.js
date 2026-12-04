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
  const WASM_URL = new URL("api.wasm", SELF).href;
  const JS_URL = new URL("api.js", SELF).href;

  // 同一张镜像会被 describe / list / read 调很多次，每次重新编码 16 MB
  // 是纯浪费；以数组对象本身为键缓存。
  let cachedBytes = null;
  let cachedB64 = "";

  function toBase64(bytes) {
    if (cachedBytes === bytes && cachedB64) return cachedB64;
    let s = "";
    const chunk = 0x8000; // 一次展开 32K 个码元，再大就爆调用栈
    for (let i = 0; i < bytes.length; i += chunk) {
      s += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
    }
    cachedBytes = bytes;
    cachedB64 = btoa(s);
    return cachedB64;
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
    if (typeof globalThis.moonfsDescribe !== "function") {
      throw new Error("api.js 没有挂上 moonfsDescribe");
    }
    return {
      backend: "js",
      describe: (b) => globalThis.moonfsDescribe(b),
      list: (b, vol, path) => globalThis.moonfsList(b, vol, path),
      read: (b, vol, path, max) => globalThis.moonfsRead(b, vol, path, max),
    };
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
    globalThis.moonfsList = api.list;
    globalThis.moonfsRead = api.read;
    return api.backend;
  })();
})();
