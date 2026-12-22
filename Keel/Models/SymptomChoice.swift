import Foundation
import SwiftData

/// Her choice for a built-in symptom: the group she moved it to, or that she removed it from her
/// list (plan P1b, D6). Built-ins are reference data, the same on every phone (`Symptom` with
/// `isCustom == false`); this is the part that's hers, kept apart so a catalog update never undoes
/// it and so it can sync as her own small record. One per built-in she has changed; the built-in's
/// row shows its effect (`SymptomRepository`). Her own symptoms need none: their rows are hers.
@Model
final class SymptomChoice: Syncable {
    /// The built-in's id (`SymptomCatalog.builtInID`), so there's one choice per built-in.
    var id: UUID = UUID()
    /// The group she moved it to (a built-in group's raw value or one she made); nil keeps the
    /// catalog's group.
    var categoryRaw: String?
    /// She removed it from her list ("Remove" in the picker).
    var isHidden: Bool = false

    // Syncable
    var ownerID: String = ""
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    var deletedAt: Date?
    var syncStatusRaw: String = SyncStatus.pendingUpload.rawValue

    init(
        symptomID: UUID,
        categoryRaw: String? = nil,
        isHidden: Bool = false,
        ownerID: String,
        createdAt: Date = Date.now,
        updatedAt: Date = Date.now
    ) {
        self.id = symptomID
        self.categoryRaw = categoryRaw
        self.isHidden = isHidden
        self.ownerID = ownerID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
