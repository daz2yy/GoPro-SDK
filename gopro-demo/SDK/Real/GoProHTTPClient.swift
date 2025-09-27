import Foundation

struct GoProHTTPError: Error, LocalizedError {
    enum Kind {
        case invalidResponse
        case cameraRejected(String)
        case unreachable
        case decodingFailed
    }

    let kind: Kind
    let statusCode: Int?
    let underlying: Error?

    var errorDescription: String? {
        switch kind {
        case .invalidResponse:
            return "Invalid response from camera"
        case .cameraRejected(let message):
            return "Camera rejected request: \(message)"
        case .unreachable:
            return "Camera not reachable"
        case .decodingFailed:
            return "Unable to decode camera response"
        }
    }
}

/// Minimal HTTP client for GoPro's OpenGoPro endpoints. Source of truth: https://gopro.github.io/OpenGoPro/http
final class GoProHTTPClient {
    private struct MediaListResponse: Decodable {
        struct Folder: Decodable {
            struct File: Decodable {
                let n: String
                let mod: String?
                let cre: String?
                let size: Int?
                let dur: Double?

                enum CodingKeys: String, CodingKey {
                    case n
                    case mod
                    case cre
                    case size = "s"
                    case dur
                }
            }

            let d: String
            let fs: [File]
        }

        let media: [Folder]
    }

    private struct SettingValueResponse: Decodable {
        let value: Int
    }

    private struct SettingOptionsResponse: Decodable {
        struct Option: Decodable {
            let value: Int
            let label: String
        }

        let options: [Option]
    }

    private struct StatusResponse: Decodable {
        let status: [String: Int]
    }

    private struct StorageInfoResponse: Decodable {
        let freeBytes: Int
        let totalBytes: Int?

        enum CodingKeys: String, CodingKey {
            case freeBytes = "free_bytes"
            case totalBytes = "total_bytes"
        }
    }

    private struct InfoResponse: Decodable {
        let firmwareVersion: String?
        let serialNumber: String?
        let modelNumber: String?

        enum CodingKeys: String, CodingKey {
            case firmwareVersion = "fw_version"
            case serialNumber = "serial_number"
            case modelNumber = "model_number"
        }
    }

    private let session: URLSession
    private(set) var baseURL: URL

