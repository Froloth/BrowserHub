import ABCore
import Foundation
import Testing

/// Frame splicing, malformed input, Chrome form controls and the recorded golden snapshot.
@Suite struct SnapshotFrameAndFormTests {
    @Test func framesAreSplicedAtTheirOwnerAtAnyDepth() {
        let main = Raw.frame(
            "main",
            [
                Node("button", "Top"),
                Node("iframe", "Outer", backend: 50),
                Node("iframe", "Hidden", backend: 51, ignored: true),
                Node("iframe", "Not collected", backend: 52)
            ])
        let outer = Raw.frame(
            "outer", owner: Raw.key("main", 50), [Node("button", "Middle"), Node("iframe", "", backend: 7)])
        let inner = Raw.frame("inner", owner: Raw.key("outer", 7), [Node("button", "Bottom")])
        let hidden = Raw.frame("hidden", owner: Raw.key("main", 51), [Node("button", "Never shown")])
        let orphan = Raw.frame("orphan", owner: Raw.key("main", 999), [Node("button", "No owner in the tree")])
        let stale = Raw.frame(
            "stale", owner: Raw.key("main", 52, loader: "L0"), [Node("button", "Owner from an old document")])
        let expected = """
            - button "Top" @e1
            - iframe "Outer" @f1:
              - button "Middle" @e2
              - iframe @f2:
                - button "Bottom" @e3
            - iframe "Not collected" @f3

            """
        let frames = [outer, inner, hidden, orphan, stale]
        #expect(Raw.render(RawSnapshot(main: main, childFrames: frames)) == expected)
        // The order in which the engine reports frames does not change the result.
        #expect(Raw.render(RawSnapshot(main: main, childFrames: frames.reversed())) == expected)
    }

    @Test func nodeOrderInTheInputDoesNotChangeTheResult() {
        var shuffled = LoginPage.raw
        shuffled.main.nodes.reverse()
        #expect(
            SnapshotNormalizer.normalize(shuffled, options: SnapshotOptions(mode: .full))
                == SnapshotNormalizer.normalize(LoginPage.raw, options: SnapshotOptions(mode: .full)))
    }

    @Test func malformedTreesEnd() {
        // A node that lists itself and its parent as children, a child listed twice, an unknown child.
        let looping = RawFrame(
            document: Raw.document("main"), rootID: "1",
            nodes: [
                RawAXNode(id: "1", role: AXRole.document, childIDs: ["2", "2", "404"]),
                RawAXNode(id: "2", role: "group", name: "Loop", childIDs: ["2", "1", "3"]),
                RawAXNode(id: "3", role: "button", name: "Once", backendNodeID: 3),
                RawAXNode(id: "3", role: "button", name: "Duplicate id", backendNodeID: 4)
            ])
        #expect(
            Raw.render(RawSnapshot(main: looping)) == """
                - group "Loop":
                  - button "Once" @e1

                """)

        // Two frames that each claim to be inside the other, and a frame that claims to own itself.
        let main = Raw.frame("main", [Node("iframe", "A", backend: 5)])
        let first = Raw.frame("a", owner: Raw.key("main", 5), [Node("iframe", "B", backend: 6)])
        let second = Raw.frame("b", owner: Raw.key("a", 6), [Node("iframe", "A again", backend: 7)])
        let again = Raw.frame("a", owner: Raw.key("b", 7), [Node("button", "Never")])
        #expect(
            Raw.render(RawSnapshot(main: main, childFrames: [first, second, again])) == """
                - iframe "A" @f1:
                  - iframe "B" @f2:
                    - iframe "A again" @f3

                """)

        let rootless = RawFrame(
            document: Raw.document("main"), rootID: "missing", nodes: [RawAXNode(id: "1", role: "button")])
        #expect(SnapshotNormalizer.normalize(RawSnapshot(main: rootless)).isEmpty)
    }

    /// Form controls in the shapes Chrome reports them, measured on a real page.
    private static var chromeFormPage: [Node] {
        [
            Node(
                "form", "", [:],
                [
                    Node(
                        "textbox", "Email", value: "agent@example.test", ["focusable": "true"],
                        [Node("generic", "", [:], [.text("agent@example.test")])]),
                    Node(
                        "textbox", "Password", value: "•••••••", protected: true, ["focusable": "true"],
                        [Node("generic", "", [:], [.text("•••••••")])]),
                    Node(
                        "combobox", "Country", value: "Korea", ["expanded": "false", "focusable": "true"],
                        [
                            Node(
                                "menulistpopup", "", [:],
                                [
                                    Node("option", "Korea", ["selected": "true"]),
                                    Node("option", "USA")
                                ])
                        ]),
                    Node("date", "Birthday", value: "2026-12-06", ["focusable": "true"]),
                    Node("colorwell", "Accent", value: "#ff0000", ["focusable": "true"]),
                    Node("disclosuretriangle", "More", ["expanded": "false", "focusable": "true"], [.text("More")])
                ]),
            Node("form", "Filters", [:], [Node("searchbox", "Query", value: "swift", [:], [.text("swift")])])
        ]
    }

    @Test func chromeFormControlsAndShadowTextMatchMeasuredShapes() {
        let page = Self.chromeFormPage
        #expect(
            Raw.render(page, mode: .interactive) == """
                - textbox "Email" @e1 [value="agent@example.test"]
                - textbox "Password" @e2 [password, filled]
                - combobox "Country" @e3 [value="Korea", collapsed]:
                  - option "Korea" @e4 [selected]
                  - option "USA" @e5
                - date "Birthday" @e6 [value="2026-12-06"]
                - colorwell "Accent" @e7 [value="#ff0000"]
                - disclosuretriangle "More" @e8 [collapsed]
                - form "Filters":
                  - searchbox "Query" @e9 [value="swift"]

                """)
        #expect(
            Raw.render(page, mode: .full) == """
                - form:
                  - textbox "Email" @e1 [value="agent@example.test"]
                  - textbox "Password" @e2 [password, filled]
                  - combobox "Country" @e3 [value="Korea", collapsed]:
                    - option "Korea" @e4 [selected]
                    - option "USA" @e5
                  - date "Birthday" @e6 [value="2026-12-06"]
                  - colorwell "Accent" @e7 [value="#ff0000"]
                  - disclosuretriangle "More" @e8 [collapsed]
                - form "Filters":
                  - searchbox "Query" @e9 [value="swift"]

                """)
    }

    @Test func recordedChromeLoginSnapshotMatchesGoldenFilesByteForByte() throws {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let rawBytes = try Data(contentsOf: fixturesDir.appendingPathComponent("login-raw-snapshot.json"))
        let raw = try JSONCoding.decode(RawSnapshot.self, from: Array(rawBytes))

        for (mode, fileName) in [(SnapshotMode.interactive, "login.interactive.snap"), (.full, "login.full.snap")] {
            var table = RefTable()
            table.mainFrameNavigated()
            var nodes = SnapshotNormalizer.normalize(raw, options: SnapshotOptions(mode: mode))
            table.assign(to: &nodes)
            let snapshot = Snapshot(
                tab: "t1", url: "<SERVER_ORIGIN>/login", title: "Sign in",
                generation: table.generation, nodes: nodes)
            let expected = try String(contentsOf: fixturesDir.appendingPathComponent(fileName), encoding: .utf8)
            #expect(SnapshotRenderer.text(snapshot) == expected)
        }
    }
}
