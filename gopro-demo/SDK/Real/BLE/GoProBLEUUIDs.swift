import Foundation
import CoreBluetooth

enum GoProBLEMode {
    case video
    case photo
    case timelapse
}

enum GoProBLEResolution {
    case p1080
    case p27k
    case p4k
}

enum GoProBLEFps {
    case fps24
    case fps30
    case fps60
    case fps120
    case fps240
}

struct GoProBLEUUIDs {
    private static let baseTemplate = "B5F9XXXX-AA8D-11E3-9046-0002A5D5C51B"

    private static func uuid(_ hex: String) -> CBUUID {
        let string = baseTemplate.replacingOccurrences(of: "XXXX", with: hex)
        return CBUUID(string: string)
    }

    static let mainService = CBUUID(string: "FEA6")
    static let controlService = uuid("0070")
    static let networkService = uuid("0090")
    static let wifiApService = uuid("0001")

    static let commandRequest = uuid("0072")
    static let commandResponse = uuid("0073")
    static let settingsRequest = uuid("0074")
    static let settingsResponse = uuid("0075")
    static let queryRequest = uuid("0076")
    static let queryResponse = uuid("0077")
    static let wifiSSID = uuid("0002")
    static let wifiPassword = uuid("0003")

    static let wifiEnable = Data([0x03, 0x17, 0x01, 0x01])
    static let wifiDisable = Data([0x03, 0x17, 0x00, 0x00])

    static let shutterOn = Data([0x03, 0x01, 0x01, 0x01])
    static let shutterOff = Data([0x03, 0x01, 0x01, 0x00])
    static let modeVideo = Data([0x04, 0x3E, 0x02, 0x03, 0xE8])
    static let modePhoto = Data([0x04, 0x3E, 0x02, 0x03, 0xE9])
    static let modeTimelapse = Data([0x04, 0x3E, 0x02, 0x03, 0xEA])

    static let res1080 = Data([0x03, 0x02, 0x01, 0x09])
    static let res27k = Data([0x03, 0x02, 0x01, 0x04])
    static let res4k = Data([0x03, 0x02, 0x01, 0x01])

    static let fps24 = Data([0x03, 0x03, 0x01, 0x0A])
    static let fps30 = Data([0x03, 0x03, 0x01, 0x08])
    static let fps60 = Data([0x03, 0x03, 0x01, 0x05])
    static let fps120 = Data([0x03, 0x03, 0x01, 0x01])
    static let fps240 = Data([0x03, 0x03, 0x01, 0x00])
}

extension GoProBLEMode {
    var commandData: Data {
        switch self {
        case .video:
            return GoProBLEUUIDs.modeVideo
        case .photo:
            return GoProBLEUUIDs.modePhoto
        case .timelapse:
            return GoProBLEUUIDs.modeTimelapse
        }
    }
}

extension GoProBLEResolution {
    var commandData: Data {
        switch self {
        case .p1080:
            return GoProBLEUUIDs.res1080
        case .p27k:
            return GoProBLEUUIDs.res27k
        case .p4k:
            return GoProBLEUUIDs.res4k
        }
    }
}

extension GoProBLEFps {
    var commandData: Data {
        switch self {
        case .fps24:
            return GoProBLEUUIDs.fps24
        case .fps30:
            return GoProBLEUUIDs.fps30
        case .fps60:
            return GoProBLEUUIDs.fps60
        case .fps120:
            return GoProBLEUUIDs.fps120
        case .fps240:
            return GoProBLEUUIDs.fps240
        }
    }
}
