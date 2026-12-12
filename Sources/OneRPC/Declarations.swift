import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

struct StructDeclaration {
  let name: String
  let file: String
  let line: Int
  var inherited: [String] = []
  /// The stored properties that are no static one: a field each, also one whose writing is refused.
  var properties: [Property] = []
  var codingKeys: [KeyCase]?
}

/// An enum at a file's top level that inherits a marker.
struct MethodDeclaration {
  let name: String
  let file: String
  let line: Int
  /// nil when it inherits more than its one marker, which is refused where it is read.
  var marker: Marker?
  /// Named "<method>.Input" and "<method>.Output".
  var input: StructDeclaration?
  var output: StructDeclaration?
}

struct Property {
  let name: String
  let line: Int
  let isEscaped: Bool
  let type: WrittenType?
  let typeText: String
  let attributes: [String]
}

struct KeyCase {
  let name: String
  let jsonName: String?
  let rawText: String
  let line: Int
}

indirect enum WrittenType: Equatable {
  case string
  case bool
  case int
  case int64
  case double
  case date
  case named(String)
  case list(WrittenType)
  case optional(WrittenType)
  case other

  init(_ type: TypeSyntax) {
    if let optional = type.as(OptionalTypeSyntax.self) {
      self = .optional(WrittenType(optional.wrappedType))
    } else if let array = type.as(ArrayTypeSyntax.self) {
      self = .list(WrittenType(array.element))
    } else if let identifier = type.as(IdentifierTypeSyntax.self),
      identifier.genericArgumentClause == nil
    {
      self = WrittenType(name: identifier.name.text)
    } else {
      self = .other
    }
  }

  /// Every name written in it that is no type of Swift's own.
  var names: [String] {
    switch self {
    case .named(let name): [name]
    case .optional(let inner), .list(let inner): inner.names
    case .string, .bool, .int, .int64, .double, .date, .other: []
    }
  }

  var hasOptionalOfOptional: Bool {
    switch self {
    case .optional(.optional): true
    case .optional(let inner), .list(let inner): inner.hasOptionalOfOptional
    case .string, .bool, .int, .int64, .double, .date, .named, .other: false
    }
  }

  private init(name: String) {
    switch name {
    case "String": self = .string
    case "Bool": self = .bool
    case "Int": self = .int
    case "Int64": self = .int64
    case "Double": self = .double
    case "Date": self = .date
    default: self = .named(name)
    }
  }
}

/// What one file declares at its top level, and the faults of how it is written.
struct Declarations {
  var structs: [StructDeclaration] = []
  var methods: [MethodDeclaration] = []
  var faults: [Fault] = []
  /// The names of what is refused as a whole. A field may name one: it is then not said to be declared nowhere.
  var refusedNames: Set<String> = []
  var hidden = Hidden()
}

/// What a declaration refused as a whole, or a file that is not read, may be: the schema is then not said to
/// lack it.
struct Hidden {
  var mayBeMethod = false
  var mayBeErrorBody = false
  /// What holds fields, and so reaches structs.
  var mayBeHolder = false
  /// A declaration of any name.
  var mayBeAnyName = false

  static let everything = Hidden(
    mayBeMethod: true, mayBeErrorBody: true, mayBeHolder: true, mayBeAnyName: true)

  mutating func formUnion(_ other: Hidden) {
    mayBeMethod = mayBeMethod || other.mayBeMethod
    mayBeErrorBody = mayBeErrorBody || other.mayBeErrorBody
    mayBeHolder = mayBeHolder || other.mayBeHolder
    mayBeAnyName = mayBeAnyName || other.mayBeAnyName
  }
}

/// A file that does not parse is refused by its first diagnostic alone: the later ones follow from it.
func declarations(in source: String, file: String) -> Declarations {
  let tree = Parser.parse(source: source)
  var reader = Reader(file: file, lines: SourceLocationConverter(fileName: file, tree: tree))
  if let first = ParseDiagnosticsGenerator.diagnostics(for: tree).first {
    let place = first.location(converter: reader.lines)
    reader.found.faults.append(
      Fault(first.message, file: file, line: place.line, column: place.column))
    reader.found.hidden = .everything
    return reader.found
  }
  for statement in tree.statements {
    reader.read(topLevel: statement.item)
  }
  return reader.found
}

private struct Reader {
  let file: String
  let lines: SourceLocationConverter
  var found = Declarations()

  private func line(of node: some SyntaxProtocol) -> Int {
    node.startLocation(converter: lines).line
  }

  private mutating func fault(_ text: String, line: Int) {
    found.faults.append(Fault(text, file: file, line: line))
  }

  private mutating func fault(_ text: String, at node: some SyntaxProtocol) {
    fault(text, line: line(of: node))
  }

