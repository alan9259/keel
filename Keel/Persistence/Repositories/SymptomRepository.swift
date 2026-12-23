import Foundation
import SwiftData

@MainActor
protocol SymptomRepositoring {
    func syncBuiltIns()
    func allActive() -> [Symptom]
    func defaultChips() -> [Symptom]
    func grouped() -> [(category: SymptomCategory, symptoms: [Symptom])]
    func search(_ query: String) -> [Symptom]
    @discardableResult
    func findOrCreateCustom(name: String, category: SymptomCategory) -> Symptom
    @discardableResult
    func findOrCreateCustom(name: String, categoryRaw: String) -> Symptom
    func move(_ symptom: Symptom, toCategoryRaw raw: String)
    func remove(_ symptom: Symptom)
    func rename(_ symptom: Symptom, to name: String)
}

@MainActor
struct SymptomRepository: SymptomRepositoring {
    let context: ModelContext
    let ownerID: OwnerIDProvider

    private static let versionKey = "keel.symptomCatalogVersion"

    /// Bring the built-in catalog in line with `SymptomCatalog`, once per version
    /// (and again if the store is empty, e.g. after a restore). Built-ins are
    /// global (`ownerID == ""`, `isCustom == false`).
    ///
    /// Deliberately version-gated rather than run every launch: once she has
    /// moved or removed a chip herself, that stays her call. Giving built-ins their
    /// ids runs every launch: it changes nothing once they have them.
    ///
    /// Before any of that, a store from builds up to 1.0.1 gets its built-ins' ids and a
    /// `SymptomChoice` for each chip she changed (plan P1b), so the catalog step keeps them.
    func syncBuiltIns() {
        let defaults = UserDefaults.standard
        let stored = defaults.integer(forKey: Self.versionKey)
        let existing = (try? context.fetchCount(FetchDescriptor<Symptom>())) ?? 0
        let gaveIDs = (try? Self.giveBuiltInsTheirIDs(in: context)) == true
        let recorded = (try? Self.recordChoices(in: context, ownerID: ownerID())) == true
        if gaveIDs || recorded { try? context.save() }
        guard stored < SymptomCatalog.version || existing == 0 else { return }
        reconcileBuiltIns()
        defaults.set(SymptomCatalog.version, forKey: Self.versionKey)
        // A built-in renamed by the catalog takes its new name's id.
        if (try? Self.giveBuiltInsTheirIDs(in: context)) == true { try? context.save() }
    }

    /// Gives each built-in she has changed a `SymptomChoice`, read from its row: the group it's
    /// in, if that isn't the catalog's, and whether she removed it. Stores and backups from builds
    /// up to 1.0.1 kept her choices only on the rows (plan P1b, D6). A built-in that already has a
    /// choice, or that the catalog dropped, is left as it is. Run after `giveBuiltInsTheirIDs`.
    /// Returns whether anything changed; the caller saves.
    @discardableResult
    nonisolated static func recordChoices(in context: ModelContext, ownerID: String) throws -> Bool {
        var chosen = Set(try context.fetch(FetchDescriptor<SymptomChoice>()).map(\.id))
        let rows = try context.fetch(FetchDescriptor<Symptom>()).filter { !$0.isCustom && $0.deletedAt == nil }
        let names = Set(rows.map { $0.name.lowercased() })
        var changed = false
        for row in rows {
            // Under an earlier name, unless the current one has its own row.
            guard let entry = SymptomCatalog.entry(named: row.name),
                  entry.name.lowercased() == row.name.lowercased() || !names.contains(entry.name.lowercased())
            else { continue }
            let id = SymptomCatalog.builtInID(for: entry.name)
            let moved = row.categoryRaw != entry.category.rawValue
            guard !chosen.contains(id), moved || row.isArchived else { continue }
            context.insert(SymptomChoice(symptomID: id, categoryRaw: moved ? row.categoryRaw : nil,
                                         isHidden: row.isArchived, ownerID: ownerID,
                                         createdAt: row.updatedAt, updatedAt: row.updatedAt))
            chosen.insert(id)
            changed = true
        }
        return changed
    }

    /// Gives every built-in the id its name has on every phone (`SymptomCatalog.builtInID`).
    /// Builds up to 1.0.1 gave each one a random id per phone, so a store or backup from them
    /// holds ids no other phone has (docs/supabase-migration-plan.md, P1b, R2). A check-in links
    /// to its symptoms by relationship, so changing the id keeps every link.
    ///
    /// Two rows for one built-in become one: her check-ins' links move to the row changed last,
    /// and the other row goes (built-ins are reference data, never uploaded). Neither `updatedAt`
    /// nor the sync status changes: this isn't her edit, and the first sync uploads every row
    /// anyway (R14). Returns whether anything changed; the caller saves.
    @discardableResult
    nonisolated static func giveBuiltInsTheirIDs(in context: ModelContext) throws -> Bool {
        let builtIns = try context.fetch(FetchDescriptor<Symptom>()).filter { !$0.isCustom }
        var changed = false
        for (id, rows) in Dictionary(grouping: builtIns, by: { SymptomCatalog.builtInID(for: $0.name) }) {
            // Changed last wins; then the one that already has the id; then a fixed order.
            let ordered = rows.sorted { a, b in
                if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
                if (a.id == id) != (b.id == id) { return a.id == id }
                return a.id.uuidString < b.id.uuidString
            }
            let keeper = ordered[0]
            for other in ordered.dropFirst() {
                for link in other.checkInLinks ?? [] { link.symptom = keeper }
                context.delete(other)
                changed = true
            }
            if keeper.id != id {
                keeper.id = id
                changed = true
            }
        }
        return changed
    }

