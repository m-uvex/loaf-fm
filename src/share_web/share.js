"use strict";

const storage = {
  get(key, fallback) {
    try {
      return localStorage.getItem("loaf-share-" + key) || fallback;
    } catch (e) {
      return fallback;
    }
  },
  set(key, value) {
    try {
      localStorage.setItem("loaf-share-" + key, value);
    } catch (e) {
      /* storage unavailable */
    }
  },
};

const themeOrder = ["auto", "light", "dark"];
const themeIcons = { auto: "ph-circle-half", light: "ph-sun", dark: "ph-moon" };
const darkQuery = window.matchMedia("(prefers-color-scheme: dark)");
let themeMode = storage.get("theme", "auto");

function applyTheme() {
  const dark = themeMode === "dark" || (themeMode === "auto" && darkQuery.matches);
  document.documentElement.dataset.theme = dark ? "dark" : "light";
  const i = document.querySelector("#themeButton i");
  if (i) i.className = "ph " + themeIcons[themeMode];
}

applyTheme();
darkQuery.addEventListener("change", applyTheme);

const kindIcons = {
  folder: "ph-folder",
  image: "ph-image",
  video: "ph-film-strip",
  audio: "ph-music-notes",
  pdf: "ph-file-pdf",
  text: "ph-file-text",
  archive: "ph-file-zip",
  other: "ph-file",
};

const textExt = /\.(txt|md|markdown|rs|py|js|ts|tsx|jsx|css|html?|xml|json|qml|c|h|cpp|hpp|go|java|kt|sh|toml|ya?ml|ini|conf|cfg|log|csv|nix|lua|rb|php|sql|srt|vtt)$/i;
const archiveExt = /\.(zip|7z|rar|tar|gz|tgz|xz|zst|bz2)$/i;
const thumbLimit = 30 * 1024 * 1024;
const textLimit = 2 * 1024 * 1024;
const textShownLines = 20000;

const state = {
  info: null,
  path: "",
  entries: [],
  visible: [],
  selected: new Set(),
  lastClicked: -1,
  sort: storage.get("sort", "name"),
  view: storage.get("view", "list"),
  filter: "",
  format: "zip",
  animateNext: false,
  viewerIndex: -1,
  viewerCleanup: null,
};

const el = {};

function $(id) {
  return document.getElementById(id);
}

function kindOf(entry) {
  if (entry.dir) return "folder";
  const mime = entry.mime || "";
  if (mime.startsWith("image/")) return "image";
  if (mime.startsWith("video/")) return "video";
  if (mime.startsWith("audio/")) return "audio";
  if (mime === "application/pdf") return "pdf";
  if (archiveExt.test(entry.name)) return "archive";
  if (textExt.test(entry.name) || mime.startsWith("text/")) return "text";
  return "other";
}

function isPreviewable(entry) {
  const kind = kindOf(entry);
  if (kind === "text") return entry.size <= textLimit;
  return ["image", "video", "audio", "pdf"].includes(kind);
}

function formatSize(bytes) {
  if (!bytes) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  const i = Math.min(Math.floor(Math.log(bytes) / Math.log(1024)), units.length - 1);
  const value = bytes / Math.pow(1024, i);
  return (i === 0 ? value : value.toFixed(value < 10 ? 1 : 0)) + " " + units[i];
}

function formatTime(secs) {
  if (!isFinite(secs)) return "0:00";
  const s = Math.floor(secs % 60);
  const m = Math.floor(secs / 60) % 60;
  const h = Math.floor(secs / 3600);
  const mm = h ? String(m).padStart(2, "0") : String(m);
  return (h ? h + ":" : "") + mm + ":" + String(s).padStart(2, "0");
}

const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: "medium" });

function formatDate(secs) {
  return secs ? dateFormat.format(new Date(secs * 1000)) : "";
}

function joinPath(base, name) {
  return base ? base + "/" + name : name;
}

function encodePath(rel) {
  return rel.split("/").filter(Boolean).map(encodeURIComponent).join("/");
}

function rawUrl(rel) {
  return "raw/" + encodePath(rel);
}

function dlUrl(rel) {
  return "dl/" + encodePath(rel);
}

function node(tag, className, text) {
  const n = document.createElement(tag);
  if (className) n.className = className;
  if (text !== undefined) n.textContent = text;
  return n;
}

function icon(name, weight) {
  return node("i", (weight || "ph") + " " + name);
}

function iconButton(name, label, className) {
  const b = node("button", "icon-button" + (className ? " " + className : ""));
  b.type = "button";
  b.setAttribute("aria-label", label);
  b.title = label;
  b.append(icon(name, name.startsWith("ph-play") || name.startsWith("ph-pause") ? "ph-fill" : "ph"));
  return b;
}

