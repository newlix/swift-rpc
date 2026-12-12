import Testing

@testable import OneRPC

private let topRule =
  "the schema's top level holds import lines, schema structs, struct Name { var field: Type }, and methods, enum Name: SignedIn (or : SignedOut, or : Get)"

struct DeclarationsTests {
  @Test func aStructDeclaredInsideAStructIsRefusedAndAFieldMayNameIt() {
    let source = "struct Outer {\n  var inner: Inner\n  struct Inner { var count: Int }\n}"
    let found = declarations(in: source, file: "A.swift")
    #expect(found.structs.map(\.name) == ["Outer"])
    #expect(found.refusedNames == ["Inner"])
    #expect(
      found.faults == [
        Fault(
          "Inner is declared inside Outer; declare it at the top level", file: "A.swift", line: 3)
      ])
  }

  @Test func anExtensionIsRefusedByTheTypeItExtendsAsItIsWritten() {
    let found = declarations(in: "\nextension Scope.Note {}", file: "A.swift")
    #expect(
      found.faults == [
        Fault(
          "the extension of Scope.Note is at the schema's top level, where nothing reads it; \(topRule); take it out, and declare a CodingKeys enum inside its struct",
          file: "A.swift", line: 2)
      ])
  }

  @Test func aStructDeclaredInsideAnExtensionIsNotRead() {
    let found = declarations(in: "extension Scope { struct Note {} }", file: "A.swift")
    #expect(found.structs.map(\.name) == [])
    #expect(found.faults.count == 1)
  }

  @Test func aFileThatDoesNotParseIsRefusedByItsFirstDiagnosticAndMayHoldAnything() {
    let found = declarations(
      in: "struct A { var a: [String: Int }\nstruct B { var b: [Int }", file: "A.swift")
    #expect(
      found.faults == [
        Fault("expected ']' to end dictionary type", file: "A.swift", line: 1, column: 31)
      ])
    #expect(
      found.hidden.mayBeMethod && found.hidden.mayBeErrorBody && found.hidden.mayBeHolder
        && found.hidden.mayBeAnyName)
  }

  @Test func aPropertyWithAGetterIsComputedWhateverObserverStandsBesideIt() {
    let source = "struct A { var a: Int { get { 1 } didSet {} } }"
    #expect(
      declarations(in: source, file: "A.swift").faults == [
        Fault(
          "A has the computed property a; a schema struct holds fields (var name: Type) and a CodingKeys enum, nothing else; take it out",
          file: "A.swift", line: 1)
      ])
  }

  @Test func aCodingKeysCaseBetweenBackticksIsNamedWithoutThem() throws {
    let source =
      "struct A {\n  var `default`: String\n  enum CodingKeys: String, CodingKey { case `default` = \"d\" }\n}"
    let declared = try #require(declarations(in: source, file: "A.swift").structs.first)
    #expect(declared.properties.map(\.name) == ["default"])
    #expect(declared.codingKeys?.map(\.name) == ["default"])
    #expect(declared.codingKeys?.map(\.jsonName) == ["d"])
  }
}
