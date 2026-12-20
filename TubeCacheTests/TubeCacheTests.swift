import XCTest
@testable import TubeCache

final class TubeCacheTests: XCTestCase {
    private let id = "abcDEF_123-"

    func testResumePositionIsSavedPerDownload() throws {
        let info = VideoInfo(id: id, title: "Episode", author: "Channel", duration: 120, start: 24)
        let audio = Recording(id: UUID(), info: info, height: nil, size: 1, date: Date())
        let video = Recording(id: UUID(), info: info, height: 720, size: 1, date: Date())
        defer {
            audio.clearPosition()
            video.clearPosition()
        }

        XCTAssertEqual(audio.resumePosition, 24)
        audio.savePosition(52.75)
        XCTAssertEqual(video.resumePosition, 24)
        video.savePosition(14)
        let reloaded = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(audio))
        XCTAssertEqual(reloaded.resumePosition, 52.75)
        XCTAssertEqual(video.resumePosition, 14)

        audio.savePosition(.nan)
        audio.savePosition(-1)
        XCTAssertEqual(audio.resumePosition, 52.75)
        audio.savePosition(0)
        XCTAssertEqual(audio.resumePosition, 0)
        audio.clearPosition()
        XCTAssertEqual(audio.resumePosition, 24)
        video.savePosition(120)
        XCTAssertEqual(video.resumePosition, 24)
    }

    func testDASHDurationNormalization() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }

        func box(_ type: String, _ payload: Data = Data()) -> Data {
            Data([0, 0, 0, UInt8(8 + payload.count)]) + Data(type.utf8) + payload
        }
        func fixture(version: UInt8 = 0, duration: UInt8 = 1, brand: String = "dash",
                     initialSamples: UInt8 = 0, secondTrack: Bool = false) -> Data {
            var header = Data([version, 0, 0, 0])
            header += Data(repeating: 2, count: version == 0 ? 12 : 20)
            header += Data(repeating: duration, count: version == 0 ? 4 : 8)
            header += Data(repeating: 3, count: 4)
            let timing = box("stts", Data([0, 0, 0, 0, 0, 0, 0, initialSamples]))
            let media = box("mdia", box("mdhd", header) + box("minf", box("stbl", timing)))
            let track = box("trak", media)
            let movie = box("moov", box("mvex") + track + (secondTrack ? track : Data()))
            return box("ftyp", Data(brand.utf8)) + movie + box("moof") + box("mdat", Data([4, 5, 6]))
        }
        func normalized(_ bytes: Data) throws -> Data {
            try bytes.write(to: url)
            try MediaExport.normalizeDASHDuration(at: url)
            return try Data(contentsOf: url)
        }

        for version: UInt8 in [0, 1] {
            let expected = fixture(version: version, duration: 0)
            XCTAssertEqual(try normalized(fixture(version: version)), expected)
            XCTAssertEqual(try normalized(expected), expected)
        }
        for untouched in [fixture(brand: "isom"), fixture(initialSamples: 1),
                          fixture(secondTrack: true), fixture(version: 2),
                          Data(fixture().dropLast(20)), Data([255, 255, 255, 255, 0, 0, 0, 0])] {
            XCTAssertEqual(try normalized(untouched), untouched)
        }
    }

    func testLinks() throws {
        for value in [id, "\(VideoLink.shortHost)/\(id)", "https://\(VideoLink.webHost)/watch?list=test&v=\(id)",
                      "https://music.\(VideoLink.webHost)/watch?v=\(id)", "https://m.\(VideoLink.webHost)/shorts/\(id)",
                      "https://www.\(VideoLink.webHost)/live/\(id)", "http://\(VideoLink.webHost)/embed/\(id)",
                      "https://www.\(VideoLink.embedHost)/embed/\(id)", "Check it out\nhttps://\(VideoLink.shortHost)/\(id)."] {
            XCTAssertEqual(VideoLink(value)?.id, id, value)
        }
        for bad in ["", "short", id + "_", "https://\(VideoLink.shortHost).evil.test/\(id)",
                    "https://example.org/watch?v=\(id)", "https://\(VideoLink.webHost)/playlist?list=\(id)",
                    "https://\(VideoLink.shortHost)/a+b", "https://\(VideoLink.shortHost)/\(id)/extra"] {
            XCTAssertNil(VideoLink(bad), bad)
        }
    }

    func testTimestampsAndHandoff() throws {
        for (stamp, seconds) in [("?t=42", 42), ("?t=1h2m3s", 3723), ("?t=2m", 120),
                                 ("#t=5s", 5), ("?start=99", 99), ("?t=-1", 0), ("?t=bad", 0)] {
            let link = try XCTUnwrap(VideoLink("https://\(VideoLink.shortHost)/\(id)" + stamp))
            XCTAssertEqual(link.start, seconds)
            XCTAssertEqual(VideoLink(handoff: try XCTUnwrap(link.handoff)), link)
        }
        XCTAssertNil(VideoLink(handoff: try XCTUnwrap(URL(string: "tubecache://wrong?url=" + id))))
    }

    func testPlayerFixtureAndPreferredFormats() throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "player", withExtension: "json"))
        let response = try JSONDecoder().decode(PlayerResponse.self, from: Data(contentsOf: file))
        let link = try XCTUnwrap(VideoLink("https://\(VideoLink.shortHost)/\(id)?t=24s"))
        let result = try response.preview(link: link, client: "IOS", agent: "test")
        XCTAssertEqual(result.info.title, "A recording")
        XCTAssertEqual(result.info.duration, 120)
        XCTAssertEqual(result.info.start, 24)
        XCTAssertEqual(result.choices.map(\.id), [140, 137, 22, 18])
        XCTAssertEqual(result.choices.map(\.height), [nil, 1080, 720, 360])
        XCTAssertEqual(result.preferred?.id, 140)
        XCTAssertEqual(result.preferred?.bytes, 2_000_000)
        XCTAssertEqual(result.choices[1].audio?.itag, 140)
        XCTAssertEqual(result.choices[1].bytes, 20_000_000)
        XCTAssertNil(result.choices[2].audio)
        XCTAssertEqual(result.choices.last?.bytes, 12_000_000)

        let videoOnly = PlayerResponse(playabilityStatus: response.playabilityStatus,
                                       videoDetails: response.videoDetails,
                                       streamingData: .init(formats: response.streamingData?.formats,
                                                            adaptiveFormats: nil, serverAbrStreamingUrl: nil,
                                                            licenseInfos: nil))
        let fallback = try videoOnly.preview(link: link, client: "IOS", agent: "test")
        XCTAssertEqual(fallback.preferred?.height, 720)
    }

    func testErrors() throws {
        let cases: [(String, TubeError)] = [("LOGIN_REQUIRED", .restricted), ("AGE_CHECK_REQUIRED", .restricted),
                                            ("LIVE_STREAM_OFFLINE", .live), ("UNPLAYABLE", .unavailable)]
        for (status, expected) in cases {
            let data = Data(#"{"playabilityStatus":{"status":"\#(status)"}}"#.utf8)
            let result = try JSONDecoder().decode(PlayerResponse.self, from: data)
            XCTAssertThrowsError(try result.validate()) { XCTAssertEqual($0 as? TubeError, expected) }
        }
        XCTAssertEqual(TubeError.mapped(URLError(.timedOut)), .network)
        XCTAssertEqual(TubeError.mapped(CocoaError(.fileWriteOutOfSpace)), .storage)
        XCTAssertTrue(TubeError.http(429).localizedDescription.contains("Wait"))
    }

    func testChallengeAndHostValidation() throws {
        let source = """
        var H={rev:function(a){a.reverse()},cut:function(a,b){a.splice(0,b)}};
        sig=function(a){a=a.split("");H.rev(a);return a.join("")};
        x.get("n")&&(b=fix(b));
        function fix(a){a=a.split("");H.cut(a,1);return a.join("")}
        """
        let solver = PlayerTransforms(script: source)
        let data = Data(#"{"itag":18,"signatureCipher":"url=https%3A%2F%2Fexample.googlevideo.com%2Fv%3Fn%3Dxyz&sp=sig&s=abc"}"#.utf8)
        let format = try JSONDecoder().decode(PlayerResponse.Format.self, from: data)
        XCTAssertNil(PlayerTransforms.resolve(format, using: nil))
        XCTAssertEqual(PlayerTransforms.resolve(format, using: solver)?.absoluteString,
                       "https://example.googlevideo.com/v?n=yz&sig=cba")
        let bad = Data(#"{"itag":140,"url":"https://googlevideo.com.example.com/v"}"#.utf8)
        let foreign = try JSONDecoder().decode(PlayerResponse.Format.self, from: bad)
        XCTAssertNil(PlayerTransforms.resolve(foreign, using: solver))
    }

    func testWatchConfig() {
        let config = WatchConfig(#"ytcfg.set({"VISITOR_DATA":"fixture\u003d","STS":20401,"PLAYER_JS_URL":"\/s\/player\/abc12345\/base.js"})"#)
        XCTAssertEqual(config.visitor, "fixture=")
        XCTAssertEqual(config.playerID, "abc12345")
        XCTAssertEqual(config.timestamp, 20401)
        XCTAssertEqual(WatchConfig(#"{"client":{"visitorData":"test%3D"}}"#).visitor, "test%3D")
        XCTAssertNil(WatchConfig(#"{"VISITOR_DATA":"bad\r\nheader"}"#).visitor)
        XCTAssertEqual(WatchConfig.signatureTimestamp("var a={signatureTimestamp:20401001}"), 20401001)
        XCTAssertNil(WatchConfig.signatureTimestamp("sts:123456789"))
    }

    func testAnonymousPlayerRequests() throws {
        let profiles = try Profiles.load()
        XCTAssertEqual(profiles.clients.map(\.key), [
            "VISIONOS", "IOS_PRODUCER", "tv_samsung", "TVHTML5", "WEB_EMBEDDED_PLAYER", "MWEB",
            "IOS", "ANDROID", "WEB", "ANDROID_VR", "TVHTML5_SIMPLY_EMBEDDED_PLAYER", "ANDROID_MUSIC", "IOS_MUSIC"
        ])
        XCTAssertEqual(profiles.clients.map(\.id), ["101", "92", "7", "7", "56", "2", "5", "3", "1", "28", "85", "21", "26"])
        for client in profiles.clients {
            let request = try profiles.request(for: id, client: client, visitorData: "fixture=", timestamp: 20401)
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Name"), client.id)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-YouTube-Client-Version"), client.clientVersion)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), client.userAgent ?? profiles.webAgent)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "fixture=")
            let data = try XCTUnwrap(request.httpBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["videoId"] as? String, id)
            XCTAssertEqual(body["racyCheckOk"] as? Bool, true)
            XCTAssertEqual(body["contentCheckOk"] as? Bool, true)
            let context = try XCTUnwrap(body["context"] as? [String: [String: Any]])
            let fields = try XCTUnwrap(context["client"])
            for key in ["id", "player", "embedded", "variant"] { XCTAssertNil(fields[key]) }
            XCTAssertEqual(fields["clientName"] as? String, client.clientName)
            XCTAssertEqual(fields["clientVersion"] as? String, client.clientVersion)
            XCTAssertEqual(fields["visitorData"] as? String, "fixture=")
            let embedded = ["56", "85"].contains(client.id)
            XCTAssertEqual(context["thirdParty"]?["embedUrl"] as? String, embedded ? profiles.embedUrl : nil)
            let playback = try XCTUnwrap(body["playbackContext"] as? [String: [String: Any]])
            let content = try XCTUnwrap(playback["contentPlaybackContext"])
            XCTAssertEqual(content["html5Preference"] as? String, "HTML5_PREF_WANTS")
            let usesPlayer = ["1", "2", "7", "56", "85"].contains(client.id)
            XCTAssertEqual(content["signatureTimestamp"] as? Int, usesPlayer ? 20401 : nil)
        }
        let web = try XCTUnwrap(profiles.clients.first { $0.clientName == "WEB" })
        let bare = try profiles.request(for: id, client: web)
        XCTAssertNil(bare.value(forHTTPHeaderField: "X-Goog-Visitor-Id"))
        let json = String(decoding: try XCTUnwrap(bare.httpBody), as: UTF8.self)
        XCTAssertFalse(json.contains("visitorData"))
        XCTAssertFalse(json.contains("signatureTimestamp"))
    }

    func testSABROnlyIsNotASignatureChallenge() throws {
        let data = Data(#"{"playabilityStatus":{"status":"OK"},"streamingData":{"serverAbrStreamingUrl":"example","adaptiveFormats":[{"itag":140}]}}"#.utf8)
        let parsed = try JSONDecoder().decode(PlayerResponse.self, from: data)
        let link = try XCTUnwrap(VideoLink(id))
        XCTAssertFalse(parsed.hasPlayerChallenges)
        XCTAssertThrowsError(try parsed.preview(link: link, client: "IOS", agent: "test")) {
            XCTAssertEqual($0 as? TubeError, .noFormats)
        }
    }

    @MainActor
    func testSABRFallsThroughToDirectClient() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PlayerStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let link = try XCTUnwrap(VideoLink(id))
        let preview = try await InnerTube(session: session).fetch(link)
        XCTAssertEqual(preview.client, "IOS_PRODUCER")
        XCTAssertEqual(preview.choices.first?.id, 140)
    }
}

private final class PlayerStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data: Data
        switch request.value(forHTTPHeaderField: "X-YouTube-Client-Name") {
        case nil:
            data = Data(#"ytcfg.set({"VISITOR_DATA":"fixture"})"#.utf8)
        case "101":
            data = Data(#"{"playabilityStatus":{"status":"OK"},"streamingData":{"serverAbrStreamingUrl":"example"}}"#.utf8)
        case "92" where request.value(forHTTPHeaderField: "X-Goog-Visitor-Id") == "fixture":
            guard let file = Bundle(for: TubeCacheTests.self).url(forResource: "player", withExtension: "json"),
                  let fixture = try? Data(contentsOf: file) else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            data = fixture
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
