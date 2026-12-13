import ABCore
import ABWebKit
import Foundation
import Testing

@Suite struct WebKitKeysTests {
    @Test func mapsNamedKeysToMacKeyCodes() throws {
        let enter = try MacKey(code: "Enter", key: "Enter", text: "\r", modifiers: 0)
        #expect(enter.keyCode == 36)
        #expect(enter.characters == "\r")
        #expect(try MacKey(code: "ArrowDown", key: "ArrowDown", text: nil, modifiers: 0).keyCode == 125)
        #expect(try MacKey(code: "Tab", key: "Tab", text: nil, modifiers: 8).modifiers == 8)
    }

    @Test func mapsCharactersAndRefusesUnknownNames() throws {
        let shifted = try MacKey(code: "KeyA", key: "A", text: "A", modifiers: 8)
        #expect(shifted.keyCode == 0)
        #expect(shifted.characters == "A")
        #expect(shifted.charactersIgnoringModifiers == "a")
        #expect(try MacKey(code: "Digit1", key: "1", text: "1", modifiers: 0).keyCode == 18)
        let error = #expect(throws: ABError.self) { try MacKey(code: nil, key: "F13", text: nil, modifiers: 0) }
        #expect(error?.code == .invalidArguments)
    }

    @Test func namedProfileStoresDependOnHomeAndName() {
        let home = "/Users/a/Library/Application Support/BrowserHub"
        let base = WebKitHost.storeIdentifier(home: home, profile: "work")
        #expect(base == WebKitHost.storeIdentifier(home: home, profile: "work"))
        #expect(base != WebKitHost.storeIdentifier(home: "/private/tmp/test-home", profile: "work"))
        #expect(base != WebKitHost.storeIdentifier(home: home, profile: "other"))
    }

    @Test func homesResolveToOneRealPath() throws {
        let name = "bh-canonical-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: "/tmp/" + name, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: "/tmp/" + name) }
        #expect(WebKitHost.canonical("/tmp/" + name) == "/private/tmp/" + name)
        #expect(WebKitHost.canonical("/private/tmp/" + name) == "/private/tmp/" + name)
        #expect(WebKitHost.canonical("/nonexistent/bh") == "/nonexistent/bh")
    }
}
