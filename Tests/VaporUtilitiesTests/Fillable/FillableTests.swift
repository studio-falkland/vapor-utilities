import Testing
import Foundation
@preconcurrency import FluentKit
@preconcurrency import XCTFluent
@preconcurrency import VaporUtilities
import Vapor

// MARK: - Test model

final class TodoItem: Model, @unchecked Sendable {
    static let schema = "todo_items"
    static let space: String? = nil
    static let alias: String? = nil
    typealias IDValue = UUID

    @ID(key: .id)
    var id: UUID?

    @Field(key: "title")
    var title: String

    @OptionalField(key: "note")
    var note: String?

    @Field(key: "is_done")
    var isDone: Bool

    @OptionalField(key: "owner_id")
    var ownerID: UUID?

    @OptionalField(key: "due_date")
    var dueDate: Date?

    required init() {}
}

// MARK: - Test DTOs

final class TodoCreate: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title) var title: String??
    @FillableField(\TodoItem.$note) var note: String??
    @FillableField(\TodoItem.$isDone) var isDone: Bool??

    override func validate(_ validations: inout Validations) {
        validations.add("title", as: String.self, is: .count(3...), required: false)
    }
}

final class TodoRequired: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title, required: true) var title: String??
    @FillableField(\TodoItem.$note, required: true) var note: String??
}

final class TodoRequiredValidated: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title, required: true) var title: String??

    override func validate(_ validations: inout Validations) {
        // Presence is already enforced by `required: true`; `required: false`
        // here avoids a duplicate "is required" failure.
        validations.add("title", as: String.self, is: .count(3...), required: false)
    }
}

final class TodoPatch: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title) var title: String??
    @FillableField(\TodoItem.$ownerID, guarded: true) var ownerID: UUID??

    override func willApply(
        to todo: TodoItem,
        on database: any Database,
        validations: ValidationCollector
    ) async throws {
        if case .some(.some(let value)) = ownerID {
            guard try await TodoItem.find(value, on: database) != nil else {
                validations.fail("Unknown owner '\(value)'.", key: "ownerID")
                return
            }
        }
        try todo.set(ownerID, to: \.$ownerID)
    }
}

final class TodoGuardedTitle: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title, guarded: true) var title: String??
}

private func parseTodoDate(_ string: String) throws -> Date {
    guard let date = ISO8601DateFormatter().date(from: string) else {
        throw Abort(.badRequest, reason: "Invalid date '\(string)'.")
    }
    return date
}

final class TodoSchedule: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$dueDate, parsing: parseTodoDate)
    var dueDate: String??
}

final class TodoParsedTitle: FillableDTO<TodoItem>, @unchecked Sendable {
    nonisolated(unsafe) static var parseCount = 0

    @FillableField(\TodoItem.$title, parsing: { value in
        TodoParsedTitle.parseCount += 1
        return "\(value)-\(TodoParsedTitle.parseCount)"
    })
    var title: String??

    private(set) var titleDuringValidation: String?

    override func validate(_ validations: inout Validations) {
        if case .success(let parsedValue)? = $title.parsed {
            titleDuringValidation = parsedValue
        }
    }
}

final class TodoMultipleParsedFields: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title) var title: String??

    @FillableField(\TodoItem.$dueDate, parsing: parseTodoDate)
    var dueDate: String??

    @FillableField(\TodoItem.$ownerID, parsing: { value in
        guard let ownerID = UUID(uuidString: value) else {
            throw Abort(.badRequest, reason: "Invalid owner ID '\(value)'.")
        }
        return ownerID
    })
    var ownerID: String??

    override func validate(_ validations: inout Validations) {
        validations.add("title", as: String.self, is: .count(3...), required: false)
    }
}

private enum StubParsingError: LocalizedError {
    case localized
    case unlocalized

    var errorDescription: String? {
        switch self {
        case .localized: "Localized parsing failure."
        case .unlocalized: nil
        }
    }
}

final class TodoParsingErrors: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$dueDate, parsing: { value in
        if value == "localized" {
            throw StubParsingError.localized
        }
        throw StubParsingError.unlocalized
    })
    var dueDate: String??

    @FillableField(\TodoItem.$ownerID, guarded: true, parsing: { _ in
        throw StubParsingError.localized
    })
    var ownerID: String??

    override func validate(_ validations: inout Validations) {
        if case .failure(_)? = $dueDate.parsed {
            validations.fail("Parsing failure was observable.", key: "parsed")
        }
    }
}

