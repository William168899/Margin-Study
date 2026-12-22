import CryptoKit
import Foundation
import ImageIO
import Security

private func encoded(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func json(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private func query(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
}

private final class MemoryStore: PlanStorage {
    var value: Data?
    func read() -> Data? { value }
    func save(_ data: Data) { value = data }
}

private final class Fixture {
    let key: SecKey
    let jwks: Data
    var hostID: String?
    var nonce = ""
    var clientID = "oaiapp_first"
    var identityOnly = true
    var subject = "first"
    var expiresIn = 3600
    var received: [String] = []
    var answer = """
        data: {"type":"response.output_text.delta","delta":"first"}

        data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"final"}]}]}}

        """

    init() {
        guard let signingKey = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048,
                                                       kSecAttrIsPermanent: false] as CFDictionary, nil) else {
            preconditionFailure("This check requires permission to generate an in-memory macOS signing key.")
        }
        key = signingKey
        let data = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(key)!, nil)! as Data
        precondition(data.count == 270 && data.suffix(5) == Data([2, 3, 1, 0, 1]))
        let modulus = encoded(data.subdata(in: 9..<265))
        jwks = json(["keys": [["kid": "fixture", "kty": "RSA", "n": modulus, "e": "AQAB", "alg": "RS256"]]])
    }

    func identity(expires: TimeInterval = 3600) -> String {
        let header = encoded(json(["alg": "RS256", "kid": "fixture"]))
        let claims = encoded(json(["sub": subject, "iss": ChatGPTSignIn.issuer, "aud": clientID,
                                   "exp": Date().timeIntervalSince1970 + expires, "nonce": nonce,
                                   "email": "test@example.invalid"] as [String: Any]))
        let signed = "\(header).\(claims)"
        let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(signed.utf8) as CFData, nil)!
        return "\(signed).\(encoded(signature as Data))"
    }

    func open(_ url: URL) -> Bool {
        let params = query(url)
        precondition(url.host == "auth.openai.com" && url.scheme == "https")
        precondition(params["resource"] == ChatGPTSignIn.resource && params["code_challenge_method"] == "S256")
        precondition(params["scope"]!.split(separator: " ").contains("chatgpt.tokens.use.direct"))
        precondition(params["ext_agent_host_id"]!.hasPrefix("urn:uuid:"))
        if let hostID { precondition(hostID == params["ext_agent_host_id"]) }
        hostID = params["ext_agent_host_id"]
        nonce = params["nonce"]!
        let initial = params["client_id"] == "dynamic_agent_client"
        if initial {
            precondition(params["agent_name_hint"] == "Margin Study" && params["id_token_hint"] == nil)
        } else {
            precondition(params["client_id"] == clientID && params["agent_name_hint"] == nil)
        }
        let redirect = params["redirect_uri"]!
        precondition(redirect.hasPrefix("http://127.0.0.1:") && redirect.hasSuffix("/auth/callback"))
        let issued = initial ? "&client_id=\(clientID)" : ""
        let callback = URL(string: "\(redirect)?code=local&state=\(params["state"]!)\(issued)")!
        Task {
            let (data, response) = try! await URLSession.shared.data(from: callback)
            precondition((response as? HTTPURLResponse)?.statusCode == 200)
            precondition(!String(decoding: data, as: UTF8.self).contains("code="))
        }
        return true
    }

    func reply(to request: URLRequest) -> (Int, Data) {
        let url = request.url!
        precondition(url.scheme == "https")
        received.append(url.path)
        switch (url.host, url.path) {
        case ("auth.openai.com", "/api/accounts/oauth/token"):
            var values: [String: Any] = [
                "access_token": "temporary", "refresh_token": "renewable", "token_type": "Bearer",
                "expires_in": expiresIn, "id_token": identity(), "scope": identityOnly ? "openid" : ChatGPTSignIn.planScope
            ]
            if expiresIn < 90 { expiresIn = 3600 }
            if received.filter({ $0 == url.path }).count == 3 {
                values["access_token"] = "renewed"
                values["refresh_token"] = "rotated"
                values["id_token"] = nil
                values["scope"] = nil
            }
            return (200, json(values))
        case ("auth.openai.com", "/.well-known/jwks.json"):
            return (200, jwks)
        case ("auth.openai.com", "/api/accounts/oauth/revoke"):
            return (200, Data())
        case ("api.openai.com", "/v1/models"):
            precondition(!identityOnly)
            return (200, json(["models": [
                ["slug": "internal", "visibility": "hide"],
                ["slug": "first", "display_name": "First", "visibility": "list"],
                ["slug": "first", "visibility": "list"],
                ["slug": "second", "visibility": "list"]
            ]]))
        case ("api.openai.com", "/v1/responses"):
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer renewed")
            return (200, Data(answer.utf8))
        default:
            preconditionFailure("Unexpected service endpoint")
        }
    }
}

