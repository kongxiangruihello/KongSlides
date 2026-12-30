import AppKit
import SwiftUI

enum CodeLanguage: String, CaseIterable, Identifiable {
    case auto
    case python
    case c
    case java
    case swift
    case javascript
    case sql
    case shell

    var id: Self { self }

    var title: String {
        switch self {
        case .auto: return "自动识别"
        case .python: return "Python"
        case .c: return "C / C++"
        case .java: return "Java"
        case .swift: return "Swift"
        case .javascript: return "JS / TS"
        case .sql: return "SQL"
        case .shell: return "Shell"
        }
    }

    static func detect(_ code: String) -> Self {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = trimmed.uppercased()
        if trimmed.hasPrefix("#!/") || trimmed.contains("echo ") || trimmed.contains("export ") {
            return .shell
        }
        if trimmed.contains("#include") || trimmed.contains("std::") || trimmed.contains("printf(") || trimmed.contains("cout <<") {
            return .c
        }
        if trimmed.contains("func ") && (trimmed.contains("let ") || trimmed.contains("var ") || trimmed.contains("guard ")) {
            return .swift
        }
        if trimmed.contains("public class ") || trimmed.contains("System.out.") || trimmed.contains("public static void main") {
            return .java
        }
        if (upper.contains("SELECT ") && upper.contains("FROM ")) || upper.hasPrefix("CREATE TABLE") || upper.hasPrefix("INSERT INTO") {
            return .sql
        }
        if trimmed.contains("const ") || trimmed.contains("=>") || trimmed.contains("console.log") || trimmed.contains("function ") {
            return .javascript
        }
        return .python
    }

    var keywords: Set<String> {
        switch self {
        case .auto, .python:
            return ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "not", "and", "or",
                    "import", "from", "as", "with", "try", "except", "finally", "raise", "yield", "lambda",
                    "pass", "break", "continue", "True", "False", "None", "async", "await", "global", "nonlocal"]
        case .c:
            return ["int", "long", "short", "char", "float", "double", "void", "bool", "auto", "const", "static",
                    "struct", "class", "enum", "typedef", "using", "namespace", "template", "typename", "public",
                    "private", "protected", "virtual", "override", "return", "if", "else", "for", "while", "do",
                    "switch", "case", "default", "break", "continue", "new", "delete", "nullptr", "true", "false",
                    "#include", "#define", "#ifdef", "#ifndef", "#endif", "#pragma"]
        case .java:
            return ["public", "private", "protected", "class", "interface", "enum", "record", "extends", "implements",
                    "static", "final", "void", "int", "long", "double", "float", "boolean", "char", "byte", "short",
                    "return", "if", "else", "for", "while", "do", "switch", "case", "break", "continue", "new",
                    "try", "catch", "finally", "throw", "throws", "import", "package", "this", "super", "null", "true", "false"]
        case .swift:
            return ["func", "let", "var", "struct", "class", "enum", "protocol", "extension", "import", "return",
                    "if", "else", "guard", "for", "in", "while", "switch", "case", "default", "break", "continue",
                    "private", "fileprivate", "internal", "public", "open", "static", "mutating", "throws", "try",
                    "async", "await", "init", "deinit", "self", "Self", "nil", "true", "false", "where", "some", "any"]
        case .javascript:
            return ["function", "const", "let", "var", "return", "if", "else", "for", "while", "do", "switch",
                    "case", "default", "break", "continue", "class", "extends", "new", "this", "super", "import",
                    "export", "from", "async", "await", "try", "catch", "finally", "throw", "typeof", "instanceof",
                    "interface", "type", "true", "false", "null", "undefined", "of", "in"]
        case .sql:
            return ["SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER", "OUTER", "ON", "GROUP", "BY",
                    "HAVING", "ORDER", "ASC", "DESC", "LIMIT", "OFFSET", "INSERT", "INTO", "VALUES", "UPDATE",
                    "SET", "DELETE", "CREATE", "TABLE", "INDEX", "VIEW", "DROP", "ALTER", "PRIMARY", "KEY",
                    "FOREIGN", "REFERENCES", "NOT", "NULL", "AND", "OR", "IN", "EXISTS", "AS", "DISTINCT", "UNION", "CASE", "WHEN", "THEN", "ELSE", "END"]
        case .shell:
            return ["if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "case", "esac",
                    "function", "return", "exit", "export", "local", "readonly", "set", "unset", "echo", "cd", "pwd"]
        }
    }

    var builtins: Set<String> {
        switch self {
        case .auto, .python:
            return ["len", "range", "print", "list", "dict", "set", "tuple", "int", "float", "str", "bool",
                    "enumerate", "zip", "map", "filter", "sum", "min", "max", "sorted", "abs", "self", "np", "pd", "plt"]
        case .c:
            return ["size_t", "uint32_t", "uint64_t", "int32_t", "int64_t", "vector", "string", "map", "set",
                    "pair", "printf", "scanf", "malloc", "free", "std", "cout", "cin", "endl"]
        case .java:
            return ["String", "Integer", "Double", "Boolean", "List", "ArrayList", "Map", "HashMap", "Set",
                    "Optional", "Stream", "System", "Math", "Object"]
        case .swift:
            return ["Int", "Double", "Float", "String", "Bool", "Array", "Dictionary", "Set", "UUID", "URL",
                    "Data", "CGFloat", "CGPoint", "CGRect", "CGSize", "View", "Text", "Button", "print"]
        case .javascript:
            return ["Array", "Object", "String", "Number", "Boolean", "Promise", "Map", "Set", "Math", "JSON",
                    "Date", "console", "window", "document", "Record", "Partial"]
        case .sql:
            return ["COUNT", "SUM", "AVG", "MIN", "MAX", "COALESCE", "CAST", "INT", "INTEGER", "TEXT", "VARCHAR",
                    " REAL", "FLOAT", "NUMERIC", "BOOLEAN", "DATE", "TIMESTAMP"]
        case .shell:
            return ["grep", "awk", "sed", "find", "xargs", "curl", "git", "tar", "mkdir", "rm", "cp", "mv", "cat"]
        }
    }
}

