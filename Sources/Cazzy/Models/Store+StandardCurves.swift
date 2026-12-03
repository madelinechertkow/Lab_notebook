import Foundation

extension NoteStore {
    @discardableResult
    func createStandardCurve(name: String = "Untitled Primer Pair", linkedTo protocolID: UUID? = nil) -> StandardCurve {
        var curve = StandardCurve(name: name)
        if let protocolID { curve.linkedProtocolIDs = [protocolID] }
        standardCurves.append(curve)
        save()
        return curve
    }

    func updateStandardCurve(_ curve: StandardCurve) {
        guard let index = standardCurves.firstIndex(where: { $0.id == curve.id }) else { return }
        var updated = curve
        // Unchanged apart from the timestamp (e.g. flushing when the editor closes) — no save.
        updated.updatedAt = standardCurves[index].updatedAt
        guard standardCurves[index] != updated else { return }
        updated.updatedAt = Date()
        standardCurves[index] = updated
        save()
    }

    func deleteStandardCurve(_ curve: StandardCurve) {
        standardCurves.removeAll { $0.id == curve.id }
        save()
    }

    /// Primer pairs linked to a protocol, by name.
    func standardCurves(linkedTo protocolID: UUID) -> [StandardCurve] {
        standardCurves
            .filter { $0.linkedProtocolIDs.contains(protocolID) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func setStandardCurve(_ curveID: UUID, linked: Bool, to protocolID: UUID) {
        guard let index = standardCurves.firstIndex(where: { $0.id == curveID }) else { return }
        var ids = standardCurves[index].linkedProtocolIDs.filter { $0 != protocolID }
        if linked { ids.append(protocolID) }
        guard ids != standardCurves[index].linkedProtocolIDs else { return }
        standardCurves[index].linkedProtocolIDs = ids
        save()
    }

    /// Whether a protocol shows an optional section: added from the menu, or (for standard
    /// curves) already holding linked primer pairs, so nothing linked is ever hidden.
    func protocolShows(_ addOn: ProtocolAddOn, _ protocolItem: LabProtocol) -> Bool {
        if protocolItem.hasAddOn(addOn) { return true }
        switch addOn {
        case .standardCurves: return !standardCurves(linkedTo: protocolItem.id).isEmpty
        }
    }

    func addProtocolAddOn(_ addOn: ProtocolAddOn, to protocolID: UUID) {
        guard let index = protocols.firstIndex(where: { $0.id == protocolID }),
              !protocols[index].hasAddOn(addOn) else { return }
        protocols[index].addOns.append(addOn.rawValue)
        save()
    }

    /// Takes the section off the protocol. For standard curves the primer pairs are only
    /// unlinked from this protocol — they stay in the Standard Curves library.
    func removeProtocolAddOn(_ addOn: ProtocolAddOn, from protocolID: UUID) {
        guard let index = protocols.firstIndex(where: { $0.id == protocolID }) else { return }
        protocols[index].addOns.removeAll { $0 == addOn.rawValue }
        switch addOn {
        case .standardCurves:
            for curveIndex in standardCurves.indices {
                standardCurves[curveIndex].linkedProtocolIDs.removeAll { $0 == protocolID }
            }
        }
        save()
    }
}
