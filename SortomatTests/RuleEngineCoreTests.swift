import XCTest
import UniformTypeIdentifiers
@testable import Sortomat

/// A fact source with no file system behind it: the whole point of the engine
/// being pure is that this is enough to test every rule.
struct StubFactSource: FactSource {
    var stat = StatFacts()
    var metadata = MetadataFacts()
    var header = HeaderFacts()
    var content = ContentFacts()
    var resolvedKind: Kind?
    var duplicate = false

    func statFacts() -> StatFacts { stat }
    func metadataFacts() -> MetadataFacts { metadata }
    func headerFacts() -> HeaderFacts { header }
    func contentFacts() -> ContentFacts { content }
    func kind() -> Kind? { resolvedKind }
    func isDuplicateInTarget() -> Bool { duplicate }
}

final class GlobTests: XCTestCase {
    private func matches(_ pattern: String, _ name: String, caseSensitive: Bool = false) -> Bool {
        Glob(pattern: pattern, caseSensitive: caseSensitive).matches(name)
    }

    func testBraceSetsMatchInsteadOfBecomingLiterals() {
        // The old engine escaped { } into literal characters, so this pattern —
        // what anyone who has used a shell writes — matched nothing at all.
        XCTAssertTrue(matches("*.{jpg,png,heic}", "holiday.png"))
        XCTAssertTrue(matches("*.{jpg,png,heic}", "holiday.jpg"))
        XCTAssertFalse(matches("*.{jpg,png,heic}", "holiday.gif"))
    }

    func testCharacterClasses() {
        XCTAssertTrue(matches("IMG_[0-9][0-9][0-9][0-9].jpg", "IMG_2026.jpg"))
        XCTAssertFalse(matches("IMG_[0-9][0-9][0-9][0-9].jpg", "IMG_20a6.jpg"))
        XCTAssertTrue(matches("[!x]ile.txt", "file.txt"))
        XCTAssertFalse(matches("[!x]ile.txt", "xile.txt"))
    }

    func testMatchingIsAnchoredToTheWholeName() {
        XCTAssertFalse(matches("Screenshot", "Screenshot 2026-01-01.png"))
        XCTAssertTrue(matches("*Screenshot*", "Screenshot 2026-01-01.png"))
        XCTAssertFalse(matches("*.jpg", "photo.jpg.txt"))
    }

    func testDecomposedNamesMatchComposedPatterns() {
        // A name from an HFS+ volume is NFD; a pattern typed into a text field
        // is NFC. Before folding, this never matched.
        let decomposed = "A\u{0308}rzte.pdf"
        XCTAssertTrue(matches("*Ärzte*", decomposed))
        XCTAssertTrue(matches("Ärzte.pdf", decomposed))
    }

    func testCaseSensitivityIsOptOut() {
        XCTAssertTrue(matches("*.JPG", "photo.jpg"))
        XCTAssertFalse(matches("*.JPG", "photo.jpg", caseSensitive: true))
    }

    func testSingleStarStopsAtSeparatorInPathMode() {
        let shallow = Glob(pattern: "Invoices/*.pdf", matchesSeparator: false)
        XCTAssertTrue(shallow.matches("Invoices/one.pdf"))
        XCTAssertFalse(shallow.matches("Invoices/2026/one.pdf"))
        let deep = Glob(pattern: "Invoices/**.pdf", matchesSeparator: false)
        XCTAssertTrue(deep.matches("Invoices/2026/one.pdf"))
    }

    func testEscapedMetacharacters() {
        XCTAssertTrue(matches("a\\*b.txt", "a*b.txt"))
        XCTAssertFalse(matches("a\\*b.txt", "axxb.txt"))
    }

    func testAStarMatchesAcrossAnEarlierDoubleStar() {
        // The matcher kept one backtrack point for the whole match, which is
        // only correct when every star can absorb any character. `*` may not
        // cross a separator, so a dead end that killed the newest star was
        // treated as the end of the match — even though an earlier `**` could
        // still stretch and re-align everything after it. The first case here
        // is the most ordinary rule anyone would write.
        for (pattern, subject) in [("**/*.pdf", "a/b/c.pdf"),
                                   ("**/*x", "x/1/2x"),
                                   ("**/*.tmp", "z/.tmp/a.tmp"),
                                   ("a**b*c", "ab/bc")] {
            XCTAssertTrue(Glob(pattern: pattern, matchesSeparator: false).matches(subject),
                          "«\(pattern)» should match «\(subject)»")
        }
        // And the separator restriction still holds.
        XCTAssertFalse(Glob(pattern: "*a", matchesSeparator: false).matches("b/a"))
        XCTAssertFalse(Glob(pattern: "*", matchesSeparator: false).matches("a/b"))
        XCTAssertFalse(Glob(pattern: "*/*", matchesSeparator: false).matches("a/b/c"))
        XCTAssertTrue(Glob(pattern: "**a", matchesSeparator: false).matches("b/a"))
        XCTAssertTrue(Glob(pattern: "*/*", matchesSeparator: false).matches("a/b"))
    }
    func testANegatedSetIsNotAWildcardForTheSeparator() {
        // `?` never crossed a separator; a negated set did, which let a
        // path-shaped rule reach into a subfolder it did not name.
        XCTAssertFalse(Glob(pattern: "a[!x]b", matchesSeparator: false).matches("a/b"))
        XCTAssertTrue(Glob(pattern: "a[!x]b", matchesSeparator: true).matches("a/b"))
        // A bracket right after the negation marker is a member, not the close.
        XCTAssertTrue(Glob(pattern: "[!]]").matches("a"))
        XCTAssertFalse(Glob(pattern: "[!]]").matches("]"))
    }

    func testDoubleStarMatchesNoDirectoriesAtAll() {
        // `**/` is zero *or more* directories in bash's globstar and in
        // gitignore, and the doc comment above calls `**/*.pdf` the most
        // ordinary rule anyone would write — but compiled as a star followed
        // by a literal `/`, that slash had to match a real one, so every file
        // sitting directly in the watched folder was silently missed.
        let anyDepth = Glob(pattern: "**/*.pdf", matchesSeparator: false)
        XCTAssertTrue(anyDepth.matches("c.pdf"), "a file in the root is at «any depth» too")
        XCTAssertTrue(anyDepth.matches("a/b/c.pdf"))
        let between = Glob(pattern: "a/**/b", matchesSeparator: false)
        XCTAssertTrue(between.matches("a/b"))
        XCTAssertTrue(between.matches("a/x/b"))
        XCTAssertTrue(between.matches("a/x/y/b"))
        // And the guards that must not move: one star still stops at a
        // separator, and `**` on its own still crosses them.
        XCTAssertTrue(Glob(pattern: "Invoices/*.pdf", matchesSeparator: false)
            .matches("Invoices/x.pdf"))
        XCTAssertFalse(Glob(pattern: "Invoices/*.pdf", matchesSeparator: false)
            .matches("Invoices/Sub/x.pdf"))
        XCTAssertFalse(Glob(pattern: "*/*", matchesSeparator: false).matches("a/b/c"))
        XCTAssertTrue(Glob(pattern: "**", matchesSeparator: false).matches("a/b/c"))
    }
}

final class ValueCoercionTests: XCTestCase {
    func testDurationSuffixMonthsBeatsMinutes() {
        // "mo" has to be tested before "m", or three months is three minutes —
        // exactly the kind of bug a blind implementation ships.
        XCTAssertEqual(ValueCoercion.parseTimeSpan("3mo"), TimeSpan(amount: 3, unit: .months))
        XCTAssertEqual(ValueCoercion.parseTimeSpan("3m"), TimeSpan(amount: 3, unit: .minutes))
    }

    func testBareNumberMeansDays() {
        XCTAssertEqual(ValueCoercion.timeSpan(.number(30)), TimeSpan(amount: 30, unit: .days))
        XCTAssertEqual(ValueCoercion.parseTimeSpan("30"), TimeSpan(amount: 30, unit: .days))
    }

    func testByteSuffixes() {
        XCTAssertEqual(ValueCoercion.parseNumber("500MB"), 500_000_000)
        XCTAssertEqual(ValueCoercion.parseNumber("1.5GB"), 1_500_000_000)
        XCTAssertEqual(ValueCoercion.parseNumber("4KiB"), 4096)
        XCTAssertEqual(ValueCoercion.parseNumber("12"), 12)
        XCTAssertNil(ValueCoercion.parseNumber("later"))
    }

    func testATimeSpanThatNamesNoDateFailsTheTestInsteadOfTheApp() {
        // `Int(_: Double)` traps on NaN and infinity, and Swift parses every
        // one of these — so an age condition reading `inf` used to take the
        // whole app down rather than making the condition false.
        let calendar = Calendar(identifier: .gregorian)
        for text in ["infd", "inf", "nan", "1e999d"] {
            let span = ValueCoercion.parseTimeSpan(text)
            XCTAssertNotNil(span, "«\(text)» parses as a Double, so it reaches cutoff: \(text)")
            XCTAssertNil(span?.cutoff(from: Date(), calendar: calendar), "got a date for «\(text)»")
        }
    }

