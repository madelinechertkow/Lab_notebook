import Foundation

/// Linear fit of Cq against log10(quantity), and what it means for the primer pair.
struct StandardCurveFit: Equatable {
    var slope: Double
    var intercept: Double
    var rSquared: Double
    /// Number of individual Cq values the fit used.
    var wellCount: Int
    /// Number of dilutions the fit used.
    var dilutionCount: Int

    /// E = 10^(−1/slope) − 1. A perfect doubling every cycle gives slope −3.32 and E = 1 (100%).
    var efficiency: Double { pow(10, -1 / slope) - 1 }
    var efficiencyPercent: Double { efficiency * 100 }
    /// How much product multiplies per cycle (2.0 = perfect doubling).
    var amplificationFactor: Double { 1 + efficiency }

    /// The usual MIQE-style acceptance window.
    var efficiencyIsAcceptable: Bool { (90...110).contains(efficiencyPercent) }
    var rSquaredIsAcceptable: Bool { rSquared >= 0.98 }
    var isAcceptable: Bool { efficiencyIsAcceptable && rSquaredIsAcceptable }

    /// Predicted Cq for a log10 quantity.
    func cq(atLog10 x: Double) -> Double { slope * x + intercept }
}

enum StandardCurveMath {
    /// Replicates differing by more than this (SD, cycles) get flagged.
    static let replicateSDWarning = 0.3

    /// The numeric quantity a point stands for, or nil if the text can't be read.
    /// Amount mode: "1", "0.1", "1e-3", "10^-3", "10 ng", "1:10" (= 0.1), "1/100", "neat"/"undiluted" (= 1).
    /// Dilution-factor mode: plain numbers are 1:x, so "10" = 0.1, "1000" = 0.001; "1:10" still = 0.1.
    static func quantity(_ text: String, mode: StandardQuantityMode) -> Double? {
        let raw = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !raw.isEmpty else { return nil }
        if ["neat", "undiluted", "stock", "1x"].contains(raw) { return 1 }
        // Ratios: "1:10", "1/10" (a part in b) — the same in either mode.
        for separator in [":", "/"] where raw.contains(separator) {
            let parts = raw.split(separator: Character(separator), maxSplits: 1).map { leadingNumber(String($0)) }
            // Only a ratio if both sides are numbers — "10 ng/µl" is an amount with a unit.
            if parts.count == 2, let a = parts[0], let b = parts[1], a > 0, b > 0 { return a / b }
        }
        guard let value = leadingNumber(raw), value > 0 else { return nil }
        switch mode {
        case .amount: return value
        case .dilutionFactor: return 1 / value
        }
    }

    /// Reads "1e-3", "10^-3", "10^(-3)", "1,000", "10 ng/µl" → the number at the start.
    static func leadingNumber(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        s = s.replacingOccurrences(of: "×", with: "x")
        // Power notation: "10^-3", "10^(-3)", "2x10^5".
        if let caret = s.firstIndex(of: "^") {
            let basePart = String(s[..<caret])
            let expPart = String(s[s.index(after: caret)...]).replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
            guard let exponent = leadingNumber(expPart) else { return nil }
            if let xIndex = basePart.firstIndex(of: "x"),
               let mantissa = Double(basePart[..<xIndex].trimmingCharacters(in: .whitespaces)),
               let base = Double(basePart[basePart.index(after: xIndex)...].trimmingCharacters(in: .whitespaces)) {
                return mantissa * pow(base, exponent)
            }
            guard let base = Double(basePart.trimmingCharacters(in: .whitespaces)) else { return nil }
            return pow(base, exponent)
        }
        // Longest prefix that parses as a number (keeps scientific notation like 1e-3).
        let allowed = Set("0123456789.eE+-")
        let prefix = String(s.prefix { allowed.contains($0) })
        var candidate = prefix
        while !candidate.isEmpty {
            if let value = Double(candidate) { return value }
            candidate.removeLast()
        }
        return nil
    }

    /// Reads a Cq cell. Blank, "Undetermined", "N/A", "-", or anything outside 0–60 → nil.
    static func cq(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(s), value > 0, value < 60 else { return nil }
        return value
    }

