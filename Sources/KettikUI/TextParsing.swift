import Foundation

/// Parsing of `key=value` text fields.
public enum KeyValueText {
    /// - Parameter separators: characters separating pairs. For DLL overrides these are `;` and the
    ///   newline; for environment variables only the newline, because `;` can appear in values.
    public static func parse(_ text: String, separators: CharacterSet = CharacterSet(charactersIn: ";\n")) -> [String: String] {
        var result: [String: String] = [:]
        for part in text.components(separatedBy: separators) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = part[..<eq].trimmingCharacters(in: .whitespaces)
            let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { result[key] = value }
        }
        return result
    }

    public static func format(_ values: [String: String], separator: String = "; ") -> String {
        values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: separator)
    }
}

/// Parsing of a launch arguments string. Spaces separate arguments, double quotes group them.
/// Backslash is an ordinary character because it appears in Windows paths.
public enum ArgumentText {
    public static func split(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var hasToken = false
        for ch in text {
            if ch == "\"" {
                inQuotes.toggle()
                hasToken = true
            } else if ch.isWhitespace && !inQuotes {
                if hasToken { result.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(ch)
                hasToken = true
            }
        }
        if hasToken { result.append(current) }
        return result
    }

    public static func join(_ arguments: [String]) -> String {
        arguments.map { $0.isEmpty || $0.contains(where: \.isWhitespace) ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }
}
