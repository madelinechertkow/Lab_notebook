import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Paste (or import a CSV/TSV of) a standard curve: dilutions down the first column, replicate
/// Cq values across. Shows the parsed table and the fitted efficiency before adding it.
struct StandardCurveImportSheet: View {
    @EnvironmentObject var theme: ThemeStore
    @Environment(\.dismiss) private var dismiss
    let onAdd: (StandardCurveRun) -> Void

    @State private var text: String = ""
    @State private var mode: StandardQuantityMode = .amount
    /// Once the user picks a mode themselves, stop guessing it.
    @State private var modeChosenByUser = false
    @State private var unit: String = ""
    @State private var name: String = ""
    @State private var date = Date()
    @State private var fileError: String?

    private var parsed: StandardCurveMath.ParseResult { StandardCurveMath.parseMatrix(text, mode: mode) }

    private var previewRun: StandardCurveRun {
        StandardCurveRun(name: name, date: date, quantityMode: mode, quantityUnit: unit, points: parsed.points)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Standard Curve Data")
                .font(theme.displayFont(17))
                .foregroundStyle(theme.textPrimary)

            Text("One dilution per row: the amount or dilution in the first column, then each replicate's Cq. Copy the cells from Excel or your qPCR software and paste below, or choose a CSV/TSV/text file. A header row is fine, columns headed Mean or SD are skipped, and \"Undetermined\" counts as no Cq. Dilutions can be written 1, 0.1, 0.01 · 1:10, 1:100 · 1e-3 · 10^-3.")
                .font(theme.bodyFont(11))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced))
                .frame(height: 150)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.cardBackground.opacity(0.7)))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("Quantity\tRep 1\tRep 2\tRep 3\n1:10\t18.21\t18.30\t18.25\n1:100\t21.60\t21.55\t21.70\n…")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(theme.textTertiary)
                            .padding(11)
                            .allowsHitTesting(false)
                    }
                }
                .onChange(of: text) { _ in guessMode() }

            HStack(spacing: 8) {
                Button("Paste from Clipboard") {
                    if let clip = NSPasteboard.general.string(forType: .string) { text = clip }
                }
                Button("Choose File…", action: chooseFile)
                if let fileError {
                    Text(fileError).font(theme.bodyFont(11)).foregroundStyle(.orange)
                }
                Spacer()
            }

            HStack(spacing: 12) {
                Picker("First column is", selection: Binding(get: { mode }, set: { mode = $0; modeChosenByUser = true })) {
                    ForEach(StandardQuantityMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .fixedSize()
                TextField("", text: $unit, prompt: Text("unit, e.g. ng cDNA"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 140)
            }
            HStack(spacing: 12) {
                TextField("", text: $name, prompt: Text("Run name (optional), e.g. new cDNA batch"))
                    .textFieldStyle(.roundedBorder)
                DatePicker("Date", selection: $date, displayedComponents: .date)
                    .fixedSize()
            }

            preview

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Standard Curve") {
                    onAdd(previewRun)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsed.points.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620)
        .background(theme.background)
    }

    @ViewBuilder
    private var preview: some View {
        let result = parsed
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if result.points.isEmpty {
                    Label("Couldn't find any dilutions with Cq values in that. Check that the first column holds the amounts or dilutions.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    let wells = result.points.reduce(0) { $0 + $1.validCqs.count }
                    Text("Read \(result.points.count) dilutions, \(wells) Cq values.")
                        .foregroundStyle(theme.textSecondary)
                    if let fit = previewRun.fit {
                        HStack(spacing: 6) {
                            Text("Efficiency \(StandardCurveMath.format(fit.efficiencyPercent, decimals: 1))%")
                                .fontWeight(.semibold)
                                .foregroundStyle(fit.efficiencyIsAcceptable ? Color.green : Color.orange)
                            Text("· R² \(StandardCurveMath.format(fit.rSquared, decimals: 4)) · slope \(StandardCurveMath.format(fit.slope, decimals: 3))")
                                .foregroundStyle(theme.textSecondary)
                        }
                        if fit.slope > 0 {
                            Label("The slope is positive — Cq goes up with quantity. If your first column is dilution factors (10, 100, 1000), set \"First column is\" to Dilution factor.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text("Need two or more dilutions to calculate efficiency.")
                            .foregroundStyle(.orange)
                    }
                    if !result.skippedRows.isEmpty {
                        Text("Skipped \(result.skippedRows.count) row(s) that weren't a dilution with Cq values: \(result.skippedRows.prefix(3).joined(separator: " | "))\(result.skippedRows.count > 3 ? " …" : "")")
                            .foregroundStyle(theme.textTertiary)
                            .lineLimit(2)
                    }
                }
            }
            .font(theme.bodyFont(11))
        }
    }

    /// Plain numbers that increase down a column (10, 100, 1000) are usually dilution factors:
    /// if reading them as amounts gives a rising Cq but as dilution factors a falling one,
    /// switch — unless the user has picked a mode themselves.
    private func guessMode() {
        guard !modeChosenByUser else { return }
        let asAmount = StandardCurveRun(quantityMode: .amount, points: StandardCurveMath.parseMatrix(text, mode: .amount).points).fit
        let asFactor = StandardCurveRun(quantityMode: .dilutionFactor, points: StandardCurveMath.parseMatrix(text, mode: .dilutionFactor).points).fit
        if let asAmount, asAmount.slope > 0, let asFactor, asFactor.slope < 0 {
            mode = .dilutionFactor
        } else {
            mode = .amount
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText, .text]
        panel.message = "Choose a CSV, TSV, or text file of dilutions and Cq values. (For an Excel file, copy the cells and use Paste instead.)"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let encodings: [String.Encoding] = [.utf8, .utf16, .windowsCP1252, .macOSRoman]
            for encoding in encodings {
                if let contents = try? String(contentsOf: url, encoding: encoding) {
                    text = contents
                    fileError = nil
                    if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
                    return
                }
            }
            fileError = "Couldn't read that file as text."
        }
    }
}
