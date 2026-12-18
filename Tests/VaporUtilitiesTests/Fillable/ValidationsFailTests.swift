import Testing
import Vapor
import VaporUtilities

@Test("fail records an imperative error")
func failRecordsError() throws {
    var validations = Validations()
    validations.fail("Passwords do not match.", key: "confirmation")

    let result = try validations.validate(json: "{}")

    #expect(result.error?.description == "Passwords do not match.")
}

@Test("fail without a key shows the message verbatim")
func failWithoutKey() throws {
    var validations = Validations()
    validations.fail("Form-level error.")

    let result = try validations.validate(json: "{}")

    #expect(result.error?.description == "Form-level error.")
}

@Test("fail runs even when its key is absent")
func failRunsWhenKeyAbsent() throws {
    var validations = Validations()
    validations.fail("Missing dependency.", key: "owner")

    let result = try validations.validate(json: "{}")

    #expect(result.error?.description == "Missing dependency.")
}

@Test("fail aggregates multiple errors")
func failAggregates() throws {
    var validations = Validations()
    validations.fail("First error.")
    validations.fail("Second error.", key: "field")

    let result = try validations.validate(json: "{}")

    #expect(result.error?.description == "First error., Second error.")
}

@Test("fail combines with declarative validators")
func failCombinesWithDeclarative() throws {
    var validations = Validations()
    validations.add("name", as: String.self, is: .count(3...))
    validations.fail("Custom failure.")

    let result = try validations.validate(json: #"{"name":"ab"}"#)

    #expect(result.error?.description.contains("name") == true)
    #expect(result.error?.description.contains("Custom failure.") == true)
}

@Test("fail does not stop later validations")
func failDoesNotStopLaterValidations() throws {
    var validations = Validations()
    validations.fail("First failure.")
    validations.add("name", as: String.self, is: .count(3...))

    let result = try validations.validate(json: #"{"name":"ab"}"#)

    #expect(result.error?.description.contains("First failure.") == true)
    #expect(result.error?.description.contains("name") == true)
}

@Test("failure result exposes the message")
func failureResultExposesMessage() {
    let failure = FillableValidationFailure("Nope")

    #expect(failure.isFailure)
    #expect(failure.failureDescription == "Nope")
    #expect(failure.successDescription == nil)
}
