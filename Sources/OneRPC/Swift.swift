import SwiftParser
import SwiftSyntax

/// Between backticks where the schema wrote them, and where the name alone is no value (await).
private func escapedName(_ field: Field) -> String {
  field.isEscaped || Parser.parse(source: "_ = \(field.name)").hasError
    ? "`\(field.name)`" : field.name
}

/// A label takes any word bare but the one that would open a parameter (inout); backticks around another are a
/// warning.
private func label(_ field: Field) -> String {
  Parser.parse(source: "f(\(field.name): 0)").hasError ? "`\(field.name)`" : field.name
}

private func swiftType(_ type: FieldType) -> String {
  switch type {
  case .time: "Foundation.Date?"
  case .value(let value): swiftType(value)
  }
}

private func swiftType(_ type: Wire, structPrefix: String = "") -> String {
  switch type {
  case .string: "String"
  case .bool: "Bool"
  case .int: "Int"
  case .int64: "Int64"
  case .double: "Double"
  case .list(let inner): "[" + swiftType(inner, structPrefix: structPrefix) + "]"
  case .optional(let inner): swiftType(inner, structPrefix: structPrefix) + "?"
  case .structure(let name): structPrefix + name
  }
}

/// What a missing or null key reads as, and nil for a field whose type is optional.
private func swiftZero(_ type: FieldType, emptyStructures: Set<String>) -> String? {
  switch type {
  case .value(.string): "\"\""
  case .value(.bool): "false"
  case .value(.int), .value(.int64), .value(.double): "0"
  case .value(.list): "[]"
  case .value(.optional), .time: nil
  case .value(.structure(let name)): emptyStructures.contains(name) ? ".init()" : ".zero"
  }
}

func swiftText(_ schema: Schema, pathPrefix: String, schemaFolder: String) -> String {
  let structures = schema.structures
  var out = header(schemaFolder: schemaFolder)
  out += """

    import Foundation

    /// The wire types of \(schemaFolder). An app type that needs another shape
    /// converts from these. A missing or null key reads as the field's zero value.
    public enum API {

    """
  for structure in schema.shared {
    out += declaration(of: structure, named: structure.name, indent: "    ") + "\n"
  }
  for method in schema.methods where !method.structures.isEmpty {
    let declarations = method.structures.map {
      declaration(
        of: $0, named: String($0.name.dropFirst(method.name.count + 1)), indent: "        ")
    }
    out += "    public enum \(method.name) {\n" + declarations.joined(separator: "\n") + "    }\n\n"
  }
  out += """
        /// What every method's path starts with, relative to the server's base URL.
        public static let pathPrefix = "\(pathPrefix)"
    }


    """
  let emptyStructures = Set(structures.filter(\.fields.isEmpty).map(\.name))
  let heldBare = Set(
    structures.flatMap(\.fields).compactMap { field in
      if case .value(.structure(let name)) = field.type { name } else { nil }
    })
  for structure in structures where !structure.fields.isEmpty {
    out += coding(
      of: structure, hasZero: heldBare.contains(structure.name), emptyStructures: emptyStructures)
  }
  if structures.contains(where: \.hasTime) {
    out += swiftTimeCoding
  }
  out += client(methods: schema.methods, errorBody: schema.errorBody)
  return out
}

private func declaration(of structure: Structure, named name: String, indent: String) -> String {
  var out = "\(indent)public struct \(name): Codable, Hashable, Sendable {\n"
  if structure.fields.isEmpty {
    return out + "\(indent)    public init() {}\n\(indent)}\n"
  }
  for field in structure.fields {
    out += "\(indent)    public var \(escapedName(field)): \(swiftType(field.type))\n"
  }
  out += "\n\(indent)    public init(\n"
  for (index, field) in structure.fields.enumerated() {
    let comma = index == structure.fields.count - 1 ? "" : ","
    // an optional's alone defaults, as in the init Swift writes: a field added to the schema is an argument
    // every construction site gives
    let initial = swiftZero(field.type, emptyStructures: []) == nil ? " = nil" : ""
    out += "\(indent)        \(escapedName(field)): \(swiftType(field.type))\(initial)\(comma)\n"
  }
  out += "\(indent)    ) {\n"
  for field in structure.fields {
    out += "\(indent)        self.\(escapedName(field)) = \(escapedName(field))\n"
  }
  out += "\(indent)    }\n\n\(indent)    enum CodingKeys: String, CodingKey {\n"
  for field in structure.fields {
    out += "\(indent)        case \(escapedName(field)) = \"\(field.jsonName)\"\n"
  }
  return out + "\(indent)    }\n\(indent)}\n"
}

