import SwiftUI
import AppKit

/// The Standard Curves library: one entry per primer pair (qPCR assay).
struct StandardCurveListView: View {
    @EnvironmentObject var store: NoteStore
    @EnvironmentObject var theme: ThemeStore
    @Binding var selectedCurveID: UUID?
    @State private var searchText: String = ""

    private var filteredCurves: [StandardCurve] {
        let base = store.standardCurves.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(query)
                || $0.targetGene.lowercased().contains(query)
                || $0.forwardPrimer.lowercased().contains(query)
                || $0.reversePrimer.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Standard Curves")
                    .font(theme.displayFont(20))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button {
                    selectedCurveID = store.createStandardCurve().id
                } label: {
                    Image(systemName: "doc.badge.plus")
                        .font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accentDeep)
                .help("New primer pair")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.textSecondary)
                    .font(.system(size: 12))
                TextField("Search primer pairs", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(theme.bodyFont(13))
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.cardBackground.opacity(0.6)))
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider().overlay(theme.divider)

            if filteredCurves.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "chart.line.downtrend.xyaxis")
                        .font(.system(size: 26))
                        .foregroundStyle(theme.textTertiary)
                    Text(store.standardCurves.isEmpty ? "No primer pairs yet" : "No matches")
                        .font(theme.bodyFont(13))
                        .foregroundStyle(theme.textSecondary)
                    if store.standardCurves.isEmpty {
                        Text("Add one here, or from your RT-qPCR protocol's editor. Each primer pair keeps its primers, PCR setup, and every standard curve you upload for it.")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textTertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 230)
                    }
                }
                Spacer()
            } else {
                List(selection: $selectedCurveID) {
                    ForEach(filteredCurves) { curve in
                        StandardCurveRow(curve: curve)
                            .tag(curve.id)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .contextMenu {
                                Button(role: .destructive) {
                                    confirmDelete(curve)
                                } label: {
                                    Label("Delete Primer Pair…", systemImage: "trash")
                                }
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(theme.background)
    }

    private func confirmDelete(_ curve: StandardCurve) {
        let alert = NSAlert()
        alert.messageText = "Delete \"\(curve.displayName)\"?"
        alert.informativeText = "This deletes its primers, PCR setup, and all \(curve.runs.count) standard curve run(s). You can undo this with ⌘Z."
        alert.alertStyle = .warning
        let deleteButton = alert.addButton(withTitle: "Delete")
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if selectedCurveID == curve.id { selectedCurveID = nil }
        store.deleteStandardCurve(curve)
    }
}

private struct StandardCurveRow: View {
    @EnvironmentObject var theme: ThemeStore
    let curve: StandardCurve

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(curve.displayName)
                    .font(theme.bodyFont(14, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Spacer()
                if let fit = curve.latestRun?.fit {
                    EfficiencyBadge(fit: fit)
                }
            }
            HStack(spacing: 6) {
                if !curve.targetGene.isEmpty {
                    Text(curve.targetGene)
                        .font(theme.bodyFont(11))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                Text(curve.runs.isEmpty ? "No standard curves yet" : "\(curve.runs.count) standard curve\(curve.runs.count == 1 ? "" : "s")")
                    .font(theme.bodyFont(10))
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// "98.4%" in green when within 90–110% and R² ≥ 0.98, orange otherwise.
struct EfficiencyBadge: View {
    @EnvironmentObject var theme: ThemeStore
    let fit: StandardCurveFit

    var body: some View {
        let color: Color = fit.isAcceptable ? .green : .orange
        Text("\(StandardCurveMath.format(fit.efficiencyPercent, decimals: 1))%")
            .font(theme.bodyFont(10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.14)))
            .help("Efficiency \(StandardCurveMath.format(fit.efficiencyPercent, decimals: 1))%, R² \(StandardCurveMath.format(fit.rSquared, decimals: 4)) (latest standard curve)")
    }
}
