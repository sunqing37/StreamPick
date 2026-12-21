import { candidateLabel, httpUrl, MAX_CANDIDATES, mediaFormat, sitePattern } from "./media.js";

const byId = (id) => document.getElementById(id);
const controls = {
  pageSite: byId("page-site"), pageTitle: byId("page-title"), copyPage: byId("copy-page"),
  count: byId("media-count"), candidates: byId("candidates"), empty: byId("empty"),
  rescan: byId("rescan"), copyMedia: byId("copy-media"), monitoring: byId("monitoring"),
  monitorToggle: byId("monitor-toggle"), monitorDescription: byId("monitor-description"),
  resourceSettings: byId("resource-settings"), resourceForm: byId("resource-form"),
  resourceUrl: byId("resource-url"), resourceAllow: byId("resource-allow"), resourceStatus: byId("resource-status"),
  sendPage: byId("send-page"), sendMedia: byId("send-media"), feedback: byId("feedback"),
  settingsToggle: byId("settings-toggle"), settings: byId("settings"),
  extensionVersion: byId("extension-version"), checkUpdate: byId("check-update"),
  updateResult: byId("update-result"), updateStatus: byId("update-status"),
  updateLink: byId("update-link"), updateGuide: byId("update-guide"),
};

const installedVersion = chrome.runtime.getManifest().version;
const releaseApi = "https://api.github.com/repos/sunqing37/StreamPick/releases/latest";
const releasesPage = "https://github.com/sunqing37/StreamPick/releases";
const extensionAsset = "StreamPick-extension.zip";
const sourceNames = { video: "网页播放器", link: "页面链接", network: "播放请求" };
let current;
let pageCandidates = [];
let detectedCandidates = [];
let selectedUrl = "";
let renderedCandidates = [];
let siteEnabled = false;
let resourceOrigin;
let scanOutcome = "";
let scanVersion = 0;
let snapshotVersion = 0;
let scanning = false;
let configuring = false;
let sending = false;

function feedback(text = "", error = false) {
  controls.feedback.textContent = text;
  controls.feedback.dataset.error = String(error);
  controls.feedback.hidden = !text;
}

function isNewerRelease(tag) {
  if (typeof tag !== "string" || !/^v\d{1,5}\.\d{1,5}\.\d{1,5}$/.test(tag)) {
    throw new Error("Invalid release tag");
  }
  const release = tag.slice(1).split(".").map(Number);
  const installed = installedVersion.split(".").map(Number);
  for (let index = 0; index < Math.max(release.length, installed.length); index += 1) {
    const difference = (release[index] ?? 0) - (installed[index] ?? 0);
    if (difference !== 0) return difference > 0;
  }
  return false;
}

function showUpdateLink(url, label) {
  controls.updateLink.href = url;
  controls.updateLink.textContent = label;
  controls.updateLink.hidden = false;
}

async function checkForUpdates() {
  controls.checkUpdate.disabled = true;
  controls.updateResult.hidden = false;
  controls.updateLink.hidden = true;
  controls.updateGuide.hidden = true;
  controls.updateStatus.textContent = "正在检查更新…";

  try {
    const response = await fetch(releaseApi, {
      credentials: "omit",
      cache: "no-cache",
      signal: AbortSignal.timeout(8000),
    });
    if (response.status === 404) {
      controls.updateStatus.textContent = "暂时没有可用的正式发布。";
      showUpdateLink(releasesPage, "查看 GitHub 发布页");
      return;
    }
    if (!response.ok) throw new Error(`GitHub returned ${response.status}`);
    const release = await response.json();
    if (!isNewerRelease(release.tag_name)) {
      controls.updateStatus.textContent = "当前已是最新版本。";
      return;
    }

    controls.updateStatus.textContent = `发现新版本 ${release.tag_name}。`;
    controls.updateGuide.hidden = false;
    if (release.assets.some((asset) => asset.name === extensionAsset && asset.state === "uploaded")) {
      showUpdateLink(`${releasesPage}/download/${release.tag_name}/${extensionAsset}`, "下载扩展 ZIP");
    } else {
      showUpdateLink(`${releasesPage}/tag/${release.tag_name}`, "查看 GitHub 发布页");
    }
  } catch {
    controls.updateStatus.textContent = "暂时无法检查更新，请稍后重试。";
    showUpdateLink(releasesPage, "查看 GitHub 发布页");
  } finally {
    controls.checkUpdate.disabled = false;
  }
}

function mergeCandidates(entries) {
  const results = new Map();
  for (const entry of entries) {
    const first = results.get(entry.url);
    if (!first) {
      if (results.size < MAX_CANDIDATES) results.set(entry.url, entry);
    } else if (first.format === "视频" && entry.format !== "视频") {
      results.set(entry.url, { ...first, format: entry.format });
    }
  }
  return [...results.values()];
}

