import XCTest
@testable import Sortomat

/// The command line runs the same rules as the app, so the same brakes have to
/// hold it: the pause, and the monthly limit on what the model may cost.
final class HeadlessPassTests: XCTestCase {
    private var dir: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = fm.temporaryDirectory.appendingPathComponent("sortomat-headless-\(UUID().uuidString)")
        for name in ["watch", "second", "target"] {
            try fm.createDirectory(at: dir.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        setenv("SORTOMAT_CONFIG_DIR", dir.path, 1)
        URLProtocol.registerClass(ModelStub.self)
        ModelStub.requests = 0
    }

    override func tearDownWithError() throws {
        URLProtocol.unregisterClass(ModelStub.self)
        unsetenv("SORTOMAT_CONFIG_DIR")
        try? fm.removeItem(at: dir)
    }

    // MARK: - The pause

    func testAPausedRunLeavesEveryFileWhereItIs() async throws {
        let file = try plantFile("report.txt")
        var config = Config(rules: [rule(preRules: [textRule])], providerRequiresKey: false)
        config.paused = true

        let held = await HeadlessRunner.pass(config: config, apiKey: "", apply: true)
        XCTAssertEqual(held, .held)
        XCTAssertTrue(fm.fileExists(atPath: file.path), "the brake is on")

        config.paused = false
        let resumed = await HeadlessRunner.pass(config: config, apiKey: "", apply: true)
        XCTAssertEqual(resumed, .clean)
        XCTAssertFalse(fm.fileExists(atPath: file.path), "and released again it files as before")
    }

    func testAPreviewStillWorksWhilePaused() async throws {
        let file = try plantFile("report.txt")
        var config = Config(rules: [rule(preRules: [textRule])], providerRequiresKey: false)
        config.paused = true

        let outcome = await HeadlessRunner.pass(config: config, apiKey: "", apply: false)
        XCTAssertEqual(outcome, .clean, "looking moves nothing, so nothing holds it")
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    // MARK: - The monthly limit

    func testTheModelIsNotAskedOnceTheMonthlyLimitIsReached() async throws {
        let file = try plantFile("mystery.txt")
        SpendStore(month: SpendStore.monthKey(), input: 1_000_000, output: 0).save()

        let outcome = await HeadlessRunner.pass(config: priced(limit: 1), apiKey: "k", apply: true)
        XCTAssertEqual(ModelStub.requests, 0, "the limit is reached; one more call is past it")
        XCTAssertEqual(outcome, .clean, "a file that waits is not an error")
        XCTAssertTrue(fm.fileExists(atPath: file.path))
    }

    func testWhatARunSpendsCountsTowardsTheMonth() async throws {
        let file = try plantFile("mystery.txt")
        SpendStore(month: SpendStore.monthKey(), input: 100, output: 10).save()

        _ = await HeadlessRunner.pass(config: priced(limit: 0), apiKey: "k", apply: true)
        XCTAssertEqual(ModelStub.requests, 1)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertEqual(SpendStore.load().usage, TokenUsage(input: 105, output: 12))
    }

    func testALimitReachedByOneRuleStopsTheNext() async throws {
        _ = try plantFile("mystery.txt")
        let waiting = try plantFile("riddle.txt", in: "second")
        var config = priced(limit: 0.000_001)
        config.rules.append(rule(watching: "second"))

        _ = await HeadlessRunner.pass(config: config, apiKey: "k", apply: true)
        XCTAssertEqual(ModelStub.requests, 1)
        XCTAssertTrue(fm.fileExists(atPath: waiting.path))
    }

    func testANewMonthStartsAtZero() {
        var spend = SpendStore(month: "2020-01", input: 900, output: 90)
        spend.add(TokenUsage(input: 5, output: 2))
        XCTAssertEqual(spend, SpendStore(month: SpendStore.monthKey(), input: 5, output: 2))
    }

    // MARK: - Fixtures

    private var textRule: PreRule {
        PreRule(match: .glob, pattern: "*.txt", action: .route, routePath: "Text")
    }

    private func rule(watching folder: String = "watch", preRules: [PreRule] = []) -> Rule {
        Rule(name: folder, watchPath: dir.appendingPathComponent(folder).path,
             targetPath: dir.appendingPathComponent("target").path, preRules: preRules)
    }

    /// One rule that has to ask the model, at one unit of money per million
    /// tokens read.
    private func priced(limit: Double) -> Config {
        Config(rules: [rule()], apiBase: "https://llm.test", inputPricePerMTok: 1,
               outputPricePerMTok: 0, monthlyBudget: limit)
    }

    /// A file old enough to pass the stability probe.
    private func plantFile(_ name: String, in folder: String = "watch") throws -> URL {
        let url = dir.appendingPathComponent("\(folder)/\(name)")
        try name.write(to: url, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)],
                             ofItemAtPath: url.path)
        return url
    }
}

/// Answers every call to the model with one verdict that cost five tokens in
/// and two out, and counts the calls.
private final class ModelStub: URLProtocol {
    static var requests = 0

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "llm.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests += 1
        let body = #"{"choices":[{"message":{"content":"{\"action\":\"move\",\"folder\":\"A\",\"filename\":\"x.txt\"}"}}],"usage":{"prompt_tokens":5,"completion_tokens":2}}"#
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
