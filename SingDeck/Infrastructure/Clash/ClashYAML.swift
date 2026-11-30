import Foundation

/// Clash 订阅所需的 YAML 子集值。
enum ClashYAMLValue {
    case null
    case scalar(String)
    case mapping([(key: String, value: ClashYAMLValue)])
    case sequence([ClashYAMLValue])

    var scalarValue: String? {
        if case .scalar(let value) = self {
            return value
        }
        return nil
    }

    var mappingValue: [String: ClashYAMLValue] {
        guard case .mapping(let pairs) = self else {
            return [:]
        }
        var result: [String: ClashYAMLValue] = [:]
        for pair in pairs {
            result[pair.key] = pair.value
        }
        return result
    }

    var sequenceValue: [ClashYAMLValue]? {
        if case .sequence(let values) = self {
            return values
        }
        return nil
    }
}

enum ClashYAMLError: LocalizedError {
    case invalidStructure(String)

    var errorDescription: String? {
        switch self {
        case .invalidStructure(let detail):
            return "YAML 结构无法解析：\(detail)"
        }
    }
}

/// 针对 Clash / mihomo 订阅的轻量 YAML 解析器。
/// 支持块映射、块序列、流式 `{}`/`[]`、引号、注释与块标量，
/// 不引入第三方依赖，也不尝试覆盖完整 YAML 规范。
struct ClashYAMLParser {
    private struct Line {
        let indent: Int
        let text: String
    }

    private let lines: [Line]
    private var index = 0

    static func parse(_ source: String) throws -> ClashYAMLValue {
        var parser = ClashYAMLParser(source: source)
        return try parser.parseDocument()
    }

    private init(source: String) {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
        lines = rawLines.compactMap { rawLine in
            guard !rawLine.isEmpty else {
                return Line(indent: 0, text: "")
            }
            let prefix = rawLine.prefix { $0 == " " || $0 == "\t" }
            let indent = prefix.reduce(0) { result, character in
                result + (character == "\t" ? 2 : 1)
            }
            return Line(
                indent: indent,
                text: String(rawLine.dropFirst(prefix.count))
            )
        }
    }

    private mutating func parseDocument() throws -> ClashYAMLValue {
        skipIgnorable()
        guard index < lines.count else {
            return .null
        }
        return try parseValue(minIndent: 0)
    }

    private mutating func parseValue(minIndent: Int) throws -> ClashYAMLValue {
        skipIgnorable()
        guard index < lines.count, lines[index].indent >= minIndent else {
            return .null
        }

        let line = lines[index]
        if isSequenceLine(line.text) {
            return try parseSequence(indent: line.indent)
        }
        if splitKeyValue(line.text) != nil {
            return try parseMapping(indent: line.indent)
        }

        index += 1
        return try parseInlineScalar(line.text, parentIndent: line.indent)
    }

    private mutating func parseMapping(indent: Int) throws -> ClashYAMLValue {
        var pairs: [(key: String, value: ClashYAMLValue)] = []

        while true {
            skipIgnorable()
            guard index < lines.count,
                  lines[index].indent == indent,
                  !isSequenceLine(lines[index].text) else {
                break
            }

            let line = lines[index]
            guard let (rawKey, rawValue) = splitKeyValue(line.text) else {
                break
            }
            index += 1

            let key = parseScalarText(rawKey)
            let value: ClashYAMLValue
            if rawValue.isEmpty {
                value = try parseNestedNode(parentIndent: indent)
            } else if isBlockScalarHeader(rawValue) {
                value = parseBlockScalar(header: rawValue, parentIndent: indent)
            } else {
                value = try parseInline(rawValue)
            }
            pairs.append((key, value))
        }

        return .mapping(pairs)
    }