  private func inherited(_ clause: InheritanceClauseSyntax?) -> [String] {
    clause?.inheritedTypes.map(\.type.trimmedDescription) ?? []
  }

  private func hasMarker(_ inherited: [String]) -> Bool {
    inherited.contains { Marker(rawValue: $0) != nil }
  }

  private let topRule =
    "the schema's top level holds import lines, schema structs, struct Name { var field: Type }, and methods, \(Marker.written(for: "Name"))"

  mutating func read(topLevel item: CodeBlockItemSyntax.Item) {
    guard case .decl(let declaration) = item else {
      fault(unread("the code \(quoted(item))"), at: item)
      return
    }
    if declaration.is(ImportDeclSyntax.self) {
      return
    }
    if let node = declaration.as(StructDeclSyntax.self) {
      read(topLevel: node)
    } else if let node = declaration.as(EnumDeclSyntax.self) {
      read(topLevel: node)
    } else if let node = declaration.as(ClassDeclSyntax.self) {
      refuse("a class", named: node.name.text, inherited(node.inheritanceClause), at: node)
    } else if let node = declaration.as(ActorDeclSyntax.self) {
      refuse("an actor", named: node.name.text, inherited(node.inheritanceClause), at: node)
    } else if let node = declaration.as(ProtocolDeclSyntax.self) {
      refuse("a protocol", named: node.name.text, inherited(node.inheritanceClause), at: node)
    } else if let node = declaration.as(ExtensionDeclSyntax.self) {
      let extended = node.extendedType.trimmedDescription
      fault(
        unread("the extension of \(extended)")
          + ", and declare a CodingKeys enum inside its struct",
        at: node)
    } else if let node = declaration.as(TypeAliasDeclSyntax.self) {
      found.refusedNames.insert(node.name.text)
      fault(unread("the typealias \(node.name.text)"), at: node)
    } else if let node = declaration.as(FunctionDeclSyntax.self) {
      fault(unread("the function \(node.name.text)"), at: node)
    } else if let node = declaration.as(VariableDeclSyntax.self) {
      let names = node.bindings.map(\.pattern.trimmedDescription).joined(separator: ", ")
      fault(unread("\(node.bindingSpecifier.text) \(names)"), at: node)
    } else {
      fault(unread("the code \(quoted(declaration))"), at: declaration)
    }
  }

  private func unread(_ what: String) -> String {
    "\(what) is at the schema's top level, where nothing reads it; \(topRule); take it out"
  }

  /// The node's first line up to its body, between backticks.
  private func quoted(_ node: some SyntaxProtocol) -> String {
    let start = node.trimmedDescription.prefix { $0 != "{" && $0 != "\n" }
    return "`\(start.trimmingCharacters(in: .whitespaces))`"
  }

  private mutating func refuse(
    _ kind: String, named name: String, _ inherited: [String], at node: some SyntaxProtocol
  ) {
    found.refusedNames.insert(name)
    found.hidden.mayBeHolder = true
    let after = inherited.joined(separator: ", ")
    if hasMarker(inherited) {
      found.hidden.mayBeMethod = true
      fault(
        "\(name) is \(kind) written : \(after); a method is an enum, \(Marker.written(for: name))",
        at: node)
    } else if inherited.contains("Error") {
      found.hidden.mayBeErrorBody = true
      fault(
        "\(name) is \(kind) written : \(after); the schema's error body is a struct, struct \(name): Error { var code: String }",
        at: node)
    } else {
      fault(
        "\(name) is \(kind); \(topRule); write it as a schema struct, struct \(name) { var field: Type }, or take it out",
        at: node)
    }
  }

  private mutating func read(topLevel node: StructDeclSyntax) {
    let name = node.name.text
    if hasMarker(inherited(node.inheritanceClause)) {
      refuse("a struct", named: name, inherited(node.inheritanceClause), at: node.structKeyword)
    } else {
      found.structs.append(structDeclared(node, named: name))
    }
  }

  private mutating func structDeclared(_ node: StructDeclSyntax, named name: String)
    -> StructDeclaration
  {
    var declared = StructDeclaration(name: name, file: file, line: line(of: node.structKeyword))
    declared.inherited = inherited(node.inheritanceClause)
    if let generic = node.genericParameterClause?.trimmedDescription {
      fault(
        "\(name) is written with generic parameters, \(name)\(generic); take \(generic) out and write each field's own type",
        line: declared.line)
    }
    var keysLine: Int?
    for member in node.memberBlock.members {
      read(member.decl, into: &declared, keysLine: &keysLine)
    }
    return declared
  }

  /// A struct or a method inside another declaration, where no name finds it.
  private mutating func refuseNested(
    _ name: String, _ inherited: [String], inside owner: String, at node: some SyntaxProtocol
  ) {
    found.refusedNames.insert(name)
    found.hidden.mayBeHolder = true
    found.hidden.mayBeMethod = found.hidden.mayBeMethod || hasMarker(inherited)
    found.hidden.mayBeErrorBody = found.hidden.mayBeErrorBody || inherited.contains("Error")
    fault("\(name) is declared inside \(owner); declare it at the top level", at: node)
  }

