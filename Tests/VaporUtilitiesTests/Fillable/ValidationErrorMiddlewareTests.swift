import Foundation
import Testing
import Vapor
import VaporUtilities

private struct StubResponder: Responder {
    let handler: @Sendable (Request) async throws -> Response

    func respond(to request: Request) async throws -> Response {
        try await handler(request)
    }
}

private struct OtherError: Error, Sendable {}

@Test("middleware returns the JSON body for validation errors")
func middlewareReturnsJSONBody() async throws {
    var validations = Validations()
    validations.fail("Form-level failure.")
    let result = try validations.validate(json: "{}")
    let validationError = try #require(result.error)

    let responder = StubResponder { _ in throw validationError }
    let response = try await ValidationErrorMiddleware().respond(to: Request(), chainingTo: responder)

    #expect(response.status == .badRequest)
    #expect(response.headers.contentType == .json)

    let data = try #require(response.body.data)
    let body = try JSONDecoder().decode(ValidationErrorBody.self, from: data)
    #expect(body.error == true)
    #expect(body.reason == "Form-level failure.")
    #expect(body.fields.isEmpty)
    #expect(body.formErrors == ["Form-level failure."])
}

@Test("middleware maps field failures")
func middlewareMapsFieldFailures() async throws {
    var validations = Validations()
    validations.add("title", as: String.self, is: .count(3...))
    let result = try validations.validate(json: "{}")
    let validationError = try #require(result.error)

    let responder = StubResponder { _ in throw validationError }
    let response = try await ValidationErrorMiddleware().respond(to: Request(), chainingTo: responder)

    #expect(response.status == .badRequest)
    let data = try #require(response.body.data)
    let body = try JSONDecoder().decode(ValidationErrorBody.self, from: data)
    #expect(body.reason == "The given data was invalid")
    #expect(body.fields == ["title": ["is required"]])
    #expect(body.formErrors.isEmpty)
}

@Test("middleware lets other errors propagate")
func middlewareLetsOtherErrorsPropagate() async throws {
    let responder = StubResponder { _ in throw OtherError() }

    do {
        _ = try await ValidationErrorMiddleware().respond(to: Request(), chainingTo: responder)
        Issue.record("Expected the error to propagate")
    } catch is OtherError {
        // Expected: non-validation errors are left to the default error handler.
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}