private final class OfflineProtocol: URLProtocol {
    static let fixture = Fixture()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (status, data) = Self.fixture.reply(to: request)
        let type = request.url!.path == "/v1/responses" ? "text/event-stream" : "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
private struct ChatGPTChecks {
    static func main() async throws {
        try checkAuthorization()
        try checkRequests()
        try await checkSession()
        print("ChatGPT plan checks passed with simulated credentials and local responses.")
    }

    static func checkAuthorization() throws {
        let flow = ChatGPTSignIn(clientID: nil, hostID: "test", requestConsent: false)
        let url = try flow.authorizationURL(redirect: ChatGPTSignIn.redirect(1234))
        let params = query(url)
        precondition(params["code_challenge"] == encoded(Data(SHA256.hash(data: Data(flow.verifier.utf8)))))
        precondition(!url.absoluteString.contains(flow.verifier))
        let valid = "GET /auth/callback?state=\(flow.state)&code=ok&client_id=issued HTTP/1.1\r\nHost: 127.0.0.1:1234"
        let result = try flow.parseCallback(valid, port: 1234)
        precondition(result?.code == "ok" && result?.clientID == "issued")
        for (old, new) in [(flow.state, "wrong"), ("127.0.0.1", "localhost"), ("code=ok", "code=ok&code=no"),
                           ("/auth/callback", "/different"), ("GET ", "POST ")] {
            let invalid = try flow.parseCallback(valid.replacingOccurrences(of: old, with: new), port: 1234)
            precondition(invalid == nil)
        }
        do {
            _ = try flow.parseCallback(valid.replacingOccurrences(of: "code=ok", with: "error=access_denied"), port: 1234)
            preconditionFailure("Accepted denied OAuth grant")
        } catch ChatGPTError.denied {}
        let fixture = OfflineProtocol.fixture
        fixture.nonce = flow.nonce
        let signed = fixture.identity()
        let identity = try ChatGPTIdentity.verify(signed, keys: fixture.jwks, clientID: fixture.clientID, nonce: flow.nonce)
        precondition(identity.subject == fixture.subject)
        for (token, client, nonce) in [(signed, "other", flow.nonce), (signed, fixture.clientID, "wrong"),
                                       (fixture.identity(expires: -1), fixture.clientID, flow.nonce),
                                       (signed + "bad", fixture.clientID, flow.nonce)] {
            let invalid = try? ChatGPTIdentity.verify(token, keys: fixture.jwks, clientID: client, nonce: nonce)
            precondition(invalid == nil)
        }
    }

    static func makeRequest(_ model: String, _ token: String) throws -> URLRequest {
        try PracticeProvider.makeOpenAIRequest(model: model, key: token, prompt: "practice", image: Data([1, 2]),
            instructions: "Explain", outputFormat: ["type": "json_schema"], usingPlan: true)
    }

