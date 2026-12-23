import SwiftUI

/// The formatting AI answers use: headings, lists, code, tables and quotes.
enum Block: Equatable {
    case paragraph(String)
    case heading(Int, String)
    case code(language: String, String)
    case item(depth: Int, mark: String, String)
    case quote(String)
    case table([[String]])
    case rule

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var words: [String] = []
        func close() {
            if !words.isEmpty { blocks.append(.paragraph(words.joined(separator: "\n"))) }
            words = []
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var at = 0
        while at < lines.count {
            let line = lines[at]
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let bare = line.trimmingCharacters(in: .whitespaces)
            at += 1

            if let fence = ["```", "~~~"].first(where: { bare.hasPrefix($0) }) {
                close()
                let length = bare.prefix { $0 == fence.first }.count
                let language = bare.dropFirst(length).trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
                var code: [String] = []
                // While the answer is still coming in, the end is missing. Then everything so far is code.
                while at < lines.count {
                    let next = lines[at].trimmingCharacters(in: .whitespaces)
                    at += 1
                    if next.count >= length, next.allSatisfy({ $0 == fence.first }) { break }
                    code.append(String(lines[at - 1].dropFirst(min(indent, lines[at - 1].prefix { $0 == " " }.count))))
                }
                blocks.append(.code(language: language, code.joined(separator: "\n")))
            } else if bare.isEmpty {
                close()
            } else if let level = heading(bare) {
                close()
                blocks.append(.heading(level, bare.dropFirst(level).trimmingCharacters(in: CharacterSet(charactersIn: "# "))))
            } else if isRule(bare) {
                close()
                blocks.append(.rule)
            } else if bare.hasPrefix(">") {
                close()
                var quote = [bare]
                while at < lines.count, lines[at].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    quote.append(lines[at].trimmingCharacters(in: .whitespaces))
                    at += 1
                }
                blocks.append(.quote(quote.map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")))
            } else if bare.contains("|"), at < lines.count, isTableLine(lines[at]) {
                close()
                var rows = [cells(bare)]
                at += 1
                while at < lines.count, lines[at].contains("|"), !lines[at].trimmingCharacters(in: .whitespaces).isEmpty {
                    rows.append(cells(lines[at].trimmingCharacters(in: .whitespaces)))
                    at += 1
                }
                let width = rows[0].count
                blocks.append(.table(rows.map { Array(($0 + Array(repeating: "", count: width)).prefix(width)) }))
            } else if let (mark, rest) = item(bare) {
                close()
                blocks.append(.item(depth: min(indent / 2, 5), mark: mark, rest))
            } else if indent >= 2, words.isEmpty, case let .item(depth, mark, before)? = blocks.last, at >= 2, !lines[at - 2].trimmingCharacters(in: .whitespaces).isEmpty {
                // A list item that goes on in the next line.
                blocks[blocks.count - 1] = .item(depth: depth, mark: mark, before + "\n" + bare)
            } else {
                words.append(bare)
            }
        }
        close()
        return blocks
    }

    private static func heading(_ line: String) -> Int? {
        let level = line.prefix { $0 == "#" }.count
        return (1...6).contains(level) && line.dropFirst(level).first == " " ? level : nil
    }

    private static func isRule(_ line: String) -> Bool {
        let signs = line.filter { $0 != " " }
        guard signs.count >= 3, let first = signs.first, "-*_".contains(first) else { return false }
        return signs.allSatisfy { $0 == first }
    }

    private static func item(_ line: String) -> (String, String)? {
        if let first = line.first, "-*+•".contains(first), line.dropFirst().first == " " {
            let rest = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("[ ] ") { return ("☐", String(rest.dropFirst(4))) }
            if rest.lowercased().hasPrefix("[x] ") { return ("☑", String(rest.dropFirst(4))) }
            return ("•", rest)
        }
        let number = line.prefix { $0.isASCII && $0.isNumber }
        let after = line.dropFirst(number.count)
        guard !number.isEmpty, number.count < 5, let sign = after.first, ".)".contains(sign), after.dropFirst().first == " " else { return nil }
        return ("\(number).", after.dropFirst(2).trimmingCharacters(in: .whitespaces))
    }

    private static func isTableLine(_ line: String) -> Bool {
        let bare = line.trimmingCharacters(in: .whitespaces)
        return bare.contains("|") && bare.contains("-") && bare.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var text = line
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|"), !text.hasSuffix("\\|") { text.removeLast() }
        return text.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    /// Bold, italic, links and `code` within a line.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in result.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                result[run.range].font = .system(.callout, design: .monospaced)
                result[run.range].foregroundColor = Theme.codeText
            }
            if let link = run.link {
                // Only real web and mail links open. Paths on the Pi are just text here.
                if ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                    result[run.range].foregroundColor = Theme.link
                    result[run.range].underlineStyle = Text.LineStyle.single
                } else {
                    result[run.range].link = nil
                    result[run.range].foregroundColor = Theme.codeText
                }
            }
        }
        return result
    }
}

