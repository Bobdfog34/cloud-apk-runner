import Foundation

struct GitHubClient {
    enum APIError: Error, LocalizedError {
        case invalidResponse
        case http(Int, String)
        case missingArtifact
        case invalidToken

        var errorDescription: String? {
            switch self {
            case .invalidResponse: return "Некорректный ответ GitHub"
            case .http(let code, let message): return "GitHub HTTP \(code): \(message.prefix(180))"
            case .missingArtifact: return "Артефакт результата не найден"
            case .invalidToken: return "Введите GitHub Personal Access Token с правом repo"
            }
        }
    }

    struct Release: Decodable {
        let id: Int
        let tag_name: String
        let assets: [Asset]?
    }

    struct Asset: Decodable {
        let id: Int
        let name: String
    }

    private struct RunsResponse: Decodable {
        let workflow_runs: [WorkflowRun]
    }

    struct WorkflowRun: Decodable {
        let id: Int
        let created_at: String
        let status: String
        let conclusion: String?
        let html_url: URL?
    }

    private struct ArtifactsResponse: Decodable {
        let artifacts: [Artifact]
    }

    private struct Artifact: Decodable {
        let id: Int
        let name: String
        let archive_download_url: URL
        let expired: Bool?
    }

    private let token: String
    private let owner = "Bobdfog34"
    private let repo = "cloud-apk-runner"
    private let releaseTag = "apk-runner-uploads"
    private let workflowFile = "cloud-apk-runner.yml"
    private let artifactName = "apk-run-result"

    init(token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 10 else { throw APIError.invalidToken }
        self.token = trimmed
    }

    func ensureRelease() async throws -> Release {
        let url = apiURL(path: "/repos/\(owner)/\(repo)/releases/tags/\(releaseTag)")
        do {
            let (data, _) = try await send(url)
            return try decode(Release.self, from: data)
        } catch APIError.http(let code, _) where code == 404 {
            let body = try jsonBody([
                "tag_name": releaseTag,
                "name": "APK Runner Uploads",
                "body": "Temporary assets for Cloud APK Runner batch jobs.",
                "draft": false,
                "prerelease": true
            ])
            let createURL = apiURL(path: "/repos/\(owner)/\(repo)/releases")
            let (data, _) = try await send(createURL, method: "POST", body: body)
            return try decode(Release.self, from: data)
        }
    }

    func deleteAsset(named name: String, in release: Release) async throws {
        guard let asset = release.assets?.first(where: { $0.name == name }) else { return }
        let url = apiURL(path: "/repos/\(owner)/\(repo)/releases/assets/\(asset.id)")
        _ = try await send(url, method: "DELETE")
    }

    func uploadAsset(to release: Release, name: String, data: Data) async throws {
        var components = URLComponents(string: "https://uploads.github.com/repos/\(owner)/\(repo)/releases/\(release.id)/assets")!
        components.queryItems = [URLQueryItem(name: "name", value: name)]
        guard let url = components.url else { throw APIError.invalidResponse }
        _ = try await send(
            url,
            method: "POST",
            headers: ["Content-Type": "application/octet-stream"],
            body: data
        )
    }

    func dispatch(assetName: String, packageName: String, duration: Int) async throws {
        let inputs: [String: Any] = [
            "release_tag": releaseTag,
            "asset_name": assetName,
            "package_name": packageName,
            "duration": String(duration)
        ]
        let body = try jsonBody([
            "ref": "main",
            "inputs": inputs
        ])
        let url = apiURL(path: "/repos/\(owner)/\(repo)/actions/workflows/\(workflowFile)/dispatches")
        _ = try await send(url, method: "POST", body: body)
    }

    func findRun(after date: Date) async throws -> WorkflowRun? {
        let url = apiURL(path: "/repos/\(owner)/\(repo)/actions/workflows/\(workflowFile)/runs?event=workflow_dispatch&per_page=30")
        let threshold = date.addingTimeInterval(-30)
        let formatter = ISO8601DateFormatter()

        for _ in 0..<12 {
            let (data, _) = try await send(url)
            let response = try decode(RunsResponse.self, from: data)
            if let run = response.workflow_runs.first(where: { run in
                guard let created = formatter.date(from: run.created_at) else { return false }
                return created >= threshold
            }) {
                return run
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        return nil
    }

    func run(withID id: Int) async throws -> WorkflowRun? {
        let url = apiURL(path: "/repos/\(owner)/\(repo)/actions/runs/\(id)")
        let (data, _) = try await send(url)
        return try decode(WorkflowRun.self, from: data)
    }

    func downloadArtifact(runID: Int) async throws -> Data {
        let url = apiURL(path: "/repos/\(owner)/\(repo)/actions/runs/\(runID)/artifacts")
        let (data, _) = try await send(url)
        let response = try decode(ArtifactsResponse.self, from: data)
        guard let artifact = response.artifacts.first(where: {
            $0.name == artifactName && $0.expired != true
        }) else {
            throw APIError.missingArtifact
        }
        let (file, _) = try await send(artifact.archive_download_url)
        return file
    }

    private func apiURL(path: String) -> URL {
        URL(string: "https://api.github.com\(path)")!
    }

    private func send(
        _ url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? ""
            throw APIError.http(http.statusCode, message)
        }
        return (data, http)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data)
    }

    private func jsonBody(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [])
    }
}
