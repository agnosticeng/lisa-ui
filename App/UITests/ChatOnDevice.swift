import XCTest

/// The app on an iPhone or iPad, as someone uses it: a question, then questions with the web. It needs the model on the
/// device and a real GPU, so it runs on a device, not the Simulator:
///   xcodebuild test -project App/Lisa.xcodeproj -scheme Lisa -destination "platform=iOS,name=My iPhone" DEVELOPMENT_TEAM=<team>
/// Each reply's screen is attached to the result; the chats stay in the app.
final class ChatOnDevice: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.launch()
        // The Models sheet opens at the first launch, until a model is there.
        if app.buttons["Done"].waitForExistence(timeout: 3) { app.buttons["Done"].tap() }
    }

    func testChat() { ask("In one sentence: why is the sky blue?", "chat") }

    func testWeather() { ask("What is the weather in Paris right now?", "weather", web: true) }

    func testWikipedia() { ask("Who is the current president of France? Check Wikipedia.", "wikipedia", web: true) }

    /// With the web on, a question that needs it is looked up without being told where; one that does not is answered.
    func testWebWithoutAsking() {
        let lookups = ["Who is the current president of France?", "What is the population of Lyon?", "What happened in the world this week?",
                       "How much is 100 US dollars in euros today?", "Who directed the film Dune: Part Two?", "Is it raining in London?"]
        let direct = ["Write a haiku about the sea.", "What is 17 times 23?"]
        var wrong: [String] = []
        for (i, question) in (lookups + direct).enumerated() {
            let start = Date.now
            ask(question, "web \(i + 1)", web: true)
            print(String(format: "Reply in %.0f s: %@", Date.now.timeIntervalSince(start), question))
            let cited = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Sources'")).firstMatch.exists
                || app.links.firstMatch.exists
            if cited != lookups.contains(question) { wrong.append("\(cited ? "looked up" : "did not look up"): \(question)") }
        }
        XCTAssert(wrong.isEmpty, wrong.joined(separator: "; "))
    }

    /// Sends the question in a new chat and waits for the whole reply.
    private func ask(_ question: String, _ name: String, web: Bool = false) {
        let newChat = app.buttons["New chat"].firstMatch
        if newChat.waitForExistence(timeout: 5), newChat.isEnabled { newChat.tap() }
        // An empty chat keeps its switch: set it, rather than toggle it.
        let globe = app.buttons["Use the web"].firstMatch
        if globe.waitForExistence(timeout: 5), globe.isSelected != web { globe.tap() }
        let field = app.descendants(matching: .any)["message"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        // Keys typed before the keyboard is up are lost.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        field.typeText(question)
        XCTAssertEqual(field.value as? String, question)
        // Sending waits for the model's load.
        let send = app.buttons["Send"].firstMatch
        XCTAssertTrue(send.wait(for: \.isEnabled, toEqual: true, timeout: 120), "the model never loaded")
        send.tap()
        XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Stop"].firstMatch.waitForNonExistence(timeout: 300), "no reply after 5 minutes")
        XCTAssertFalse(app.alerts.firstMatch.exists, app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " "))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
