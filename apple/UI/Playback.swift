import AVKit
import Combine
import SwiftUI

struct LocalVideo: Identifiable {
    let id: UUID
    let title: String
    let url: URL
    var offlinePackage = false

    // The sandbox path can change and an MP4 copy can replace the original for playback.
    static func resumeKey(_ id: UUID) -> String { "playback.position.\(id.uuidString)" }

    static func forget(_ id: UUID) {
        UserDefaults.standard.removeObject(forKey: resumeKey(id))
    }
}

@MainActor
private final class PlaybackSession: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var failure: String?
    @Published private(set) var loading = true
    private var subscriptions = Set<AnyCancellable>()
    private var video: LocalVideo?

    func start(_ video: LocalVideo) async {
        stop()
        failure = nil
        loading = true
        guard video.url.isFileURL, FileManager.default.isReadableFile(atPath: video.url.path) else {
            failure = "视频已移动或删除，请重新下载。"
            return
        }
        let asset = AVURLAsset(url: video.url)
        #if os(iOS)
        if video.offlinePackage && asset.assetCache?.isPlayableOffline != true {
            failure = "离线包已失效，请删除后重新下载。"
            return
        }
        #endif
        let duration: Double
        do {
            guard try await asset.load(.isPlayable),
                  try await !asset.loadTracks(withMediaType: .video).isEmpty else {
                throw Problem("设备不支持此视频格式。")
            }
            duration = try await asset.load(.duration).seconds
            try Task.checkCancellation()
            #if os(iOS)
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            #endif
        } catch {
            if !Task.isCancelled { failure = "系统无法播放此视频，请检查文件和编码格式。" }
            return
        }
        self.video = video
        let item = AVPlayerItem(asset: asset)
        item.publisher(for: \.status).receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    let seconds = UserDefaults.standard.double(forKey: LocalVideo.resumeKey(video.id))
                    if seconds > 0, seconds < duration - 2 {
                        self.player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
                    }
                    self.loading = false
                    self.player.play()
                case .failed:
                    self.fail()
                default: break
                }
            }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.fail() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { _ in LocalVideo.forget(video.id) }.store(in: &subscriptions)
        player.replaceCurrentItem(with: item)
    }

    private func fail() {
        stop()
        failure = "播放中断，请重试或检查视频文件。"
    }

    func save() {
        guard !loading, let video, let item = player.currentItem else { return }
        let time = item.currentTime().seconds
        let duration = item.duration.seconds
        guard time.isFinite, duration.isFinite, duration > 0 else { return }
        if time < 1 || time >= duration - 2 {
            LocalVideo.forget(video.id)
        } else {
            UserDefaults.standard.set(time, forKey: LocalVideo.resumeKey(video.id))
        }
    }

    func stop() {
        guard video != nil else { return }
        player.pause()
        save()
        subscriptions.removeAll()
        player.replaceCurrentItem(with: nil)
        video = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    #if os(macOS)
    func skip(_ interval: Double) {
        guard let duration = player.currentItem?.duration.seconds, duration.isFinite else { return }
        let seconds = min(duration, max(0, player.currentTime().seconds + interval))
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }
    #endif
}

struct PlaybackView: View {
    let video: LocalVideo
    @StateObject private var session = PlaybackSession()
    @State private var attempt = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(video.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") { dismiss() }
                    }
                }
                #else
                .toolbar {
                    ToolbarItemGroup {
                        Button("后退 10 秒", systemImage: "gobackward.10") { session.skip(-10) }
                            .keyboardShortcut(.leftArrow, modifiers: [])
                            .disabled(session.loading || session.failure != nil)
                        Button("前进 10 秒", systemImage: "goforward.10") { session.skip(10) }
                            .keyboardShortcut(.rightArrow, modifiers: [])
                            .disabled(session.loading || session.failure != nil)
                    }
                }
                #endif
        }
        .task(id: attempt) { await session.start(video) }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in session.save() }
        .onChange(of: phase) { _, next in
            if next != .active { session.save() }
        }
        .onDisappear { session.stop() }
    }

    @ViewBuilder
    private var content: some View {
        if let failure = session.failure {
            ContentUnavailableView {
                Label("无法播放", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("重试") { attempt += 1 }
                #if os(macOS)
                Button("用默认应用打开") {
                    if !NSWorkspace.shared.open(video.url) {
                        NSWorkspace.shared.activateFileViewerSelecting([video.url])
                    }
                }
                #endif
            }
        } else {
            NativePlayer(player: session.player)
                .background(.black)
                .overlay {
                    if session.loading { ProgressView().tint(.white) }
                }
        }
    }
}

private let playbackSpeeds: [AVPlaybackSpeed] = [Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2].map {
    AVPlaybackSpeed(rate: $0, localizedName: $0 == 1 ? "正常" : "\($0)×")
}

#if os(iOS)
private struct NativePlayer: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.speeds = playbackSpeeds
        controller.allowsPictureInPicturePlayback = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player = nil
    }
}
#else
private struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.speeds = playbackSpeeds
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}
#endif