function renderCandidates() {
  const entries = mergeCandidates([...pageCandidates, ...detectedCandidates]);
  if (!entries.some((entry) => entry.url === selectedUrl)) selectedUrl = entries[0]?.url ?? "";
  controls.count.textContent = String(entries.length);
  controls.candidates.hidden = !entries.length;
  controls.empty.hidden = !!entries.length;
  controls.empty.textContent = scanning ? "正在检查当前页面…" : scanOutcome;
  controls.copyMedia.hidden = !selectedUrl;
  controls.sendMedia.hidden = !selectedUrl;
  controls.sendPage.dataset.primary = String(!selectedUrl);

  if (JSON.stringify(entries) !== JSON.stringify(renderedCandidates)) {
    const focusedUrl = controls.candidates.contains(document.activeElement) ? document.activeElement.value : null;
    const rows = entries.map((entry) => {
      const row = document.createElement("label");
      row.className = "candidate";

      const radio = document.createElement("input");
      radio.type = "radio";
      radio.name = "candidate";
      radio.value = entry.url;
      radio.checked = entry.url === selectedUrl;

      const text = document.createElement("span");
      text.className = "candidate-text";
      const title = document.createElement("bdi");
      title.textContent = entry.title;
      const source = document.createElement("small");
      const host = new URL(entry.url).hostname;
      source.textContent = `${sourceNames[entry.source]} · ${host}`;
      text.append(title, source);

      const format = document.createElement("span");
      format.className = "format";
      format.textContent = entry.format;
      row.append(radio, text, format);
      return row;
    });
    controls.candidates.replaceChildren(...rows);
    if (focusedUrl) rows.find((row) => row.firstElementChild.value === focusedUrl)?.firstElementChild.focus();
    renderedCandidates = entries;
  }
}

function renderControls() {
  controls.rescan.disabled = scanning || sending;
  controls.copyPage.disabled = !current;
  controls.copyMedia.disabled = !selectedUrl;
  controls.sendPage.disabled = !current || sending;
  controls.sendMedia.disabled = !selectedUrl || sending;
  controls.monitoring.hidden = !current;
  controls.monitorToggle.disabled = !current || configuring;
  controls.monitorToggle.setAttribute("aria-checked", String(siteEnabled));
  controls.monitorDescription.textContent = siteEnabled
    ? "已开启，重新播放或刷新可发现新请求。"
    : "开启后，重新播放以发现更多视频。";
  controls.resourceSettings.hidden = !siteEnabled;
  controls.resourceUrl.disabled = configuring;
  controls.resourceAllow.disabled = configuring;
  controls.resourceStatus.textContent = resourceOrigin ? `已授权 ${resourceOrigin}` : "";
}

async function askBackground(action, values = {}) {
  const response = await chrome.runtime.sendMessage({
    action, tabId: current.tabId, pageUrl: current.pageUrl, documentId: current.documentId, ...values,
  });
  if (!response?.ok) throw new Error(response?.error || "扩展暂时无法响应，请重试。");
  return response;
}

async function refreshSnapshot() {
  if (!current) return;
  const version = ++snapshotVersion;
  const snapshot = await askBackground("snapshot");
  if (version !== snapshotVersion) return;
  detectedCandidates = snapshot.entries;
  siteEnabled = snapshot.enabled;
  resourceOrigin = snapshot.resourceOrigin;
  renderCandidates();
  renderControls();
}

function toCandidate(entry) {
  const url = httpUrl(entry.url);
  if (!url) return null;
  const format = mediaFormat(url, entry.type, entry.name, entry.source === "video");
  if (!format) return null;
  return { url: url.href, format, title: entry.title?.trim().slice(0, 120) || candidateLabel(url), source: entry.source };
}

async function scan() {
  const version = ++scanVersion;
  ++snapshotVersion;
  scanning = true;
  feedback();
  renderCandidates();
  renderControls();

  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (version !== scanVersion) return;
    const page = httpUrl(tab?.url);
    if (!page || typeof tab.id !== "number") {
      current = null;
      pageCandidates = [];
      detectedCandidates = [];
      siteEnabled = false;
      resourceOrigin = null;
      controls.pageSite.textContent = "当前页面";
      controls.pageTitle.textContent = "此页面无法读取";
      controls.pageTitle.removeAttribute("title");
      scanOutcome = "请打开一个 HTTP 或 HTTPS 网页。";
      return;
    }

    if (current?.tabId !== tab.id || current?.pageUrl !== page.href) {
      selectedUrl = "";
      pageCandidates = [];
      detectedCandidates = [];
      siteEnabled = false;
      resourceOrigin = null;
    }
    current = { tabId: tab.id, pageUrl: page.href, title: tab.title?.trim() || page.hostname };
    controls.pageSite.textContent = page.host;
    controls.pageTitle.textContent = current.title;
    controls.pageTitle.title = current.title;
    renderControls();

    const [inspection] = await chrome.scripting.executeScript({
      target: { tabId: tab.id, frameIds: [0] }, files: ["page-scan.js"],
    }).catch(() => []);
    if (version !== scanVersion) return;

    const result = inspection?.result;
    if (httpUrl(result?.pageUrl)?.href === current.pageUrl) {
      current.documentId = inspection.documentId;
      pageCandidates = mergeCandidates(result.entries.map(toCandidate).filter(Boolean));
      if (result.hasProtectedVideo) {
        scanOutcome = "页面播放器启用了内容保护。仍可发送当前页。";
      } else if (result.hasBlobVideo) {
        scanOutcome = "播放器使用临时地址。可发送当前页，或开启本站检测后重新播放。";
      } else {
        scanOutcome = "未发现可直接发送的视频。仍可发送当前页。";
      }
    } else {
      pageCandidates = [];
      detectedCandidates = [];
      scanOutcome = "浏览器限制读取此页面。仍可发送当前页。";
    }
    await refreshSnapshot().catch(() => {});
  } catch {
    scanOutcome = "扫描失败，请重新打开拾流后重试。";
  } finally {
    if (version === scanVersion) {
      scanning = false;
      renderCandidates();
      renderControls();
    }
  }
}

