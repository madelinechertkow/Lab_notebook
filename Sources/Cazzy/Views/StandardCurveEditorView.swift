import SwiftUI
import AppKit
import Charts

/// One primer pair: its primers, the PCR setup to use with it, and its standard curve runs
/// (each with its fitted efficiency). Shown in the Standard Curves library and in its own
/// window when opened from a protocol.
struct StandardCurveEditorView: View {
    @EnvironmentObject var store: NoteStore
    @EnvironmentObject var theme: ThemeStore
    let curveID: UUID

    /// Edits go here first and reach the store once typing pauses (same as the protocol
    /// editor), so typing a primer sequence doesn't rewrite data.json per letter.
    @State private var draft = StandardCurve()
    @State private var hasLoaded = false
    @State private var pendingPersist: DispatchWorkItem?
    @State private var showingImportSheet = false
    private static let typingSaveDelay: TimeInterval = 0.4

    private var storedCurve: StandardCurve? {
        store.standardCurves.first(where: { $0.id == curveID })
    }

    var body: some View {
        Group {
            if storedCurve != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header
                        primersSection
                        pcrSection
                        runsSection
                    }
                    .padding(24)
                    .frame(maxWidth: 900, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollContentBackground(.hidden)
            } else {
                Text("This primer pair was deleted.")
                    .font(theme.bodyFont(14))
                    .foregroundStyle(theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.editorBackground)
        .onAppear(perform: load)
        .onDisappear(perform: persist)
        .onChange(of: draft) { _ in
            if hasLoaded { schedulePersist() }
        }
        .onChange(of: store.undoTick) { _ in
            pendingPersist?.cancel()
            load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cazzyFlushPendingEdits)) { _ in persist() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in persist() }
        .sheet(isPresented: $showingImportSheet) {
            StandardCurveImportSheet { run in
                draft.runs.append(run)
                persist()
            }
            .environmentObject(theme)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                TextField("Primer pair name (e.g. GAPDH)", text: $draft.name)
                    .textFieldStyle(.plain)
                    .font(theme.displayFont(24))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if let fit = draft.latestRun?.fit {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(StandardCurveMath.format(fit.efficiencyPercent, decimals: 1))%")
                            .font(theme.displayFont(22))
                            .foregroundStyle(fit.isAcceptable ? Color.green : Color.orange)
                        Text("efficiency · latest curve")
                            .font(theme.bodyFont(10))
                            .foregroundStyle(theme.textTertiary)
                    }
                }
            }
            HStack(spacing: 12) {
                labeledField("Target gene / transcript", text: $draft.targetGene, prompt: "e.g. GAPDH (NM_002046)")
                    .frame(maxWidth: 320)
                Spacer()
            }
            linkedProtocolsRow
        }
    }

    private var linkedProtocolsRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "list.clipboard")
                .font(.system(size: 11))
                .foregroundStyle(theme.accentDeep)
            Text("Used with:")
                .font(theme.bodyFont(11, weight: .medium))
                .foregroundStyle(theme.textSecondary)
            let linked = store.protocols.filter { draft.linkedProtocolIDs.contains($0.id) }
            if linked.isEmpty {
                Text("no protocols yet")
                    .font(theme.bodyFont(11))
                    .foregroundStyle(theme.textTertiary)
            }
            ForEach(linked) { protocolItem in
                Text(protocolItem.name.isEmpty ? "Untitled Protocol" : protocolItem.name)
                    .font(theme.bodyFont(11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(theme.accentDeep.opacity(0.12)))
                    .foregroundStyle(theme.accentDeep)
            }
            Menu {
                ForEach(store.protocols.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { protocolItem in
                    let isLinked = draft.linkedProtocolIDs.contains(protocolItem.id)
                    Button {
                        if isLinked {
                            draft.linkedProtocolIDs.removeAll { $0 == protocolItem.id }
                        } else {
                            draft.linkedProtocolIDs.append(protocolItem.id)
                        }
                    } label: {
                        if isLinked {
                            Label(protocolItem.name.isEmpty ? "Untitled Protocol" : protocolItem.name, systemImage: "checkmark")
                        } else {
                            Text(protocolItem.name.isEmpty ? "Untitled Protocol" : protocolItem.name)
                        }
                    }
                }
            } label: {
                Text("Edit…")
                    .font(theme.bodyFont(11))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose which protocols show this primer pair")
        }
    }

    // MARK: - Primers

    private var primersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Primers", systemImage: "arrow.left.arrow.right")
            primerRow("Forward (5′→3′)", text: $draft.forwardPrimer)
            primerRow("Reverse (5′→3′)", text: $draft.reversePrimer)
            primerRow("Probe (optional)", text: $draft.probe)
            HStack(spacing: 12) {
                labeledField("Amplicon length", text: $draft.ampliconLength, prompt: "e.g. 131 bp")
                    .frame(width: 160)
                labeledField("Source / reference", text: $draft.primerSource, prompt: "PrimerBank ID, paper, designed with…")
            }
        }
        .padding(14)
        .softCard(cornerRadius: 10)
    }

    private func primerRow(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(theme.bodyFont(11))
                    .foregroundStyle(theme.textSecondary)
                Spacer()
                if let stats = StandardCurveMath.primerStats(text.wrappedValue) {
                    Text("\(stats.length) nt · GC \(StandardCurveMath.format(stats.gcPercent, decimals: 0))% · Tm ≈ \(StandardCurveMath.format(stats.tm, decimals: 1)) °C")
                        .font(theme.bodyFont(10))
                        .foregroundStyle(theme.textTertiary)
                        .help("Quick estimate (basic GC formula). Use your primer designer's Tm for anything precise.")
                }
            }
            TextField("", text: text, prompt: Text("ACGT…"))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
        }
    }

    // MARK: - PCR setup

    private var pcrSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("PCR Setup", systemImage: "thermometer.medium")
            Text("What to use whenever this primer pair runs — shown in the linked protocols' View mode.")
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textTertiary)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Chemistry").font(theme.bodyFont(11)).foregroundStyle(theme.textSecondary)
                    HStack(spacing: 4) {
                        TextField("", text: $draft.chemistry, prompt: Text("SYBR Green"))
                            .textFieldStyle(.roundedBorder)
                        Menu {
                            ForEach(["SYBR Green", "EvaGreen", "TaqMan probe", "Other probe"], id: \.self) { option in
                                Button(option) { draft.chemistry = option }
                            }
                        } label: { EmptyView() }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
                .frame(width: 200)
                labeledField("Polymerase / master mix", text: $draft.polymerase, prompt: "e.g. PowerUp SYBR Green Master Mix")
            }
            HStack(spacing: 12) {
                labeledField("Reaction volume", text: $draft.reactionVolume, prompt: "e.g. 10 µL")
                labeledField("Template per well", text: $draft.templateVolume, prompt: "e.g. 2 µL cDNA (1:10)")
                labeledField("Primer final conc.", text: $draft.primerConcentration, prompt: "e.g. 300 nM each")
                labeledField("Instrument", text: $draft.instrument, prompt: "e.g. QuantStudio 5")
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Cycling program").font(theme.bodyFont(11, weight: .semibold)).foregroundStyle(theme.textSecondary)
                    Spacer()
                    Button("Add Step") { draft.cycling.append(CyclingStep()) }
                        .font(theme.bodyFont(11))
                    Menu("Templates") {
                        Button("Two-step SYBR (95/60, 40 cycles)") { draft.cycling = CyclingStep.defaultProgram() }
                        Button("Three-step (95/58/72, 40 cycles)") {
                            draft.cycling = [
                                CyclingStep(name: "Polymerase activation", temperature: "95 °C", duration: "2 min", cycles: "1"),
                                CyclingStep(name: "Denature", temperature: "95 °C", duration: "15 s", cycles: "40"),
                                CyclingStep(name: "Anneal", temperature: "58 °C", duration: "15 s", cycles: "40"),
                                CyclingStep(name: "Extend + read", temperature: "72 °C", duration: "1 min", cycles: "40"),
                            ]
                        }
                    }
                    .font(theme.bodyFont(11))
                    .fixedSize()
                }
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                    GridRow {
                        ForEach(["Step", "Temperature", "Time", "Cycles", ""], id: \.self) { title in
                            Text(title).font(theme.bodyFont(10, weight: .semibold)).foregroundStyle(theme.textTertiary)
                        }
                    }
                    ForEach($draft.cycling) { $step in
                        GridRow {
                            TextField("", text: $step.name, prompt: Text("e.g. Denature")).textFieldStyle(.roundedBorder)
                            TextField("", text: $step.temperature, prompt: Text("95 °C")).textFieldStyle(.roundedBorder).frame(width: 90)
                            TextField("", text: $step.duration, prompt: Text("15 s")).textFieldStyle(.roundedBorder).frame(width: 80)
                            TextField("", text: $step.cycles, prompt: Text("40")).textFieldStyle(.roundedBorder).frame(width: 55)
                            Button {
                                draft.cycling.removeAll { $0.id == step.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(theme.textTertiary)
                            .help("Remove this step")
                        }
                    }
                }
            }

            labeledField("Melt curve", text: $draft.meltCurve, prompt: "e.g. 65–95 °C, 0.5 °C increments — single peak at 84 °C")
            VStack(alignment: .leading, spacing: 3) {
                Text("Notes").font(theme.bodyFont(11)).foregroundStyle(theme.textSecondary)
                TextEditor(text: $draft.notes)
                    .font(theme.bodyFont(12))
                    .frame(minHeight: 50, maxHeight: 110)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.cardBackground.opacity(0.6)))
            }
        }
        .padding(14)
        .softCard(cornerRadius: 10)
    }

    // MARK: - Standard curve runs

    private var runsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionHeader("Standard Curves", systemImage: "chart.line.downtrend.xyaxis")
                Spacer()
                Button {
                    persist()
                    showingImportSheet = true
                } label: {
                    Label("Add Standard Curve Data…", systemImage: "plus.circle.fill")
                        .font(theme.bodyFont(12, weight: .medium))
                }
                .help("Paste or import a table of dilutions and Cq values — the efficiency is calculated for you")
            }
            if draft.runs.isEmpty {
                Text("No standard curves yet. Click Add Standard Curve Data… and paste your dilutions with their Cq values (copy the cells straight from Excel or your qPCR software), or import a CSV file.")
                    .font(theme.bodyFont(12))
                    .foregroundStyle(theme.textTertiary)
            }
            ForEach(draft.sortedRuns) { run in
                if let index = draft.runs.firstIndex(where: { $0.id == run.id }) {
                    StandardCurveRunCard(
                        run: $draft.runs[index],
                        isLatest: run.id == draft.latestRun?.id,
                        onDelete: { deleteRun(run) }
                    )
                }
            }
        }
    }

    private func deleteRun(_ run: StandardCurveRun) {
        let alert = NSAlert()
        alert.messageText = "Delete the standard curve \"\(run.displayName)\"?"
        alert.informativeText = "Its \(run.points.count) dilutions and their Cq values are removed. You can undo this with ⌘Z."
        alert.alertStyle = .warning
        let deleteButton = alert.addButton(withTitle: "Delete")
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        draft.runs.removeAll { $0.id == run.id }
        persist()
    }

    // MARK: - Helpers

    private func sectionHeader(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(theme.accentDeep)
                .font(.system(size: 12))
            Text(title)
                .font(theme.bodyFont(13, weight: .semibold))
                .foregroundStyle(theme.textSecondary)
        }
    }

    private func labeledField(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(theme.bodyFont(11)).foregroundStyle(theme.textSecondary)
            TextField("", text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .font(theme.bodyFont(12))
        }
    }

    // MARK: - Persistence

    private func load() {
        guard let storedCurve else { return }
        hasLoaded = false
        draft = storedCurve
        // Let the onChange from this assignment pass before edits count as edits.
        DispatchQueue.main.async { hasLoaded = true }
    }

    private func schedulePersist() {
        pendingPersist?.cancel()
        let item = DispatchWorkItem { persist() }
        pendingPersist = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.typingSaveDelay, execute: item)
    }

    private func persist() {
        pendingPersist?.cancel()
        pendingPersist = nil
        guard draft.id == curveID else { return }
        store.updateStandardCurve(draft)
    }
}

