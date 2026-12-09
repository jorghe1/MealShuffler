import Foundation

// MARK: - Hybrid Logical Clock (ADR 0001)

/// Monotonic, tie-broken logical clock for per-entity and per-field conflict resolution.
///
/// Phone clocks drift and households are not synchronised to an NTP server; an HLC still
/// orders like wall time, never moves backwards on one device, and breaks ties deterministically
/// by device ID so every device picks the same winner.
struct HLC: Codable, Hashable, Comparable, Sendable {
    var wallMillis: Int64
    var counter: Int
    var deviceID: UUID

    static func initial(at date: Date = .now, deviceID: UUID) -> HLC {
        HLC(wallMillis: Int64((date.timeIntervalSince1970 * 1000).rounded()), counter: 0, deviceID: deviceID)
    }

    /// Advances the local clock for a new local write.
    func next(now: Date = .now, deviceID: UUID) -> HLC {
        let physical = Int64((now.timeIntervalSince1970 * 1000).rounded())
        if physical > wallMillis {
            return HLC(wallMillis: physical, counter: 0, deviceID: deviceID)
        }
        return HLC(wallMillis: wallMillis, counter: counter + 1, deviceID: deviceID)
    }

    /// Advances the local clock upon receiving a remote clock so subsequent local edits sort after it.
    func merged(with remote: HLC, now: Date = .now, deviceID: UUID) -> HLC {
        let physical = Int64((now.timeIntervalSince1970 * 1000).rounded())
        let maxWall = max(physical, max(wallMillis, remote.wallMillis))
        let nextCounter: Int
        if maxWall == wallMillis && maxWall == remote.wallMillis {
            nextCounter = max(counter, remote.counter) + 1
        } else if maxWall == wallMillis {
            nextCounter = counter + 1
        } else if maxWall == remote.wallMillis {
            nextCounter = remote.counter + 1
        } else {
            nextCounter = 0
        }
        return HLC(wallMillis: maxWall, counter: nextCounter, deviceID: deviceID)
    }

    static func < (lhs: HLC, rhs: HLC) -> Bool {
        if lhs.wallMillis != rhs.wallMillis { return lhs.wallMillis < rhs.wallMillis }
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.deviceID.uuidString < rhs.deviceID.uuidString
    }
}

/// Shared sync metadata carried by every synced entity (ADR 0001).
struct EntityMeta: Codable, Hashable, Sendable {
    var createdAt: Date
    /// Clock when the entity was originally created; fallback for fields not yet individually touched
    /// so touching one field never bumps the clock of untouched sibling fields.
    var baseClock: HLC?
    var modifiedAt: HLC
    var modifiedBy: UUID
    /// Soft delete tombstone; synced entities are never hard-deleted.
    var deletedAt: Date?
    /// Per-field HLC timestamps for field-level last-writer-wins merges.
    var fieldClocks: [String: HLC]

    var isDeleted: Bool { deletedAt != nil }
    var effectiveBaseClock: HLC { baseClock ?? modifiedAt }

    init(
        createdAt: Date = .now,
        modifiedAt: HLC,
        modifiedBy: UUID,
        deletedAt: Date? = nil,
        fieldClocks: [String: HLC] = [:],
        baseClock: HLC? = nil
    ) {
        self.createdAt = createdAt
        self.baseClock = baseClock ?? modifiedAt
        self.modifiedAt = modifiedAt
        self.modifiedBy = modifiedBy
        self.deletedAt = deletedAt
        self.fieldClocks = fieldClocks
    }

    func clock(for field: String) -> HLC {
        fieldClocks[field] ?? effectiveBaseClock
    }

    mutating func touch(fields: [String], clock: HLC) {
        if baseClock == nil { baseClock = modifiedAt }
        if clock >= modifiedAt {
            modifiedAt = clock
            modifiedBy = clock.deviceID
        }
        for field in fields {
            fieldClocks[field] = clock
        }
    }
}

// MARK: - Date-Keyed Plan Identity