/// hasZero for a struct a field holds bare, whose missing key reads as its zero: private to the file, so the app
/// builds the type with each argument.
private func coding(of structure: Structure, hasZero: Bool, emptyStructures: Set<String>) -> String
{
  var out = "extension API.\(structure.name) {\n"
  if hasZero {
    let arguments = structure.fields.compactMap { field in
      swiftZero(field.type, emptyStructures: emptyStructures).map { "\(label(field)): \($0)" }
    }
    out +=
      "    fileprivate static let zero = API.\(structure.name)(\(arguments.joined(separator: ", ")))\n\n"
  }
  out += "    public init(from decoder: Decoder) throws {\n"
  out += "        let c = try decoder.container(keyedBy: CodingKeys.self)\n        try self.init(\n"
  for (index, field) in structure.fields.enumerated() {
    let comma = index == structure.fields.count - 1 ? "" : ","
    let key = ".\(escapedName(field))"
    out += "            \(label(field)): "
    switch field.type {
    case .time:
      out += "c.time(forKey: \(key))"
    case .value(let value):
      let zero = swiftZero(field.type, emptyStructures: emptyStructures).map { " ?? " + $0 } ?? ""
      let read = if case .optional(let inner) = value { inner } else { value }
      out +=
        "c.decodeIfPresent(\(swiftType(read, structPrefix: "API.")).self, forKey: \(key))\(zero)"
    }
    out += comma + "\n"
  }
  out += "        )\n    }\n"
  if structure.hasTime {
    // each field as Swift writes it for a type with no time, and each time by encode(time:forKey:)
    out += "\n    public func encode(to encoder: Encoder) throws {\n"
    out += "        var c = encoder.container(keyedBy: CodingKeys.self)\n"
    for field in structure.fields {
      let key = ".\(escapedName(field))"
      switch field.type {
      // self.: a field may be named c or encoder
      case .time: out += "        try c.encode(time: self.\(escapedName(field)), forKey: \(key))\n"
      case .value(.optional):
        out += "        try c.encodeIfPresent(self.\(escapedName(field)), forKey: \(key))\n"
      case .value(.string), .value(.bool), .value(.int), .value(.int64), .value(.double),
        .value(.structure), .value(.list):
        out += "        try c.encode(self.\(escapedName(field)), forKey: \(key))\n"
      }
    }
    out += "    }\n"
  }
  return out + "}\n\n"
}

