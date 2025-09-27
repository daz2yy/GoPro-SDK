import Foundation

/// Represents a filter passed to scanning. Extend as real SDK wiring grows.
public struct ScanFilter: Equatable {
    public let serialSuffix: String?
    public let model: CameraModel?

    public init(serialSuffix: String? = nil, model: CameraModel? = nil) {
        self.serialSuffix = serialSuffix
        self.model = model
    }
}

public struct DiscoveredCamera: Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let model: CameraModel
    public let signalStrength: Int

    public init(id: UUID = UUID(), name: String, model: CameraModel, signalStrength: Int) {
        self.id = id
        self.name = name
        self.model = model
        self.signalStrength = signalStrength
    }
}

public struct ConnectedCamera: Equatable {
    public let camera: DiscoveredCamera
    public let firmwareVersion: String
    public let batteryPercent: Int
    public let storageRemaining: Measurement<UnitInformationStorage>

    public init(camera: DiscoveredCamera,
                firmwareVersion: String,
                batteryPercent: Int,
                storageRemaining: Measurement<UnitInformationStorage>) {
        self.camera = camera
        self.firmwareVersion = firmwareVersion
        self.batteryPercent = batteryPercent
        self.storageRemaining = storageRemaining
    }
}

public struct MediaItem: Identifiable, Equatable {
    public enum MediaType: String {
        case photo
        case video
    }

    public let id: UUID
    public let name: String
    public let type: MediaType
    public let size: Measurement<UnitInformationStorage>
    public let duration: TimeInterval?
    public let capturedAt: Date
    public let remotePath: String

    public init(id: UUID = UUID(),
                name: String,
                type: MediaType,
                size: Measurement<UnitInformationStorage>,
                duration: TimeInterval?,
                capturedAt: Date,
                remotePath: String) {
        self.id = id
        self.name = name
        self.type = type
        self.size = size
        self.duration = duration
        self.capturedAt = capturedAt
        self.remotePath = remotePath
    }
}

public enum CaptureMode: String, CaseIterable, Identifiable {
    case video
    case photo
    case timelapse

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .video: return "Video"
        case .photo: return "Photo"
        case .timelapse: return "Timelapse"
        }
    }
}

public enum CameraModel: String, CaseIterable, Identifiable {
    case hero9 = "HERO 9"
    case hero10 = "HERO 10"
    case hero11 = "HERO 11"
    case hero11Mini = "HERO 11 Mini"
    case hero12 = "HERO 12"
    case hero13 = "HERO 13"
    case max2 = "MAX 2"

    public var id: String { rawValue }

    public var supportsBitDepth: Bool {
        switch self {
        case .hero9: return false
        default: return true
        }
    }

    public var supportsVideoPerformanceMode: Bool {
        switch self {
        case .hero12, .hero13: return true
        default: return false
        }
    }
}

public enum CameraConnectionStatus: Equatable {
    case disconnected
    case scanning
    case connecting(to: DiscoveredCamera)
    case connected(camera: ConnectedCamera)
    case busy(reason: String)
    case encoding
}

public struct CameraState: Equatable {
    public let status: CameraConnectionStatus
    public let claimedControl: Bool
    public let remainingStorage: Measurement<UnitInformationStorage>?
    public let batteryPercent: Int?
    public let isApEnabled: Bool
    public let isPreviewStreaming: Bool

    public init(status: CameraConnectionStatus,
                claimedControl: Bool,
                remainingStorage: Measurement<UnitInformationStorage>? = nil,
                batteryPercent: Int? = nil,
                isApEnabled: Bool = false,
                isPreviewStreaming: Bool = false) {
        self.status = status
        self.claimedControl = claimedControl
        self.remainingStorage = remainingStorage
        self.batteryPercent = batteryPercent
        self.isApEnabled = isApEnabled
        self.isPreviewStreaming = isPreviewStreaming
    }
}

public enum SettingID: String, CaseIterable, Identifiable {
    case resolution
    case frameRate
    case lens
    case bitrate
    case hypersmooth

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .resolution: return "Resolution"
        case .frameRate: return "Frame Rate"
        case .lens: return "Lens"
        case .bitrate: return "Bitrate"
        case .hypersmooth: return "HyperSmooth"
        }
    }
}

public enum SettingValue: Equatable, CustomStringConvertible {
    case bool(Bool)
    case int(Int)
    case text(String)

    public var description: String {
        switch self {
        case .bool(let value): return value ? "On" : "Off"
        case .int(let value): return "\(value)"
        case .text(let value): return value
        }
    }
}

public struct SettingOption: Identifiable, Equatable {
    public let id: UUID
    public let value: SettingValue
    public let numericValue: Int?

    public init(id: UUID = UUID(), value: SettingValue, numericValue: Int? = nil) {
        self.id = id
        self.value = value
        self.numericValue = numericValue
    }
}

public enum GoProError: Error, LocalizedError, Equatable {
    case transportUnavailable
    case cameraBusy
    case controlNotClaimed
    case featureUnsupported
    case userCancelled
    case mediaNotFound
    case unexpected

    public var errorDescription: String? {
        switch self {
        case .transportUnavailable: return "Connection unavailable"
        case .cameraBusy: return "Camera busy"
        case .controlNotClaimed: return "Control not claimed"
        case .featureUnsupported: return "Feature unsupported"
        case .userCancelled: return "Operation cancelled"
        case .mediaNotFound: return "Media not found"
        case .unexpected: return "Unexpected error"
        }
    }
}