    static func checkRequests() throws {
        let request = try makeRequest("test", "temporary")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        precondition(request.url?.absoluteString == "https://api.openai.com/v1/responses")
        precondition(body["stream"] as? Bool == true && body["store"] as? Bool == false)
        precondition(body["max_output_tokens"] == nil && body["text"] != nil)
        let input = body["input"] as! [[String: Any]]
        let content = input[0]["content"] as! [[String: String]]
        precondition(content[1]["image_url"] == "data:image/jpeg;base64,AQI=")
        let paid = try PracticeProvider.makeOpenAIRequest(model: "test", key: "separate", prompt: "practice",
                                                         image: nil, instructions: "Explain", outputFormat: nil)
        let other = try JSONSerialization.jsonObject(with: paid.httpBody!) as! [String: Any]
        precondition(other["stream"] == nil && other["max_output_tokens"] != nil)
        for (model, quick, expected) in [("gpt-6.3-astra", true, "low"), ("gpt-6.2-astra", true, "low"),
                                         ("gpt-6.3-astra", false, nil), ("unknown-model", true, nil)] {
            let quickRequest = try PracticeProvider.makeOpenAIRequest(model: model, key: "fixture", prompt: "test",
                image: nil, instructions: "Explain", outputFormat: nil, usingPlan: true, quickAnswers: quick)
            let payload = try JSONSerialization.jsonObject(with: quickRequest.httpBody!) as! [String: Any]
            precondition((payload["reasoning"] as? [String: String])?["effort"] == expected)
            precondition(payload["model"] as? String == model && payload["store"] as? Bool == false)
            precondition(payload["stream"] as? Bool == true && payload["max_output_tokens"] == nil)
        }
        var stream = ChatGPTService.AnswerStream()
        let partial = try stream.consume(json(["type": "response.output_text.delta", "delta": "test"]))
        precondition(partial == nil)
        let answer = try stream.consume(json(["type": "response.completed", "response": ["status": "completed"]] as [String: Any]))
        precondition(answer == "test")
        precondition(ChatGPTService.failure(json(["error": "invalid_grant"]), status: 400) == .token)
        precondition(ChatGPTService.failure(json(["detail": "unavailable"]), status: 403) == .restricted)
        let now = Date(timeIntervalSince1970: 0)
        precondition(RetryWindow.deadline("120", now: now) == now.addingTimeInterval(120))
        precondition(RetryWindow.deadline("Thu, 01 Jan 1970 00:02:00 GMT", now: now) == now.addingTimeInterval(120))
        for header in ["", "-15", "bad data", "0", "Thu, 01 Jan 1970 00:02:00 GMT"] {
            precondition(RetryWindow.deadline(header) == nil)
        }
        precondition(ChatGPTService.failure(Data(), status: 429) == .rateLimited(until: nil))
        let rate = ChatGPTService.failure(json(["error": ["code": "rate_limit_exceeded"]]), status: 429, retryAfter: "90")
        guard case .rateLimited(let end?) = rate, (85...91).contains(end.timeIntervalSinceNow) else {
            preconditionFailure("Missing retry date")
        }
        let cap = json(["error": ["code": "subscription_sharing_usage_limit_exceeded"]])
        precondition(ChatGPTService.failure(cap, status: 429) == .usageLimit)
    }

