import Foundation

/// Spelling-tolerant matching of what someone typed against place names, for search
/// suggestions. "starbuks", "Starbucks" and "STÄRBUCKS" all find "Starbucks Reserve".
///
/// Each typed word must match the start of some word in the name, allowing a few typos:
/// one edit for words of four to seven letters, two from eight letters up. Words under four
/// letters must match exactly as a prefix, or every short query would match everything.
public enum PlaceMatcher {

    /// Lowercased, accents removed, punctuation turned into spaces, split into words.
    public static func words(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        let cleaned = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned).split(separator: " ").map(String.init)
    }

    /// A score from 0 (no match) to 1 (exact). `nil` when any typed word fails to match.
    public static func score(query: String, candidate: String) -> Double? {
        let typed = words(query)
        let name = words(candidate)
        guard !typed.isEmpty, !name.isEmpty else { return nil }
        var total = 0.0
        for word in typed {
            var best: Double?
            for (position, target) in name.enumerated() {
                guard let s = wordScore(word, target) else { continue }
                // Earlier words in the name count slightly more ("Starbucks Reserve" for "star").
                let weighted = s - Double(position) * 0.01
                if best.map({ weighted > $0 }) ?? true { best = weighted }
            }
            guard let best else { return nil }
            total += best
        }
        return max(0, min(1, total / Double(typed.count)))
    }

    /// Candidates that match, best first. Ties keep their original order.
    public static func rank(query: String, candidates: [String]) -> [(index: Int, score: Double)] {
        candidates.enumerated()
            .compactMap { i, c in score(query: query, candidate: c).map { (index: i, score: $0) } }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
    }

    /// How many typos a typed word may carry.
    static func allowedEdits(_ length: Int) -> Int {
        switch length {
        case ..<4: return 0
        case 4..<8: return 1
        default: return 2
        }
    }

    /// 1 for an exact word, a little less for a prefix, less again per typo.
    static func wordScore(_ typed: String, _ target: String) -> Double? {
        if typed == target { return 1 }
        if target.hasPrefix(typed) { return 0.9 }
        let allowed = allowedEdits(typed.count)
        guard allowed > 0 else { return nil }
        // Compare against the target's prefix of about the typed length, so a typo in the
        // first letters of a long word still matches it.
        let t = Array(typed), g = Array(target)
        let shortest = max(1, t.count - allowed), longest = min(g.count, t.count + allowed)
        guard shortest <= longest else { return nil }
        var best = Int.max
        for length in shortest...longest {
            best = min(best, editDistance(t, Array(g.prefix(length))))
        }
        guard best <= allowed else { return nil }
        return 0.8 - Double(best) * 0.15
    }

    /// Damerau–Levenshtein (optimal string alignment): insert, delete, substitute, swap.
    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }
}
