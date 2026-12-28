const statusLine = document.querySelector("#status");
const feedback = document.querySelector("#feedback");
const items = document.querySelector("#items");

async function showPage() {
  const [tab] = await browser.tabs.query({ currentWindow: true, active: true });
  if (!/^https?:\/\//i.test(tab?.url)) throw Error();
  const page = { version: 1, pageUrl: tab.url, title: (tab.title || "").slice(0, 300) };
  const host = new URL(page.pageUrl).host;
  document.querySelector("#page-site").textContent = host;
  const pageTitle = document.querySelector("#page-title");
  pageTitle.textContent = page.title.trim() || "当前网页";
  pageTitle.title = pageTitle.textContent;
  document.querySelector("#page").hidden = false;

  function add(label, mediaUrl) {
    const button = document.createElement("button");
    button.type = "button";
    const action = mediaUrl ? document.createElement("span") : button;
    const idleLabel = mediaUrl ? "发送" : label;
    action.textContent = idleLabel;
    if (mediaUrl) {
      button.className = "media-button";
      const name = document.createElement("span");
      name.className = "media-name";
      name.textContent = label;
      name.title = label;
      action.className = "media-action";
      button.append(name, action);
      const row = document.createElement("li");
      row.append(button);
      items.append(row);
    } else {
      button.className = "page-button";
      document.querySelector("#page-action").append(button);
    }

    const request = { ...page, requestId: crypto.randomUUID() };
    if (mediaUrl) request.mediaUrl = mediaUrl;
    button.onclick = async () => {
      button.disabled = true;
      action.textContent = "发送中…";
      feedback.textContent = "";
      try {
        const response = await browser.runtime.sendMessage(request);
        if (!response?.ok) throw Error();
        action.textContent = "已暂存";
        feedback.dataset.error = "false";
        feedback.textContent = "打开拾流，确认清晰度和音轨。";
      } catch {
        button.disabled = false;
        action.textContent = idleLabel;
        feedback.dataset.error = "true";
        feedback.textContent = "暂存失败，请检查扩展或手动粘贴链接。";
      }
    };
  }
  add("发送当前页");
  try {
    const [frame] = await browser.scripting.executeScript({
      target: { tabId: tab.id },
      func: () => ({
        href: location.href,
        urls: [...new Set([...document.querySelectorAll("video,video source,a[download]")]
          .map(el => el.currentSrc || el.src || el.href)
          .filter(url => /^https?:\/\//i.test(url)))].slice(0, 30)
      })
    });
    if (frame.result.href !== page.pageUrl) throw Error();
    const urls = frame.result.urls;
    statusLine.textContent = urls.length
      ? `发现 ${urls.length} 个视频或文件链接`
      : "未发现视频或文件链接。";
    for (const url of urls) {
      const media = new URL(url);
      add(media.pathname.split("/").pop() || media.host, url);
    }
    items.hidden = !urls.length;
  } catch {
    statusLine.textContent = "无法读取视频，可授权本站后重试或发送当前页。";
  }
}

showPage().catch(() => { statusLine.textContent = "请在普通网页中打开拾流。"; });
