import CryptoKit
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

    /// Home networks and private networks. Anything else travels over the open internet.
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
    case locked, awayNotReady, awayRefused

    /// The login was refused. Trying the same one again changes nothing, only the user can.
    var needsUser: Bool { self == .wrongPassword || self == .locked }

    var errorDescription: String? {
        switch self {
        case .badAddress: "That address doesn't look right. Try something like 192.168.2.148:645."
        case .wrongPassword: "The server answered, but the username or password is wrong."
        case .notOpenCode: "Something answered at that address, but it isn't OpenCode. Check the port number."
        case .serverDown: "The server is on, but OpenCode isn't running right now. Try again in a minute."
        case .unreachable(local: true):
            "No answer. Check that your phone is on your home Wi-Fi, the server is on, and Local Network is allowed for this app in Settings."
        case .locked: "Too many wrong passwords. Wait 15 minutes and try again."
        case .awayNotReady: "You're away from home, and this phone hasn't been set up for that yet. Open the app once on your home Wi-Fi."
        case .awayRefused: "Your server no longer accepts this phone from outside. Open the app on your home Wi-Fi, tap Change server and connect again."
        case .unreachable(local: false): "No answer. Check the address and your internet connection."
        }
    }
}

/// What lets this phone in from outside. The server hands it out once, at home.
struct OutsidePass: Codable, Equatable {
    var key: String
    var url: URL?

    private var hash: String { Self.hex(SHA256.hash(data: Data(key.utf8))) }
    var id: String { String(hash.prefix(16)) }

    /// Only the real server knows the key, so only it can give this answer.
    func proof(for nonce: String) -> String {
        Self.hex(HMAC<SHA256>.authenticationCode(for: Data("opencode-home:\(nonce)".utf8), using: SymmetricKey(data: Data(hash.utf8))))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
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

    static let deviceHeader = "X-OpenCode-Device"

    /// `key` is sent only to the encrypted outside address.
    static func check(_ base: URL, login: Login, key: String? = nil, timeout: TimeInterval) async throws -> Connected {
        // Small, and refused without the right password.
        let url = base.appending(path: "api/session").appending(queryItems: [.init(name: "limit", value: "1")])
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(login.header, forHTTPHeaderField: "Authorization")
        if let key, base.scheme == "https" { request.setValue(key, forHTTPHeaderField: deviceHeader) }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await load(request, local: Address.isPrivate(base.host() ?? ""))
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw ConnectError.unreachable(local: Address.isPrivate(base.host() ?? ""))
        }
        guard let http = response as? HTTPURLResponse else { throw ConnectError.notOpenCode }
        if key != nil, http.statusCode == 404 { throw ConnectError.awayRefused }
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
        case 429: .locked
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
                if [.wrongPassword, .serverDown, .locked].contains(error) { throw error }
                if best == nil || error == .notOpenCode { best = error }
            }
        }
        throw best ?? .badAddress
    }

    /// Asks the home server for this phone's outside key. A plain OpenCode server has none, which is fine.
    static func pair(_ base: URL, login: Login, old: OutsidePass?, name: String) async -> OutsidePass? {
        guard Address.isPrivate(base.host() ?? "") else { return old }
        var request = URLRequest(url: base.appending(path: "_app/pair"), timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue(login.header, forHTTPHeaderField: "Authorization")
        request.setValue(name, forHTTPHeaderField: "X-OpenCode-Name")
        if let old { request.setValue(old.key, forHTTPHeaderField: deviceHeader) }
        struct Answer: Decodable { var key: String?; var url: String? }
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let answer = try? JSONDecoder().decode(Answer.self, from: data), let key = answer.key ?? old?.key else { return old }
        let url = answer.url.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
        return OutsidePass(key: key, url: url)
    }

    /// Another network can have a stranger's device at the same address as your server at home.
    /// So the server must prove who it is before it gets the password.
    static func isHome(_ base: URL, pass: OutsidePass) async -> Bool {
        let nonce = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        let url = base.appending(path: "_app/hello").appending(queryItems: [.init(name: "id", value: pass.id), .init(name: "nonce", value: nonce), .init(name: "plain", value: "1")])
        struct Answer: Decodable { var proof: String }
        guard let (data, _) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 3)),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return false }
        return answer.proof == pass.proof(for: nonce)
    }

    /// The encrypted address first, also at home: iOS lets a page use the graphics chip only over
    /// https. Without it the page is drawn by the processor, and long chats stutter.
    /// The plain home address is the way in while the internet is down. A page that is open there
    /// stays there while it works, so it doesn't jump back and forth.
    static func open(_ server: Server, login: Login, pass: OutsidePass?, current: URL? = nil, homeToo: Bool = true) async throws -> Connected {
        guard let pass else {
            do {
                return try await check(server.home, login: login, timeout: 15)
            } catch ConnectError.unreachable(local: true) {
                throw await onWifi() ? ConnectError.unreachable(local: true) : ConnectError.awayNotReady
            }
        }
        var secure: ((TimeInterval) async throws -> Connected)?
        if let url = pass.url {
            secure = { timeout in try await check(url, login: login, key: pass.key, timeout: timeout) }
        }
        return try await choose(stay: current == server.home, secure: secure, home: {
            guard homeToo, await isHome(server.home, pass: pass) else { return nil }
            return try await check(server.home, login: login, timeout: 15)
        })
    }

    /// `home` gives nil when the server there isn't ours.
    static func choose(stay: Bool, secure: ((TimeInterval) async throws -> Connected)?, home: () async throws -> Connected?) async throws -> Connected {
        if stay, let found = try await home() { return found }
        guard let secure else {
            if !stay, let found = try await home() { return found }
            throw ConnectError.unreachable(local: true)
        }
        do {
            return try await secure(6)
        } catch let error as ConnectError where error != .wrongPassword && error != .locked {
            if !stay, let found = try await home() { return found }
            // Not at home, so a slow mobile network gets more time.
            guard case .unreachable = error else { throw error }
            return try await secure(15)
        }
    }

    private static func onWifi() async -> Bool {
        for await path in NetworkChanges.paths() { return path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) }
        return true
    }
}
