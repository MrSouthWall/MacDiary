@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import Combine

@MainActor
final class KeyboardVideoPlayer: ObservableObject {
    private let player = AVPlayer()
    private var videoOutput: AVPlayerItemVideoOutput?
    private var lastBuffer: CVPixelBuffer?
    private var frameTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var securityScopedURL: URL?
    private let videoExporter = KeyboardCinemaVideoExporter()

    @Published private(set) var pixelFrame = KeyboardPixelFrame.blank
    @Published private(set) var videoURL: URL?
    @Published private(set) var videoTitle: String?
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var isVideoExportInProgress = false
    @Published private(set) var videoExportProgress = 0.0
    @Published private(set) var errorMessage: String?
    @Published var exportNotice: DataTransferNotice?

    @Published var loops = true
    @Published var colorMode: KeyboardPixelColorMode = .color {
        didSet { renderCurrentFrame() }
    }
    @Published var framingMode: KeyboardVideoFramingMode = .fill {
        didSet { renderCurrentFrame() }
    }
    @Published var isInverted = false {
        didSet { renderCurrentFrame() }
    }

    var hasVideo: Bool { player.currentItem != nil }
    var avPlayer: AVPlayer { player }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    var currentTimeTitle: String { Self.timeTitle(currentTime) }
    var durationTitle: String { Self.timeTitle(duration) }

    init() {
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = true
    }

    func loadDemoIfNeeded() {
        if !hasVideo, !isLoading { loadDemo() }
    }

    func loadDemo() {
        guard let url = Bundle.main.url(forResource: "Aurora", withExtension: "mp4") else { return }
        loadVideo(from: url, title: "极光 · MacDiary")
    }

    func suspend() {
        loadTask?.cancel()
        if isLoading {
            player.replaceCurrentItem(with: nil)
            isLoading = false
            videoOutput = nil
            stopAccessingSecurityScopedResource()
        }
        pause()
    }

    func loadVideo(
        from url: URL,
        title: String? = nil,
        autoplay: Bool = true,
        initialColorMode: KeyboardPixelColorMode = .color
    ) {
        guard !isVideoExportInProgress else { return }
        pause()
        loadTask?.cancel()
        stopAccessingSecurityScopedResource()
        colorMode = initialColorMode

        if url.startAccessingSecurityScopedResource() {
            securityScopedURL = url
        }

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ])
        item.add(output)
        lastBuffer = nil
        videoOutput = output
        player.replaceCurrentItem(with: item)

        videoURL = url
        videoTitle = title ?? url.deletingPathExtension().lastPathComponent
        duration = 0
        currentTime = 0
        pixelFrame = .blank
        errorMessage = nil
        isLoading = true

        loadTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            do {
                guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
                    throw PlaybackVideoExportError.noVideo
                }
                let loadedDuration = try await asset.load(.duration)
                guard !Task.isCancelled, self.player.currentItem === item else { return }
                let seconds = loadedDuration.seconds
                guard seconds.isFinite, seconds > 0 else {
                    throw KeyboardVideoError.invalidDuration
                }
                self.duration = seconds
                self.isLoading = false
                await self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, self.player.currentItem === item else { return }
                if autoplay {
                    self.play()
                } else {
                    self.renderSoon()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.player.replaceCurrentItem(with: nil)
                self.videoOutput = nil
                self.stopAccessingSecurityScopedResource()
                self.errorMessage = L10n.format("无法读取视频，%@", error.localizedDescription)
            }
        }
    }

    func togglePlayback() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard hasVideo, !isLoading else { return }
        if duration > 0, currentTime >= duration - 0.05 {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = 0
        }
        player.play()
        isPlaying = true
        startFrameUpdates()
    }

    func pause() {
        player.pause()
        isPlaying = false
        frameTask?.cancel()
        frameTask = nil
        renderCurrentFrame()
    }

    func seek(to fraction: Double) {
        guard duration > 0 else { return }
        let seconds = min(max(fraction, 0), 1) * duration
        currentTime = seconds
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        renderSoon()
    }

    func exportVideo(settings: PlaybackVideoSettings, to url: URL) {
        guard let videoURL,
              let videoTitle,
              hasVideo,
              !isLoading,
              !isVideoExportInProgress else { return }

        guard videoURL.resolvingSymlinksInPath() != url.resolvingSymlinksInPath() else {
            exportNotice = DataTransferNotice(title: "请选择其他位置", message: "导出视频不能覆盖正在播放的原片。")
            return
        }
        isVideoExportInProgress = true
        videoExportProgress = 0
        let source = KeyboardCinemaExportSource(
            url: videoURL,
            title: videoTitle,
            colorMode: colorMode,
            framingMode: framingMode,
            isInverted: isInverted
        )
        let exporter = videoExporter

        exportTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await exporter.export(
                    source: source,
                    settings: settings,
                    to: url
                ) { [weak self] progress in
                    self?.videoExportProgress = progress
                }
                self.exportNotice = DataTransferNotice(
                    title: L10n.text("像素视频已导出"),
                    message: L10n.format(
                        "已导出 %@ 键盘像素视频；原片含音轨时已保留原声。",
                        settings.shortTitle
                    )
                )
            } catch is CancellationError {
                self.exportNotice = DataTransferNotice(
                    title: L10n.text("已取消录制"),
                    message: L10n.text("未完成的视频文件已移除。")
                )
            } catch {
                self.exportNotice = DataTransferNotice(
                    title: L10n.text("像素视频导出失败"),
                    message: error.localizedDescription
                )
            }
            self.isVideoExportInProgress = false
            self.videoExportProgress = 0
            self.exportTask = nil
        }
    }

    func cancelVideoExport() {
        exportTask?.cancel()
    }

    private func startFrameUpdates() {
        frameTask?.cancel()
        frameTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.updatePlaybackFrame()
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    private func updatePlaybackFrame() {
        let seconds = player.currentTime().seconds
        if seconds.isFinite {
            currentTime = min(max(seconds, 0), duration)
        }
        renderCurrentFrame()

        guard duration > 0, currentTime >= duration - 0.04 else { return }
        if loops {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = 0
            player.play()
        } else {
            pause()
            currentTime = duration
        }
    }

    private func renderCurrentFrame() {
        guard let videoOutput else { return }
        let itemTime = player.currentTime()
        if let buffer = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
            lastBuffer = buffer
        }
        guard let pixelBuffer = lastBuffer else { return }

        pixelFrame = KeyboardPixelFrame(
            pixelBuffer: pixelBuffer,
            colorMode: colorMode,
            framingMode: framingMode,
            isInverted: isInverted
        )
    }

    private func renderSoon() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }
            self?.renderCurrentFrame()
        }
    }

    private func stopAccessingSecurityScopedResource() {
        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
    }

    private static func timeTitle(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0 else { return "0:00" }
        let totalSeconds = Int(time.rounded(.down))
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }
}

private enum KeyboardVideoError: LocalizedError {
    case invalidDuration

    var errorDescription: String? {
        switch self {
        case .invalidDuration: L10n.text("视频时长无效")
        }
    }
}