    func testFractionalSpansMeanWhatTheySay() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(TimeSpan(amount: 1.5, unit: .hours).cutoff(from: now, calendar: calendar),
                       now.addingTimeInterval(-5_400), "1.5h is ninety minutes, not two hours")
        // Fixed seconds for days is also what the legacy engine did
        // (`timeIntervalSince(mtime) / 86_400`), which the migration promises
        // to preserve exactly.
        XCTAssertEqual(TimeSpan(amount: 30, unit: .days).cutoff(from: now, calendar: calendar),
                       now.addingTimeInterval(-30 * 86_400))
    }

    func testCalendarArithmeticUsesRealMonths() {
        // The date is written down rather than computed. Asserting against
        // `calendar.date(byAdding: .month, value: -1, to: now)` is what
        // `cutoff` *does*, so the test restated the implementation and could
        // not fail for the right reason. A month before 31 March 2026 is 28
        // February — the whole point of using the calendar instead of 30 days
        // — and the zone is pinned because a literal date needs one.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = DateComponents(calendar: calendar, year: 2026, month: 3, day: 31).date!
        let expected = DateComponents(calendar: calendar, year: 2026, month: 2, day: 28).date!
        XCTAssertEqual(TimeSpan(amount: 1, unit: .months).cutoff(from: now, calendar: calendar),
                       expected)
        // Thirty days would be 1 March, which is the answer this exists to
        // rule out.
        XCTAssertNotEqual(TimeSpan(amount: 1, unit: .months).cutoff(from: now, calendar: calendar),
                          now.addingTimeInterval(-30 * 86_400))
    }

    func testADateMeansTheSameThingOnEveryCalendar() {
        // `DateFormatter` reads "2026-01-05" as year 2026 *of the calendar it
        // holds*. Handed the caller's, a machine set to the Buddhist calendar
        // read it as 1483 CE — so `modifiedBefore 2026-01-05` matched every
        // file on disk. The digit formats are a Gregorian convention; only the
        // time zone is the caller's to decide.
        let utc = TimeZone(identifier: "UTC")!
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = utc
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = utc
        let value = ConditionValue.text("2026-01-05")
        let reference = ValueCoercion.date(value, calendar: gregorian)
        XCTAssertNotNil(reference, "the format has to parse at all for this to mean anything")
        XCTAssertEqual(ValueCoercion.date(value, calendar: buddhist), reference)
    }
}

final class TokenTemplateTests: XCTestCase {
    private func render(_ template: String,
                        _ values: [String: TemplateValue] = [:]) -> String {
        TokenTemplate(template)
            .render(timeZone: TimeZone(identifier: "UTC")!) { values[$0] }
            .string()
    }

    func testInterpolatedValuesCannotCreateFolders() {
        // Sanitizer.destination splits on "/" *before* sanitizing components,
        // so a slash inside a value would silently make a directory.
        XCTAssertEqual(render("{title}.mp3", ["title": .text("AC/DC — Back in Black")]),
                       "AC DC — Back in Black.mp3")
        XCTAssertEqual(render("{title}", ["title": .text("a\\b")]), "a b")
    }

    func testLiteralSeparatorsStillMakeFolders() {
        XCTAssertEqual(render("{year}/{name}", ["year": .text("2026"), "name": .text("x.pdf")]),
                       "2026/x.pdf")
    }

    func testEscapedBraces() {
        XCTAssertEqual(render("{{literal}}"), "{literal}")
    }

    func testDateFilterIsGregorianAndPOSIX() {
        let date = Date(timeIntervalSince1970: 1_767_225_600)   // 2026-01-01T00:00:00Z
        XCTAssertEqual(render("{d|date:'yyyy-MM'}", ["d": .date(date)]), "2026-01")
        XCTAssertEqual(render("{d|date:'MMMM'}", ["d": .date(date)]), "January")
    }

    func testFallbackChain() {
        XCTAssertEqual(render("{a|or:b|default:'none'}", ["b": .text("second")]), "second")
        XCTAssertEqual(render("{a|or:b|default:'none'}"), "none")
    }

    func testFilters() {
        XCTAssertEqual(render("{s|slug}", ["s": .text("Wärme & Kälte")]), "warme-kalte")
        XCTAssertEqual(render("{s|upper}", ["s": .text("abc")]), "ABC")
        XCTAssertEqual(render("{n|pad:4}", ["n": .number(7)]), "0007")
        XCTAssertEqual(render("{s|before:'-'}", ["s": .text("ACME-2026")]), "ACME")
        XCTAssertEqual(render("{s|after:'-'}", ["s": .text("ACME-2026")]), "2026")
        XCTAssertEqual(render("{s|replace:'a':'o'}", ["s": .text("cat")]), "cot")
    }




    func testPaddingNothingProducesNothing() {
        // Padding an absent value invented one: `{n|pad:4}` became the literal
        // folder «0000», and because `default:` only fires on empty text it
        // also meant the fallback could never be reached.
        XCTAssertEqual(render("{n|pad:4}"), "")
        XCTAssertEqual(render("{n|pad:4|default:'none'}"), "none")
    }

    func testAPathValueLosesItsLeadingSlashEvenBehindWhitespace() {
        // A model answer arriving with a space or a newline in front is
        // ordinary; stripping slashes before trimming left the slash on, and
        // `Sanitizer` then refused the whole destination.
        for value in [" /Users/x/Docs", "\n/Users/x/Docs", "/Users/x/Docs"] {
            XCTAssertFalse(TokenTemplate.escapePathValue(value).hasPrefix("/"),
                           "got: \(TokenTemplate.escapePathValue(value))")
        }
        XCTAssertEqual(TokenTemplate.escapePathValue(" Rechnungen/2026 "), "Rechnungen/2026")
    }

    func testAnUnintelligibleConditionMatchesNothingRatherThanEverything() throws {
        // `.all` with no items is vacuously true, so decoding a malformed
        // `when` into an empty group turned one typo into a step that claimed
        // every file and ran its actions on all of them.
        for malformed in ["\"nonsense\"", "[1,2,3]", "42"] {
            let json = Data("{\"when\":\(malformed),\"then\":[]}".utf8)
            let step = try JSONDecoder().decode(RuleStep.self, from: json)
            XCTAssertEqual(step.when.mode, .any, "malformed «\(malformed)» must fail closed")
            XCTAssertTrue(step.when.items.isEmpty)
        }
        // An *absent* `when` reads the same way, which reverses what this test
        // asserted when it was written. The reason given then was that a
        // missing `when` is "the editor's starting state" — and that is not
        // true of this path: `RuleStep` has no custom `encode`, and
        // `ConditionGroup.encode` always writes `mode` and `items`, so a step
        // this app saved *always* carries a `when` and decodes through the
        // canonical path. The editor's starting state comes from the
        // memberwise initializer, which is still `.all`. Nothing but a
        // hand-written config can reach the line below, which is exactly the
        // audience this decoder fails closed for.
        let bare = try JSONDecoder().decode(RuleStep.self, from: Data("{\"then\":[]}".utf8))
        XCTAssertEqual(bare.when.mode, .any)
        XCTAssertEqual(RuleStep().when.mode, .all, "the editor's own new step is unchanged")
    }