enum CodeTheme: String, CaseIterable, Identifiable {
    case chalkboardDark
    case paperLight

    var id: Self { self }

    var title: String {
        switch self {
        case .chalkboardDark: return "深色投影"
        case .paperLight: return "浅色讲义"
        }
    }

    var background: String { self == .chalkboardDark ? "1B202C" : "F6F8FC" }
    var border: String { self == .chalkboardDark ? "323B4F" : "D5DCE8" }
    var plain: String { self == .chalkboardDark ? "E6ECF5" : "1F2430" }
    var keyword: String { self == .chalkboardDark ? "C792EA" : "8B2EA8" }
    var typeColor: String { self == .chalkboardDark ? "82AAFF" : "0B6E99" }
    var string: String { self == .chalkboardDark ? "C3E88D" : "B33A2B" }
    var number: String { self == .chalkboardDark ? "F78C6C" : "175CD3" }
    var comment: String { self == .chalkboardDark ? "7F8CA6" : "6E788C" }
    var lineNumber: String { self == .chalkboardDark ? "5C677D" : "9AA4B6" }
}

enum AcademicCodeBlock {
    private struct TokenStyle: Equatable {
        var color: String
        var bold: Bool = false
        var italic: Bool = false
    }

    static func highlight(
        _ rawCode: String,
        language: CodeLanguage = .auto,
        theme: CodeTheme = .chalkboardDark,
        lineNumbers: Bool = true,
        fontSize: Double = 18
    ) -> (text: String, runs: [SlideTextRun]) {
        let cleaned = rawCode
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        let source = cleaned.isEmpty ? "# 在此输入课堂示例代码" : cleaned
        let resolved = language == .auto ? CodeLanguage.detect(source) : language
        let lines = source.components(separatedBy: "\n")
        let digits = max(2, String(lines.count).count)

        var output = ""
        var styledPieces: [(length: Int, style: TokenStyle)] = []
        var inBlockComment = false

        func emit(_ piece: String, _ style: TokenStyle) {
            let len = piece.utf16.count
            guard len > 0 else { return }
            output += piece
            if let last = styledPieces.indices.last, styledPieces[last].style == style {
                styledPieces[last].length += len
            } else {
                styledPieces.append((len, style))
            }
        }

        let plainStyle = TokenStyle(color: theme.plain)
        let commentStyle = TokenStyle(color: theme.comment, italic: true)
        let stringStyle = TokenStyle(color: theme.string)
        let numberStyle = TokenStyle(color: theme.number)
        let keywordStyle = TokenStyle(color: theme.keyword, bold: true)
        let typeStyle = TokenStyle(color: theme.typeColor)
        let lineNumStyle = TokenStyle(color: theme.lineNumber)

        let supportsSlashComments = [.c, .java, .swift, .javascript].contains(resolved)
        let supportsHashComments = [.python, .shell, .c].contains(resolved)
        let supportsSQLComments = resolved == .sql

        for (lineIdx, line) in lines.enumerated() {
            if lineIdx > 0 {
                emit("\n", plainStyle)
            }
            if lineNumbers {
                let numStr = String(lineIdx + 1)
                let pad = String(repeating: " ", count: max(0, digits - numStr.count))
                emit("\(pad)\(numStr)  ", lineNumStyle)
            }

            let chars = Array(line)
            var i = 0
            while i < chars.count {
                if inBlockComment {
                    if i + 1 < chars.count && chars[i] == "*" && chars[i + 1] == "/" {
                        emit("*/", commentStyle)
                        i += 2
                        inBlockComment = false
                    } else {
                        emit(String(chars[i]), commentStyle)
                        i += 1
                    }
                    continue
                }

                if supportsSlashComments && i + 1 < chars.count && chars[i] == "/" && chars[i + 1] == "/" {
                    emit(String(chars[i...]), commentStyle)
                    break
                }
                if (supportsSlashComments || supportsSQLComments) && i + 1 < chars.count && chars[i] == "/" && chars[i + 1] == "*" {
                    inBlockComment = true
                    emit("/*", commentStyle)
                    i += 2
                    continue
                }
                if supportsSQLComments && i + 1 < chars.count && chars[i] == "-" && chars[i + 1] == "-" {
                    emit(String(chars[i...]), commentStyle)
                    break
                }
                if supportsHashComments && chars[i] == "#" {
                    if resolved == .c {
                        var j = i + 1
                        while j < chars.count && (chars[j].isLetter || chars[j] == "_") { j += 1 }
                        let directive = String(chars[i..<j])
                        emit(directive, keywordStyle)
                        i = j
                        continue
                    } else {
                        emit(String(chars[i...]), commentStyle)
                        break
                    }
                }

                let ch = chars[i]
                if ch == "\"" || ch == "'" || (resolved == .javascript && ch == "`") {
                    let quote = ch
                    var j = i + 1
                    while j < chars.count {
                        if chars[j] == "\\" && j + 1 < chars.count {
                            j += 2
                            continue
                        }
                        if chars[j] == quote {
                            j += 1
                            break
                        }
                        j += 1
                    }
                    emit(String(chars[i..<j]), stringStyle)
                    i = j
                    continue
                }

                if ch.isNumber {
                    var j = i + 1
                    while j < chars.count && (chars[j].isNumber || chars[j] == "." || chars[j] == "_" ||
                                              chars[j] == "x" || chars[j] == "X" ||
                                              ("a"..."f").contains(chars[j]) || ("A"..."F").contains(chars[j])) {
                        j += 1
                    }
                    emit(String(chars[i..<j]), numberStyle)
                    i = j
                    continue
                }

                if ch.isLetter || ch == "_" || ch == "@" {
                    var j = i + 1
                    while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") {
                        j += 1
                    }
                    let word = String(chars[i..<j])
                    let lookup = resolved == .sql ? word.uppercased() : word
                    if ch == "@" || resolved.keywords.contains(lookup) {
                        emit(word, keywordStyle)
                    } else if resolved.builtins.contains(lookup) || (ch.isUppercase && word.count > 1 && resolved != .sql) {
                        emit(word, typeStyle)
                    } else {
                        emit(word, plainStyle)
                    }
                    i = j
                    continue
                }

                emit(String(ch), plainStyle)
                i += 1
            }
        }

