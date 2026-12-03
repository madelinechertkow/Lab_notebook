import Foundation

/// One primer pair (qPCR assay) in the Standard Curves library: its primers, the PCR setup to
/// use whenever this pair runs, and every standard-curve run uploaded for it. Can be linked to
/// protocols (e.g. RT-qPCR), which then show it in their editor and View mode.
struct StandardCurve: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String = "Untitled Primer Pair"
    var targetGene: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    // Primers
    var forwardPrimer: String = ""
    var reversePrimer: String = ""
    var probe: String = ""
    var ampliconLength: String = ""
    /// Where the primers came from: PrimerBank ID, paper, accession number, designer…
    var primerSource: String = ""

    // PCR setup
    var chemistry: String = "SYBR Green"
    var polymerase: String = ""
    var reactionVolume: String = ""
    var templateVolume: String = ""
    var primerConcentration: String = ""
    var instrument: String = ""
    var cycling: [CyclingStep] = CyclingStep.defaultProgram()
    var meltCurve: String = "65–95 °C, 0.5 °C increments"
    var notes: String = ""

    var runs: [StandardCurveRun] = []
    /// Protocols this primer pair is used with (shown in those protocols).
    var linkedProtocolIDs: [UUID] = []

    /// Newest run first.
    var sortedRuns: [StandardCurveRun] { runs.sorted { $0.date > $1.date } }
    var latestRun: StandardCurveRun? { sortedRuns.first }

    var displayName: String { name.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled Primer Pair" : name }

    enum CodingKeys: String, CodingKey {
        case id, name, targetGene, createdAt, updatedAt, forwardPrimer, reversePrimer, probe, ampliconLength, primerSource
        case chemistry, polymerase, reactionVolume, templateVolume, primerConcentration, instrument, cycling, meltCurve, notes
        case runs, linkedProtocolIDs
    }

    init(name: String = "Untitled Primer Pair") {
        self.name = name
    }

    // Every field is optional on load, so data saved by an older or newer Cazzy always reads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "Untitled Primer Pair")
        targetGene = c.value(.targetGene, "")
        createdAt = c.value(.createdAt, Date())
        updatedAt = c.value(.updatedAt, Date())
        forwardPrimer = c.value(.forwardPrimer, "")
        reversePrimer = c.value(.reversePrimer, "")
        probe = c.value(.probe, "")
        ampliconLength = c.value(.ampliconLength, "")
        primerSource = c.value(.primerSource, "")
        chemistry = c.value(.chemistry, "")
        polymerase = c.value(.polymerase, "")
        reactionVolume = c.value(.reactionVolume, "")
        templateVolume = c.value(.templateVolume, "")
        primerConcentration = c.value(.primerConcentration, "")
        instrument = c.value(.instrument, "")
        cycling = c.value(.cycling, [])
        meltCurve = c.value(.meltCurve, "")
        notes = c.value(.notes, "")
        runs = c.value(.runs, [])
        linkedProtocolIDs = c.value(.linkedProtocolIDs, [])
    }
}

/// One row of the thermal cycling program. Free text, so any notation works ("95 °C", "15 s").
struct CyclingStep: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String = ""
    var temperature: String = ""
    var duration: String = ""
    var cycles: String = "1"

    enum CodingKeys: String, CodingKey { case id, name, temperature, duration, cycles }

    init(name: String = "", temperature: String = "", duration: String = "", cycles: String = "1") {
        self.name = name
        self.temperature = temperature
        self.duration = duration
        self.cycles = cycles
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "")
        temperature = c.value(.temperature, "")
        duration = c.value(.duration, "")
        cycles = c.value(.cycles, "1")
    }

    /// A typical two-step SYBR program, as a starting point to edit.
    static func defaultProgram() -> [CyclingStep] {
        [
            CyclingStep(name: "Polymerase activation", temperature: "95 °C", duration: "2 min", cycles: "1"),
            CyclingStep(name: "Denature", temperature: "95 °C", duration: "15 s", cycles: "40"),
            CyclingStep(name: "Anneal / extend + read", temperature: "60 °C", duration: "1 min", cycles: "40"),
        ]
    }
}

/// How the first column of a standard curve's data is meant.
enum StandardQuantityMode: String, Codable, CaseIterable, Identifiable {
    /// Amounts or concentrations (ng, copies, relative 1, 0.1, 0.01…) — bigger = more template.
    case amount
    /// Dilution factors (10, 100, 1000 meaning 1:10, 1:100…) — bigger = less template.
    case dilutionFactor

    var id: String { rawValue }
    var label: String {
        switch self {
        case .amount: return "Amount / concentration"
        case .dilutionFactor: return "Dilution factor (1:x)"
        }
    }
}

/// One dilution of the standard and its replicate Cq values.
struct StandardCurvePoint: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    /// As typed or pasted: "1", "0.1", "1:10", "1e-3", "10 ng"…
    var quantityText: String
    /// One per replicate; nil for a well with no Cq (Undetermined, blank, failed).
    var cqs: [Double?]
    /// Left out of the fit (e.g. a dilution past the linear range).
    var isExcluded: Bool = false

    enum CodingKeys: String, CodingKey { case id, quantityText, cqs, isExcluded }

    init(quantityText: String, cqs: [Double?], isExcluded: Bool = false) {
        self.quantityText = quantityText
        self.cqs = cqs
        self.isExcluded = isExcluded
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        quantityText = c.value(.quantityText, "")
        cqs = c.value(.cqs, [])
        isExcluded = c.value(.isExcluded, false)
    }

    var validCqs: [Double] { cqs.compactMap { $0 } }
    var meanCq: Double? { validCqs.isEmpty ? nil : validCqs.reduce(0, +) / Double(validCqs.count) }
    var sdCq: Double? {
        let values = validCqs
        guard values.count >= 2, let mean = meanCq else { return nil }
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count - 1)).squareRoot()
    }
}

/// One uploaded standard curve (one plate / one day).
struct StandardCurveRun: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String = ""
    var date: Date = Date()
    var quantityMode: StandardQuantityMode = .amount
    /// Label for the quantity column, e.g. "ng cDNA", "copies", "relative".
    var quantityUnit: String = ""
    var notes: String = ""
    var points: [StandardCurvePoint] = []

    enum CodingKeys: String, CodingKey { case id, name, date, quantityMode, quantityUnit, notes, points }

    init(name: String = "", date: Date = Date(), quantityMode: StandardQuantityMode = .amount, quantityUnit: String = "", notes: String = "", points: [StandardCurvePoint] = []) {
        self.name = name
        self.date = date
        self.quantityMode = quantityMode
        self.quantityUnit = quantityUnit
        self.notes = notes
        self.points = points
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "")
        date = c.value(.date, Date())
        quantityMode = c.value(.quantityMode, .amount)
        quantityUnit = c.value(.quantityUnit, "")
        notes = c.value(.notes, "")
        points = c.value(.points, [])
    }

    var fit: StandardCurveFit? { StandardCurveMath.fit(self) }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? date.formatted(date: .abbreviated, time: .omitted) : trimmed
    }
}

extension KeyedDecodingContainer {
    /// Decodes `key` if present and readable, otherwise `fallback` — never throws, so one odd
    /// field can't make the whole data file unreadable.
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}
