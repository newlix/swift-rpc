/// Every switch over it names each case, with no default, so the compiler asks about a case added later.
enum FieldType: Equatable {
  case time
  case value(Wire)

  var structureOutsideLists: String? {
    switch self {
    case .time: nil
    case .value(let value): value.structureOutsideLists
    }
  }

  var structure: String? {
    switch self {
    case .time: nil
    case .value(let value): value.structure
    }
  }
}

indirect enum Wire: Equatable {
  case string
  case bool
  case int
  case int64
  case double
  case structure(String)
  case list(Wire)
  case optional(Wire)

  var structureOutsideLists: String? {
    switch self {
    case .structure(let name): name
    case .optional(let inner): inner.structureOutsideLists
    case .string, .bool, .int, .int64, .double, .list: nil
    }
  }

  var structure: String? {
    switch self {
    case .structure(let name): name
    case .list(let inner), .optional(let inner): inner.structure
    case .string, .bool, .int, .int64, .double: nil
    }
  }
}

struct Field: Equatable {
  let name: String
  let isEscaped: Bool
  let jsonName: String
  let type: FieldType
}

struct Structure: Equatable {
  let name: String
  let fields: [Field]

  var hasTime: Bool { fields.contains { $0.type == .time } }
}

let takenNames: Set<String> = [
  "String", "Bool", "Int", "Int64", "Double", "Date", "API", "APITransport", "CodingKeys",
  "CodingKey", "Decoder", "Encoder", "Codable", "Hashable", "Sendable", "Foundation", "Type",
  "Protocol",
  "Boolean", "Long", "List", "Json", "KSerializer", "SerialName", "Serializable",
  "SerialDescriptor", "PrimitiveSerialDescriptor", "PrimitiveKind", "JsonDecoder", "ApiJson",
  "ApiTimeSerializer", "ApiNothing", "ApiTransport", "API_PATH_PREFIX", "APIRequest", "APIVerb",
  "APIResponse",
  "APICallError", "APINothing", "ApiRequest", "ApiResponse", "ApiCallException", "ApiRefused",
  "ApiUnreadableAnswer", "ApiUnwritableInput", "ApiVerb", "IllegalArgumentException", "Exception",
  "Throwable", "GET", "POST", "Input", "Output",
]

struct Schema {
  /// The schema structs outside the methods, each after those it holds outside a list.
  var shared: [Structure]
  var methods: [Method]
  /// The name of the one struct of shared written : Error, the body of a response of another status than 200.
  var errorBody: String

  var structures: [Structure] { shared + methods.flatMap(\.structures) }
}

/// Its Input and Output are named "<method>.Input" and "<method>.Output", as the generated files reach them.
/// One the schema declares with no field is nil: the generated files hold no type for it, the client function
/// takes no input or returns nothing, and so does the handler's.
struct Method {
  let name: String
  let call: Call
  let output: Structure?

  enum Call {
    /// A GET, which a cache in front of the server can answer, so it is called signed out.
    case get
    case post(input: Structure?, access: Access)
  }

  var structures: [Structure] {
    switch call {
    case .get: [output].compactMap(\.self)
    case .post(let input, _): [input, output].compactMap(\.self)
    }
  }
}

enum Access {
  case signedOut
  case signedIn
}

/// What a method's enum inherits, which says who calls it.
enum Marker: String, CaseIterable {
  case signedIn = "SignedIn"
  case signedOut = "SignedOut"
  case get = "Get"

  /// "enum Put: SignedIn (or : SignedOut, or : Get)"
  static func written(for name: String) -> String {
    let others = allCases.dropFirst().map { "or : \($0.rawValue)" }.joined(separator: ", ")
    return "enum \(name): \(allCases[0].rawValue) (\(others))"
  }
}

