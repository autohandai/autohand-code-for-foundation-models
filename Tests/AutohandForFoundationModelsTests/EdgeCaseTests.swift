import CoreGraphics
import Foundation
import ImageIO
import FoundationModels
import Synchronization
import Testing
import AutohandForFoundationModels

@Generable
private struct ObservedTemperature {
    var celsius: Int
}

private actor Observations {
    private(set) var cities: [String] = []

    func observe(_ city: String) -> String {
        cities.append(city)
        return "22 degrees Celsius"
    }
}

private struct Thermometer: Tool {
    let name = "readThermometer"
    let description = "Read the current temperature in a city."
    let observations: Observations
    @Generable struct Arguments { var city: String }

    func call(arguments: Arguments) async throws -> String {
        await observations.observe(arguments.city)
    }
}

private struct ChatRequest: Decodable {
    struct Message: Decodable {
        let role: String
        let tool_call_id: String?
    }

    struct Descriptor: Decodable {
        struct Function: Decodable { let name: String }
        let function: Function
    }

    let tools: [Descriptor]
    let messages: [Message]
}

private final class EdgeFixture: URLProtocol, @unchecked Sendable {
    static let partialSent = Mutex(false)
    static let cancelReceived = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func requestBody() throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try #require(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var body = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count == 0 { return body }
            guard count > 0 else { throw URLError(.cannotDecodeContentData) }
            body.append(contentsOf: bytes.prefix(count))
        }
    }

    private func call(index: Int, id: String, name: String, arguments: String) -> [String: Any] {
        ["index": index, "id": id, "type": "function", "function": ["name": name, "arguments": arguments]]
    }

    private func event(_ choice: [String: Any]) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
        return Data("data: ".utf8) + json + Data("\n\n".utf8)
    }

    override func startLoading() {
        do {
            let url = try #require(request.url)
            let body = try requestBody()
            let chat = try JSONDecoder().decode(ChatRequest.self, from: body)
            let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                    headerFields: ["Content-Type": "text/event-stream"]))
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)

            let registered = "readThermometer"
            let temperature = #"{"city":"Wellington"}"#
            var calls: [[String: Any]]
            switch url.host {
            case "guided-tools.invalid":
                let names = chat.tools.map(\.function.name)
                let synthetic = try #require(names.first { $0 != registered })
                #expect(names.contains(registered))
                if chat.messages.last?.role == "tool" {
                    #expect(chat.messages.last?.tool_call_id == "thermometer-id")
                    calls = [call(index: 0, id: "result-id", name: synthetic, arguments: #"{"celsius":22}"#)]
                } else {
                    // A forced synthetic function would prevent the remote model choosing our real tool.
                    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    #expect(!(json["tool_choice"] is [String: Any]))
                    #expect(json["tool_choice"] as? String != "none")
                    calls = [call(index: 0, id: "thermometer-id", name: registered, arguments: temperature)]
                }
            case "image-scalar.invalid":
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                let messages = try #require(json["messages"] as? [[String: Any]])
                let parts = try #require(messages.last?["content"] as? [[String: Any]])
                #expect(parts.first?["text"] as? String == "Count the pixels.")
                let imageURL = try #require(parts.last?["image_url"] as? [String: String])
                let uri = try #require(imageURL["url"])
                let prefix = "data:image/png;base64,"
                #expect(uri.hasPrefix(prefix))
                let data = try #require(Data(base64Encoded: String(uri.dropFirst(prefix.count))))
                let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
                #expect(image.width == 2 && image.height == 1)
                let tools = try #require(json["tools"] as? [[String: Any]])
                let function = try #require(tools.first?["function"] as? [String: Any])
                let parameters = try #require(function["parameters"] as? [String: Any])
                let properties = try #require(parameters["properties"] as? [String: [String: Any]])
                #expect(properties["value"]?["type"] as? String == "integer")
                calls = [call(index: 0, id: "scalar-id", name: try #require(function["name"] as? String),
                              arguments: #"{"value":2}"#)]
            case "duplicate-ids.invalid":
                guard chat.messages.last?.role != "tool" else { throw URLError(.badServerResponse) }
                calls = [call(index: 0, id: "same-id", name: registered, arguments: temperature),
                         call(index: 1, id: "same-id", name: registered, arguments: temperature)]
            case "cancel-tool.invalid":
                let partial = call(index: 0, id: "in-flight", name: registered, arguments: #"{"city":"#)
                let bytes = try event(["index": 0, "delta": ["tool_calls": [partial]]])
                client?.urlProtocol(self, didLoad: bytes)
                Self.partialSent.withLock { $0 = true }
                return
            default:
                throw URLError(.unsupportedURL)
            }
            let payload = try event(["index": 0, "delta": ["tool_calls": calls]])
                + event(["index": 0, "delta": [:], "finish_reason": "tool_calls"])
                + Data("data: [DONE]\n\n".utf8)
            client?.urlProtocol(self, didLoad: payload)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {
        if request.url?.host == "cancel-tool.invalid" { Self.cancelReceived.withLock { $0 = true } }
    }
}

private func edgeSession(host: String, tools: [any Tool] = []) throws -> LanguageModelSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [EdgeFixture.self]
    config.timeoutIntervalForRequest = 5
    let url = try #require(URL(string: "https://\(host).invalid/v1"))
    let model = AutohandLanguageModel(model: .moa, apiKey: "fixture", baseURL: url,
                                      session: URLSession(configuration: config))
    return LanguageModelSession(model: model, tools: tools)
}

@Test func guidedResponseCanConsultRegisteredTool() async throws {
    let observations = Observations()
    let session = try edgeSession(host: "guided-tools", tools: [Thermometer(observations: observations)])
    let result = try await session.respond(to: "Read Wellington's thermometer.", generating: ObservedTemperature.self)
    #expect(result.content.celsius == 22)
    #expect(await observations.cities == ["Wellington"])
}

@Test func duplicateToolCallIDsInvalidateWholeBatch() async throws {
    let observations = Observations()
    let session = try edgeSession(host: "duplicate-ids", tools: [Thermometer(observations: observations)])
    await #expect(throws: (any Error).self) { try await session.respond(to: "Read the thermometer.") }
    #expect(await observations.cities.isEmpty)
}

@Test func cancellingPartialToolBatchStopsNetworkAndSkipsInvocation() async throws {
    let observations = Observations()
    let session = try edgeSession(host: "cancel-tool", tools: [Thermometer(observations: observations)])
    let task = Task { try await session.respond(to: "Read the thermometer.") }
    let deadline = ContinuousClock.now + .seconds(3)
    while !EdgeFixture.partialSent.withLock({ $0 }), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    task.cancel()
    #expect(EdgeFixture.partialSent.withLock { $0 })
    guard case .failure = await task.result else {
        Issue.record("The unfinished response succeeded after cancellation")
        return
    }
    let stoppedBy = ContinuousClock.now + .seconds(2)
    while !EdgeFixture.cancelReceived.withLock({ $0 }), ContinuousClock.now < stoppedBy {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(EdgeFixture.cancelReceived.withLock { $0 })
    #expect(await observations.cities.isEmpty)
}

@Test func imagePromptProducesTypedScalar() async throws {
    let context = try #require(CGContext(data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let prompt = Prompt {
        "Count the pixels."
        Attachment(image)
    }
    let session = try edgeSession(host: "image-scalar")
    let response = try await session.respond(to: prompt, generating: Int.self)
    #expect(response.content == 2)
}

@Test func modelSelectionIsLimitedToFantailAndMoa() {
    #expect(Set(AutohandModel.allCases.map(\.rawValue)) == ["fantail", "moa"])
    #expect(AutohandModel(rawValue: "auto") == nil)
    #expect(AutohandModel(rawValue: "weka") == nil)
}
