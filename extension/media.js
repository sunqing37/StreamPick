export const MAX_CANDIDATES = 30;

const pathFormats = new Map([
  ["m3u8", "HLS"], ["m3u", "HLS"], ["mpd", "DASH"],
  ["mp4", "MP4"], ["m4v", "M4V"], ["webm", "WebM"], ["mov", "MOV"],
  ["ogv", "Ogg"], ["mkv", "MKV"], ["avi", "AVI"], ["flv", "FLV"],
]);
const mimeFormats = new Map([
  ["application/dash+xml", "DASH"], ["application/vnd.apple.mpegurl", "HLS"],
  ["application/x-mpegurl", "HLS"], ["audio/mpegurl", "HLS"], ["audio/x-mpegurl", "HLS"],
  ["video/mp4", "MP4"], ["video/webm", "WebM"], ["video/quicktime", "MOV"],
]);

export function httpUrl(value) {
  if (typeof value !== "string" || value.length > 16384) return null;
  try {
    const url = new URL(value);
    return ["https:", "http:"].includes(url.protocol) && !url.username && !url.password
      && url.href.length <= 16384 ? url : null;
  } catch {
    return null;
  }
}

export function sitePattern(value) {
  const url = httpUrl(value);
  return url ? `${url.protocol}//${url.hostname}/*` : null;
}

export function mediaFormat(url, type = "", name = "", knownVideo = false) {
  const extension = (value) => value.match(/\.([a-z0-9]+)$/i)?.[1].toLowerCase();
  const pathExtension = extension(url.pathname);
  const filename = url.pathname.split("/").at(-1);
  const mime = type.split(";", 1)[0].trim().toLowerCase();
  if (["m4s", "cmfv", "cmfa", "ts", "m2ts", "key"].includes(pathExtension)
    || mime === "video/mp2t") return null;
  if (!knownVideo && /^(?:init|(?:seg(?:ment)?|chunk|fragment)[-_.]?\d+)\.mp4$/i.test(filename)) return null;
  return mimeFormats.get(mime) ?? pathFormats.get(pathExtension) ?? pathFormats.get(extension(name))
    ?? (knownVideo || mime.startsWith("video/") ? "视频" : null);
}

export function candidateLabel(url) {
  const name = url.pathname.split("/").filter(Boolean).at(-1);
  if (!name) return url.hostname;
  try {
    return decodeURIComponent(name);
  } catch {
    return name;
  }
}
