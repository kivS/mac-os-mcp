import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum ScreenCaptureService {
    static func capture(
        target: ScreenshotTarget,
        displayID: UInt32?,
        bundleIdentifier: String?,
        processIdentifier: Int?,
        windowID: UInt32?,
        showsCursor: Bool,
        maxPixelDimension: Int
    ) async throws -> CapturedScreenshot {
        try requireScreenRecordingPermission()
        // Establish the process's WindowServer connection before constructing
        // desktop-independent window filters in a command-line executable.
        let mainDisplayID = CGMainDisplayID()
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: true
        )

        switch target {
        case .display:
            let resolvedDisplayID = displayID ?? mainDisplayID
            guard let display = content.displays.first(where: {
                $0.displayID == resolvedDisplayID
            }) else {
                throw ScreenshotError.targetNotFound(
                    "Display \(resolvedDisplayID) is not available."
                )
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let configuration = streamConfiguration(
                filter: filter,
                widthInPoints: CGFloat(display.width),
                heightInPoints: CGFloat(display.height),
                showsCursor: showsCursor,
                maxPixelDimension: maxPixelDimension
            )
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: configuration
            )
            return try capturedScreenshot(
                image: image,
                target: "display",
                displayID: display.displayID,
                windowID: nil,
                bundleIdentifier: nil,
                bounds: display.frame
            )

        case .application:
            let resolvedPID: pid_t?
            if let processIdentifier {
                resolvedPID = pid_t(processIdentifier)
            } else if let bundleIdentifier {
                resolvedPID = content.applications.first(where: {
                    $0.bundleIdentifier == bundleIdentifier
                })?.processID
            } else {
                resolvedPID = await MainActor.run {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier
                }
            }

            guard let resolvedPID,
                  let window = bestWindow(
                      in: content.windows,
                      processIdentifier: resolvedPID
                  )
            else {
                throw ScreenshotError.targetNotFound(
                    "No visible application window matched the requested application."
                )
            }
            return try await capture(
                window: window,
                showsCursor: showsCursor,
                maxPixelDimension: maxPixelDimension
            )

        case .window:
            guard let windowID,
                  let window = content.windows.first(where: { $0.windowID == windowID })
            else {
                throw ScreenshotError.targetNotFound(
                    "Window \(windowID.map(String.init) ?? "<missing>") is not available."
                )
            }
            return try await capture(
                window: window,
                showsCursor: showsCursor,
                maxPixelDimension: maxPixelDimension
            )
        }
    }

    static func selectAndCaptureArea(
        timeoutSeconds: Int,
        maxPixelDimension: Int
    ) async throws -> CapturedScreenshot {
        try requireScreenRecordingPermission()
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-os-mcp-area-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-s", "-x", "-t", "png", outputURL.path]
        try process.run()

        do {
            try await waitForInteractiveCapture(
                process,
                timeoutSeconds: timeoutSeconds
            )
        } catch {
            if process.isRunning { process.terminate() }
            throw error
        }

        guard process.terminationStatus == 0 else {
            throw ScreenshotError.cancelled
        }
        guard let source = CGImageSourceCreateWithURL(outputURL as CFURL, nil),
              let originalImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ScreenshotError.captureFailed(
                "The selected area did not produce a readable screenshot."
            )
        }
        let image = try resizedIfNeeded(
            originalImage,
            maxPixelDimension: maxPixelDimension
        )

        let captureBounds = CGRect(
            x: 0,
            y: 0,
            width: originalImage.width,
            height: originalImage.height
        )

        return try capturedScreenshot(
            image: image,
            target: "interactiveArea",
            displayID: nil,
            windowID: nil,
            bundleIdentifier: nil,
            bounds: captureBounds
        )
    }

    private static func waitForInteractiveCapture(
        _ process: Process,
        timeoutSeconds: Int
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    process.terminationHandler = { _ in
                        continuation.resume()
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeoutSeconds))
                throw ScreenshotError.timedOut
            }

            do {
                _ = try await group.next()
                group.cancelAll()
            } catch {
                if process.isRunning { process.terminate() }
                group.cancelAll()
                throw error
            }
        }
    }

    private static func capture(
        window: SCWindow,
        showsCursor: Bool,
        maxPixelDimension: Int
    ) async throws -> CapturedScreenshot {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = streamConfiguration(
            filter: filter,
            widthInPoints: window.frame.width,
            heightInPoints: window.frame.height,
            showsCursor: showsCursor,
            maxPixelDimension: maxPixelDimension
        )
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: configuration
        )
        return try capturedScreenshot(
            image: image,
            target: "window",
            displayID: nil,
            windowID: window.windowID,
            bundleIdentifier: window.owningApplication?.bundleIdentifier,
            bounds: window.frame
        )
    }

    private static func streamConfiguration(
        filter: SCContentFilter,
        widthInPoints: CGFloat,
        heightInPoints: CGFloat,
        showsCursor: Bool,
        maxPixelDimension: Int
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(SCShareableContent.info(for: filter).pointPixelScale)
        let nativeWidth = max(1, Int((widthInPoints * scale).rounded()))
        let nativeHeight = max(1, Int((heightInPoints * scale).rounded()))
        let nativeMaximum = max(nativeWidth, nativeHeight)
        let outputScale = nativeMaximum > maxPixelDimension
            ? Double(maxPixelDimension) / Double(nativeMaximum)
            : 1
        configuration.width = max(1, Int((Double(nativeWidth) * outputScale).rounded()))
        configuration.height = max(1, Int((Double(nativeHeight) * outputScale).rounded()))
        configuration.showsCursor = showsCursor
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        return configuration
    }

    private static func bestWindow(
        in windows: [SCWindow],
        processIdentifier: pid_t
    ) -> SCWindow? {
        windows.first {
            $0.owningApplication?.processID == processIdentifier
                && $0.isOnScreen
                && $0.windowLayer == 0
                && $0.frame.width >= 50
                && $0.frame.height >= 50
        }
    }

    private static func capturedScreenshot(
        image: CGImage,
        target: String,
        displayID: UInt32?,
        windowID: UInt32?,
        bundleIdentifier: String?,
        bounds: CGRect
    ) throws -> CapturedScreenshot {
        .init(
            pngData: try pngData(from: image),
            metadata: .init(
                capturedAt: ISO8601DateFormatter().string(from: Date()),
                target: target,
                pixelWidth: image.width,
                pixelHeight: image.height,
                displayID: displayID,
                windowID: windowID,
                bundleIdentifier: bundleIdentifier,
                bounds: .init(
                    x: bounds.origin.x,
                    y: bounds.origin.y,
                    width: bounds.width,
                    height: bounds.height
                )
            )
        )
    }

    private static func pngData(from image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw ScreenshotError.captureFailed("Could not create a PNG destination.")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ScreenshotError.captureFailed("Could not encode the screenshot as PNG.")
        }
        return data as Data
    }

    private static func resizedIfNeeded(
        _ image: CGImage,
        maxPixelDimension: Int
    ) throws -> CGImage {
        let nativeMaximum = max(image.width, image.height)
        guard nativeMaximum > maxPixelDimension else { return image }

        let scale = Double(maxPixelDimension) / Double(nativeMaximum)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw ScreenshotError.captureFailed("Could not resize the screenshot.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resized = context.makeImage() else {
            throw ScreenshotError.captureFailed("Could not finish resizing the screenshot.")
        }
        return resized
    }

    private static func requireScreenRecordingPermission() throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw ScreenshotError.permissionRequired(
                "Screen Recording permission is required. Enable it for the MCP client or mac-os-mcp in System Settings → Privacy & Security → Screen & System Audio Recording, then restart the client."
            )
        }
    }

}

enum ScreenshotTarget: String {
    case display
    case application
    case window
}

struct CapturedScreenshot {
    let pngData: Data
    let metadata: ScreenshotMetadata
}

struct ScreenshotMetadata: Codable, Sendable {
    let capturedAt: String
    let target: String
    let pixelWidth: Int
    let pixelHeight: Int
    let displayID: UInt32?
    let windowID: UInt32?
    let bundleIdentifier: String?
    let bounds: RectangleSnapshot
}

enum ScreenshotError: LocalizedError {
    case permissionRequired(String)
    case targetNotFound(String)
    case captureFailed(String)
    case cancelled
    case timedOut

    var errorDescription: String? {
        switch self {
        case .permissionRequired(let message),
             .targetNotFound(let message),
             .captureFailed(let message): message
        case .cancelled: "Area screenshot cancelled by the user."
        case .timedOut: "Area screenshot selection timed out."
        }
    }
}