        let clampedSize = min(200, max(8, fontSize))
        var runs: [SlideTextRun] = []
        var cursor = 0
        for piece in styledPieces {
            if piece.style != plainStyle {
                let charStyle = piece.style.italic ? SlideCharacterStyle(italic: true) : nil
                runs.append(SlideTextRun(
                    start: cursor,
                    length: piece.length,
                    size: clampedSize,
                    bold: piece.style.bold,
                    color: piece.style.color,
                    fontName: "Menlo",
                    baseline: 0,
                    characterStyle: charStyle
                ))
            }
            cursor += piece.length
        }
        return (output, runs)
    }

    static func makeObject(
        code: String,
        language: CodeLanguage = .auto,
        theme: CodeTheme = .chalkboardDark,
        lineNumbers: Bool = true,
        fontSize: Double = 18,
        canvas: SlideCanvas = .widescreen
    ) -> SlideObject {
        let clampedSize = min(48, max(10, fontSize))
        let highlighted = highlight(code, language: language, theme: theme, lineNumbers: lineNumbers, fontSize: clampedSize)
        let lines = highlighted.text.components(separatedBy: "\n")
        let maxChars = max(16, lines.map(\.count).max() ?? 24)
        let charAdvance = clampedSize * 0.62
        let estimatedWidth = min(Double(canvas.width) - 96, max(380, Double(maxChars) * charAdvance + 48))
        let lineAdvance = clampedSize * 1.38
        let estimatedHeight = min(Double(canvas.height) - 88, max(104, Double(lines.count) * lineAdvance + 38))
        let resolved = language == .auto ? CodeLanguage.detect(code) : language

        let layout = SlideTextLayout(
            fontName: "Menlo",
            insets: .init(left: 18, top: 16, right: 18, bottom: 16),
            paragraphs: lines.map { _ in SlideParagraph(alignment: .left, lineMultiple: 1.24) },
            anchor: "t",
            westernFont: "Menlo",
            autoFit: .shrink
        )
        return SlideObject(
            kind: .rectangle,
            x: max(24, (Double(canvas.width) - estimatedWidth) / 2),
            y: max(24, (Double(canvas.height) - estimatedHeight) / 2),
            width: estimatedWidth,
            height: estimatedHeight,
            text: highlighted.text,
            fontSize: clampedSize,
            bold: false,
            color: theme.background,
            textLayout: layout,
            textRuns: highlighted.runs.isEmpty ? nil : highlighted.runs,
            objectName: "代码 · \(resolved.title)",
            presetShape: "roundRect",
            outline: ImportedBorder(color: theme.border, width: 1.4),
            hasShapeText: true,
            shapeTextColor: theme.plain,
            cornerRadius: 0.04
        )
    }
}

