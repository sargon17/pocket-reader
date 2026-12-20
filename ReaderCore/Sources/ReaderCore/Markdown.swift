import Foundation

/// Markdown without its marks: what a person would read aloud. Code blocks keep their text.
public enum Markdown {
    public static func text(_ markdown: String) -> String { read(markdown).text }

    /// The text, cleaned, with its headings as chapters.
    public static func read(_ markdown: String) -> (text: String, chapters: [Chapter]) {
        let unmarked = markdown.replacing("\r\n?", with: "\n")
            .replacing(#"\A---\n[\s\S]*?\n---\n"#, with: "")
            .replacing(#"<!--[\s\S]*?-->"#, with: "")
            .replacing(#"(?m)^\s*(```|~~~).*$"#, with: "")
            .replacing(#"!\[([^\]]*)\]\([^)]*\)"#, with: "$1")
            .replacing(#"\[([^\]]+)\]\([^)]*\)"#, with: "$1")
            .replacing(#"(?m)^\s*\[[^\]]+\]:\s+\S+.*$"#, with: "")
            .replacing(#"<(https?:[^>]+)>"#, with: "$1")
            .replacing(#"</?[A-Za-z][^>]*>"#, with: "")
            .replacing(#"(\*\*|__)(?=\S)([\s\S]*?\S)\1"#, with: "$2")
            .replacing(#"(?m)(^|[\s(“"])([*_])(?=\S)([^*_\n]*\S)\2"#, with: "$1$3")
            .replacing("`([^`\n]+)`", with: "$1")
            .replacing(#"(?m)^\s*\|?[\s:|-]+\|[\s:|-]*$"#, with: "")
            .replacing(#"(?m)^\s*([-*_]\s*){3,}$"#, with: "")
        // A paragraph may be wrapped over several lines; headings, list items and quotes start new ones.
        var out: [String] = [], open = false, headings: [(line: Int, level: Int)] = []
        for line in unmarked.components(separatedBy: "\n") {
            let block = line.range(of: #"^\s*(#{1,6}\s+|[-*+]\s+(\[[ x]\]\s+)?|\d+[.)]\s+|>\s?|\|)"#, options: .regularExpression)
            let mark = block.map { String(line[$0]) } ?? ""
            let text = line.dropFirst(mark.count).description.replacing(#"\s+#+\s*$"#, with: "")
                .replacing(#"\s*\|\s*"#, with: " ").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { open = false; continue }
            if open, block == nil { out[out.count - 1] += " " + text } else { out.append(text) }
            open = !mark.contains("#")
            if !open { headings.append((out.count - 1, mark.filter { $0 == "#" }.count)) }
        }
        let lines = out.map(Book.clean), top = headings.map(\.level).min() ?? 1
        var starts: [Int] = [], length = 0
        for line in lines { starts.append(length); length += line.isEmpty ? 0 : line.utf16.count + 1 }
        let chapters = headings.filter { !lines[$0.line].isEmpty }.map { Chapter(title: lines[$0.line], start: starts[$0.line], level: min($0.level - top, 1)) }
        return (lines.filter { !$0.isEmpty }.joined(separator: "\n"), chapters)
    }
}
