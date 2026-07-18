import AppKit
import CoreGraphics
import CoreLocation
import Foundation

enum MacOSContext {
    @MainActor
    static func systemContext() -> SystemContextSnapshot {
        let now = Date()
        let timeZone = TimeZone.current
        let locale = Locale.current
        let locationManager = CLLocationManager()
        let authorization = locationManager.authorizationStatus
        let isAuthorized = authorization == .authorizedAlways
        let location = isAuthorized ? locationManager.location : nil

        return SystemContextSnapshot(
            capturedAt: DateFormatting.internetDateTime(now),
            localDate: DateFormatting.localDate(now, timeZone: timeZone, locale: locale),
            localTime: DateFormatting.localTime(now, timeZone: timeZone, locale: locale),
            unixTimeSeconds: Int(now.timeIntervalSince1970),
            timeZone: .init(
                identifier: timeZone.identifier,
                abbreviation: timeZone.abbreviation(for: now),
                secondsFromGMT: timeZone.secondsFromGMT(for: now),
                localizedName: timeZone.localizedName(for: .generic, locale: locale)
            ),
            locale: .init(
                identifier: locale.identifier,
                languageCode: locale.language.languageCode?.identifier,
                regionCode: locale.region?.identifier,
                preferredLanguages: Locale.preferredLanguages,
                calendar: locale.calendar.identifier.debugDescription,
                measurementSystem: locale.measurementSystem.identifier
            ),
            physicalLocation: .init(
                servicesEnabled: CLLocationManager.locationServicesEnabled(),
                authorizationStatus: locationAuthorizationName(authorization),
                latitude: location?.coordinate.latitude,
                longitude: location?.coordinate.longitude,
                horizontalAccuracyMeters: location?.horizontalAccuracy,
                measuredAt: location.map { DateFormatting.internetDateTime($0.timestamp) },
                note: isAuthorized
                    ? "Coordinates are supplied by Core Location and may be cached."
                    : "No permission prompt was shown. Locale region is not a physical location."
            ),
            host: .init(
                localizedName: Host.current().localizedName,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                architecture: machineArchitecture()
            )
        )
    }

    @MainActor
    static func applications(includeBackground: Bool) -> ApplicationsSnapshot {
        let workspace = NSWorkspace.shared
        let frontmostPID = workspace.frontmostApplication?.processIdentifier
        let applications = workspace.runningApplications
            .filter { application in
                includeBackground
                    || application.activationPolicy == .regular
                    || application.processIdentifier == frontmostPID
            }
            .map(applicationSnapshot)
            .sorted { left, right in
                if left.isFrontmost != right.isFrontmost {
                    return left.isFrontmost
                }
                return (left.name ?? left.bundleIdentifier ?? "")
                    .localizedCaseInsensitiveCompare(right.name ?? right.bundleIdentifier ?? "")
                    == .orderedAscending
            }

        return ApplicationsSnapshot(
            capturedAt: DateFormatting.internetDateTime(Date()),
            frontmostProcessIdentifier: frontmostPID.map(Int.init),
            applications: applications
        )
    }

    @MainActor
    static func whereAmI(maxWindows: Int) -> WhereAmISnapshot {
        let workspace = NSWorkspace.shared
        let frontmostApplication = workspace.frontmostApplication.map(applicationSnapshot)
        let windows = visibleWindows(limit: maxWindows)
        let normalWindows = windows.filter { $0.layer == 0 && $0.alpha > 0 }
        let pointer = NSEvent.mouseLocation
        let displays = NSScreen.screens.map(displaySnapshot)
        let pointerDisplay = displays.first { display in
            display.frame.contains(x: pointer.x, y: pointer.y)
        }?.id
        let desktopAssessment = assessDesktop(
            frontmostApplication: frontmostApplication,
            normalWindows: normalWindows
        )

        return WhereAmISnapshot(
            capturedAt: DateFormatting.internetDateTime(Date()),
            frontmostApplication: frontmostApplication,
            topmostWindow: normalWindows.first,
            visibleWindowsFrontToBack: windows,
            pointer: .init(
                x: pointer.x,
                y: pointer.y,
                displayID: pointerDisplay,
                coordinateSpace: "macOS global screen coordinates; origin is at the bottom-left of the primary display"
            ),
            displays: displays,
            desktop: desktopAssessment,
            screenRecordingPermissionGranted: CGPreflightScreenCaptureAccess(),
            limitations: [
                "macOS does not expose the active Space number through a supported public API.",
                "Desktop visibility is inferred from the frontmost app and visible layer-zero windows.",
                "Window titles may be omitted when Screen Recording permission is not granted."
            ]
        )
    }