/// Throws one Refusal of every fault found. A fault of one declaration stops the checks that read what it refused
/// and no other: a declaration refused as a whole has its inside unread, and nothing is said to be missing that it
/// or a file that is not read may hold.
func schema(sources: [(file: String, text: String)], notUTF8: [String], schemaFolder: String)
  throws(Refusal) -> Schema
{
  var faults = notUTF8.map {
    Fault("the file is not UTF-8 text; save it as UTF-8", file: $0, line: 1)
  }
  var structs: [StructDeclaration] = []
  var declaredMethods: [MethodDeclaration] = []
  var refusedNames: Set<String> = []
  var hidden = notUTF8.isEmpty ? Hidden() : .everything
  for source in sources {
    let found = declarations(in: source.text, file: source.file)
    structs += found.structs
    declaredMethods += found.methods
    faults += found.faults
    refusedNames.formUnion(found.refusedNames)
    hidden.formUnion(found.hidden)
  }
  var walk = Walk(
    methodNames: Set(declaredMethods.map(\.name)), refusedNames: refusedNames,
    anyNameMayBeHidden: hidden.mayBeAnyName)
  var firsts: [StructDeclaration] = []
  for declared in structs where walk.declared[declared.name] == nil {
    walk.declared[declared.name] = declared
    firsts.append(declared)
  }
  for first in firsts {
    let all = structs.filter { $0.name == first.name }
    if all.count > 1 {
      walk.refuse(
        "the schema struct \(first.name) is declared here and at \(places(all.dropFirst())); take one out",
        file: first.file, line: first.line)
    }
  }
  if declaredMethods.isEmpty {
    hidden.mayBeHolder = true
    if !hidden.mayBeMethod {
      walk.faults.append(
        Fault(
          "no method is declared under \(schemaFolder); a method is written enum Name: SignedIn { struct Input { … }; struct Output { … } }, or SignedOut, or Get with an Output alone"
        ))
    }
  }
  var methods: [Method] = []
  var methodsSeen: Set<String> = []
  for declared in declaredMethods {
    let twins = declaredMethods.filter { $0.name == declared.name }
    if twins.count > 1, methodsSeen.insert(declared.name).inserted {
      walk.refuse(
        "the method \(declared.name) is declared here and at \(places(twins.dropFirst())); take one out",
        file: declared.file, line: declared.line)
    }
    if let made = method(declared, walk: &walk) {
      methods.append(made)
    }
  }
  let errors = firsts.filter { $0.inherited == ["Error"] }
  if errors.count > 1 {
    walk.refuse(
      "\(errors[0].name) is written : Error here and another schema struct at \(places(errors.dropFirst())); the schema has one error body, so take : Error off one",
      file: errors[0].file, line: errors[0].line)
  }
  for error in errors {
    walk.visit(error)
  }
  if errors.count == 1, errors[0].properties.isEmpty {
    walk.refuse(
      "\(errors[0].name) is the schema's error body and has no field; give it one, var code: String, so a body that is no JSON object is not read as it",
      file: errors[0].file, line: errors[0].line)
  }
  // struct E: Error, Codable and struct E: Swift.Error are refused for what they inherit
  let isErrorWrittenAnotherWay = firsts.contains { declared in
    declared.inherited != ["Error"]
      && declared.inherited.contains { $0 == "Error" || $0.hasSuffix(".Error") }
  }
  if errors.isEmpty, !hidden.mayBeErrorBody, !isErrorWrittenAnotherWay {
    walk.faults.append(
      Fault(
        "no error body is declared under \(schemaFolder); declare the one schema struct written : Error, which a response of another status than 200 holds: struct ErrorBody: Error { var code: String }"
      ))
  }
  for unreached in firsts where !walk.seen.contains(unreached.name) {
    if unreached.inherited.isEmpty, !hidden.mayBeHolder {
      walk.refuse(
        "\(unreached.name) is declared and no method reaches it; hold it in a field of a method's Input or Output, or take it out",
        file: unreached.file, line: unreached.line)
    } else {
      // what would reach it is refused, or it is refused for what it inherits: its own faults are told all the same
      walk.visit(unreached)
    }
  }
  for cycle in cycles(in: walk.found) {
    if let first = walk.declared[cycle[0]] {
      walk.refuse(
        "\(cycle.joined(separator: " holds ")) with no list between, and a Swift struct cannot hold itself; hold it in a list",
        file: first.file, line: first.line)
    }
  }
  faults += walk.faults
  guard faults.isEmpty, let error = errors.first else {
    throw Refusal(faults)
  }
  return Schema(shared: walk.found, methods: methods, errorBody: error.name)
}

