import Testing
import Vapor
import VaporUtilities

@Test("empty collector does not throw")
func emptyCollectorDoesNotThrow() throws {
    let collector = ValidationCollector()
    #expect(collector.isEmpty)
    try collector.assertValid()
}

@Test("collector aggregates failures into a validation error")
func collectorAggregatesFailures() throws {
    let collector = ValidationCollector()
    collector.fail("Unknown owner.", key: "ownerID")
    collector.fail("Form-level failure.")

    #expect(!collector.isEmpty)

    do {
        try collector.assertValid()
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        let body = error.jsonBody
        #expect(body.reason == "The given data was invalid")
        #expect(body.fields["ownerID"] == ["Unknown owner."])
        #expect(body.formErrors == ["Form-level failure."])
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Test("single form-level failure becomes the reason")
func singleFormLevelFailureBecomesReason() throws {
    let collector = ValidationCollector()
    collector.fail("Form-level failure.")

    do {
        try collector.assertValid()
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.jsonBody.reason == "Form-level failure.")
        #expect(error.jsonBody.formErrors == ["Form-level failure."])
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}
