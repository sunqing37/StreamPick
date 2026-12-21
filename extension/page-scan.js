(() => {
  const entries = [];
  let hasBlobVideo = false;
  let hasProtectedVideo = false;

  for (const video of document.querySelectorAll("video")) {
    if (video.mediaKeys) {
      hasProtectedVideo = true;
      continue;
    }
    const title = video.getAttribute("aria-label") || video.title;
    hasBlobVideo ||= video.currentSrc.startsWith("blob:") || video.src.startsWith("blob:");
    if (video.currentSrc) entries.push({ url: video.currentSrc, title, source: "video" });
    if (video.src && video.src !== video.currentSrc) entries.push({ url: video.src, title, source: "video" });
    for (const source of video.querySelectorAll("source[src]")) {
      if (source.src) entries.push({ url: source.src, type: source.type, title, source: "video" });
    }
    if (entries.length >= 120) break;
  }

  for (const link of document.querySelectorAll("a[href]")) {
    if (entries.length >= 160) break;
    const name = link.getAttribute("download") || "";
    const type = link.getAttribute("type") || "";
    const path = link.pathname || "";
    if (!link.hasAttribute("download") && !type && !/\.(mp4|m4v|webm|mov|ogv|mkv|avi|flv|m3u8?|mpd)$/i.test(path)) continue;
    entries.push({ url: link.href, type, name, title: link.textContent.trim().slice(0, 100), source: "link" });
  }

  return { pageUrl: location.href, entries: entries.slice(0, 160), hasBlobVideo, hasProtectedVideo };
})();
