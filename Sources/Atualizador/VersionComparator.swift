import Foundation

/// Compara strings de versão como "1.10.2", "2.0b3", "131.0.6778.86".
enum VersionComparator {
    private enum Token: Equatable {
        case number(String) // dígitos sem zeros à esquerda
        case text(String)
    }

    private static func tokenize(_ s: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentIsDigit: Bool?

        func flush() {
            guard !current.isEmpty else { return }
            if currentIsDigit == true {
                let trimmed = current.drop { $0 == "0" }
                tokens.append(.number(trimmed.isEmpty ? "0" : String(trimmed)))
            } else {
                tokens.append(.text(current.lowercased()))
            }
            current = ""
            currentIsDigit = nil
        }

        for ch in s {
            if ch.isASCII && ch.isNumber {
                if currentIsDigit == false { flush() }
                currentIsDigit = true
                current.append(ch)
            } else if ch.isLetter {
                if currentIsDigit == true { flush() }
                currentIsDigit = false
                current.append(ch)
            } else {
                flush() // separador: . - _ espaço etc.
            }
        }
        flush()
        return tokens
    }

    private static func compareNumbers(_ a: String, _ b: String) -> ComparisonResult {
        if a.count != b.count { return a.count < b.count ? .orderedAscending : .orderedDescending }
        if a == b { return .orderedSame }
        return a < b ? .orderedAscending : .orderedDescending
    }

    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let ta = tokenize(a), tb = tokenize(b)
        let n = max(ta.count, tb.count)

        for i in 0..<n {
            let x = i < ta.count ? ta[i] : nil
            let y = i < tb.count ? tb[i] : nil

            switch (x, y) {
            case let (.number(p)?, .number(q)?):
                let r = compareNumbers(p, q)
                if r != .orderedSame { return r }
            case let (.text(p)?, .text(q)?):
                if p != q { return p < q ? .orderedAscending : .orderedDescending }
            case (.number?, .text?):
                // 1.0.1 > 1.0b1 : número vence texto (pré-release)
                return .orderedDescending
            case (.text?, .number?):
                return .orderedAscending
            case let (nil, other?):
                // "1.0" vs "1.0.0" = iguais; "1.0" vs "1.0b2" => 1.0 é mais nova
                switch other {
                case .number(let q): if q != "0" { return .orderedAscending }
                case .text: return .orderedDescending
                }
            case let (other?, nil):
                switch other {
                case .number(let p): if p != "0" { return .orderedDescending }
                case .text: return .orderedAscending
                }
            case (nil, nil):
                return .orderedSame
            }
        }
        return .orderedSame
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard !candidate.isEmpty, !installed.isEmpty else { return false }
        return compare(candidate, installed) == .orderedDescending
    }
}
