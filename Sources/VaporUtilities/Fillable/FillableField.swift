import Foundation
import FluentKit
import Vapor

/// Type-erased view of a ``FillableField``, so ``FillableDTO`` can enumerate
/// fields via reflection without knowing their static types.
public protocol AnyFillableField {
    /// Whether the decoded request body explicitly contained this field
    /// (a `null` value counts as present).
    var isPresent: Bool { get }
    /// Whether the field was present in the body with an explicit `null`.
    var isNull: Bool { get }
    /// Whether the field is guarded — decoded and validated, but not
    /// auto-applied. Guarded fields are assigned by hand, typically via
    /// ``FillableDTO/willApply(to:on:validations:)`` and `Model.set(_:to:)`.
    var isGuarded: Bool { get }
    /// Whether the field must appear in the request body. Presence is enforced
    /// at decode time through Vapor's `Validations`; a required field may still
    /// be explicitly `null` if its column is nullable.
    var isRequired: Bool { get }
    /// Whether the target column accepts `null` (i.e. `Property.Value` is an
    /// optional type).
    var isNullable: Bool { get }
    /// The database field key this field maps to.
    var fieldKey: FieldKey { get }

    /// Adds this field's presence requirement to a Vapor `Validations` set, so
    /// a missing `required:` key fails with a standard validation error.
    /// Explicit `null` satisfies presence; non-nullable columns reject it
    /// separately in `FillableDTO.init(from:)`.
    func addRequiredValidation(_ key: String, to validations: inout Validations)

    /// Runs the parser for a present, non-null value, stores its result,
    /// and records any error as a validation failure against `key`. Absent,
    /// null, and guarded fields are skipped. Applying the field reuses a
    /// successful stored result.
    func addParsingValidation(_ key: String, to validations: inout Validations)

    func decode(from decoder: any Decoder) throws
    func encode(to encoder: any Encoder) throws
    func apply(to model: any FluentKit.Fields) throws
}

/// A single fillable field of a ``FillableDTO``.
///
/// The wrapped value is a double optional: `.none` means the key was absent
/// from the request body, `.some(nil)` means it was explicitly set to `null`,
/// and `.some(.some(value))` means a value was provided. This is what allows
/// patches to leave keys untouched, null out optional columns, or write values.
///
/// > This is a `final class` (like FluentKit's own property wrappers) so that
/// > reflection-based decoding mutates the stored instance rather than a copy.
///
/// ```swift
/// final class TodoCreate: FillableDTO<Todo> {
///     @FillableField(\Todo.$title, required: true) var title: String??  // must be present
///     @FillableField(\Todo.$note) var note: String??                    // nullable column
///     @FillableField(\Todo.$startsAt, parsing: parseDate) var startsAt: String??
///     @FillableField(\Todo.$ownerID, guarded: true) var ownerID: UUID??
/// }
/// ```
///
/// `parseDate` is pseudocode for a caller-provided parser.
@propertyWrapper
public final class FillableField<Model, Patched, Property>: @unchecked Sendable
    where Model: FluentKit.Model, Patched: Codable & Sendable, Property: QueryableProperty, Property.Model == Model
{
    // The triple state of the field: `.none` = key absent from the body,
    // `.some(nil)` = explicitly null, `.some(.some(v))` = a value.
    public var wrappedValue: Patched?? {
        didSet { parsed = nil }
    }

    /// The decode-time parsing result for a present, non-null, unguarded value.
    ///
    /// This is `nil` for absent, null, and guarded fields. During the DTO's
    /// `validate(_:)` hook, access it through the projected wrapper as
    /// `$field.parsed`. Changing `wrappedValue` clears the result.
    public private(set) var parsed: Result<Property.Value, any Error>?

    /// Exposes parsing state to the DTO while keeping the wrapped property's
    /// raw input type unchanged.
    public var projectedValue: FillableField<Model, Patched, Property> { self }

    // The typed key path is the whole trick: `model[keyPath:].value = ...`
    // is a compile-time-checked assignment that Fluent records as "changed",
    // so the value will be written by the next `save()`.
    private let keyPath: KeyPath<Model, Property>

    // Optional parsing from the DTO type to the column type
    // (e.g. an ISO-8601 `String` into a `Date` column). Identity by default.
    private let parse: (Patched) throws -> Property.Value

    // Guarded fields are decoded and validated but never auto-applied;
    // the DTO subclass assigns them itself, usually from willApply(to:on:validations:).
    public let isGuarded: Bool

    // Required fields must appear in the body. Presence is enforced at decode
    // time by FillableDTO through Vapor's Validations; explicit null is still
    // allowed when the column is nullable.
    public let isRequired: Bool

    // Identity by default: `{ $0 as! Property.Value }` is a no-op cast both for
    // required columns (String → String) and nullable ones (String → String?), so
    // the DTO always declares `V??` — the input type plus "present or not". Whether
    // null is legal is decided at apply time from the column, not the DTO type.
    public init(
        wrappedValue: Patched?? = nil,
        _ keyPath: KeyPath<Model, Property>,
        guarded: Bool = false,
        required: Bool = false,
        parsing: @escaping (Patched) throws -> Property.Value = { $0 as! Property.Value }
    ) {
        self.wrappedValue = wrappedValue
        self.keyPath = keyPath
        self.isGuarded = guarded
        self.isRequired = required
        self.parse = parsing
    }
}