    static func worksheet() -> ImportedQuestionImage {
        let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let output = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(output, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
        return ImportedQuestionImage(text: "Which is a planet?\nA. Mars\nB. Sun", jpeg: data as Data)
    }

    @MainActor
    static func checkProviders(_ plan: ChatGPTPlan, fixture: Fixture) async throws {
        let configuration = PracticeProviderConfiguration(kind: .chatGPT, model: "ignored paid model", plan: plan)
        let reply = try await PracticeProvider.respond(to: "What is a planet?", mode: .explain, image: nil,
                                                       configuration: configuration)
        precondition(reply == "final")
        let answer = json(["status": "answered", "questionType": "singleChoice", "answer": "Mars",
                           "explanation": "Mars orbits the Sun.", "selectedOptions": ["A. Mars"]] as [String: Any])
        let content = ["type": "output_text", "text": String(decoding: answer, as: UTF8.self)]
        let output: [String: Any] = ["type": "message", "content": [content]]
        let response: [String: Any] = ["status": "completed", "output": [output]]
        let event = json(["type": "response.completed", "response": response] as [String: Any])
        fixture.answer = "data: \(String(decoding: event, as: UTF8.self))\n\n"
        let result = try await PracticeProvider.solve(worksheet(), configuration: configuration)
        precondition(result.status == .answered && result.answer == "A. Mars" && result.explanation == "Mars orbits the Sun.")
        let count = fixture.received.count
        fixture.answer = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\n"
        try await expectError(.incomplete, plan: plan)
        fixture.answer += "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n\n"
        do {
            _ = try await PracticeProvider.solve(worksheet(), configuration: configuration)
            preconditionFailure("The provider accepted a partial answer after reaching the usage limit.")
        } catch ChatGPTError.usageLimit {}
        precondition(fixture.received.count == count + 2)
        precondition(plan.usagePaused)
        try await expectError(.usageLimit, plan: plan)
        await plan.load(refresh: true)
        let local = try await PracticeProvider.respond(to: "√144 + 2³", mode: .explain, image: nil,
                                                       configuration: configuration)
        precondition(local.contains("20") && fixture.received.count == count + 2)
        plan.resumeUsage()
        precondition(!plan.usagePaused && fixture.received.count == count + 2)
        await plan.load()
        precondition(fixture.received.count == count + 2)
        await plan.load(refresh: true)
        precondition(fixture.received.last == "/v1/models")
    }

    @MainActor
    static func checkSession() async throws {
        let storage = MemoryStore()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineProtocol.self]
        let service = ChatGPTService(configuration: configuration)
        let fixture = OfflineProtocol.fixture
        let initial = ChatGPTPlan(secret: storage, service: service)
        try await expectError(.signIn, plan: initial)
        precondition(fixture.received.isEmpty)
        await initial.connect { _ in false }
        precondition(initial.message == ChatGPTError.browser.localizedDescription && !initial.busy)
        await initial.connect { _ in
            Task { @MainActor in initial.cancelSignIn() }
            return true
        }
        precondition(!initial.waitingForBrowser && !initial.busy && !initial.signedIn)
        await initial.connect(open: fixture.open)
        precondition(initial.signedIn && !initial.authorized)
        try await expectError(.planPermission, plan: initial)
        precondition(!fixture.received.contains("/v1/models") && !fixture.received.contains("/v1/responses"))
        fixture.identityOnly = false
        fixture.expiresIn = 30
        await initial.connect { url in
            let params = query(url)
            precondition(params["prompt"] == "consent" && params["id_token_hint"] != nil)
            return fixture.open(url)
        }
        precondition(initial.authorized && initial.showWelcome && initial.modelID == "first")
        precondition(initial.models.map(\.displayName) == ["First", "second"])
        initial.selectModel("second")
        let plan = ChatGPTPlan(secret: storage, service: service)
        await plan.load()
        precondition(plan.authorized && !plan.showWelcome && plan.modelID == "second")
        try await checkProviders(plan, fixture: fixture)
        fixture.subject = "different"
        await plan.connect(open: fixture.open)
        precondition(plan.message == ChatGPTError.invalidIdentity.localizedDescription && plan.authorized)
        fixture.clientID = "oaiapp_second"
        await plan.connect(newAccount: true, open: fixture.open)
        precondition(plan.choices.count == 2 && plan.modelID == "first" && !plan.showWelcome)
        await plan.selectAccount("oaiapp_first")
        precondition(plan.modelID == "second")
        await plan.disconnect()
        precondition(fixture.received.last == "/api/accounts/oauth/revoke" && !plan.signedIn)
        try await expectError(.signIn, plan: plan)
        await plan.selectAccount("oaiapp_second")
        precondition(plan.authorized)
    }

    @MainActor
    static func expectError(_ expected: ChatGPTError, plan: ChatGPTPlan) async throws {
        do {
            _ = try await plan.complete(makeRequest)
            preconditionFailure("The request unexpectedly succeeded")
        } catch let error as ChatGPTError {
            precondition(error == expected, "Expected \(expected), received \(error)")
        }
    }
}
