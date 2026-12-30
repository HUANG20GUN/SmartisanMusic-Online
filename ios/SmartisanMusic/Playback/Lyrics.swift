import Foundation

/// 歌词：解析 lrc 与逐字 yrc，播放页按时间戳高亮。
struct LyricLine: Identifiable, Equatable {
    let id: Int
    var startMs: Int
    /// 逐字歌词的时间点（毫秒）与字数，用于行内高亮
    var tokens: [LyricToken]
    var text: String
}

struct LyricToken: Equatable {
    var startMs: Int
    var length: Int
}

struct ParsedLyrics: Equatable {
    var lines: [LyricLine]
    var isWordByWord: Bool

    static let empty = ParsedLyrics(lines: [], isWordByWord: false)

    var isEmpty: Bool { lines.isEmpty }

    func currentIndex(at positionMs: Int) -> Int {
        guard !lines.isEmpty else { return 0 }
        var low = 0
        var high = lines.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].startMs <= positionMs {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    /// 当前行里已经唱到第几个字（逐字歌词用），拿不到返回 -1。
    func sungCharacterCount(at positionMs: Int) -> Int {
        let index = currentIndex(at: positionMs)
        guard lines.indices.contains(index) else { return -1 }
        let line = lines[index]
        guard !line.tokens.isEmpty else { return -1 }
        var count = 0
        for token in line.tokens {
            if token.startMs <= positionMs {
                count += token.length
            } else {
                break
            }
        }
        return count
    }
}

enum LyricsParser {
    private static let lrcLine = try! NSRegularExpression(pattern: "\\[(\\d{1,2}):(\\d{2})(?:[.:](\\d{1,3}))?\\]")
    private static let yrcLine = try! NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\](.*)$")
    private static let yrcToken = try! NSRegularExpression(pattern: "\\((\\d+),(\\d+)(?:,\\d+)?\\)([^()]*)")
    private static let metadata = try! NSRegularExpression(pattern: "^\\[(ar|al|ti|by|offset|re|ve|la|length):.*\\]$", options: [.caseInsensitive])

    static func parse(_ raw: String?) -> ParsedLyrics {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .empty
        }
        let yrc = parseYRC(raw)
        if !yrc.lines.isEmpty { return yrc }
        return parseLRC(raw)
    }

    private static func parseYRC(_ raw: String) -> ParsedLyrics {
        var lines: [LyricLine] = []
        for rawLine in raw.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let range = NSRange(line.startIndex ..< line.endIndex, in: line)
            guard let match = yrcLine.firstMatch(in: line, range: range),
                  let startRange = Range(match.range(at: 1), in: line),
                  let contentRange = Range(match.range(at: 3), in: line) else { continue }
            let startMs = Int(line[startRange]) ?? 0
            let content = String(line[contentRange])
            var tokens: [LyricToken] = []
            var text = ""
            let contentRangeNS = NSRange(content.startIndex ..< content.endIndex, in: content)
            yrcToken.enumerateMatches(in: content, range: contentRangeNS) { result, _, _ in
                guard let result,
                      let tokenStart = Range(result.range(at: 1), in: content),
                      let tokenText = Range(result.range(at: 3), in: content) else { return }
                let piece = String(content[tokenText])
                tokens.append(LyricToken(startMs: Int(content[tokenStart]) ?? startMs, length: piece.count))
                text += piece
            }
            if text.isEmpty {
                text = content
            }
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            lines.append(LyricLine(id: lines.count, startMs: startMs, tokens: tokens, text: text))
        }
        lines.sort { $0.startMs < $1.startMs }
        return ParsedLyrics(lines: lines, isWordByWord: true)
    }

    private static func parseLRC(_ raw: String) -> ParsedLyrics {
        var entries: [(Int, String)] = []
        for rawLine in raw.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let ns = NSRange(line.startIndex ..< line.endIndex, in: line)
            if metadata.firstMatch(in: line, range: ns) != nil { continue }
            let matches = lrcLine.matches(in: line, range: ns)
            guard !matches.isEmpty else { continue }
            // 时间标签之后的文本
            let lastEnd = matches.map(\.range).map { $0.location + $0.length }.max() ?? 0
            guard let textStart = Range(NSRange(location: lastEnd, length: ns.length - lastEnd), in: line) else { continue }
            let text = String(line[textStart]).trimmingCharacters(in: .whitespaces)
            for match in matches {
                guard let minuteRange = Range(match.range(at: 1), in: line),
                      let secondRange = Range(match.range(at: 2), in: line) else { continue }
                let minutes = Int(line[minuteRange]) ?? 0
                let seconds = Int(line[secondRange]) ?? 0
                var fraction = 0
                if match.range(at: 3).location != NSNotFound,
                   let fractionRange = Range(match.range(at: 3), in: line) {
                    let digits = String(line[fractionRange])
                    fraction = Int(digits).map { value in
                        digits.count == 1 ? value * 100 : (digits.count == 2 ? value * 10 : value)
                    } ?? 0
                }
                entries.append((minutes * 60_000 + seconds * 1000 + fraction, text))
            }
        }
        entries.sort { $0.0 < $1.0 }
        let lines = entries.enumerated().map { index, entry in
            LyricLine(id: index, startMs: entry.0, tokens: [], text: entry.1)
        }
        return ParsedLyrics(lines: lines, isWordByWord: false)
    }
}
