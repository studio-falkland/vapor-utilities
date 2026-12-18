import Vapor

/// A `ValidatorResult` for an imperative validation failure recorded with
/// `Validations.fail(_:key:)`.
///
/// Vapor's built-in `ValidatorResults.*` structs don't expose public
/// initializers, so custom checks need their own result type.
public struct FillableValidationFailure: ValidatorResult {
    public let isFailure = true
    public let successDescription: String? = nil
    public let failureDescription: String?

    public init(_ message: String) {
        self.failureDescription = message
    }
}

extension Validations {
    /// Records an imperative validation failure without throwing.
    ///
    /// The failure is appended to this `Validations` set and aggregated with
    /// every other failure into a single `ValidationsError` when the set is
    /// validated. Use this for cross-field or custom checks that Vapor's
    /// per-key validators can't express.
    ///
    /// ```swift
    /// override func validate(_ validations: inout Validations) {
    ///     if password != confirmation {
    ///         validations.fail("Passwords do not match.", key: "confirmation")
    ///     }
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - message: The client-facing failure message. It is used as the
    ///     `customFailureDescription`, so it appears verbatim in the error.
    ///   - key: An optional label for the failure. Defaults to a synthetic
    ///     `"form"` key; the key is not shown because `message` overrides the
    ///     failure description.
    public mutating func fail(_ message: String, key: String? = nil) {
        self.add(
            .key(key ?? "form"),
            result: FillableValidationFailure(message),
            customFailureDescription: message
        )
    }
}
