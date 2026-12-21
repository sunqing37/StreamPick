import { candidateLabel, httpUrl, MAX_CANDIDATES, mediaFormat, sitePattern } from "./media.js";

const nativeHost = "io.streampick.host";
const popupUrl = chrome.runtime.getURL("popup.html");
const submissions = new Map();
let stateQueue = Promise.resolve();

function inOrder(operation) {
  const result = stateQueue.then(operation);
  stateQueue = result.catch(console.error);
  return result;
}

function captureKey(tabId) {
  return `capture:${tabId}`;
}

async function clearCapture(tabId) {
  await chrome.storage.session.remove(captureKey(tabId));
  await chrome.action.setBadgeText({ tabId, text: "" }).catch(() => {});
}

chrome.tabs.onUpdated.addListener((tabId, changes) => {
  if (changes.status === "loading" || changes.url) void inOrder(() => clearCapture(tabId));
});
chrome.tabs.onRemoved.addListener((tabId) => {
  void inOrder(() => chrome.storage.session.remove(captureKey(tabId)));
});
chrome.tabs.onReplaced.addListener((_addedTabId, removedTabId) => {
  void inOrder(() => chrome.storage.session.remove(captureKey(removedTabId)));
});
chrome.permissions.onRemoved.addListener(({ origins }) => {
  if (!origins?.length) return;
  void inOrder(async () => {
    const { monitoredSites = {} } = await chrome.storage.local.get("monitoredSites");
    const revokedSites = new Set();
    for (const [origin, resourceOrigin] of Object.entries(monitoredSites)) {
      if (!await chrome.permissions.contains({ origins: [sitePattern(origin)] })) {
        delete monitoredSites[origin];
        revokedSites.add(origin);
      } else if (resourceOrigin && !await chrome.permissions.contains({ origins: [sitePattern(resourceOrigin)] })) {
        monitoredSites[origin] = null;
        revokedSites.add(origin);
      }
    }
    if (revokedSites.size) await chrome.storage.local.set({ monitoredSites });

    const session = await chrome.storage.session.get(null);
    for (const [key, capture] of Object.entries(session)) {
      if (key.startsWith("capture:") && revokedSites.has(capture.origin)) {
        await clearCapture(Number(key.slice("capture:".length)));
      }
    }
  });
});

chrome.webRequest.onHeadersReceived.addListener((details) => {
  if (details.tabId < 0 || details.frameId !== 0 || !details.documentId
    || (details.documentLifecycle && details.documentLifecycle !== "active")
    || details.statusCode < 200 || details.statusCode >= 300) return;

  const url = httpUrl(details.url);
  const site = httpUrl(details.initiator);
  if (!url || !site) return;
  const type = details.responseHeaders?.find((header) => header.name.toLowerCase() === "content-type")?.value;
  const format = mediaFormat(url, type);
  if (!format) return;

  void inOrder(async () => {
    const { monitoredSites = {} } = await chrome.storage.local.get("monitoredSites");
    if (!Object.hasOwn(monitoredSites, site.origin)
      || (url.origin !== site.origin && url.origin !== monitoredSites[site.origin])) return;

    const tab = await chrome.tabs.get(details.tabId).catch(() => null);
    const page = httpUrl(tab?.url);
    if (page?.origin !== site.origin || tab.pendingUrl) return;

    const key = captureKey(details.tabId);
    const { [key]: previous } = await chrome.storage.session.get(key);
    const entries = previous?.documentId === details.documentId && previous.pageUrl === page.href ? previous.entries : [];
    if (entries.length >= MAX_CANDIDATES || entries.some((entry) => entry.url === url.href)) return;
    entries.push({ url: url.href, format, title: candidateLabel(url), source: "network" });
    await chrome.storage.session.set({
      [key]: { origin: site.origin, pageUrl: page.href, documentId: details.documentId, entries },
    });
    await chrome.action.setBadgeBackgroundColor({ tabId: details.tabId, color: "#106556" });
    await chrome.action.setBadgeText({ tabId: details.tabId, text: String(entries.length) });
  });
}, { urls: ["http://*/*", "https://*/*"], types: ["media", "xmlhttprequest", "other"] }, ["responseHeaders"]);

async function currentPage(message) {
  const page = httpUrl(message.pageUrl);
  if (!page || !Number.isInteger(message.tabId) || message.tabId < 0) throw new Error("当前页链接无效。");
  const tab = await chrome.tabs.get(message.tabId).catch(() => null);
  if (!tab?.active || httpUrl(tab.url)?.href !== page.href || (tab.pendingUrl && tab.pendingUrl !== tab.url)) {
    throw new Error("当前标签页已变化，请重新打开拾流。");
  }
  return page;
}

async function snapshot(message) {
  const page = await currentPage(message);
  const { monitoredSites = {} } = await chrome.storage.local.get("monitoredSites");
  const enabled = Object.hasOwn(monitoredSites, page.origin)
    && await chrome.permissions.contains({ origins: [sitePattern(page.href)] });
  const key = captureKey(message.tabId);
  const { [key]: capture } = await chrome.storage.session.get(key);
  const matches = enabled && capture?.documentId === message.documentId && capture?.pageUrl === page.href;
  return {
    ok: true,
    enabled,
    resourceOrigin: enabled ? monitoredSites[page.origin] : null,
    entries: matches ? capture.entries : [],
  };
}

