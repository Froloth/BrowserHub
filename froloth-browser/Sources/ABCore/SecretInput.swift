/// Where the value of a `fill` comes from. Exactly one source is allowed.
public enum SecretSource: Sendable, Equatable {
    /// The value was given on the command line, which other processes can see.
    case argument(Redacted<String>)
    /// The value is read from standard input.
    case standardInput
    /// The value is read from the named environment variable.
    case environment(String)

    /// Picks the source from the command-line options, rejecting none and more than one.
    public static func select(
        argument: String?,
        fromStandardInput: Bool,
        environmentName: String?
    ) throws(ABError) -> Self {
        let given = [argument != nil, fromStandardInput, environmentName != nil].filter(\.self).count
        guard given == 1 else {
            throw ABError(
                .invalidArguments,
                given == 0
                    ? "fill needs a value, --secret-stdin, or --secret-env"
                    : "give only one of a value, --secret-stdin, and --secret-env",
                hint: "pass secrets with --secret-stdin or --secret-env <NAME> so they stay off the command line")
        }
        if let argument {
            return .argument(Redacted(argument))
        }
        if let environmentName {
            guard isValidEnvironmentName(environmentName) else {
                throw ABError(
                    .invalidArguments, "invalid environment variable name for --secret-env",
                    hint: "use letters, digits, and underscores, not starting with a digit")
            }
            return .environment(environmentName)
        }
        return .standardInput
    }

    /// Reads the value from the environment. An unset variable is an error; an empty one is an empty value.
    public static func environmentValue(
        _ name: String,
        in environment: [String: String]
    ) throws(ABError) -> Redacted<String> {
        guard let value = environment[name] else {
            throw ABError(
                .invalidArguments, "the environment variable \(name) is not set",
                details: ["variable": .string(name)])
        }
        return Redacted(value)
    }

    /// Decodes standard input as UTF-8 and removes one trailing line break (`\n` or `\r\n`).
    public static func standardInputValue(_ bytes: [UInt8]) throws(ABError) -> Redacted<String> {
        var trimmed = bytes[...]
        if trimmed.last == UInt8(ascii: "\n") {
            trimmed = trimmed.dropLast()
            if trimmed.last == UInt8(ascii: "\r") {
                trimmed = trimmed.dropLast()
            }
        }
        guard let text = String(validating: trimmed, as: UTF8.self) else {
            throw ABError(.invalidArguments, "standard input is not valid UTF-8")
        }
        return Redacted(text)
    }

    private static func isValidEnvironmentName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, !("0"..."9").contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "_")
        }
    }
}
