// Platform libc selection lives in this target only. Other targets must not
// import Darwin or Glibc directly.
#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#else
#error("unsupported platform")
#endif

/// A failed OS call, with the function name and `errno` value.
public struct SystemError: Error, Sendable, Equatable, CustomStringConvertible {
    public var function: String
    public var code: Int32

    public init(function: String, code: Int32) {
        self.function = function
        self.code = code
    }

    static func last(_ function: String) -> SystemError {
        SystemError(function: function, code: errno)
    }

    public var description: String {
        "\(function) failed: \(String(cString: strerror(code))) (errno \(code))"
    }
}
