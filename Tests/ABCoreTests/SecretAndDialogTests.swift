import ABCore
import Testing

@Suite struct RedactedTests {
    @Test func everyTextualFormHidesTheValue() {
        let secret = Redacted("correct-horse-battery-staple")
        #expect(secret.description == "[REDACTED]")
        #expect(secret.debugDescription == "[REDACTED]")
        #expect("\(secret)" == "[REDACTED]")
        #expect(String(reflecting: secret) == "[REDACTED]")
        var dumped = ""
        dump(secret, to: &dumped)
        #expect(!dumped.contains("correct-horse"))
        #expect(secret.expose() == "correct-horse-battery-staple")
        let error = ABError(.actionFailed, "fill failed for \(secret)")
        #expect(!error.message.contains("horse"))
    }

    @Test func equalityHashingAndCodingUseTheValue() throws {
        let first = Redacted("a")
        #expect(first == Redacted("a"))
        #expect(Redacted("a") != Redacted("b"))
        #expect(Set([Redacted("a"), Redacted("a"), Redacted("b")]).count == 2)
        let encoded = try JSONValue(encoding: Redacted("pw"))
        #expect(encoded == .string("pw"))
        #expect(try encoded.decode(Redacted<String>.self).expose() == "pw")
    }
}

@Suite struct SecretSourceTests {
    private struct Combination {
        var argument: String?
        var stdin: Bool
        var name: String?
    }

    @Test func exactlyOneSourceIsAccepted() throws {
        #expect(try SecretSource.select(argument: "v", fromStandardInput: false, environmentName: nil)
            == .argument(Redacted("v")))
        #expect(try SecretSource.select(argument: nil, fromStandardInput: true, environmentName: nil) == .standardInput)
        #expect(try SecretSource.select(argument: nil, fromStandardInput: false, environmentName: "PW")
            == .environment("PW"))
        let combinations = [
            Combination(argument: nil, stdin: false, name: nil),
            Combination(argument: "v", stdin: true, name: nil),
            Combination(argument: "v", stdin: false, name: "PW"),
            Combination(argument: nil, stdin: true, name: "PW"),
            Combination(argument: "v", stdin: true, name: "PW")
        ]
        for combination in combinations {
            let error = #expect(throws: ABError.self) {
                try SecretSource.select(
                    argument: combination.argument, fromStandardInput: combination.stdin,
                    environmentName: combination.name)
            }
            #expect(error?.code == .invalidArguments)
        }
    }

    @Test(arguments: ["", "1PW", "PW-X", "PW X", "PÄSS"])
    func invalidEnvironmentNamesAreRejected(name: String) {
        let error = #expect(throws: ABError.self) {
            try SecretSource.select(argument: nil, fromStandardInput: false, environmentName: name)
        }
        #expect(error?.code == .invalidArguments)
    }

    @Test func environmentValuesMustBeSet() throws {
        #expect(try SecretSource.environmentValue("PW", in: ["PW": "s3cret"]).expose() == "s3cret")
        #expect(try SecretSource.environmentValue("PW", in: ["PW": ""]).expose().isEmpty)
        let error = #expect(throws: ABError.self) { try SecretSource.environmentValue("PW", in: [:]) }
        #expect(error?.code == .invalidArguments)
    }

    @Test(arguments: [
        ("pw\n", "pw"), ("pw\r\n", "pw"), ("pw", "pw"), ("pw\n\n", "pw\n"), ("\n", ""), ("", ""), ("p w\r", "p w\r")
    ])
    func standardInputLosesOneTrailingLineBreak(input: String, expected: String) throws {
        #expect(try SecretSource.standardInputValue(Array(input.utf8)).expose() == expected)
    }

    @Test func standardInputMustBeUTF8() {
        let error = #expect(throws: ABError.self) { try SecretSource.standardInputValue([0xFF, 0xFE, 0x0A]) }
        #expect(error?.code == .invalidArguments)
    }
}

@Suite struct DialogModelTests {
    @Test func pageTextIsCleanedAndCut() throws {
        let dialog = PendingDialog(
            kind: .prompt, message: "line1\nline2\u{1B}[31m", defaultPrompt: "a\tb", url: "https://x.test/")
        #expect(dialog.message == "line1 line2 [31m")
        #expect(dialog.defaultPrompt == "a b")
        let long = PendingDialog(kind: .alert, message: String(repeating: "x", count: 5000), url: "about:blank")
        #expect(long.message.count == PendingDialog.maxMessageLength + 1)
        let decoded = try JSONValue(encoding: dialog).decode(PendingDialog.self)
        #expect(decoded == dialog)
        #expect(try JSONValue(encoding: long)["defaultPrompt"] == nil)
    }

    @Test func promptTextAnswersOnlyPrompts() throws {
        let alert = PendingDialog(kind: .alert, message: "hi", url: "about:blank")
        let prompt = PendingDialog(kind: .prompt, message: "name?", defaultPrompt: "", url: "about:blank")
        try DialogResponse.accept(promptText: nil).validate(for: alert)
        try DialogResponse.dismiss.validate(for: alert)
        try DialogResponse.accept(promptText: "Ada").validate(for: prompt)
        let error = #expect(throws: ABError.self) { try DialogResponse.accept(promptText: "Ada").validate(for: alert) }
        #expect(error?.code == .invalidArguments)
        #expect(DialogResponse.accept(promptText: nil).accepts)
        #expect(!DialogResponse.dismiss.accepts)
        #expect(DialogKind.allCases.map(\.rawValue) == ["alert", "confirm", "prompt", "beforeunload"])
    }
}