async function configureMonitoring(message) {
  const page = await currentPage(message);
  const resource = message.resourceOrigin ? httpUrl(message.resourceOrigin) : null;
  const previousPatterns = new Set();
  const { monitoredSites = {} } = await chrome.storage.local.get("monitoredSites");
  if (Object.hasOwn(monitoredSites, page.origin)) {
    previousPatterns.add(sitePattern(page.href));
    if (monitoredSites[page.origin]) previousPatterns.add(sitePattern(monitoredSites[page.origin]));
  }

  if (message.enabled) {
    const origins = [sitePattern(page.href)];
    if (resource) origins.push(sitePattern(resource.href));
    if (!await chrome.permissions.contains({ origins })) throw new Error("浏览器尚未授予站点权限。");
    monitoredSites[page.origin] = resource?.origin ?? null;
  } else {
    delete monitoredSites[page.origin];
  }
  await chrome.storage.local.set({ monitoredSites });

  const session = await chrome.storage.session.get(null);
  for (const [key, capture] of Object.entries(session)) {
    if (key.startsWith("capture:") && capture.origin === page.origin) {
      await clearCapture(Number(key.slice("capture:".length)));
    }
  }
  const usedPatterns = new Set([...Object.keys(monitoredSites), ...Object.values(monitoredSites).filter(Boolean)].map(sitePattern));
  const unusedPatterns = [...previousPatterns].filter((pattern) => !usedPatterns.has(pattern));
  if (unusedPatterns.length) await chrome.permissions.remove({ origins: unusedPatterns });
  return { ok: true };
}

function sendNative(request) {
  return new Promise((resolve) => {
    const port = chrome.runtime.connectNative(nativeHost);
    const timeout = setTimeout(() => finish({ ok: false, error: "桌面应用未及时响应。可以重试发送或复制链接。" }), 20000);

    function finish(response) {
      clearTimeout(timeout);
      port.disconnect();
      resolve(response);
    }

    port.onMessage.addListener((response) => {
      if (response?.ok === true && typeof response.taskId === "string" && response.taskId.trim()) {
        finish({ ok: true, taskId: response.taskId.slice(0, 512) });
      } else {
        const detail = response?.ok === false && typeof response.error === "string" && response.error.trim();
        finish({ ok: false, error: detail ? detail.slice(0, 240) : "未收到有效的桌面应用响应。" });
      }
    });
    port.onDisconnect.addListener(() => {
      clearTimeout(timeout);
      const error = chrome.runtime.lastError?.message ?? "";
      resolve({
        ok: false,
        error: /host.*(not found|forbidden|access|failed to start)|specified native messaging host/i.test(error)
          ? "无法连接拾流桌面应用。请确认已安装应用并注册浏览器连接。"
          : "与桌面应用的连接已断开。可以重试发送或复制链接。",
      });
    });
    port.postMessage(request);
  });
}

async function submit(message) {
  const page = await currentPage(message);
  const media = message.mediaUrl === undefined ? null : httpUrl(message.mediaUrl);
  if (message.mediaUrl !== undefined && !media) throw new Error("所选视频链接无效。");
  if (media) {
    const [frame] = await chrome.scripting.executeScript({
      target: { tabId: message.tabId, frameIds: [0] }, func: () => location.href,
    }).catch(() => []);
    if (!message.documentId || frame?.documentId !== message.documentId || httpUrl(frame?.result)?.href !== page.href) {
      throw new Error("视频所在的页面已变化，请重新扫描。");
    }
  }
  const pageUrl = page.href;
  const mediaUrl = media?.href;
  const key = JSON.stringify([pageUrl, mediaUrl]);
  if (submissions.has(key)) return submissions.get(key);

  const update = (requestId, taskId) => inOrder(async () => {
    const { recentSubmissions = [] } = await chrome.storage.session.get("recentSubmissions");
    const index = recentSubmissions.findIndex((entry) => entry.pageUrl === pageUrl && entry.mediaUrl === mediaUrl);
    const [existing] = index === -1 ? [] : recentSubmissions.splice(index, 1);
    const entry = { pageUrl, requestId: requestId ?? existing?.requestId ?? crypto.randomUUID() };
    if (mediaUrl) entry.mediaUrl = mediaUrl;
    if (taskId ?? existing?.taskId) entry.taskId = taskId ?? existing.taskId;
    recentSubmissions.unshift(entry);
    await chrome.storage.session.set({ recentSubmissions: recentSubmissions.slice(0, 64) });
    return entry;
  });

  const pending = (async () => {
    const entry = await update();
    if (entry.taskId) return { ok: true, taskId: entry.taskId };
    const title = typeof message.title === "string" ? message.title.trim().slice(0, 512).replace(/[\uD800-\uDBFF]$/u, "") : "";
    const request = { version: 1, requestId: entry.requestId, pageUrl, title: title || page.hostname };
    if (mediaUrl) request.mediaUrl = mediaUrl;
    const result = await sendNative(request);
    if (result.ok) await update(entry.requestId, result.taskId);
    return result;
  })();
  submissions.set(key, pending);
  try {
    return await pending;
  } finally {
    submissions.delete(key);
  }
}

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== chrome.runtime.id || sender.url !== popupUrl || !message) return;
  const actions = {
    snapshot: () => inOrder(() => snapshot(message)),
    monitor: () => inOrder(() => configureMonitoring(message)),
    submit: () => submit(message),
  };
  if (!Object.hasOwn(actions, message.action)) return;
  actions[message.action]().then(reply, (error) => reply({ ok: false, error: error.message || "操作失败，请重试。" }));
  return true;
});
