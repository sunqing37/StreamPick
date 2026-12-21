const statusLine = document.querySelector("#status");

async function showPage() {
  const [tab] = await browser.tabs.query({ currentWindow: true, active: true });
  if (!/^https?:\/\//i.test(tab?.url)) throw Error();
  const page = { version: 1, pageUrl: tab.url, title: (tab.title || "").slice(0, 300) };
  function add(label, mediaUrl) {
    const button = document.createElement("button");
    button.textContent = label;
    const request = { ...page, requestId: crypto.randomUUID() };
    if (mediaUrl) request.mediaUrl = mediaUrl;
    button.onclick = async () => {
      button.disabled = true;
      try {
        const response = await browser.runtime.sendMessage(request);
        if (!response?.ok) throw Error();
        button.textContent = "已暂存 · 待导入";
        statusLine.textContent = "打开拾流，确认清晰度和音轨。";
      } catch {
        button.disabled = false;
        statusLine.textContent = "暂存失败，请检查扩展或手动粘贴链接。";
      }
    };
    document.querySelector("#items").append(button);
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
    statusLine.textContent = "发现 " + frame.result.urls.length + " 个视频或文件链接";
    frame.result.urls.forEach((url, i) => add((i + 1) + " · " + new URL(url).pathname.split("/").pop(), url));
  } catch {
    statusLine.textContent = "无法读取视频，可授权本站后重试或发送当前页。";
  }
}

showPage().catch(() => { statusLine.textContent = "请在普通网页中打开拾流。"; });
