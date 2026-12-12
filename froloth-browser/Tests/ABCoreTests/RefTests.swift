import ABCore
import Foundation
import Testing

@Suite struct RefTests {
    @Test(arguments: [
        ("@e1", Ref.element(1)), ("@e12", .element(12)), ("@f2", .frame(2)), ("@e999999999", .element(999_999_999))
    ])
    func parsesAndPrintsTheSameText(text: String, expected: Ref) throws {
        #expect(try Ref(parsing: text) == expected)
        #expect(expected.description == text)
    }

    @Test(arguments: [
        "", "@", "@e", "e1", "@e0", "@e01", "@x1", "@E1", "@e-1", "@e1 ", " @e1", "@e1a", "@e1234567890", "@e１", "@@e1"
    ])
    func rejectsEverythingElse(text: String) {
        #expect(throws: ABError.self) { try Ref(parsing: text) }
        do {
            _ = try Ref(parsing: text)
        } catch {
            #expect(error.code == .invalidArguments)
            #expect(error.code.exitCode == .usage)
        }
    }
}

@Suite struct RefTableTests {
    private static func page(
        _ buttons: [(name: String, backend: Int)],
        frame: [(name: String, backend: Int)] = []
    ) -> RawSnapshot {
        let main = Raw.frame(
            "main",
            buttons.map { Node("button", $0.name, backend: $0.backend) } + [Node("iframe", "Child", backend: 500)])
        let child = Raw.frame(
            "child", owner: Raw.key("main", 500), frame.map { Node("button", $0.name, backend: $0.backend) })
        return RawSnapshot(main: main, childFrames: [child])
    }

    @Test func aNodeKeepsItsRefAndNumbersAreNotReused() throws {
        var table = RefTable()
        #expect(
            Raw.render(Self.page([("A", 10), ("B", 11), ("C", 12)]), table: &table) == """
                - button "A" @e1
                - button "B" @e2
                - button "C" @e3
                - iframe "Child" @f1

                """)
        // B is gone, a new node comes first, C was renamed.
        #expect(
            Raw.render(Self.page([("New", 13), ("A", 10), ("C renamed", 12)]), table: &table) == """
                - button "New" @e4
                - button "A" @e1
                - button "C renamed" @e3
                - iframe "Child" @f1

                """)
        #expect(table.generation == 1)
        let renamed = try table.resolve(.element(3))
        #expect(renamed.ref == .element(3))
        #expect(renamed.key == Raw.key("main", 12))
        #expect(renamed.role == "button")
        // The stored name is the one from the latest delivery.
        #expect(renamed.name == "C renamed")
        // B was delivered once, so its ref still resolves. Whether the node still exists is the engine's check.
        #expect(try table.resolve(.element(2)).key == Raw.key("main", 11))
        #expect(try table.resolve(.frame(1)).key == Raw.key("main", 500))
        #expect(table.count == 5)
    }

    @Test func refsExistOnlyAfterDelivery() {
        var table = RefTable()
        var nodes = SnapshotNormalizer.normalize(Self.page([("A", 10)]))
        #expect(throws: ABError.self) { try table.resolve(.element(1)) }
        table.assign(to: &nodes)
        #expect(throws: Never.self) { try table.resolve(.element(1)) }
    }

    @Test func mainFrameNavigationStartsAnEmptyGeneration() throws {
        var table = RefTable()
        _ = Raw.render(Self.page([("A", 10), ("B", 11)]), table: &table)
        table.mainFrameNavigated()
        #expect(table.generation == 2)
        #expect(table.isEmpty)
        // Until a new snapshot is delivered, an old ref names nothing: it cannot hit the new page.
        do {
            _ = try table.resolve(.element(1))
            Issue.record("an old ref resolved after a navigation")
        } catch {
            #expect(error.code == .staleRef)
            #expect(error.code.exitCode == .targetNotFound)
            #expect(error.details?["ref"] == "@e1")
            #expect(error.details?["generation"] == 2)
        }
        // The new document may reuse the same backend ids; refs start again from 1.
        let reloaded = RawSnapshot(main: Raw.frame("main", loader: "L2", [Node("button", "Other", backend: 11)]))
        #expect(
            Raw.render(reloaded, table: &table) == """
                - button "Other" @e1

                """)
        #expect(try table.resolve(.element(1)).key == Raw.key("main", 11, loader: "L2"))
    }

    @Test func childFrameNavigationRemovesOnlyThatFramesRefs() throws {
        var table = RefTable()
        _ = Raw.render(Self.page([("A", 10)], frame: [("Inner", 10)]), table: &table)
        #expect(try table.resolve(.element(2)).key == Raw.key("child", 10))
        table.frameInvalidated(frameID: "child")
        #expect(table.generation == 1)
        #expect(throws: ABError.self) { try table.resolve(.element(2)) }
        #expect(try table.resolve(.element(1)).name == "A")
        #expect(try table.resolve(.frame(1)).name == "Child")
        // The frame's new document gets new numbers.
        var next = Self.page([("A", 10)])
        next.childFrames = [
            Raw.frame("child", loader: "L2", owner: Raw.key("main", 500), [Node("button", "Inner", backend: 10)])
        ]
        #expect(
            Raw.render(next, table: &table) == """
                - button "A" @e1
                - iframe "Child" @f1:
                  - button "Inner" @e3

                """)
    }

    @Test func aCallerCanPinTheGeneration() throws {
        var table = RefTable()
        _ = Raw.render(Self.page([("A", 10)]), table: &table)
        #expect(try table.resolve(.element(1), expectedGeneration: 1).name == "A")
        table.mainFrameNavigated()
        _ = Raw.render(Self.page([("A", 10)]), table: &table)
        // `@e1` is valid again, but it is not the element the caller saw in generation 1.
        #expect(try table.resolve(.element(1)).name == "A")
        do {
            _ = try table.resolve(.element(1), expectedGeneration: 1)
            Issue.record("a ref from an old generation resolved")
        } catch {
            #expect(error.code == .staleRef)
            #expect(error.details?["expectedGeneration"] == 1)
        }
    }

    @Test func nodesWithoutADOMIdentityGetNoRef() {
        let frame = RawFrame(
            document: Raw.document("main"), rootID: "1",
            nodes: [
                RawAXNode(id: "1", role: AXRole.document, childIDs: ["2", "3"]),
                RawAXNode(id: "2", role: "button", name: "No identity"),
                RawAXNode(id: "3", role: "button", name: "Has identity", backendNodeID: 3)
            ])
        #expect(
            Raw.render(RawSnapshot(main: frame)) == """
                - button "No identity"
                - button "Has identity" @e1

                """)
    }
}

