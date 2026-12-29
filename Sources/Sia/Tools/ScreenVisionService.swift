import Foundation
import AppKit
import CoreGraphics
import ScreenCaptureKit
import Vision

struct ScreenVisionContext {
    let appName: String
    let windowTitle: String
    let jpegBase64: String?
    let ocrText: String
    let permissionDenied: Bool
}

/// Captures the user's active window or display locally (via ScreenCaptureKit) and extracts
/// both a compact JPEG (for local multimodal Ollama VLMs) and on-device Apple Vision OCR text
/// (so text-only local models and offline mode can read errors, articles, and UI accurately).
final class ScreenVisionService: @unchecked Sendable {
    static let shared = ScreenVisionService()

    private init() {}

    func captureActiveScreen(
        targetApp: NSRunningApplication?,
        fullScreen: Bool = false
    ) async -> ScreenVisionContext {
        let appName = targetApp?.localizedName
            ?? NSWorkspace.shared.frontmostApplication?.localizedName
            ?? "Desktop"

        var capturedImage: CGImage?
        var windowTitle = ""

        // Primary path: try native macOS ScreenCaptureKit DIRECTLY!
        // NOTE: Do NOT early-abort on CGPreflightScreenCaptureAccess(), because macOS 15+ caches
        // CGPreflight as false for the entire process lifetime even after permission is toggled ON!
        if let scResult = await captureWithScreenCaptureKit(targetPID: targetApp?.processIdentifier, fullScreen: fullScreen) {
            capturedImage = scResult.image
            windowTitle = scResult.windowTitle
        }

        // Fallback path: macOS screencapture CLI to a private temp file (deleted immediately)
        if capturedImage == nil {
            capturedImage = captureWithScreencaptureFallback()
        }

        guard var cgImage = capturedImage else {
            // Do NOT fire a duplicate CGRequestScreenCaptureAccess() popup (ScreenCaptureKit already
            // handles TCC prompting when needed). Simply report denial cleanly.
            return ScreenVisionContext(
                appName: appName,
                windowTitle: windowTitle,
                jpegBase64: nil,
                ocrText: "",
                permissionDenied: true
            )
        }

        var ocrText = await runAppleVisionOCR(on: cgImage)
        // If single-window capture hit a tiny/empty overlay window (< 24 chars OCR), retry full display once!
        if !fullScreen && ocrText.count < 24,
           let fullResult = await captureWithScreenCaptureKit(targetPID: nil, fullScreen: true) {
            let fullOCR = await runAppleVisionOCR(on: fullResult.image)
            if fullOCR.count > ocrText.count {
                cgImage = fullResult.image
                ocrText = fullOCR
            }
        }

        let jpegB64 = encodeDownscaledJPEG(cgImage: cgImage, maxDimension: 1280, quality: 0.72)

        return ScreenVisionContext(
            appName: appName,
            windowTitle: windowTitle,
            jpegBase64: jpegB64,
            ocrText: ocrText,
            permissionDenied: false
        )
    }

    // MARK: - ScreenCaptureKit Capture

    private func captureWithScreenCaptureKit(
        targetPID: pid_t?,
        fullScreen: Bool
    ) async -> (image: CGImage, windowTitle: String)? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let siaPID = ProcessInfo.processInfo.processIdentifier

            let filter: SCContentFilter
            var capturedTitle = ""
            var targetWidth = 1440
            var targetHeight = 900

            if !fullScreen,
               let pid = targetPID,
               pid != siaPID {
                // Pick the LARGEST visible main window of the target app (avoids tiny browser popovers/helpers!)
                let candidates = content.windows.filter {
                    $0.owningApplication?.processID == pid &&
                    $0.isOnScreen &&
                    $0.frame.width >= 200 &&
                    $0.frame.height >= 150 &&
                    $0.windowLayer == 0
                }.sorted { lhs, rhs in
                    let lhsHasTitle = !(lhs.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let rhsHasTitle = !(rhs.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if lhsHasTitle != rhsHasTitle { return lhsHasTitle }
                    return (lhs.frame.width * lhs.frame.height) > (rhs.frame.width * rhs.frame.height)
                }

                if let window = candidates.first {
                    filter = SCContentFilter(desktopIndependentWindow: window)
                    capturedTitle = window.title ?? ""
                    targetWidth = max(400, Int(window.frame.width))
                    targetHeight = max(300, Int(window.frame.height))
                } else if let display = content.displays.first {
                    let siaWindows = content.windows.filter { $0.owningApplication?.processID == siaPID }
                    filter = SCContentFilter(display: display, excludingWindows: siaWindows)
                    targetWidth = display.width
                    targetHeight = display.height
                } else {
                    return nil
                }
            } else if let display = content.displays.first {
                let siaWindows = content.windows.filter { $0.owningApplication?.processID == siaPID }
                filter = SCContentFilter(display: display, excludingWindows: siaWindows)
                targetWidth = display.width
                targetHeight = display.height
            } else {
                return nil
            }

            let config = SCStreamConfiguration()
            // Cap capture resolution at 1600px on longest edge for speed + clean OCR
            let maxEdge = 1600.0
            let scale = min(1.0, maxEdge / Double(max(targetWidth, targetHeight)))
            config.width = max(320, Int(Double(targetWidth) * scale))
            config.height = max(240, Int(Double(targetHeight) * scale))
            config.showsCursor = false
            config.capturesAudio = false

            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
            return (image, capturedTitle)
        } catch {
            NSLog("[Sia Vision] ScreenCaptureKit note: %@", error.localizedDescription)
            return nil
        }
    }

    private func captureWithScreencaptureFallback() -> CGImage? {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sia-vision-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-x", "-t", "png", tmpURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let data = try? Data(contentsOf: tmpURL),
                  let nsImg = NSImage(data: data) else {
                return nil
            }
            var rect = CGRect(origin: .zero, size: nsImg.size)
            return nsImg.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        } catch {
            return nil
        }
    }

    // MARK: - On-Device Apple Vision OCR

    private func runAppleVisionOCR(on cgImage: CGImage) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                    let joined = lines.joined(separator: "\n")
                    // Cap OCR text to keep local LLM context crisp and fast
                    let trimmed = String(joined.prefix(4500)).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: trimmed)
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    // MARK: - Image Compression for Multimodal Ollama

    private func encodeDownscaledJPEG(cgImage: CGImage, maxDimension: CGFloat, quality: CGFloat) -> String? {
        let origW = CGFloat(cgImage.width)
        let origH = CGFloat(cgImage.height)
        guard origW > 0, origH > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(origW, origH))
        let dstSize = NSSize(width: round(origW * scale), height: round(origH * scale))

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(dstSize.width),
            pixelsHigh: Int(dstSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            let srcImg = NSImage(cgImage: cgImage, size: NSSize(width: origW, height: origH))
            srcImg.draw(in: NSRect(origin: .zero, size: dstSize))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            return nil
        }
        return jpegData.base64EncodedString()
    }
}
