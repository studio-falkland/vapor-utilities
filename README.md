<p align="center">
<img src="./Documentation/logo.svg" width="340" />
</p>

<p align="center">
  <a href="https://swift.org"><img src="https://img.shields.io/badge/Swift-6.4+-F05138?logo=swift&logoColor=white" alt="Swift 6.4+"></a>
  <a href="https://swift.org/package-manager"><img src="https://img.shields.io/badge/SPM-compatible-4BC51D?logo=swift&logoColor=white" alt="SPM Compatible"></a>
  <a href="https://github.com/vapor/vapor"><img src="https://img.shields.io/badge/Vapor-5-6DBEEB?logo=vapor&logoColor=white" alt="Vapor 5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-EUPL--1.2-blue.svg" alt="License: EUPL-1.2"></a>
</p>

Utility extensions for [Vapor](https://github.com/vapor/vapor) applications.

## Installation

Add the package to your Vapor project's `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/vapor/vapor.git", from: "5.0.0-beta.4"),
    .package(url: "https://github.com/studio-falkland/vapor-utilities.git", branch: "vapor5"),
],
```

Then add the products you need to your target dependencies:

```swift
.target(name: "App", dependencies: [
    .product(name: "Vapor", package: "vapor"),
    .product(name: "VaporUtilities", package: "vapor-utilities"),
    .product(name: "FluentPGVector", package: "vapor-utilities"),
]),
```

## Base64URL

Encode and decode data using the base64url alphabet (RFC 4648 §5), which replaces `+` and `/` with `-` and `_` and omits padding.

```swift
import VaporUtilities

// Data
Data("hello".utf8).base64URLEncodedString()        // "aGVsbG8"
Data(base64URLEncoded: "aGVsbG8")                    // "hello" as Data

// String
"hello".base64URLEncodedString()                    // "aGVsbG8"
"hello".base64URLEncodedBytes()                     // [97, 71, 86, 115, 98, 71, 56]
"aGVsbG8".base64URLDecodedData                      // "hello" as Data

// Byte array
[UInt8](decodingBase64URL: "aGVsbG8")                // [104, 101, 108, 108, 111]
[UInt8](decodingBase64URL: [97, 71, 86, 115, 98, 71, 56] as [UInt8])  // [104, 101, 108, 108, 111]

// Substring
"hello world".prefix(5).base64URLEncodedString()     // "aGVsbG8"
```

## URL Generation

Build absolute URLs from the current request or application configuration.

```swift
import VaporUtilities

// The full request URL
request.absoluteURL()                           // "https://example.com/users?page=1"

// Build a URL relative to the request
request.url(for: "/login", query: ["r": "/"])   // "https://example.com/login?r=%2F"

// From the application configuration
app.url(for: "/health")                          // "https://example.com/health"
```

### Configuration

The base URL is read from the application's configuration under `app.url`,
which the environment variables provider maps from `APP_URL`. This is useful
for production deployments behind a reverse proxy.

```env
APP_URL=https://example.com
```

For direct TLS deployments without a proxy, pass the origin explicitly:

```swift
request.absoluteURL(baseURL: URL(string: "https://example.com"))
app.url(for: "/health", baseURL: URL(string: "https://example.com"))
```

## LexoRank

Order records by a sortable string instead of an integer position, so moving one
row rewrites one row.

```swift
import VaporUtilities

final class Card: Model {
    static let schema = "cards"

    @ID(key: .id) var id: UUID?
    @Parent(key: "list_id") var list: List
    @Field(key: "rank") var rank: LexoRank
}
```

Ranks are base-36 strings that compare as plain text, so `sort(\.$rank)` is all
you need:

```swift
let cards = try await Card.query(on: db).sort(\.$rank).all()
```

### Migration

Store the rank in a text column with a binary collation. Locale-aware collations
can sort digits after letters and corrupt the order.

```swift
try await database.schema("cards")
    .id()
    .field("list_id", .uuid, .required, .references("lists", "id"))
    .field("rank", .string, .required)
    .unique(on: "list_id", "rank")
    .create()