async function api(path) {
  const res = await fetch(path, { cache: "no-store", credentials: "same-origin" });
  if (res.status === 401) {
    showLock();
    throw new Error("locked");
  }
  if (!res.ok) throw new Error(await res.text());
  return res.json();
}

function triggerDownload(url) {
  const a = node("a");
  a.href = url;
  a.download = "";
  document.body.appendChild(a);
  a.click();
  a.remove();
}

/* Toast */

let toastTimer = 0;

function toast(text, busy) {
  clearTimeout(toastTimer);
  el.toastText.textContent = text;
  el.toastSpinner.hidden = !busy;
  el.toast.hidden = false;
  if (!busy) toastTimer = setTimeout(() => (el.toast.hidden = true), 2600);
}

/* Boot */

async function boot() {
  for (const id of [
    "shareTitle", "shareMeta", "themeButton", "downloadAllButton", "lockCard", "lockForm",
    "lockInput", "lockError", "browser", "crumbs", "searchInput", "fileList", "emptyState",
    "emptyText", "archiveCard", "archiveName", "archiveSize", "archiveDownload", "expiryText",
    "selectionBar", "clearSelection", "selectionCount", "downloadSelected", "packSelected",
    "packLabel", "packFormatButton", "formatMenu", "rowMenu", "viewer", "viewerClose",
    "viewerName", "viewerMeta", "viewerOpen", "viewerDownload", "viewerStage", "viewerPrev",
    "viewerNext", "toast", "toastText", "toastSpinner",
  ]) {
    el[id] = $(id);
  }
  applyTheme();
  bindEvents();

  try {
    state.info = await api("api/info");
  } catch (e) {
    el.shareMeta.textContent = e.message.startsWith("Too many") ? e.message : "This share is no longer available";
    return;
  }
  const info = state.info;
  state.format = info.archiveFormat || "zip";
  updatePackLabel();
  document.title = info.title + " · Loaf";
  el.shareTitle.textContent = info.title;
  el.shareMeta.textContent = formatSize(info.totalSize);
  startExpiryClock();

  if (info.locked) {
    showLock();
    return;
  }
  showContent();
}

function showLock() {
  el.browser.hidden = true;
  el.archiveCard.hidden = true;
  el.downloadAllButton.hidden = true;
  el.lockCard.hidden = false;
  el.lockInput.focus();
}

function showContent() {
  el.lockCard.hidden = true;
  el.downloadAllButton.hidden = false;
  if (state.info.isArchive) {
    el.archiveCard.hidden = false;
    el.archiveName.textContent = state.info.title;
    el.archiveSize.textContent = formatSize(state.info.totalSize) + " archive";
    return;
  }
  el.browser.hidden = false;
  routeFromHash();
}

function startExpiryClock() {
  const info = state.info;
  if (!info.expiresAt) {
    el.expiryText.textContent = "Available while the sender is online";
    return;
  }
  const skew = info.now * 1000 - Date.now();
  const tick = () => {
    const left = Math.max(0, info.expiresAt * 1000 - (Date.now() + skew));
    const h = Math.floor(left / 3600000);
    const m = Math.floor((left % 3600000) / 60000);
    el.expiryText.textContent = left === 0 ? "Expired" : "Expires in " + (h ? h + "h " : "") + m + "m";
  };
  tick();
  setInterval(tick, 30000);
}

/* Routing. The hash holds the folder and, optionally, the file open in the viewer. */

