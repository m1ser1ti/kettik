// Assertions for Swift Testing tests.
//
// Swift Testing ships with the Command Line Tools, so tests run without Xcode
// (see scripts/test.sh). A plain `swift build` doesn't know the path to this library,
// so this file is compiled only where it is available.
#if canImport(Testing)
import Foundation
import Testing

private func fail(_ text: String, _ message: String, _ location: SourceLocation) {
    Issue.record(Comment(rawValue: message.isEmpty ? text : "\(text) — \(message)"), sourceLocation: location)
}

private func evaluate<T>(_ expression: () throws -> T, _ location: SourceLocation) -> T? {
    do {
        return try expression()
    } catch {
        Issue.record(Comment(rawValue: "the expression threw an error: \(error)"), sourceLocation: location)
        return nil
    }
}

public func expectTrue(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
                       sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if !value { fail("expected true", message(), sourceLocation) }
}

public func expectFalse(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
                        sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if value { fail("expected false", message(), sourceLocation) }
}

public func expectEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ expected: @autoclosure () throws -> T,
                                      _ message: @autoclosure () -> String = "",
                                      sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let expected = evaluate(expected, sourceLocation) else { return }
    if actual != expected { fail("got \(actual), expected \(expected)", message(), sourceLocation) }
}

public func expectNotEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ other: @autoclosure () throws -> T,
                                         _ message: @autoclosure () -> String = "",
                                         sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let other = evaluate(other, sourceLocation) else { return }
    if actual == other { fail("values are equal: \(actual)", message(), sourceLocation) }
}

public func expectLess<T: Comparable>(_ actual: @autoclosure () throws -> T, _ limit: @autoclosure () throws -> T,
                                      _ message: @autoclosure () -> String = "",
                                      sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let limit = evaluate(limit, sourceLocation) else { return }
    if !(actual < limit) { fail("\(actual) is not less than \(limit)", message(), sourceLocation) }
}

public func expectLessOrEqual<T: Comparable>(_ actual: @autoclosure () throws -> T, _ limit: @autoclosure () throws -> T,
                                             _ message: @autoclosure () -> String = "",
                                             sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let limit = evaluate(limit, sourceLocation) else { return }
    if !(actual <= limit) { fail("\(actual) is greater than \(limit)", message(), sourceLocation) }
}

public func expectNil<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
                         sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if let value { fail("expected nil, got \(value)", message(), sourceLocation) }
}

public func expectNotNil<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
                            sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if value == nil { fail("expected a value, got nil", message(), sourceLocation) }
}

/// Checks that the expression throws; the error can be inspected in the closure.
public func expectThrows<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
                            sourceLocation: SourceLocation = #_sourceLocation,
                            _ handler: (Error) -> Void = { _ in }) {
    do {
        _ = try expression()
        fail("expected an error, but the expression succeeded", message(), sourceLocation)
    } catch {
        handler(error)
    }
}

public func expectNoThrow<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
                             sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try expression()
    } catch {
        fail("the expression threw an error: \(error)", message(), sourceLocation)
    }
}

public struct UnwrapFailed: Error, CustomStringConvertible {
    public let description: String
}

/// Returns the value or stops the test if there is none.
public func unwrap<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
                      sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    if let value = try value() { return value }
    let text = message()
    fail("expected a value, got nil", text, sourceLocation)
    throw UnwrapFailed(description: text.isEmpty ? "value is missing" : text)
}

/// A flag that can be set from another thread (for example, from a timeout handler).
public final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    public init() {}

    public func raise() {
        lock.lock()
        raised = true
        lock.unlock()
    }

    public var isRaised: Bool {
        lock.lock()
        defer { lock.unlock() }
        return raised
    }

    /// Waits for the flag for at most `timeout` seconds.
    public func wait(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isRaised, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        return isRaised
    }
}
#endif