/// Calendar-independent local date key (`yyyy-MM-dd`), replacing `(weekStart, Weekday)` pairs
/// so phones in different time zones or Sunday/Monday locales refer to the same day.
struct SyncDayKey: Codable, Hashable, Comparable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static func from(date: Date, calendar: Calendar = .current) -> SyncDayKey {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return SyncDayKey(rawValue: String(format: "%04d-%02d-%02d", year, month, day))
    }

    func date(calendar: Calendar = .current) -> Date? {
        let parts = rawValue.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func < (lhs: SyncDayKey, rhs: SyncDayKey) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum SyncPlanOrigin: String, Codable, Hashable, Sendable {
    /// Generated automatically when a week turned over.
    case rollover
    /// Explicitly chosen, locked, edited or shuffled by a person.
    case user
}

// MARK: - Core Sync Entities (ADR 0001)

/// One calendar day of dinner planning, combining `PlannedMeal` and `DayPlanContext`.
struct SyncPlanDay: Identifiable, Codable, Hashable {
    static let dinnerUnitField = "dinnerUnit"
    static let lockField = "isLocked"
    static let cookField = "cookMemberID"
    static let dinersField = "diners"
    static let extraServingsField = "extraServings"
    static let attendanceField = "attendingMemberIDs"
    static let prepLimitField = "maximumPrepMinutes"

    var id: String { "day-\(dayKey.rawValue)" }
    var dayKey: SyncDayKey
    var weekday: Weekday

    // Dinner unit (merged atomically so A's dish never pairs with B's servings)
    var mealID: UUID?
    var kind: PlannedMealKind
    var servings: Int
    var portionScale: Double?
    var freezerBatchID: UUID?
    var freezerConsumed: Bool?

    // Independent per-day context fields
    var isLocked: Bool
    var diners: Int
    var extraServings: Int
    var maximumPrepMinutes: Int?
    var mode: DayDinnerMode
    var leftoverSourceDay: Weekday?
    var attendingMemberIDs: Set<UUID>?
    var cookMemberID: UUID?

    var origin: SyncPlanOrigin
    var recipeSnapshot: Meal?
    var meta: EntityMeta
}

/// Per-item grocery state, keyed by `(shoppingPeriodID, groceryKey)` so two shoppers
/// ticking different items never conflict.
struct SyncShoppingMark: Identifiable, Codable, Hashable, Sendable {
    static let checkedField = "checked"
    static let stockedField = "stocked"

    var id: String { "shop-\(periodID)-\(groceryKey)" }
    var periodID: String
    var groceryKey: String
    var checked: Bool
    var stocked: Bool
    var meta: EntityMeta
}

/// Set-membership record (`isOn = false` rather than absence, so removals sync cleanly).
struct SyncFlagRecord: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var isOn: Bool
    var meta: EntityMeta
}

/// Append-only freezer consumption log: remaining portions = `initialPortions - sum(uses)`.
struct SyncFreezerUse: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var batchID: UUID
    var portions: Double
    var usedAt: Date
    var deviceID: UUID

    static func remainingPortions(initial: Double, uses: [SyncFreezerUse], batchID: UUID) -> Double {
        let used = uses.filter { $0.batchID == batchID }.reduce(0.0) { $0 + $1.portions }
        return initial - used
    }
}

/// Single-writer claim for a rolled-over week (ADR 0001 §5).
struct SyncWeekClaim: Identifiable, Codable, Hashable, Sendable {
    var id: String { "week-\(weekStartKey.rawValue)" }
    var weekStartKey: SyncDayKey
    var generatorVersion: Int
    var seed: UInt64
    var rolledBy: UUID
    var meta: EntityMeta
}

/// Complete entity-shaped export of a household, ready for SQLite / `CKSyncEngine` adapters.
struct EntitySnapshot: Codable, Hashable {
    static let currentVersion = 1

    var schemaVersion: Int = currentVersion
    var householdID: UUID
    var householdName: String
    var householdSize: Int
    var weekStartsOn: Int
    var timeZoneID: String
    var members: [HouseholdMember]
    var meals: [Meal]
    var rules: [PlanningRule]
    var planDays: [SyncPlanDay]
    var weekClaims: [SyncWeekClaim]
    var shoppingMarks: [SyncShoppingMark]
    var favorites: [SyncFlagRecord]
    var staples: [SyncFlagRecord]
    var freezerBatches: [FreezerBatch]
    var freezerUses: [SyncFreezerUse]
    var feedbackEvents: [MealFeedbackEvent]
}