/// Drawn again only when its text changes.
struct MarkdownView: View, Equatable {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach(Array(Block.parse(text).enumerated()), id: \.offset) { BlockView(block: $0.element).equatable() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View, Equatable {
    let block: Block
    @Environment(\.letters) private var letters

    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block }

    var body: some View {
        switch block {
        case let .paragraph(text): words(text)
        case let .heading(level, text):
            Text(Block.inline(text))
                .font(.system(level == 1 ? .title2 : level == 2 ? .title3 : .headline, design: letters).weight(.semibold))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .padding(.top, level < 3 ? 6 : 2)
                .accessibilityAddTraits(.isHeader)
        case let .item(depth, mark, text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mark).font(.system(.body, design: letters)).foregroundStyle(Theme.soft).frame(minWidth: 16, alignment: .trailing)
                words(text)
            }
            .padding(.leading, CGFloat(depth) * 14)
        case let .quote(text):
            words(text)
                .foregroundStyle(Theme.soft)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(Theme.line).frame(width: 3) }
        case let .code(language, code): CodeBox(language: language, code: code)
        case let .table(rows): table(rows)
        case .rule: Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 4)
        }
    }

    private func words(_ text: String) -> some View {
        Text(Block.inline(text))
            .font(.system(.body, design: letters))
            .lineSpacing(5)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func table(_ rows: [[String]]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 9) {
                ForEach(Array(rows.enumerated()), id: \.offset) { place, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { cell in
                            Text(Block.inline(cell.element))
                                .font(.system(.subheadline, design: letters).weight(place == 0 ? .semibold : .regular))
                                .frame(maxWidth: 240, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if place < rows.count - 1 { Rectangle().fill(Theme.line).frame(height: 1).gridCellUnsizedAxes(.horizontal) }
                }
            }
            .padding(14)
        }
        .background(Theme.code, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.line, lineWidth: 1) }
    }
}

struct CodeBox: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(Theme.soft)
                Spacer()
                CopyButton(text: code)
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(Highlight.color(code, language: language))
                    .font(Theme.mono)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        .background(Theme.code, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.line, lineWidth: 1) }
    }
}

/// Simple colours for code: remarks, texts, numbers and the common words of most languages.
enum Highlight {
    private static let pattern: NSRegularExpression? = {
        let words = "as|async|await|break|case|catch|class|const|continue|def|default|del|do|done|echo|elif|else|enum|esac|except|export|extends|extension|false|fi|final|finally|fn|for|from|func|function|guard|if|impl|import|in|interface|is|lambda|let|match|mod|mut|new|nil|none|None|not|null|or|and|package|pass|private|protocol|pub|public|raise|return|self|static|struct|super|switch|then|this|throw|throws|true|True|False|try|type|typeof|undefined|use|var|void|where|while|with|yield"
        return try? NSRegularExpression(pattern: #"(//[^\n]*|/\*[\s\S]*?\*/|(?<![\w$&])#(?![0-9a-fA-F]{3,8}\b)[^\n]*)|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|[^`\\])*`)|\b(\#(words))\b|\b(\d[\w.]*)\b"#)
    }()

    static func color(_ code: String, language: String) -> AttributedString {
        var result = AttributedString(code)
        result.foregroundColor = Theme.text
        if language == "diff" { return diff(code) }
        guard code.utf16.count < 20_000, !["", "text", "txt", "plain", "markdown", "md"].contains(language.lowercased()), let pattern else { return result }
        let colors = [Theme.soft, Theme.string, Theme.codeText, Theme.number]
        for match in pattern.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            for group in 1...4 where match.range(at: group).location != NSNotFound {
                if let place = Range(match.range(at: group), in: result) { result[place].foregroundColor = colors[group - 1] }
            }
        }
        return result
    }

    static func diff(_ patch: String) -> AttributedString {
        var result = AttributedString()
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            var piece = AttributedString("\(line)\n")
            piece.foregroundColor = line.hasPrefix("+") ? Theme.good : line.hasPrefix("-") ? Theme.bad : line.hasPrefix("@@") ? Theme.link : Theme.soft
            result += piece
        }
        return result
    }
}