/// "Schema/A.swift:2 and at Schema/B.swift:1"
private func places(_ declared: some Sequence<StructDeclaration>) -> String {
  declared.map { "\($0.file):\($0.line)" }.joined(separator: " and at ")
}

private func places(_ declared: some Sequence<MethodDeclaration>) -> String {
  declared.map { "\($0.file):\($0.line)" }.joined(separator: " and at ")
}

/// nil for a method with a fault in what a Method is made of.
private func method(_ declared: MethodDeclaration, walk: inout Walk) -> Method? {
  let name = declared.name
  walk.refuseName(name, of: .method, file: declared.file, line: declared.line)
  if let twin = walk.declared[name] {
    walk.refuse(
      "\(name) is a method here and a schema struct at \(twin.file):\(twin.line); the generated files hold both under one name, so give one another name",
      file: declared.file, line: declared.line)
  }
  let input = declared.input.map { walk.structure(ofAMethods: $0) }
  let output = declared.output.map { walk.structure(ofAMethods: $0) }
  let held = { (structure: Structure) in structure.fields.isEmpty ? nil : structure }
  if output == nil {
    walk.refuse(
      "\(name) declares no struct Output; a method's answer is written struct Output { … } inside it, with no fields when it answers nothing",
      file: declared.file, line: declared.line)
  }
  switch declared.marker {
  case .get:
    if let written = declared.input {
      walk.refuse(
        "\(name) is a Get, which is sent with no body, and declares struct Input; take the Input out, or write enum \(name): SignedOut",
        file: declared.file, line: written.line)
    }
    return output.map { Method(name: name, call: .get, output: held($0)) }
  case .signedIn, .signedOut:
    guard let input else {
      walk.refuse(
        "\(name) declares no struct Input; what a method takes is written struct Input { … } inside it, with no fields when it takes nothing",
        file: declared.file, line: declared.line)
      return nil
    }
    let access: Access = declared.marker == .signedIn ? .signedIn : .signedOut
    return output.map {
      Method(name: name, call: .post(input: held(input), access: access), output: held($0))
    }
  case nil:
    return nil
  }
}

enum Named {
  case method
  case structure

  var words: String {
    switch self {
    case .method: "a method"
    case .structure: "a schema struct"
    }
  }
}

/// Every cycle that shares no struct with one before it.
private func cycles(in structures: [Structure]) -> [[String]] {
  var held: [String: [String]] = [:]
  for structure in structures {
    held[structure.name] = structure.fields.compactMap { $0.type.structureOutsideLists }
  }
  var done: Set<String> = []
  func search(_ name: String, path: [String]) -> [String]? {
    if let start = path.firstIndex(of: name) {
      return Array(path[start...]) + [name]
    }
    if done.contains(name) {
      return nil
    }
    for inner in held[name] ?? [] {
      if let found = search(inner, path: path + [name]) {
        return found
      }
    }
    done.insert(name)
    return nil
  }
  var found: [[String]] = []
  for structure in structures {
    if let cycle = search(structure.name, path: []) {
      found.append(cycle)
      done.formUnion(cycle)
    }
  }
  return found
}

private struct Walk {
  let methodNames: Set<String>
  let refusedNames: Set<String>
  let anyNameMayBeHidden: Bool
  /// The first declaration of each name.
  var declared: [String: StructDeclaration] = [:]
  var seen: Set<String> = []
  var found: [Structure] = []
  var faults: [Fault] = []

  mutating func refuse(_ text: String, file: String, line: Int) {
    faults.append(Fault(text, file: file, line: line))
  }

  mutating func refuseName(_ name: String, of kind: Named, file: String, line: Int) {
    if name.contains("`") {
      refuse(
        "\(kind.words) is named \(name), a word Swift reserves; give it another name", file: file,
        line: line)
    } else if takenNames.contains(name) {
      refuse(
        "\(kind.words) is named \(name), a name the generated files use; give it another name",
        file: file, line: line)
    } else if name.first.map({ $0.isASCII && $0.isUppercase }) != true {
      let capital = name.prefix(1).uppercased() + name.dropFirst()
      let example = capital.first.map { $0.isASCII && $0.isUppercase } == true ? ", \(capital)" : ""
      refuse(
        "\(kind.words) is named \(name); begin its name with a capital letter A to Z\(example)",
        file: file, line: line)
    } else if kind == .method,
      !name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
    {
      refuse(
        "a method is named \(name); its name is its path, so it is ASCII letters, digits and _",
        file: file, line: line)
    }
  }

