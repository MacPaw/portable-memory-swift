import XCTest
@testable import PortableMemory

/// OpenAI (ChatGPT `conversations.json`) and Claude (memory files) adapter tests —
/// mirrors the Python suite (`tests/test_adapters_openai_claude.py`) so the two SDKs'
/// mappings stay at parity.
final class AdapterTests: XCTestCase {

    // MARK: - OpenAI

    private var chatGPTExport: String {
        """
        [{
          "title": "Trip planning",
          "conversation_id": "conv_1",
          "create_time": 1700000000.0,
          "mapping": {
            "root": {"id": "root", "message": null, "parent": null, "children": ["a"]},
            "a": {"id": "a", "parent": "root", "children": ["b"], "message": {
              "id": "m_sys", "author": {"role": "system"},
              "content": {"content_type": "text", "parts": [""]}, "create_time": null}},
            "c": {"id": "c", "parent": "b", "children": [], "message": {
              "id": "m_asst", "author": {"role": "assistant"},
              "content": {"content_type": "text", "parts": ["Sure! Here is a plan..."]},
              "metadata": {"model_slug": "gpt-4o"}, "create_time": 1700000200.0}},
            "b": {"id": "b", "parent": "a", "children": ["c"], "message": {
              "id": "m_user", "author": {"role": "user"},
              "content": {"content_type": "text", "parts": ["Plan a trip to Kyoto"]},
              "create_time": 1700000100.0}},
            "d": {"id": "d", "parent": "c", "children": [], "message": {
              "id": "m_hidden", "author": {"role": "assistant"},
              "content": {"content_type": "text", "parts": ["hidden"]},
              "metadata": {"is_visually_hidden_from_conversation": true},
              "create_time": 1700000300.0}}
          }
        }]
        """
    }

