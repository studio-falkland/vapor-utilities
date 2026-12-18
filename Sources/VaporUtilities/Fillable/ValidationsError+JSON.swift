import Vapor

/// JSON body for a validation error, intended for a 400 response.
public struct ValidationErrorBody: Content {
    /// Always `true`, matching Vapor's default error response.
    public let error: Bool

    /// Lone form-level message, or "The given data was invalid".
    public let reason: String

    /// Field path -> ordered messages. Nested objects use dots (`pet.name`),
    /// array items use brackets (`items[0].name`). Field names aren't repeated
    /// inside the messages.
    public let fields: [String: [String]]

    /// Messages not tied to a specific field. Always includes every form-level
    /// message, even when `reason` repeats the lone one.
    public let formErrors: [String]

    public init(reason: String, fields: [String: [String]], formErrors: [String]) {
        self.error = true
        self.reason = reason
        self.fields = fields
        self.formErrors = formErrors
    }
}

/// Result of one pass over the error bucket: field messages, form-level
/// messages, and the summary reason.
private struct ValidationFailures {
    let fields: [String: [String]]
    let formErrors: [String]
    let reason: String
}

extension ValidationsError {
    /// Field failures mapped by path, e.g. `["title": ["cannot be null"]]`.
    /// Nested objects use dots (`pet.name`); array items use brackets (`items[0].name`).
    public var fieldErrors: [String: [String]] {
        processedFailures.fields
    }

    /// Messages not tied to a specific field. Always includes every form-level
    /// message, including the lone one `reason` may repeat.
    public var formErrorMessages: [String] {
        processedFailures.formErrors
    }

    /// Full body with all four keys present, whether the error is field-specific,
    /// form-level, or a mix. Return it with `encodeResponse(status:for:)` or
    /// encode it into an existing response.
    public var jsonBody: ValidationErrorBody {
        let processed = processedFailures
        return ValidationErrorBody(
            reason: processed.reason,
            fields: processed.fields,
            formErrors: processed.formErrors
        )
    }

    /// Walks the error bucket once and produces the field messages, form-level
    /// messages, and summary reason.
    private var processedFailures: ValidationFailures {
        var fields: [String: [String]] = [:]
        var formErrors: [String] = []
        var leafCount = 0
        var loneFormMessage: String?

        for failure in failures {
            // Form-level failures use the internal `form` key. A DTO field
            // named `form` would be treated as form-level too.
            let isFormLevel = failure.key.stringValue == "form"

            // One keyed failure can flatten into several leaves when it contains
            // nested objects or arrays.
            let leaves = flatten(failure, prefix: "")
            leafCount += leaves.count

            if isFormLevel {
                // Keep every form-level message in order. Remember the message
                // when this failure produced exactly one leaf; the reason rule
                // below uses it only if it is also the only leaf in the bucket.
                let messages = leaves.map { $0.message }
                formErrors.append(contentsOf: messages)
                if leaves.count == 1 {
                    loneFormMessage = messages[0]
                }
            } else {
                // Group by flattened path; appending preserves recording order.
                for leaf in leaves {
                    fields[leaf.path, default: []].append(leaf.message)
                }
            }
        }

        // Only a lone form-level leaf in the whole bucket becomes the summary.
        // A lone field failure, multiple failures, or a mix use the generic sentence.
        let reason: String
        if leafCount == 1, let message = loneFormMessage {
            reason = message
        } else {
            reason = "The given data was invalid"
        }

        return ValidationFailures(
            fields: fields,
            formErrors: formErrors,
            reason: reason
        )
    }

    /// Flattens one keyed failure into leaf `(path, message)` pairs.
    /// A custom description wins and stops flattening, matching how Vapor
    /// presents it: the custom text replaces the validator details.
    private func flatten(
        _ validation: ValidationResult,
        prefix: String
    ) -> [(path: String, message: String)] {
        let path = prefix.isEmpty
            ? validation.key.stringValue
            : "\(prefix).\(validation.key.stringValue)"

        if let custom = validation.customFailureDescription {
            return validation.result.isFailure ? [(path: path, message: custom)] : []
        }

        return flattenResult(validation.result, path: path)
    }

    /// Flattens a raw validator result. Nested objects add a dot and the child
    /// key; nested arrays add `[index]` before continuing. Anything else is a
    /// leaf: keep failures only, with a generic fallback message.
    private func flattenResult(
        _ result: any ValidatorResult,
        path: String
    ) -> [(path: String, message: String)] {
        if let nested = result as? ValidatorResults.Nested {
            return nested.results.flatMap { child in
                if let childValidation = child as? ValidationResult {
                    return flatten(childValidation, prefix: path)
                }
                return flattenResult(child, path: path)
            }
        }

        if let nestedEach = result as? ValidatorResults.NestedEach {
            return nestedEach.results.enumerated().flatMap { index, children in
                let itemPath = "\(path)[\(index)]"
                return children.flatMap { child in
                    if let childValidation = child as? ValidationResult {
                        return flatten(childValidation, prefix: itemPath)
                    }
                    return flattenResult(child, path: itemPath)
                }
            }
        }

        guard result.isFailure else { return [] }
        let message = result.failureDescription ?? "is invalid"
        return [(path: path, message: message)]
    }
}