    private static func visibleWindows(limit: Int) -> [WindowSnapshot] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawWindows = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
            as? [[String: Any]]
        else {
            return []
        }

        let applicationWindows = rawWindows.compactMap { window -> WindowSnapshot? in
            guard
                let ownerName = window[kCGWindowOwnerName as String] as? String,
                let ownerPID = window[kCGWindowOwnerPID as String] as? NSNumber,
                let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(
                    dictionaryRepresentation: boundsDictionary as CFDictionary
                )
            else {
                return nil
            }

            return WindowSnapshot(
                windowID: (window[kCGWindowNumber as String] as? NSNumber)?.intValue,
                ownerName: ownerName,
                ownerProcessIdentifier: ownerPID.intValue,
                title: window[kCGWindowName as String] as? String,
                layer: (window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                alpha: (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
                bounds: rectangleSnapshot(bounds)
            )
        }

        return Array(
            applicationWindows
                .filter {
                    $0.layer == 0
                        && $0.alpha > 0
                        && $0.bounds.width >= 50
                        && $0.bounds.height >= 50
                }
                .prefix(limit)
        )
    }

    private static func assessDesktop(
        frontmostApplication: ApplicationSnapshot?,
        normalWindows: [WindowSnapshot]
    ) -> DesktopAssessment {
        if normalWindows.isEmpty {
            return .init(
                likelyVisible: true,
                confidence: "medium",
                reason: "No visible layer-zero application windows were found."
            )
        }

        if frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            let finderHasWindow = normalWindows.contains {
                $0.ownerProcessIdentifier == frontmostApplication?.processIdentifier
            }
            return .init(
                likelyVisible: !finderHasWindow,
                confidence: finderHasWindow ? "low" : "medium",
                reason: finderHasWindow
                    ? "Finder is frontmost and has a visible window; the Desktop may still be partially visible."
                    : "Finder is frontmost without a visible Finder window."
            )
        }

        return .init(
            likelyVisible: false,
            confidence: "medium",
            reason: "A non-Finder application is frontmost with visible layer-zero windows."
        )
    }

    private static func applicationSnapshot(_ application: NSRunningApplication) -> ApplicationSnapshot {
        ApplicationSnapshot(
            processIdentifier: Int(application.processIdentifier),
            name: application.localizedName,
            bundleIdentifier: application.bundleIdentifier,
            activationPolicy: activationPolicyName(application.activationPolicy),
            isFrontmost: application.isActive,
            isHidden: application.isHidden,
            launchDate: application.launchDate.map(DateFormatting.internetDateTime),
            executablePath: application.executableURL?.path
        )
    }

    private static func displaySnapshot(_ screen: NSScreen) -> DisplaySnapshot {
        let displayID = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?
            .uint32Value

        return DisplaySnapshot(
            id: displayID,
            name: screen.localizedName,
            frame: rectangleSnapshot(screen.frame),
            visibleFrame: rectangleSnapshot(screen.visibleFrame),
            scaleFactor: screen.backingScaleFactor,
            isMain: screen == NSScreen.main
        )
    }

    private static func rectangleSnapshot(_ rectangle: CGRect) -> RectangleSnapshot {
        .init(
            x: rectangle.origin.x,
            y: rectangle.origin.y,
            width: rectangle.width,
            height: rectangle.height
        )
    }