    func testOpenAIConversationsExport() throws {
        let eps = try OpenAIAdapter.parseEpisodes(Data(chatGPTExport.utf8))
        // system + hidden dropped; user + assistant kept, ordered by create_time.
        XCTAssertEqual(eps.map(\.id), ["m_user", "m_asst"])
        XCTAssertEqual(eps.map(\.speaker), ["user", "assistant"])
        XCTAssertTrue(eps.allSatisfy { $0.sourceType == "chat" })
        XCTAssertTrue(eps.allSatisfy { $0.contextID == "conv_1" })

        let user = eps[0]
        XCTAssertEqual(user.details, "Plan a trip to Kyoto")
        XCTAssertEqual(user.eventTime, Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertEqual(user.metadata["openai_conversation_title"], "Trip planning")
        XCTAssertEqual(user.metadata["openai_role"], "user")
        XCTAssertNil(user.metadata["openai_model"])
        XCTAssertEqual(user.metadata["openai_create_time"], "2023-11-14T22:15:00Z")

        let asst = eps[1]
        XCTAssertEqual(asst.metadata["openai_model"], "gpt-4o")
        XCTAssertEqual(asst.metadata["openai_message_id"], "m_asst")
    }

    func testOpenAIAcceptsSingleConversation() throws {
        let single = chatGPTExport.trimmingCharacters(in: .whitespacesAndNewlines)
        let inner = String(single.dropFirst().dropLast())   // strip the outer [ ]
        let eps = try OpenAIAdapter.parseEpisodes(Data(inner.utf8))
        XCTAssertEqual(eps.count, 2)
    }

    func testOpenAISavedMemoriesFallback() throws {
        let json = #"["I prefer metric units.", {"id": "mem_2", "memory": "Lives in Kyiv."}]"#
        let eps = try OpenAIAdapter.parseEpisodes(Data(json.utf8))
        XCTAssertEqual(eps.count, 2)
        XCTAssertEqual(eps[0].sourceType, "note")
        XCTAssertEqual(eps[0].metadata["openai_source"], "memory")
        XCTAssertEqual(eps[1].id, "mem_2")
        XCTAssertEqual(eps[1].details, "Lives in Kyiv.")
    }

    func testOpenAIEmptyAndGarbage() throws {
        XCTAssertEqual(try OpenAIAdapter.parseEpisodes(Data("[]".utf8)).count, 0)
        XCTAssertEqual(try OpenAIAdapter.parseEpisodes(Data("{}".utf8)).count, 0)
    }

    // MARK: - Claude

    private var claudeFiles: [(path: String, content: String)] {
        [
            ("memory/MEMORY.md", "# Memory index\n- project-x: launch\n"),
            ("memory/project-x.md",
             "---\nname: project-x\ndescription: X launch plan\nmetadata:\n  type: project\n---\n"
             + "Ship X on Pi Day. Owner: Ada.\n"),
            ("memory/empty.md", "---\n---\n   \n"),
        ]
    }

    func testClaudeMemoryFiles() {
        let eps = ClaudeAdapter.parseEpisodes(files: claudeFiles)
        let byID = Dictionary(uniqueKeysWithValues: eps.map { ($0.id, $0) })
        XCTAssertNil(byID["empty"], "empty body dropped")
        XCTAssertEqual(Set(byID.keys), ["MEMORY", "project-x"])

        let px = try! XCTUnwrap(byID["project-x"])
        XCTAssertEqual(px.sourceType, "note")
        XCTAssertEqual(px.summary, "X launch plan")
        XCTAssertEqual(px.details, "Ship X on Pi Day. Owner: Ada.")
        XCTAssertEqual(px.categories, ["project"])
        XCTAssertEqual(px.metadata["claude_type"], "project")
        XCTAssertEqual(px.metadata["claude_name"], "project-x")
        XCTAssertEqual(px.metadata["claude_path"], "memory/project-x.md")
        XCTAssertEqual(px.metadata["claude_description"], "X launch plan")

        let idx = try! XCTUnwrap(byID["MEMORY"])
        XCTAssertEqual(idx.metadata["claude_role"], "index")
        XCTAssertTrue(idx.details.contains("Memory index"))
    }

    func testClaudeFilesSharingANameKeepDistinctIDs() {
        let eps = ClaudeAdapter.parseEpisodes(files: [
            ("app/memory/MEMORY.md", "# app index"),
            ("app/memory/testing.md", "---\nname: testing\n---\nUse pytest.\n"),
            ("site/memory/MEMORY.md", "# site index"),
            ("site/memory/tests.md", "---\nname: testing\n---\nUse vitest.\n"),
            ("site/memory/deploy.md", "Deploys on Friday."),
        ])
        XCTAssertEqual(eps.map(\.id), [
            "app/memory/MEMORY",
            "app/memory/testing",
            "site/memory/MEMORY",
            "site/memory/tests",
            "deploy",  // no clash, id unchanged
        ])
        XCTAssertEqual(eps.map(\.details), [
            "# app index", "Use pytest.", "# site index", "Use vitest.", "Deploys on Friday.",
        ])
    }

    func testClaudePathIDDoesNotClashWithAnotherFile() {
        // "a" and "b" share a name; the path id "a" is also the default id of "sub/a.md".
        let eps = ClaudeAdapter.parseEpisodes(files: [
            ("a.md", "---\nname: testing\n---\none\n"),
            ("b.md", "---\nname: testing\n---\ntwo\n"),
            ("sub/a.md", "three"),
        ])
        XCTAssertEqual(eps.map(\.id), ["a", "b", "sub/a"])
        XCTAssertEqual(eps.map(\.details), ["one", "two", "three"])
    }

    func testClaudeIDsAreComparedByScalarAsInPython() {
        // To Swift's `==`, "é" as one scalar and as "e" with a combining accent are equal. To
        // the Python SDK they are two ids, so neither file's id changes (a store keyed by
        // `String` holds one of the two all the same). And the `.md` of a path is cut even
        // after U+0600, which Swift joins to the "." as one character.
        func scalars(_ text: String) -> [Unicode.Scalar] { Array(text.unicodeScalars) }
        let eps = ClaudeAdapter.parseEpisodes(files: [
            ("app/caf\u{E9}.md", "one"),
            ("site/cafe\u{301}.md", "two"),
            ("p/x\u{600}.md", "---\nname: testing\n---\nthree\n"),
            ("q/y.md", "---\nname: testing\n---\nfour\n"),
        ])
        XCTAssertEqual(eps.map { scalars($0.id) }, [
            scalars("caf\u{E9}"),
            scalars("cafe\u{301}"),
            scalars("p/x\u{600}"),
            scalars("q/y"),
        ])
    }

    func testClaudeNoFrontmatter() {
        let eps = ClaudeAdapter.parseEpisodes(files: [("notes.md", "Just a plain note.")])
        XCTAssertEqual(eps[0].details, "Just a plain note.")
        XCTAssertEqual(eps[0].summary, "Just a plain note.")
        XCTAssertEqual(eps[0].categories, [])
        XCTAssertEqual(eps[0].id, "notes")
    }

    // MARK: - mem0 (doc-shaped verification — mirrors test_adapter_mem0_verification.py)

    /// Fixture fields come from mem0's docs/source: the platform's paginated envelope,
    /// OSS `isoformat()` timestamps (microseconds + offset), the promoted per-memory
    /// keys (incl. `attributed_to` and date-only `expiration_date`), and extra
    /// top-level fields that must survive via the lossless sweep. Metadata string
    /// literals are asserted exactly — the Python suite asserts the same bytes.
    func testMem0DocShapedExport() throws {
        let json = """
        {
          "count": 2, "next": null, "previous": null,
          "results": [
            {
              "id": "f4cbdb08-7062-4f3e-8eb2-9f5c80dfe64c",
              "memory": "Alex is planning a trip to San Francisco",
              "created_at": "2024-01-15T10:30:45.123456+00:00",
              "updated_at": "2024-07-01T12:00:00Z",
              "user_id": "alex",
              "attributed_to": "alex",
              "expiration_date": "2024-08-01",
              "immutable": true,
              "score": 0.42,
              "memory_type": "procedural_memory",
              "metadata": {"nested": {"score": 0.7}},
              "categories": ["travel"]
            },
            {
              "id": "0e5b8f0f-95a7-4c8a-9f6e-1b2c3d4e5f60",
              "memory": "Prefers window seats",
              "created_at": "2024-07-01T12:00:00Z",
              "expiration_date": null
            }
          ]
        }
        """
        let eps = try Mem0Adapter.parseEpisodes(Data(json.utf8))
        XCTAssertEqual(eps.count, 2)
        let e = eps[0]

        // OSS microsecond+offset timestamp parses to the exact instant.
        XCTAssertEqual(e.eventTime.timeIntervalSince1970, 1_705_314_645.123456, accuracy: 0.001)
        XCTAssertEqual(e.mentionTime, Date(timeIntervalSince1970: 1_719_835_200))

        // Promoted keys: expiration_date maps to the episode field (midnight UTC)...
        XCTAssertEqual(e.expirationDate, Date(timeIntervalSince1970: 1_722_470_400))
        // ...and the raw strings are preserved as provenance.
        XCTAssertEqual(e.metadata["mem0_expiration_date"], "2024-08-01")
        XCTAssertEqual(e.metadata["mem0_attributed_to"], "alex")

        // Lossless sweep of unrecognized top-level keys (exact literals == Python's).
        XCTAssertEqual(e.metadata["mem0_immutable"], "1")
        XCTAssertEqual(e.metadata["mem0_score"], "0.42")
        XCTAssertEqual(e.metadata["mem0_memory_type"], "procedural_memory")

        // Container metadata values serialize canonically (byte-identical to Python —
        // NOT JSONSerialization's "0.69999999999999996").
        XCTAssertEqual(e.metadata["nested"], #"{"score":0.7}"#)

        XCTAssertEqual(e.categories, ["travel"])

        // Null expiration_date is skipped entirely.
        XCTAssertNil(eps[1].expirationDate)
        XCTAssertNil(eps[1].metadata["mem0_expiration_date"])
    }

    func testMem0SweepNeverOverwritesUserMetadata() throws {
        let json = """
        [{"id": "m1", "memory": "hi", "created_at": "2024-07-01T12:00:00Z",
          "score": 0.9, "metadata": {"mem0_score": "user-owned"}}]
        """
        let eps = try Mem0Adapter.parseEpisodes(Data(json.utf8))
        XCTAssertEqual(eps[0].metadata["mem0_score"], "user-owned")
    }

    func testMem0GraphRelationsAreIgnoredGracefully() throws {
        // With graph memory enabled, get_all()/search() return `relations` alongside
        // `results`. v1 maps episodes only — relations must not crash or leak.
        let json = """
        {"results": [{"id": "m1", "memory": "hi", "created_at": "2024-07-01T12:00:00Z"}],
         "relations": [{"source": "alex", "relationship": "lives_in", "destination": "sf"}]}
        """
        let eps = try Mem0Adapter.parseEpisodes(Data(json.utf8))
        XCTAssertEqual(eps.count, 1)
        XCTAssertEqual(eps[0].details, "hi")
    }

    // MARK: - Adapter edge cases (mirror the Python edge tests)

    func testOpenAIMultimodalPartsKeepTextOnly() throws {
        let json = """
        {"conversation_id": "c", "mapping": {"n": {"message": {
          "id": "m1", "author": {"role": "user"},
          "content": {"content_type": "multimodal_text",
                      "parts": ["look at this", {"content_type": "image_asset_pointer"}]},
          "create_time": 1700000100.0}}}}
        """
        let eps = try OpenAIAdapter.parseEpisodes(Data(json.utf8))
        XCTAssertEqual(eps.count, 1)
        XCTAssertEqual(eps[0].details, "look at this", "non-string parts skipped, text kept")
    }

    func testOpenAIRegenerationBranchesAreAllKept() throws {
        // A regenerated answer leaves BOTH assistant variants in the mapping tree. v1
        // keeps every visible turn (lossless superset); current_node path-following is
        // a possible follow-up. This pins the include-all behavior.
        let json = """
        {"conversation_id": "c", "current_node": "v2", "mapping": {
          "u": {"message": {"id": "m_u", "author": {"role": "user"},
                "content": {"parts": ["q"]}, "create_time": 1.0}},
          "v1": {"message": {"id": "m_v1", "author": {"role": "assistant"},
                 "content": {"parts": ["first answer"]}, "create_time": 2.0}},
          "v2": {"message": {"id": "m_v2", "author": {"role": "assistant"},
                 "content": {"parts": ["regenerated answer"]}, "create_time": 3.0}}}}
        """
        let eps = try OpenAIAdapter.parseEpisodes(Data(json.utf8))
        XCTAssertEqual(eps.map(\.id), ["m_u", "m_v1", "m_v2"])
    }

    func testClaudeUnclosedFrontmatterFallsBackToWholeContent() {
        let eps = ClaudeAdapter.parseEpisodes(files: [
            ("broken.md", "---\nname: broken\nno closing fence"),
        ])
        XCTAssertEqual(eps.count, 1)
        XCTAssertTrue(eps[0].details.contains("name: broken"), "nothing dropped")
    }
}
