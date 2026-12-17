// Backoff for map downloads, and short wording for long errors. Pure logic, no UI.
//
// Overpass (the free OpenStreetMap query server) answers HTTP 429 when too many requests come
// from one address and 502/503/504 when it is overloaded. All of those clear on their own, so
// the download waits and tries again a few times before it tells the user anything.

import Foundation

public enum DownloadRetry {
    /// Statuses that mean "busy, try again", not "this request is wrong".
    public static func isRetryable(status: Int) -> Bool {
        [429, 502, 503, 504].contains(status)
    }

    /// Whether a thrown error is worth another attempt.
    public static func isRetryable(_ error: Error) -> Bool {
        if case RouterError.http(let status, _) = error { return isRetryable(status: status) }
        return false
    }

    /// Seconds to wait after the given failed attempt (0 = the first try just failed):
    /// 4, 10, 25, then capped at 40. Gentle enough for a shared server, short enough that the
    /// user is not left waiting minutes on a tile.
    public static func delay(afterAttempt attempt: Int) -> TimeInterval {
        let steps: [TimeInterval] = [4, 10, 25, 40]
        return steps[min(max(attempt, 0), steps.count - 1)]
    }

    /// A sentence a person can act on, instead of "Overpass returned HTTP 429: <html>…".
    public static func friendly(_ error: Error) -> String {
        if case RouterError.http(let status, _) = error {
            switch status {
            case 429:
                return "The map server is busy (too many requests). Ghosted retried and gave up for now; it will try again later."
            case 502, 503, 504:
                return "The map server is overloaded or timed out. Try again in a few minutes."
            case 400:
                return "The map server rejected the request."
            default:
                return "The map server answered with an error (HTTP \(status))."
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return "No internet connection, so the map couldn't be downloaded."
            case .timedOut:
                return "The map server took too long to answer."
            default:
                break
            }
        }
        return ErrorSummary.short(String(describing: error))
    }
}

public enum ErrorSummary {
    /// One readable line for a long raw error: whitespace collapsed, cut at the first sentence
    /// when that fits, otherwise truncated with an ellipsis. The full text stays available to
    /// copy; this is only what goes on screen.
    public static func short(_ raw: String, limit: Int = 110) -> String {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        for terminator in [". ", "; ", ": "] {
            if let range = collapsed.range(of: terminator) {
                let head = String(collapsed[..<range.lowerBound])
                if head.count >= 12, head.count <= limit {
                    return head + (terminator == ". " ? "." : "…")
                }
            }
        }
        return String(collapsed.prefix(limit - 1)) + "…"
    }

    /// True when `short` dropped something, so the UI can offer "Copy details".
    public static func isTruncated(_ raw: String, limit: Int = 110) -> Bool {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return short(raw, limit: limit) != collapsed
    }
}
