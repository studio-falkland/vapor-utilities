import Vapor

/// Converts validation errors into the stable JSON body with a 400 status.
/// Other errors propagate to Vapor's default error middleware.
///
/// Register it once. Middleware added with `use` runs inside the default error
/// middleware, so validation errors are handled here first:
///
/// ```swift
/// app.middleware.use(ValidationErrorMiddleware())
/// ```
public struct ValidationErrorMiddleware: Middleware {
    public init() {}

    public func respond(to request: Request, chainingTo next: any Responder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch let error as ValidationsError {
            return try await error.jsonBody.encodeResponse(status: .badRequest, for: request)
        }
    }
}
