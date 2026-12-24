import Foundation

struct Track: Codable, Identifiable {
    let id: String
    let height: Int?
    let ext: String
    let hasVideo: Bool
    let hasAudio: Bool
    let language: String?
    let size: Int64?
    let bitrate: Int?

    init?(_ row: [String: Any]) {
        guard let id = row["format_id"] as? String,
              id.range(of: #"^[A-Za-z0-9._-]{1,100}$"#, options: .regularExpression) != nil,
              !["best", "worst", "b", "w", "bv", "ba", "all", "mergeall", "bestvideo", "bestaudio"].contains(id),
              (row["has_drm"] as? Bool) != true, row["has_drm"] as? String == nil,
              let url = row["url"] as? String, (try? PickRequest.checkedURL(url)) != nil,
              let transport = row["protocol"] as? String,
              ["http", "https", "m3u8_native", "m3u8", "http_dash_segments"].contains(transport),
              let ext = row["ext"] as? String,
              ["mov","mp4","webm","mkv","flv","m4a","aac","opus","mp3","ts","m4v","ogg"].contains(ext)
        else { return nil }
        self.id = id
        self.ext = ext
        hasVideo = row["vcodec"] as? String != "none"
        hasAudio = row["acodec"] as? String != "none"
        guard hasAudio || hasVideo else { return nil }
        height = row["height"] as? Int
        language = row["language"] as? String
        size = row["filesize"] as? Int64 ?? row["filesize_approx"] as? Int64
        bitrate = (row["tbr"] as? NSNumber)?.intValue
    }

    var label: String {
        var fields = [hasVideo ? height.map { "\($0)p" } ?? "原画" : language ?? "默认音轨", ext.uppercased()]
        if hasVideo && hasAudio { fields.append(language ?? "内置音频") }
        if let bitrate { fields.append("\(bitrate) kb/s") }
        if let size { fields.append("约 " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        fields.append(id)
        return fields.joined(separator: " · ")
    }
}

struct SourceInfo: Codable {
    let title: String
    let sharePage: URL?
    let duration: Double?
    let videos: [Track]
    let audios: [Track]

    init(_ data: Data, playback: Douyin.Playback? = nil) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["entries"] == nil,
              (root["is_live"] as? Bool) != true,
              !["is_live", "is_upcoming", "post_live"].contains(root["live_status"] as? String ?? ""),
              (root["has_drm"] as? Bool) != true
        else { throw Problem("请提供单个未受保护的点播视频，暂不支持直播或播放列表。") }
        title = playback?.video.title ?? String((root["title"] as? String ?? "视频").prefix(180))
        sharePage = playback?.page
        duration = (root["duration"] as? NSNumber)?.doubleValue
        let tracks = (root["formats"] as? [[String: Any]] ?? [root]).compactMap(Track.init)
        audios = tracks.filter { !$0.hasVideo && $0.hasAudio }.reversed()
        videos = tracks.filter { $0.hasVideo }.reversed()
        guard !videos.isEmpty else { throw Problem("未找到可保存的视频。请尝试来源提供的媒体直链。") }
    }
}

struct DownloadPlan: Codable {
    let video: Track
    let audio: Track?
    let duration: Double?
    var selector: String { video.id + (audio.map { "+" + $0.id } ?? "") }

    func validate(_ data: Data) throws {
        guard let output = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = output["streams"] as? [[String: Any]],
              let picture = streams.first(where: { $0["codec_type"] as? String == "video" }),
              let height = picture["height"] as? Int, height > 0,
              video.height == nil || height == video.height,
              let format = output["format"] as? [String: Any],
              let seconds = Double(format["duration"] as? String ?? ""), seconds.isFinite, seconds > 0
        else { throw Problem("成片分辨率或时长无效，请重新选择清晰度。") }
        if let duration, duration > 0, abs(seconds - duration) > max(2, duration * 0.02) {
            throw Problem("成片时长与来源不符，请重新解析。")
        }
        if video.hasAudio || audio != nil {
            guard let sound = streams.first(where: { $0["codec_type"] as? String == "audio" })
            else { throw Problem("未检测到目标音轨，请重新选择。") }
            if let expected = (audio ?? video).language,
               let tags = sound["tags"] as? [String: Any],
               let actual = tags["language"] as? String,
               !["und", "unknown"].contains(actual.lowercased()),
               Self.languageCode(actual) != Self.languageCode(expected) {
                throw Problem("成片音轨语言不匹配，请重新选择。")
            }
        }
    }

    private static func languageCode(_ language: String) -> String {
        let short = language.lowercased().components(separatedBy: CharacterSet(charactersIn: "-_")).first ?? ""
        let aliases = ["chi":"zh", "zho":"zh", "eng":"en", "jpn":"ja", "deu":"de",
                       "ger":"de", "kor":"ko", "spa":"es", "fra":"fr", "fre":"fr", "rus":"ru"]
        return aliases[short] ?? short
    }
}

// A runner belongs to one queue operation. Only local binary paths and fixed arguments
// reach Process. Browser data is always a single URL after the option terminator.
final class Engine: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Process?
    private var cancelled = false
    private var paused = false

    func setPaused(_ value: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let current, current.isRunning else { return false }
        let changed = value ? current.suspend() : current.resume()
        if changed { paused = value }
        return changed
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if let current, current.isRunning {
            if paused { _ = current.resume() }
            current.terminate()
        }
    }

    private func executable(_ name: String) throws -> URL {
        for prefix in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let path = prefix + "/" + name
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        throw Problem("缺少 \(name)。请先通过 Homebrew 安装 yt-dlp 和 ffmpeg。")
    }

    private let common = ["--ignore-config", "--no-plugin-dirs", "--no-playlist", "--no-cache-dir",
                          "--no-warnings", "--quiet", "--socket-timeout", "30",
                          "--match-filter", "!is_live & !has_drm"]

    private func options(fromShare: Bool) -> [String] {
        common + (fromShare ? ["--force-generic-extractor", "--user-agent", Douyin.agent] : [])
    }

    func inspect(_ url: URL, playback: Douyin.Playback?) throws -> SourceInfo {
        let data = try run("yt-dlp", options(fromShare: playback != nil) + ["--dump-single-json", "--", url.absoluteString],
                           failure: "解析失败。请检查链接是否过期、需要登录或属于受保护内容。")
        return try SourceInfo(data, playback: playback)
    }

    func download(_ url: URL, plan: DownloadPlan, in folder: URL, fromShare: Bool,
                  status: @escaping (String) -> Void) throws -> URL {
        let ffmpeg = try executable("ffmpeg")
        _ = try executable("ffprobe")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let args = options(fromShare: fromShare) + [
            "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
            "--continue", "--abort-on-unavailable-fragments",
            "-f", plan.selector, "--paths", folder.path, "--output", "video.%(ext)s",
            "--progress", "--newline", "--progress-template", "download:%(progress._percent_str)s",
            "--print", "after_move:FINAL=%(filepath)s", "--", url.absoluteString
        ]
        let out = try run("yt-dlp", args, failure: "下载中断。请检查网络、磁盘空间或重新解析选轨。", status: status)
        let lines = String(decoding: out, as: UTF8.self).components(separatedBy: .newlines)
        guard let path = lines.last(where: { $0.hasPrefix("FINAL=") })?.dropFirst(6) else {
            throw Problem("未取得指定格式，请重新解析。")
        }
        let file = URL(fileURLWithPath: String(path)).resolvingSymlinksInPath()
        guard file.deletingLastPathComponent().standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path,
              file.deletingPathExtension().lastPathComponent == "video",
              ["mp4","webm","mkv","mov","flv","ts","m4v"].contains(file.pathExtension.lowercased())
        else { throw Problem("引擎输出位置或格式异常。") }
        status("正在校验画面、音轨与时长")
        let info = try run("ffprobe", ["-v","error","-protocol_whitelist","file",
            "-show_entries","format=duration:stream=codec_type,height:stream_tags=language",
            "-of","json",file.path], failure: "无法读取成片信息，请重新解析。")
        try plan.validate(info)
        return file
    }

    static func exportDestination(for source: URL, as format: VideoFormat, in folder: URL) -> URL {
        let ext = format == .original ? source.pathExtension : format.suffix
        let base = source.deletingPathExtension().lastPathComponent
        let target = folder.appendingPathComponent(base).appendingPathExtension(ext)
        if !FileManager.default.fileExists(atPath: target.path) { return target }
        return folder.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8))").appendingPathExtension(ext)
    }

    func export(_ source: URL, as format: VideoFormat, to target: URL) throws {
        let fm = FileManager.default
        let folder = target.deletingLastPathComponent()
        let staging = folder.appendingPathComponent(".streampick-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let temp = staging.appendingPathComponent("video").appendingPathExtension(target.pathExtension)
        if format == .original {
            try fm.copyItem(at: source, to: temp)
        } else {
            var args = ["-nostdin", "-n", "-v", "error", "-xerror", "-protocol_whitelist", "file",
                        "-i", source.path, "-map", "0:V:0", "-map", "0:a?",
                        "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-pix_fmt", "yuv420p"]
            switch format {
            case .webm:
                args += ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1",
                         "-cpu-used", "4", "-c:a", "libopus", "-b:a", "160k"]
            case .avi:
                args += ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame", "-ac", "2", "-b:a", "192k"]
            default:
                args += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-c:a", "aac", "-b:a", "192k"]
                if format != .mkv { args += ["-movflags", "+faststart"] }
            }
            let original = try exportInfo(source)
            _ = try run("ffmpeg", args + [temp.path], failure: "无法转换为 \(format.rawValue)，请检查 FFmpeg 编码器和剩余空间。")
            let copy = try exportInfo(temp)
            guard original.audio == copy.audio,
                  abs(original.seconds - copy.seconds) <= max(1, original.seconds * 0.01)
            else { throw Problem("导出文件的音轨或时长不符，原视频已保留。") }
        }
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { throw CancellationError() }
        // Rename on the destination volume without replacing an existing file.
        try fm.moveItem(at: temp, to: target)
    }

    private func exportInfo(_ file: URL) throws -> (seconds: Double, audio: Int) {
        let data = try run("ffprobe", ["-v", "error", "-protocol_whitelist", "file",
            "-show_entries", "format=duration:stream=codec_type", "-of", "json", file.path],
            failure: "无法读取视频信息。")
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = result["streams"] as? [[String: Any]],
              streams.contains(where: { $0["codec_type"] as? String == "video" }),
              let format = result["format"] as? [String: Any],
              let seconds = Double(format["duration"] as? String ?? ""), seconds.isFinite, seconds > 0
        else { throw Problem("视频缺少画面或时长无效。") }
        return (seconds, streams.filter { $0["codec_type"] as? String == "audio" }.count)
    }

    private func run(_ tool: String, _ args: [String], failure: String,
                     status: ((String) -> Void)? = nil) throws -> Data {
        let task = Process()
        task.executableURL = try executable(tool)
        task.arguments = args
        task.environment = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                            "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8", "NO_COLOR": "1"]
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        do { try task.run() } catch { lock.unlock(); throw Problem("无法启动 \(tool)，请确认安装和运行权限。") }
        current = task
        paused = false
        lock.unlock()

        var data = Data()
        var exceeded = false
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            if data.count + chunk.count > 16 * 1024 * 1024 {
                if !exceeded && task.isRunning { task.terminate() }
                exceeded = true
                continue
            }
            if let status, let line = String(decoding: chunk, as: UTF8.self).split(separator: "\n").last {
                let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.range(of: #"^[0-9.]{1,6}%$"#, options: .regularExpression) != nil {
                    status("正在下载 · " + text)
                }
            }
            data.append(chunk)
        }
        task.waitUntilExit()
        lock.lock()
        defer { lock.unlock() }
        current = nil
        if cancelled { throw CancellationError() }
        if exceeded { throw Problem("来源信息过大，请使用单个视频地址。") }
        guard task.terminationStatus == 0 else { throw Problem(failure) }
        return data
    }
}