    private func reconcileBuiltIns() {
        let all = (try? context.fetch(FetchDescriptor<Symptom>())) ?? []
        let choices = Dictionary(((try? context.fetch(FetchDescriptor<SymptomChoice>())) ?? [])
            .filter { $0.deletedAt == nil }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var byName: [String: Symptom] = [:]
        for symptom in all where !symptom.isCustom {
            byName[symptom.name.lowercased()] = symptom
        }

        // Carry history across renamed wording rather than stranding it on a chip
        // she can no longer see.
        for (old, new) in SymptomCatalog.renamed {
            guard let symptom = byName[old.lowercased()], byName[new.lowercased()] == nil else { continue }
            symptom.name = new
            markReferenceData(symptom)
            byName[new.lowercased()] = symptom
            byName[old.lowercased()] = nil
        }

        // The catalog's group and default-chip set, with her choices on top.
        var catalogNames: Set<String> = []
        for entry in SymptomCatalog.builtIn {
            let key = entry.name.lowercased()
            catalogNames.insert(key)
            let choice = choices[SymptomCatalog.builtInID(for: entry.name)]
            if let symptom = byName[key] {
                symptom.categoryRaw = choice?.categoryRaw ?? entry.category.rawValue
                symptom.isArchived = choice?.isHidden ?? symptom.isArchived
                symptom.isDefaultChip = entry.isDefault
                markReferenceData(symptom)
            } else {
                let symptom = Symptom(
                    id: SymptomCatalog.builtInID(for: entry.name),
                    name: entry.name,
                    category: entry.category,
                    isCustom: false,
                    isArchived: choice?.isHidden ?? false,
                    isDefaultChip: entry.isDefault,
                    ownerID: "",
                    syncStatus: .synced // built-ins aren't user data to upload
                )
                symptom.categoryRaw = choice?.categoryRaw ?? entry.category.rawValue
                context.insert(symptom)
            }
        }

        // Built-ins the catalog dropped: archive, never delete, so past check-ins
        // keep their labels.
        for symptom in all where !symptom.isCustom && !symptom.isArchived
            && !catalogNames.contains(symptom.name.lowercased()) {
            symptom.isArchived = true
            markReferenceData(symptom)
        }

        try? context.save()
    }

    /// Built-ins are global reference data (`ownerID == ""`), seeded identically
    /// on every device. Reconciling them must not queue them for upload: there's
    /// nothing to share, and a row with no owner can't satisfy a row-level
    /// ownership rule (`owner_id = auth.uid()`) on the backend.
    private func markReferenceData(_ symptom: Symptom) {
        symptom.updatedAt = .now
        symptom.syncStatus = .synced
    }

    func allActive() -> [Symptom] {
        let descriptor = FetchDescriptor<Symptom>(
            predicate: #Predicate { $0.deletedAt == nil && $0.isArchived == false },
            sortBy: [SortDescriptor(\.name)]
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    /// The small, fast set shown before "more": her most-logged symptoms first
    /// (any symptom she has logged, including custom and sensitive ones), then the
    /// catalog default chips to fill out the set. With no history yet it reads in
    /// the familiar catalog order, and it adapts from her very first logs. The
    /// ordering is the pure `rankedQuickChipIDs` so it's unit-tested without SwiftData.
    func defaultChips() -> [Symptom] {
        let active = allActive()
        let candidates = active.map {
            QuickChipCandidate(id: $0.id, name: $0.name, isDefaultChip: $0.isDefaultChip)
        }
        // Keep the row a sensible size, matching the number of default chips.
        let limit = max(candidates.lazy.filter(\.isDefaultChip).count, 1)
        let ordered = Self.rankedQuickChipIDs(candidates: candidates, counts: usageCounts(), limit: limit)
        let byID = Dictionary(active.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ordered.compactMap { byID[$0] }
    }

    /// A lightweight view of a symptom for the pure quick-chip ranking.
    struct QuickChipCandidate {
        let id: UUID
        let name: String
        let isDefaultChip: Bool
    }

    /// Orders the quick-pick chips: her most-logged symptoms first (by how many
    /// check-ins each appears on), then the catalog default chips. Any symptom she
    /// has actually logged is eligible even when it isn't a default chip, so a
    /// frequent custom or less-common symptom surfaces to the front instead of
    /// staying buried under "more". Ties fall back to default-chips-first, then
    /// catalog order, then name, so a fresh account (all counts zero) reads in the
    /// familiar editorial order. Capped at `limit` to keep the row a sensible size.
    nonisolated static func rankedQuickChipIDs(
        candidates: [QuickChipCandidate],
        counts: [UUID: Int],
        limit: Int
    ) -> [UUID] {
        let eligible = candidates.filter { $0.isDefaultChip || (counts[$0.id] ?? 0) > 0 }
        let ranked = eligible.sorted { a, b in
            let ca = counts[a.id] ?? 0, cb = counts[b.id] ?? 0
            if ca != cb { return ca > cb }
            if a.isDefaultChip != b.isDefaultChip { return a.isDefaultChip }
            let ra = SymptomCatalog.defaultRank(of: a.name), rb = SymptomCatalog.defaultRank(of: b.name)
            if ra != rb { return ra < rb }
            return a.name < b.name
        }
        return Array(ranked.prefix(max(limit, 0)).map(\.id))
    }

    /// How many check-ins each symptom has been logged on.
    func usageCounts() -> [UUID: Int] {
        let descriptor = FetchDescriptor<CheckInSymptom>(predicate: #Predicate { $0.deletedAt == nil })
        let links = (try? context.fetch(descriptor)) ?? []
        return links.reduce(into: [UUID: Int]()) { counts, link in
            guard let id = link.symptomID else { return }
            counts[id, default: 0] += 1
        }
    }

    func grouped() -> [(category: SymptomCategory, symptoms: [Symptom])] {
        let all = allActive()
        return SymptomCategory.allCases
            .sorted { $0.sortOrder < $1.sortOrder }
            .compactMap { category in
                let matches = all.filter { $0.category == category }
                return matches.isEmpty ? nil : (category, matches)
            }
    }

    func search(_ query: String) -> [Symptom] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return allActive() }
        return allActive().filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    /// Move to another group (drag and drop in the picker's edit mode). For a built-in that's her
    /// choice, kept as its own record (plan P1b, D6); her own symptom's row is hers to change.
    /// Saves.
    func move(_ symptom: Symptom, toCategoryRaw raw: String) {
        guard symptom.categoryRaw != raw else { return }
        if symptom.isCustom {
            symptom.categoryRaw = raw
            symptom.touch()
        } else {
            let catalogGroup = SymptomCatalog.entry(named: symptom.name)?.category.rawValue
            choose(symptom) { $0.categoryRaw = raw == catalogGroup ? nil : raw }
            symptom.categoryRaw = raw
            markReferenceData(symptom)
        }
        try? context.save()
    }

    /// Rename her own symptom (Android `rename`). A built-in keeps its name: it's the catalog key
    /// its id comes from (plan P1b). An empty name changes nothing. Saves.
    func rename(_ symptom: Symptom, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard symptom.isCustom, !trimmed.isEmpty, trimmed != symptom.name else { return }
        symptom.name = trimmed
        symptom.touch()
        try? context.save()
    }

    /// "Remove from list": archived, so past check-ins keep it. For a built-in that's her choice,
    /// as with `move`. Saves.
    func remove(_ symptom: Symptom) {
        if symptom.isCustom {
            symptom.isArchived = true
            symptom.touch()
        } else {
            choose(symptom) { $0.isHidden = true }
            symptom.isArchived = true
            markReferenceData(symptom)
        }
        try? context.save()
    }

    /// Her choice for a built-in, made from how its row looks now if she has none yet, then
    /// changed and queued to upload.
    private func choose(_ symptom: Symptom, _ change: (SymptomChoice) -> Void) {
        let id = symptom.id
        let existing = try? context.fetch(FetchDescriptor<SymptomChoice>(predicate: #Predicate { $0.id == id })).first
        let choice = existing ?? {
            let catalogGroup = SymptomCatalog.entry(named: symptom.name)?.category.rawValue
            let made = SymptomChoice(symptomID: id,
                                     categoryRaw: symptom.categoryRaw == catalogGroup ? nil : symptom.categoryRaw,
                                     isHidden: symptom.isArchived, ownerID: ownerID())
            context.insert(made)
            return made
        }()
        change(choice)
        choice.deletedAt = nil
        choice.touch()
    }

    @discardableResult
    func findOrCreateCustom(name: String, category: SymptomCategory) -> Symptom {
        findOrCreateCustom(name: name, categoryRaw: category.rawValue)
    }

    /// Same, but the category is a raw string so user-created categories work.
    @discardableResult
    func findOrCreateCustom(name: String, categoryRaw: String) -> Symptom {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = allActive().first(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) {
            return match
        }
        let symptom = Symptom(
            name: trimmed,
            category: .body,
            isCustom: true,
            ownerID: ownerID()
        )
        symptom.categoryRaw = categoryRaw
        context.insert(symptom)
        try? context.save()
        return symptom
    }
}