@Suite struct SnapshotRendererTests {
    private static var snapshot: Snapshot {
        var table = RefTable()
        table.mainFrameNavigated()
        var nodes = SnapshotNormalizer.normalize(LoginPage.raw)
        table.assign(to: &nodes)
        return Snapshot(
            tab: "t1", url: "https://example.test/login?next=/a b\"c", title: " Sign\n in ", generation: table.generation,
            nodes: nodes)
    }

    @Test func textFormStartsWithOneHeaderLine() {
        let lines = SnapshotRenderer.text(Self.snapshot).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.first == #"# snapshot gen=2 tab=t1 url=https://example.test/login?next=/a%20b%22c title="Sign in""#)
        #expect(lines[1] == #"- heading "Sign in" [level=1]"#)
        #expect(lines.last?.isEmpty == true)
        #expect(lines.count == 10)
    }

    @Test func jsonFormOmitsEmptyFields() throws {
        let nodes = [
            SnapshotNode(
                role: "iframe", name: "Payment", ref: .frame(1),
                children: [
                    SnapshotNode(role: "textbox", name: "Card", value: "42", states: ["required"], ref: .element(1))
                ]),
            SnapshotNode(role: "heading", name: "Done", level: 2),
            SnapshotNode(role: "text", name: "Thanks")
        ]
        let paySnapshot = Snapshot(tab: "t1", url: "https://example.test/", title: "Pay", generation: 3, nodes: nodes)
        let encoded = try JSONCoding.encode(SnapshotRenderer.json(paySnapshot))
        let json = try #require(String(bytes: encoded, encoding: .utf8))
        let expected = #"{"generation":3,"nodes":[{"children":[{"name":"Card","ref":"@e1","role":"textbox","#
            + #""states":["required"],"value":"42"}],"name":"Payment","ref":"@f1","role":"iframe"},"#
            + #"{"level":2,"name":"Done","role":"heading"},{"name":"Thanks","role":"text"}],"#
            + #""tab":"t1","title":"Pay","url":"https://example.test/"}"#
        #expect(json == expected)
    }

    @Test func theSameInputGivesTheSameBytes() {
        let firstText = SnapshotRenderer.text(Self.snapshot)
        let secondText = SnapshotRenderer.text(Self.snapshot)
        #expect(firstText == secondText)
        let firstJSON = SnapshotRenderer.json(Self.snapshot)
        let secondJSON = SnapshotRenderer.json(Self.snapshot)
        #expect(firstJSON == secondJSON)
    }

    @Test func snapshotCodableMatchesRendererJSONAndRoundTrips() throws {
        let encoded = try JSONValue(encoding: Self.snapshot)
        #expect(encoded == SnapshotRenderer.json(Self.snapshot))
        let decoded = try encoded.decode(Snapshot.self)
        #expect(SnapshotRenderer.text(decoded) == SnapshotRenderer.text(Self.snapshot))
    }
}
