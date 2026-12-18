import Foundation
import Testing
import Vapor
import VaporUtilities

// MARK: - Reason

@Test("single form-level failure uses its message as the reason")
func singleFormLevelFailure() throws {
    var validations = Validations()
    validations.fail("Form-level failure.")

    let result = try validations.validate(json: "{}")
    let error = try #require(result.error)
    let body = error.jsonBody

    #expect(body.error == true)
    #expect(body.reason == "Form-level failure.")
    #expect(body.fields.isEmpty)
    #expect(body.formErrors == ["Form-level failure."])
}

@Test("single field failure keeps a generic reason")
func singleFieldFailure() throws {
    var validations = Validations()
    validations.add("title", as: String.self, is: .count(3...))

    let result = try validations.validate(json: "{}")
    let error = try #require(result.error)
    let body = error.jsonBody

    // A lone field failure does not promote its message to the summary.
    #expect(body.reason == "The given data was invalid")
    #expect(body.fields == ["title": ["is required"]])
    #expect(body.formErrors.isEmpty)
}

// MARK: - Field mapping

@Test("multiple field failures are grouped by field")
func multipleFieldFailures() throws {
    var validations = Validations()
    validations.add("title", as: String.self, is: .count(3...))
    validations.add("email", as: String.self, is: .email)

    let result = try validations.validate(json: #"{"title":"ab","email":"bad"}"#)
    let error = try #require(result.error)
    let body = error.jsonBody

    #expect(body.reason == "The given data was invalid")
    #expect(body.fields["title"]?.count == 1)
    #expect(body.fields["email"]?.count == 1)
    #expect(body.formErrors.isEmpty)
}

@Test("custom and declarative messages share a field array")
func customAndDeclarativeShareField() throws {
    var validations = Validations()
    validations.add("title", as: String.self, is: .count(3...))
    validations.fail("Custom title failure.", key: "title")

    let result = try validations.validate(json: #"{"title":"ab"}"#)
    let error = try #require(result.error)
    let body = error.jsonBody

    // Both failures target `title`, so they share one ordered array. The
    // declarative rule was added first, the custom message second.
    #expect(body.fields["title"]?.count == 2)
    #expect(body.fields["title"]?.last == "Custom title failure.")
}

@Test("null on a non-nullable column maps to its field")
func nullOnNonNullableMapsToField() throws {
    do {
        _ = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"title":null}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        let body = error.jsonBody
        #expect(body.reason == "The given data was invalid")
        #expect(body.fields == ["title": ["cannot be null"]])
        #expect(body.formErrors.isEmpty)
    }
}

@Test("required fields map to their fields")
func requiredFieldsMapToFields() throws {
    do {
        _ = try JSONDecoder().decode(TodoRequired.self, from: Data(#"{}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        let body = error.jsonBody
        #expect(body.reason == "The given data was invalid")
        #expect(body.fields["title"] == ["is required"])
        #expect(body.fields["note"] == ["is required"])
        #expect(body.formErrors.isEmpty)
    }
}

// MARK: - Form-level vs field-level

@Test("form-level and field-level failures are separated")
func formAndFieldSeparated() throws {
    var validations = Validations()
    validations.add("title", as: String.self, is: .count(3...))
    validations.fail("Form-level failure.")

    let result = try validations.validate(json: #"{"title":"ab"}"#)
    let error = try #require(result.error)
    let body = error.jsonBody

    #expect(body.reason == "The given data was invalid")
    #expect(body.fields["title"]?.count == 1)
    #expect(body.formErrors == ["Form-level failure."])
}

@Test("multiple form-level failures keep a generic reason")
func multipleFormLevelFailures() throws {
    var validations = Validations()
    validations.fail("First form failure.")
    validations.fail("Second form failure.")

    let result = try validations.validate(json: "{}")
    let error = try #require(result.error)
    let body = error.jsonBody

    #expect(body.reason == "The given data was invalid")
    #expect(body.fields.isEmpty)
    #expect(body.formErrors == ["First form failure.", "Second form failure."])
}

// MARK: - Nested paths

@Test("nested object failures use dot notation")
func nestedObjectUsesDotNotation() throws {
    var validations = Validations()
    validations.add("pet") { pet in
        pet.add("name", as: String.self, is: .count(3...))
    }

    let result = try validations.validate(json: #"{"pet":{"name":"ab"}}"#)
    let error = try #require(result.error)
    let body = error.jsonBody

    // The failure belongs to the sub-field, not the parent object.
    #expect(body.fields["pet.name"]?.count == 1)
    #expect(body.fields["pet"] == nil)
}

@Test("nested array failures include the item index")
func nestedArrayIncludesItemIndex() throws {
    var validations = Validations()
    validations.add(each: "items") { _, item in
        item.add("name", as: String.self, is: .count(3...))
    }

    let result = try validations.validate(json: #"{"items":[{"name":"ab"},{"name":"valid"}]}"#)
    let error = try #require(result.error)
    let body = error.jsonBody

    // The first item fails; the second passes, so only items[0].name appears.
    #expect(body.fields["items[0].name"]?.count == 1)
    #expect(body.fields["items[1].name"] == nil)
}

// MARK: - Encoded shape

@Test("encoded body has a stable shape")
func encodedBodyHasStableShape() async throws {
    var validations = Validations()
    validations.fail("Form-level failure.")
    validations.fail("Field failure.", key: "title")

    let result = try validations.validate(json: "{}")
    let error = try #require(result.error)

    let response = try await error.jsonBody.encodeResponse(status: .badRequest, for: Request())
    #expect(response.status == .badRequest)
    #expect(response.headers.contentType == .json)

    let data = try #require(response.body.data)
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(json["error"] as? Bool == true)
    #expect(json["reason"] as? String == "The given data was invalid")

    let fields = try #require(json["fields"] as? [String: Any])
    #expect(fields["title"] as? [String] == ["Field failure."])

    let formErrors = try #require(json["formErrors"] as? [String])
    #expect(formErrors == ["Form-level failure."])
}

@Test("encoded single form-level body still includes empty fields")
func encodedSingleFormLevelHasStableShape() async throws {
    var validations = Validations()
    validations.fail("Form-level failure.")

    let result = try validations.validate(json: "{}")
    let error = try #require(result.error)

    let response = try await error.jsonBody.encodeResponse(status: .badRequest, for: Request())
    let data = try #require(response.body.data)
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])

    #expect(json["reason"] as? String == "Form-level failure.")

    // Stable schema: `fields` is present even when it is an empty object.
    #expect(json["fields"] is [String: Any])
    #expect(json["formErrors"] as? [String] == ["Form-level failure."])
}
