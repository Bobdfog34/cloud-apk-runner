import Foundation

enum GitHubDeviceAuth {
    private static let clientID = "178c6fc778ccc68e1d6a"
    private static let scopes = "repo workflow"
    private static let codeURL = URL(string: "https://github.com/login/device/code")!
    private static let tokenURL = URL(string: "https://github.com/login/oauth/access_token")!

    enum AuthError: Error, LocalizedError {
        case invalidResponse
        case http(Int, String)
        case denied
        case expired
        case api(String)

        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "Некорректный ответ GitHub"
            case .http(let code, let message): return "GitHub HTTP \(code): \(message.prefix(180))"
            case .denied: return "Авторизация отменена"
            case .expired: return "Время авторизации истекло, попробуйте снова"
            case .api(let message): return "GitHub: \(message.prefix(180))"
            }
        }
    }

    struct DeviceCode: Decodable {
        let deviceCode: String
        let userCode: String
        let verificationURI: URL
        let expiresIn: Int
        let interval: Int

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code"
            case userCode = "user_code"
            case verificationURI = "verification_uri"
            case expiresIn = "expires_in"
            case interval
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            deviceCode = try container.decode(String.self, forKey: .deviceCode)
            userCode = try container.decode(String.self, forKey: .userCode)
            let uri = try container.decode(String.self, forKey: .verificationURI)
            guard let url = URL(string: uri) else { throw AuthError.invalidResponse }
            verificationURI = url
            expiresIn = try container.decode(Int.self, forKey: .expiresIn)
            interval = try container.decodeIfPresent(Int.self, forKey: .interval) ?? 5
        }
    }

    private struct TokenResponse: Decodable {
        let accessToken: String?
        let error: String?
        let errorDescription: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case error
            case errorDescription = "error_description"
        }
    }

    static func requestCode() async throws -> DeviceCode {
        let data = try await postForm(codeURL, fields: [
            "client_id": clientID,
            "scope": scopes
        ])
        return try decode(DeviceCode.self, from: data)
    }

    static func poll(device: DeviceCode) async throws -> String {
        let deadline = Date().addingTimeInterval(TimeInterval(device.expiresIn))
        var interval = TimeInterval(max(device.interval, 5))

        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            let data = try await postForm(tokenURL, fields: [
                "client_id": clientID,
                "device_code": device.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
            ])
            let response = try decode(TokenResponse.self, from: data)

            if let token = response.accessToken, !token.isEmpty {
                return token
            }

            switch response.error {
            case nil, "authorization_pending":
                continue
            case "slow_down":
                interval += 5
            case "access_denied":
                throw AuthError.denied
            case "expired_token":
                throw AuthError.expired
            case let error?:
                throw AuthError.api(response.errorDescription ?? error)
            }
        }

        throw AuthError.expired
    }

    private static func postForm(_ url: URL, fields: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        var components = URLComponents()
        components.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = components.query?.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AuthError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? ""
            throw AuthError.http(http.statusCode, message)
        }
        return data
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AuthError.invalidResponse
        }
    }
}
