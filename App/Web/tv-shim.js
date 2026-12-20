// Pyinsect TV: runs in the Pyinsect site before its own scripts (the app puts it in <head>).
// It connects the site to the Apple TV app:
//   - AI: models the app has in Core ML run natively instead of onnxruntime-web (wasm)
//   - photos: file inputs open the app's iCloud Photos picker
//   - text boxes and drop-downs: the TV keyboard and a TV list
//   - location: the Apple TV's location
//   - the remote: moving between buttons (focus mode) or a pointer (pointer mode)
// The app calls window.__tv.key/select/back/pointer/scrollAt/mode. Everything else goes to the
// app through same-origin requests to /__tv__/..., which the app answers itself.
(() => {
  "use strict";
  if (window.__tv) return;
  const BRIDGE = location.origin + "/__tv__/";
  const MAGIC = "PYTVNATIVE:";

  const bridge = async (path, options) => {
    const res = await fetch(BRIDGE + path, options);
    if (!res.ok) throw new Error((await res.text()) || `app error ${res.status}`);
    return res;
  };
  const ask = async (path, body) => (await bridge(path, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body || {}),
  })).json();

  // ---------- small message at the bottom of the screen ----------
  let toastEl = null, toastTimer = 0;
  function toast(text, ms = 4000) {
    if (!document.body) return;
    if (!toastEl) {
      toastEl = document.createElement("div");
      toastEl.className = "tv-toast";
      document.body.append(toastEl);
    }
    toastEl.textContent = text;
    toastEl.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { toastEl.hidden = true; }, ms);
  }

  // ---------- AI: native Core ML sessions ----------
  // The app answers the model downloads it has natively with "PYTVNATIVE:<name>" instead of the
  // ONNX file, so the bytes the site hands to InferenceSession.create say which native model to use.
  function nativeName(data) {
    try {
      const bytes = data instanceof Uint8Array ? data
        : ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength)
          : data instanceof ArrayBuffer ? new Uint8Array(data) : null;
      if (!bytes || bytes.length < MAGIC.length) return null;
      let text = "";
      for (let i = 0; i < Math.min(bytes.length, 64) && bytes[i] !== 0; i++) text += String.fromCharCode(bytes[i]);
      return text.startsWith(MAGIC) ? text.slice(MAGIC.length).trim() : null;
    } catch { return null; }
  }

  function base64ToFloats(text) {
    const bin = atob(text), bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return new Float32Array(bytes.buffer);
  }

  let realOrt;
  class NativeSession {
    constructor(name, info) {
      this.name = name;
      this.inputNames = info.inputs;
      this.outputNames = info.outputs;
    }
    async run(feeds) {
      const tensor = feeds[this.inputNames[0]] || feeds[Object.keys(feeds)[0]];
      const data = tensor.data instanceof Float32Array ? tensor.data : Float32Array.from(tensor.data);
      const body = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
      const res = await bridge(`run?model=${encodeURIComponent(this.name)}&dims=${tensor.dims.join(",")}`,
        { method: "POST", headers: { "Content-Type": "application/octet-stream" }, body });
      const out = await res.json(), result = {};
      for (const [key, value] of Object.entries(out)) {
        result[key] = new realOrt.Tensor("float32", base64ToFloats(value.data), value.dims);
      }
      return result;
    }
    async release() {}
  }

  function wrapOrt(ort) {
    if (!ort || !ort.InferenceSession || ort.InferenceSession.__tv) return ort;
    const session = ort.InferenceSession;
    const original = session.create.bind(session);
    const create = async (source, ...rest) => {
      let bytes = source;
      if (typeof source === "string") bytes = new Uint8Array(await (await fetch(source)).arrayBuffer());
      const name = nativeName(bytes);
      if (name) return new NativeSession(name, await (await bridge(`model?name=${encodeURIComponent(name)}`)).json());
      return original(bytes, ...rest);
    };
    try {
      session.create = create;
    } catch {
      Object.defineProperty(session, "create", { configurable: true, value: create });
    }
    session.__tv = true;
    return ort;
  }

  Object.defineProperty(window, "ort", {
    configurable: true, enumerable: true,
    get: () => realOrt,
    set: value => { realOrt = wrapOrt(value); },
  });

  // ---------- no camera on an Apple TV: the site then offers its photo inputs ----------
  try { Object.defineProperty(Navigator.prototype, "mediaDevices", { configurable: true, get: () => undefined }); } catch {}
  try { Object.defineProperty(navigator, "mediaDevices", { configurable: true, get: () => undefined }); } catch {}

  // ---------- location from the Apple TV ----------
  const geolocation = {
    getCurrentPosition(ok, bad, options) {
      ask("location", { timeout: (options && options.timeout) || 15000 }).then(r => {
        if (r.error) throw r;
        ok({ coords: { latitude: r.lat, longitude: r.lon, accuracy: r.accuracy, altitude: null,
          altitudeAccuracy: null, heading: null, speed: null }, timestamp: Date.now() });
      }).catch(e => {
        if (bad) bad({ code: e.code || 2, message: e.error || String(e.message || e),
          PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 });
      });
    },
    watchPosition(ok, bad, options) { this.getCurrentPosition(ok, bad, options); return 1; },
    clearWatch() {},
  };
  try { Object.defineProperty(Navigator.prototype, "geolocation", { configurable: true, get: () => geolocation }); } catch {}
  const permissions = navigator.permissions;
  const query = async desc => {
    const name = desc && desc.name;
    if (name === "geolocation") {
      const r = await ask("location-status");
      return { state: r.state, onchange: null, addEventListener() {}, removeEventListener() {} };
    }
    if (name === "camera" || name === "microphone") return { state: "denied", onchange: null, addEventListener() {}, removeEventListener() {} };
    if (permissions && permissions.query) return permissions.query.call(permissions, desc);
    throw new TypeError("unsupported permission");
  };
  try { Object.defineProperty(Navigator.prototype, "permissions", { configurable: true, get: () => ({ query }) }); } catch {}

  // ---------- links that open a new window: open them here ----------
  window.open = url => { if (url) location.href = new URL(url, location.href).href; return window; };

  // ---------- pointer capture throws for the pointer events this file makes ----------
  for (const name of ["setPointerCapture", "releasePointerCapture"]) {
    const original = Element.prototype[name];
    if (original) Element.prototype[name] = function (id) { try { return original.call(this, id); } catch {} };
  }

  // ---------- photos: file inputs open the app's iCloud Photos picker ----------
  let picking = false;
  async function pickInto(input) {
    if (picking) return;
    picking = true;
    try {
      const list = await ask("pick", { multiple: !!input.multiple, accept: input.accept || "" });
      if (!list.length) return;
      const files = [];
      for (const photo of list) {
        const blob = await (await bridge(`photo?id=${encodeURIComponent(photo.id)}`)).blob();
        files.push(new File([blob], photo.name, { type: photo.type, lastModified: photo.lastModified || Date.now() }));
      }
      setFiles(input, files);
    } catch (e) {
      console.error(e);
      toast(`Couldn't open your photos: ${e.message}`);
    } finally {
      picking = false;
    }
  }

  function setFiles(input, files) {
    let done = false;
    try {
      const transfer = new DataTransfer();
      for (const f of files) transfer.items.add(f);
      input.files = transfer.files;
      done = input.files && input.files.length === files.length;
    } catch {}
    if (!done) {
      const list = Object.assign(files.slice(), { item: i => files[i] || null });
      Object.defineProperty(input, "files", { configurable: true, get: () => list });
    }
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
    if (!done) delete input.files;
  }

  const realClick = HTMLInputElement.prototype.click;
  HTMLInputElement.prototype.click = function () {
    if (this.type === "file") { pickInto(this); return; }
    return realClick.call(this);
  };
  if (HTMLInputElement.prototype.showPicker) {
    const realShowPicker = HTMLInputElement.prototype.showPicker;
    HTMLInputElement.prototype.showPicker = function () {
      if (this.type === "file") { pickInto(this); return; }
      return realShowPicker.call(this);
    };
  }
  const fileInputOf = target => {
    if (!target || !target.closest) return null;
    const input = target.closest("input[type=file]");
    if (input) return input;
    const label = target.closest("label");
    return label && label.control && label.control.type === "file" ? label.control : null;
  };
  document.addEventListener("click", e => {
    const input = fileInputOf(e.target);
    if (!input) return;
    e.preventDefault();
    e.stopPropagation();
    pickInto(input);
  }, true);

  // ---------- text boxes and drop-downs ----------
  const TEXT_TYPES = new Set(["", "text", "search", "email", "password", "number", "tel", "url"]);
  const isText = el => el && (el.tagName === "TEXTAREA" || el.isContentEditable
    || (el.tagName === "INPUT" && TEXT_TYPES.has((el.getAttribute("type") || "").toLowerCase())));

  function labelOf(el) {
    const text = el.getAttribute("aria-label")
      || (el.labels && el.labels[0] && el.labels[0].textContent)
      || el.placeholder || el.title || el.name || "";
    return text.replace(/\s+/g, " ").trim();
  }

  async function editText(el) {
    if (el.disabled || el.readOnly) return;
    const r = await ask("text", {
      value: el.isContentEditable ? el.textContent : el.value || "",
      type: el.type || "text", label: labelOf(el), placeholder: el.placeholder || "",
      multiline: el.tagName === "TEXTAREA",
    });
    if (r.cancel) return;
    el.focus({ preventScroll: true });
    if (el.isContentEditable) {
      el.textContent = r.value;
    } else {
      const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      Object.getOwnPropertyDescriptor(proto, "value").set.call(el, r.value);
    }
    el.dispatchEvent(new Event("input", { bubbles: true }));
    el.dispatchEvent(new Event("change", { bubbles: true }));
  }

  async function choose(select) {
    if (select.disabled) return;
    const options = [...select.options];
    const r = await ask("choose", { title: labelOf(select), options: options.map(o => o.textContent.trim()),
      selected: select.selectedIndex });
    if (r.index == null || r.index < 0 || r.index === select.selectedIndex) return;
    select.selectedIndex = r.index;
    select.dispatchEvent(new Event("input", { bubbles: true }));
    select.dispatchEvent(new Event("change", { bubbles: true }));
  }

  function nudgeRange(input, direction) {
    const min = Number(input.min || 0), max = Number(input.max || 100);
    const step = Number(input.step) > 0 ? Math.max(Number(input.step), (max - min) / 20) : (max - min) / 20;
    const value = Math.min(max, Math.max(min, Number(input.value) + direction * step));
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(input, String(value));
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.dispatchEvent(new Event("change", { bubbles: true }));
  }

  function setRangeAt(input, x) {
    const rect = input.getBoundingClientRect();
    const min = Number(input.min || 0), max = Number(input.max || 100);
    const share = Math.min(1, Math.max(0, (x - rect.left) / rect.width));
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set.call(input, String(min + share * (max - min)));
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }

  // ---------- making taps ----------
  function fire(target, type, x, y, extra = {}) {
    const init = { bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y,
      screenX: x, screenY: y, button: 0, ...extra };
    let event;
    if (type.startsWith("pointer") && window.PointerEvent) {
      event = new PointerEvent(type, { pointerId: 1, pointerType: "mouse", isPrimary: true, width: 1, height: 1, ...init });
    } else {
      event = new MouseEvent(type, init);
    }
    target.dispatchEvent(event);
    return event;
  }

  // What a tap on `el` does, after pointerdown/up: open the keyboard, a list, the photo picker, or click.
  function activate(el, x, y) {
    if (isText(el)) { editText(el); return; }
    if (el.tagName === "SELECT") { choose(el); return; }
    const fileInput = fileInputOf(el);
    if (fileInput) { pickInto(fileInput); return; }
    const link = el.closest && el.closest("a[href]");
    if (link && link.target && link.target !== "_self") {
      location.href = link.href;
      return;
    }
    fire(el, "click", x, y, { detail: 1 });
  }

  function tap(el) {
    const r = el.getBoundingClientRect();
    const x = r.left + r.width / 2, y = r.top + r.height / 2;
    const down = fire(el, "pointerdown", x, y, { buttons: 1 });
    if (!down.defaultPrevented) fire(el, "mousedown", x, y, { buttons: 1 });
    fire(el, "pointerup", x, y, { buttons: 0 });
    fire(el, "mouseup", x, y, { buttons: 0 });
    activate(el, x, y);
  }

  // ---------- focus mode: moving between buttons with the remote ----------
  // Elements that get click listeners in code are focusable too.
  const clickTypes = new Set(["click", "pointerdown", "pointerup", "mousedown", "mouseup", "touchstart", "touchend"]);
  const realAdd = EventTarget.prototype.addEventListener;
  EventTarget.prototype.addEventListener = function (type, ...rest) {
    if (clickTypes.has(type) && this instanceof Element) this.__tvClick = true;
    if ((type === "keydown" || type === "keyup") && this instanceof Element && this !== document.body) this.__tvKeys = true;
    return realAdd.call(this, type, ...rest);
  };
  for (const prop of ["onclick", "onpointerdown", "onmousedown"]) {
    const desc = Object.getOwnPropertyDescriptor(HTMLElement.prototype, prop);
    if (!desc || !desc.set) continue;
    Object.defineProperty(HTMLElement.prototype, prop, {
      configurable: true, enumerable: desc.enumerable, get: desc.get,
      set(value) { if (value) this.__tvClick = true; desc.set.call(this, value); },
    });
  }

  const FOCUSABLE = "a[href], button, input:not([type=hidden]), select, textarea, summary, [onclick], "
    + "[role=button], [role=link], [role=tab], [role=menuitem], [role=option], [role=checkbox], [role=switch], "
    + "[role=radio], [tabindex]:not([tabindex='-1']), label[for], [contenteditable=''], [contenteditable=true]";

  let current = null, lastRect = null, mode = "focus", ownFocus = false;

  function visible(el) {
    if (!el.isConnected || el.closest("[hidden], [inert], [aria-hidden=true]")) return false;
    if (el.disabled && el.tagName !== "INPUT") return false;
    const r = el.getBoundingClientRect();
    if (r.width < 4 || r.height < 4) return false;
    const style = getComputedStyle(el);
    return style.visibility !== "hidden" && style.display !== "none" && Number(style.opacity) > 0.05
      && style.pointerEvents !== "none";
  }

  // An open dialog or overlay that covers most of the screen: only its buttons count.
  function modalRoot() {
    const hit = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    for (let el = hit; el && el !== document.body && el !== document.documentElement; el = el.parentElement) {
      const style = getComputedStyle(el);
      if (style.position === "fixed" || el.tagName === "DIALOG") {
        const r = el.getBoundingClientRect();
        if (r.width * r.height >= innerWidth * innerHeight * 0.5) return el;
      }
    }
    return null;
  }

  function candidates() {
    const root = modalRoot() || document;
    const found = new Set(root.querySelectorAll(FOCUSABLE));
    for (const el of root.querySelectorAll("*")) if (el.__tvClick) found.add(el);
    const big = innerWidth * innerHeight * 0.5;
    const list = [...found].filter(el => {
      if (el === document.body || el === document.documentElement) return false;
      if (el.tagName === "LABEL" && el.control && el.control.type !== "file" && visible(el.control)) return false;
      if (el.tagName === "INPUT" && el.type === "file" && !visible(el)) return false;
      if (!visible(el)) return false;
      if (el.__tvClick && !el.matches(FOCUSABLE)) {
        const r = el.getBoundingClientRect();
        if (r.width * r.height > big) return false;
      }
      return true;
    });
    // Prefer the innermost: a clickable box that holds other buttons isn't a button itself.
    return list.filter(el => !list.some(other => other !== el && el.contains(other) && !el.matches("a[href], button, label")))
      .filter(el => {
        // Covered by something else (an overlay)? Only checkable on screen.
        const r = el.getBoundingClientRect();
        const x = r.left + r.width / 2, y = r.top + r.height / 2;
        if (x < 0 || y < 0 || x > innerWidth || y > innerHeight) return true;
        const hit = document.elementFromPoint(x, y);
        if (!hit || hit === el || el.contains(hit) || hit.contains(el) || (hit.closest && hit.closest("label") === el)) return true;
        // Under a fixed bar (like the tab bar) it's only hidden until the page scrolls.
        return isFixed(hit) && !isFixed(el);
      });
  }

  const labelText = el => (el.getAttribute("aria-label") || el.textContent || "").replace(/\s+/g, " ").trim();

  // The button you were on before a dialog opened, to come back to when it closes.
  let beforeDialog = null;

  function setCurrent(el, scroll = true) {
    if (current) current.classList.remove("tv-focus");
    if (el && current && current.isConnected) {
      const dialog = modalRoot();
      if (dialog && dialog.contains(el) && !dialog.contains(current)) beforeDialog = current;
    }
    current = el;
    if (!el) return;
    el.classList.add("tv-focus");
    ownFocus = true;
    try { el.focus({ preventScroll: true }); } catch {}
    ownFocus = false;
    if (scroll) {
      const r = el.getBoundingClientRect();
      const margin = isFixed(el) ? 0 : 110;   // room for the tab bar at the bottom
      if (r.top < margin || r.bottom > innerHeight - margin || r.left < 0 || r.right > innerWidth) {
        el.scrollIntoView({ block: r.height > innerHeight - 2 * margin ? "start" : "center", inline: "nearest" });
      }
    }
    lastRect = el.getBoundingClientRect();
  }

  function firstOnScreen(list) {
    const shown = list.filter(onScreen);
    const page = shown.filter(el => !isFixed(el) && !el.closest("header"));
    const pool = page.length ? page : shown.length ? shown : list;
    pool.sort((a, b) => {
      const ra = a.getBoundingClientRect(), rb = b.getBoundingClientRect();
      return (ra.top - rb.top) * 2 + (ra.left - rb.left) * 0.5;
    });
    return pool[0] || null;
  }

  function pick(from, dir, list) {
    const fx = from.left + from.width / 2, fy = from.top + from.height / 2;
    let best = null, bestScore = Infinity;
    for (const el of list) {
      if (el === current) continue;
      const r = el.getBoundingClientRect();
      const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
      let main, cross;
      if (dir === "down") {
        if (cy <= fy + 2 || r.bottom <= from.bottom - 2) continue;
        main = Math.max(0, r.top - from.bottom);
        cross = Math.max(0, r.left - from.right, from.left - r.right);
      } else if (dir === "up") {
        if (cy >= fy - 2 || r.top >= from.top + 2) continue;
        main = Math.max(0, from.top - r.bottom);
        cross = Math.max(0, r.left - from.right, from.left - r.right);
      } else if (dir === "right") {
        if (cx <= fx + 2 || r.right <= from.right - 2) continue;
        main = Math.max(0, r.left - from.right);
        cross = Math.max(0, r.top - from.bottom, from.top - r.bottom);
      } else {
        if (cx >= fx - 2 || r.left >= from.left + 2) continue;
        main = Math.max(0, from.left - r.right);
        cross = Math.max(0, r.top - from.bottom, from.top - r.bottom);
      }
      const centerOffset = dir === "up" || dir === "down" ? Math.abs(cx - fx) : Math.abs(cy - fy);
      const score = main + cross * 3 + centerOffset * 0.15;
      if (score < bestScore) { bestScore = score; best = el; }
    }
    return best;
  }

  function scrollableFrom(el, vertical) {
    for (let node = el; node && node !== document.body; node = node.parentElement) {
      const style = getComputedStyle(node);
      const overflow = vertical ? style.overflowY : style.overflowX;
      const room = vertical ? node.scrollHeight - node.clientHeight : node.scrollWidth - node.clientWidth;
      if (room > 4 && /(auto|scroll)/.test(overflow)) return node;
    }
    return null;
  }

  function scrollBy(target, dx, dy) {
    const node = target && scrollableFrom(target, dy !== 0);
    if (node) {
      const before = node.scrollTop + node.scrollLeft;
      node.scrollBy(dx, dy);
      if (node.scrollTop + node.scrollLeft !== before) return true;
    }
    const before = scrollX + scrollY;
    window.scrollBy(dx, dy);
    return scrollX + scrollY !== before;
  }

  // Fixed bars (the tab bar at the bottom, sticky headers) stay on screen while the page scrolls.
  function isFixed(el) {
    for (let node = el; node && node !== document.body; node = node.parentElement) {
      const position = getComputedStyle(node).position;
      if (position === "fixed" || position === "sticky") return true;
    }
    return false;
  }

  function onScreen(el) {
    const r = el.getBoundingClientRect();
    return r.bottom > 0 && r.top < innerHeight && r.right > 0 && r.left < innerWidth;
  }

  function key(dir) {
    if (mode !== "focus") return;
    if (current && current.tagName === "INPUT" && current.type === "range" && (dir === "left" || dir === "right")) {
      nudgeRange(current, dir === "left" ? -1 : 1);
      return;
    }
    if (current && current.isConnected && current.__tvKeys) {
      const name = { up: "ArrowUp", down: "ArrowDown", left: "ArrowLeft", right: "ArrowRight" }[dir];
      const code = { up: 38, down: 40, left: 37, right: 39 }[dir];
      const press = new KeyboardEvent("keydown", { key: name, code: name, keyCode: code, which: code, bubbles: true, cancelable: true });
      current.dispatchEvent(press);
      current.dispatchEvent(new KeyboardEvent("keyup", { key: name, code: name, keyCode: code, which: code, bubbles: true }));
      if (press.defaultPrevented) return;   // it used the key (like moving the crop box)
    }
    const list = candidates();
    if (!current || !current.isConnected || !list.includes(current)) {
      const near = lastRect ? pick(lastRect, dir, list) : null;
      setCurrent(near || firstOnScreen(list));
      return;
    }
    const from = current.getBoundingClientRect();
    const inBar = isFixed(current);
    // From the page, move within the page; the fixed bars come after its end.
    const next = pick(from, dir, inBar ? list : list.filter(el => !isFixed(el)));
    const r = next && next.getBoundingClientRect();
    const far = r && (dir === "down" ? r.top > innerHeight * 1.5 : dir === "up" ? r.bottom < -innerHeight * 0.5 : false);
    if (next && !far) { setCurrent(next); return; }
    // Nothing near that way: scroll a bit (long text), and only then the next button or a fixed bar.
    const amount = innerHeight * 0.6;
    const moved = scrollBy(current, dir === "left" ? -innerWidth * 0.6 : dir === "right" ? innerWidth * 0.6 : 0,
      dir === "up" ? -amount : dir === "down" ? amount : 0);
    if (moved) return;
    const target = next || (!inBar && pick(from, dir, list.filter(isFixed)));
    if (target) setCurrent(target);
  }

  function select() {
    if (mode !== "focus") return;
    if (!current || !current.isConnected || !visible(current) || !onScreen(current)) {
      setCurrent(firstOnScreen(candidates()));
      return;
    }
    tap(current);
  }

  // Menu on the remote: close what's open, or go back a page. "0" = nothing to go back to (the app exits).
  function back() {
    const before = modalRoot(), hash = location.hash;
    const esc = new KeyboardEvent("keydown", { key: "Escape", code: "Escape", keyCode: 27, which: 27, bubbles: true, cancelable: true });
    (document.activeElement || document.body).dispatchEvent(esc);
    if (esc.defaultPrevented || modalRoot() !== before || location.hash !== hash) return "1";
    if (before) {
      const close = [...before.querySelectorAll("[aria-label*='close' i], [aria-label*='back' i], [title*='close' i], .close, .back, [data-close]")]
        .find(visible);
      if (close) { tap(close); return "1"; }
    }
    const page = location.hash.replace(/^#/, "");
    if (page && page !== "home" && history.length > 1) { history.back(); return "1"; }
    if (page && page !== "home") { location.hash = "home"; return "1"; }
    return "0";
  }

  // ---------- pointer mode ----------
  let down = null, lastX = 0, lastY = 0;
  function pointer(kind, fx, fy) {
    const x = fx * innerWidth, y = fy * innerHeight;
    const hit = document.elementFromPoint(x, y) || document.body;
    const moved = { movementX: x - lastX, movementY: y - lastY };
    if (kind === "down") {
      down = hit;
      const event = fire(hit, "pointerdown", x, y, { buttons: 1 });
      if (!event.defaultPrevented) fire(hit, "mousedown", x, y, { buttons: 1 });
      if (hit.tagName === "INPUT" && hit.type === "range") setRangeAt(hit, x);
    } else if (kind === "move") {
      const target = down || hit;
      fire(target, "pointermove", x, y, { buttons: down ? 1 : 0, ...moved });
      fire(target, "mousemove", x, y, { buttons: down ? 1 : 0, ...moved });
      if (down && down.tagName === "INPUT" && down.type === "range") setRangeAt(down, x);
    } else if (kind === "up") {
      const target = down || hit;
      fire(target, "pointerup", x, y, { buttons: 0 });
      fire(target, "mouseup", x, y, { buttons: 0 });
      const dragged = Math.hypot(x - downX, y - downY) > 24;
      if (down && !dragged && (hit === down || down.contains(hit) || hit.contains(down))) activate(hit, x, y);
      if (down && down.tagName === "INPUT" && down.type === "range") down.dispatchEvent(new Event("change", { bubbles: true }));
      down = null;
    }
    if (kind === "down") { downX = x; downY = y; }
    lastX = x; lastY = y;
  }
  let downX = 0, downY = 0;

  function scrollAt(fx, fy, dx, dy) {
    const hit = document.elementFromPoint(fx * innerWidth, fy * innerHeight);
    scrollBy(hit, dx, dy);
  }

  function setMode(next) {
    mode = next;
    document.documentElement.classList.toggle("tv-pointer", mode === "pointer");
    if (mode === "pointer" && current) current.classList.remove("tv-focus");
    if (mode === "focus" && current && current.isConnected) current.classList.add("tv-focus");
  }

  // A new screen: start on its first button.
  function autoFocus() {
    if (mode !== "focus") return;
    setTimeout(() => {
      if (current && current.isConnected && visible(current)) return;
      setCurrent(firstOnScreen(candidates()), false);
    }, 350);
  }
  // The site moves focus itself sometimes (to "Next", "Go to the home screen"): follow it.
  document.addEventListener("focusin", e => {
    const target = e.target;
    if (ownFocus || mode !== "focus" || target === current || !(target instanceof Element)) return;
    if (target === document.body || target === document.documentElement || !visible(target)) return;
    setCurrent(target, false);
  });
  window.addEventListener("hashchange", autoFocus);
  window.addEventListener("load", autoFocus);
  // Screens that open without a new address (dialogs, steps): when the button we're on disappears,
  // move to the new screen's first button.
  // Browser tips that don't fit an Apple TV, reworded.
  const TV_WORDING = [
    [/To change your answer later, tap the 🔒 next to the web address and allow Camera and Location\./,
      "To change your answer later, allow Location for Pyinsect in the Apple TV's Settings › Apps."],
  ];
  function fixWording() {
    const box = document.getElementById("permsMsg");
    if (!box) return;
    for (const [pattern, text] of TV_WORDING) {
      if (pattern.test(box.textContent)) box.textContent = box.textContent.replace(pattern, text);
    }
  }

  let watchTimer = 0;
  const watcher = new MutationObserver(() => {
    clearTimeout(watchTimer);
    watchTimer = setTimeout(() => {
      fixWording();
      if (mode !== "focus") return;
      if (current && !current.classList.contains("tv-focus") && current.isConnected) current.classList.add("tv-focus");
      const list = candidates();
      if (current && current.isConnected && visible(current) && list.includes(current)) return;
      if (beforeDialog && !modalRoot()) {
        // The same button, or (if the page redrew it) one with the same label.
        const label = labelText(beforeDialog);
        const back = list.includes(beforeDialog) ? beforeDialog : list.find(el => labelText(el) === label);
        beforeDialog = null;
        if (back) { setCurrent(back); return; }
      }
      setCurrent(firstOnScreen(list), false);
    }, 250);
  });
  document.addEventListener("DOMContentLoaded", () => {
    watcher.observe(document.body, { subtree: true, childList: true, attributes: true,
      attributeFilter: ["hidden", "class", "style", "open", "aria-hidden", "disabled"] });
  });

  // Small state report for the app's self-test (simulator screenshots).
  function state() {
    return JSON.stringify({
      hash: location.hash, title: document.title, ort: !!realOrt,
      focused: current ? (current.textContent || current.getAttribute("aria-label") || current.tagName).trim().slice(0, 60) : null,
      buttons: candidates().length,
    });
  }

  // The buttons the remote can reach right now (for the self-test).
  const list = () => JSON.stringify(candidates().map(el =>
    (el.getAttribute("aria-label") || el.textContent || el.id || el.tagName).replace(/\s+/g, " ").trim().slice(0, 40)));

  window.__tv = { key, select, back, pointer, scrollAt, mode: setMode, toast, state, list, version: 1 };
  document.addEventListener("DOMContentLoaded", () => {
    document.documentElement.classList.add("tv");
    if (window.ort && !realOrt) realOrt = wrapOrt(window.ort);
  });
})();
