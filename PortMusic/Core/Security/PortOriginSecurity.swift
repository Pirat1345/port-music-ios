import Foundation

/// URLSession-Delegate, das Authorization- und Session-Header bei Cross-Origin-Redirects entfernt.
public final class PortRedirectStrippingDelegate: NSObject, URLSessionTaskDelegate {
    public static let shared = PortRedirectStrippingDelegate()

    private override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var sanitized = request
        if let originalURL = task.originalRequest?.url,
           let nextURL = request.url,
           !PortOriginSecurity.haveSameOrigin(originalURL, nextURL) {
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "x-session-token")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }
}

public enum PortOriginSecurity {
    public static func isLocalOrLANHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if host.isEmpty { return false }
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".lan") {
            return true
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 && octets.allSatisfy({ (0...255).contains($0) }) {
            let a = octets[0], b = octets[1]
            if a == 127 || a == 10 || a == 0 { return true }
            if a == 192 && b == 168 { return true }
            if a == 172 && (16...31).contains(b) { return true }
            if a == 169 && b == 254 { return true }
            if a == 100 && (64...127).contains(b) { return true }
            return false
        }
        if host.contains(":") && (host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:")) {
            return true
        }
        return false
    }

    public static func normalizeServerURL(_ rawInput: String) -> String {
        var trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let lower = trimmed.lowercased()
        if !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            let hostPart = trimmed
                .split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
                .first
                .map(String.init) ?? trimmed
            let hostOnly: String = {
                if hostPart.hasPrefix("[") {
                    if let endBracket = hostPart.firstIndex(of: "]") {
                        return String(hostPart[hostPart.index(after: hostPart.startIndex)..<endBracket])
                    }
                    return hostPart
                }
                return hostPart.split(separator: ":", maxSplits: 1).first.map(String.init) ?? hostPart
            }()
            let scheme = isLocalOrLANHost(hostOnly) ? "http://" : "https://"
            trimmed = scheme + trimmed
        }

        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    public static func normalizeWebSocketBaseURL(_ rawInput: String) -> String {
        let httpBase = normalizeServerURL(rawInput)
        if httpBase.lowercased().hasPrefix("https://") {
            return "wss://" + String(httpBase.dropFirst("https://".count))
        }
        if httpBase.lowercased().hasPrefix("http://") {
            return "ws://" + String(httpBase.dropFirst("http://".count))
        }
        return httpBase
    }

    public static func effectivePort(for url: URL) -> Int? {
        if let explicit = url.port { return explicit }
        switch url.scheme?.lowercased() {
        case "https", "wss": return 443
        case "http", "ws": return 80
        default: return nil
        }
    }

    public static func haveSameOrigin(_ a: URL, _ b: URL) -> Bool {
        guard let hostA = a.host?.lowercased(), let hostB = b.host?.lowercased(),
              let schemeA = a.scheme?.lowercased(), let schemeB = b.scheme?.lowercased() else {
            return false
        }
        return schemeA == schemeB && hostA == hostB && effectivePort(for: a) == effectivePort(for: b)
    }

    public static func isSameServerOrigin(_ targetURL: URL, serverURL: String?) -> Bool {
        guard let rawServer = serverURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawServer.isEmpty else {
            return false
        }
        let normalizedBase = normalizeServerURL(rawServer)
        guard let serverBaseURL = URL(string: normalizedBase) else {
            return false
        }
        return haveSameOrigin(targetURL, serverBaseURL)
    }

    public static func attachSessionAuthIfSameOrigin(
        to request: inout URLRequest,
        token: String?,
        serverURL: String?
    ) {
        guard let targetURL = request.url,
              let tok = token, !tok.isEmpty,
              isSameServerOrigin(targetURL, serverURL: serverURL) else {
            return
        }
        request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        request.setValue(tok, forHTTPHeaderField: "x-session-token")
    }

    public static func makePolicySession(
        ephemeral: Bool = true,
        timeoutRequest: TimeInterval = 10.0,
        timeoutResource: TimeInterval = 20.0,
        isDownload: Bool = false
    ) -> URLSession {
        let cfg = ephemeral ? URLSessionConfiguration.ephemeral : URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = timeoutRequest
        cfg.timeoutIntervalForResource = timeoutResource
        cfg.httpAdditionalHeaders = [
            "User-Agent": "PortMusic-iOS",
            "X-Device-Model": "iPhone"
        ]
        PortNetworkFirewall.applyPolicy(to: cfg, isDownload: isDownload)
        return URLSession(configuration: cfg, delegate: PortRedirectStrippingDelegate.shared, delegateQueue: nil)
    }

    public static let sharedPolicySession: URLSession = makePolicySession(
        ephemeral: false,
        timeoutRequest: 10.0,
        timeoutResource: 25.0,
        isDownload: false
    )

    /// Bereinigt Inline- und Remote-SVG-Avatare von Skripten, Event-Handlern und externen Referenzen.
    public static func sanitizedSVG(_ rawSvg: String) -> String? {
        let trimmed = rawSvg.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 512_000 else { return nil }
        guard trimmed.range(of: "<svg\\b", options: [.regularExpression, .caseInsensitive]) != nil else {
            return nil
        }

        var cleaned = trimmed
        let blockPatterns = [
            "(?is)<script\\b[^>]*>.*?</script>",
            "(?is)<script\\b[^>]*/?>",
            "(?is)<foreignObject\\b[^>]*>.*?</foreignObject>",
            "(?is)<(iframe|object|embed|applet|meta|link|base)\\b[^>]*>.*?</\\1>",
            "(?is)<(iframe|object|embed|applet|meta|link|base)\\b[^>]*/?>",
            "(?is)\\bon[a-z0-9_\\-]+\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s>]+)",
            "(?is)(?:xlink:)?href\\s*=\\s*(?:\"(?:javascript:|vbscript:|https?:|//)[^\"]*\"|'(?:javascript:|vbscript:|https?:|//)[^']*')",
            "(?is)url\\s*\\(\\s*['\"]?\\s*(?:https?:|javascript:|//)[^)]*\\)"
        ]

        for pattern in blockPatterns {
            cleaned = cleaned.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }

        let lower = cleaned.lowercased()
        if lower.contains("<script") || lower.contains("javascript:") || lower.contains("vbscript:") || lower.contains("<foreignobject") {
            return nil
        }
        return cleaned
    }
}