  /// A struct outside the methods, found once, after the structs its fields hold.
  mutating func visit(_ declaration: StructDeclaration) {
    guard seen.insert(declaration.name).inserted else {
      return
    }
    refuseName(declaration.name, of: .structure, file: declaration.file, line: declaration.line)
    if !declaration.inherited.isEmpty, declaration.inherited != ["Error"] {
      refuseInheritance(of: declaration)
    }
    found.append(structure(of: declaration))
  }

  /// A method's Input or Output, which no field holds and no name check reads: its name is the method's.
  mutating func structure(ofAMethods declaration: StructDeclaration) -> Structure {
    if !declaration.inherited.isEmpty {
      refuseInheritance(of: declaration)
    }
    return structure(of: declaration)
  }

  mutating func refuseInheritance(of declaration: StructDeclaration) {
    refuse(
      "\(declaration.name) is written : \(declaration.inherited.joined(separator: ", ")); take it out, the generated type is Codable, Hashable and Sendable already; only the error body inherits, : Error",
      file: declaration.file, line: declaration.line)
  }

  /// The fields with no fault.
  private mutating func structure(of declaration: StructDeclaration) -> Structure {
    let name = declaration.name
    let file = declaration.file
    var fields: [Field] = []
    var jsonNames: [(field: String, jsonName: String)] = []
    for (index, property) in declaration.properties.enumerated() {
      // before any fault of the field: a struct it names is reached, however the field is written
      for held in property.type?.names ?? [] {
        if let held = declared[held] {
          visit(held)
        }
      }
      let twins = declaration.properties.enumerated().filter { $0.element.name == property.name }
      if twins.first?.offset != index {
        continue
      }
      if twins.count > 1 {
        let others = twins.dropFirst().map { "\(file):\($0.element.line)" }
        refuse(
          "\(name).\(property.name) is declared here and at \(others.joined(separator: " and at ")); take one out",
          file: file, line: property.line)
      }
      if property.name.first?.isUppercase == true {
        refuse(
          "\(name).\(property.name) begins with a capital letter, as the types the generated files name do; begin it with a small letter, and write its JSON name in CodingKeys (case \(lowercasingFirst(property.name)) = \"\(property.name)\")",
          file: file, line: property.line)
      }
      let swiftsOwn: String? =
        switch property.name {
        case "hashValue": "the generated type is Hashable, which has a hashValue of its own"
        case "self": "Swift reads a value's .self as the value"
        default: nil
        }
      if let swiftsOwn {
        refuse(
          "\(name).\(property.name) is a property; \(swiftsOwn), so give it another name",
          file: file, line: property.line)
      }
      let type = fieldType(of: property, in: declaration)
      guard let jsonName = jsonName(of: property, in: declaration) else {
        continue
      }
      if let other = jsonNames.first(where: { $0.jsonName == jsonName }) {
        refuse(
          "\(name).\(other.field) and \(name).\(property.name) have one JSON name, \"\(jsonName)\"; give one another raw value in CodingKeys",
          file: file, line: keyLine(of: property, in: declaration))
      }
      jsonNames.append((property.name, jsonName))
      if let type {
        fields.append(
          Field(name: property.name, isEscaped: property.isEscaped, jsonName: jsonName, type: type))
      }
    }
    for key in declaration.codingKeys ?? []
    where !declaration.properties.contains(where: { $0.name == key.name }) {
      refuse(
        "\(name)'s CodingKeys has a case \(key.name), and \(name) has no field \(key.name); take the case out or declare var \(key.name)",
        file: file, line: key.line)
    }
    return Structure(name: name, fields: fields)
  }

  private func keyLine(of property: Property, in declaration: StructDeclaration) -> Int {
    declaration.codingKeys?.first { $0.name == property.name }?.line ?? property.line
  }

