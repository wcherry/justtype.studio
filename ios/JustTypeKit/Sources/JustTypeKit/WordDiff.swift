import Foundation

/// What changed between two versions of a passage, word by word, for showing a
/// proofread: kept, added and taken out, in order.
///
/// The web's `wordDiff`, ported so both show a proofread the same way. Words
/// and the spaces between them are compared as separate pieces, so a changed
/// space shows too.
public enum WordDiff {
    public enum Kind: Equatable, Sendable { case same, add, del }

    public struct Part: Equatable, Sendable {
        public let kind: Kind
        public var text: String

        public init(_ kind: Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }
    }

    /// Nil when the passages are too long to compare cheaply; show it whole.
    public static func diff(_ a: String, _ b: String) -> [Part]? {
        let x = pieces(a)
        let y = pieces(b)
        let n = x.count
        let m = y.count
        if n * m > 4_000_000 { return nil }

        // Longest common subsequence, by suffix.
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        if n > 0 && m > 0 {
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    table[i][j] = x[i] == y[j]
                        ? table[i + 1][j + 1] + 1
                        : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }

        var out: [Part] = []
        func push(_ kind: Kind, _ text: String) {
            if let last = out.last, last.kind == kind {
                out[out.count - 1].text += text
            } else {
                out.append(Part(kind, text))
            }
        }
        var i = 0
        var j = 0
        while i < n && j < m {
            if x[i] == y[j] {
                push(.same, x[i])
                i += 1
                j += 1
            } else if table[i + 1][j] >= table[i][j + 1] {
                push(.del, x[i])
                i += 1
            } else {
                push(.add, y[j])
                j += 1
            }
        }
        while i < n { push(.del, x[i]); i += 1 }
        while j < m { push(.add, y[j]); j += 1 }
        return out
    }

    /// Words and the runs of whitespace between them, as JavaScript's
    /// `split(/(\s+)/)` gives them — including its empty first and last pieces
    /// when the text starts or ends with a space, which never match anything
    /// that is not also empty.
    static func pieces(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        var inSpace = false
        for character in text {
            let space = character.isWhitespace
            if space != inSpace {
                out.append(current)
                current = ""
                inSpace = space
            }
            current.append(character)
        }
        out.append(current)
        // A text ending in a space has an empty word after it.
        if inSpace { out.append("") }
        return out
    }
}
