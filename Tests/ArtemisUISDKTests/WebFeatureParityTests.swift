import XCTest
import SwiftUI

@testable import ArtemisSocketSDK
@testable import ArtemisUISDK

final class WebFeatureParityTests: XCTestCase {
    @MainActor func testFeedbackWaitsForAckAndRejectsConcurrentOrRepeatedSubmission() async {
        let state = MessageFeedbackState()
        var ack: CheckedContinuation<Void, Error>?
        var calls = 0
        let task = Task {
            await state.submit(rating: 0, comment: "  Missing detail  ") { rating, comment in
                calls += 1
                XCTAssertEqual(rating, 0)
                XCTAssertEqual(comment, "Missing detail")
                try await withCheckedThrowingContinuation { ack = $0 }
            }
        }
        while ack == nil { await Task.yield() }
        XCTAssertEqual(state.status, .pending)
        await state.submit(rating: 1, comment: nil) { _, _ in calls += 1 }
        XCTAssertEqual(calls, 1)
        ack?.resume()
        await task.value
        XCTAssertEqual(state.status, .submitted)
        await state.submit(rating: 1, comment: nil) { _, _ in calls += 1 }
        XCTAssertEqual(calls, 1)
    }
    @MainActor func testFeedbackRetryPreservesTheSubmittedPayloadAndPresentationIsSessionScoped()
        async
    {
        enum Failure: Error { case rejected }
        let presentation = ChatPresentationState()
        let state = presentation.feedback(for: "m1")
        state.comment = "draft that was skipped"
        await state.submit(rating: 0, comment: nil) { _, _ in throw Failure.rejected }
        XCTAssertEqual(state.status, .failed)
        XCTAssertEqual(state.comment, "draft that was skipped")
        XCTAssertTrue(presentation.feedback(for: "m1") === state)
        XCTAssertFalse(presentation.feedback(for: "m2") === state)
        await state.retry { rating, comment in
            XCTAssertEqual(rating, 0)
            XCTAssertNil(comment)
        }
        XCTAssertEqual(state.status, .submitted)
        presentation.clear()
        XCTAssertFalse(presentation.feedback(for: "m1") === state)
    }
    func testTimestampRuntimeSettingsAndLocaleTimezoneFormatting() throws {
        let settings = MessageTimestampSettings(runtime: [
            "messageTimestampEnabled": false, "messageTimestampVisibility": "interaction",
            "messageTimestampPosition": "above", "messageTimestampTimeFormat": "24h",
            "messageTimestampDateFormat": "dd-mm-yy",
        ])
        XCTAssertFalse(settings.enabled)
        XCTAssertEqual(settings.visibility, .interaction)
        XCTAssertEqual(settings.position, .above)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-02T13:05:00Z"))
        XCTAssertEqual(
            settings.format(
                date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(secondsFromGMT: 0)!),
            "02/01/26 • 13:05")
        XCTAssertTrue(
            settings.format(
                date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(secondsFromGMT: 7200)!
            ).hasSuffix("15:05"))
        let twelve = MessageTimestampSettings(timeFormat: .twelveHour, dateFormat: .monthDayYear)
        XCTAssertTrue(
            twelve.format(
                date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(secondsFromGMT: 0)!
            ).contains("1:05 pm"))
        XCTAssertEqual(
            MessageTimestampSettings(runtime: ["messageTimestampPosition": "invalid"]), .init())
    }
    func testTimestampSettingsAreAppliedFromWidgetConfigTheme() throws {
        let result = theme([
            "messageTimestampEnabled": false,
            "messageTimestampPosition": "above",
            "messageTimestampTimeFormat": "24h",
        ])

        XCTAssertFalse(result.timestamps.enabled)
        XCTAssertEqual(result.timestamps.position, .above)
        XCTAssertEqual(result.timestamps.timeFormat, .twentyFourHour)

        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-02T13:05:00Z"))
        XCTAssertEqual(
            result.timestamps.format(
                date, locale: Locale(identifier: "en_US"),
                timeZone: TimeZone(secondsFromGMT: 0)!),
            "2 Jan 2026 • 13:05")

        let webStyleDate = try XCTUnwrap(
            ISO8601DateFormatter().date(from: "2026-11-23T07:48:00Z"))
        XCTAssertEqual(
            MessageTimestampSettings().format(
                webStyleDate, locale: Locale(identifier: "en"),
                timeZone: TimeZone(secondsFromGMT: 19_800)!),
            "23 Nov 2026 • 1:18 pm")

        XCTAssertTrue(theme([:]).timestamps.enabled)
        XCTAssertEqual(theme([:]).timestamps.position, .below)
        XCTAssertEqual(theme([:]).timestamps.timeFormat, .locale)
        XCTAssertTrue(theme(["messageTimestampEnabled": 0]).timestamps.enabled)
        let invalidValues = theme([
            "messageTimestampPosition": "left",
            "messageTimestampTimeFormat": "military",
        ])
        XCTAssertEqual(invalidValues.timestamps.position, .below)
        XCTAssertEqual(invalidValues.timestamps.timeFormat, .locale)
    }
    func testParentSDKConfigurationOverridesRuntimeTimestampFormats() throws {
        let sdkTheme = ThemeConfig(
            messageTimestampTimeFormat: "24h", messageTimestampDateFormat: "dd-mm-yy")
        let result = theme(
            [
                "messageTimestampTimeFormat": "12h",
                "messageTimestampDateFormat": "mmm-dd-yyyy",
            ], sdkTheme: sdkTheme)

        XCTAssertEqual(result.timestamps.timeFormat, .twentyFourHour)
        XCTAssertEqual(result.timestamps.dateFormat, .dayMonthYear)
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-01-02T13:05:00Z"))
        XCTAssertEqual(
            result.timestamps.format(
                date, locale: Locale(identifier: "en"),
                timeZone: TimeZone(secondsFromGMT: 0)!),
            "02/01/26 • 13:05")

        let yamlConfiguration = try ArtemisSocketSDK.SDKConfigurationLoader.load(
            yaml: """
                artemis_sdk:
                  connection:
                    project_id: p
                    endpoint: https://fixture.invalid
                    api_key: fixture
                  theme:
                    message_timestamp_time_format: 24h
                    message_timestamp_date_format: dd-mm-yy
                """)
        XCTAssertEqual(yamlConfiguration.theme.messageTimestampTimeFormat, "24h")
        XCTAssertEqual(yamlConfiguration.theme.messageTimestampDateFormat, "dd-mm-yy")
    }
    func testParentSDKCustomTimestampPattern() throws {
        let pattern = "EE, MMM dd yyyy 'at' hh:mm:ss a"
        let result = theme(
            ["messageTimestampFormat": "yyyy"],
            sdkTheme: ThemeConfig(messageTimestampFormat: pattern))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-23T07:48:00Z"))

        XCTAssertEqual(
            result.timestamps.format(
                date, locale: Locale(identifier: "en"),
                timeZone: TimeZone(secondsFromGMT: 19_800)!),
            "Mon, Nov 23 2026 at 01:18:00 pm")

        let yamlConfiguration = try ArtemisSocketSDK.SDKConfigurationLoader.load(
            yaml: """
                artemis_sdk:
                  connection:
                    project_id: p
                    endpoint: https://fixture.invalid
                    api_key: fixture
                  theme:
                    message_timestamp_format: "EE, MMM dd yyyy 'at' hh:mm:ss a"
                """)
        XCTAssertEqual(yamlConfiguration.theme.messageTimestampFormat, pattern)
    }
    func testTypedFormValidationRejectsMalformedValuesAndPreservesOptionalFields() {
        for value in ["", "not-an-email", "a@", "a@-bad.com", "a b@example.com"] {
            XCTAssertNotNil(FormFieldValidation.error(value: value, required: true, inputType: "email"))
        }
        XCTAssertNil(FormFieldValidation.error(value: "", required: false, inputType: "email"))
        XCTAssertNil(
            FormFieldValidation.error(value: "a+b@example.com", required: true, inputType: "email"))
        for value in ["NaN", "inf", "1.2.3", "1e999"] {
            XCTAssertNotNil(FormFieldValidation.error(value: value, required: true, inputType: "number"))
        }
        XCTAssertNil(FormFieldValidation.error(value: "-1.25e2", required: true, inputType: "number"))
        XCTAssertNotNil(
            FormFieldValidation.error(value: "2026-02-30", required: true, inputType: "date"))
        XCTAssertNil(FormFieldValidation.error(value: "2028-02-29", required: true, inputType: "date"))
        XCTAssertNotNil(FormFieldValidation.error(value: "24:00", required: true, inputType: "time"))
        XCTAssertNil(FormFieldValidation.error(value: "23:59", required: true, inputType: "time"))
        XCTAssertNotNil(
            FormFieldValidation.error(
                value: "unknown", required: true, inputType: nil, allowedOptions: ["known"]))
    }
    func testMarkdownRetainsNestedListsCodeAndQuotedBlocks() {
        let blocks = ChatMarkdownParser.parse(
            """
            # Heading

            3. Parent
               - Child
                 - Grandchild
            4. Next

            > Quote
            >
            > **Still quoted**

            ```swift
            # Not a heading
            | not | a table |
            ```
            """)
        XCTAssertEqual(blocks.first, .heading(1, "Heading"))
        guard case .list(true, 3, let items) = blocks[1] else {
            return XCTFail("Expected ordered list")
        }
        XCTAssertEqual(items.count, 2)
        guard case .list(false, _, let children) = items[0][1] else {
            return XCTFail("Expected nested unordered list")
        }
        XCTAssertEqual(children[0][0], .paragraph("Child"))
        XCTAssertEqual(blocks[2], .quote([.paragraph("Quote"), .paragraph("**Still quoted**")]))
        XCTAssertEqual(blocks.last, .code("# Not a heading\n| not | a table |", "swift"))
    }
    func testMarkdownTablesHandleEscapedPipesAndIncompleteStreamingFences() {
        XCTAssertEqual(ChatMarkdownParser.cells(#"| a\|b | `x|y` |"#), ["a|b", "`x|y`"])
        XCTAssertEqual(
            ChatMarkdownParser.parse("| A | B |\n| --- | :---: |\n| 1 | 2 |"),
            [.table(["A", "B"], [["1", "2"]])])
        XCTAssertEqual(
            ChatMarkdownParser.parse("~~~text\n<unsafe>\n# literal"),
            [.code("<unsafe>\n# literal", "text")])
    }
    @MainActor func testUnsafeMarkdownLinksCannotBecomeNavigable() {
        for source in [
            "[click](javascript:alert)", "[click](file:///private/file)", "[click](data:text/html,bad)",
        ] {
            XCTAssertTrue(ChatMarkdownCache.text(source).runs.allSatisfy { $0.link == nil })
        }
        XCTAssertTrue(
            ChatMarkdownCache.text("[safe](https://example.com)").runs.contains {
                $0.link?.host == "example.com"
            })
    }
    @MainActor func testDetectedLinksAndPhoneNumbersKeepTheMessageTextColor() {
        let messageTextColor = Color(red: 0.12, green: 0.34, blue: 0.56)
        let rendered = ChatMarkdownCache.text(
            "Call +1 (415) 555-0132 or 212-555-0140, then visit [the site](https://example.com).",
            linkColor: messageTextColor)
        let linkedRuns = rendered.runs.filter { $0.link != nil }

        XCTAssertEqual(
            Set(linkedRuns.compactMap { $0.link?.absoluteString }),
            ["tel:+14155550132", "tel:2125550140", "https://example.com"])
        XCTAssertTrue(linkedRuns.allSatisfy { $0.foregroundColor == messageTextColor })
        XCTAssertTrue(linkedRuns.allSatisfy { $0.underlineStyle != nil })
    }
    @MainActor func testParentConfigurationCanDisableAutomaticPhoneLinks() {
        XCTAssertFalse(theme([:]).disabledNumbersHyperlink)

        let parentTheme = ThemeConfig(disabledNumbersHyperlink: true)
        XCTAssertTrue(theme([:], sdkTheme: parentTheme).disabledNumbersHyperlink)
        XCTAssertTrue(
            SDKConfigurationParser.parse(from: ["theme": ["disabled_numbers_hyperlink": true]])
                .theme.disabledNumbersHyperlink)

        let rendered = ChatMarkdownCache.text(
            "Call 415-555-0132 or visit [the site](https://example.com).",
            disabledNumbersHyperlink: true)
        XCTAssertEqual(
            Set(rendered.runs.compactMap { $0.link?.absoluteString }), ["https://example.com"])
    }
    func testAnsweredByAIAttributionHasLocalizedDefaultAndParentOverrides() {
        XCTAssertFalse(FeaturesConfig().showAnsweredByAI)
        let parsed = SDKConfigurationParser.parse(
            from: [
                "features": ["show_answered_by_ai": true],
                "localization": ["overrides": ["Answered by AI": "Generated by our assistant"]],
            ])
        XCTAssertTrue(parsed.features.showAnsweredByAI)
        XCTAssertEqual(parsed.localization.overrides["Answered by AI"], "Generated by our assistant")

        XCTAssertEqual(ChatStrings(localeIdentifier: "en")("Answered by AI"), "Answered by AI")
        XCTAssertEqual(ChatStrings(localeIdentifier: "bg")("Answered by AI"), "Отговорено от AI")
        XCTAssertEqual(
            ChatStrings(overrides: parsed.localization.overrides)("Answered by AI"),
            "Generated by our assistant")
    }
    func testStringOverridesFallbackAndPlaceholdersDoNotRewriteUserData() {
        let strings = ChatStrings(
            localeIdentifier: "fr",
            overrides: ["Send message": "Envoyer", "Open {filename}": "Ouvrir {filename}"])
        XCTAssertEqual(strings("Send message"), "Envoyer")
        XCTAssertEqual(strings("validation.required"), "This field is required.")
        XCTAssertEqual(
            strings.format("Open {filename}", ["filename": "{count}.pdf", "count": "changed"]),
            "Ouvrir {count}.pdf")
    }
    func testSafeHTMLKeepsFormattingAndRejectsActiveContent() {
        let input =
            #"<h2>Title</h2><script>alert(1)</script><iframe src="https://evil.test"></iframe><p onclick="bad()">Safe <strong>bold</strong></p><img src="javascript:bad" onerror="bad()"><a href="jav&#x61;script:bad">blocked</a><a href="https://example.com/?a=1&amp;b=2">safe</a>"#
        let output = ChatHTMLSanitizer.sanitize(input)
        XCTAssertTrue(output.contains("<h2>Title</h2>"))
        XCTAssertTrue(output.contains("<strong>bold</strong>"))
        for fragment in ["<script", "<iframe", "onclick", "onerror", "javascript:", "alert(1)"] {
            XCTAssertFalse(output.contains(fragment), fragment)
        }
        XCTAssertTrue(output.contains(#"href="https://example.com/?a=1&amp;b=2""#))
        XCTAssertEqual(
            ChatHTMLSanitizer.sanitize(#"<p style="background:url(javascript:bad)">hello</p>"#),
            "<p>hello</p>")
        XCTAssertEqual(
            ChatHTMLSanitizer.sanitize(#"<svg><a href="https://evil.test">hidden</a></svg><p>end</p>"#),
            "<p>end</p>")
    }
    func testHTMLDocumentCannotBeBrokenByThemeValues() {
        let theme = theme([
            "fontFamily": "</style><script>bad</script>", "textColor": "</style><script>bad</script>",
        ])
        let document = ChatHTMLSanitizer.document("<p>Text</p>", theme: theme)
        XCTAssertFalse(document.contains("<script>"))
        XCTAssertTrue(document.contains("script-src 'none'"))
        XCTAssertTrue(document.contains("form-action 'none'"))
    }
    func testThemeAppliesNumericAndNamedRadiiDensityAndSafeBackgrounds() {
        let result = theme([
            "baseFontSize": 21, "density": "spacious", "messageBubbleRadius": "xl",
            "fontFamily": "Avenir", "backgroundImage": "https://example.com/background.png",
        ])
        XCTAssertEqual(result.baseFontSize, 21)
        XCTAssertEqual(result.messageBubbleRadius, 24)
        XCTAssertEqual(result.spacingScale, 1.2)
        XCTAssertEqual(result.fontFamily, "Avenir")
        XCTAssertEqual(result.backgroundImageURL?.host, "example.com")
        XCTAssertEqual(theme(["messageBubbleRadius": 9]).messageBubbleRadius, 9)
        XCTAssertEqual(theme(["baseFontSize": "20"]).baseFontSize, 20)
        XCTAssertNil(theme(["backgroundImage": "file:///private/file"]).backgroundImageURL)
        XCTAssertEqual(theme(["baseFontSize": Double.infinity]).baseFontSize, 16)
    }
    @MainActor func testMediaRejectsNonWebURLsAndDisposesFailedState() {
        for value in [
            "javascript:bad()", "file:///private/file", "data:audio/wav,AA",
            "https://user:password@example.com/a",
        ] {
            XCTAssertNil(ChatMediaPlayer.safeURL(value))
        }
        XCTAssertNotNil(ChatMediaPlayer.safeURL("https://example.com/audio.mp3"))
        let player = ChatMediaPlayer()
        player.load("file:///private/file")
        XCTAssertTrue(player.failed)
        XCTAssertNil(player.player)
        player.dispose()
        XCTAssertFalse(player.playing)
        XCTAssertNil(player.player)
    }
    @MainActor func testPlaybackRateAppliesOnPlayAndWithoutStartingPausedAudio() {
        let model = ChatMediaPlayer()
        model.load("https://example.com/audio.mp3")
        model.setPlaybackRate(1.5)
        XCTAssertFalse(model.playing)
        XCTAssertEqual(model.player?.rate, 0)
        model.toggle()
        XCTAssertEqual(model.player?.rate, 1.5)
        model.setPlaybackRate(2)
        XCTAssertEqual(model.player?.rate, 2)
        model.setPlaybackRate(0)
        XCTAssertEqual(model.playbackRate, 2)
        model.pause()
        XCTAssertEqual(model.player?.rate, 0)
        model.toggle()
        XCTAssertEqual(model.player?.rate, 2)
        model.dispose()
    }
    func testDownloadedMediaFilenameIsSafeAndHasExtension() {
        XCTAssertEqual(ChatMediaDownload.filename(suggested: "call.wav", mimeType: "audio/wav", kind: .audio), "call.wav")
        XCTAssertEqual(ChatMediaDownload.filename(suggested: "../../call.mp3", mimeType: nil, kind: .audio), "call.mp3")
        XCTAssertEqual(ChatMediaDownload.filename(suggested: "stream", mimeType: "audio/mpeg", kind: .audio), "stream.mp3")
        XCTAssertEqual(ChatMediaDownload.filename(suggested: "..", mimeType: nil, kind: .audio), "audio.mp3")
        XCTAssertEqual(ChatMediaDownload.filename(suggested: nil, mimeType: nil, kind: .audio), "audio.mp3")
        XCTAssertEqual(
            ChatMediaDownload.filename(suggested: "clip", mimeType: "video/quicktime", kind: .video), "clip.mov")
        XCTAssertEqual(ChatMediaDownload.filename(suggested: nil, mimeType: nil, kind: .video), "video.mp4")
    }
    @MainActor func testThoughtSummariesRespectVisibilityAndNamePolicies() {
        let session = ThoughtSession()
        let config = SDKConfiguration(
            environment: "dev",
            connection: ConnectionConfig(
                projectId: "p", endpoint: "https://fixture.invalid", apiKey: "fixture"),
            chat: ChatConfig(enableThoughts: true), features: FeaturesConfig(enableActivityUpdates: true))
        let client = ChatClient(sessionManager: session, config: config)
        client.handleServerMessage(TransportServerMessage(type: "thought", raw: ["thought": "hidden"]))
        XCTAssertTrue(client.getMessages().isEmpty)
        session.policy = ["enabled": true, "thoughtSummaries": true]
        client.handleServerMessage(
            TransportServerMessage(type: "thought", raw: ["reasoning": "private fallback"]))
        XCTAssertTrue(client.getMessages().isEmpty)
        client.handleServerMessage(
            TransportServerMessage(
                type: "thought", raw: ["thought": "Permitted summary", "toolName": "hidden tool"]))
        XCTAssertEqual(client.getMessages().last?.content, "Permitted summary")
        XCTAssertNil(client.getMessages().last?.metadata?["toolName"])
        session.policy["exposeToolNames"] = true
        client.handleServerMessage(
            TransportServerMessage(
                type: "thought", raw: ["thought": "Another summary", "toolName": "Visible tool"]))
        XCTAssertEqual(
            client.getMessages().last?.metadata?["toolName"]?.value as? String, "Visible tool")
    }
    private func theme(_ raw: [String: Any], sdkTheme: ThemeConfig = .default) -> ChatTheme {
        ChatTheme(
            configuration: SDKConfiguration(
                environment: "dev",
                connection: ConnectionConfig(
                    projectId: "p", endpoint: "https://example.com", apiKey: "fixture"),
                theme: sdkTheme),
            widgetConfig: WidgetConfig(raw: ["theme": raw]))
    }
}

@MainActor private final class ThoughtSession: ChatSession {
    var policy: [String: Any] = [:]
    func isConnected() -> Bool { true }
    func getSessionId() -> String? { "fixture" }
    func getProjectId() -> String { "p" }
    func getEndpoint() -> String { "https://fixture.invalid" }
    func getAuthToken() async throws -> String { "fixture" }
    func send(_ message: TransportClientMessage) throws {}
    func sendAsync(_ message: TransportClientMessage) async throws {}
    func getScope() -> SDKSessionScope? {
        var scope = SDKSessionScope(
            tenantId: "t", projectId: "p", channelId: "c", deploymentId: nil, permissions: ["chat:write"],
            showActivityUpdates: true)
        scope.activityVisibilityPolicy = policy.mapValues(AnySendable.init)
        return scope
    }
}