async function configure(enabled, resource) {
  if (!current || configuring) return;
  const page = current;
  configuring = true;
  feedback();
  renderControls();
  try {
    if (enabled) {
      const origins = new Set([sitePattern(page.pageUrl)]);
      if (resource) origins.add(sitePattern(resource.href));
      if (!await chrome.permissions.request({ origins: [...origins] })) {
        feedback("站点授权未开启。仍可发送当前页。", true);
        return;
      }
    }
    if (current !== page) throw new Error("当前标签页已变化，请重新扫描。");
    await askBackground("monitor", { enabled, resourceOrigin: resource?.origin });
    await refreshSnapshot();
    feedback(resource ? "媒体域名已授权。请重新播放视频。" : enabled ? "已开启检测。请重新播放视频。" : "已关闭本站检测。");
  } catch (error) {
    feedback(error.message || "站点权限更新失败，请重试。", true);
  } finally {
    configuring = false;
    renderControls();
  }
}

async function send(mediaUrl) {
  if (!current || sending) return;
  sending = true;
  feedback("正在发送到拾流桌面应用…");
  renderControls();
  try {
    await askBackground("submit", { title: current.title, ...(mediaUrl ? { mediaUrl } : {}) });
    feedback("已加入拾流桌面下载队列。");
  } catch (error) {
    feedback(error.message || "发送失败。可以重试或复制链接。", true);
  } finally {
    sending = false;
    renderControls();
  }
}

async function copy(url) {
  if (!url) return;
  try {
    await navigator.clipboard.writeText(url);
    feedback("链接已复制。");
  } catch {
    feedback("复制失败，请检查浏览器的剪贴板权限。", true);
  }
}

controls.settingsToggle.addEventListener("click", () => {
  const expanded = controls.settings.hidden;
  controls.settings.hidden = !expanded;
  controls.settingsToggle.setAttribute("aria-expanded", String(expanded));
});
controls.extensionVersion.textContent = `v${installedVersion}`;
controls.checkUpdate.addEventListener("click", checkForUpdates);
controls.rescan.addEventListener("click", scan);
controls.copyPage.addEventListener("click", () => copy(current?.pageUrl));
controls.copyMedia.addEventListener("click", () => copy(selectedUrl));
controls.sendPage.addEventListener("click", () => send());
controls.sendMedia.addEventListener("click", () => send(selectedUrl));
controls.candidates.addEventListener("change", (event) => { selectedUrl = event.target.value; });
controls.monitorToggle.addEventListener("click", () => configure(!siteEnabled));
controls.resourceForm.addEventListener("submit", (event) => {
  event.preventDefault();
  const resource = httpUrl(controls.resourceUrl.value.trim());
  if (!resource) {
    feedback("请输入 HTTP 或 HTTPS 媒体域名。", true);
    return;
  }
  void configure(true, resource);
});
chrome.storage.onChanged.addListener((changes, area) => {
  if (!current || scanning || configuring) return;
  if ((area === "session" && changes[`capture:${current.tabId}`])
    || (area === "local" && changes.monitoredSites)) void refreshSnapshot().catch(() => {});
});
chrome.tabs.onUpdated.addListener((tabId, changes) => {
  if (current?.tabId !== tabId || !(changes.status === "loading" || changes.url)) return;
  ++scanVersion;
  ++snapshotVersion;
  current = null;
  pageCandidates = [];
  detectedCandidates = [];
  siteEnabled = false;
  resourceOrigin = null;
  scanning = false;
  controls.pageSite.textContent = "当前页面";
  controls.pageTitle.textContent = "页面已变化";
  controls.pageTitle.removeAttribute("title");
  scanOutcome = "请重新扫描以读取当前页面。";
  renderCandidates();
  renderControls();
});

void scan();