    init(baseURL: URL = URL(string: "http://10.5.5.9:8080")!, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    func updateBaseURL(_ url: URL) {
        baseURL = url
    }

    // MARK: - Control

    func claimControl() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/execute", query: [
            URLQueryItem(name: "p1", value: "gpControl"),
            URLQueryItem(name: "a", value: "claim")
        ])
    }

    func releaseControl() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/execute", query: [
            URLQueryItem(name: "p1", value: "gpControl"),
            URLQueryItem(name: "a", value: "unclaim")
        ])
    }

    func keepAlive() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/execute", query: [
            URLQueryItem(name: "p1", value: "gpControl"),
            URLQueryItem(name: "a", value: "heartbeat")
        ])
    }

    func startPreview() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/execute", query: [
            URLQueryItem(name: "p1", value: "gpStream"),
            URLQueryItem(name: "a", value: "proto_v2"),
            URLQueryItem(name: "cmd", value: "gpStreamStart")
        ])
    }

    func stopPreview() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/execute", query: [
            URLQueryItem(name: "p1", value: "gpStream"),
            URLQueryItem(name: "a", value: "proto_v2"),
            URLQueryItem(name: "cmd", value: "gpStreamStop")
        ])
    }

    func startRecording() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/command/shutter", query: [
            URLQueryItem(name: "p", value: "1")
        ])
    }

    func stopRecording() async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/command/shutter", query: [
            URLQueryItem(name: "p", value: "0")
        ])
    }

    func setMode(_ mode: CaptureMode) async throws {
        let mapping: (mode: Int, subMode: Int) = {
            switch mode {
            case .video: return (0, 0) // Video / default
            case .photo: return (1, 0) // Photo / Single
            case .timelapse: return (2, 0) // Timelapse / TimeWarp (default)
            }
        }()

        try await sendSimpleCommand(path: "/gp/gpControl/command/sub_mode", query: [
            URLQueryItem(name: "mode", value: String(mapping.mode)),
            URLQueryItem(name: "sub_mode", value: String(mapping.subMode))
        ])
    }

    func loadPreset(id: Int) async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/execute", query: [
            URLQueryItem(name: "p1", value: "preset"),
            URLQueryItem(name: "a", value: "load"),
            URLQueryItem(name: "id", value: String(id))
        ])
    }

    // MARK: - Settings

    func fetchSettingValue(settingId: Int) async throws -> Int {
        let (data, _) = try await send(path: "/gp/gpControl/setting/\(settingId)", method: "GET")
        do {
            return try JSONDecoder().decode(SettingValueResponse.self, from: data).value
        } catch {
            throw GoProHTTPError(kind: .decodingFailed, statusCode: nil, underlying: error)
        }
    }

    func fetchSettingOptions(settingId: Int) async throws -> [SettingOption] {
        let (data, _) = try await send(path: "/gp/gpControl/setting/options", method: "GET", query: [URLQueryItem(name: "setting", value: String(settingId))])
        do {
            let response = try JSONDecoder().decode(SettingOptionsResponse.self, from: data)
            return response.options.map { opt in
                SettingOption(value: .text(opt.label), numericValue: opt.value)
            }
        } catch {
            throw GoProHTTPError(kind: .decodingFailed, statusCode: nil, underlying: error)
        }
    }

    func setSetting(settingId: Int, numericValue: Int) async throws {
        try await sendSimpleCommand(path: "/gp/gpControl/setting/\(settingId)/\(numericValue)", query: [])
    }

    // MARK: - Media

    func fetchMediaList() async throws -> [MediaItem] {
        let (data, _) = try await send(path: "/gp/gpMediaList", method: "GET")
        do {
            let response = try JSONDecoder().decode(MediaListResponse.self, from: data)
            let formatter = ISO8601DateFormatter()
            let now = Date()
            return response.media.flatMap { folder -> [MediaItem] in
                folder.fs.map { file in
                    let captured = (file.cre.flatMap { formatter.date(from: $0) }) ?? now
                    let sizeBytes = Measurement(value: Double(file.size ?? 0), unit: UnitInformationStorage.bytes)
                    let remotePath = "\(folder.d)/\(file.n)"
                    return MediaItem(name: file.n,
                                     type: file.n.uppercased().hasSuffix(".MP4") ? .video : .photo,
                                     size: sizeBytes,
                                     duration: file.dur,
                                     capturedAt: captured,
                                     remotePath: remotePath)
                }
            }
        } catch {
            throw GoProHTTPError(kind: .decodingFailed, statusCode: nil, underlying: error)
        }
    }

    func fetchThumbnail(for item: MediaItem) async throws -> Data {
        let path = "/videos/DCIM/\(item.remotePath)"
        let (data, _) = try await send(path: path, method: "GET", query: [URLQueryItem(name: "size", value: "thumbnail")])
        return data
    }

    func downloadMedia(_ item: MediaItem, progressHandler: ((Double) -> Void)? = nil) async throws -> URL {
        let path = "/videos/DCIM/\(item.remotePath)"
        let url = baseURL.appendingPathComponent(path)

        let (tempURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw GoProHTTPError(kind: .invalidResponse, statusCode: (response as? HTTPURLResponse)?.statusCode, underlying: nil)
        }

        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(item.name)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        progressHandler?(1.0)
        return destination
    }

    func deleteMedia(_ item: MediaItem) async throws {
        let path = "/gp/gpControl/command/storage/delete"
        let query = [URLQueryItem(name: "p", value: "/DCIM/\(item.remotePath)")]
        try await sendSimpleCommand(path: path, query: query)
    }

    // MARK: - Status & info

    func fetchCameraInfo() async throws -> (firmware: String?, battery: Int?, freeStorageBytes: Int?) {
        async let infoData = send(path: "/gp/gpControl/info", method: "GET")
        async let statusData = send(path: "/gp/gpControl/status", method: "GET")
        async let storageData = send(path: "/gp/gpControl/storage/sd/info", method: "GET")

        let (info, status, storage) = try await (infoData, statusData, storageData)

        let firmware: String?
        do {
            firmware = try JSONDecoder().decode(InfoResponse.self, from: info.0).firmwareVersion
        } catch {
            firmware = nil
        }

        let battery: Int?
        do {
            let statusResponse = try JSONDecoder().decode(StatusResponse.self, from: status.0)
            if let precise = statusResponse.status["68"] { // Battery percent (OpenGoPro)
                battery = precise
            } else if let legacy = statusResponse.status["2"] {
                // Legacy mapping (0-4). Multiply to approximate percent.
                battery = Int(Double(legacy) / 4.0 * 100.0)
            } else {
                battery = nil
            }
        } catch {
            battery = nil
        }

        let freeBytes: Int?
        do {
            freeBytes = try JSONDecoder().decode(StorageInfoResponse.self, from: storage.0).freeBytes
        } catch {
            freeBytes = nil
        }

        return (firmware, battery, freeBytes)
    }

    // MARK: - Private helpers

    @discardableResult
    private func sendSimpleCommand(path: String, query: [URLQueryItem]) async throws -> Data {
        let (data, response) = try await send(path: path, method: "GET", query: query)
        guard let http = response as? HTTPURLResponse else {
            throw GoProHTTPError(kind: .invalidResponse, statusCode: nil, underlying: nil)
        }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "Unexpected status \(http.statusCode)"
            throw GoProHTTPError(kind: .cameraRejected(message), statusCode: http.statusCode, underlying: nil)
        }
        return data
    }

    private func send(path: String,
                      method: String,
                      query: [URLQueryItem] = [],
                      body: Data? = nil,
                      headers: [String: String] = [:]) async throws -> (Data, URLResponse) {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw GoProHTTPError(kind: .unreachable, statusCode: nil, underlying: nil)
        }
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw GoProHTTPError(kind: .unreachable, statusCode: nil, underlying: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        headers.forEach { key, value in
            request.addValue(value, forHTTPHeaderField: key)
        }

        do {
            return try await session.data(for: request)
        } catch {
            throw GoProHTTPError(kind: .unreachable, statusCode: nil, underlying: error)
        }
    }
}