  private mutating func refuseNested(_ node: StructDeclSyntax, inside owner: String) {
    refuseNested(
      node.name.text, inherited(node.inheritanceClause), inside: owner, at: node.structKeyword)
  }

  private mutating func read(topLevel node: EnumDeclSyntax) {
    let name = node.name.text
    let inherited = inherited(node.inheritanceClause)
    let line = line(of: node.enumKeyword)
    let written =
      "enum \(name)" + (inherited.isEmpty ? "" : ": " + inherited.joined(separator: ", "))
    let whoCalls =
      "\(name) is written \(written); a method says who calls it, \(Marker.written(for: name))"
    let members = node.memberBlock.members.map(\.decl)
    let structs = members.compactMap { $0.as(StructDeclSyntax.self) }
    guard hasMarker(inherited) else {
      found.refusedNames.insert(name)
      if inherited == ["Error"] {
        found.hidden.mayBeErrorBody = true
        fault(
          "\(name) is an enum written : Error; the schema's error body is a struct, struct \(name): Error { var code: String }",
          line: line)
      } else if structs.contains(where: { ["Input", "Output"].contains($0.name.text) }) {
        found.hidden.mayBeMethod = true
        found.hidden.mayBeHolder = true
        fault(whoCalls, line: line)
      } else {
        fault(
          "\(name) is written \(written); the schema's only enums are methods, \(Marker.written(for: name)), and a field holds no enum: write a field of \(name) as String and take the enum out",
          line: line)
        for held in structs {
          refuseNested(held, inside: name)
        }
        for held in members.compactMap({ $0.as(EnumDeclSyntax.self) }) {
          let markers = self.inherited(held.inheritanceClause)
          if hasMarker(markers) {
            refuseNested(held.name.text, markers, inside: name, at: held.enumKeyword)
          }
        }
      }
      return
    }
    var declared = MethodDeclaration(name: name, file: file, line: line)
    if inherited.count == 1 {
      declared.marker = Marker(rawValue: inherited[0])
    } else {
      fault(whoCalls, line: line)
    }
    if let generic = node.genericParameterClause?.trimmedDescription {
      fault(
        "\(name) is written with generic parameters, \(name)\(generic); take \(generic) out",
        line: line)
    }
    var firstLines: [String: Int] = [:]
    for member in members {
      guard let held = member.as(StructDeclSyntax.self) else {
        fault(
          "\(name) has \(description(of: member)); a method is written \(Marker.written(for: "Name")), and holds struct Input and struct Output, nothing else; \(removal(of: member))",
          at: member)
        continue
      }
      let part = held.name.text
      guard ["Input", "Output"].contains(part) else {
        refuseNested(held, inside: name)
        continue
      }
      let partLine = self.line(of: held.structKeyword)
      if let first = firstLines[part] {
        fault(
          "\(name) declares struct \(part) here and at \(file):\(partLine); take one out",
          line: first)
        continue
      }
      firstLines[part] = partLine
      let type = structDeclared(held, named: "\(name).\(part)")
      if part == "Input" {
        declared.input = type
      } else {
        declared.output = type
      }
    }
    found.methods.append(declared)
  }

  private mutating func read(
    _ member: DeclSyntax, into declared: inout StructDeclaration, keysLine: inout Int?
  ) {
    let name = declared.name
    if let variable = member.as(VariableDeclSyntax.self) {
      read(variable, into: &declared)
    } else if let keys = member.as(EnumDeclSyntax.self), keys.name.text == "CodingKeys" {
      if let first = keysLine {
        fault(
          "\(name) declares CodingKeys here and at \(file):\(line(of: member)); take one out",
          line: first)
        return
      }
      keysLine = line(of: member)
      let isOfStrings = keys.inheritanceClause?.inheritedTypes.contains {
        $0.type.trimmedDescription == "String"
      }
      // its cases are unread, as raw values of another type: each field keeps its own name
      guard isOfStrings == true else {
        fault(
          "\(name)'s CodingKeys is not an enum of String raw values; write enum CodingKeys: String, CodingKey",
          at: member)
        return
      }
      declared.codingKeys = cases(of: keys, in: name)
    } else if let alias = member.as(TypeAliasDeclSyntax.self), alias.name.text == "CodingKeys" {
      fault(
        "\(name) names its CodingKeys by a typealias; declare enum CodingKeys: String, CodingKey in the struct",
        at: member)
    } else if let held = member.as(StructDeclSyntax.self) {
      refuseNested(held, inside: name)
    } else if let held = member.as(EnumDeclSyntax.self) {
      let held = held.name.text
      found.refusedNames.insert(held)
      fault(
        "\(name) has the enum \(held); \(memberRule), and a field holds no enum: take \(held) out and write a field of it as String",
        at: member)
    } else {
      fault(
        "\(name) has \(description(of: member)); \(memberRule); \(removal(of: member))", at: member)
    }
  }

