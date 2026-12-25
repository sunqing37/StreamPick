import AVFoundation
import SwiftUI

private final class CoverFrame {
    private static let cache: NSCache<NSURL, CoverFrame> = {
        let cache = NSCache<NSURL, CoverFrame>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    let image: CGImage?
    let duration: Double

    init(image: CGImage?, duration: Double) {
        self.image = image
        self.duration = duration
    }

    static func load(_ url: URL) async -> CoverFrame? {
        guard url.isFileURL else { return nil }
        if let frame = cache.object(forKey: url as NSURL) { return frame }
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite,
              duration > 0, !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 480)
        let time = CMTime(seconds: min(duration * 0.15, 5), preferredTimescale: 600)
        let image = await withTaskCancellationHandler {
            try? await generator.image(at: time).image
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
        guard !Task.isCancelled else { return nil }
        let frame = CoverFrame(image: image, duration: duration)
        if let image {
            cache.setObject(frame, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        }
        return frame
    }
}

struct VideoCover: View {
    let url: URL?
    let compact: Bool
    @State private var frame: CoverFrame?
    @AppStorage private var position: Double

    init(id: UUID, url: URL?, compact: Bool = false) {
        self.url = url
        self.compact = compact
        _position = AppStorage(wrappedValue: 0, LocalVideo.resumeKey(id))
    }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let image = frame?.image {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFill()
                } else {
                    Image(systemName: "film")
                        .font(.title2).foregroundStyle(.secondary)
                }
            }
            .clipped()
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                    if position > 0 && !compact {
                        Text("续播")
                    }
                    Spacer(minLength: 0)
                    if position > 0 {
                        Text(timestamp(position))
                    } else if let frame {
                        Text(timestamp(frame.duration))
                    }
                }
                .lineLimit(1)
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .padding(compact ? 7 : 10)
                .padding(.top, 12)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.65)],
                                           startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .bottom) {
                if position > 0, let frame {
                    ProgressView(value: min(1, position / frame.duration))
                        .progressViewStyle(.linear)
                        .tint(.mint)
                        .background(.white.opacity(0.35))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: compact ? 9 : 14, style: .continuous))
            .accessibilityLabel(position > 0 ? "从 \(timestamp(position)) 继续播放" : "播放")
            .task(id: url) {
                frame = nil
                guard let url else { return }
                let result = await CoverFrame.load(url)
                if !Task.isCancelled { frame = result }
            }
            .onDisappear { frame = nil }
    }

    private func timestamp(_ value: Double) -> String {
        Duration.seconds(value).formatted(.time(pattern: value >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