    func testAModeThisBuildDoesNotKnowMatchesNothing() throws {
        // A newer build's mode read as `.all` would mean "every one of these",
        // or, with no items, every file. Unintelligible means never match here,
        // the same as a `when` that is a string or a number.
        let step = try JSONDecoder().decode(RuleStep.self, from: Data(
            #"{"when":{"mode":"atLeastTwo","items":[{"attr":"ext","op":"is","value":"pdf"}]}}"#.utf8))
        XCTAssertEqual(step.when.mode, .any)
        XCTAssertTrue(step.when.items.isEmpty)
        // And a mode that differs only in case is still that mode.
        let cased = try JSONDecoder().decode(RuleStep.self, from: Data(
            #"{"when":{"mode":"NONE","items":[]}}"#.utf8))
        XCTAssertEqual(cased.when.mode, ConditionGroup.Mode.none)
    }

    func testAnItemsValueThatIsNotAListClaimsNothing() throws {
        // An object where a list belongs left `.all` with no conditions, which
        // is vacuously true and claims every file — the same fail-open shape as
        // an unreadable `when`, one level down.
        let step = try JSONDecoder().decode(RuleStep.self, from: Data(
            #"{"when":{"mode":"all","items":{"attr":"kind","op":"is","value":"pdf"}}}"#.utf8))
        XCTAssertEqual(step.when.mode, .any)
        XCTAssertTrue(step.when.items.isEmpty)
        // An *explicitly* empty list is untouched: that is the editor's own
        // new step, and the validator already says what it does.
        let empty = try JSONDecoder().decode(RuleStep.self, from: Data(
            #"{"when":{"mode":"all","items":[]}}"#.utf8))
        XCTAssertEqual(empty.when.mode, .all)
    }

    func testCaseSensitivityIsReadWhateverItsSpelling() throws {
        // `mode` is case-folded; this was not, so `"Sensitive"` silently became
        // insensitive. `kindSource` is deliberately *not* folded — its cases
        // are camel-cased and lowering the input would stop them matching.
        let test = try JSONDecoder().decode(ConditionTest.self, from: Data(
            #"{"attr":"name","op":"is","value":"x","caseSensitivity":"Sensitive","kindSource":"extensionTable"}"#.utf8))
        XCTAssertEqual(test.caseSensitivity, .sensitive)
        XCTAssertEqual(test.kindSource, .extensionTable)
    }

    func testCounterIsAHoleTheCallerFills() {
        let rendered = TokenTemplate("{stem}-{counter|pad:3}.{ext}")
            .render { token in
                token == "stem" ? .text("shot") : (token == "ext" ? .text("png") : nil)
            }
        XCTAssertTrue(rendered.hasCounter)
        XCTAssertEqual(rendered.string(counter: 2), "shot-002.png")
    }

    func testAMistypedPadDoesNotAskForATerabyteOfZeros() {
        // `round:` is clamped with a comment about not hanging the editor's
        // live preview; `pad:` had the identical exposure and no clamp, and
        // `String(repeating:count:)` does not decline politely.
        XCTAssertEqual(render("{n|pad:999999999999}", ["n": .text("7")]).count, 64)
        XCTAssertEqual(render("{n|pad:4}", ["n": .text("7")]), "0007")
        XCTAssertEqual(render("{n|pad:-3}", ["n": .text("7")]), "7")
    }

    func testReplaceWithNothingToFindLeavesTheValueAlone() {
        // An empty find matches at every position, so `replace:'':'-'` turned
        // "ab" into "-a-b-". Every other malformed `replace` argument already
        // returned the value untouched.
        XCTAssertEqual(render("{n|replace:'':'-'}", ["n": .text("ab")]), "ab")
        XCTAssertEqual(render("{n|replace:'a':'-'}", ["n": .text("ab")]), "-b")
    }

    func testANewlineOnlyValueIsEmptyEnoughForDefault() {
        // `escapeValue` collapses whitespace, so a value that is only a
        // newline rendered as nothing — while `default:`, which asks whether
        // the value is empty, trimmed only spaces and stayed quiet.
        XCTAssertEqual(render("{a|default:'none'}", ["a": .text("\n")]), "none")
        XCTAssertEqual(render("{a|default:'none'}", ["a": .text("  ")]), "none")
        XCTAssertEqual(render("{a|default:'none'}", ["a": .text("x")]), "x")
    }

    func testAnOrFallbackIsEscapedByTheTokenThatAnsweredIt() {
        // Escaping by the placeholder's *first* token meant a title reached
        // `escapePathValue`, which keeps `/` — so «AC/DC» quietly became a
        // folder, the one thing `escapeValue` exists to prevent. And the other
        // way round a real path had its separators mangled into spaces.
        XCTAssertEqual(render("{model.path|or:title}", ["title": .text("AC/DC")]),
                       "AC DC", "a title is not a path, whatever asked for it first")
        XCTAssertEqual(render("{title|or:relpath}", ["relpath": .text("a/b")]),
                       "a/b", "and a path keeps its separators")
        // The unchained cases are untouched.
        XCTAssertEqual(render("{model.path}", ["model.path": .text("a/b")]), "a/b")
        XCTAssertEqual(render("{title}", ["title": .text("AC/DC")]), "AC DC")
    }

    func testADoubledApostropheIsOneApostrophe() {
        // `''` the way `DateFormatter` spells it. Refusing to unwrap on *any*
        // apostrophe — to protect the two-piece `replace:'a':'o'` form — left
        // the quotes attached, to be written into the folder name.
        XCTAssertEqual(render("{a|default:'Mike\'\'s Mac'}", [:]), "Mike's Mac")
        XCTAssertEqual(render("{a|replace:'a':'o'}", ["a": .text("banana")]), "bonono")
        // A *lone* apostrophe still cannot be written: every scanner toggles on
        // `'`, so an odd count makes the closing brace look quoted. That is the
        // parser half of this, and it is a follow-up rather than a fix here.
        XCTAssertFalse(TokenTemplate("{a|default:'Mike\'s Mac'}").isValid)
    }

    func testUnknownFilterIsReportedRatherThanSwallowed() {
        let template = TokenTemplate("{name|frobnicate}")
        XCTAssertFalse(template.isValid)
        XCTAssertEqual(template.errors, [.unknownFilter("frobnicate")])
    }

    func testUnterminatedPlaceholderIsReported() {
        XCTAssertEqual(TokenTemplate("{name").errors, [.unterminatedPlaceholder])
    }

    func testASlashHidingBehindWhitespaceIsStrippedToo() {
        // One stripping pass, then a trim, put the slash back: "/ /tmp" lost
        // its first slash, the trim removed the space behind it, and what came
        // out was "/tmp" — the absolute path this function exists to prevent,
        // which `Sanitizer` then refuses, leaving the file where it was.
        XCTAssertEqual(TokenTemplate.escapePathValue("/ /tmp"), "tmp")
        XCTAssertEqual(TokenTemplate.escapePathValue("/\n/tmp"), "tmp")
        XCTAssertEqual(TokenTemplate.escapePathValue(" /Users/x"), "Users/x")
        XCTAssertEqual(TokenTemplate.escapePathValue("Rechnungen/ 2026"), "Rechnungen/ 2026",
                       "a space *inside* the value is part of it")
    }
}

final class ConditionEvaluatorTests: XCTestCase {
    private let calendar = Calendar(identifier: .gregorian)

    private func facts(name: String = "Rechnung ACME 2026-03-01.pdf",
                       source: StubFactSource = StubFactSource(),
                       policy: FileFacts.ContentPolicy = .allowed) -> FileFacts {
        let root = URL(fileURLWithPath: "/watch")
        return FileFacts(url: root.appendingPathComponent(name), watchRoot: root,
                         source: source, contentPolicy: policy)
    }

    private func evaluate(_ test: ConditionTest, _ facts: FileFacts,
                          now: Date = Date()) -> ConditionEvaluator.TestResult {
        ConditionEvaluator.evaluate(test, facts: facts, now: now, calendar: calendar)
    }

    func testEveryValueInAListIsChecked() {
        // `isIn` means "one of these", and `notIn` failed open: a file tagged
        // `urgent` passed "notIn work, urgent" because only `work` was read.
        let file = facts(source: StubFactSource(stat: StatFacts(tags: ["urgent"])))
        // "urgent" is the *second* value; only the first was ever read.
        XCTAssertEqual(
            evaluate(ConditionTest(attribute: .tags, op: .isIn,
                                   value: .list(["work", "urgent"])), file).verdict, .pass)
        XCTAssertEqual(
            evaluate(ConditionTest(attribute: .tags, op: .notIn,
                                   value: .list(["work", "urgent"])), file).verdict, .fail)
    }

    func testExtensionAndNameOperators() {
        let file = facts()
        XCTAssertEqual(evaluate(ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")), file).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .name, op: .beginsWith, value: .text("Rechnung")), file).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .stem, op: .contains, value: .text("acme")), file).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .ext, op: .isIn, value: .list(["pdf", "epub"])), file).verdict, .pass)
    }

    func testAMissingFactIsUnavailableNotFalse() {
        // "This photo has no capture date" and "this photo was taken in 2019"
        // are different answers to "why didn't my rule fire".
        let result = evaluate(ConditionTest(attribute: .dateCaptured, op: .olderThan, value: .text("30d")), facts())
        XCTAssertEqual(result.verdict, .unavailable)
        XCTAssertNil(result.actual)
    }

    func testContentConditionUnderMetadataOnlyIsBlockedNotFailed() {
        let file = facts(source: StubFactSource(content: ContentFacts(text: "secret")),
                         policy: .blocked)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .text, op: .contains, value: .text("secret")), file).verdict,
                       .blockedByPrivacy)
    }

    func testSizeAcceptsHumanUnits() {
        let file = facts(source: StubFactSource(stat: StatFacts(size: 900_000_000)))
        XCTAssertEqual(evaluate(ConditionTest(attribute: .size, op: .gt, value: .text("500MB")), file).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .size, op: .lt, value: .text("500MB")), file).verdict, .fail)
    }

    func testAgeUsesTheDateItIsAskedFor() {
        let now = Date()
        let old = now.addingTimeInterval(-60 * 86_400)
        // The whole point of P1: a file downloaded today whose mtime is old is
        // *new* by dateAdded and *old* by dateModified, and the rule says which.
        let file = facts(source: StubFactSource(stat: StatFacts(dateAdded: now, dateModified: old)))
        XCTAssertEqual(evaluate(ConditionTest(attribute: .dateModified, op: .olderThan, value: .text("30d")), file, now: now).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .dateAdded, op: .olderThan, value: .text("30d")), file, now: now).verdict, .fail)
    }

    func testTagsAreListOperators() {
        let file = facts(source: StubFactSource(stat: StatFacts(tags: ["Wichtig", "Steuer"])))
        XCTAssertEqual(evaluate(ConditionTest(attribute: .tags, op: .contains, value: .text("steuer")), file).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .tags, op: .containsAll, value: .list(["Steuer", "Wichtig"])), file).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .tags, op: .containsNone, value: .list(["Privat"])), file).verdict, .pass)
    }

    func testRegexCapturesAreHarvested() {
        let file = facts(name: "INV-2026-114.pdf")
        let test = ConditionTest(attribute: .stem, op: .matchesRegex,
                                 value: .text("INV-(?<year>[0-9]{4})-([0-9]+)"))
        let result = evaluate(test, file)
        XCTAssertEqual(result.verdict, .pass)
        XCTAssertEqual(result.captures["year"], "2026")
        XCTAssertEqual(result.captures["2"], "114")
    }

    func testAnUnknownAttributeIsReportedNotCrashed() {
        let result = evaluate(ConditionTest(attribute: Attribute("fromTheFuture"), op: .equals, value: .text("x")), facts())
        XCTAssertEqual(result.verdict, .unknownAttribute)
    }

    func testAnUnknownOperatorIsReported() {
        let result = evaluate(ConditionTest(attribute: .name, op: Operator("rhymesWith"), value: .text("x")), facts())
        XCTAssertEqual(result.verdict, .unknownOperator)
    }

    func testAnUnsafeRegexIsRejectedRatherThanRun() {
        let test = ConditionTest(attribute: .name, op: .matchesRegex, value: .text("(a+)+$"))
        XCTAssertEqual(evaluate(test, facts()).verdict, .invalidPattern)
    }

    func testEmptinessAnswersEvenForAMissingFact() {
        XCTAssertEqual(evaluate(ConditionTest(attribute: .comment, op: .isEmpty), facts()).verdict, .pass)
        XCTAssertEqual(evaluate(ConditionTest(attribute: .comment, op: .isNotEmpty), facts()).verdict, .fail)
    }

    func testAListConditionWithNoValueIsAMisconfigurationNotAMatch() {
        // Every other list operator says `.invalidValue` for a value that
        // coerces to no strings — a condition the editor left unfinished, or a
        // config with the `value` key missing. `equals` compared anyway, so it
        // read as «this file has no tags» and passed for every untagged file.
        let untagged = facts(source: StubFactSource(stat: StatFacts(tags: [])))
        XCTAssertEqual(
            evaluate(ConditionTest(attribute: .tags, op: .equals), untagged).verdict,
            .invalidValue)
        XCTAssertEqual(
            evaluate(ConditionTest(attribute: .tags, op: .equals, value: .list(["urgent"])),
                     untagged).verdict, .fail)
    }
}

final class RuleEvaluatorTests: XCTestCase {
    private func rule(_ steps: [RuleStep], fallback: Rule.Fallback = .skip) -> Rule {
        Rule(name: "R", watchPath: "/watch", targetPath: "/target",
             steps: steps, fallback: fallback)
    }