struct CodeBlockComposerSheet: View {
    let canvas: SlideCanvas
    let onInsert: (SlideObject) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var code = """
    def binary_search(nums: list[int], target: int) -> int:
        # 二分查找：时间复杂度 O(log n)
        left, right = 0, len(nums) - 1
        while left <= right:
            mid = (left + right) // 2
            if nums[mid] == target:
                return mid
            elif nums[mid] < target:
                left = mid + 1
            else:
                right = mid - 1
        return -1
    """
    @State private var language: CodeLanguage = .auto
    @State private var theme: CodeTheme = .chalkboardDark
    @State private var lineNumbers = true
    @State private var fontSize = 18.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("插入语法高亮代码块").font(.title3.bold())
            Text("生成原生可编辑矢量代码卡片，导出 PPTX 与 PDF 后仍保持高清矢量文字与配色。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Picker("语言", selection: $language) {
                    ForEach(CodeLanguage.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .frame(width: 170)

                Picker("主题", selection: $theme) {
                    ForEach(CodeTheme.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 190)

                Toggle("显示行号", isOn: $lineNumbers)

                Stepper("字号 \(Int(fontSize))", value: $fontSize, in: 12...34, step: 2)
                    .monospacedDigit()
            }

            TextEditor(text: $code)
                .font(.system(size: 13, design: .monospaced))
                .frame(minHeight: 210)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))