  private func description(of member: DeclSyntax) -> String {
    if member.is(IfConfigDeclSyntax.self) {
      "members under #if"
    } else if let function = member.as(FunctionDeclSyntax.self) {
      "the function \(function.name.text)"
    } else if member.is(EnumCaseDeclSyntax.self) {
      "a case"
    } else if member.is(InitializerDeclSyntax.self) {
      "an init"
    } else {
      "the member \(quoted(member))"
    }
  }

  private func removal(of member: DeclSyntax) -> String {
    member.is(IfConfigDeclSyntax.self) ? "write what it holds with no #if" : "take it out"
  }

  private let memberRule =
    "a schema struct holds fields (var name: Type) and a CodingKeys enum, nothing else"

  private mutating func read(_ variable: VariableDeclSyntax, into declared: inout StructDeclaration)
  {
    let attributes = variable.attributes.map(\.trimmedDescription)
    let modifiers = variable.modifiers.map(\.trimmedDescription)
    for binding in variable.bindings {
      let line = line(of: binding)
      let written = binding.pattern.trimmedDescription
      let name = written.filter { $0 != "`" }
      let field = "\(declared.name).\(name)"
      if modifiers.contains("static") {
        fault(
          "\(declared.name) has the static property \(name); \(memberRule); take it out", line: line
        )
        continue
      }
      if let accessors = binding.accessorBlock?.accessors {
        guard isObservers(accessors) else {
          fault(
            "\(declared.name) has the computed property \(name); \(memberRule); take it out",
            line: line)
          continue
        }
        fault(
          "\(field) has an observer, which the generated type would not have; write var \(name): Type alone",
          line: line)
      } else if let modifier = modifiers.first {
        fault(
          "\(field) is written with \(modifier); a field is written var \(name): Type, and the generated type makes it public",
          line: line)
      } else if variable.bindingSpecifier.tokenKind != .keyword(.var) {
        fault(
          "\(field) is written with \(variable.bindingSpecifier.text); a field is written var \(name): Type",
          line: line)
      } else if binding.initializer != nil {
        fault(
          "\(field) has an initial value; take it out: a missing key reads as the type's zero value",
          line: line)
      }
      let type = binding.typeAnnotation?.type
      declared.properties.append(
        Property(
          name: name, line: line, isEscaped: written.hasPrefix("`"),
          type: type.map(WrittenType.init),
          typeText: type?.trimmedDescription ?? "", attributes: attributes))
    }
  }

  private func isObservers(_ accessors: AccessorBlockSyntax.Accessors) -> Bool {
    switch accessors {
    case .getter: false
    case .accessors(let accessors):
      accessors.allSatisfy {
        $0.accessorSpecifier.tokenKind == .keyword(.willSet)
          || $0.accessorSpecifier.tokenKind == .keyword(.didSet)
      }
    }
  }

  private mutating func cases(of keys: EnumDeclSyntax, in owner: String) -> [KeyCase] {
    let enumName = "\(owner)'s CodingKeys"
    var cases: [KeyCase] = []
    for member in keys.memberBlock.members {
      guard let declaration = member.decl.as(EnumCaseDeclSyntax.self) else {
        fault("\(enumName) has \(description(of: member.decl)); \(keysRule)", at: member)
        continue
      }
      for element in declaration.elements {
        let name = element.name.text.filter { $0 != "`" }
        let line = line(of: element)
        if element.parameterClause != nil {
          fault(
            "\(enumName) has the case \(name) with an associated value; \(keysRule)", line: line)
        }
        if let first = cases.first(where: { $0.name == name }) {
          fault(
            "\(enumName) declares case \(name) here and at \(file):\(line); take one out",
            line: first.line)
        } else if let raw = element.rawValue?.value {
          cases.append(
            KeyCase(
              name: name, jsonName: plainString(raw), rawText: raw.trimmedDescription, line: line))
        } else {
          cases.append(KeyCase(name: name, jsonName: name, rawText: "", line: line))
        }
      }
    }
    return cases
  }

  private let keysRule =
    "a CodingKeys enum holds cases alone, each written case name or case name = \"json_name\""

  private func plainString(_ expression: ExprSyntax) -> String? {
    guard let literal = expression.as(StringLiteralExprSyntax.self), literal.segments.count == 1,
      let segment = literal.segments.first?.as(StringSegmentSyntax.self),
      !segment.content.text.contains("\\")
    else { return nil }
    return segment.content.text
  }
}
