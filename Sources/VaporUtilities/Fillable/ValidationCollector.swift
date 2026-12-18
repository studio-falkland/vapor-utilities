import Vapor

/// A lightweight collector for imperative validation failures in async hooks
/// such as `willApply`. It supports `fail(...)` only; declarative rules belong
/// in `validate(_:)` at decode time.
///
/// Failures are aggregated into a regular validation error by `assertValid()`,
/// so the existing error middleware and JSON body helper handle them unchanged.
/// Request-scoped: don't share a collector across concurrent tasks.
public final class ValidationCollector: @unchecked Sendable {
    private var validations = Validations()
    private var hasFailures = false

    public init() {}

    /// Records an imperative failure. `key` defaults to the internal `form` key.
    public func fail(_ message: String, key: String? = nil) {
        hasFailures = true
        validations.fail(message, key: key)
    }

    /// True when no failures have been recorded.
    public var isEmpty: Bool { !hasFailures }

    /// Throws a validation error containing all recorded failures, or does
    /// nothing when empty.
    public func assertValid() throws {
        guard hasFailures else { return }
        // Every recorded failure is static, so an empty JSON object is enough
        // to evaluate the set; no field lookup happens.
        try validations.validate(json: "{}").assert()
    }
}