  private mutating func jsonName(of property: Property, in declaration: StructDeclaration)
    -> String?
  {
    let field = "\(declaration.name).\(property.name)"
    let line = keyLine(of: property, in: declaration)
    guard let keys = declaration.codingKeys else { return property.name }
    guard let key = keys.first(where: { $0.name == property.name }) else {
      refuse(
        "\(field) has no case in \(declaration.name)'s CodingKeys, so it is not on the wire; give it a case, or take it out of the schema struct",
        file: declaration.file, line: line)
      return nil
    }
    guard let jsonName = key.jsonName else {
      refuse(
        "\(field)'s case in CodingKeys has the raw value \(key.rawText); write one string literal with no backslash and no interpolation",
        file: declaration.file, line: line)
      return nil
    }
    if jsonName.isEmpty || jsonName.contains(where: { "\"$".contains($0) }) {
      refuse(
        "\(field)'s JSON name \"\(jsonName)\" is empty or holds a quote or a dollar sign; write a name that is not empty and holds neither",
        file: declaration.file, line: line)
      return nil
    }
    return jsonName
  }

  private mutating func fieldType(of property: Property, in declaration: StructDeclaration)
    -> FieldType?
  {
    let field = "\(declaration.name).\(property.name)"
    func fault(_ text: String) -> Fault {
      Fault(text, file: declaration.file, line: property.line)
    }
    if let attribute = property.attributes.first {
      faults.append(
        fault(
          "\(field) has the attribute \(attribute); a field is written var \(property.name): Type alone"
        ))
      return nil
    }
    guard let written = property.type else {
      faults.append(
        fault(
          "\(field) has no type written after its own name; write it (var \(property.name): Int)"))
      return nil
    }
    if written.hasOptionalOfOptional {
      var once = property.typeText
      while once.contains("??") {
        once = once.replacing("??", with: "?")
      }
      faults.append(
        fault(
          "\(field) has type \(property.typeText), an optional of an optional, which JSON cannot tell from an optional; write \(once)"
        ))
      return nil
    }
    if written == .optional(.date) {
      return .time
    }
    return wire(
      written,
      at: Place(
        file: declaration.file, line: property.line, field: field, typeText: property.typeText,
        isTop: true)
    ).map { .value($0) }
  }

  private struct Place {
    let file: String
    let line: Int
    let field: String
    let typeText: String
    var isTop: Bool
  }

  /// nil for a type that is refused, or that names what is refused as a whole.
  private mutating func wire(_ written: WrittenType, at place: Place) -> Wire? {
    var inside = place
    inside.isTop = false
    func fault(_ text: String) -> Fault {
      Fault("\(place.field) has type \(place.typeText)\(text)", file: place.file, line: place.line)
    }
    switch written {
    case .string: return .string
    case .bool: return .bool
    case .int: return .int
    case .int64: return .int64
    case .double: return .double
    case .list(let inner): return wire(inner, at: inside).map { .list($0) }
    case .optional(let inner): return wire(inner, at: inside).map { .optional($0) }
    case .named(let name):
      if declared[name] != nil {
        return .structure(name)
      }
      if ["Input", "Output"].contains(name) || methodNames.contains(name) {
        faults.append(fault(methodsOwn))
      } else if !anyNameMayBeHidden, !refusedNames.contains(name) {
        faults.append(fault(", and no schema struct \(name) is declared; \(typeRule)"))
      }
      return nil
    case .other:
      if place.typeText.contains(".Input") || place.typeText.contains(".Output") {
        faults.append(fault(methodsOwn))
      } else {
        faults.append(fault(", which the apps cannot read; \(typeRule)"))
      }
      return nil
    case .date:
      // under a list: Date? alone is a time, and an optional of an optional is refused before this
      faults.append(
        fault(
          place.isTop
            ? "; a time is a field of type Date?, nil for no time"
            : ", a list of times, which the apps cannot read; write a list of a schema struct that holds the Date?"
        ))
      return nil
    }
  }

  private let methodsOwn =
    ", a method or a method's own Input or Output, which no field holds; declare what two methods hold as a schema struct at the top level"

  private let typeRule =
    "a field's type is String, Bool, Int, Int64, Double, Date?, T?, [T] or a schema struct"
}