// MARK: - Merge Policies (ADR 0001 §4)

struct PlanDayMergeResult: Hashable {
    let merged: SyncPlanDay
    /// True when a remote shuffle tried to replace a day already marked cooked locally.
    let protectedCookedDay: Bool
}

enum EntityMergePolicy {
    /// Merges two replicas of the same calendar day following ADR 0001's three domain rules:
    /// 1. `.user` origin beats `.rollover` regardless of clock.
    /// 2. Dinner unit (`mealID`, `kind`, `servings`, `portionScale`, `freezerBatchID`,
    ///    `freezerConsumed`, `mode`, `leftoverSourceDay`) merges atomically.
    /// 3. A day already cooked locally is never overwritten by a remote dinner replacement.
    static func merge(
        local: SyncPlanDay,
        remote: SyncPlanDay,
        isLocallyCooked: Bool = false
    ) -> PlanDayMergeResult {
        var result = local
        var protectedCooked = false

        let remoteChangesDinner = remote.mealID != local.mealID || remote.kind != local.kind
        let remoteWinsDinner: Bool
        if isLocallyCooked && remoteChangesDinner {
            remoteWinsDinner = false
            protectedCooked = true
        } else if local.origin != remote.origin {
            remoteWinsDinner = remote.origin == .user
        } else {
            remoteWinsDinner = remote.meta.clock(for: SyncPlanDay.dinnerUnitField)
                > local.meta.clock(for: SyncPlanDay.dinnerUnitField)
        }

        if remoteWinsDinner {
            result.mealID = remote.mealID
            result.kind = remote.kind
            result.servings = remote.servings
            result.portionScale = remote.portionScale
            result.freezerBatchID = remote.freezerBatchID
            result.freezerConsumed = remote.freezerConsumed
            result.mode = remote.mode
            result.leftoverSourceDay = remote.leftoverSourceDay
            result.origin = remote.origin
            result.recipeSnapshot = remote.recipeSnapshot ?? local.recipeSnapshot
            result.meta.fieldClocks[SyncPlanDay.dinnerUnitField] = remote.meta.clock(for: SyncPlanDay.dinnerUnitField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.dinnerUnitField] = local.meta.clock(for: SyncPlanDay.dinnerUnitField)
            if local.recipeSnapshot == nil, let snapshot = remote.recipeSnapshot {
                result.recipeSnapshot = snapshot
            }
        }

        if remote.meta.clock(for: SyncPlanDay.lockField) > local.meta.clock(for: SyncPlanDay.lockField) {
            result.isLocked = remote.isLocked
            result.meta.fieldClocks[SyncPlanDay.lockField] = remote.meta.clock(for: SyncPlanDay.lockField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.lockField] = local.meta.clock(for: SyncPlanDay.lockField)
        }
        if remote.meta.clock(for: SyncPlanDay.cookField) > local.meta.clock(for: SyncPlanDay.cookField) {
            result.cookMemberID = remote.cookMemberID
            result.meta.fieldClocks[SyncPlanDay.cookField] = remote.meta.clock(for: SyncPlanDay.cookField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.cookField] = local.meta.clock(for: SyncPlanDay.cookField)
        }
        if remote.meta.clock(for: SyncPlanDay.dinersField) > local.meta.clock(for: SyncPlanDay.dinersField) {
            result.diners = remote.diners
            result.meta.fieldClocks[SyncPlanDay.dinersField] = remote.meta.clock(for: SyncPlanDay.dinersField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.dinersField] = local.meta.clock(for: SyncPlanDay.dinersField)
        }
        if remote.meta.clock(for: SyncPlanDay.extraServingsField) > local.meta.clock(for: SyncPlanDay.extraServingsField) {
            result.extraServings = remote.extraServings
            result.meta.fieldClocks[SyncPlanDay.extraServingsField] = remote.meta.clock(for: SyncPlanDay.extraServingsField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.extraServingsField] = local.meta.clock(for: SyncPlanDay.extraServingsField)
        }
        if remote.meta.clock(for: SyncPlanDay.attendanceField) > local.meta.clock(for: SyncPlanDay.attendanceField) {
            result.attendingMemberIDs = remote.attendingMemberIDs
            result.meta.fieldClocks[SyncPlanDay.attendanceField] = remote.meta.clock(for: SyncPlanDay.attendanceField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.attendanceField] = local.meta.clock(for: SyncPlanDay.attendanceField)
        }
        if remote.meta.clock(for: SyncPlanDay.prepLimitField) > local.meta.clock(for: SyncPlanDay.prepLimitField) {
            result.maximumPrepMinutes = remote.maximumPrepMinutes
            result.meta.fieldClocks[SyncPlanDay.prepLimitField] = remote.meta.clock(for: SyncPlanDay.prepLimitField)
        } else {
            result.meta.fieldClocks[SyncPlanDay.prepLimitField] = local.meta.clock(for: SyncPlanDay.prepLimitField)
        }

        if remote.meta.modifiedAt > result.meta.modifiedAt {
            result.meta.modifiedAt = remote.meta.modifiedAt
            result.meta.modifiedBy = remote.meta.modifiedBy
        }
        result.meta.baseClock = min(local.meta.effectiveBaseClock, remote.meta.effectiveBaseClock)
        result.meta.createdAt = min(local.meta.createdAt, remote.meta.createdAt)
        return PlanDayMergeResult(merged: result, protectedCookedDay: protectedCooked)
    }