    private mutating func parseSequence(indent: Int) throws -> ClashYAMLValue {
        var items: [ClashYAMLValue] = []

        while true {
            skipIgnorable()
            guard index < lines.count,
                  lines[index].indent == indent,
                  isSequenceLine(lines[index].text) else {
                break
            }

            var content = String(lines[index].text.dropFirst())
            if content.hasPrefix(" ") {
                content.removeFirst()
            }
            index += 1

            if content.isEmpty {
                items.append(try parseNestedNode(parentIndent: indent))
            } else if isBlockScalarHeader(content) {
                items.append(parseBlockScalar(header: content, parentIndent: indent))
            } else if splitKeyValue(content) != nil {
                items.append(
                    try parseSequenceMappingItem(
                        firstLine: content,
                        sequenceIndent: indent
                    )
                )
            } else {
                items.append(try parseInline(content))
            }
        }

        return .sequence(items)
    }

    private mutating func parseSequenceMappingItem(
        firstLine: String,
        sequenceIndent: Int
    ) throws -> ClashYAMLValue {
        guard let (rawKey, rawValue) = splitKeyValue(firstLine) else {
            return .null
        }

        var pairs: [(key: String, value: ClashYAMLValue)] = []
        let key = parseScalarText(rawKey)
        let value: ClashYAMLValue

        if rawValue.isEmpty {
            value = try parseNestedNode(parentIndent: sequenceIndent)
        } else if isBlockScalarHeader(rawValue) {
            value = parseBlockScalar(
                header: rawValue,
                parentIndent: sequenceIndent
            )
        } else {
            value = try parseInline(rawValue)
        }
        pairs.append((key, value))

        skipIgnorable()
        if index < lines.count,
           lines[index].indent > sequenceIndent,
           !isSequenceLine(lines[index].text) {
            let mappingIndent = lines[index].indent
            let continuation = try parseMapping(indent: mappingIndent)
            if case .mapping(let extraPairs) = continuation {
                pairs.append(contentsOf: extraPairs)
            }
        }

        return .mapping(pairs)
    }

    private mutating func parseNestedNode(
        parentIndent: Int
    ) throws -> ClashYAMLValue {
        skipIgnorable()
        guard index < lines.count, lines[index].indent > parentIndent else {
            return .null
        }
        return try parseValue(minIndent: lines[index].indent)
    }

    private mutating func parseInlineScalar(
        _ raw: String,
        parentIndent: Int
    ) throws -> ClashYAMLValue {
        if isBlockScalarHeader(raw) {
            return parseBlockScalar(header: raw, parentIndent: parentIndent)
        }
        return try parseInline(raw)
    }

