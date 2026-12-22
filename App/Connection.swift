import Foundation

/// Turns what a person types ("192.168.2.148") into addresses worth trying.
enum Address {
    static let defaultPort = 645

    static func candidates(_ input: String) -> [URL] {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return [] }
        let lower = text.lowercased()
        let typed = lower.hasPrefix("http://") ? "http" : lower.hasPrefix("https://") ? "https" : nil
        if typed == nil {
            guard !text.contains("://") else { return [] }
            text = "http://" + text
        }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty else { return [] }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        // The page loads its files relative to its own folder, so the address must end in a slash.
        if !parts.path.hasSuffix("/") { parts.path += "/" }

        func make(_ scheme: String, _ port: Int?) -> URL? {
            var p = parts
            p.scheme = scheme
            p.port = port
            return p.url
        }
        let local = isPrivate(host)
        let list: [URL?]
        switch (typed, parts.port) {
        case let (scheme?, port?): list = [make(scheme, port)]
        case let (scheme?, nil): list = [make(scheme, nil), make(scheme, defaultPort)]
        case let (nil, port?): list = local ? [make("http", port), make("https", port)] : [make("https", port), make("http", port)]
        case (nil, nil):
            list = local
                ? [make("http", defaultPort), make("https", nil), make("http", nil)]
                : [make("https", nil), make("https", defaultPort), make("http", defaultPort)]
        }
        return list.compactMap { $0 }
    }

    /// Home networks and Tailscale. Anything else travels over the open internet.
    static func isPrivate(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.contains(":") {
            return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd")
        }
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { UInt8($0) }
        if pieces.count == 4, numbers.count == 4 {
            switch (numbers[0], numbers[1]) {
            case (10, _), (127, _), (192, 168), (169, 254), (172, 16...31), (100, 64...127): return true
            default: return false
            }
        }
        return pieces.count == 1 || host.hasSuffix(".local") || host.hasSuffix(".ts.net")
    }

    static func isExposed(_ url: URL) -> Bool {
        url.scheme == "http" && !isPrivate(url.host() ?? "")
    }

    /// The same page (such as an open chat) at another address of the same server.
    static func move(_ page: URL?, from old: URL?, to new: URL) -> URL {
        guard let page, let old, page.host() == old.host(), page.port == old.port,
              var parts = URLComponents(url: new, resolvingAgainstBaseURL: false) else { return new }
        parts.percentEncodedQuery = URLComponents(url: page, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        return parts.url ?? new
    }
}

struct Login: Sendable {
    var username: String
    var password: String
    var header: String { "Basic " + Data("\(username):\(password)".utf8).base64EncodedString() }
}

enum ConnectError: LocalizedError, Equatable {
    case badAddress, wrongPassword, notOpenCode, serverDown
    case unreachable(local: Bool)

    var errorDescription: String? {
        switch self {
        case .badAddress: "That address doesn't look right. Try something like 192.168.2.148:645."
        case .wrongPassword: "The server answered, but the username or password is wrong."
        case .notOpenCode: "Something answered at that address, but it isn't OpenCode. Check the port number."
        case .serverDown: "The server is on, but OpenCode isn't running right now. Try again in a minute."
        case .unreachable(local: true):
            "No answer. Check that your phone is on your home Wi-Fi (or that Tailscale is on when you're away), and that Local Network is allowed for this app in Settings."
        case .unreachable(local: false): "No answer. Check the address and your internet connection."
        }
    }
}

struct Connected {
    var url: URL
    /// Login cookies the server handed out, to pass on to the page.
    var cookies: [HTTPCookie]
}

enum Connection {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func check(_ base: URL, login: Login, timeout: TimeInterval) async throws -> Connected {
        let url = base.appending(path: "api/health")
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(login.header, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await load(request, local: Address.isPrivate(base.host() ?? ""))
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ConnectError.unreachable(local: Address.isPrivate(base.host() ?? ""))
        }
        guard let http = response as? HTTPURLResponse else { throw ConnectError.notOpenCode }
        if let problem = judge(status: http.statusCode, type: http.mimeType, body: data) { throw problem }
        let fields = http.allHeaderFields.reduce(into: [String: String]()) { all, field in
            if let key = field.key as? String, let value = field.value as? String { all[key] = value }
        }
        return Connected(url: base, cookies: HTTPCookie.cookies(withResponseHeaderFields: fields, for: url))
    }

    /// The very first time, iOS blocks the home network until you tap Allow. Keep trying for a moment meanwhile.
    private static func load(_ request: URLRequest, local: Bool) async throws -> (Data, URLResponse) {
        var tries = local ? 8 : 0
        while true {
            do {
                return try await session.data(for: request)
            } catch let error as URLError where error.code == .notConnectedToInternet && tries > 0 {
                tries -= 1
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    static func judge(status: Int, type: String?, body: Data) -> ConnectError? {
        switch status {
        case 401: .wrongPassword
        case 502, 503, 504: .serverDown
        case 200..<300 where type == "application/json": nil
        default: .notOpenCode
        }
    }

    /// Tries addresses in order. The most useful problem wins: a wrong password says more than no answer.
    static func first(of urls: [URL], login: Login, timeout: TimeInterval) async throws -> Connected {
        var best: ConnectError?
        for url in urls {
            do {
                return try await check(url, login: login, timeout: timeout)
            } catch let error as ConnectError {
                if error == .wrongPassword || error == .serverDown { throw error }
                if best == nil || error == .notOpenCode { best = error }
            }
        }
        throw best ?? .badAddress
    }

    /// Home first with a short wait, then the address for outside.
    static func open(_ server: Server, login: Login) async throws -> Connected {
        guard let away = server.away else { return try await check(server.home, login: login, timeout: 15) }
        do {
            return try await check(server.home, login: login, timeout: 3)
        } catch ConnectError.wrongPassword {
            throw ConnectError.wrongPassword
        } catch is ConnectError {
            return try await check(away, login: login, timeout: 15)
        }
    }
}