    /// Per-field LWW on shopping item marks (`checked` and `stocked` merge independently).
    static func merge(local: SyncShoppingMark, remote: SyncShoppingMark) -> SyncShoppingMark {
        var result = local
        let localChecked = local.meta.clock(for: SyncShoppingMark.checkedField)
        let remoteChecked = remote.meta.clock(for: SyncShoppingMark.checkedField)
        if remoteChecked > localChecked {
            result.checked = remote.checked
            result.meta.fieldClocks[SyncShoppingMark.checkedField] = remoteChecked
        } else {
            result.meta.fieldClocks[SyncShoppingMark.checkedField] = localChecked
        }

        let localStocked = local.meta.clock(for: SyncShoppingMark.stockedField)
        let remoteStocked = remote.meta.clock(for: SyncShoppingMark.stockedField)
        if remoteStocked > localStocked {
            result.stocked = remote.stocked
            result.meta.fieldClocks[SyncShoppingMark.stockedField] = remoteStocked
        } else {
            result.meta.fieldClocks[SyncShoppingMark.stockedField] = localStocked
        }

        if remote.meta.modifiedAt > result.meta.modifiedAt {
            result.meta.modifiedAt = remote.meta.modifiedAt
            result.meta.modifiedBy = remote.meta.modifiedBy
        }
        result.meta.baseClock = min(local.meta.effectiveBaseClock, remote.meta.effectiveBaseClock)
        result.meta.createdAt = min(local.meta.createdAt, remote.meta.createdAt)
        return result
    }

    /// LWW on set-membership records (`Favorite`, `Staple`, `CollectionItem`).
    static func merge(local: SyncFlagRecord, remote: SyncFlagRecord) -> SyncFlagRecord {
        remote.meta.modifiedAt > local.meta.modifiedAt ? remote : local
    }

    /// Append-only union by ID for freezer portion consumption logs.
    static func mergeFreezerUses(_ local: [SyncFreezerUse], _ remote: [SyncFreezerUse]) -> [SyncFreezerUse] {
        var byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in remote where byID[entry.id] == nil {
            byID[entry.id] = entry
        }
        return byID.values.sorted {
            if $0.usedAt != $1.usedAt { return $0.usedAt < $1.usedAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// Append-only union by ID with deterministic age-based pruning for cooking feedback logs.
    static func mergeFeedback(
        _ local: [MealFeedbackEvent],
        _ remote: [MealFeedbackEvent],
        limit: Int = 2_000
    ) -> [MealFeedbackEvent] {
        var byID = Dictionary(local.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for event in remote where byID[event.id] == nil {
            byID[event.id] = event
        }
        let sorted = byID.values.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            return $0.id.uuidString < $1.id.uuidString
        }
        return Array(sorted.prefix(max(0, limit)))
    }
}