    private func context(_ rule: Rule, name: String = "Rechnung ACME.pdf",
                         source: StubFactSource = StubFactSource(),
                         allowModel: Bool = true) -> RuleEvaluator.Context {
        let root = URL(fileURLWithPath: "/watch")
        let facts = FileFacts(url: root.appendingPathComponent(name), watchRoot: root,
                              source: source)
        return RuleEvaluator.Context(rule: rule, facts: facts,
                                     timeZone: TimeZone(identifier: "UTC")!,
                                     allowModel: allowModel)
    }

    private func step(_ name: String, _ test: ConditionTest, _ actions: [RuleAction]) -> RuleStep {
        RuleStep(name: name, when: ConditionGroup(mode: .all, items: [.test(test)]), then: actions)
    }

    func testFirstMatchWins() {
        let rule = rule([
            step("Invoices", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                 [RuleAction(type: .move, template: "Finanzen/{stem}.{ext}")]),
            step("Everything", ConditionTest(attribute: .name, op: .matchesGlob, value: .text("*")),
                 [RuleAction(type: .move, template: "Rest/{name}")])
        ])
        guard case .decided(let placement, let trace) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.operation, .move)
        XCTAssertEqual(placement.relativePath?.string(), "Finanzen/Rechnung ACME.pdf")
        XCTAssertEqual(trace.steps.count, 1, "a claimed file must not be walked further")
        XCTAssertTrue(trace.summary.contains("Invoices"))
    }