            HStack {
                let detected = language == .auto ? CodeLanguage.detect(code) : language
                Text("当前语法：\(detected.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("插入到当前页") {
                    let object = AcademicCodeBlock.makeObject(
                        code: code,
                        language: language,
                        theme: theme,
                        lineNumbers: lineNumbers,
                        fontSize: fontSize,
                        canvas: canvas
                    )
                    onInsert(object)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 640, height: 420)
    }
}

enum AcademicSymbolCatalog {
    struct Category: Identifiable {
        let title: String
        let symbols: [String]
        var id: String { title }
    }

    static let categories: [Category] = [
        .init(title: "希腊字母", symbols: [
            "α", "β", "γ", "δ", "ε", "θ", "λ", "μ", "π", "ρ",
            "σ", "τ", "φ", "ω", "Δ", "Θ", "Λ", "Σ", "Φ", "Ω"
        ]),
        .init(title: "微积分与代数", symbols: [
            "∑", "∏", "∫", "∬", "∂", "∇", "√", "∞", "≈", "≠",
            "≤", "≥", "±", "×", "÷", "·", "∝", "≡", "⊕", "⊗"
        ]),
        .init(title: "集合与逻辑", symbols: [
            "∈", "∉", "⊂", "⊆", "∪", "∩", "∅", "∀", "∃", "¬",
            "∧", "∨", "⇒", "⇔", "→", "↔", "ℝ", "ℤ", "ℕ", "ℂ"
        ])
    ]

    static let quickExpressions: [(label: String, text: String, baseline: Double)] = [
        ("上标 ²", "2", 0.3),
        ("上标 ⁿ", "n", 0.3),
        ("上标 ⁻¹", "-1", 0.3),
        ("下标 ᵢ", "i", -0.25),
        ("下标 ₙ", "n", -0.25),
        ("下标 ₀", "0", -0.25),
        ("O(n log n)", "O(n log n)", 0),
        ("x̄ (均值)", "x\u{0304}", 0)
    ]
}

struct AcademicSymbolPopover: View {
    let insertSymbol: (String, Double) -> Void
    let toggleSuperscript: () -> Void
    let toggleSubscript: () -> Void
    let canToggleBaseline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("学术符号与上下标").font(.headline)
                Spacer()
                Button("上标 ⌃⌘=") { toggleSuperscript() }
                    .controlSize(.small)
                    .disabled(!canToggleBaseline)
                Button("下标 ⌃⌘-") { toggleSubscript() }
                    .controlSize(.small)
                    .disabled(!canToggleBaseline)
            }

            ForEach(AcademicSymbolCatalog.categories) { category in
                VStack(alignment: .leading, spacing: 4) {
                    Text(category.title).font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 4), count: 10), spacing: 4) {
                        ForEach(category.symbols, id: \.self) { symbol in
                            Button {
                                insertSymbol(symbol, 0)
                            } label: {
                                Text(symbol)
                                    .font(.system(size: 15))
                                    .frame(width: 28, height: 26)
                                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            }
                            .buttonStyle(.plain)
                            .help("插入 \(symbol)")
                        }
                    }
                }
            }

            Divider()

            Text("快捷角标与表达式").font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(Array(AcademicSymbolCatalog.quickExpressions.enumerated()), id: \.offset) { _, item in
                    Button(item.label) {
                        insertSymbol(item.text, item.baseline)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(width: 344)
    }
}
