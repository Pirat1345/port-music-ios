import Foundation

public enum PingStatus: Equatable {
    case idle
    case pinging
    case success(url: String, latencyMs: Int, detail: String)
    case failure(reason: String)
}

public final class ServerPingService {
    public static let shared = ServerPingService()
    private init() {}

    public static func normalize(rawInput: String) -> String {
        return PortOriginSecurity.normalizeServerURL(rawInput)
    }

    public func ping(rawInput: String) async -> PingStatus {
        let normalized = Self.normalize(rawInput: rawInput)
        guard let baseURL = URL(string: normalized), let host = baseURL.host, !host.isEmpty else {
            return .failure(reason: "Ungültige Server-Adresse oder IP.")
        }

        let session = PortOriginSecurity.makePolicySession(
            ephemeral: true,
            timeoutRequest: 4.0,
            timeoutResource: 5.0
        )
        defer { session.finishTasksAndInvalidate() }

        let candidates = [
            baseURL.appendingPathComponent("api/health"),
            baseURL.appendingPathComponent("api/state"),
            baseURL
        ]

        let startTime = CFAbsoluteTimeGetCurrent()

        for candidateURL in candidates {
            var request = URLRequest(url: candidateURL)
            request.httpMethod = "GET"
            request.setValue("PortMusic-iOS/1.0", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    continue
                }

                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)

                // 200..299, 401 (Auth required) confirm the Port Music server is active
                if (200...299).contains(httpResponse.statusCode) || httpResponse.statusCode == 401 {
                    var detail = "Server antwortet (\(httpResponse.statusCode))"
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        if let status = json["status"] as? String {
                            detail = "Status: \(status)"
                        } else if let version = json["version"] as? String {
                            detail = "Version: \(version)"
                        }
                    }
                    var effectiveBase = normalized
                    if let resolvedURL = httpResponse.url,
                       let resolvedScheme = resolvedURL.scheme,
                       let resolvedHost = resolvedURL.host {
                        var comps = URLComponents()
                        comps.scheme = resolvedScheme
                        comps.host = resolvedHost
                        comps.port = resolvedURL.port
                        if let rebuilt = comps.url?.absoluteString {
                            effectiveBase = rebuilt.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        }
                    }
                    return .success(url: effectiveBase, latencyMs: max(elapsedMs, 1), detail: detail)
                }
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain {
                    switch nsError.code {
                    case NSURLErrorTimedOut:
                        return .failure(reason: "Zeitüberschreitung: Der Server hat nicht rechtzeitig geantwortet.")
                    case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
                        return .failure(reason: "Verbindung verweigert: Bitte stelle sicher, dass der Port Music Server läuft.")
                    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
                        return .failure(reason: "Host nicht gefunden: Bitte überprüfe die IP-Adresse oder den Hostnamen.")
                    case NSURLErrorAppTransportSecurityRequiresSecureConnection:
                        return .failure(reason: "Sicherheitsrichtlinie (ATS): HTTPS erforderlich oder HTTP-Ausnahme aktivieren.")
                    default:
                        break
                    }
                }
            }
        }

        return .failure(reason: "Server konnte unter dieser Adresse nicht erreicht werden.")
    }
}
