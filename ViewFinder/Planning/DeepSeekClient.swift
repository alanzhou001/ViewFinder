import Foundation

/// The entire set of per-comparison values allowed on the wire.
/// No generic dictionaries, pixels, identifiers, EXIF or user-entered text.
struct DeepSeekPayload: Encodable, Equatable, Sendable {
    enum Preference: String, CaseIterable, Encodable, Sendable {
        case balance, rightSpace, leftSpace, context

        var title: String {
            switch self {
            case .balance: "左右均衡"
            case .rightSpace: "右侧留白"
            case .leftSpace: "左侧留白"
            case .context: "保留环境"
            }
        }
    }

    struct Candidate: Encodable, Equatable, Sendable {
        let id: String
        let anchorX, left, right, top, bottom, areaKept: Int
    }

    let preference: Preference
    let candidates: [Candidate]

    var valid: Bool {
        (2...3).contains(candidates.count) &&
        Set(candidates.map(\.anchorX)).count == candidates.count &&
        zip(candidates, ["A", "B", "C"]).allSatisfy { c, label in
            c.id == label && [33, 50, 67].contains(c.anchorX) &&
                (0...c.anchorX).contains(c.left) && (0...(100 - c.anchorX)).contains(c.right) &&
                (0...50).contains(c.top) && (0...50).contains(c.bottom) && (1...100).contains(c.areaKept)
        }
    }
}

enum DeepSeekClient {
    enum Failure: Error {
        case rejected, authentication, quota, throttled, invalidResponse
        var message: String {
            switch self {
            case .rejected: "请求未通过本机检查"
            case .authentication: "请检查 DeepSeek 密钥"
            case .quota: "DeepSeek 余额不足"
            case .throttled: "DeepSeek 请求过于频繁"
            case .invalidResponse: "未收到有效的构图编号"
            }
        }
    }

    private static let endpoint = URL(string: "https://api.deepseek.com/chat/completions")!
    private static let instruction = """
    比较同一主体的裁切候选。数值均为百分比，anchorX 为主体锚点横坐标，left、right、top、bottom 是主体框四周留白，areaKept 为保留的原取景面积。rightSpace 优先右侧留白，leftSpace 优先左侧留白，balance 优先左右均衡，context 优先保留环境。兼顾主体完整、边缘余量和画面利用率。只能从输入 id 选择一个，无法判断选 abstain。仅返回一个 json 对象，例如 {"choice":"A"} 或 {"choice":"abstain"}。
    """

    static func acceptsKey(_ value: String) -> Bool {
        (12...256).contains(value.utf8.count) && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func request(_ packet: DeepSeekPayload, key: String) throws -> URLRequest {
        guard packet.valid, acceptsKey(key) else { throw Failure.rejected }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let content = String(decoding: try encoder.encode(packet), as: UTF8.self)
        let body: [String: Any] = [
            "model": "deepseek-flash", "stream": false, "thinking": ["type": "disabled"],
            "response_format": ["type": "json_object"], "max_tokens": 48,
            "messages": [["role": "system", "content": instruction], ["role": "user", "content": content]]
        ]
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func compare(_ packet: DeepSeekPayload, key: String) async throws -> Int? {
        let query = try request(packet, key: key)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 5
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: query)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw Failure.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401, 403: throw Failure.authentication
        case 402: throw Failure.quota
        case 429: throw Failure.throttled
        default: throw Failure.invalidResponse
        }
        var reply = Data()
        for try await byte in bytes {
            guard reply.count < 65_536 else { throw Failure.invalidResponse }
            reply.append(byte)
        }
        try Task.checkCancellation()
        return try selection(reply, in: packet)
    }

    private struct Reply: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String }
            let finish_reason: String
            let message: Message
        }
        let choices: [Choice]
    }

    static func selection(_ data: Data, in packet: DeepSeekPayload) throws -> Int? {
        guard packet.valid, data.count <= 65_536,
              let reply = try? JSONDecoder().decode(Reply.self, from: data),
              reply.choices.count == 1, let item = reply.choices.first, item.finish_reason == "stop",
              item.message.content.utf8.count <= 256 else { throw Failure.invalidResponse }
        // A single literal key avoids silently accepting duplicate keys in model text.
        let shape = #/[ \t\r\n]*\{[ \t\r\n]*"choice"[ \t\r\n]*:[ \t\r\n]*"(A|B|C|abstain)"[ \t\r\n]*\}[ \t\r\n]*/#
        guard let match = item.message.content.wholeMatch(of: shape) else { throw Failure.invalidResponse }
        if match.1 == "abstain" { return nil }
        guard let index = packet.candidates.firstIndex(where: { $0.id == match.1 }) else { throw Failure.invalidResponse }
        return index
    }
}
