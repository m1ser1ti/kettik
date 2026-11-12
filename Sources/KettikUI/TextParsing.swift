import Foundation

/// Разбор текстовых полей вида `ключ=значение`.
public enum KeyValueText {
    /// - Parameter separators: символы, разделяющие пары. Для переопределений DLL это `;` и перевод
    ///   строки; для переменных окружения — только перевод строки, потому что `;` бывает в значениях.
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

/// Разбор строки аргументов запуска. Пробелы разделяют аргументы, двойные кавычки объединяют.
/// Обратная косая черта — обычный символ, потому что она встречается в Windows-путях.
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
