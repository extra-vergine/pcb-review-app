import XCTest
@testable import KiCadKit

final class AIReviewTests: XCTestCase {
    func testBriefDescribesTheBoard() throws {
        let input = BoardParserTests.input
        let report = DesignChecker(input: input, profile: try FabProfiles.load(id: "jlcpcb")).run()
        let brief = AIReviewBrief.make(input: input, report: report, fileName: "THRH_Node.kicad_pcb")
        XCTAssertTrue(brief.hasPrefix("# Board: THRH_Node.kicad_pcb"))
        for section in ["# Design rules", "# Footprints (\(input.board.footprints.count))", "# Nets", "# Vias", "# Zones",
                        "# Deterministic check results"] {
            XCTAssertTrue(brief.contains(section), "missing \(section)")
        }
        // Every footprint has its own line, with the nets of its pads.
        for fp in input.board.footprints {
            XCTAssertTrue(brief.contains("\n\(fp.reference) | "), "missing \(fp.reference)")
        }
        XCTAssertTrue(brief.contains("=GND"))
        XCTAssertTrue(brief.contains("Net class Default"))
        XCTAssertLessThan(brief.utf8.count, AIReviewBrief.padListLimit)
    }

    func testNumbers() {
        XCTAssertEqual(AIReviewBrief.n(1.5), "1.5")
        XCTAssertEqual(AIReviewBrief.n(2), "2")
        XCTAssertEqual(AIReviewBrief.n(0.12345), "0.123")
        XCTAssertEqual(AIReviewBrief.n(-0.0001), "0")
        XCTAssertTrue(AIReviewBrief.refOrder("R2", "R10"))
    }

    func testRequestBody() throws {
        let data = try AIReviewRequest.body(brief: "BOARD", model: .opus)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(obj["stream"] as? Bool, true)
        XCTAssertEqual(obj["fallbacks"] as? String, "default")
        let config = try XCTUnwrap(obj["output_config"] as? [String: Any])
        XCTAssertEqual((config["format"] as? [String: Any])?["type"] as? String, "json_schema")
        let messages = try XCTUnwrap(obj["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["text"] as? String, "BOARD")
        XCTAssertNotNil(content.first?["cache_control"])
    }

    static let answer = """
    {"summary":"Looks fine.","findings":[
    {"severity":"low","confidence":"medium","category":"Silkscreen","title":"No revision text","detail":"d1","suggestion":"s1","components":[],"nets":[]},
    {"severity":"high","confidence":"high","category":"Power","title":"Narrow supply track","detail":"d2","suggestion":"s2","components":["U3"],"nets":["+3V3"]}
    ]}
    """

    func testDecodeSortsBySeverity() throws {
        let r = try AIReviewResult.decode(Self.answer)
        XCTAssertEqual(r.summary, "Looks fine.")
        XCTAssertEqual(r.findings.map(\.title), ["Narrow supply track", "No revision text"])
        XCTAssertEqual(r.findings.map(\.id), [0, 1])
        XCTAssertEqual(r.findings[0].components, ["U3"])
        XCTAssertTrue(r.plainText(boardName: "b", model: "m").contains("[High severity, high confidence] Power: Narrow supply track"))
    }

    private func event(_ json: String) -> String { "data: " + json }

    func testStreamReader() throws {
        var s = AIStreamReader()
        let half = Self.answer.count / 2
        let first = String(Self.answer.prefix(half)), second = String(Self.answer.dropFirst(half))
        func quoted(_ t: String) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: [t]), encoding: .utf8)!.dropFirst().dropLast().description
        }
        let lines = [
            "event: message_start",
            event(#"{"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1200,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}}}"#),
            event(#"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#),
            event(#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Checking decoupling."}}"#),
            event(#"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#),
            event(#"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":\#(quoted(first))}}"#),
            event(#"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":\#(quoted(second))}}"#),
            event(#"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":800}}"#),
            event(#"{"type":"message_stop"}"#),
        ]
        for l in lines { s.feed(line: l) }
        XCTAssertEqual(s.model, "claude-opus-5-5")
        XCTAssertEqual(s.thinkingText, "Checking decoupling.")
        XCTAssertEqual(s.usage.inputTokens, 1200)
        XCTAssertEqual(s.usage.outputTokens, 800)
        XCTAssertTrue(s.isFinished)
        XCTAssertEqual(try s.result().findings.count, 2)
        XCTAssertEqual(AIModel.opus.cost(s.usage), (1200 * 4 + 800 * 20) / 1_000_000, accuracy: 1e-9)
    }

    func testStreamReaderDropsTextBeforeAFallback() throws {
        var s = AIStreamReader()
        s.feed(line: event(#"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":"{\"summ"}}"#))
        s.feed(line: event(#"{"type":"content_block_start","index":1,"content_block":{"type":"fallback"}}"#))
        s.feed(line: event(#"{"type":"content_block_start","index":2,"content_block":{"type":"text","text":"{\"summary\":\"ok\",\"findings\":[]}"}}"#))
        s.feed(line: event(#"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#))
        XCTAssertTrue(s.fellBack)
        XCTAssertEqual(try s.result().summary, "ok")
    }

    func testStreamReaderErrors() {
        var refused = AIStreamReader()
        refused.feed(line: event(#"{"type":"message_delta","delta":{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber"}}}"#))
        XCTAssertThrowsError(try refused.result()) { XCTAssertEqual($0 as? AIReviewError, .declined("cyber")) }

        var overloaded = AIStreamReader()
        overloaded.feed(line: event(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#))
        XCTAssertThrowsError(try overloaded.result()) { XCTAssertEqual($0 as? AIReviewError, .api("Overloaded")) }

        XCTAssertThrowsError(try AIStreamReader().result())
        XCTAssertEqual(AIReviewRequest.errorMessage(fromBody: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#),
                       "invalid x-api-key")
    }
}
