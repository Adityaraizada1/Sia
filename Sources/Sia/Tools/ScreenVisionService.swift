import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ScreenCaptureKit
import Vision

struct ScreenOCRLine: Equatable, Codable {
    let text: String
    /// Normalized top-left coordinates (0...1) within the captured image/window.
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct ScreenVisionContext {
    let appName: String
    let windowTitle: String
    let jpegBase64: String?
    let ocrText: String
    let ocrLines: [ScreenOCRLine]
    let capturedFrame: CGRect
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
        var capturedFrame = CGRect.zero

        // Primary path: try native macOS ScreenCaptureKit DIRECTLY!
        // NOTE: Do NOT early-abort on CGPreflightScreenCaptureAccess(), because macOS 15+ caches
        // CGPreflight as false for the entire process lifetime even after permission is toggled ON!
        if let scResult = await captureWithScreenCaptureKit(targetPID: targetApp?.processIdentifier, fullScreen: fullScreen) {
            capturedImage = scResult.image
            windowTitle = scResult.windowTitle
            capturedFrame = scResult.frame
        }

        // Fallback path: macOS screencapture CLI on a detached background thread (never blocks cooperative pool)
        if capturedImage == nil {
            capturedImage = await Task.detached(priority: .userInitiated) {
                self.captureWithScreencaptureFallback()
            }.value
            if let screen = await MainActor.run(body: { NSScreen.main?.frame }) {
                capturedFrame = screen
            }
        }

        guard var cgImage = capturedImage else {
            return ScreenVisionContext(
                appName: appName,
                windowTitle: windowTitle,
                jpegBase64: nil,
                ocrText: "",
                ocrLines: [],
                capturedFrame: .zero,
                permissionDenied: true
            )
        }

        var ocrResult = await runAppleVisionOCR(on: cgImage)
        // If single-window capture hit a tiny/empty overlay window (< 24 chars OCR), retry full display once!
        if !fullScreen && ocrResult.text.count < 24,
           let fullResult = await captureWithScreenCaptureKit(targetPID: nil, fullScreen: true) {
            let fullOCR = await runAppleVisionOCR(on: fullResult.image)
            if fullOCR.text.count > ocrResult.text.count {
                cgImage = fullResult.image
                ocrResult = fullOCR
                windowTitle = fullResult.windowTitle
                capturedFrame = fullResult.frame
            }
        }

        let imageToEncode = cgImage
        let jpegB64 = await Task.detached(priority: .userInitiated) {
            self.encodeDownscaledJPEG(cgImage: imageToEncode, maxDimension: 1280, quality: 0.72)
        }.value

        await MainActor.run {
            PermissionsManager.shared.markScreenRecordingVerifiedLive()
        }

        return ScreenVisionContext(
            appName: appName,
            windowTitle: windowTitle,
            jpegBase64: jpegB64,
            ocrText: ocrResult.text,
            ocrLines: ocrResult.lines,
            capturedFrame: capturedFrame,
            permissionDenied: false
        )
    }

    // MARK: - ScreenCaptureKit Capture

    private func captureWithScreenCaptureKit(
        targetPID: pid_t?,
        fullScreen: Bool
    ) async -> (image: CGImage, windowTitle: String, frame: CGRect)? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let siaPID = ProcessInfo.processInfo.processIdentifier

            let filter: SCContentFilter
            var capturedTitle = ""
            var capturedRect = CGRect.zero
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
                    capturedRect = window.frame
                    targetWidth = max(400, Int(window.frame.width))
                    targetHeight = max(300, Int(window.frame.height))
                } else if let display = content.displays.first {
                    let siaWindows = content.windows.filter { $0.owningApplication?.processID == siaPID }
                    filter = SCContentFilter(display: display, excludingWindows: siaWindows)
                    capturedRect = display.frame
                    targetWidth = display.width
                    targetHeight = display.height
                } else {
                    return nil
                }
            } else if let display = content.displays.first {
                let siaWindows = content.windows.filter { $0.owningApplication?.processID == siaPID }
                filter = SCContentFilter(display: display, excludingWindows: siaWindows)
                capturedRect = display.frame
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
            return (image, capturedTitle, capturedRect)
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

    private func runAppleVisionOCR(on cgImage: CGImage) async -> (text: String, lines: [ScreenOCRLine]) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    var texts: [String] = []
                    var ocrLines: [ScreenOCRLine] = []
                    for obs in observations {
                        guard let cand = obs.topCandidates(1).first?.string else { continue }
                        texts.append(cand)
                        let box = obs.boundingBox
                        // Vision uses bottom-left origin; convert to standard top-left normalized coords
                        ocrLines.append(ScreenOCRLine(
                            text: cand,
                            x: Double(box.origin.x),
                            y: Double(1.0 - box.origin.y - box.height),
                            width: Double(box.width),
                            height: Double(box.height)
                        ))
                    }
                    let joined = texts.joined(separator: "\n")
                    let trimmed = String(joined.prefix(4500)).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: (trimmed, Array(ocrLines.prefix(120))))
                } catch {
                    continuation.resume(returning: ("", []))
                }
            }
        }
    }

    // MARK: - Thread-Safe Image Compression for Multimodal Ollama

    private func encodeDownscaledJPEG(cgImage: CGImage, maxDimension: CGFloat, quality: CGFloat) -> String? {
        let origW = CGFloat(cgImage.width)
        let origH = CGFloat(cgImage.height)
        guard origW > 0, origH > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(origW, origH))
        let dstW = max(1, Int(round(origW * scale)))
        let dstH = max(1, Int(round(origH * scale)))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        guard let scaled = ctx.makeImage() else { return nil }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, scaled, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (outData as Data).base64EncodedString()
    }
}
