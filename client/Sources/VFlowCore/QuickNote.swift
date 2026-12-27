import Foundation

public struct SavedNote: Decodable, Equatable, Sendable {
    public struct Reminder: Decodable, Equatable, Sendable {
        public let title: String
        /// Giờ địa phương, dạng `2026-12-28T15:00`.
        public let due: String

        public var dueComponents: DateComponents? {
            let parts = due.split { "-T:".contains($0) }.compactMap { Int($0) }
            guard parts.count == 5 else { return nil }
            return DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])
        }

        /// "15:00 28/12"
        public var dueText: String {
            guard let c = dueComponents else { return due }
            return String(format: "%02d:%02d %d/%d", c.hour!, c.minute!, c.day!, c.month!)
        }
    }

    public let relativePath: String
    public let reminder: Reminder?
}

public struct ObsidianVault: Decodable, Equatable, Sendable {
    public let name: String
    public let path: String
}

public extension EngineAPI {
    static func noteRequest(port: Int, token: String, text: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["notes"], method: "POST", body: ["text": text])
    }

    static func parseNote(status: Int, data: Data) -> Result<SavedNote, ClientError> { decodeRoute(status: status, data: data) }

    static func vaultsRequest(port: Int, token: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["notes", "vaults"])
    }

    static func parseVaults(status: Int, data: Data) -> Result<[ObsidianVault], ClientError> {
        struct Body: Decodable { let vaults: [ObsidianVault] }
        return decodeRoute(status: status, data: data).map { (body: Body) in body.vaults }
    }
}