function parseHash() {
  const raw = location.hash.replace(/^#\/?/, "");
  const [pathPart, query] = raw.split("?");
  let path = "";
  let view = "";
  try {
    path = decodeURIComponent(pathPart || "");
    view = new URLSearchParams(query || "").get("v") || "";
  } catch (e) {
    /* malformed hash */
  }
  return { path, view };
}

function buildHash(path, view) {
  let hash = "#/" + encodeURIComponent(path).replace(/%2F/g, "/");
  if (view) hash += "?v=" + encodeURIComponent(view);
  return hash;
}

function setHash(path, view, replace) {
  const hash = buildHash(path, view);
  if (location.hash === hash) return false;
  if (replace) history.replaceState(null, "", hash);
  else history.pushState(null, "", hash);
  return true;
}

function go(path) {
  if (setHash(path, "")) routeFromHash();
  else navigate(path);
}

async function routeFromHash() {
  const { path, view } = parseHash();
  if (path !== state.path || !state.entries.length) await navigate(path);
  if (view) {
    const i = state.visible.findIndex((e) => e.name === view);
    if (i >= 0 && isPreviewable(state.visible[i])) {
      if (state.viewerIndex !== i) openViewer(i, 0, true);
      return;
    }
  }
  if (!el.viewer.hidden) closeViewer(true);
}

async function navigate(path) {
  state.path = path;
  state.selected.clear();
  state.lastClicked = -1;
  el.searchInput.value = "";
  state.filter = "";
  renderCrumbs();
  try {
    const data = await api("api/list?path=" + encodeURIComponent(path));
    state.entries = data.entries;
  } catch (e) {
    if (e.message === "locked") return;
    state.entries = [];
    toast("Couldn't open this folder");
  }
  state.animateNext = true;
  render();
}

function renderCrumbs() {
  el.crumbs.replaceChildren();
  const parts = state.path.split("/").filter(Boolean);
  const home = node("button", "crumb");
  home.type = "button";
  home.append(icon("ph-house"), node("span", "", state.info.rootIsDir ? state.info.title : "Shared"));
  home.addEventListener("click", () => go(""));
  el.crumbs.append(home);
  parts.forEach((part, i) => {
    el.crumbs.append(icon("ph-caret-right crumb-sep"));
    const b = node("button", "crumb");
    b.type = "button";
    b.append(node("span", "", part));
    const target = parts.slice(0, i + 1).join("/");
    b.addEventListener("click", () => go(target));
    el.crumbs.append(b);
  });
  el.crumbs.lastElementChild.classList.add("current");
}

/* Rendering */

function sortedEntries() {
  const q = state.filter.toLowerCase();
  const list = state.entries.filter((e) => !q || e.name.toLowerCase().includes(q));
  const collator = new Intl.Collator(undefined, { numeric: true, sensitivity: "base" });
  list.sort((a, b) => {
    if (a.dir !== b.dir) return a.dir ? -1 : 1;
    if (state.sort === "size") return (b.dir ? b.children - a.children : b.size - a.size) || collator.compare(a.name, b.name);
    if (state.sort === "mtime") return b.mtime - a.mtime || collator.compare(a.name, b.name);
    return collator.compare(a.name, b.name);
  });
  return list;
}

function subText(entry) {
  if (entry.dir) return entry.children + (entry.children === 1 ? " item" : " items");
  return formatSize(entry.size) + " · " + formatDate(entry.mtime);
}

function fileIcon(entry) {
  const kind = kindOf(entry);
  const box = node("span", "file-icon kind-" + kind);
  if (kind === "image" && entry.size <= thumbLimit) {
    const img = node("img");
    img.loading = "lazy";
    img.decoding = "async";
    img.alt = "";
    img.addEventListener("load", () => img.classList.add("loaded"));
    img.addEventListener("error", () => img.replaceWith(icon(kindIcons[kind])));
    img.src = rawUrl(joinPath(state.path, entry.name));
    box.append(img);
  } else {
    box.append(icon(kindIcons[kind], kind === "folder" ? "ph-fill" : "ph"));
  }
  return box;
}

function checkButton(index) {
  const b = node("button", "check");
  b.type = "button";
  b.setAttribute("aria-label", "Select");
  b.append(icon("ph-circle"));
  b.addEventListener("click", (ev) => {
    ev.stopPropagation();
    toggleSelect(index, ev.shiftKey);
  });
  return b;
}

function moreButton(index) {
  const b = iconButton("ph-dots-three-vertical", "More", "ghost");
  b.addEventListener("click", (ev) => {
    ev.stopPropagation();
    openRowMenu(index, b);
  });
  return b;
}

function render() {
  state.visible = sortedEntries();
  const grid = state.view === "grid";
  el.fileList.classList.toggle("grid", grid);
  el.fileList.classList.toggle("enter", state.animateNext);
  state.animateNext = false;
  el.fileList.replaceChildren();

  document.querySelectorAll("[data-sort]").forEach((b) => b.classList.toggle("active", b.dataset.sort === state.sort));
  document.querySelectorAll("[data-view]").forEach((b) => b.classList.toggle("active", b.dataset.view === state.view));

  const frag = document.createDocumentFragment();
  state.visible.forEach((entry, i) => {
    const item = node("div", grid ? "tile" : "row");
    item.setAttribute("role", "listitem");
    item.style.setProperty("--i", Math.min(i, 24));
    item.dataset.index = i;
    const name = node("span", "file-name", entry.name);
    name.title = entry.name;
    const sub = node("span", "file-sub", subText(entry));

    if (grid) {
      item.append(fileIcon(entry), name, sub, checkButton(i));
      const kind = kindOf(entry);
      if (kind === "video" || kind === "audio") {
        const badge = node("span", "play-badge");
        badge.append(icon("ph-play", "ph-fill"));
        item.append(badge);
      }
    } else {
      const main = node("span", "file-main");
      main.append(name, sub);
      item.append(
        checkButton(i),
        fileIcon(entry),
        main,
        node("span", "file-size", entry.dir ? subText(entry) : formatSize(entry.size)),
        node("span", "file-date", formatDate(entry.mtime)),
        moreButton(i),
      );
    }
    item.addEventListener("click", (ev) => {
      if (ev.ctrlKey || ev.metaKey || ev.shiftKey || state.selected.size > 0) {
        toggleSelect(i, ev.shiftKey);
      } else {
        openEntry(i);
      }
    });
    item.addEventListener("contextmenu", (ev) => {
      ev.preventDefault();
      openRowMenu(i, null, ev.clientX, ev.clientY);
    });
    frag.append(item);
  });
  el.fileList.append(frag);

  el.emptyState.hidden = state.visible.length > 0;
  el.emptyText.textContent = state.filter ? "Nothing matches “" + state.filter + "”." : "This folder is empty.";
  syncSelection();
}

/* Selection */

function toggleSelect(index, range) {
  const name = state.visible[index].name;
  if (range && state.lastClicked >= 0) {
    const a = Math.min(state.lastClicked, index);
    const b = Math.max(state.lastClicked, index);
    for (let i = a; i <= b; i++) state.selected.add(state.visible[i].name);
  } else if (state.selected.has(name)) {
    state.selected.delete(name);
  } else {
    state.selected.add(name);
  }
  state.lastClicked = index;
  syncSelection();
}

function syncSelection() {
  el.fileList.querySelectorAll("[data-index]").forEach((item) => {
    const entry = state.visible[item.dataset.index];
    const on = state.selected.has(entry.name);
    item.classList.toggle("selected", on);
    const i = item.querySelector(".check i");
    if (i) i.className = on ? "ph-fill ph-check-circle" : "ph ph-circle";
  });
  const n = state.selected.size;
  el.fileList.classList.toggle("selecting", n > 0);
  el.selectionBar.hidden = n === 0;
  el.selectionCount.textContent = n + " selected";
}

function selectedEntries() {
  return state.entries.filter((e) => state.selected.has(e.name));
}

/* Actions */

function openEntry(index) {
  const entry = state.visible[index];
  if (entry.dir) {
    go(joinPath(state.path, entry.name));
  } else if (isPreviewable(entry)) {
    openViewer(index, 0);
  } else {
    triggerDownload(dlUrl(joinPath(state.path, entry.name)));
  }
}

async function pack(rels, format) {
  const label = rels.length === 1 ? rels[0].split("/").pop() : rels.length ? rels.length + " items" : state.info.title;
  toast("Packing " + label + "…", true);
  try {
    const query = rels.map((r) => "p=" + encodeURIComponent(r)).join("&");
    const { job } = await api("api/pack?format=" + encodeURIComponent(format) + (query ? "&" + query : ""));
    for (;;) {
      await new Promise((r) => setTimeout(r, 900));
      const status = await api("api/job?id=" + encodeURIComponent(job));
      if (status.state === "ready") {
        toast("Downloading " + status.name);
        triggerDownload("pack/" + encodeURIComponent(job));
        return;
      }
      if (status.state !== "working") throw new Error(status.error || "failed");
    }
  } catch (e) {
    if (e.message !== "locked") toast("Couldn't create the archive");
  }
}

function downloadAll() {
  const info = state.info;
  const singleFile = !info.rootIsDir && state.path === "" && state.entries.length === 1 && !state.entries[0].dir;
  if (info.isArchive || singleFile) triggerDownload("all");
  else pack([], state.format);
}

function downloadSelection() {
  const items = selectedEntries();
  if (items.some((e) => e.dir) || items.length > 6) {
    pack(items.map((e) => joinPath(state.path, e.name)), state.format);
    return;
  }
  items.forEach((e, i) => setTimeout(() => triggerDownload(dlUrl(joinPath(state.path, e.name))), i * 400));
}

function updatePackLabel() {
  el.packLabel.textContent = "Download ." + state.format;
}

/* Menus */

function closeMenus() {
  el.formatMenu.hidden = true;
  el.rowMenu.hidden = true;
}

function placeMenu(menu, anchor, x, y) {
  menu.hidden = false;
  const rect = anchor ? anchor.getBoundingClientRect() : { left: x, right: x, top: y, bottom: y };
  const w = menu.offsetWidth;
  const h = menu.offsetHeight;
  const left = Math.min(anchor ? rect.right - w : x, window.innerWidth - w - 8);
  let top = rect.bottom + 4;
  if (top + h > window.innerHeight - 8) top = Math.max(8, rect.top - h - 4);
  menu.style.left = Math.max(8, left) + "px";
  menu.style.top = top + "px";
}

function menuItem(iconName, label, action) {
  const b = node("button", "menu-item");
  b.type = "button";
  b.setAttribute("role", "menuitem");
  b.append(icon(iconName), node("span", "", label));
  b.addEventListener("click", () => {
    closeMenus();
    action();
  });
  return b;
}

function openRowMenu(index, anchor, x, y) {
  closeMenus();
  const entry = state.visible[index];
  const rel = joinPath(state.path, entry.name);
  const items = [];
  if (entry.dir) {
    items.push(menuItem("ph-folder-open", "Open", () => go(rel)));
    items.push(menuItem("ph-file-zip", "Download as .zip", () => pack([rel], "zip")));
    items.push(menuItem("ph-file-archive", "Download as .7z", () => pack([rel], "7z")));
    items.push(menuItem("ph-package", "Download as .tar.gz", () => pack([rel], "tar.gz")));
  } else {
    if (isPreviewable(entry)) items.push(menuItem("ph-eye", "Preview", () => openViewer(index, 0)));
    items.push(menuItem("ph-arrow-square-out", "Open in new tab", () => window.open(rawUrl(rel), "_blank", "noopener")));
    items.push(menuItem("ph-download-simple", "Download", () => triggerDownload(dlUrl(rel))));
    items.push(menuItem("ph-file-zip", "Download as .zip", () => pack([rel], "zip")));
    items.push(
      menuItem("ph-link", "Copy direct link", () => {
        const url = new URL(dlUrl(rel), location.href).href;
        navigator.clipboard.writeText(url).then(() => toast("Link copied"), () => toast(url));
      }),
    );
  }
  const picked = state.selected.has(entry.name);
  items.push(menuItem(picked ? "ph-minus-circle" : "ph-check-circle", picked ? "Deselect" : "Select", () => toggleSelect(index, false)));
  el.rowMenu.replaceChildren(...items);
  placeMenu(el.rowMenu, anchor, x, y);
}

/* Viewer */

function previewIndices() {
  return state.visible.map((e, i) => (isPreviewable(e) ? i : -1)).filter((i) => i >= 0);
}

function spinner() {
  return node("span", "viewer-loading");
}

function openViewer(index, direction, fromRoute) {
  closeMenus();
  if (state.viewerCleanup) state.viewerCleanup();
  state.viewerCleanup = null;

  const entry = state.visible[index];
  const rel = joinPath(state.path, entry.name);
  const kind = kindOf(entry);
  const list = previewIndices();
  const pos = list.indexOf(index);
  state.viewerIndex = index;
  if (!fromRoute) setHash(state.path, entry.name, !el.viewer.hidden);

  el.viewerName.textContent = entry.name;
  el.viewerMeta.textContent = (list.length > 1 ? pos + 1 + " of " + list.length + " · " : "") + formatSize(entry.size) + " · " + formatDate(entry.mtime);
  el.viewerOpen.href = rawUrl(rel);
  el.viewerDownload.href = dlUrl(rel);
  el.viewerDownload.setAttribute("download", "");
  el.viewerPrev.hidden = el.viewerNext.hidden = list.length < 2;
  el.viewerStage.classList.toggle("from-left", direction < 0);
  el.viewerStage.classList.toggle("from-right", direction > 0);
  el.viewerStage.replaceChildren();
  el.viewer.hidden = false;
  document.body.classList.add("no-scroll");

  if (kind === "image") showImage(entry, rel);
  else if (kind === "video") showVideo(entry, rel);
  else if (kind === "audio") showAudio(entry, rel);
  else if (kind === "pdf") showPdf(entry, rel);
  else if (kind === "text") showText(entry, rel, index);

  preloadNeighbours(list, pos);
}

function preloadNeighbours(list, pos) {
  [list[pos + 1], list[pos - 1]].forEach((i) => {
    if (i === undefined) return;
    const entry = state.visible[i];
    if (kindOf(entry) === "image") new Image().src = rawUrl(joinPath(state.path, entry.name));
  });
}

function showImage(entry, rel) {
  const frame = node("div", "image-frame");
  const img = node("img", "viewer-image");
  const loading = spinner();
  img.alt = entry.name;
  img.draggable = false;
  img.addEventListener("load", () => {
    loading.remove();
    img.classList.add("loaded");
  });
  img.addEventListener("error", () => viewerFallback(entry, rel, "This image couldn't be shown."));
  img.src = rawUrl(rel);
  frame.append(img);
  el.viewerStage.append(loading, frame);

  const view = { scale: 1, x: 0, y: 0 };
  const apply = () => {
    img.style.transform = "translate(" + view.x + "px, " + view.y + "px) scale(" + view.scale + ")";
    img.classList.toggle("zoomed", view.scale > 1);
  };
  const zoomTo = (scale, cx, cy) => {
    const rect = img.getBoundingClientRect();
    const ox = cx - (rect.left + rect.width / 2);
    const oy = cy - (rect.top + rect.height / 2);
    const next = Math.min(8, Math.max(1, scale));
    const ratio = next / view.scale;
    view.x = next === 1 ? 0 : view.x - ox * (ratio - 1);
    view.y = next === 1 ? 0 : view.y - oy * (ratio - 1);
    view.scale = next;
    apply();
  };

  let drag = null;
  let moved = false;
  img.addEventListener("pointerdown", (ev) => {
    if (view.scale === 1) return;
    drag = { x: ev.clientX - view.x, y: ev.clientY - view.y };
    moved = false;
    img.setPointerCapture(ev.pointerId);
    img.classList.add("dragging");
  });
  img.addEventListener("pointermove", (ev) => {
    if (!drag) return;
    view.x = ev.clientX - drag.x;
    view.y = ev.clientY - drag.y;
    moved = true;
    apply();
  });
  const endDrag = () => {
    drag = null;
    img.classList.remove("dragging");
  };
  img.addEventListener("pointerup", endDrag);
  img.addEventListener("pointercancel", endDrag);
  img.addEventListener("click", (ev) => {
    ev.stopPropagation();
    if (moved) {
      moved = false;
      return;
    }
    zoomTo(view.scale > 1 ? 1 : 2.5, ev.clientX, ev.clientY);
  });
  frame.addEventListener(
    "wheel",
    (ev) => {
      ev.preventDefault();
      zoomTo(view.scale * (ev.deltaY < 0 ? 1.2 : 1 / 1.2), ev.clientX, ev.clientY);
    },
    { passive: false },
  );
  state.viewerZoomed = () => view.scale > 1;
}

function showVideo(entry, rel) {
  const video = node("video", "viewer-video");
  video.controls = true;
  video.autoplay = true;
  video.playsInline = true;
  video.preload = "metadata";
  video.addEventListener("error", () => viewerFallback(entry, rel, "Your browser can't play this video format. Download it to watch."));
  video.src = rawUrl(rel);
  el.viewerStage.append(video);
  state.viewerCleanup = () => {
    video.pause();
    video.removeAttribute("src");
    video.load();
  };
}

function showAudio(entry, rel) {
  const card = node("div", "audio-card");
  const art = node("span", "audio-art");
  art.append(icon("ph-music-notes", "ph-fill"));
  const audio = node("audio");
  audio.preload = "metadata";

  const seek = node("input", "slider");
  seek.type = "range";
  seek.min = "0";
  seek.max = "1000";
  seek.value = "0";
  seek.setAttribute("aria-label", "Seek");
  const current = node("span", "", "0:00");
  const total = node("span", "", "0:00");
  const times = node("div", "audio-times");
  times.append(current, total);
  const seekBox = node("div", "audio-seek");
  seekBox.append(seek, times);

  const back = iconButton("ph-rewind", "Back 10 seconds");
  const play = iconButton("ph-play", "Play", "play-button");
  const fwd = iconButton("ph-fast-forward", "Forward 10 seconds");
  const controls = node("div", "audio-controls");
  controls.append(back, play, fwd);

  const sync = () => {
    const d = audio.duration || 0;
    const f = d ? (audio.currentTime / d) * 100 : 0;
    if (!seek.matches(":active")) seek.value = String(Math.round(f * 10));
    seek.style.setProperty("--fill", f + "%");
    current.textContent = formatTime(audio.currentTime);
    total.textContent = formatTime(d);
  };
  const setPlaying = (on) => {
    card.classList.toggle("playing", on);
    play.querySelector("i").className = "ph-fill " + (on ? "ph-pause" : "ph-play");
    play.setAttribute("aria-label", on ? "Pause" : "Play");
  };

  audio.addEventListener("timeupdate", sync);
  audio.addEventListener("loadedmetadata", sync);
  audio.addEventListener("play", () => setPlaying(true));
  audio.addEventListener("pause", () => setPlaying(false));
  audio.addEventListener("ended", () => stepViewer(1, "audio"));
  audio.addEventListener("error", () => viewerFallback(entry, rel, "Your browser can't play this audio format. Download it to listen."));
  seek.addEventListener("input", () => {
    if (audio.duration) audio.currentTime = (Number(seek.value) / 1000) * audio.duration;
    sync();
  });
  play.addEventListener("click", () => (audio.paused ? audio.play() : audio.pause()));
  back.addEventListener("click", () => (audio.currentTime = Math.max(0, audio.currentTime - 10)));
  fwd.addEventListener("click", () => (audio.currentTime = Math.min(audio.duration || 0, audio.currentTime + 10)));

  card.append(art, node("span", "audio-title", entry.name), seekBox, controls, audio);
  card.addEventListener("click", (ev) => ev.stopPropagation());
  el.viewerStage.append(card);
  audio.src = rawUrl(rel);
  audio.play().catch(() => setPlaying(false));
  state.viewerAudio = audio;
  state.viewerCleanup = () => {
    audio.pause();
    audio.removeAttribute("src");
    state.viewerAudio = null;
  };
}

function showPdf(entry, rel) {
  const frame = node("iframe", "viewer-frame");
  frame.title = entry.name;
  frame.src = rawUrl(rel);
  el.viewerStage.append(frame);
}

async function showText(entry, rel, index) {
  const card = node("div", "text-card");
  const body = node("div", "text-body");
  const gutter = node("pre", "text-gutter");
  const lines = node("pre", "text-lines");
  body.append(gutter, lines);
  card.append(body);
  card.addEventListener("click", (ev) => ev.stopPropagation());
  const loading = spinner();
  el.viewerStage.append(loading);
  try {
    const res = await fetch(rawUrl(rel), { credentials: "same-origin" });
    const text = await res.text();
    if (state.viewerIndex !== index) return;
    let all = text.replace(/\r\n/g, "\n").split("\n");
    if (all.length > 1 && all[all.length - 1] === "") all.pop();
    const cut = all.length > textShownLines;
    if (cut) all = all.slice(0, textShownLines);
    gutter.textContent = all.map((_, i) => i + 1).join("\n");
    lines.textContent = all.join("\n");
    if (cut) card.append(node("div", "text-note", "Showing the first " + textShownLines.toLocaleString() + " lines. Download the file for the rest."));
    loading.replaceWith(card);
  } catch (e) {
    viewerFallback(entry, rel, "This file couldn't be loaded.");
  }
}

function viewerFallback(entry, rel, message) {
  const box = node("div", "viewer-fallback");
  const shape = node("span", "archive-shape");
  shape.append(icon(kindIcons[kindOf(entry)]));
  const link = node("a", "filled-button big-button");
  link.href = dlUrl(rel);
  link.setAttribute("download", "");
  link.append(icon("ph-download-simple"), node("span", "", "Download"));
  box.append(shape, node("p", "", message), link);
  box.addEventListener("click", (ev) => ev.stopPropagation());
  el.viewerStage.replaceChildren(box);
}

function closeViewer(fromRoute) {
  if (state.viewerCleanup) state.viewerCleanup();
  state.viewerCleanup = null;
  state.viewerZoomed = null;
  el.viewer.hidden = true;
  el.viewerStage.replaceChildren();
  document.body.classList.remove("no-scroll");
  state.viewerIndex = -1;
  if (!fromRoute) setHash(state.path, "", true);
}

function stepViewer(dir, onlyKind) {
  const list = previewIndices().filter((i) => !onlyKind || kindOf(state.visible[i]) === onlyKind);
  if (list.length < 2) return;
  const pos = list.indexOf(state.viewerIndex);
  if (onlyKind && pos === list.length - 1 && dir > 0) return;
  openViewer(list[(pos + dir + list.length) % list.length], dir);
}

function bindSwipe() {
  let start = null;
  el.viewerStage.addEventListener(
    "touchstart",
    (ev) => {
      start = ev.touches.length === 1 ? { x: ev.touches[0].clientX, y: ev.touches[0].clientY } : null;
    },
    { passive: true },
  );
  el.viewerStage.addEventListener("touchend", (ev) => {
    if (!start || (state.viewerZoomed && state.viewerZoomed())) return;
    const dx = ev.changedTouches[0].clientX - start.x;
    const dy = ev.changedTouches[0].clientY - start.y;
    start = null;
    if (Math.abs(dx) > 60 && Math.abs(dx) > Math.abs(dy) * 1.5) stepViewer(dx < 0 ? 1 : -1);
    else if (dy > 120 && Math.abs(dy) > Math.abs(dx) * 1.5) closeViewer();
  });
}

/* Events */

function bindEvents() {
  el.themeButton.addEventListener("click", () => {
    themeMode = themeOrder[(themeOrder.indexOf(themeMode) + 1) % themeOrder.length];
    storage.set("theme", themeMode);
    applyTheme();
  });

  el.downloadAllButton.addEventListener("click", downloadAll);

  el.lockForm.addEventListener("submit", async (ev) => {
    ev.preventDefault();
    const scope = location.pathname.replace(/[^/]*$/, "");
    document.cookie = "loaf_key=" + encodeURIComponent(el.lockInput.value) + "; path=" + scope + "; SameSite=Strict" + (location.protocol === "https:" ? "; Secure" : "");
    try {
      const info = await api("api/info");
      if (info.locked) throw new Error("locked");
      state.info = info;
      el.lockError.hidden = true;
      showContent();
    } catch (e) {
      el.lockError.textContent = e.message.startsWith("Too many") ? e.message : "That password didn't work.";
      el.lockError.hidden = false;
      el.lockCard.classList.remove("shake");
      void el.lockCard.offsetWidth;
      el.lockCard.classList.add("shake");
    }
  });

  window.addEventListener("popstate", () => {
    if (!state.info || state.info.isArchive || state.info.locked) return;
    routeFromHash();
  });

  el.searchInput.addEventListener("input", () => {
    state.filter = el.searchInput.value;
    render();
  });

  document.querySelectorAll("[data-sort]").forEach((b) =>
    b.addEventListener("click", () => {
      state.sort = b.dataset.sort;
      storage.set("sort", state.sort);
      render();
    }),
  );

  document.querySelectorAll("[data-view]").forEach((b) =>
    b.addEventListener("click", () => {
      if (state.view === b.dataset.view) return;
      state.view = b.dataset.view;
      storage.set("view", state.view);
      state.animateNext = true;
      render();
    }),
  );

  el.clearSelection.addEventListener("click", () => {
    state.selected.clear();
    syncSelection();
  });
  el.downloadSelected.addEventListener("click", downloadSelection);
  el.packSelected.addEventListener("click", () => pack(selectedEntries().map((e) => joinPath(state.path, e.name)), state.format));
  el.packFormatButton.addEventListener("click", (ev) => {
    ev.stopPropagation();
    const open = !el.formatMenu.hidden;
    closeMenus();
    if (!open) placeMenu(el.formatMenu, el.packFormatButton);
  });
  el.formatMenu.querySelectorAll("[data-format]").forEach((b) =>
    b.addEventListener("click", () => {
      state.format = b.dataset.format;
      updatePackLabel();
      closeMenus();
    }),
  );

  document.addEventListener("click", (ev) => {
    if (!ev.target.closest(".menu")) closeMenus();
  });

  el.viewerClose.addEventListener("click", () => closeViewer());
  el.viewerPrev.addEventListener("click", () => stepViewer(-1));
  el.viewerNext.addEventListener("click", () => stepViewer(1));
  el.viewerStage.addEventListener("click", (ev) => {
    if (ev.target === el.viewerStage || ev.target.classList.contains("image-frame")) closeViewer();
  });
  bindSwipe();

  document.addEventListener("keydown", (ev) => {
    if (!el.viewer.hidden) {
      const media = el.viewerStage.querySelector("video") || state.viewerAudio;
      if (ev.key === "Escape") closeViewer();
      else if (ev.key === "ArrowRight" && !(media && ev.shiftKey)) stepViewer(1);
      else if (ev.key === "ArrowLeft" && !(media && ev.shiftKey)) stepViewer(-1);
      else if (ev.key === " " && media && document.activeElement.tagName !== "VIDEO") {
        ev.preventDefault();
        if (media.paused) media.play();
        else media.pause();
      }
      return;
    }
    if (ev.key === "Escape") {
      closeMenus();
      state.selected.clear();
      syncSelection();
    } else if ((ev.ctrlKey || ev.metaKey) && ev.key === "a" && document.activeElement !== el.searchInput && !el.browser.hidden) {
      ev.preventDefault();
      state.visible.forEach((e) => state.selected.add(e.name));
      syncSelection();
    } else if (ev.key === "/" && document.activeElement !== el.searchInput && !el.browser.hidden) {
      ev.preventDefault();
      el.searchInput.focus();
    }
  });
}

document.addEventListener("DOMContentLoaded", boot);
