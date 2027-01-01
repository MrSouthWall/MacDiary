import AppKit
@preconcurrency import AVFoundation
import SwiftUI

@MainActor
enum KeyboardFrameRenderer {
    static func render<V: View>(_ view: V, _ configuration: PlaybackVideoConfiguration, opaque: Bool) -> CGImage? {
        let size = CGSize(width: configuration.width, height: configuration.height)
        if #available(macOS 13, *) {
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(size)
            renderer.scale = 1
            renderer.isOpaque = opaque
            return renderer.cgImage
        }
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.cgImage
    }

    static func finish(_ export: AVAssetExportSession, to url: URL, as type: AVFileType) async throws {
        if #available(macOS 15, *) {
            try await export.export(to: url, as: type)
        } else {
            export.outputURL = url
            export.outputFileType = type
            await export.export()
            try Task.checkCancellation()
            guard export.status == .completed else {
                throw export.error ?? PlaybackVideoExportError.cannotMuxAudio("合并音轨失败")
            }
        }
    }
}