    private func parseInline(_ raw: String) throws -> ClashYAMLValue {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return .null
        }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            var parser = FlowParser(text: trimmed)
            return try parser.parse()
        }
        return .scalar(parseScalarText(trimmed))
    }

    private mutating func parseBlockScalar(
        header: String,
        parentIndent: Int
    ) -> ClashYAMLValue {
        let isFolded = header.hasPrefix(">")
        var collected: [String] = []

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                collected.append("")
                index += 1
                continue
            }
            guard line.indent > parentIndent else {
                break
            }
            collected.append(line.text)
            index += 1
        }

        while collected.last == "" {
            collected.removeLast()
        }

        let value = isFolded
            ? collected.joined(separator: " ")
            : collected.joined(separator: "\n")
        return .scalar(value)
    }

    private func isBlockScalarHeader(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else {
            return false
        }
        return first == "|" || first == ">"
    }

    private func isSequenceLine(_ text: String) -> Bool {
        text == "-" || text.hasPrefix("- ")
    }

    private mutating func skipIgnorable() {
        while index < lines.count {
            let trimmed = lines[index].text.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                index += 1
                continue
            }
            break
        }
    }

    private func splitKeyValue(_ text: String) -> (String, String)? {
        var inSingle = false
        var inDouble = false
        var depth = 0
        var position = text.startIndex

        while position < text.endIndex {
            let character = text[position]

            if inSingle {
                if character == "'" {
                    inSingle = false
                }
            } else if inDouble {
                if character == "\"" && !isEscaped(text, at: position) {
                    inDouble = false
                }
            } else {
                switch character {
                case "'":
                    inSingle = true
                case "\"":
                    inDouble = true
                case "{", "[":
                    depth += 1
                case "}", "]":
                    depth = max(0, depth - 1)
                case ":" where depth == 0:
                    let next = text.index(after: position)
                    if next == text.endIndex
                        || text[next] == " "
                        || text[next] == "\t" {
                        let key = String(text[..<position])
                            .trimmingCharacters(in: .whitespaces)
                        let value = String(text[next...])
                            .trimmingCharacters(in: .whitespaces)
                        return (key, value)
                    }
                default:
                    break
                }
            }

            position = text.index(after: position)
        }

        return nil
    }

    private func isEscaped(_ text: String, at position: String.Index) -> Bool {
        guard position > text.startIndex else {
            return false
        }
        var cursor = text.index(before: position)
        var backslashCount = 0
        while text[cursor] == "\\" {
            backslashCount += 1
            guard cursor > text.startIndex else {
                break
            }
            cursor = text.index(before: cursor)
        }
        return backslashCount % 2 == 1
    }

    private func parseScalarText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else {
            return ""
        }

        if first == "\"" {
            return parseQuoted(trimmed, quote: "\"")
        }
        if first == "'" {
            return parseQuoted(trimmed, quote: "'")
        }
        return stripComment(from: trimmed)
    }

    private func parseQuoted(_ raw: String, quote: Character) -> String {
        guard raw.first == quote else {
            return raw
        }

        var result = ""
        var iterator = raw.index(after: raw.startIndex)

        while iterator < raw.endIndex {
            let character = raw[iterator]

            if character == quote {
                if quote == "'" {
                    let next = raw.index(after: iterator)
                    if next < raw.endIndex, raw[next] == "'" {
                        result.append("'")
                        iterator = raw.index(after: next)
                        continue
                    }
                }
                break
            }

            if quote == "\"", character == "\\" {
                let next = raw.index(after: iterator)
                guard next < raw.endIndex else {
                    break
                }
                let escaped = raw[next]
                switch escaped {
                case "n":
                    result.append("\n")
                case "t":
                    result.append("\t")
                case "r":
                    result.append("\r")
                case "\"":
                    result.append("\"")
                case "\\":
                    result.append("\\")
                case "/":
                    result.append("/")
                case "u":
                    let hexStart = raw.index(after: next)
                    let hexEnd = raw.index(
                        hexStart,
                        offsetBy: 4,
                        limitedBy: raw.endIndex
                    ) ?? raw.endIndex
                    let hex = String(raw[hexStart..<hexEnd])
                    if let code = UInt32(hex, radix: 16),
                       let scalar = UnicodeScalar(code) {
                        result.append(Character(scalar))
                        iterator = hexEnd
                        continue
                    }
                    result.append(escaped)
                default:
                    result.append(escaped)
                }
                iterator = raw.index(after: next)
                continue
            }

            result.append(character)
            iterator = raw.index(after: iterator)
        }

        return result
    }

    private func stripComment(from text: String) -> String {
        var inSingle = false
        var inDouble = false
        var previousWasSpace = true
        var position = text.startIndex

        while position < text.endIndex {
            let character = text[position]
            if inSingle {
                if character == "'" {
                    inSingle = false
                }
            } else if inDouble {
                if character == "\"", !isEscaped(text, at: position) {
                    inDouble = false
                }
            } else {
                if character == "'" {
                    inSingle = true
                } else if character == "\"" {
                    inDouble = true
                } else if character == "#", previousWasSpace {
                    return String(text[..<position])
                        .trimmingCharacters(in: .whitespaces)
                }
            }
            previousWasSpace = character == " " || character == "\t"
            position = text.index(after: position)
        }

        return text.trimmingCharacters(in: .whitespaces)
    }
}

private struct FlowParser {
    private let characters: [Character]
    private var position = 0

    init(text: String) {
        characters = Array(text)
    }

    mutating func parse() throws -> ClashYAMLValue {
        skipWhitespace()
        let value = try parseValue()
        skipWhitespace()
        return value
    }

