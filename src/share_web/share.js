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
  const icon = document.querySelector("#themeButton i");
  if (icon) icon.className = "ph " + themeIcons[themeMode];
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
  viewerIndex: -1,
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
    el.shareMeta.textContent = "This share is no longer available";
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
  navigate(pathFromHash());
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

/* Navigation */

function pathFromHash() {
  const raw = location.hash.replace(/^#\/?/, "");
  try {
    return decodeURIComponent(raw);
  } catch (e) {
    return "";
  }
}

function go(path) {
  const hash = "#/" + encodeURIComponent(path).replace(/%2F/g, "/");
  if (location.hash === hash) navigate(path);
  else location.hash = hash;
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
    const b = node("button", "crumb", part);
    b.type = "button";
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
    img.src = rawUrl(joinPath(state.path, entry.name));
    img.addEventListener("error", () => img.replaceWith(icon(kindIcons[kind], "ph-fill")));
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
  const b = node("button", "icon-button ghost");
  b.type = "button";
  b.setAttribute("aria-label", "More");
  b.append(icon("ph-dots-three-vertical"));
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
  el.fileList.replaceChildren();

  document.querySelectorAll("[data-sort]").forEach((b) => b.classList.toggle("active", b.dataset.sort === state.sort));
  document.querySelectorAll("[data-view]").forEach((b) => b.classList.toggle("active", b.dataset.view === state.view));

  const frag = document.createDocumentFragment();
  state.visible.forEach((entry, i) => {
    const item = node("div", grid ? "tile" : "row");
    item.setAttribute("role", "listitem");
    item.style.setProperty("--i", Math.min(i, 30));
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

  const empty = state.visible.length === 0;
  el.emptyState.hidden = !empty;
  el.emptyText.textContent = state.filter ? "Nothing matches “" + state.filter + "”." : "This folder is empty.";
  syncSelection();
}

/* Selection */

function toggleSelect(index, range) {
  const name = state.visible[index].name;
  if (range && state.lastClicked >= 0) {
    const [a, b] = [Math.min(state.lastClicked, index), Math.max(state.lastClicked, index)];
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
    openViewer(index);
  } else {
    triggerDownload(dlUrl(joinPath(state.path, entry.name)));
  }
}

async function pack(rels, format) {
  toast("Packing " + (rels.length === 1 ? rels[0].split("/").pop() || state.info.title : rels.length + " items") + "…", true);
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
  if (info.isArchive || (!info.rootIsDir && state.entries.length === 1 && !state.entries[0].dir && state.path === "")) {
    triggerDownload("all");
  } else {
    pack([], state.format);
  }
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
  let left = Math.min(rect.right - (anchor ? w : 0), window.innerWidth - w - 8);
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
    if (isPreviewable(entry)) items.push(menuItem("ph-eye", "Preview", () => openViewer(index)));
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
  items.push(menuItem(state.selected.has(entry.name) ? "ph-minus-circle" : "ph-check-circle", state.selected.has(entry.name) ? "Deselect" : "Select", () => toggleSelect(index, false)));
  el.rowMenu.replaceChildren(...items);
  placeMenu(el.rowMenu, anchor, x, y);
}

/* Viewer */

function previewIndices() {
  return state.visible.map((e, i) => (isPreviewable(e) ? i : -1)).filter((i) => i >= 0);
}

async function openViewer(index) {
  closeMenus();
  const entry = state.visible[index];
  const rel = joinPath(state.path, entry.name);
  const kind = kindOf(entry);
  state.viewerIndex = index;

  el.viewerName.textContent = entry.name;
  el.viewerMeta.textContent = formatSize(entry.size) + " · " + formatDate(entry.mtime);
  el.viewerOpen.href = rawUrl(rel);
  el.viewerDownload.href = dlUrl(rel);
  el.viewerDownload.setAttribute("download", "");
  el.viewerStage.replaceChildren();
  el.viewer.hidden = false;
  document.body.classList.add("no-scroll");

  const others = previewIndices();
  el.viewerPrev.hidden = el.viewerNext.hidden = others.length < 2;

  if (kind === "image") {
    const img = node("img", "viewer-image");
    img.alt = entry.name;
    img.src = rawUrl(rel);
    el.viewerStage.append(img);
  } else if (kind === "video") {
    const video = node("video", "viewer-video");
    video.controls = true;
    video.autoplay = true;
    video.playsInline = true;
    video.preload = "metadata";
    video.src = rawUrl(rel);
    video.addEventListener("error", () => viewerFallback(entry, rel, "Your browser can't play this video format."));
    el.viewerStage.append(video);
  } else if (kind === "audio") {
    const card = node("div", "audio-card");
    const disc = node("span", "audio-disc");
    disc.append(icon("ph-music-notes", "ph-fill"));
    const audio = node("audio");
    audio.controls = true;
    audio.autoplay = true;
    audio.src = rawUrl(rel);
    audio.addEventListener("play", () => card.classList.add("playing"));
    audio.addEventListener("pause", () => card.classList.remove("playing"));
    audio.addEventListener("ended", () => stepViewer(1, "audio"));
    audio.addEventListener("error", () => viewerFallback(entry, rel, "Your browser can't play this audio format."));
    card.append(disc, node("span", "audio-name", entry.name), audio);
    el.viewerStage.append(card);
  } else if (kind === "pdf") {
    const frame = node("iframe", "viewer-frame");
    frame.title = entry.name;
    frame.src = rawUrl(rel);
    el.viewerStage.append(frame);
  } else if (kind === "text") {
    const pre = node("pre", "viewer-text", "Loading…");
    el.viewerStage.append(pre);
    try {
      const res = await fetch(rawUrl(rel), { credentials: "same-origin" });
      if (state.viewerIndex === index) pre.textContent = await res.text();
    } catch (e) {
      pre.textContent = "Couldn't load this file.";
    }
  }
}

function viewerFallback(entry, rel, message) {
  const box = node("div", "viewer-fallback");
  const shape = node("span", "archive-shape");
  shape.append(icon(kindIcons[kindOf(entry)]));
  const link = node("a", "filled-button big-button");
  link.href = dlUrl(rel);
  link.setAttribute("download", "");
  link.append(icon("ph-download-simple"), node("span", "", "Download instead"));
  box.append(shape, node("p", "", message), link);
  el.viewerStage.replaceChildren(box);
}

function closeViewer() {
  el.viewer.hidden = true;
  el.viewerStage.replaceChildren();
  document.body.classList.remove("no-scroll");
  state.viewerIndex = -1;
}

function stepViewer(dir, onlyKind) {
  const list = previewIndices().filter((i) => !onlyKind || kindOf(state.visible[i]) === onlyKind);
  if (list.length < 2) return;
  const pos = list.indexOf(state.viewerIndex);
  const next = list[(pos + dir + list.length) % list.length];
  if (onlyKind && pos === list.length - 1 && dir > 0) return;
  openViewer(next);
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
      el.lockError.hidden = false;
      el.lockCard.classList.remove("shake");
      void el.lockCard.offsetWidth;
      el.lockCard.classList.add("shake");
    }
  });

  window.addEventListener("hashchange", () => {
    if (!state.info || state.info.isArchive || state.info.locked) return;
    closeViewer();
    navigate(pathFromHash());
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
      state.view = b.dataset.view;
      storage.set("view", state.view);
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

  el.viewerClose.addEventListener("click", closeViewer);
  el.viewerPrev.addEventListener("click", () => stepViewer(-1));
  el.viewerNext.addEventListener("click", () => stepViewer(1));
  el.viewer.addEventListener("click", (ev) => {
    if (ev.target === el.viewerStage) closeViewer();
  });

  document.addEventListener("keydown", (ev) => {
    if (!el.viewer.hidden) {
      if (ev.key === "Escape") closeViewer();
      else if (ev.key === "ArrowRight") stepViewer(1);
      else if (ev.key === "ArrowLeft") stepViewer(-1);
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
