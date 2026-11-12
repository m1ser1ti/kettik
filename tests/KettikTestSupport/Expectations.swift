// Проверки для тестов на Swift Testing.
//
// Swift Testing входит в Command Line Tools, поэтому тесты запускаются без Xcode
// (см. scripts/test.sh). Обычный `swift build` путь к этой библиотеке не знает,
// поэтому файл компилируется только там, где она доступна.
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
        Issue.record(Comment(rawValue: "выражение бросило ошибку: \(error)"), sourceLocation: location)
        return nil
    }
}

public func expectTrue(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
                       sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if !value { fail("ожидалось true", message(), sourceLocation) }
}

public func expectFalse(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
                        sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if value { fail("ожидалось false", message(), sourceLocation) }
}

public func expectEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ expected: @autoclosure () throws -> T,
                                      _ message: @autoclosure () -> String = "",
                                      sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let expected = evaluate(expected, sourceLocation) else { return }
    if actual != expected { fail("получено \(actual), ожидалось \(expected)", message(), sourceLocation) }
}

public func expectNotEqual<T: Equatable>(_ actual: @autoclosure () throws -> T, _ other: @autoclosure () throws -> T,
                                         _ message: @autoclosure () -> String = "",
                                         sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let other = evaluate(other, sourceLocation) else { return }
    if actual == other { fail("значения совпали: \(actual)", message(), sourceLocation) }
}

public func expectLess<T: Comparable>(_ actual: @autoclosure () throws -> T, _ limit: @autoclosure () throws -> T,
                                      _ message: @autoclosure () -> String = "",
                                      sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let limit = evaluate(limit, sourceLocation) else { return }
    if !(actual < limit) { fail("\(actual) не меньше \(limit)", message(), sourceLocation) }
}

public func expectLessOrEqual<T: Comparable>(_ actual: @autoclosure () throws -> T, _ limit: @autoclosure () throws -> T,
                                             _ message: @autoclosure () -> String = "",
                                             sourceLocation: SourceLocation = #_sourceLocation) {
    guard let actual = evaluate(actual, sourceLocation), let limit = evaluate(limit, sourceLocation) else { return }
    if !(actual <= limit) { fail("\(actual) больше \(limit)", message(), sourceLocation) }
}

public func expectNil<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
                         sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if let value { fail("ожидалось nil, получено \(value)", message(), sourceLocation) }
}

public func expectNotNil<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
                            sourceLocation: SourceLocation = #_sourceLocation) {
    guard let value = evaluate(value, sourceLocation) else { return }
    if value == nil { fail("ожидалось значение, получено nil", message(), sourceLocation) }
}

/// Проверяет, что выражение бросает ошибку; ошибку можно разобрать в замыкании.
public func expectThrows<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
                            sourceLocation: SourceLocation = #_sourceLocation,
                            _ handler: (Error) -> Void = { _ in }) {
    do {
        _ = try expression()
        fail("ожидалась ошибка, но выражение выполнилось", message(), sourceLocation)
    } catch {
        handler(error)
    }
}

public func expectNoThrow<T>(_ expression: @autoclosure () throws -> T, _ message: @autoclosure () -> String = "",
                             sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        _ = try expression()
    } catch {
        fail("выражение бросило ошибку: \(error)", message(), sourceLocation)
    }
}

public struct UnwrapFailed: Error, CustomStringConvertible {
    public let description: String
}

/// Возвращает значение или останавливает тест, если его нет.
public func unwrap<T>(_ value: @autoclosure () throws -> T?, _ message: @autoclosure () -> String = "",
                      sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    if let value = try value() { return value }
    let text = message()
    fail("ожидалось значение, получено nil", text, sourceLocation)
    throw UnwrapFailed(description: text.isEmpty ? "значение отсутствует" : text)
}

/// Флаг, который можно выставить из другого потока (например, из обработчика таймаута).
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

    /// Ждёт флаг не дольше `timeout` секунд.
    public func wait(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !isRaised, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        return isRaised
    }
}
#endif
