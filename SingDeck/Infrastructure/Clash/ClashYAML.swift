import Foundation

/// Clash 订阅所需的 YAML 子集值。
enum ClashYAMLValue {
    case null
    case scalar(String)
    case mapping([(key: String, value: ClashYAMLValue)])
    case sequence([ClashYAMLValue])

    var scalarValue: String? {
        if case .scalar(let value) = self { return value }
        return nil
    }

    var mappingValue: [String: ClashYAMLValue] {
        guard case .mapping(let pairs) = self else { return [:] }
        var result: [String: ClashYAMLValue] = [:]
        for pair in pairs { result[pair.key] = pair.value }
        return result
    }

    var sequenceValue: [ClashYAMLValue]? {
        if case .sequence(let values) = self { return values }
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
/// 支持块映射、块序列、单行流式 `{}`/`[]`、引号、注释与基础块标量。
/// 锚点、别名、合并键、标签、复杂键、多文档与多行流式/引号值明确拒绝；
/// 不引入第三方依赖，也不尝试覆盖完整 YAML 规范。错误不包含订阅原文或密码。
struct ClashYAMLParser {
    private struct Line {
        let indent: Int
        let text: String
    }

    private let lines: [Line]
    private var index = 0

    static func parse(_ source: String) throws -> ClashYAMLValue {
        var parser = try ClashYAMLParser(source: source)
        return try parser.parseDocument()
    }

    private init(source: String) throws {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        lines = try normalized.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            let prefix = raw.prefix { $0 == " " || $0 == "\t" }
            guard !prefix.contains("\t") else {
                throw ClashYAMLError.invalidStructure("不支持制表符缩进。")
            }
            return Line(indent: prefix.count, text: String(raw.dropFirst(prefix.count)))
        }
    }

    private mutating func parseDocument() throws -> ClashYAMLValue {
        skipIgnorable()
        guard index < lines.count else { return .null }
        let value = try parseValue(minIndent: 0)
        skipIgnorable()
        guard index == lines.count else {
            throw ClashYAMLError.invalidStructure("存在未消费的内容、异常缩进或多个文档。")
        }
        return value
    }

    private mutating func parseValue(minIndent: Int) throws -> ClashYAMLValue {
        skipIgnorable()
        guard index < lines.count, lines[index].indent >= minIndent else { return .null }
        let line = lines[index]
        let text = ClashYAMLSyntax.stripComment(line.text)
        try ClashYAMLSyntax.validateNodeStart(text)
        if isSequenceLine(text) { return try parseSequence(indent: line.indent) }
        if splitKeyValue(text) != nil { return try parseMapping(indent: line.indent) }
        index += 1
        return try parseInlineScalar(text, parentIndent: line.indent)
    }

    private mutating func parseMapping(indent: Int) throws -> ClashYAMLValue {
        var pairs: [(key: String, value: ClashYAMLValue)] = []
        while true {
            skipIgnorable()
            guard index < lines.count, lines[index].indent == indent,
                  !isSequenceLine(ClashYAMLSyntax.stripComment(lines[index].text)) else { break }
            let text = ClashYAMLSyntax.stripComment(lines[index].text)
            try ClashYAMLSyntax.validateNodeStart(text)
            guard let (rawKey, rawValue) = splitKeyValue(text) else {
                throw ClashYAMLError.invalidStructure("块映射缺少键值分隔符。")
            }
            index += 1
            let key = try parseKey(rawKey)
            let value = try parseMappingValue(rawValue, parentIndent: indent)
            try ClashYAMLSyntax.append(key: key, value: value, to: &pairs)
        }
        return .mapping(pairs)
    }

    private mutating func parseSequence(indent: Int) throws -> ClashYAMLValue {
        var items: [ClashYAMLValue] = []
        while true {
            skipIgnorable()
            guard index < lines.count, lines[index].indent == indent else { break }
            let text = ClashYAMLSyntax.stripComment(lines[index].text)
            guard isSequenceLine(text) else { break }
            let content = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
            index += 1
            try ClashYAMLSyntax.validateNodeStart(content)
            if content.isEmpty {
                items.append(try parseNestedNode(parentIndent: indent))
            } else if isBlockScalarHeader(content) {
                // 序列项标量的内容从短横线后的列开始。
                items.append(try parseBlockScalar(header: content, parentIndent: indent))
            } else if splitKeyValue(content) != nil {
                items.append(try parseSequenceMappingItem(firstLine: content, sequenceIndent: indent))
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
            throw ClashYAMLError.invalidStructure("序列映射项缺少键值分隔符。")
        }
        var pairs: [(key: String, value: ClashYAMLValue)] = []
        let key = try parseKey(rawKey)
        // `- key:` 的映射键位于短横线后两列，不能把同级续行吞作嵌套值。
        let mappingIndent = sequenceIndent + 2
        let value = try parseMappingValue(rawValue, parentIndent: mappingIndent)
        try ClashYAMLSyntax.append(key: key, value: value, to: &pairs)
        skipIgnorable()
        if index < lines.count, lines[index].indent > sequenceIndent {
            guard lines[index].indent == mappingIndent,
                  !isSequenceLine(ClashYAMLSyntax.stripComment(lines[index].text)) else {
                throw ClashYAMLError.invalidStructure("序列映射项续行缩进不一致。")
            }
            let continuation = try parseMapping(indent: mappingIndent)
            if case .mapping(let extraPairs) = continuation {
                for pair in extraPairs {
                    try ClashYAMLSyntax.append(key: pair.key, value: pair.value, to: &pairs)
                }
            }
        }
        return .mapping(pairs)
    }

    private mutating func parseMappingValue(_ raw: String, parentIndent: Int) throws -> ClashYAMLValue {
        if raw.isEmpty { return try parseNestedNode(parentIndent: parentIndent) }
        if isBlockScalarHeader(raw) {
            return try parseBlockScalar(header: raw, parentIndent: parentIndent)
        }
        return try parseInline(raw)
    }

    private mutating func parseNestedNode(parentIndent: Int) throws -> ClashYAMLValue {
        skipIgnorable()
        guard index < lines.count, lines[index].indent > parentIndent else { return .null }
        return try parseValue(minIndent: lines[index].indent)
    }

    private mutating func parseInlineScalar(_ raw: String, parentIndent: Int) throws -> ClashYAMLValue {
        if isBlockScalarHeader(raw) {
            return try parseBlockScalar(header: raw, parentIndent: parentIndent)
        }
        return try parseInline(raw)
    }

    private func parseInline(_ raw: String) throws -> ClashYAMLValue {
        var parser = FlowParser(text: ClashYAMLSyntax.stripComment(raw))
        return try parser.parse()
    }

    private func parseKey(_ raw: String) throws -> String {
        let value = try parseInline(raw)
        guard case .scalar(let key) = value, !key.isEmpty else {
            throw ClashYAMLError.invalidStructure("不支持空键或复杂映射键。")
        }
        try ClashYAMLSyntax.validateKey(key)
        return key
    }

    private mutating func parseBlockScalar(header: String, parentIndent: Int) throws -> ClashYAMLValue {
        // 只支持基础 | / >。不静默忽略显式缩进、chomping 修饰符。
        guard header == "|" || header == ">" else {
            throw ClashYAMLError.invalidStructure("不支持块标量缩进或末尾换行修饰符。")
        }
        var collected: [String] = []
        var contentIndent: Int?
        while index < lines.count {
            let line = lines[index]
            if line.text.trimmingCharacters(in: .whitespaces).isEmpty {
                collected.append("")
                index += 1
                continue
            }
            guard line.indent > parentIndent else { break }
            let base = contentIndent ?? line.indent
            contentIndent = base
            guard line.indent >= base else {
                throw ClashYAMLError.invalidStructure("块标量内容缩进不一致。")
            }
            // 块标量是原文：其中的 #、&、*、<< 和引号均不是 YAML 结构。
            collected.append(String(repeating: " ", count: line.indent - base) + line.text)
            index += 1
        }
        while collected.last == "" { collected.removeLast() }
        return .scalar(collected.joined(separator: header == ">" ? " " : "\n"))
    }

    private func isBlockScalarHeader(_ raw: String) -> Bool {
        raw.hasPrefix("|") || raw.hasPrefix(">")
    }

    private func isSequenceLine(_ text: String) -> Bool {
        text == "-" || text.hasPrefix("- ")
    }

    private mutating func skipIgnorable() {
        while index < lines.count {
            let text = lines[index].text.trimmingCharacters(in: .whitespaces)
            guard text.isEmpty || text.hasPrefix("#") else { break }
            index += 1
        }
    }

    private func splitKeyValue(_ text: String) -> (String, String)? {
        var quote: Character?
        var depth = 0
        let characters = Array(text)
        var position = 0
        while position < characters.count {
            let character = characters[position]
            if let active = quote {
                if active == "\"", character == "\\" { position += 2; continue }
                if character == active {
                    if active == "'", position + 1 < characters.count, characters[position + 1] == "'" {
                        position += 2
                        continue
                    }
                    quote = nil
                }
            } else {
                switch character {
                case let quoteCharacter where position == 0 && (quoteCharacter == "'" || quoteCharacter == "\""):
                    quote = quoteCharacter
                case "{", "[": depth += 1
                case "}", "]": depth -= 1
                case ":" where depth == 0:
                    if position + 1 == characters.count || characters[position + 1].isWhitespace {
                        return (
                            String(characters[..<position]).trimmingCharacters(in: .whitespaces),
                            String(characters[(position + 1)...]).trimmingCharacters(in: .whitespaces)
                        )
                    }
                default: break
                }
            }
            position += 1
        }
        return nil
    }
}

private enum ClashYAMLSyntax {
    static func validateNodeStart(_ text: String) throws {
        guard let first = text.first else { return }
        if first == "&" || first == "*" {
            throw ClashYAMLError.invalidStructure("不支持 YAML 锚点或别名。")
        }
        if first == "!" {
            throw ClashYAMLError.invalidStructure("不支持 YAML 标签。")
        }
        if first == "?", text.count == 1 || text.dropFirst().first?.isWhitespace == true {
            throw ClashYAMLError.invalidStructure("不支持 YAML 复杂键。")
        }
        if first == "%" || text == "---" || text == "..." || text.hasPrefix("--- ") || text.hasPrefix("... ") {
            throw ClashYAMLError.invalidStructure("不支持 YAML 指令或文档标记。")
        }
    }

    static func validateKey(_ key: String) throws {
        guard key != "<<" else {
            throw ClashYAMLError.invalidStructure("不支持 YAML 合并键（<<）。")
        }
    }

    static func append(
        key: String,
        value: ClashYAMLValue,
        to pairs: inout [(key: String, value: ClashYAMLValue)]
    ) throws {
        try validateKey(key)
        guard !pairs.contains(where: { $0.key == key }) else {
            throw ClashYAMLError.invalidStructure("映射包含重复键。")
        }
        pairs.append((key, value))
    }

    /// 引号只在节点起点开启；普通值内部的撇号、URL 的 #fragment 不影响注释识别。
    static func stripComment(_ text: String) -> String {
        let characters = Array(text)
        var quote: Character?
        var nodeStart = true
        var depth = 0
        var position = 0
        while position < characters.count {
            let character = characters[position]
            if let active = quote {
                if active == "\"", character == "\\" { position += 2; continue }
                if character == active {
                    if active == "'", position + 1 < characters.count, characters[position + 1] == "'" {
                        position += 2
                        continue
                    }
                    quote = nil
                }
            } else if character == "#", position == 0 || characters[position - 1].isWhitespace {
                return String(characters[..<position]).trimmingCharacters(in: .whitespaces)
            } else if nodeStart, character == "'" || character == "\"" {
                quote = character
                nodeStart = false
            } else if (character == "{" || character == "["), nodeStart || depth > 0 {
                depth += 1
                nodeStart = true
            } else if (character == "}" || character == "]"), depth > 0 {
                depth -= 1
                nodeStart = false
            } else if character == ",", depth > 0 {
                nodeStart = true
            } else if character == ":", depth > 0 || position + 1 == characters.count || characters[position + 1].isWhitespace {
                nodeStart = true
            } else if !character.isWhitespace {
                nodeStart = false
            }
            position += 1
        }
        return text.trimmingCharacters(in: .whitespaces)
    }
}

private struct FlowParser {
    private let characters: [Character]
    private var position = 0

    init(text: String) { characters = Array(text) }

    mutating func parse() throws -> ClashYAMLValue {
        skipWhitespace()
        if position == characters.count { return .null }
        let value = try parseValue(inFlow: false)
        skipWhitespace()
        guard position == characters.count else {
            throw ClashYAMLError.invalidStructure("行内值后存在额外内容。")
        }
        return value
    }

    private mutating func parseValue(inFlow: Bool) throws -> ClashYAMLValue {
        skipWhitespace()
        guard let first = peek() else {
            throw ClashYAMLError.invalidStructure("流式结构未闭合或缺少值。")
        }
        try ClashYAMLSyntax.validateNodeStart(String(characters[position...]))
        switch first {
        case "{": return try parseMapping()
        case "[": return try parseSequence()
        case "\"", "'": return .scalar(try parseQuoted(quote: first))
        case "}", "]", ",", "@", "`", "|", ">":
            throw ClashYAMLError.invalidStructure("行内值包含不支持的结构指示符。")
        case "-" where position + 1 == characters.count || characters[position + 1].isWhitespace:
            throw ClashYAMLError.invalidStructure("不支持紧凑嵌套块序列。")
        default: return .scalar(try parsePlain(inFlow: inFlow))
        }
    }

    private mutating func parseMapping() throws -> ClashYAMLValue {
        try expect("{")
        var pairs: [(key: String, value: ClashYAMLValue)] = []
        skipWhitespace()
        if peek() == "}" { position += 1; return .mapping(pairs) }
        while true {
            let key = try parseKey()
            try expect(":")
            skipWhitespace()
            let value: ClashYAMLValue
            if peek() == "," || peek() == "}" { value = .null }
            else { value = try parseValue(inFlow: true) }
            try ClashYAMLSyntax.append(key: key, value: value, to: &pairs)
            skipWhitespace()
            if peek() == "}" { position += 1; return .mapping(pairs) }
            try expect(",")
            skipWhitespace()
            if peek() == "}" { position += 1; return .mapping(pairs) }
        }
    }

    private mutating func parseSequence() throws -> ClashYAMLValue {
        try expect("[")
        var items: [ClashYAMLValue] = []
        skipWhitespace()
        if peek() == "]" { position += 1; return .sequence(items) }
        while true {
            items.append(try parseValue(inFlow: true))
            skipWhitespace()
            if peek() == "]" { position += 1; return .sequence(items) }
            try expect(",")
            skipWhitespace()
            if peek() == "]" { position += 1; return .sequence(items) }
        }
    }

    private mutating func parseKey() throws -> String {
        skipWhitespace()
        guard let first = peek() else {
            throw ClashYAMLError.invalidStructure("流式映射缺少键。")
        }
        try ClashYAMLSyntax.validateNodeStart(String(characters[position...]))
        let key: String
        if first == "\"" || first == "'" {
            key = try parseQuoted(quote: first)
        } else {
            let start = position
            while let character = peek(), character != ":" {
                guard !Set<Character>(["{", "[", "}", "]", ","]).contains(character) else {
                    throw ClashYAMLError.invalidStructure("不支持复杂流式键或缺少冒号。")
                }
                position += 1
            }
            key = String(characters[start..<position]).trimmingCharacters(in: .whitespaces)
        }
        guard !key.isEmpty else { throw ClashYAMLError.invalidStructure("不支持空映射键。") }
        try ClashYAMLSyntax.validateKey(key)
        return key
    }

    private mutating func parseQuoted(quote: Character) throws -> String {
        try expect(quote)
        var result = ""
        while let character = peek() {
            position += 1
            if character == quote {
                if quote == "'", peek() == "'" {
                    result.append("'")
                    position += 1
                    continue
                }
                return result
            }
            if quote == "\"", character == "\\" {
                guard let escaped = peek() else {
                    throw ClashYAMLError.invalidStructure("引号值转义未完成。")
                }
                position += 1
                switch escaped {
                case "0": result.append("\0")
                case "a": result.append("\u{7}")
                case "b": result.append("\u{8}")
                case "t", "\t": result.append("\t")
                case "n": result.append("\n")
                case "v": result.append("\u{B}")
                case "f": result.append("\u{C}")
                case "r": result.append("\r")
                case "e": result.append("\u{1B}")
                case " ": result.append(" ")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "/": result.append("/")
                case "N": result.append("\u{85}")
                case "_": result.append("\u{A0}")
                case "L": result.append("\u{2028}")
                case "P": result.append("\u{2029}")
                case "x", "u", "U":
                    let count = escaped == "x" ? 2 : (escaped == "u" ? 4 : 8)
                    guard position + count <= characters.count else {
                        throw ClashYAMLError.invalidStructure("Unicode 转义未完成。")
                    }
                    let hex = String(characters[position..<(position + count)])
                    guard hex.allSatisfy({ $0.isHexDigit }),
                          let code = UInt32(hex, radix: 16), let scalar = UnicodeScalar(code) else {
                        throw ClashYAMLError.invalidStructure("Unicode 转义无效。")
                    }
                    result.append(Character(scalar))
                    position += count
                default: throw ClashYAMLError.invalidStructure("不支持或无效的双引号转义。")
                }
            } else {
                result.append(character)
            }
        }
        throw ClashYAMLError.invalidStructure("引号未闭合；不支持多行引号值。")
    }

    private mutating func parsePlain(inFlow: Bool) throws -> String {
        let start = position
        while let character = peek() {
            if inFlow, Set<Character>([",", "}", "]"]).contains(character) { break }
            if inFlow, character == "{" || character == "[" {
                throw ClashYAMLError.invalidStructure("流式普通值包含结构指示符。")
            }
            if character == ":", position + 1 == characters.count || characters[position + 1].isWhitespace {
                throw ClashYAMLError.invalidStructure("普通值中存在未加引号的键值分隔符。")
            }
            position += 1
        }
        let value = String(characters[start..<position]).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { throw ClashYAMLError.invalidStructure("流式结构缺少值。") }
        return value
    }

    private mutating func skipWhitespace() {
        while let character = peek(), character.isWhitespace { position += 1 }
    }

    private func peek() -> Character? {
        position < characters.count ? characters[position] : nil
    }

    private mutating func expect(_ character: Character) throws {
        skipWhitespace()
        guard peek() == character else {
            throw ClashYAMLError.invalidStructure("流式结构缺少分隔符或未闭合。")
        }
        position += 1
    }
}
