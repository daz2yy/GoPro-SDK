import Foundation

enum GoProBLEResponseType {
    case tlv
    case query
    case protobuf
}

struct GoProBLEResponse {
    let type: GoProBLEResponseType
    let rawData: Data
    let isSuccess: Bool
    let commandId: UInt8?
    let statusCode: UInt8?
    let payload: Data?
    let featureId: UInt8?
    let actionId: UInt8?
}

final class GoProBLEResponseManager {
    private var accumulator = BLEResponseAccumulator()

    init() {}

    func reset() {
        accumulator = BLEResponseAccumulator()
    }

    func processIncomingData(_ data: Data) throws -> GoProBLEResponse? {
        try accumulator.accumulate(data: data)
        guard accumulator.isComplete else { return nil }

        let raw = accumulator.completeData
        guard let tlv = TLVResponseParser.parse(data: raw) else {
            return GoProBLEResponse(type: .tlv,
                                    rawData: raw,
                                    isSuccess: false,
                                    commandId: nil,
                                    statusCode: nil,
                                    payload: nil,
                                    featureId: nil,
                                    actionId: nil)
        }

        return GoProBLEResponse(type: .tlv,
                                rawData: raw,
                                isSuccess: tlv.status == 0,
                                commandId: tlv.commandId,
                                statusCode: tlv.status,
                                payload: tlv.payload,
                                featureId: nil,
                                actionId: nil)
    }

    private final class BLEResponseAccumulator {
        private var rawBytes = Data()
        private var bytesRemaining = 0

        private enum HeaderType: UInt8 {
            case general = 0b00
            case ext13 = 0b01
            case ext16 = 0b10
            case reserved = 0b11
        }

        private let contMask: UInt8 = 0b10000000
        private let headerMask: UInt8 = 0b01100000
        private let generalMask: UInt8 = 0b00011111
        private let ext13Mask: UInt8 = 0b00011111

        var isComplete: Bool {
            bytesRemaining == 0 && !rawBytes.isEmpty
        }

        var completeData: Data { rawBytes }

        func accumulate(data: Data) throws {
            guard !data.isEmpty else { throw GoProBLEError.invalidResponse }
            var buffer = Array(data)

            if buffer[0] & contMask != 0 {
                buffer.removeFirst()
            } else {
                rawBytes.removeAll(keepingCapacity: true)
                let headerBits = (buffer[0] & headerMask) >> 5
                guard let headerType = HeaderType(rawValue: headerBits) else {
                    throw GoProBLEError.invalidResponse
                }

                switch headerType {
                case .general:
                    bytesRemaining = Int(buffer[0] & generalMask)
                    buffer.removeFirst()
                case .ext13:
                    guard buffer.count >= 2 else { throw GoProBLEError.invalidResponse }
                    bytesRemaining = (Int(buffer[0] & ext13Mask) << 8) + Int(buffer[1])
                    buffer.removeFirst(2)
                case .ext16:
                    guard buffer.count >= 3 else { throw GoProBLEError.invalidResponse }
                    bytesRemaining = (Int(buffer[1]) << 8) + Int(buffer[2])
                    buffer.removeFirst(3)
                case .reserved:
                    throw GoProBLEError.invalidResponse
                }
            }

            let payload = Data(buffer)
            rawBytes.append(payload)
            bytesRemaining -= payload.count
            if bytesRemaining < 0 {
                throw GoProBLEError.invalidResponse
            }
        }
    }

    private struct TLVResponseParser {
        struct TLVResponse {
            let commandId: UInt8
            let status: UInt8
            let payload: Data
        }

        static func parse(data: Data) -> TLVResponse? {
            guard data.count >= 2 else { return nil }
            let bytes = Array(data)
            let commandId = bytes[0]
            let status = bytes[1]
            let payload = data.count > 2 ? data.subdata(in: 2..<data.count) : Data()
            return TLVResponse(commandId: commandId, status: status, payload: payload)
        }
    }
}