    private mutating func parseValue() throws -> ClashYAMLValue {
        skipWhitespace()
        guard position < characters.count else {
            return .null
        }

        switch characters[position] {
        case "{":
            return try parseMapping()
        case "[":
            return try parseSequence()
        case "\"":
            return .scalar(try parseDoubleQuoted())
        case "'":
            return .scalar(try parseSingleQuoted())
        default:
            return .scalar(parsePlain(stopAt: [",", "}", "]"]))
        }
    }

    private mutating func parseMapping() throws -> ClashYAMLValue {
        expect("{")
        var pairs: [(key: String, value: ClashYAMLValue)] = []
        skipWhitespace()

        if peek() == "}" {
            position += 1
            return .mapping(pairs)
        }

        while position < characters.count {
            skipWhitespace()
            let key = try parseKey()
            skipWhitespace()
            expect(":")
            let value = try parseValue()
            pairs.append((key, value))
            skipWhitespace()

            if peek() == "," {
                position += 1
                continue
            }
            if peek() == "}" {
                position += 1
                break
            }
            break
        }

        return .mapping(pairs)
    }

    private mutating func parseSequence() throws -> ClashYAMLValue {
        expect("[")
        var items: [ClashYAMLValue] = []
        skipWhitespace()

        if peek() == "]" {
            position += 1
            return .sequence(items)
        }

        while position < characters.count {
            let value = try parseValue()
            items.append(value)
            skipWhitespace()

            if peek() == "," {
                position += 1
                continue
            }
            if peek() == "]" {
                position += 1
                break
            }
            break
        }

        return .sequence(items)
    }

    private mutating func parseKey() throws -> String {
        skipWhitespace()
        guard position < characters.count else {
            return ""
        }

        if characters[position] == "\"" {
            return try parseDoubleQuoted()
        }
        if characters[position] == "'" {
            return try parseSingleQuoted()
        }

        var value = ""
        while position < characters.count {
            let character = characters[position]
            if character == ":" {
                break
            }
            if character == "," || character == "}" {
                break
            }
            value.append(character)
            position += 1
        }
        return value.trimmingCharacters(in: .whitespaces)
    }

    private mutating func parseDoubleQuoted() throws -> String {
        expect("\"")
        var result = ""

        while position < characters.count {
            let character = characters[position]
            position += 1

            if character == "\"" {
                return result
            }

            if character == "\\", position < characters.count {
                let escaped = characters[position]
                position += 1
                switch escaped {
                case "n":
                    result.append("\n")
                case "t":
                    result.append("\t")
                case "r":
                    result.append("\r")
                case "\"":
                    result.append("\"")
                case "\\":
                    result.append("\\")
                case "/":
                    result.append("/")
                case "u":
                    let end = min(position + 4, characters.count)
                    let hex = String(characters[position..<end])
                    if let code = UInt32(hex, radix: 16),
                       let scalar = UnicodeScalar(code) {
                        result.append(Character(scalar))
                        position = end
                    }
                default:
                    result.append(escaped)
                }
                continue
            }

            result.append(character)
        }

        return result
    }

    private mutating func parseSingleQuoted() throws -> String {
        expect("'")
        var result = ""

        while position < characters.count {
            let character = characters[position]
            position += 1

            if character == "'" {
                if position < characters.count, characters[position] == "'" {
                    result.append("'")
                    position += 1
                    continue
                }
                return result
            }

            result.append(character)
        }

        return result
    }

    private mutating func parsePlain(stopAt stops: Set<Character>) -> String {
        var value = ""
        var depth = 0

        while position < characters.count {
            let character = characters[position]
            if depth == 0, stops.contains(character) {
                break
            }
            if character == "{" || character == "[" {
                depth += 1
            } else if character == "}" || character == "]" {
                if depth == 0 {
                    break
                }
                depth -= 1
            }
            value.append(character)
            position += 1
        }

        return value.trimmingCharacters(in: .whitespaces)
    }

    private mutating func skipWhitespace() {
        while position < characters.count,
              characters[position] == " "
                || characters[position] == "\t"
                || characters[position] == "\n" {
            position += 1
        }
    }

    private func peek() -> Character? {
        position < characters.count ? characters[position] : nil
    }

    private mutating func expect(_ character: Character) {
        if peek() == character {
            position += 1
        }
    }
}
