import FluentKit
import Vapor

/// Property-wrapper backing storage is reflected with a leading underscore
/// (e.g. `_title`); the JSON key is the Swift property name (`title`).
private func fillableKeyName(_ label: String) -> String {
    label.hasPrefix("_") ? String(label.dropFirst()) : label
}

/// A DTO that mass-assigns decoded request values onto a Fluent model —
/// with `fill` / `update` methods and exact absent/null/value tracking per
/// field.
///
/// Subclass and declare fillable fields:
///
/// ```swift
/// final class TodoPatch: FillableDTO<Todo> {
///     @FillableField(\Todo.$title) var title: String??      // non-nullable column
///     @FillableField(\Todo.$note) var note: String??        // nullable column
///
///     override func validate(_ validations: inout Validations) { ... }
///     override func willApply(
///         to todo: Todo, on database: any Database, validations: ValidationCollector
///     ) async throws { ... }
/// }
///
/// // Controller:
/// let patch = try req.content.decode(TodoPatch.self)   // decodes + validates
/// let todo = try await Todo.findOrFail(req.parameters.get("todoID"), on: req.db)
/// try await todo.update(patch, on: req.db)             // hooks → apply → save
/// // or stage in memory first:
/// try todo.fill(patch)                                 // apply only, no database
/// ```
open class FillableDTO<Model>: Codable, @unchecked Sendable
    where Model: FluentKit.Model
{
    // The no-arg initializer is required (and called from the decoding init
    // below): every wrapper starts in its "absent" (`.none`) state.
    public required init() {}

    /// Decodes each fillable field that is present in the payload. Absent keys
    /// are left in their initialized (`.none`) state, so "missing" stays
    /// distinct from "explicit null" (`.some(nil)`).
    public required convenience init(from decoder: any Decoder) throws {
        // Plain init first, so the wrappers exist; reflection over the
        // subclass's stored properties then finds every field, including
        // ones declared in the DTO subclass (not in this base class).
        self.init()
        let container = try decoder.container(keyedBy: DynamicKey.self)
        let fields = self.fields

        // `container.contains` is the presence check: absent keys keep
        // their initialized `.none` state instead of being decoded.
        for (key, field) in fields {
            guard let codingKey = DynamicKey(stringValue: key), container.contains(codingKey) else { continue }

            // Hand the raw value container to the wrapper, which knows how
            // to tell null apart from a value for its own type.
            let sub = try container.superDecoder(forKey: codingKey)
            do {
                try field.decode(from: sub)
            } catch {
                // Re-wrap with the JSON key so decode failures read well
                // in client-facing error messages.
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath + [codingKey],
                    debugDescription: "Could not decode fillable field '\(key)'",
                    underlyingError: error
                ))
            }
        }

        // Run the DTO's validations against the original decoder. Required
        // fields get a presence check, explicit nulls on non-nullable columns
        // get a "cannot be null" failure, and throwing parsers get a
        // field-specific failure. Guarded fields skip the automatic null and
        // parsing checks because the subclass assigns them itself. Then the
        // DTO's own declarative and imperative rules run. Everything aggregates
        // into one `ValidationsError`.
        var validations = Validations()
        for (key, field) in fields {
            if field.isRequired {
                field.addRequiredValidation(key, to: &validations)
            }
            // Guarded fields are assigned by the subclass, so they handle null
            // themselves instead of getting the automatic non-nullable check.
            if !field.isGuarded, field.isNull, !field.isNullable {
                validations.add(
                    .key(key),
                    result: FillableValidationFailure("cannot be null")
                )
            }
            field.addParsingValidation(key, to: &validations)
        }
        self.validate(&validations)
        try validations.validate(decoder).assert()
    }

    // Encoding mirrors decoding, but only emits fields that are present —
    // an absent field is skipped entirely rather than encoded as null.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        for (key, field) in self.fields where field.isPresent {
            guard let codingKey = DynamicKey(stringValue: key) else { continue }
            try field.encode(to: container.superEncoder(forKey: codingKey))
        }
    }

    /// Every fillable field paired with its JSON key. Enumerates the same
    /// reflected properties as decoding and encoding.
    public var fields: [(key: String, field: any AnyFillableField)] {
        Mirror(reflecting: self).children.compactMap { label, value in
            guard let label, let field = value as? any AnyFillableField else { return nil }
            return (fillableKeyName(label), field)
        }
    }

    /// The database field keys that were present in the decoded payload
    /// (including explicit nulls). Useful for logging or conditional logic.
    public var presentKeys: [FieldKey] {
        self.fields.compactMap { $0.field.isPresent ? $0.field.fieldKey : nil }
    }

    /// Validates the DTO at decode time. Add declarative per-field rules with
    /// `validations.add(...)` and record imperative/cross-field failures with
    /// `validations.fail(...)`. All failures are aggregated into a single
    /// `ValidationsError` before the DTO is returned from `init(from:)`.
    /// Required presence, explicit-null-on-non-nullable, and parsing checks
    /// are added automatically before this hook runs. Wrapped properties still
    /// contain raw decoded values; inspect a field's projected `parsed` for its
    /// parsed value or parsing error.
    ///
    /// Absent fields have a `nil` outer optional and must be ignored by
    /// imperative checks. Declarative rules default to `required: true` in
    /// Vapor; pass `required: false` for optional patch fields.
    ///
    /// Fields marked `@FillableField(required: true)` already have their
    /// presence checked before this hook runs; use `required: false` on their
    /// value validators here to avoid duplicate "is required" failures.
    open func validate(_ validations: inout Validations) {}

    /// Hook for database-dependent work — uniqueness checks, existence checks,
    /// relation resolution via `set(_:to:)`. Runs after the DTO's values have
    /// been applied and before the model is saved. Only called by
    /// ``update(_:on:)``.
    ///
    /// Record failures with `validations.fail(...)`. The collector supports
    /// imperative failures only; declarative rules belong in ``validate(_:)``.
    /// Failures are aggregated into a regular validation error after this hook
    /// returns and before the model is saved. The model may already have been
    /// mutated in memory, but it is not saved.
    open func willApply(
        to model: Model,
        on database: any Database,
        validations: ValidationCollector
    ) async throws {}

    /// Applies all unguarded fillable fields to the model. Identifier fields
    /// and nulls targeting required columns are rejected. Stored parsing
    /// results are reused; manually constructed or subsequently modified DTOs
    /// parse lazily and can still throw directly from this method.
    open func apply(to model: Model) throws {
        // Changing the primary key is never a mass-assignment concern, so the
        // model's id keys are collected once and checked per field.
        let idKeys = Set(model._$idKeys)

        // The same reflection walk as decoding, minus guarded fields —
        // guarded fields are the DTO's own responsibility.
        for (_, value) in Mirror(reflecting: self).children {
            guard let field = value as? any AnyFillableField, !field.isGuarded else { continue }
            if idKeys.contains(field.fieldKey) {
                throw Abort(.badRequest, reason: "The model's identifier cannot be mass-assigned.")
            }
            try field.apply(to: model)
        }
    }

    /// `fill`: apply values to the model instance. Never touches the database,
    /// so `willApply` does not run. Validation already ran at decode time.
    public func fill(_ model: Model) throws {
        // Assign every present, unguarded field onto the model instance.
        // Fields end up with "input" provenance, so a later `save()` writes
        // exactly the columns that were touched.
        try self.apply(to: model)
    }

    /// `update`: run database hooks, check their validations, and save in one go.
    /// Decode-time validation already ran. Saving is skipped when nothing
    /// changed; creating an empty model is rejected.
    public func update(_ model: Model, on database: any Database) async throws {
        // Stage the present fields in memory, then run DB-dependent hooks.
        try self.fill(model)

        // DB-dependent work (uniqueness checks, relation resolution) happens
        // here, where the database is available and before anything is saved.
        let validations = ValidationCollector()
        try await self.willApply(to: model, on: database, validations: validations)

        // Check failures recorded by `willApply` before saving.
        try validations.assertValid()

        // No pending changes? For an existing model that's a clean no-op;
        // for a fresh model it means the body was empty — reject that.
        guard model.hasChanges else {
            if model._$idExists { return }
            throw Abort(.badRequest, reason: "Nothing to create — the body contained no values.")
        }

        // save() routes to update or create depending on the model's id,
        // and runs middleware and timestamp handling like any other save.
        try await model.save(on: database)
    }
}