private let swiftTimeCoding = #"""
  extension KeyedDecodingContainer {
      /// A time as the server writes it, the milliseconds since 1970; a missing
      /// or null key is no time.
      fileprivate func time(forKey key: Key) throws -> Date? {
          guard let milliseconds = try decodeIfPresent(Int64.self, forKey: key) else { return nil }
          return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
      }
  }

  extension KeyedEncodingContainer {
      /// A time to its nearest millisecond; no time writes no key, and a time
      /// that is no number of milliseconds (infinite, not a number) is refused.
      fileprivate mutating func encode(time: Date?, forKey key: Key) throws {
          guard let time else { return }
          guard let milliseconds = Int64(exactly: (time.timeIntervalSince1970 * 1000).rounded()) else {
              throw EncodingError.invalidValue(time, .init(codingPath: codingPath + [key], debugDescription: "\(time.timeIntervalSince1970) seconds since 1970 is no time the API holds"))
          }
          try encode(milliseconds, forKey: key)
      }
  }


  """#

func swiftName(_ name: String) -> String {
  Parser.parse(source: "func \(name)() {}").hasError ? "`\(name)`" : name
}

private func clientTypes(errorBody: String) -> String {
  #"""
  /// One request of the API: name is its method's, the path after API.pathPrefix.
  public enum APIRequest: Hashable, Sendable {
      case get(name: String)
      case post(name: String, body: Data)

      public var verb: APIVerb {
          switch self {
          case .get: .get
          case .post: .post
          }
      }

      /// Relative to the server's base URL.
      public var path: String {
          switch self {
          case .get(let name), .post(let name, _): API.pathPrefix + name
          }
      }

      /// The JSON a POST carries; a GET carries none.
      public var body: Data? {
          switch self {
          case .get: nil
          case .post(_, let body): body
          }
      }
  }

  public enum APIVerb: String, Sendable {
      case get = "GET"
      case post = "POST"
  }

  /// The status and body of one answer: what a transport returns and what apiAnswer gives the server to send.
  public struct APIResponse: Hashable, Sendable {
      public var status: Int
      public var body: Data

      public init(status: Int, body: Data) {
          self.status = status
          self.body = body
      }
  }

  /// Sends one request to the server, its verb, path and body, and returns the answer, whatever the
  /// status; send throws when it has no answer to return.
  public protocol APITransport: Sendable {
      associatedtype Failure: Error

      func send(_ request: APIRequest) async throws(Failure) -> APIResponse
  }

  /// Everything a method's client function throws.
  public enum APICallError<Failure: Error>: Error {
      /// The input is one JSON cannot hold (a Double that is no number); nothing was sent.
      case unwritableInput(method: String, why: String)
      /// What send threw. The server may have run the method: a timeout is thrown after the request reached it.
      case sendFailed(method: String, failure: Failure)
      /// The server answered with another status than 200 and the schema's error body.
      case refused(method: String, status: Int, error: API.\#(errorBody))
      /// The body is not JSON of what its status says it holds: a 200's the method's output, another's the error body.
      case unreadableAnswer(method: String, response: APIResponse, why: String)
  }

  extension APICallError: Equatable where Failure: Equatable {}


  """#
}

private func clientAnswer(errorBody: String) -> String {
  #"""
      fileprivate func answer<Output: Decodable & Sendable>(to request: APIRequest, of method: String) async throws(APICallError<Failure>) -> Output {
          let response: APIResponse
          do { response = try await send(request) } catch { throw .sendFailed(method: method, failure: error) }
          guard response.status == 200 else {
              let error: API.\#(errorBody) = try read(response, of: method)
              throw .refused(method: method, status: response.status, error: error)
          }
          return try read(response, of: method)
      }

      fileprivate func read<Body: Decodable>(_ response: APIResponse, of method: String) throws(APICallError<Failure>) -> Body {
          do {
              return try JSONDecoder().decode(Body.self, from: response.body)
          } catch {
              throw .unreadableAnswer(method: method, response: response, why: "\(error)")
          }
      }

  """#
}

private let clientBody = #"""

      fileprivate func body<Input: Encodable>(_ input: Input, of method: String) throws(APICallError<Failure>) -> Data {
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.sortedKeys]
          do {
              return try encoder.encode(input)
          } catch {
              throw .unwritableInput(method: method, why: "\(error)")
          }
      }

  """#

/// A method with no output reads its answer as a type with no field: any JSON is read, and a body that is no JSON
/// is an unreadable answer.
private let clientNothing = """
  /// What the answer of a method with no output is read as: any JSON.
  private struct APINothing: Decodable {}


  """

private func client(methods: [Method], errorBody: String) -> String {
  var out = clientTypes(errorBody: errorBody)
  if methods.contains(where: { $0.output == nil }) {
    out += clientNothing
  }
  out += "extension APITransport {\n"
  for (index, method) in methods.enumerated() {
    if index > 0 {
      out += "\n"
    }
    let function = swiftName(lowercasingFirst(method.name))
    let name = method.name
    let (parameter, request): (String, String) =
      switch method.call {
      case .get: ("", ".get(name: \"\(name)\")")
      case .post(let input?, _):
        (
          "_ input: API.\(input.name)",
          ".post(name: \"\(name)\", body: try body(input, of: \"\(name)\"))"
        )
      // what a type with no field is written as
      case .post(nil, _): ("", ".post(name: \"\(name)\", body: Data(\"{}\".utf8))")
      }
    let (returned, read) =
      method.output.map { (" -> API.\($0.name)", "") } ?? ("", "let _: APINothing = ")
    out +=
      "    public func \(function)(\(parameter)) async throws(APICallError<Failure>)\(returned) {\n"
    out += "        \(read)try await answer(to: \(request), of: \"\(name)\")\n    }\n"
  }
  return out + "}\n\nextension APITransport {\n" + clientAnswer(errorBody: errorBody)
    + clientBody + "}\n"
}