```

```sql
-- PostgreSQL: pin the collation explicitly
ALTER TABLE cards ALTER COLUMN rank TYPE text COLLATE "C";
```

SQLite's default `BINARY` collation is already correct; MySQL needs
`utf8mb4_bin`.

### Creating and moving

```swift
// The first row in a list
card.rank = .middle

// Between two neighbours
card.rank = try LexoRank.between(previous.rank, next.rank)

// Before the first or after the last row
card.rank = try LexoRank.between(nil, first.rank)
card.rank = try LexoRank.between(last.rank, nil)
```

`between` returns the shortest rank that fits the gap, so repeated insertions
stay compact. It throws `LexoRankError.noRankAvailable` when the bounds are
adjacent — for example `"a"` and `"a0"`, where `"a0"` is the immediate successor
of `"a"`.

### Validation

```swift
struct CardPatch: Content, Validatable {
    var rank: String

    static func validations(_ validations: inout Validations) {
        validations.add("rank", as: String.self, is: .lexoRank)
    }
}
```

The validator accepts the same input as `LexoRank(_:)`, including uppercase, which
parsing folds to lowercase. Store the parsed rank rather than the raw string —
uppercase sorts before lowercase and would corrupt the order.

### Query helpers

```swift
// Append to the end of a list
card.rank = try await Card.query(on: db)
    .filter(\.$list.$id == listID)
    .nextLexoRank(\.$rank)

// The highest rank in a list
let last = try await Card.query(on: db)
    .filter(\.$list.$id == listID)
    .lastLexoRank(\.$rank)
```

Both helpers read before they compute, so two concurrent appends can produce the
same rank. Add a unique index on the rank column and retry, or serialise the
writes.

### Rebalancing

When a gap runs out, spread the whole list again. Rows keep their order and only
rows whose rank changed are saved.

```swift
try await db.transaction { db in
    try await Card.query(on: db)
        .filter(\.$list.$id == listID)
        .rebalanceLexoRanks(\.$rank)
}
```

Ranks are only meaningful inside one ordered set, so rebalance a complete sibling
set — every row that shares the same parent — never a page or a filtered subset
of it.

The value type works without Fluent too:

```swift
let ranks = try ["a", "a0", "a00"].map { LexoRank($0)! }.rebalanced()
// ["9001", "i002", "r003"]
```

## Fluent

Extensions for [Fluent](https://github.com/vapor/fluent-kit) `QueryBuilder`.

### Chunk

Iterate through large result sets in discrete batches without loading everything
into memory at once. Each chunk is fetched, processed with the closure, then
discarded before the next chunk is fetched.

```swift
import VaporUtilities

try await User.query(on: db)
    .sort(\.$id, .ascending)
    .chunk(size: 100) { chunk in
        for user in chunk {
            // process each user
        }
    }
```

> Tip: Always apply a `sort` before calling `chunk` to ensure consistent
> ordering across pages. Without a sort, the order is undefined.

### Chunk with cursor

For large datasets, the offset/limit approach above slows down as the offset
grows. Use the cursor-based overload to avoid this by filtering with `WHERE cursor > ?` instead of `OFFSET`.

The cursor column value type must be `Comparable` (e.g. `Int`, `Date`, `String`, or `UUID`).
`UUID` conforms to `Comparable` on macOS 14+ / iOS 17+ (this package targets macOS 15).

```swift
import VaporUtilities

try await User.query(on: db)
    .filter(\.$status == "active")
    .chunk(size: 100, cursor: \.$id, order: .ascending) { chunk in
        for user in chunk {
            // process each user
        }
    }