final class TodoIDPatch: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title) var title: String??
    @FillableField(\TodoItem.$id) var id: UUID??
}

final class BadTodo: FillableDTO<TodoItem>, @unchecked Sendable {
    @FillableField(\TodoItem.$title) var title: String??

    override func validate(_ validations: inout Validations) {
        validations.fail("nope")
    }
}

// MARK: - Decoding

@Test("decode distinguishes absent, null and value")
func testTripleStateDecoding() throws {
    let full = try JSONDecoder().decode(TodoCreate.self,
        from: Data(#"{"title":"Buy milk","note":"urgent","isDone":true}"#.utf8))
    #expect(full.title == "Buy milk")
    #expect(full.note == "urgent")
    #expect(full.isDone == true)
    #expect(full.presentKeys.map(\.description).sorted() == ["is_done", "note", "title"])

    let nulls = try JSONDecoder().decode(TodoCreate.self,
        from: Data(#"{"note":null,"isDone":false}"#.utf8))
    #expect(nulls.title == nil)               // absent
    #expect(nulls.note == .some(nil))         // present and null
    #expect(nulls.isDone == false)
    #expect(nulls.presentKeys.map(\.description).sorted() == ["is_done", "note"])

    let empty = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{}"#.utf8))
    #expect(empty.title == nil)               // absent
    #expect(empty.note == nil)
    #expect(empty.presentKeys.isEmpty)
}

@Test("declarative validations run at decode time")
func testDeclarativeValidationsRunAtDecode() throws {
    do {
        _ = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"title":"ab"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason.contains("title"))
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }

    let ok = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"title":"abc"}"#.utf8))
    #expect(ok.title == "abc")
}

// MARK: - required fields

@Test("required fields must be present")
func testRequiredFieldsMustBePresent() throws {
    do {
        _ = try JSONDecoder().decode(TodoRequired.self, from: Data(#"{}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason.contains("title is required"))
        #expect(error.reason.contains("note is required"))
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("a missing required field names that field")
func testRequiredFieldMissing() throws {
    do {
        _ = try JSONDecoder().decode(TodoRequired.self, from: Data(#"{"title":"x"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason == "note is required")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("null on a required non-nullable field fails at decode")
func testRequiredNonNullableRejectsNull() throws {
    do {
        _ = try JSONDecoder().decode(TodoRequired.self, from: Data(#"{"title":null,"note":null}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason == "title cannot be null")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("a required nullable field accepts explicit null")
func testRequiredNullableAcceptsNull() throws {
    let dto = try JSONDecoder().decode(TodoRequired.self,
        from: Data(#"{"title":"x","note":null}"#.utf8))
    #expect(dto.title == "x")
    #expect(dto.note == .some(nil))
}

@Test("required fields expose metadata")
func testRequiredFieldMetadata() {
    let fields = Dictionary(uniqueKeysWithValues: TodoRequired().fields.map { ($0.key, $0.field) })

    #expect(fields["title"]?.isRequired == true)
    #expect(fields["title"]?.isNullable == false)
    #expect(fields["note"]?.isRequired == true)
    #expect(fields["note"]?.isNullable == true)
}

@Test("required presence and value validators compose without duplicates")
func testRequiredAndValueValidatorsCompose() throws {
    do {
        _ = try JSONDecoder().decode(TodoRequiredValidated.self, from: Data(#"{}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason == "title is required")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }

    do {
        _ = try JSONDecoder().decode(TodoRequiredValidated.self, from: Data(#"{"title":"ab"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason.contains("title"))
        #expect(!error.reason.contains("is required"))
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }

    let ok = try JSONDecoder().decode(TodoRequiredValidated.self, from: Data(#"{"title":"abc"}"#.utf8))
    #expect(ok.title == "abc")
}

// MARK: - fill (in-memory)

@Test("fill applies only present values")
func testFillAppliesOnlyPresent() throws {
    let patch = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"title":"New title"}"#.utf8))
    let todo = TodoItem()
    todo.title = "Old"
    todo.note = "Keep me"
    todo.isDone = false

    try todo.fill(patch)

    #expect(todo.title == "New title")
    #expect(todo.note == "Keep me")           // absent → untouched
    #expect(todo.isDone == false)
    #expect(todo.$title.value == "New title") // input provenance → will save
    #expect(todo.$note.value == .some("Keep me"))
}

@Test("fill sets explicit null on optional columns")
func testFillWithNull() throws {
    let patch = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"note":null}"#.utf8))
    let todo = TodoItem()
    todo.title = "T"
    todo.note = "existing"
    todo.isDone = false

    try todo.fill(patch)

    #expect(todo.$note.value == .some(nil))   // explicit null pending
    #expect(todo.title == "T")                // untouched
}

@Test("null on a non-nullable column fails at decode")
func testNullOnNonNullableColumnFailsAtDecode() throws {
    do {
        _ = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"title":null}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason == "title cannot be null")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("fill still rejects null for a manually constructed DTO")
func testFillStillRejectsNullForManuallyConstructedDTO() throws {
    let patch = TodoCreate()
    patch.title = .some(nil as String?)   // explicit null, bypassing decode-time validation

    let todo = TodoItem()
    do {
        try todo.fill(patch)
        Issue.record("Expected an Abort error")
    } catch let error as Abort {
        #expect(error.status == .badRequest)
        #expect(error.reason.contains("title"))
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("fill rejects identifier fields")
func testFillRejectsIdentifier() throws {
    let patch = try JSONDecoder().decode(TodoIDPatch.self,
        from: Data(#"{"title":"x","id":"\#(UUID().uuidString)"}"#.utf8))
    let todo = TodoItem()

    do {
        try todo.fill(patch)
        Issue.record("Expected an Abort error")
    } catch let error as Abort {
        #expect(error.status == .badRequest)
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("fill parses values through the parsing closure")
func testFillParses() throws {
    let date = try #require(ISO8601DateFormatter().date(from: "2026-09-12T14:00:00Z"))
    let patch = try JSONDecoder().decode(TodoSchedule.self,
        from: Data(#"{"dueDate":"2026-09-12T14:00:00Z"}"#.utf8))
    let todo = TodoItem()

    try todo.fill(patch)

    #expect(todo.dueDate == date)
}

@Test("parsed values are available to validate and reused until raw values change")
func testParsedValueAvailableToValidate() throws {
    TodoParsedTitle.parseCount = 0
    let patch = try JSONDecoder().decode(TodoParsedTitle.self,
        from: Data(#"{"title":"hello"}"#.utf8))

    #expect(patch.title == "hello") // The wrapped property remains raw.
    #expect(patch.titleDuringValidation == "hello-1")
    #expect(TodoParsedTitle.parseCount == 1)

    let todo = TodoItem()
    try todo.fill(patch)

    #expect(todo.title == "hello-1")
    #expect(TodoParsedTitle.parseCount == 1)

    patch.title = .some(.some("goodbye"))
    #expect(patch.$title.parsed == nil)

    try todo.fill(patch)

    #expect(todo.title == "goodbye-2")
    #expect(TodoParsedTitle.parseCount == 2)
}

@Test("throwing parsing becomes a field validation error at decode")
func testParsingFailureBecomesValidationError() throws {
    do {
        _ = try JSONDecoder().decode(TodoSchedule.self,
            from: Data(#"{"dueDate":"not-a-date"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.fieldErrors["dueDate"] == ["Invalid date 'not-a-date'."])
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("parsing failures aggregate with other validation failures")
func testParsingFailuresAggregate() throws {
    do {
        _ = try JSONDecoder().decode(TodoMultipleParsedFields.self,
            from: Data(#"{"title":"x","dueDate":"bad","ownerID":"bad"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.fieldErrors["title"]?.isEmpty == false)
        #expect(error.fieldErrors["dueDate"] == ["Invalid date 'bad'."])
        #expect(error.fieldErrors["ownerID"] == ["Invalid owner ID 'bad'."])
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("localized parsing errors provide the validation message")
func testLocalizedParsingErrorMessage() throws {
    do {
        _ = try JSONDecoder().decode(TodoParsingErrors.self,
            from: Data(#"{"dueDate":"localized"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.fieldErrors["dueDate"] == ["Localized parsing failure."])
        #expect(error.fieldErrors["parsed"] == ["Parsing failure was observable."])
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("unknown parsing errors use a generic validation message")
func testUnknownParsingErrorMessage() throws {
    do {
        _ = try JSONDecoder().decode(TodoParsingErrors.self,
            from: Data(#"{"dueDate":"unknown"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.fieldErrors["dueDate"] == ["is invalid"])
        #expect(error.fieldErrors["parsed"] == ["Parsing failure was observable."])
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

@Test("absent and null values skip parsing validation")
func testAbsentAndNullSkipParsingValidation() throws {
    let absent = try JSONDecoder().decode(TodoParsingErrors.self, from: Data(#"{}"#.utf8))
    #expect(absent.dueDate == nil)
    #expect(absent.$dueDate.parsed == nil)

    let null = try JSONDecoder().decode(TodoParsingErrors.self,
        from: Data(#"{"dueDate":null}"#.utf8))
    #expect(null.dueDate == .some(nil))
    #expect(null.$dueDate.parsed == nil)
}

@Test("fill still throws parsing errors for manually constructed DTOs")
func testManualDTOParsingStillThrowsFromFill() throws {
    let patch = TodoSchedule()
    patch.dueDate = .some("not-a-date")
    let todo = TodoItem()

    do {
        try todo.fill(patch)
        Issue.record("Expected an Abort error")
    } catch let error as Abort {
        #expect(error.reason == "Invalid date 'not-a-date'.")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

// MARK: - guarded fields + set helper

@Test("guarded fields are not auto-applied")
func testGuardedFieldsNotAutoApplied() throws {
    let id = UUID()
    let patch = try JSONDecoder().decode(TodoPatch.self,
        from: Data(#"{"ownerID":"\#(id.uuidString)"}"#.utf8))
    let todo = TodoItem()
    todo.title = "Existing"

    try todo.fill(patch)                      // sync: willApply does not run

    #expect(todo.ownerID == nil)              // guarded → untouched by fill
    #expect(patch.presentKeys.map(\.description) == ["owner_id"])
}

@Test("guarded fields skip automatic parsing validation")
func testGuardedFieldSkipsAutomaticParsingValidation() throws {
    let patch = try JSONDecoder().decode(TodoParsingErrors.self,
        from: Data(#"{"ownerID":"not-a-uuid"}"#.utf8))
    let todo = TodoItem()

    try todo.fill(patch)

    #expect(todo.ownerID == nil)
}

@Test("guarded fields skip the automatic null check")
func testGuardedFieldSkipsAutomaticNullCheck() throws {
    // `title` is non-nullable, but the field is guarded, so explicit null is
    // decoded and left for the subclass instead of failing validation.
    let patch = try JSONDecoder().decode(TodoGuardedTitle.self,
        from: Data(#"{"title":null}"#.utf8))
    #expect(patch.title == .some(nil))

    let todo = TodoItem()
    todo.title = "Existing"

    try todo.fill(patch)                      // guarded → not auto-applied
    #expect(todo.title == "Existing")
}

@Test("set helper honors absent, null and value")
func testSetHelper() throws {
    let todo = TodoItem()
    todo.note = "existing"

    // Values passed to set(_:to:) are normally the DTO's typed fields, which
    // pin the generic parameter — explicit locals do the same here.
    let absent: String?? = nil
    let null: String?? = .some(nil)

    try todo.set(absent, to: \.$note)             // absent → untouched
    #expect(todo.note == "existing")

    try todo.set(null, to: \.$note)               // null → NULL
    #expect(todo.$note.value == .some(nil))

    try todo.set(.some("new"), to: \.$note)      // value
    #expect(todo.note == "new")

    do {                                           // null on a required column
        try todo.set(null, to: \.$title)
        Issue.record("Expected an Abort error")
    } catch let error as Abort {
        #expect(error.status == .badRequest)
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

// MARK: - update (full pipeline)

@Test("update saves only the present keys")
func testUpdateWritesOnlyPresentKeys() async throws {
    nonisolated(unsafe) var captured: [FieldKey: DatabaseQuery.Value]?
    nonisolated(unsafe) var actions: [String] = []
    let db = CallbackTestDatabase { query in
        actions.append(query.action.name)
        if case .dictionary(let input) = query.input[0] {
            captured = input
        }
        return []
    }

    let todo = TodoItem()
    try todo.output(from: TodoRow(storage: [
        .id: UUID(),
        "title": "Old",
        "is_done": false,
    ]))

    let patch = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{"title":"New"}"#.utf8))
    try await todo.update(patch, on: db.db)

    #expect(actions == ["update"])
    let input = try #require(captured)
    #expect(input.keys.map(\.description) == ["title"])
    #expect(todo.title == "New")
}

@Test("update with an empty body performs no query")
func testEmptyUpdateSkipsSave() async throws {
    nonisolated(unsafe) var executed = false
    let db = CallbackTestDatabase { _ in
        executed = true
        return []
    }

    let todo = TodoItem()
    try todo.output(from: TodoRow(storage: [
        .id: UUID(),
        "title": "Old",
        "is_done": false,
    ]))

    let patch = try JSONDecoder().decode(TodoCreate.self, from: Data(#"{}"#.utf8))
    try await todo.update(patch, on: db.db)

    #expect(!executed)
}

@Test("update on a fresh model creates it")
func testUpdateCreates() async throws {
    nonisolated(unsafe) var actions: [String] = []
    let db = CallbackTestDatabase { query in
        actions.append(query.action.name)
        return []
    }

    let todo = TodoItem()
    let patch = try JSONDecoder().decode(TodoCreate.self,
        from: Data(#"{"title":"New","isDone":true}"#.utf8))
    try await todo.update(patch, on: db.db)

    #expect(actions.contains("create"))
    #expect(todo.id != nil)
    #expect(todo.title == "New")
}

@Test("update runs willApply with the database")
func testUpdateWillApply() async throws {
    let ownerID = UUID()
    nonisolated(unsafe) var actions: [String] = []
    let db = CallbackTestDatabase { query in
        actions.append(query.action.name)
        if case .read = query.action {
            return [TodoRow(storage: [
                .id: ownerID,
                "title": "Old",
                "is_done": false,
            ])]
        }
        return []
    }

    let todo = TodoItem()
    try todo.output(from: TodoRow(storage: [
        .id: ownerID,
        "title": "Old",
        "is_done": false,
    ]))

    let patch = try JSONDecoder().decode(TodoPatch.self,
        from: Data(#"{"ownerID":"\#(ownerID.uuidString)"}"#.utf8))
    try await todo.update(patch, on: db.db)

    #expect(actions == ["read", "update"])    // existence check + save
    #expect(todo.ownerID == ownerID)
}

@Test("update returns willApply failures as validation errors")
func testUpdateWillApplyValidationFailure() async throws {
    let ownerID = UUID()
    nonisolated(unsafe) var actions: [String] = []
    let db = CallbackTestDatabase { query in
        actions.append(query.action.name)
        return [] // owner not found; no writes should happen
    }

    let todo = TodoItem()
    try todo.output(from: TodoRow(storage: [
        .id: UUID(),
        "title": "Old",
        "is_done": false,
    ]))

    let patch = try JSONDecoder().decode(TodoPatch.self,
        from: Data(#"{"ownerID":"\#(ownerID.uuidString)"}"#.utf8))

    do {
        try await todo.update(patch, on: db.db)
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.fieldErrors["ownerID"]?.first?.contains("Unknown owner") == true)
    } catch {
        Issue.record("Unexpected error: \(error)")
    }

    #expect(actions == ["read"]) // existence check only; no save
}

@Test("validation errors surface at decode time")
func testValidationAbortsBeforeSave() throws {
    // `BadTodo.validate(_:)` runs during decoding, before any model exists.
    do {
        _ = try JSONDecoder().decode(BadTodo.self, from: Data(#"{"title":"x"}"#.utf8))
        Issue.record("Expected a validation error")
    } catch let error as ValidationsError {
        #expect(error.reason == "nope")
    } catch {
        Issue.record("Unexpected error type: \(error)")
    }
}

// MARK: - Helpers

/// A minimal `DatabaseOutput` with proper per-key `contains`/`decodeNil`
/// semantics (unlike `TestOutput`, which reports every key as present).
private final class TodoRow: @unchecked Sendable, DatabaseOutput {
    let storage: [FieldKey: any Sendable]

    init(storage: [FieldKey: any Sendable]) {
        self.storage = storage
    }

    func schema(_ schema: String) -> any DatabaseOutput { self }
    func contains(_ key: FieldKey) -> Bool { storage[key] != nil }
    func decodeNil(_ key: FieldKey) throws -> Bool { storage[key] == nil }
    func decode<T>(_ key: FieldKey, as type: T.Type) throws -> T where T: Decodable {
        guard let value = storage[key] else { throw FluentError.missingField(name: key.description) }
        return value as! T
    }

    var description: String { "TodoRow" }
}

private extension DatabaseQuery.Action {
    var name: String {
        switch self {
        case .create: "create"
        case .read: "read"
        case .update: "update"
        case .delete: "delete"
        default: "other"
        }
    }
}