extension FillableField: AnyFillableField {
    // "Present" includes explicit nulls: an outer `.some` means the key
    // appeared in the body, whatever its value.
    public var isPresent: Bool {
        self.wrappedValue != nil
    }

    // Explicit null is present-but-nil; absent is the outer `.none`.
    public var isNull: Bool {
        guard case .some(nil) = self.wrappedValue else { return false }
        return true
    }

    // The database column key, derivable from the key path alone.
    // Used for the identifier guard and for error messages.
    public var fieldKey: FieldKey {
        Model.init()[keyPath: self.keyPath].path[0]
    }

    // Whether the column accepts null, derived from the property's value type.
    public var isNullable: Bool {
        Property.Value.self is any FluentKit.AnyOptionalType.Type
    }

    // Presence only, expressed through Vapor's own validation machinery.
    // Decoding `Optional<Patched>` accepts an explicit null; non-nullable
    // columns reject null separately in FillableDTO.init(from:).
    public func addRequiredValidation(_ key: String, to validations: inout Validations) {
        validations.add(.key(key), as: Optional<Patched>.self, is: .valid, required: true)
    }

    /// Checks parsing without changing the field's raw decoded value.
    ///
    /// This runs before the DTO's `validate(_:)` hook. The wrapped property
    /// still sees `Patched` values, while the projected `parsed` contains the
    /// parsed value or the error. A successful result is reused by `apply(to:)`
    /// instead of running the parser a second time. Error messages come from
    /// `AbortError` or `LocalizedError` when available; unknown errors use a
    /// generic message to avoid exposing internal details.
    public func addParsingValidation(_ key: String, to validations: inout Validations) {
        self.parsed = nil
        guard !self.isGuarded, case .some(.some(let value)) = self.wrappedValue else { return }

        do {
            let parsedValue = try self.parse(value)
            self.parsed = .success(parsedValue)
        } catch {
            self.parsed = .failure(error)

            let message: String
            if let abortError = error as? any AbortError {
                message = abortError.reason
            } else if let localizedError = error as? any LocalizedError,
                      let description = localizedError.errorDescription {
                message = description
            } else {
                message = "is invalid"
            }
            validations.fail(message, key: key)
        }
    }

    // Called by FillableDTO only for keys that are present in the body.
    // A JSON null becomes `.some(nil)`; anything else decodes as `Patched`.
    public func decode(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self.wrappedValue = .some(nil)
        } else {
            self.wrappedValue = try .some(.some(container.decode(Patched.self)))
        }
    }

    // Encoding mirrors decoding and only ever emits fields that are present.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let present = self.wrappedValue {
            if let value = present {
                try container.encode(value)
            } else {
                try container.encodeNil()
            }
        }
    }

    // The actual assignment: absent values are left untouched, present
    // values are parsed and written to the model's input state.
    public func apply(to fields: any FluentKit.Fields) throws {
        guard let model = fields as? Model else {
            throw Abort(
                .internalServerError,
                reason: "FillableField for \(Model.self) cannot be applied to \(type(of: fields))."
            )
        }

        // Absent → no-op. This is what makes patch requests safe: keys that
        // weren't in the body never reach the model.
        guard let present = self.wrappedValue else { return }

        if let value = present {
            // Reuse decode-time parsing when available. Manually constructed
            // DTOs and raw values changed after decoding still parse lazily.
            let parsedValue: Property.Value
            if let result = self.parsed {
                parsedValue = try result.get()
            } else {
                parsedValue = try self.parse(value)
            }
            model[keyPath: self.keyPath].value = parsedValue
        } else if self.isNullable {
            // The column is nullable: an explicit null maps to SQL NULL.
            let nilValue = (Property.Value.self as! any FluentKit.AnyOptionalType.Type).nil as! Property.Value
            model[keyPath: self.keyPath].value = .some(nilValue)
        } else {
            // The column is required: nulling it is a client error.
            throw Abort(.badRequest, reason: "Cannot set '\(self.fieldKey.description)' to null because it is not optional.")
        }
    }
}