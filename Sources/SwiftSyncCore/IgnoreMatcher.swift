import Foundation

public struct IgnoreMatcher: Sendable {
    public static let builtInPatterns = [
        ".DS_Store", ".nutstore*", ".symlinks", ".Trash", ".shortcut-targets-by-id",
        ".swiftsync-tmp-*", ".SwiftSync_Trash", "._*", "Icon\r", "*.part", "*.crdownload",
        "*.download", "~$*"
    ]
    private struct Pattern: Sendable {
        let expression: NSRegularExpression
        let isPath: Bool
    }
    private let literalNames: Set<String>
    private let patterns: [Pattern]
    public init(patterns: [String] = []) {
        var literals = Set<String>(), compiled: [Pattern] = []
        for raw in Self.builtInPatterns + patterns {
            let pattern = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !pattern.isEmpty else { continue }
            if !pattern.contains("/"), !pattern.contains("*"), !pattern.contains("?") { literals.insert(pattern) }
            else if let expression = try? NSRegularExpression(pattern: Self.regex(pattern)) {
                compiled.append(Pattern(expression: expression, isPath: pattern.contains("/")))
            }
        }
        literalNames = literals; self.patterns = compiled
    }
    public func matches(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        if components.contains(where: literalNames.contains) { return true }
        return patterns.contains { pattern in
            if pattern.isPath {
                // A matching directory protects its whole subtree.
                return (1...max(1, components.count)).contains { count in
                    Self.matches(pattern.expression, components.prefix(count).joined(separator: "/"))
                }
            }
            return components.contains { Self.matches(pattern.expression, $0) }
        }
    }
    /// The scanner already pruned ignored ancestors, so component globs need check only the leaf.
    func matchesEntry(name: String, relativePath: String) -> Bool {
        literalNames.contains(name) || patterns.contains { Self.matches($0.expression, $0.isPath ? relativePath : name) }
    }
    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    private static func regex(_ pattern: String) -> String {
        let chars = Array(pattern)
        var result = "^", index = 0
        while index < chars.count {
            switch chars[index] {
            case "*":
                if index + 1 < chars.count && chars[index + 1] == "*" {
                    index += 1
                    if index + 1 < chars.count && chars[index + 1] == "/" {
                        result += "(?:.*/)?"; index += 1
                    } else { result += ".*" }
                } else { result += "[^/]*" }
            case "?": result += "[^/]"
            default: result += NSRegularExpression.escapedPattern(for: String(chars[index]))
            }
            index += 1
        }
        return result + "$"
    }
}