```

For models with a `Comparable` ID type (including `UUID` on macOS 14+), use the
`chunkById` convenience which defaults to the model's ID column:

```swift
try await User.query(on: db)
    .filter(\.$status == "active")
    .chunkById(size: 100) { chunk in
        for user in chunk {
            // process each user
        }
    }
```

### First or Fail

Fetch the first model matching a query, or throw an `Abort` when none is found.
By default this throws `Abort(.notFound)` with a reason of `"<schema> not found"`;
the status and reason can be customized.

```swift
import VaporUtilities

// Throws Abort(.notFound, reason: "users not found") when no user matches
let user = try await User.query(on: db)
    .filter(\.$email == email)
    .firstOrFail()

// Custom status and reason
let admin = try await User.query(on: db)
    .filter(\.$role == "admin")
    .firstOrFail(status: .notFound, reason: "No admin user exists")
```

For fetching a single model by ID, use `findOrFail`, which works like
`Model.find(_:on:)` but throws `Abort(.notFound)` when the model does not exist:

```swift
import VaporUtilities

// Throws Abort(.notFound, reason: "users not found") when no user has this ID
let user = try await User.findOrFail(req.parameters.get("userID"), on: database)

// Custom status and reason
let user = try await User.findOrFail(
    req.parameters.get("userID"),
    on: database,
    status: .notFound,
    reason: "No user with that identifier exists"
)
```

### Where Has

Filter a model based on the existence (or absence) of related records matching
conditions. Works with `@Children`, `@OptionalChild`, `@Parent`, and
`@OptionalParent` relationships. Generates correlated `EXISTS` / `NOT EXISTS`
subqueries.

```swift
import VaporUtilities

// Authors who have published posts
Author.query(on: db)
    .whereHas(\.$posts) { post in
        post.filter(\.$status == "published")
    }

// Authors who have no published posts
Author.query(on: db)
    .whereDoesntHave(\.$posts) { post in
        post.filter(\.$status == "published")
    }

// Posts whose author is named "Alice"
Post.query(on: db)
    .whereHas(\.$author) { author in
        author.filter(\.$name == "Alice")
    }

// Authors with a profile whose bio is "writer"
Author.query(on: db)
    .whereHas(\.$profile) { profile in
        profile.filter(\.$bio == "writer")
    }

// OR variants combine with existing filters using OR
Author.query(on: db)
    .filter(\.$name == "Alice")
    .orWhereHas(\.$posts) { post in
        post.filter(\.$status == "published")
    }
```

### Filtered eager loading

`with(_:)` eagerly loads an entire relationship. When you only need a subset of the
related records, this overload lets you filter the eager-load query before it runs,
instead of loading everything and discarding rows in memory. The fetch is still a
single batched query (no N+1): the constraint becomes part of that one query.

```swift
import VaporUtilities

// Each author, with only posts created in the last hour
let authors = try await Author.query(on: db)
    .with(\.$posts) { posts in
        posts.filter(\.$createdAt >= Date().addingTimeInterval(-3600))
    }
    .all()
```

A relationship that ends up with no matching rows loads as empty (`nil` for
optional to-one relations). Plain `.with`, `.with(_:withDeleted:)`, and this
filtered form can be combined on the same query.

A few limits:

- A `@Parent` whose related row is filtered out stays unloaded. Its `wrappedValue`
  force-unwraps, so read it through the projected/safe accessors when the row may
  be absent.
- Filtering a nested relationship (a `.with` inside another `.with`) isn't
  supported.

### Rename field

Rename a column in a migration.

```swift
import VaporUtilities

struct RenameUserFullName: AsyncMigration {
    func prepare(on database: any Database) async throws {
        try await database.renameField("name", to: "full_name", on: "users")
    }