// MARK: - One run

private struct StandardCurveRunCard: View {
    @EnvironmentObject var theme: ThemeStore
    @Binding var run: StandardCurveRun
    let isLatest: Bool
    let onDelete: () -> Void

    var body: some View {
        let fit = run.fit
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                TextField("", text: $run.name, prompt: Text("Name this run (e.g. plate 1, new cDNA batch)"))
                    .textFieldStyle(.plain)
                    .font(theme.bodyFont(14, weight: .semibold))
                if isLatest {
                    Text("LATEST")
                        .font(theme.bodyFont(9, weight: .bold))
                        .foregroundStyle(theme.accentDeep)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(theme.accentDeep.opacity(0.12)))
                }
                Spacer()
                DatePicker("", selection: $run.date, displayedComponents: .date)
                    .labelsHidden()
                    .fixedSize()
                Button(action: onDelete) {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.textTertiary)
                .help("Delete this standard curve")
            }

            if let fit {
                statsRow(fit)
                flags(fit)
            } else {
                Text("Not enough data to fit a line — need Cq values at two or more dilutions (three or more points). Check the first column reads as amounts or dilutions.")
                    .font(theme.bodyFont(12))
                    .foregroundStyle(.orange)
            }

            HStack(alignment: .top, spacing: 18) {
                StandardCurveChart(run: run, fit: fit)
                    .frame(minWidth: 280, maxWidth: .infinity)
                    .frame(height: 230)
                pointsTable
                    .frame(minWidth: 300)
            }

            HStack(spacing: 12) {
                Picker("First column is", selection: $run.quantityMode) {
                    ForEach(StandardQuantityMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .fixedSize()
                .font(theme.bodyFont(11))
                TextField("", text: $run.quantityUnit, prompt: Text("unit, e.g. ng cDNA"))
                    .textFieldStyle(.roundedBorder)
                    .font(theme.bodyFont(11))
                    .frame(width: 150)
                TextField("", text: $run.notes, prompt: Text("Notes (cDNA batch, plate, who ran it…)"))
                    .textFieldStyle(.roundedBorder)
                    .font(theme.bodyFont(11))
            }
        }
        .padding(14)
        .softCard(cornerRadius: 10)
    }

    private func statsRow(_ fit: StandardCurveFit) -> some View {
        HStack(spacing: 22) {
            stat("Efficiency", "\(StandardCurveMath.format(fit.efficiencyPercent, decimals: 1))%", good: fit.efficiencyIsAcceptable)
            stat("R²", StandardCurveMath.format(fit.rSquared, decimals: 4), good: fit.rSquaredIsAcceptable)
            stat("Slope", StandardCurveMath.format(fit.slope, decimals: 3), good: nil)
            stat("Y-intercept", StandardCurveMath.format(fit.intercept, decimals: 2), good: nil)
            stat("Amplification", "\(StandardCurveMath.format(fit.amplificationFactor, decimals: 2))× / cycle", good: nil)
            stat("Used", "\(fit.dilutionCount) dilutions · \(fit.wellCount) wells", good: nil)
        }
    }

    private func stat(_ label: String, _ value: String, good: Bool?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(theme.bodyFont(9, weight: .semibold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(theme.bodyFont(14, weight: .semibold))
                .foregroundStyle(good.map { $0 ? Color.green : Color.orange } ?? theme.textPrimary)
        }
    }

    @ViewBuilder
    private func flags(_ fit: StandardCurveFit) -> some View {
        let noisy = run.points.filter { !$0.isExcluded && ($0.sdCq ?? 0) > StandardCurveMath.replicateSDWarning }
        let messages: [String] = [
            fit.efficiencyIsAcceptable ? nil : (fit.efficiencyPercent > 110
                ? "Efficiency above 110% — often inhibition at the most concentrated dilutions, primer dimers, or pipetting error. Try excluding the top dilution."
                : "Efficiency below 90% — check primer design, annealing temperature, or reaction conditions."),
            fit.rSquaredIsAcceptable ? nil : "R² below 0.98 — the points don't sit on a straight line. Look for an outlier dilution or one past the linear range.",
            noisy.isEmpty ? nil : "Replicates differ by more than \(StandardCurveMath.format(StandardCurveMath.replicateSDWarning, decimals: 1)) cycles (SD) at \(noisy.map(\.quantityText).joined(separator: ", ")).",
        ].compactMap { $0 }
        if messages.isEmpty {
            Label("Within the usual acceptance range (90–110% efficiency, R² ≥ 0.98).", systemImage: "checkmark.seal")
                .font(theme.bodyFont(11))
                .foregroundStyle(.green)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(messages, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(theme.bodyFont(11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var pointsTable: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("Use")
                Text(run.quantityUnit.isEmpty ? "Quantity" : run.quantityUnit)
                Text("Cq replicates")
                Text("Mean")
                Text("SD")
            }
            .font(theme.bodyFont(10, weight: .semibold))
            .foregroundStyle(theme.textTertiary)
            ForEach($run.points) { $point in
                let quantity = StandardCurveMath.quantity(point.quantityText, mode: run.quantityMode)
                GridRow {
                    Toggle("", isOn: Binding(get: { !point.isExcluded }, set: { point.isExcluded = !$0 }))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .help("Untick to leave this dilution out of the fit")
                    Text(point.quantityText)
                        .foregroundStyle(quantity == nil ? Color.orange : theme.textPrimary)
                        .help(quantity.map { "= \(String(format: "%g", $0)) (log₁₀ \(StandardCurveMath.format(log10($0), decimals: 2)))" } ?? "Can't read this as an amount or dilution")
                    Text(point.cqs.map { $0.map { StandardCurveMath.format($0) } ?? "—" }.joined(separator: "  "))
                        .font(.system(size: 11, design: .monospaced))
                    Text(point.meanCq.map { StandardCurveMath.format($0) } ?? "—")
                    Text(point.sdCq.map { StandardCurveMath.format($0) } ?? "—")
                        .foregroundStyle((point.sdCq ?? 0) > StandardCurveMath.replicateSDWarning ? Color.orange : theme.textPrimary)
                }
                .font(theme.bodyFont(11))
                .opacity(point.isExcluded ? 0.45 : 1)
            }
        }
    }
}

/// Cq against log10(quantity), every replicate as a dot, the fitted line through them.
struct StandardCurveChart: View {
    @EnvironmentObject var theme: ThemeStore
    let run: StandardCurveRun
    let fit: StandardCurveFit?

    private struct Dot: Identifiable {
        let id = UUID()
        let x: Double
        let y: Double
        let excluded: Bool
    }

    private var dots: [Dot] {
        run.points.flatMap { point -> [Dot] in
            guard let q = StandardCurveMath.quantity(point.quantityText, mode: run.quantityMode), q > 0 else { return [] }
            return point.validCqs.map { Dot(x: log10(q), y: $0, excluded: point.isExcluded) }
        }
    }

    var body: some View {
        let points = dots
        let xs = points.map(\.x)
        Chart {
            ForEach(points) { dot in
                PointMark(x: .value("log₁₀ quantity", dot.x), y: .value("Cq", dot.y))
                    .foregroundStyle(dot.excluded ? Color.gray.opacity(0.5) : theme.accentDeep)
                    .symbolSize(36)
            }
            if let fit, let minX = xs.min(), let maxX = xs.max() {
                ForEach([minX, maxX], id: \.self) { x in
                    LineMark(x: .value("log₁₀ quantity", x), y: .value("Cq", fit.cq(atLog10: x)), series: .value("Series", "fit"))
                        .foregroundStyle(theme.secondaryAccent)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXScale(domain: .automatic(includesZero: false))
        .chartXAxisLabel("log₁₀ \(run.quantityUnit.isEmpty ? "quantity" : run.quantityUnit)")
        .chartYAxisLabel("Cq")
    }
}