// MARK: - Model sugar

public extension FluentKit.Model {
    /// Assigns a possibly-absent/null fillable value to a queryable property.
    ///
    /// - `nil` (outer optional): no-op, the property is left untouched.
    /// - `.some(nil)`: writes `NULL` (optional-backed properties only).
    /// - `.some(value)`: writes the value.
    ///
    /// Used by guarded fields, typically from `FillableDTO.willApply(to:on:validations:)`.
    func set<Property: QueryableProperty, Patched: Codable & Sendable>(
        _ value: Patched??,
        to keyPath: KeyPath<Self, Property>,
        parsing: @escaping (Patched) throws -> Property.Value = { $0 as! Property.Value }
    ) throws where Property.Model == Self {
        // The outer optional is the presence marker, identical to the DTO
        // semantics: `.none` means "leave it alone".
        guard let present = value else { return }

        // Resolve the property instance on *this* model and guard the id.
        let property = self[keyPath: keyPath]
        let idKeys = Set(Self.init()._$idKeys)
        if idKeys.contains(property.path[0]) {
            throw Abort(.badRequest, reason: "The model's identifier cannot be mass-assigned.")
        }

        if let value = present {
            // A real value — record it as a pending change.
            property.value = try parsing(value)
        } else if Property.Value.self is any FluentKit.AnyOptionalType.Type {
            // Explicit null on a nullable column → SQL NULL.
            let nilValue = (Property.Value.self as! any FluentKit.AnyOptionalType.Type).nil as! Property.Value
            property.value = .some(nilValue)
        } else {
            // Explicit null on a required column is a client error.
            throw Abort(.badRequest, reason: "Cannot set '\(property.path[0].description)' to null because it is not optional.")
        }
    }

    /// Convenience for `FillableDTO.fill(_:)`.
    func fill(_ dto: FillableDTO<Self>) throws {
        try dto.fill(self)
    }

    /// Convenience for `FillableDTO.update(_:on:)`.
    func update(_ dto: FillableDTO<Self>, on database: any Database) async throws {
        try await dto.update(self, on: database)
    }
}