    func revert(on database: any Database) async throws {
        try await database.renameField("full_name", to: "name", on: "users")
    }
}
```

Supports PostgreSQL, MySQL 8.0+, and SQLite 3.25+.

## Mass assignment

`FillableDTO` turns a request body into model values. The DTO knows exactly which
keys were sent, applies exactly those to the model, validates at decode time, and saves.

### 1. Declare your DTO

Subclass `FillableDTO` and declare one `@FillableField` per column you want to
write, pointing at the model property:

```swift
import VaporUtilities

final class UserPatch: FillableDTO<User> {
    @FillableField(\User.$name) var name: String??      // non-nullable column
    @FillableField(\User.$email) var email: String??    // nullable column
}
```

Whether `null` is allowed depends on the model: nullable columns accept it, non-nullable
columns reject it at decode time with `cannot be null`.

Mark a field `required: true` to also require the key to be present in the body.

```swift
final class UserCreate: FillableDTO<User> {
    @FillableField(\User.$name, required: true) var name: String??
    @FillableField(\User.$email) var email: String??
}
```

### 2. Use it in your handler

```swift
let patch = try await req.content.decode(UserPatch.self)   // decodes + validates
let user = try await User.findOrFail(req.parameters.get("userID"), on: database)

// One go — apply, run hooks, save:
try await user.update(patch, on: database)

// Or stage first, save later (e.g. inside a transaction with more work):
try user.fill(patch)
// … inspect/do other things …
try await user.save(on: database)
```

Only the keys that were actually sent end up in the `UPDATE`. Calling `update` on a fresh model creates it instead.

Validation runs when the body is decoded. A DTO constructed manually in code skips the
decode-time validation hook (including required presence and null-on-non-nullable
checks); `fill`/`update` still enforce column-level rules such as rejecting `null`
on a non-nullable column and mass-assigning the identifier.

### 3. Validate

Override `validate(_:)` and add rules to the `Validations` set. It runs at
decode time, so an invalid body fails in `req.content.decode(_:)` with a 400
validation error.

```swift
final class UserPatch: FillableDTO<User> {
    @FillableField(\User.$name) var name: String??

    override func validate(_ validations: inout Validations) {
        // Declarative — native Vapor validators. `required` defaults to true,
        // so pass `required: false` for optional patch fields.
        validations.add("name", as: String.self, is: .count(3...), required: false)

        // Imperative — aggregated with the declarative failures above.
        if case .some(.some(let name)) = name, name == "admin" {
            validations.fail("That name is reserved.", key: "name")
        }
    }
}
```

All failures are aggregated into a single 400 validation error.
For a required field, omit `required: false` (Vapor's default); use
`as: String?.self` for a required-but-nullable column.

### 4. Return validation errors as JSON

Register the middleware once. Validation errors are returned as JSON with a 400 status.

```swift
app.middleware.use(ValidationErrorMiddleware())
```

The body always has the same four keys:

```json
{
  "error": true,
  "reason": "The given data was invalid",
  "fields": {
    "name": ["is required"],
    "pet.name": ["is required"],
    "items[0].name": ["cannot be null"]
  },
  "formErrors": []
}
```

- `reason` is the lone form-level message when there is exactly one failure,
  otherwise `"The given data was invalid"`.
- `fields` maps a field path to its messages. Nested objects use dot notation
  (`pet.name`) and array items use brackets (`items[0].name`). Field names are
  not repeated inside the messages.
- `formErrors` lists messages that aren't tied to a field. It always includes
  every form-level message, even when `reason` repeats the lone one.

### 5. Add parsing, relations and database checks

Three opt-in extras cover the fields that aren't a straight copy:

- **`parsing:`** — turn the input value into the column type. The parser is supplied by the caller; `parseDate` below is pseudocode:

```swift
final class UserPatch: FillableDTO<User> {
    @FillableField(\User.$joinedAt, parsing: parseDate)
    var joinedAt: String??