    func testContinueLetsALaterStepDecide() {
        let rule = rule([
            step("Tag it", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                 [RuleAction(type: .addTags, tags: ["Rechnung"]), RuleAction(type: .proceed)]),
            step("File it", ConditionTest(attribute: .name, op: .matchesGlob, value: .text("*")),
                 [RuleAction(type: .move, template: "Finanzen/{name}")])
        ])
        guard case .decided(let placement, _) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.relativePath?.string(), "Finanzen/Rechnung ACME.pdf")
        XCTAssertEqual(placement.sideEffects.first?.values, ["Rechnung"])
    }

    func testFallbackSkipsWhenNothingMatched() {
        let rule = rule([
            step("Images", ConditionTest(attribute: .ext, op: .equals, value: .text("png")),
                 [RuleAction(type: .move, template: "Bilder/{name}")])
        ])
        guard case .decided(let placement, let trace) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.operation, .skip)
        XCTAssertEqual(trace.fallbackUsed, .skip)
    }

    func testModelIsRequestedOnlyWhenAllowed() {
        let rule = rule([
            step("Ask", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                 [RuleAction(type: .askModel)])
        ])
        guard case .needsModel(let request, let token, _) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a model request")
        }
        XCTAssertEqual(request.stepIndex, 0)

        guard case .deferred = RuleEvaluator.evaluate(context(rule, allowModel: false)) else {
            return XCTFail("without a key or budget the file must defer, not decide")
        }

        let answer = ModelAnswer(relativePath: "Finanzen/2026/ACME.pdf", confidence: 0.9)
        guard case .decided(let placement, _) = RuleEvaluator.resume(token, answer: answer,
                                                                    context: context(rule)) else {
            return XCTFail("expected a decision after the model answered")
        }
        XCTAssertEqual(placement.relativePath?.string(), "Finanzen/2026/ACME.pdf")
        XCTAssertEqual(placement.confidence, 0.9)
    }

    func testTheModelCanFillOneSlotOfADestinationTheUserWrote() {
        // The most Sortomat-shaped rule there is: everything about the
        // destination is deterministic except the one word nobody can write a
        // pattern for. The step asks for that word and then places the file
        // itself, so the model decides a folder name and not the filing.
        let capture = ConditionTest(attribute: .stem, op: .matchesRegex,
                                    value: .text("^(?<author>[^-]+) - (?<title>.+)$"))
        let rule = rule([
            step("Books", capture, [
                RuleAction(type: .askModel),
                RuleAction(type: .move,
                           template: "Bücher/{model.folder}/{match.author} — {match.title}.{ext}")
            ])
        ])
        let file = "Le Guin - The Dispossessed.epub"
        guard case .needsModel(_, let token, _) = RuleEvaluator.evaluate(context(rule, name: file)) else {
            return XCTFail("expected a model request")
        }
        // One word back, not a path: the rule wrote the rest.
        let answer = ModelAnswer(folder: "Science-Fiction", confidence: 0.95)
        guard case .decided(let placement, _) = RuleEvaluator.resume(
            token, answer: answer, context: context(rule, name: file)
        ) else {
            return XCTFail("expected a decision after the model answered")
        }
        XCTAssertEqual(placement.relativePath?.string(),
                       "Bücher/Science-Fiction/Le Guin — The Dispossessed.epub")
        // `.model` even though the *step* chose the shape of the destination:
        // origin answers "was a model involved", which is what lets the Inbox
        // show a confidence. `.step` maps to «Exact match — no guessing», and
        // there is a guess in this path.
        XCTAssertEqual(placement.origin, .model)
    }

    func testAModelAnswerStillDecidesWhenTheStepDoesNot() {
        // The other half of the same rule: with no placement of its own, the
        // step files where the model said, exactly as it always has.
        let rule = rule([
            step("Ask", ConditionTest(attribute: .ext, op: .equals, value: .text("epub")),
                 [RuleAction(type: .askModel)])
        ])
        let file = "whatever.epub"
        guard case .needsModel(_, let token, _) = RuleEvaluator.evaluate(context(rule, name: file)) else {
            return XCTFail("expected a model request")
        }
        guard case .decided(let placement, _) = RuleEvaluator.resume(
            token, answer: ModelAnswer(relativePath: "Bücher/Fantasy/x.epub"),
            context: context(rule, name: file)
        ) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.relativePath?.string(), "Bücher/Fantasy/x.epub")
    }

    func testAQuarantinedAnswerIsNotUsedToBuildADestination() {
        // The taxonomy or the confidence valve refused this answer, so it must
        // not end up inside a path the user's template builds out of it.
        let rule = rule([
            step("Books", ConditionTest(attribute: .ext, op: .equals, value: .text("epub")), [
                RuleAction(type: .askModel),
                RuleAction(type: .move, template: "Bücher/{model.folder}/{name}")
            ])
        ])
        let file = "whatever.epub"
        guard case .needsModel(_, let token, _) = RuleEvaluator.evaluate(context(rule, name: file)) else {
            return XCTFail("expected a model request")
        }
        let refused = ModelAnswer(folder: "Nicht im Set", reason: "out of taxonomy", quarantined: true)
        guard case .decided(let placement, _) = RuleEvaluator.resume(
            token, answer: refused, context: context(rule, name: file)
        ) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.operation, .quarantine)
        XCTAssertEqual(placement.origin, .confidence)
        XCTAssertEqual(placement.relativePath?.string().contains("Nicht im Set"), false)
    }

    func testActionsBeforeTheQuestionSurviveTheAnswer() {
        // The builder is fresh on every walk. A tag added *before* the step
        // asks the model has to be applied again when the answer comes back,
        // or it leaves with the pass that asked.
        let rule = rule([
            step("Books", ConditionTest(attribute: .ext, op: .equals, value: .text("epub")), [
                RuleAction(type: .addTags, tags: ["Buch"]),
                RuleAction(type: .askModel)
            ])
        ])
        let file = "whatever.epub"
        guard case .needsModel(_, let token, let waiting) = RuleEvaluator.evaluate(
            context(rule, name: file)
        ) else {
            return XCTFail("expected a model request")
        }
        // The trace of a file that is *waiting* has to show the tag too: the
        // walk returns before the loop's own assignment, so this trace was the
        // only one that lost it.
        XCTAssertFalse(waiting.steps.last?.actions.isEmpty ?? true,
                       "the action before the question is missing while the file waits")
        guard case .decided(let placement, _) = RuleEvaluator.resume(
            token, answer: ModelAnswer(relativePath: "Bücher/x.epub"),
            context: context(rule, name: file)
        ) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.relativePath?.string(), "Bücher/x.epub")
        XCTAssertEqual(placement.sideEffects, [SideEffect(type: .addTags, values: ["Buch"])])
    }

    func testCapturesReachTheDestination() {
        let test = ConditionTest(attribute: .stem, op: .matchesRegex,
                                 value: .text("^Rechnung (?<vendor>[A-Za-z]+)"))
        let rule = rule([
            step("Invoices", test, [RuleAction(type: .move, template: "Finanzen/{match.vendor}/{name}")])
        ])
        guard case .decided(let placement, _) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.relativePath?.string(), "Finanzen/ACME/Rechnung ACME.pdf")
    }

    func testACaptureFromAStepThatDidNotMatchDoesNotSurviveIt() {
        // The capture is recorded the moment its own condition passes, so in
        // an `all` group whose *later* condition fails, it was still in the
        // store when the next step rendered its destination.
        let capturing = RuleStep(name: "Never matches", when: ConditionGroup(mode: .all, items: [
            .test(ConditionTest(attribute: .stem, op: .matchesRegex,
                                value: .text("^Rechnung (?<vendor>[A-Za-z]+)"))),
            .test(ConditionTest(attribute: .ext, op: .equals, value: .text("zip")))
        ]), then: [RuleAction(type: .move, template: "Nie/{name}")])
        let later = step("Catch all", ConditionTest(attribute: .name, op: .matchesGlob,
                                                    value: .text("*")),
                         [RuleAction(type: .move, template: "Rest/{match.vendor}/{name}")])
        guard case .decided(let placement, _) = RuleEvaluator.evaluate(
            context(rule([capturing, later]))
        ) else {
            return XCTFail("expected a decision")
        }
        let rendered = placement.relativePath?.string() ?? ""
        XCTAssertFalse(rendered.contains("Rest/ACME"),
                       "«ACME» was captured by a step that did not claim the file: \(rendered)")
        XCTAssertTrue(rendered.hasSuffix("Rechnung ACME.pdf"), rendered)
    }

    func testTheFallbackDoesNotEatAStepsAnswer() {
        // `state.answer` is set whenever an answer is being resumed, including
        // one a *step* asked for. If that step no longer matches on the second
        // walk, the fallback was binding an answer written for another prompt —
        // with its own default options, and recorded as the fallback's own.
        let asking = rule([
            step("PDFs", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                 [RuleAction(type: .askModel)])
        ], fallback: .askModel)
        guard case .needsModel(_, let token, _) = RuleEvaluator.evaluate(
            context(asking, name: "Rechnung.pdf")
        ) else {
            return XCTFail("expected the step to ask")
        }
        let answer = ModelAnswer(relativePath: "Finanzen/x.pdf", confidence: 0.9)
        // Same rule, a file the step does not claim: only the fallback is left.
        guard case .needsModel(let request, _, _) = RuleEvaluator.resume(
            token, answer: answer, context: context(asking, name: "Foto.png")
        ) else {
            return XCTFail("the fallback has its own question to ask")
        }
        XCTAssertEqual(request.stepIndex, -1, "and it is the fallback's, not the step's")
    }

    func testAModelAnswerCannotEscapeTheTargetRoot() {
        // Not a change — a guarantee worth pinning. A review round asked for
        // `modelPath` to strip «..» itself; it does not need to, because
        // `Sanitizer.destination` refuses a relative path containing «..», a
        // leading «/» or a leading «~» outright, and every placement goes
        // through it. This test fails the day that stops being true.
        let asking = rule([
            step("Ask", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                 [RuleAction(type: .askModel)])
        ])
        guard case .needsModel(_, let token, _) = RuleEvaluator.evaluate(context(asking)) else {
            return XCTFail("expected a model request")
        }
        let hostile = ModelAnswer(relativePath: "../../Escape/x.pdf", confidence: 0.9)
        guard case .decided(let placement, _) = RuleEvaluator.resume(
            token, answer: hostile, context: context(asking)
        ) else {
            return XCTFail("expected a decision, not a crash")
        }
        let root = URL(fileURLWithPath: "/target")
        let rendered = placement.relativePath?.string() ?? ""
        // Refused outright is a correct answer; so is a path that stays inside
        // the root. Landing outside it is the only failure, and asserting the
        // guarantee rather than the mechanism keeps this test honest if the
        // mechanism ever moves.
        if let destination = try? Sanitizer.destination(target: root, relativePath: rendered,
                                                        originalExtension: "pdf") {
            XCTAssertTrue(destination.path.hasPrefix(root.path + "/"),
                          "a model answer landed outside the target root: \(destination.path)")
        }
    }

    func testNoneGroupNamesTheCulprit() {
        let group = ConditionGroup(mode: .none, items: [
            .test(ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")))
        ])
        let rule = rule([RuleStep(name: "Not PDFs", when: group,
                                  then: [RuleAction(type: .move, template: "X/{name}")])])
        guard case .decided(_, let trace) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(trace.steps.first?.matched, false)
        XCTAssertEqual(trace.steps.first?.culpritIndex, 0)
    }

    func testCheapConditionsAreEvaluatedFirst() {
        // The expensive one must never be reached once the free one fails.
        let group = ConditionGroup(mode: .all, items: [
            .test(ConditionTest(attribute: .text, op: .contains, value: .text("anything"))),
            .test(ConditionTest(attribute: .ext, op: .equals, value: .text("png")))
        ])
        let rule = rule([RuleStep(name: "S", when: group, then: [RuleAction(type: .skip)])])
        guard case .decided(_, let trace) = RuleEvaluator.evaluate(context(rule)) else {
            return XCTFail("expected a decision")
        }
        let tests = trace.steps.first?.tests ?? []
        XCTAssertEqual(tests.count, 2)
        XCTAssertEqual(tests[0].verdict, .notEvaluated, "the content condition must not be reached")
        // …and it says which condition it was. A blank row could report that
        // something was skipped but not what, which is the wrong half of the
        // answer for a trace that exists to explain a rule that did not fire.
        XCTAssertEqual(tests[0].attribute, Attribute.text.rawValue)
        XCTAssertEqual(tests[0].op, Operator.contains.rawValue)
        XCTAssertEqual(tests[1].verdict, .fail)
    }

    func testABareQuarantineActionStillLandsInTheQuarantineFolder() {
        // `bindModel` and `setTerminal` both default to the rule's quarantine
        // folder; the explicit action did not, so a `quarantine` step with no
        // template filed at the target root and split the one folder a review
        // workflow watches into two.
        var quarantining = rule([
            step("Odd", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                 [RuleAction(type: .quarantine)])
        ])
        quarantining.quarantineSubfolder = "Zu prüfen"
        guard case .decided(let placement, _) = RuleEvaluator.evaluate(context(quarantining)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(placement.operation, .quarantine)
        XCTAssertEqual(placement.relativePath?.string(), "Zu prüfen/Rechnung ACME.pdf")

        // A rule with no quarantine folder still files at the root, which is
        // what `testEmptyQuarantineFolderFilesAtTheTargetRoot` promises.
        quarantining.quarantineSubfolder = ""
        guard case .decided(let flat, _) = RuleEvaluator.evaluate(context(quarantining)) else {
            return XCTFail("expected a decision")
        }
        XCTAssertEqual(flat.relativePath?.string(), "Rechnung ACME.pdf")
    }

    func testAnAnswerCannotBindToARuleTheUserHasSinceReplaced() {
        // The round trip is asynchronous and the rule is editable while it is
        // in flight. `stepIndex`/`actionIndex` still address *an* `askModel`
        // afterwards — which is all the type check could ever see — so without
        // the rule's own identity on the token, an answer computed for one
        // prompt is bound to another.
        let steps = [step("Ask", ConditionTest(attribute: .ext, op: .equals, value: .text("pdf")),
                          [RuleAction(type: .askModel)])]
        let asked = rule(steps)
        guard case .needsModel(_, let token, _) = RuleEvaluator.evaluate(context(asked)) else {
            return XCTFail("expected a question")
        }
        let answer = ModelAnswer(folder: "Rechnungen", filename: "x.pdf", confidence: 0.9)

        let replaced = rule(steps)     // same shape, different rule
        guard case .needsModel = RuleEvaluator.resume(token, answer: answer,
                                                      context: context(replaced)) else {
            return XCTFail("a rule that did not ask must ask for itself")
        }
        guard case .decided = RuleEvaluator.resume(token, answer: answer,
                                                   context: context(asked)) else {
            return XCTFail("the rule that asked still binds its own answer")
        }
    }
}

final class RuleCodableTests: XCTestCase {
    private func decodeRule(_ json: String) throws -> Rule {
        try JSONDecoder().decode(Rule.self, from: Data(json.utf8))
    }

    func testAValueFromANewerBuildDecodesInsteadOfThrowing() throws {
        // A String enum would throw here, and ConfigStore would move the
        // user's whole rule set aside as corrupt.
        let rule = try decodeRule("""
        {"name":"R","fallback":"teleport","steps":[
          {"name":"S","when":{"all":[{"attribute":"telepathy","op":"vibesWith","value":"x"}]},
           "then":[{"type":"summon","to":"X/{name}"}]}]}
        """)
        // `.skip`, not `.askModel`: a fallback this build cannot read was
        // written by a newer one, and guessing "hand every unclaimed file to
        // the model" would spend money and send file content on a setting
        // nobody here chose. Unknown values are inert everywhere else in this
        // vocabulary — an unknown attribute or operator evaluates to false —
        // and this is the inert answer for a fallback.
        XCTAssertEqual(rule.fallback, .skip)
        XCTAssertEqual(rule.steps.count, 1)
        XCTAssertEqual(rule.steps[0].then[0].type, ActionType("summon"))
    }

    func testAConfigWithNoFallbackStillAsksTheModel() throws {
        // The legacy default, and the reason "unknown" and "absent" cannot be
        // treated alike: every config written before fallbacks existed relies
        // on this, and it must not drift with the change above.
        let rule = try decodeRule("""
        {"name":"R","steps":[{"name":"S","when":{"all":[]},"then":[]}]}
        """)
        XCTAssertEqual(rule.fallback, .askModel)
    }

    func testGroupSugarRoundTripsToTheCanonicalForm() throws {
        let rule = try decodeRule("""
        {"name":"R","steps":[{"name":"S","when":{"any":[
          {"attr":"ext","op":"is","value":"pdf"},
          {"all":[{"attr":"size","op":"gt","value":"1MB"}]}]},"then":[]}]}
        """)
        let group = rule.steps[0].when
        XCTAssertEqual(group.mode, .any)
        XCTAssertEqual(group.items.count, 2)
        if case .test(let test) = group.items[0] {
            XCTAssertEqual(test.attribute, .ext)
            XCTAssertEqual(test.value, .text("pdf"))
        } else {
            XCTFail("first item must decode as a test")
        }
        if case .group(let nested) = group.items[1] {
            XCTAssertEqual(nested.mode, .all)
        } else {
            XCTFail("second item must decode as a group")
        }

        let encoded = try JSONEncoder().encode(rule)
        let round = try JSONDecoder().decode(Rule.self, from: encoded)
        XCTAssertEqual(round.steps[0].when.mode, .any)
        XCTAssertEqual(round.steps[0].when.items.count, 2)
    }

    func testALegacyConfigIsUpgradedOnLoad() throws {
        // A config with no schema key *is* a legacy config; it is upgraded on
        // the way in so the rest of the app only ever sees one shape. With no
        // pre-rules there is nothing to convert, and the rule simply becomes
        // one this build owns.
        let rule = try decodeRule(#"{"name":"R","preRules":[]}"#)
        XCTAssertEqual(rule.schemaVersion, Rule.currentSchema)
        XCTAssertTrue(rule.steps.isEmpty)
        XCTAssertEqual(rule.fallback, .askModel, "an unclaimed file still goes to the model")
    }

    func testALegacyConfigThatNamesItsFallbackKeepsIt() throws {
        // `upgrade` always answers `.askModel`, and the decoder took that
        // answer even when the config had spelled a different one out. The
        // memberwise initializer has guarded this all along, with a comment
        // about two sites that must agree — this is the site that did not.
        let rule = try decodeRule(#"""
        {"name":"R","schemaVersion":1,"fallback":"skip",
         "preRules":[{"name":"Old","match":"glob","pattern":"*.pdf","action":"skip"}]}
        """#)
        XCTAssertEqual(rule.steps.count, 1, "the pre-rule still becomes a step")
        XCTAssertEqual(rule.fallback, .skip, "and the config's own fallback survives it")
        // A legacy config that says nothing still gets the legacy default.
        let quiet = try decodeRule(#"""
        {"name":"R","schemaVersion":1,
         "preRules":[{"name":"Old","match":"glob","pattern":"*.pdf","action":"skip"}]}
        """#)
        XCTAssertEqual(quiet.fallback, .askModel)
    }

    func testValuesKeepTheirJSONType() throws {
        let rule = try decodeRule("""
        {"name":"R","steps":[{"when":{"all":[
          {"attr":"size","op":"gt","value":25},
          {"attr":"isHidden","op":"isTrue","value":true},
          {"attr":"ext","op":"in","value":["pdf","epub"]},
          {"attr":"dateAdded","op":"olderThan","value":"30d"}]},"then":[]}]}
        """)
        let items = rule.steps[0].when.items
        guard case .test(let size) = items[0], case .test(let hidden) = items[1],
              case .test(let list) = items[2], case .test(let age) = items[3] else {
            return XCTFail("all four must decode as tests")
        }
        XCTAssertEqual(size.value, .number(25))
        XCTAssertEqual(hidden.value, .bool(true))
        XCTAssertEqual(list.value, .list(["pdf", "epub"]))
        XCTAssertEqual(age.value, .text("30d"))
    }

    func testAStepWithoutAWhenClaimsNothing() throws {
        // `ConditionGroup` fails closed for a `when` it cannot read; an absent
        // one was the path still failing open. This is the shape a
        // hand-written config gets wrong, and it ran its `then` on every file.
        let rule = try decodeRule("""
        {"name":"R","steps":[{"name":"PDFs","then":[{"type":"move","to":"PDFs/{name}"}]}]}
        """)
        XCTAssertEqual(rule.steps[0].when.mode, .any)
        XCTAssertTrue(rule.steps[0].when.items.isEmpty, "and .any with no items never matches")
    }
}

final class KindResolverTests: XCTestCase {
    func testZipContainerDocumentsAreNotArchives() {
        // OOXML and OpenDocument files are zip containers, so a `.docx`
        // conforms to `public.zip-archive` as well as to its own type. With
        // `.archive` ahead of `.document` in the conformance list, every Word
        // file resolved through Launch Services sorted into Archives —
        // `.spreadsheet` and `.presentation` escaped only by sitting higher up.
        // `public.mpeg-4-audio` conforms to `public.audio` and, through
        // `public.mpeg-4`, to `public.movie`. With video first, an audiobook
        // library resolved through Launch Services filed itself as films.
        XCTAssertEqual(KindResolver.kind(forUTI: "public.mpeg-4-audio"), .audio)
        XCTAssertEqual(KindResolver.kind(forExtension: "m4a"), .audio, "and both paths agree")
        for (ext, expected) in [("docx", Kind.document), ("odt", .document),
                                ("xlsx", .spreadsheet), ("pptx", .presentation),
                                ("epub", .ebook), ("zip", .archive)] {
            guard let uti = UTType(filenameExtension: ext)?.identifier else {
                continue    // not declared on this runner; the extension table covers it
            }
            XCTAssertEqual(KindResolver.kind(forUTI: uti), expected,
                           "«\(ext)» resolved through \(uti)")
        }
    }

    func testEveryCatalogUTIResolves() {
        // A misspelled identifier would silently kill a whole kind, so it is a
        // red test rather than a mystery.
        for (kind, identifiers) in KindResolver.conformance {
            // App-declared types are absent on a machine without the app that
            // declares them — including a CI runner — so only the system ones
            // have to resolve.
            for identifier in identifiers where !KindResolver.appDeclared.contains(identifier) {
                XCTAssertNotNil(UTType(identifier),
                                "\(kind.rawValue): «\(identifier)» does not resolve")
            }
            XCTAssertTrue(identifiers.contains { UTType($0) != nil },
                          "\(kind.rawValue) resolves through nothing at all")
        }
    }

    func testExtensionTableStillAnswers() {
        XCTAssertEqual(KindResolver.kind(forExtension: "epub"), .ebook)
        XCTAssertEqual(KindResolver.kind(forExtension: "PNG"), .image)
        XCTAssertEqual(KindResolver.kind(forExtension: "dmg"), .diskImage)
        XCTAssertNil(KindResolver.kind(forExtension: ""))
    }

    func testMagicBytesClassifyExtensionlessFiles() {
        XCTAssertEqual(MagicBytes.kind(sniffing: Data([0x25, 0x50, 0x44, 0x46, 0x2D])), .pdf)
        XCTAssertEqual(MagicBytes.kind(sniffing: Data([0xFF, 0xD8, 0xFF, 0xE0])), .image)
        XCTAssertEqual(MagicBytes.kind(sniffing: Data([0x50, 0x4B, 0x03, 0x04])), .archive)
        // `.code`, not `.text`: `sh` is a `.code` extension, and a script that
        // lost its extension must not sort somewhere else than one that kept it.
        XCTAssertEqual(MagicBytes.kind(sniffing: Data("#!/bin/sh\n".utf8)), .code)
        XCTAssertEqual(MagicBytes.kind(sniffing: Data([0xCA, 0xFE, 0xBA, 0xBE, 0x00])), .other,
                       "a universal binary is a binary")
    }

    func testTheBrandsInAnISOContainerThatAreNotVideo() {
        // Only files Launch Services could not identify reach the sniffer, so
        // this is the last word on them. HEIF says `mif1` and `msf1` at least
        // as often as `heic` (ISO/IEC 23008-12), AVIF says `avif`, and an
        // iTunes audio file says `M4A `. Defaulting all of those to video put
        // a photo in the video folder.
        func header(_ brand: String) -> Data {
            Data([0x00, 0x00, 0x00, 0x18]) + Data("ftyp".utf8) + Data(brand.utf8)
        }
        for brand in ["mif1", "msf1", "heic", "heix", "hevc", "avif"] {
            XCTAssertEqual(MagicBytes.kind(sniffing: header(brand)), .image, "brand «\(brand)»")
        }
        for brand in ["M4A ", "M4B "] {
            XCTAssertEqual(MagicBytes.kind(sniffing: header(brand)), .audio, "brand «\(brand)»")
        }
        for brand in ["isom", "mp42", "M4V "] {
            XCTAssertEqual(MagicBytes.kind(sniffing: header(brand)), .video, "brand «\(brand)»")
        }
    }
}

final class LegacyMigrationTests: XCTestCase {
    private func legacyRule(_ preRules: [PreRule], copy: Bool = false) throws -> Rule {
        // Round-tripped through JSON so the migration hook in init(from:) runs,
        // exactly as it will on a real config.
        var rule = Rule(name: "R", copyInsteadOfMove: copy, preRules: preRules)
        rule.schemaVersion = 1
        rule.steps = []
        var object = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(rule)) as! [String: Any]
        object["schemaVersion"] = 1
        object["steps"] = []
        object["preRules"] = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(preRules))
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(Rule.self, from: data)
    }

    func testEveryPreRuleBecomesOneStepWithTheSameIdentity() throws {
        let preRules = [
            PreRule(name: "Screenshots", match: .glob, pattern: "*creenshot*",
                    action: .route, routePath: "Bilder/{year}"),
            PreRule(name: "Old", match: .olderThanDays, pattern: "30", action: .skip)
        ]
        let rule = try legacyRule(preRules)
        XCTAssertEqual(rule.schemaVersion, Rule.currentSchema)
        XCTAssertEqual(rule.steps.count, 2)
        XCTAssertEqual(rule.steps.map(\.id), preRules.map(\.id),
                       "identity has to survive: the ledger and the journal key on it")
        XCTAssertEqual(rule.fallback, .askModel, "unclaimed files still go to the model")
    }

    func testGlobPatternsKeepTheirLiteralMeaning() throws {
        // The new glob language gave [ ] { } \ meaning; an old pattern that
        // contains them must keep matching what it used to match.
        let rule = try legacyRule([PreRule(match: .glob, pattern: "Rechnung [2024]*.pdf",
                                           action: .skip)])
        guard case .test(let test) = rule.steps[0].when.items[0] else {
            return XCTFail("expected one test")
        }
        XCTAssertEqual(test.value, .text("Rechnung \\[2024\\]*.pdf"))
        let glob = Glob(pattern: "Rechnung \\[2024\\]*.pdf")
        XCTAssertTrue(glob.matches("Rechnung [2024] ACME.pdf"))
        XCTAssertFalse(glob.matches("Rechnung 2024 ACME.pdf"))
    }

    func testAgeConditionsStayOnTheModificationDate() throws {
        let rule = try legacyRule([PreRule(match: .olderThanDays, pattern: "30", action: .skip)])
        guard case .test(let test) = rule.steps[0].when.items[0] else {
            return XCTFail("expected one test")
        }
        // Deliberately not "fixed" to dateAdded: changing what a rule does
        // behind the user's back is worse than the wrong default.
        XCTAssertEqual(test.attribute, .dateModified)
        XCTAssertEqual(test.op, .olderThan)
        XCTAssertEqual(test.value, .text("30d"))
    }

    func testKindConditionsPinTheOldResolver() throws {
        let rule = try legacyRule([PreRule(match: .kind, pattern: "image", action: .skip)])
        guard case .test(let test) = rule.steps[0].when.items[0] else {
            return XCTFail("expected one test")
        }
        XCTAssertEqual(test.kindSource, .extensionTable)
    }

    /// Both engines, asked about the same real files. Launch Services only
    /// knows a file that exists, so a stub would miss what went wrong here:
    /// `public.html` conforms to `public.text`, and a carried-over "text" rule
    /// started filing web pages it had always left alone.
    func testAMigratedKindRuleClaimsWhatTheOldEngineClaimed() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sortomat-kinds-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let extensions = Set(DeterministicEngine.kindExtensions.values.joined())
            .union(KindResolver.extensionTable.values.joined())
            .union(["html", "plist", "m4b", "heics", "PNG", ""])
        // The PNG signature, for the file without an extension: sniffing it is
        // new, and must not reach a rule from before.
        let header = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let files = try extensions.sorted().map { ext -> FileFacts in
            let url = dir.appendingPathComponent(ext.isEmpty ? "plain" : "file-\(ext).\(ext)")
            try header.write(to: url)
            return FileFacts(url: url, watchRoot: dir, source: LiveFactSource(url: url))
        }

        var differences: [String] = []
        for kind in DeterministicEngine.kindExtensions.keys.sorted() {
            let preRule = PreRule(match: .kind, pattern: kind, action: .skip)
            guard case .test(let test) = try legacyRule([preRule]).steps[0].when.items[0] else {
                return XCTFail("expected one test")
            }
            for facts in files {
                let before = DeterministicEngine.matches(preRule, file: facts.url, now: Date())
                let after = ConditionEvaluator.evaluate(
                    test, facts: facts, now: Date(), calendar: .current).verdict == .pass
                if before != after {
                    differences.append("\(kind) \(before ? "lost" : "gained") \(facts.name)")
                }
            }
        }
        XCTAssertEqual(differences, [], "a rule nobody touched changed what it claims")
    }

    /// The editor lists eight kinds, but its field takes any word, and the
    /// newer kinds have worked in it since 1.0.0.
    func testAKindTheOldEngineNeverHadIsLookedUpAsUsual() throws {
        let rule = try legacyRule([PreRule(match: .kind, pattern: "spreadsheet", action: .skip)])
        guard case .test(let test) = rule.steps[0].when.items[0] else {
            return XCTFail("expected one test")
        }
        let facts = FileFacts(url: URL(fileURLWithPath: "/w/budget.xlsx"),
                              watchRoot: URL(fileURLWithPath: "/w"),
                              source: StubFactSource(resolvedKind: .spreadsheet))
        XCTAssertEqual(ConditionEvaluator.evaluate(test, facts: facts, now: Date(),
                                                   calendar: .current).verdict, .pass)
    }

    /// A carried-over rule can be edited. Its old kinds must keep their meaning
    /// when the test is turned around, or when a newer kind joins the list.
    func testAnEditedKindRuleKeepsTheOldMeaningOfItsKinds() {
        func passes(_ op: Operator, _ value: ConditionValue, _ ext: String, found: Kind?) -> Bool {
            let name = ext.isEmpty ? "plain" : "file." + ext
            let facts = FileFacts(url: URL(fileURLWithPath: "/w/" + name), watchRoot: URL(fileURLWithPath: "/w"),
                                  source: StubFactSource(resolvedKind: found))
            let test = ConditionTest(attribute: .kind, op: op, value: value, kindSource: .extensionTable)
            return ConditionEvaluator.evaluate(test, facts: facts, now: Date(), calendar: .current).verdict == .pass
        }

        XCTAssertTrue(passes(.isNot, .text("image"), "html", found: .text))
        XCTAssertTrue(passes(.isNot, .text("image"), "", found: nil))
        XCTAssertFalse(passes(.isNot, .text("image"), "png", found: .image))

        let both = ConditionValue.list(["text", "spreadsheet"])
        XCTAssertTrue(passes(.isIn, both, "txt", found: .text))
        XCTAssertTrue(passes(.isIn, both, "xlsx", found: .spreadsheet))
        XCTAssertFalse(passes(.isIn, both, "html", found: .text), "a web page was never text")
        XCTAssertTrue(passes(.notIn, both, "html", found: .text))

        XCTAssertTrue(passes(.equals, .text("text "), "txt", found: .text))
        XCTAssertFalse(passes(.equals, .text("text "), "html", found: .text))
        XCTAssertFalse(passes(.equals, .text(""), "html", found: .text), "nothing was asked for")
        XCTAssertTrue(passes(.isIn, .list(["", "code"]), "swift", found: .code), "an empty entry changes nothing")
    }

    func testAnUnparsableDayCountStillNeverMatches() throws {
        let rule = try legacyRule([PreRule(match: .olderThanDays, pattern: "soon", action: .skip)])
        XCTAssertEqual(rule.steps[0].when.mode, .any)
        XCTAssertTrue(rule.steps[0].when.items.isEmpty, "an empty any group never matches")
    }

    func testARuleBuiltInCodeGetsStepsToo() {
        // Templates, rule packs and tests all build rules through the
        // memberwise initializer; if only the JSON path migrated, every
        // templated rule would quietly stop matching.
        let rule = Rule(name: "R", preRules: [
            PreRule(name: "Screens", match: .glob, pattern: "*creenshot*",
                    action: .route, routePath: "Bilder")
        ])
        XCTAssertEqual(rule.steps.count, 1)
        XCTAssertEqual(rule.steps[0].then.first?.type, .move)
    }

    func testRouteTemplatesAreRewritten() {
        XCTAssertEqual(LegacyMigration.route("Bilder/{year}/{month}"),
                       "Bilder/{modified|date:'yyyy'}/{modified|date:'MM'}/{stem}")
        // The legacy {name} token was the stem, not the full name.
        XCTAssertEqual(LegacyMigration.route("Archiv/{name}"), "Archiv/{stem}")
        // An empty route means the target folder itself.
        XCTAssertEqual(LegacyMigration.route(""), "{stem}")
        // Literal braces survive into a language where braces are placeholders.
        XCTAssertEqual(LegacyMigration.route("Sorted {stuff}/{name}"),
                       "Sorted {{stuff}}/{stem}")
    }

    func testAnEscapedBraceThatSpellsALegacyTokenIsNotProjected() {
        // `{{name}}` is the literal text «{name}» in this language and a live
        // placeholder in the old one, so restoring the braces would rename the
        // file after whatever the old engine substitutes — the same widening
        // the glob projection refuses.
        XCTAssertNil(LegacyMigration.legacyRoute("Archiv/{{name}}"))
        XCTAssertNil(LegacyMigration.legacyRoute("{{year}}/{stem}"))
        // Braces that spell anything else are still literal in both, which is
        // what `route` writes for a legacy folder called «{stuff}».
        XCTAssertEqual(LegacyMigration.legacyRoute("Sorted {{stuff}}/{stem}"),
                       "Sorted {stuff}/{name}")
        // And a folder called «{stem}» projects too — «stem» is this build's
        // word, not the old one's, so the old engine reads it literally. The
        // rewrite used to reach inside the escaped braces and turn this into
        // `{{name}}`, which the guard above then refused.
        XCTAssertEqual(LegacyMigration.legacyRoute("Archive/{{stem}}"), "Archive/{stem}")
    }

    func testDeletingEveryStepDeletesThePreRulesToo() throws {
        // `preRules` stays in memory as the source the migration read, so
        // re-encoding it after the user has emptied the rule writes rules
        // nobody asked for — an old build keeps filing by them, and a pack
        // exported and re-imported brings them back through the memberwise
        // upgrade, which has no schema guard to stop it.
        var rule = try legacyRule([
            PreRule(name: "Old", match: .glob, pattern: "*.pdf", action: .skip)
        ])
        XCTAssertEqual(rule.steps.count, 1, "the migration ran")
        rule.steps = []
        XCTAssertTrue(try projection(of: rule).isEmpty)
        let reimported = try JSONDecoder().decode(
            Rule.self, from: try JSONEncoder().encode(rule))
        XCTAssertTrue(reimported.steps.isEmpty, "and they stay deleted")
    }

    func testAMigratedRuleProjectsBackToTheSamePreRules() throws {
        let preRules = [
            PreRule(name: "Screens", match: .glob, pattern: "*creenshot*",
                    action: .route, routePath: "Bilder/{year}"),
            PreRule(name: "Old", match: .olderThanDays, pattern: "30", action: .skip),
            PreRule(name: "Rest", match: .glob, pattern: "*", action: .useLLM)
        ]
        let rule = try legacyRule(preRules)
        let encoded = try JSONEncoder().encode(rule)
        let object = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        let projected = try JSONDecoder().decode(
            [PreRule].self,
            from: try JSONSerialization.data(withJSONObject: object["preRules"] as Any)
        )
        XCTAssertEqual(projected.map(\.pattern), preRules.map(\.pattern))
        XCTAssertEqual(projected.map(\.action), preRules.map(\.action))
        XCTAssertEqual(projected.map(\.id), preRules.map(\.id),
                       "an old build must recognize these as the same rules")
        // The round trip makes the implicit file name explicit — the old
        // engine appended it too, so the two routes place identically.
        XCTAssertEqual(projected[0].routePath, "Bilder/{year}/{name}")
    }

    func testAStepAnOldBuildCannotRunProjectsToACatchAllSkip() throws {
        // A rule an old build cannot represent must make it do *nothing*,
        // never something the author did not ask for.
        var rule = Rule(name: "R", targetPath: "/target")
        rule.steps = [RuleStep(
            name: "Big images",
            when: ConditionGroup(mode: .all, items: [
                .test(ConditionTest(attribute: .kind, op: .equals, value: .text("image"))),
                .test(ConditionTest(attribute: .size, op: .gt, value: .text("5MB")))
            ]),
            then: [RuleAction(type: .move, template: "Gross/{name}")]
        )]
        let object = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(rule)) as! [String: Any]
        let projected = try JSONDecoder().decode(
            [PreRule].self,
            from: try JSONSerialization.data(withJSONObject: object["preRules"] as Any)
        )
        XCTAssertEqual(projected.count, 1)
        XCTAssertEqual(projected[0].match, .glob)
        XCTAssertEqual(projected[0].pattern, "*")
        XCTAssertEqual(projected[0].action, .skip)
    }

    func testASwitchedOffStepIsOmittedRatherThanTreatedAsUnrepresentable() throws {
        // Toggling a step off is an ordinary thing to do, and omitting it is
        // exactly what an old build does with a rule that isn't there. Counting
        // it as a loss prefixed the catch-all skip, and one switched-off step
        // stopped the old build sorting at all.
        var rule = Rule(name: "R", targetPath: "/target")
        rule.steps = [
            RuleStep(name: "Live", enabled: true,
                     when: ConditionGroup(mode: .all, items: [
                         .test(ConditionTest(attribute: .name, op: .matchesGlob, value: .text("*.pdf")))
                     ]),
                     then: [RuleAction(type: .move, template: "Docs/{name}")]),
            RuleStep(name: "Off", enabled: false,
                     when: ConditionGroup(mode: .all, items: [
                         .test(ConditionTest(attribute: .name, op: .matchesGlob, value: .text("*.png")))
                     ]),
                     then: [RuleAction(type: .move, template: "Bilder/{name}")])
        ]
        let object = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(rule)) as! [String: Any]
        let projected = try JSONDecoder().decode(
            [PreRule].self,
            from: try JSONSerialization.data(withJSONObject: object["preRules"] as Any)
        )
        XCTAssertEqual(projected.count, 1, "the disabled step is dropped, and nothing is guarded")
        XCTAssertEqual(projected[0].pattern, "*.pdf")
        XCTAssertEqual(projected[0].action, .route)
    }

    /// What an old build would find in `preRules` after this rule is saved.
    private func projection(of rule: Rule) throws -> [PreRule] {
        let object = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(rule)) as! [String: Any]
        return try JSONDecoder().decode(
            [PreRule].self,
            from: try JSONSerialization.data(withJSONObject: object["preRules"] as Any))
    }

    private func globStep(_ pattern: String, kindSource: ConditionTest.KindSource = .utType,
                          attribute: Attribute = .name,
                          op: Operator = .matchesGlob) -> RuleStep {
        RuleStep(name: pattern, when: ConditionGroup(mode: .all, items: [
            .test(ConditionTest(attribute: attribute, op: op, value: .text(pattern),
                                kindSource: kindSource))
        ]), then: [RuleAction(type: .move, template: "Docs/{name}")])
    }

    func testAStepThatCanNeverMatchIsNotALoss() throws {
        // `.any` with no items is what an unreadable condition decodes to, and
        // it claims nothing here either — so counting it as unrepresentable
        // prefixed the catch-all skip and froze the old build's whole config
        // over a step that does nothing. The same reasoning as a disabled step.
        var rule = Rule(name: "R", targetPath: "/target")
        rule.steps = [
            globStep("*.pdf"),
            RuleStep(name: "Dead", when: ConditionGroup(mode: .any, items: []),
                     then: [RuleAction(type: .move, template: "Nirgends/{name}")])
        ]
        let projected = try projection(of: rule)
        XCTAssertEqual(projected.count, 1, "the inert step is dropped, and nothing is guarded")
        XCTAssertEqual(projected[0].pattern, "*.pdf")

        // `.all` with no items is the opposite case — vacuously *true* — and
        // is a genuine loss, because the old build has no way to say it.
        rule.steps[1].when = ConditionGroup(mode: .all, items: [])
        XCTAssertEqual(try projection(of: rule).map(\.action), [.skip],
                       "a match-everything step the old build cannot express is the guard")
    }

    func testAFallbackThatIsNotTheModelIsWrittenDown() throws {
        // The old build has one fallback: hand what nothing claimed to the
        // model. Saying nothing meant a config that reads «skip what no step
        // claims» quietly started paying for LLM calls on the old build.
        var rule = Rule(name: "R", targetPath: "/target", fallback: .skip)
        rule.steps = [globStep("*.pdf")]
        let projected = try projection(of: rule)
        XCTAssertEqual(projected.count, 2)
        XCTAssertEqual(projected[0].pattern, "*.pdf", "the step still comes first")
        XCTAssertEqual(projected[1].match, .glob)
        XCTAssertEqual(projected[1].pattern, "*")
        XCTAssertEqual(projected[1].action, .skip)

        rule.fallback = .askModel
        XCTAssertEqual(try projection(of: rule).count, 1, "the legacy default needs no help")
    }

    func testAGlobTheOldEngineWouldReadDifferentlyIsNotProjected() throws {
        var rule = Rule(name: "R", targetPath: "/target")

        // A literal asterisk here is a wildcard there: unescaping hands the old
        // build `report*final`, which moves files this rule never claimed.
        rule.steps = [globStep("report\\*final")]
        XCTAssertEqual(try projection(of: rule).map(\.action), [.skip],
                       "widening the pattern is the one thing a downgrade may not do")

        // The quieter direction: syntax the old engine reads literally, so the
        // projected rule would match nothing at all.
        rule.steps = [globStep("photo[0-9].jpg")]
        XCTAssertEqual(try projection(of: rule).map(\.action), [.skip])

        // And what `upgrade` itself writes still round-trips, which is the
        // whole point of escaping those five characters in the first place.
        rule.steps = [globStep(LegacyMigration.escapeLegacyGlob("Rechnung [2024].pdf"))]
        XCTAssertEqual(try projection(of: rule).map(\.pattern), ["Rechnung [2024].pdf"])
    }

    func testAKindStepOnTheSystemResolverIsNotProjected() throws {
        // `upgrade` pins a migrated kind rule to the extension table because
        // the two resolvers match different files. A rule written here uses the
        // UTType resolver, so projecting it as a legacy kind rule hands the old
        // build the same words and a different set of files.
        var rule = Rule(name: "R", targetPath: "/target")
        rule.steps = [globStep("image", kindSource: .utType, attribute: .kind, op: .equals)]
        XCTAssertEqual(try projection(of: rule).map(\.action), [.skip])

        rule.steps = [globStep("image", kindSource: .extensionTable, attribute: .kind, op: .equals)]
        let projected = try projection(of: rule)
        XCTAssertEqual(projected.map(\.match), [.kind])
        XCTAssertEqual(projected.map(\.pattern), ["image"])
    }
}

final class RuleCatalogTests: XCTestCase {
    func testEverythingTheEditorOffersIsLabelledInBothLanguages() {
        // Comparing the label to the raw value would not work: in English
        // "contains" *is* the raw value. Coverage is the actual question.
        for spec in RuleCatalog.attributes {
            XCTAssertTrue(RuleCatalog.isLabelled(spec.attribute),
                          "label missing for attribute \(spec.attribute.rawValue)")
        }
        for op in Set(RuleCatalog.attributes.flatMap(\.operators)) {
            XCTAssertTrue(RuleCatalog.isLabelled(op),
                          "label missing for operator \(op.rawValue)")
        }
        for action in RuleCatalog.actionTypes {
            XCTAssertTrue(RuleCatalog.isLabelled(action),
                          "label missing for action \(action.rawValue)")
        }
    }

    func testAnUnknownTermShowsItsOwnNameRatherThanNothing() {
        // A value from a newer build has no label; the user has to be able to
        // see what it is, and re-saving has to keep it.
        XCTAssertEqual(RuleCatalog.label(for: Attribute("fromTheFuture")), "fromTheFuture")
    }

    func testTheSummarySentenceReadsLikeASentence() {
        L10n.forcedLanguage = "en"
        defer { L10n.forcedLanguage = nil }
        let step = RuleStep(
            name: "Invoices",
            when: ConditionGroup(mode: .all, items: [
                .test(ConditionTest(attribute: .ext, op: .equals, value: .text("pdf"))),
                .test(ConditionTest(attribute: .name, op: .contains, value: .text("Rechnung")))
            ]),
            then: [RuleAction(type: .move, template: "Finanzen/{name}")]
        )
        let sentence = StepSentence.text(for: step)
        XCTAssertTrue(sentence.contains("Extension is «pdf»"), sentence)
        XCTAssertTrue(sentence.contains(" and "), sentence)
        XCTAssertTrue(sentence.contains("Move to Finanzen/{name}"), sentence)
    }
}