    private static func activationPolicyName(
        _ activationPolicy: NSApplication.ActivationPolicy
    ) -> String {
        switch activationPolicy {
        case .regular: "regular"
        case .accessory: "accessory"
        case .prohibited: "prohibited"
        @unknown default: "unknown"
        }
    }

    private static func locationAuthorizationName(
        _ authorization: CLAuthorizationStatus
    ) -> String {
        switch authorization {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorizedAlways: "authorizedAlways"
        @unknown default: "unknown"
        }
    }

    private static func machineArchitecture() -> String {
#if arch(arm64)
        "arm64"
#elseif arch(x86_64)
        "x86_64"
#else
        "unknown"
#endif
    }
}

private enum DateFormatting {
    static func internetDateTime(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func localDate(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        formatted(date, format: "yyyy-MM-dd", timeZone: timeZone, locale: locale)
    }

    static func localTime(_ date: Date, timeZone: TimeZone, locale: Locale) -> String {
        formatted(date, format: "HH:mm:ss", timeZone: timeZone, locale: locale)
    }

    private static func formatted(
        _ date: Date,
        format: String,
        timeZone: TimeZone,
        locale: Locale
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}

struct SystemContextSnapshot: Codable, Sendable {
    let capturedAt: String
    let localDate: String
    let localTime: String
    let unixTimeSeconds: Int
    let timeZone: TimeZoneSnapshot
    let locale: LocaleSnapshot
    let physicalLocation: PhysicalLocationSnapshot
    let host: HostSnapshot
}

struct TimeZoneSnapshot: Codable, Sendable {
    let identifier: String
    let abbreviation: String?
    let secondsFromGMT: Int
    let localizedName: String?
}

struct LocaleSnapshot: Codable, Sendable {
    let identifier: String
    let languageCode: String?
    let regionCode: String?
    let preferredLanguages: [String]
    let calendar: String
    let measurementSystem: String
}

struct PhysicalLocationSnapshot: Codable, Sendable {
    let servicesEnabled: Bool
    let authorizationStatus: String
    let latitude: Double?
    let longitude: Double?
    let horizontalAccuracyMeters: Double?
    let measuredAt: String?
    let note: String
}

struct HostSnapshot: Codable, Sendable {
    let localizedName: String?
    let operatingSystem: String
    let architecture: String
}

struct ApplicationsSnapshot: Codable, Sendable {
    let capturedAt: String
    let frontmostProcessIdentifier: Int?
    let applications: [ApplicationSnapshot]
}

struct ApplicationSnapshot: Codable, Sendable {
    let processIdentifier: Int
    let name: String?
    let bundleIdentifier: String?
    let activationPolicy: String
    let isFrontmost: Bool
    let isHidden: Bool
    let launchDate: String?
    let executablePath: String?
}

struct WhereAmISnapshot: Codable, Sendable {
    let capturedAt: String
    let frontmostApplication: ApplicationSnapshot?
    let topmostWindow: WindowSnapshot?
    let visibleWindowsFrontToBack: [WindowSnapshot]
    let pointer: PointerSnapshot
    let displays: [DisplaySnapshot]
    let desktop: DesktopAssessment
    let screenRecordingPermissionGranted: Bool
    let limitations: [String]
}

struct WindowSnapshot: Codable, Sendable {
    let windowID: Int?
    let ownerName: String
    let ownerProcessIdentifier: Int
    let title: String?
    let layer: Int
    let alpha: Double
    let bounds: RectangleSnapshot
}

struct PointerSnapshot: Codable, Sendable {
    let x: Double
    let y: Double
    let displayID: UInt32?
    let coordinateSpace: String
}

struct DisplaySnapshot: Codable, Sendable {
    let id: UInt32?
    let name: String
    let frame: RectangleSnapshot
    let visibleFrame: RectangleSnapshot
    let scaleFactor: Double
    let isMain: Bool
}

struct RectangleSnapshot: Codable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    func contains(x: Double, y: Double) -> Bool {
        x >= self.x && x <= self.x + width && y >= self.y && y <= self.y + height
    }
}

struct DesktopAssessment: Codable, Sendable {
    let likelyVisible: Bool
    let confidence: String
    let reason: String
}