    override func validate(_ validations: inout Validations) {
        if case .success(let parsedValue)? = $joinedAt.parsed {
            // Use the parsed column value here.
        }
    }
}
```

Parsers run while the DTO is decoded. A parsing failure becomes a validation
error for that field, aggregated with the DTO's other validation failures. Use
`Abort` or `LocalizedError` to provide the message; other errors produce
`is invalid`.

The field property keeps its input type (`String??` here). During `validate`,
use `$joinedAt.parsed` to access the result: `.success` contains the column
value, `.failure` contains the error, and `nil` means parsing was not performed
for an absent, null, or guarded field.

- **`guarded: true`** — the DTO decodes and validates the field, but doesn't
auto-apply it; you assign it yourself where it belongs (usually relations):

```swift
final class UserPatch: FillableDTO<User> {
    @FillableField(\User.$name) var name: String??
    @FillableField(\User.$employerID, guarded: true) var employerID: UUID??

    override func willApply(
        to user: User,
        on database: any Database,
        validations: ValidationCollector
    ) async throws {
        if case .some(.some(let employerID)) = employerID {
            guard try await Employer.find(employerID, on: database) != nil else {
                validations.fail("Unknown employer.", key: "employerID")
                return
            }
        }
        try user.set(employerID, to: \.$employerID)  // keeps absent/null semantics
    }
}
```

Guarded fields also skip the automatic null-on-non-nullable check, so the
subclass decides how an explicit `null` is handled.

- **`willApply(to:on:validations:)`** — an async hook with the database, running
after the DTO is decoded and applied, before save. This is where uniqueness
checks, existence checks, and relation resolution live. Use `validations` to surface errors.

## FluentPGVector

Fluent-native pgvector support: a `@Vector` property wrapper and `QueryBuilder` extensions
for cosine distance search with the `<=>` operator.

### Migration

```swift
import FluentPGVector

try await database.schema("chunks")
    .field("embedding", .vector(dimensions: 2560))
    .create()
```

### Model

```swift
final class Chunk: Model {
    @Vector(key: "embedding", dimensions: 2560)
    var embedding: [Double]?
}
```

### Sort by cosine distance

Orders results by `field <=> ?::vector` without selecting the distance as a column.

```swift
Chunk.query(on: db)
    .filter(\.$source == "example.com")
    .sort(Chunk().$embedding.key, cosineDistanceTo: queryVector)
    .limit(10)
    .all()
```

### Search with distance returned

SELECTs the distance as a computed column and returns `(Model, Double)` tuples.

```swift
let results = try await Chunk.query(on: db)
    .filter(\.$source == "example.com")
    .allWithDistance(Chunk().$embedding.key, to: queryVector, limit: 10)
// results: [(PageChunk, Double)]
```

> [!IMPORTANT]
> Before using this library, you must install the [pgvector](https://github.com/pgvector/pgvector)
> extension in your PostgreSQL database:
>
> ```sql
> CREATE EXTENSION vector;
> ```
>
> You must also register the pgvector type OID
> **once during app startup** before any query that selects a `@Vector` column:
>
> ```swift
> // In configure.swift:
> try await FPGVector.registerVectorTypes(on: databases.database(...))
> ```
>
> Without this call, decoding a `vector` column crashes with `FluentError.invalidField`.
> The `allWithDistance(_:to:limit:)` method calls this automatically, but regular
> `Model.query(on: db).all()` queries do not.

## FileStorage

S3 file storage for Vapor with a friendly, driver-agnostic API. Upload,
download, stream, sign URLs, and delete objects in Amazon S3 or any
S3-compatible provider (Cloudflare R2, MinIO, DigitalOcean Spaces, …).

Add the product to your target:

```swift
.target(name: "App", dependencies: [
    .product(name: "FileStorage", package: "vapor-utilities"),
]),
```

### Configuration

Create a `FileStorages` registry in `configure.swift`, register the S3 driver,
and let the application manage its lifecycle. Credentials are provided
explicitly — the driver never reads environment variables itself:

```swift
import FileStorage