    static func fit(_ run: StandardCurveRun) -> StandardCurveFit? {
        var xs: [Double] = []
        var ys: [Double] = []
        var dilutions = Set<Double>()
        for point in run.points where !point.isExcluded {
            guard let q = quantity(point.quantityText, mode: run.quantityMode), q > 0 else { continue }
            let x = log10(q)
            for cq in point.validCqs {
                xs.append(x)
                ys.append(cq)
                dilutions.insert(x)
            }
        }
        // Need at least two different dilutions (three to say anything about linearity).
        guard dilutions.count >= 2, xs.count >= 3 else { return nil }
        let n = Double(xs.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for (x, y) in zip(xs, ys) {
            sxx += (x - meanX) * (x - meanX)
            sxy += (x - meanX) * (y - meanY)
            syy += (y - meanY) * (y - meanY)
        }
        guard sxx > 0 else { return nil }
        let slope = sxy / sxx
        guard slope != 0 else { return nil }
        let intercept = meanY - slope * meanX
        let rSquared = syy > 0 ? (sxy * sxy) / (sxx * syy) : 1
        return StandardCurveFit(slope: slope, intercept: intercept, rSquared: rSquared, wellCount: xs.count, dilutionCount: dilutions.count)
    }

    // MARK: - Pasted / imported data

    struct ParseResult {
        var points: [StandardCurvePoint]
        var quantityHeader: String?
        /// Rows that were skipped, for telling the user.
        var skippedRows: [String]
    }

    /// Turns a pasted block (from Excel, Sheets, the qPCR software, or a CSV) into points.
    /// Expected layout: one dilution per row — the quantity in the first column, then one
    /// column per replicate Cq. The transposed layout (dilutions across the top row) also
    /// works; whichever orientation yields more usable data wins. A header row is detected
    /// and skipped, and columns headed Mean/Average/SD/Std are ignored.
    static func parseMatrix(_ text: String, mode: StandardQuantityMode) -> ParseResult {
        let grid = splitGrid(text)
        guard !grid.isEmpty else { return ParseResult(points: [], quantityHeader: nil, skippedRows: []) }
        let byRows = parseRows(grid, mode: mode)
        let byColumns = parseRows(transpose(grid), mode: mode)
        func usable(_ r: ParseResult) -> Int { r.points.reduce(0) { $0 + $1.validCqs.count } }
        return usable(byColumns) > usable(byRows) ? byColumns : byRows
    }

    static func splitGrid(_ text: String) -> [[String]] {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return [] }
        // Pick the separator from the data: tab (spreadsheet paste), then comma, semicolon, spaces.
        let sample = lines.joined(separator: "\n")
        let rows: [[String]]
        if sample.contains("\t") {
            rows = lines.map { $0.components(separatedBy: "\t") }
        } else if sample.contains(";") {
            rows = lines.map { $0.components(separatedBy: ";") }
        } else if sample.contains(",") {
            rows = lines.map { $0.components(separatedBy: ",") }
        } else {
            rows = lines.map { $0.split(whereSeparator: { $0 == " " }).map(String.init) }
        }
        return rows.map { $0.map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) } }
    }

    private static func transpose(_ grid: [[String]]) -> [[String]] {
        let width = grid.map(\.count).max() ?? 0
        return (0..<width).map { col in grid.map { col < $0.count ? $0[col] : "" } }
    }

    private static func parseRows(_ grid: [[String]], mode: StandardQuantityMode) -> ParseResult {
        var rows = grid
        var header: [String]?
        // A first row with no readable Cq values anywhere is a header.
        if let first = rows.first, first.dropFirst().allSatisfy({ cq($0) == nil }), rows.count > 1 {
            header = first
            rows.removeFirst()
        }
        let ignoredWords = ["mean", "average", "avg", "sd", "std", "stdev", "sem", "cv", "efficiency", "slope"]
        let ignoredColumns: Set<Int> = Set((header ?? []).enumerated().compactMap { index, title in
            let t = title.lowercased()
            return index > 0 && ignoredWords.contains(where: { t.contains($0) }) ? index : nil
        })

        var points: [StandardCurvePoint] = []
        var skipped: [String] = []
        for row in rows {
            guard let first = row.first else { continue }
            let cqCells = row.enumerated().dropFirst().filter { !ignoredColumns.contains($0.offset) }.map(\.element)
            let values = cqCells.map(cq)
            // Drop trailing blank cells so a ragged paste doesn't add empty replicates.
            var trimmed = values
            while let last = trimmed.last, last == nil, cqCells[trimmed.count - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                trimmed.removeLast()
            }
            guard quantity(first, mode: mode) != nil, trimmed.contains(where: { $0 != nil }) else {
                let joined = row.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !joined.isEmpty { skipped.append(joined) }
                continue
            }
            points.append(StandardCurvePoint(quantityText: first, cqs: trimmed))
        }
        return ParseResult(points: points, quantityHeader: header?.first, skippedRows: skipped)
    }

    // MARK: - Primer helpers

    /// Length, GC% and a rough Tm for a primer, or nil if it's empty.
    /// Tm uses the basic formula 64.9 + 41·(GC − 16.4)/N (Wallace's rule under 14 nt) — a
    /// quick sanity check, not a replacement for your designer's nearest-neighbour Tm.
    static func primerStats(_ sequence: String) -> (length: Int, gcPercent: Double, tm: Double)? {
        let bases = sequence.uppercased().filter { "ACGTUNRYSWKMBDHV".contains($0) }
        guard !bases.isEmpty else { return nil }
        let n = Double(bases.count)
        let gc = Double(bases.filter { "GCS".contains($0) }.count)
        let at = Double(bases.filter { "ATUW".contains($0) }.count)
        let tm = bases.count < 14 ? 2 * at + 4 * gc : 64.9 + 41 * (gc - 16.4) / n
        return (bases.count, gc / n * 100, tm)
    }

    static func format(_ value: Double, decimals: Int = 2) -> String {
        String(format: "%.\(decimals)f", value)
    }
}