let fileStorages = FileStorages()
let config = app.configReader
fileStorages.use(.s3(.init(
    bucket: config.string(forKey: "s3.bucket") ?? "",
    region: config.string(forKey: "s3.region").map(Region.init(rawValue:)) ?? .eucentral1,
    accessKeyId: config.string(forKey: "s3.accessKeyId") ?? "",
    secretAccessKey: config.string(forKey: "s3.secretAccessKey") ?? "",
    endpoint: config.string(forKey: "s3.endpoint").flatMap(URL.init(string:))
)))
app.addService(fileStorages)
```

Pass `fileStorages` to the controllers that need it.

For S3-compatible providers, set `region` to the provider's region name
(Cloudflare R2 uses `Region.other("auto")`) and `endpoint` to its URL:

```swift
fileStorages.use(.s3(.init(
    bucket: "my-bucket",
    region: .other("auto"),
    accessKeyId: config.string(forKey: "s3.accessKeyId") ?? "",
    secretAccessKey: config.string(forKey: "s3.secretAccessKey") ?? "",
    endpoint: URL(string: "https://<account-id>.r2.cloudflarestorage.com")
)))
```

### Usage

```swift
import FileStorage

let storage = fileStorages.storage()

// Upload from request content
let key = "avatars/\(user.id).png"
try await storage.upload(data: try await req.body.data() ?? Data(), key: key, contentType: "image/png")

// Upload a multipart file part
let file = try await req.content.decode(File.self)
try await storage.upload(file: file, key: "docs/report.pdf")

// Download into memory
let data = try await storage.get(key: key)

// Stream a file back to the client
return try await storage.stream(key: "videos/intro.mp4")

// Presigned URL for a download, overriding the stored response headers
let url = try await storage.presignedURL(
    key: "reports/june.pdf",
    method: .get,
    expiresIn: .seconds(3600),
    parameters: [
        "response-content-type": "application/pdf",
        "response-content-disposition": "attachment; filename=\"june.pdf\""
    ]
)

// Presigned URL for a direct client upload (signed headers must match)
var headers = HTTPFields()
headers[.contentType] = "application/json"
let url = try await storage.presignedURL(
    key: "drafts/\(id).json",
    method: .put,
    expiresIn: .seconds(900),
    headers: headers
)

// Metadata and deletion
let metadata = try await storage.metadata(key: key)
try await storage.delete(key: key)
```

### Errors

Common failures map to named cases:

```swift
do {
    try await storage.get(key: key)
} catch StorageError.notFound {
    throw Abort(.notFound)
} catch StorageError.accessDenied {
    throw Abort(.forbidden)
} catch {
    throw Abort(.internalServerError)
}
```

Everything else is wrapped as `StorageError.failure` with the backend status,
error code, message, and request ID when available.

### Multiple drivers

`FileStorage` is driver-agnostic. Register additional drivers under named
identifiers and select them per request:

```swift
fileStorages.use(.s3(.init(/* … */)), as: .init(string: "uploads"))
fileStorages.use(.s3(.init(/* … */)), as: .init(string: "archives"))

let url = try await fileStorages.storage(.init(string: "archives")).presignedURL(key: key, method: .get, expiresIn: .seconds(3600))
```

### S3 code generation

The S3 client is generated at build time from the Smithy model in
`Sources/FileStorage/aws-models/` by the `SotoCodeGeneratorPlugin`, configured
via `Sources/FileStorage/soto.config.json`. To refresh the model, run
`swift package plugin download-aws-models` and trim `endpoints.json` to the
`s3` service entries.

## Running Tests

```bash
swift test
```

## Authors

This library is developed by Lei Nelissen at Studio Falkland.

![Studio Falkland](./Documentation/falkland-logo-long-orange.svg)

## License

Licensed under the **European Union Public Licence v. 1.2 (EUPL-1.2)**. See [`LICENSE`](LICENSE) for the full text.
