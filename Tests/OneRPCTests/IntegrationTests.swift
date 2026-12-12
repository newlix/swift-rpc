import Foundation
import Testing

@testable import OneRPC

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent()
  .deletingLastPathComponent()

private let schemaFolder = "Tests/OneRPCTests/Fixtures/"
private let kotlinPackage = "app.api"
let integrationAPIFile = "integration/swift/Sources/App/API.generated.swift"
let integrationKotlinFile = "integration/kotlin/src/main/kotlin/app/api/Api.generated.kt"
private let serverFile = "integration/swift/Sources/Server/API.server.generated.swift"

func integration() -> Config {
  Config(
    pathPrefix: "v1/", schemaFolder: schemaFolder,
    swiftFolder: "integration/swift/Sources/App/",
    kotlin: Kotlin(sourceRoot: "integration/kotlin/src/main/kotlin/", package: kotlinPackage),
    server: Server(folder: "integration/swift/Sources/Server/", apiModule: "App"))
}

/// The APIs whose server file has another shape than the integration schema's, which has a method of each kind:
/// the handler protocols it declares and the parameters of apiAnswer follow the kinds of method the API has.
/// integration/reduced builds each one's files with a handler conformance and a call written by hand.
let reducedAPIs = [
  "GetsAlone", "SignedInAlone", "SignedOutAlone", "GetAndSignedIn", "SignedOutAndSignedIn",
]

func reduced(_ name: String) -> Config {
  Config(
    pathPrefix: "", schemaFolder: "Tests/OneRPCTests/ReducedFixtures/\(name)/",
    swiftFolder: "integration/reduced/Sources/\(name)API/", kotlin: nil,
    server: Server(folder: "integration/reduced/Sources/\(name)Server/", apiModule: name + "API"))
}

func integrationSources() throws -> [(file: String, text: String)] {
  let file = schemaFolder + "Wire.swift"
  return [(file, try String(contentsOf: root.appending(path: file), encoding: .utf8))]
}

func integrationSchema() throws -> Schema {
  try schema(sources: try integrationSources(), notUTF8: [], schemaFolder: schemaFolder)
}

/// The first field of struct Probe, declared by probe beside the integration schema and held by a method.
private func probedField(_ probe: String) throws -> Field? {
  let method = "\nenum ProbeIt: SignedOut { struct Input { var probe: Probe }; struct Output {} }"
  let found = try schema(
    sources: try integrationSources() + [(schemaFolder + "Probe.swift", probe + method)],
    notUTF8: [], schemaFolder: schemaFolder)
  return found.structures.first { $0.name == "Probe" }?.fields.first
}

private func fixture() throws -> WireFixture {
  WireFixture(structures: try integrationSchema().structures)
}

private func faults(of value: JSON, path: String, seen: inout [String: String]) -> [String] {
  switch value {
  case .bool: return []
  case .string, .integer, .double:
    defer { seen[value.compact] = path }
    return seen[value.compact].map { ["\(path) has the value of \($0), \(value.compact)"] } ?? []
  case .list(let items):
    var found = items.isEmpty ? ["\(path) is an empty list"] : []
    for (index, item) in items.enumerated() {
      found += faults(of: item, path: "\(path)[\(index)]", seen: &seen)
    }
    return found
  case .object(let fields):
    var found: [String] = []
    for (key, item) in fields.sorted(by: { $0.key < $1.key }) {
      found += faults(of: item, path: "\(path).\(key)", seen: &seen)
    }
    return found
  }
}

private func shape(of type: FieldType, emptyStructures: Set<String>) throws -> String {
  var wrappers: [String] = []
  var leaf: Wire
  switch type {
  case .time: return "time"
  case .value(let value): leaf = value
  }
  while true {
    if case .optional(let inner) = leaf {
      wrappers.append("?")
      leaf = inner
    } else if case .list(let inner) = leaf {
      wrappers.append("[]")
      leaf = inner
    } else {
      break
    }
  }
  let outside = wrappers.joined()
  if wrappers.count > 1 {
    return outside + " of any type"
  }
  let leafShape: String? =
    switch leaf {
    case .string: "string"
    case .bool: "bool"
    case .int: "int"
    case .int64: "int64"
    case .double: "double"
    case .structure(let name): emptyStructures.contains(name) ? "empty struct" : "struct"
    case .list, .optional: nil
    }
  return outside + (try #require(leafShape, "a wrapper is no leaf"))
}

struct IntegrationTests {
  @Test func theIntegrationProjectsHoldWhatTheModuleWritesNow() throws {
    let config = integration()
    let written = try generate(config, root: root)
    let wire = try fixture()
    var files = [
      integrationAPIFile: try #require(written[integrationAPIFile]),
      serverFile: try #require(written[serverFile]),
      integrationKotlinFile: try #require(written[integrationKotlinFile]),
      WireFixture.fixtureFile: try wire.fixture,
      WireFixture.swiftTestFile: try wire.swiftTest(),
      WireFixture.kotlinTestFile: try wire.kotlinTest(package: kotlinPackage),
    ]
    for name in reducedAPIs {
      let written = try generate(reduced(name), root: root)
      #expect(written.count == 2, "\(name) has not an API file and a server file")
      files.merge(written) { _, new in new }
    }
    for (path, content) in files.sorted(by: { $0.key < $1.key }) {
      let file = root.appending(path: path)
      if ProcessInfo.processInfo.environment["ONERPC_UPDATE"] == "1" {
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
      }
      let isHeld = (try? String(contentsOf: file, encoding: .utf8)) == content
      #expect(isHeld, "\(path) is stale: ONERPC_UPDATE=1 swift test rewrites it")
    }
  }

  @Test func integrationReducedBuildsEachReducedAPIWithHandlersWrittenByHand() throws {
    let folder = root.appending(path: "integration/reduced/")
    let package = try String(contentsOf: folder.appending(path: "Package.swift"), encoding: .utf8)
    let list = package.components(separatedBy: "\nlet apis = [").dropFirst().first?
      .components(separatedBy: "]").first
    let apis = (list ?? "").split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).replacing("\"", with: "")
    }.filter { !$0.isEmpty }
    #expect(
      apis == reducedAPIs,
      "integration/reduced/Package.swift's apis is not reducedAPIs, each name between quotes: \(reducedAPIs)"
    )
    for name in reducedAPIs {
      let handlers = "Sources/\(name)Server/Handlers.swift"
      #expect(
        FileManager.default.fileExists(atPath: folder.appending(path: handlers).path),
        "integration/reduced has no \(handlers), the handlers and the call of apiAnswer that build with \(name)'s files"
      )
    }
  }

  @Test func everyTypesSampleSetsEachFieldToAValueOfItsOwn() throws {
    let wire = try fixture()
    #expect(wire.structures.count == 12)
    for structure in wire.structures {
      let sample = try wire.sample(of: structure)
      guard case .object(let fields) = sample else {
        Issue.record("\(structure.name)'s sample is \(sample.compact), and a struct's is an object")
        continue
      }
      #expect(
        fields.keys.sorted() == structure.fields.map(\.jsonName).sorted(), "\(structure.name)")
      var seen: [String: String] = [:]
      #expect(faults(of: sample, path: structure.name, seen: &seen) == [])
    }
  }

  @Test func aSharedValueAndAnEmptyListAreFaults() {
    var seen: [String: String] = [:]
    let sample = JSON.object([
      "a": .integer(9_007_199_254_740_995), "b": .integer(9_007_199_254_740_995), "c": .list([]),
    ])
    #expect(
      faults(of: sample, path: "T", seen: &seen) == [
        "T.b has the value of T.a, 9007199254740995", "T.c is an empty list",
      ])
  }

  @Test func aNumbersSampleIsOneALossyReaderWouldChange() throws {
    let wire = WireFixture(structures: [])
    for after in 0..<50 {
      var count = after
      let int64 = try wire.sample(.value(.int64), path: "x", count: &count)
      guard case .integer(let whole) = int64 else {
        Issue.record("an Int64's sample after \(after) is \(int64.compact), and it is an integer")
        return
      }
      #expect(Int64(Double(whole)) != whole, "the Int64 sample \(whole) survives a Double")
      count = after
      let milliseconds = try wire.sample(.time, path: "x", count: &count)
      guard case .integer(let time) = milliseconds else {
        Issue.record(
          "a time's sample after \(after) is \(milliseconds.compact), and it is an integer")
        return
      }
      #expect(time % 1000 != 0, "the time sample \(time) is on a whole second")
      count = after
      let double = try wire.sample(.value(.double), path: "x", count: &count)
      guard case .double(let fraction) = double else {
        Issue.record("a Double's sample after \(after) is \(double.compact), and it is a double")
        return
      }
      #expect(
        String(Float(fraction)) != String(fraction),
        "the Double sample \(fraction) is written so by a Float too")
    }
  }

  @Test func everyShapeGenerateTakesIsHeldByAnIntegrationType() throws {
    let wire = try fixture()
    let empty = Set(wire.structures.filter(\.fields.isEmpty).map(\.name))
    let held = Set(
      try wire.structures.flatMap(\.fields).map { try shape(of: $0.type, emptyStructures: empty) })
    let leaves = [
      "String", "Bool", "Int", "Int64", "Double", "Date", "Note", "Extra", "Int8", "Int16", "Int32",
      "UInt", "UInt64",
      "Float", "Any", "[String: String]", "(Int, Int)", "Data", "URL", "Character", "Substring",
      "Decimal",
    ]
    var taken: [String] = []
    for leaf in leaves {
      for type in [
        leaf, leaf + "?", "[\(leaf)]", leaf + "??", "[\(leaf)]?", "[\(leaf)?]", "[[\(leaf)]]",
        "[\(leaf)?]?",
      ] {
        let probe = "import Foundation\nstruct Probe { var x: \(type) }"
        guard let probed = try? probedField(probe) else {
          continue
        }
        taken.append(type)
        let wanted = try shape(of: probed.type, emptyStructures: empty)
        #expect(
          held.contains(wanted),
          "generate takes a field of type \(type), and no integration type holds a \(wanted)")
      }
    }
    #expect(
      taken == [
        "String", "String?", "[String]", "[String]?", "[String?]", "[[String]]", "[String?]?",
        "Bool", "Bool?", "[Bool]", "[Bool]?", "[Bool?]", "[[Bool]]", "[Bool?]?",
        "Int", "Int?", "[Int]", "[Int]?", "[Int?]", "[[Int]]", "[Int?]?",
        "Int64", "Int64?", "[Int64]", "[Int64]?", "[Int64?]", "[[Int64]]", "[Int64?]?",
        "Double", "Double?", "[Double]", "[Double]?", "[Double?]", "[[Double]]", "[Double?]?",
        "Date?",
        "Note", "Note?", "[Note]", "[Note]?", "[Note?]", "[[Note]]", "[Note?]?",
        "Extra", "Extra?", "[Extra]", "[Extra]?", "[Extra?]", "[[Extra]]", "[Extra?]?",
      ])
    let isNestedTwoDeep = try wire.structures.contains { outer in
      try outer.fields.contains { field in
        try field.type.structure.map {
          try wire.structure(named: $0).fields.contains { $0.type.structure != nil }
        } ?? false
      }
    }
    #expect(!empty.isEmpty, "no integration type is an empty struct")
    #expect(isNestedTwoDeep, "no integration type holds a struct that holds a struct")
    #expect(
      wire.structures.flatMap(\.fields).contains { $0.jsonName != $0.name },
      "no integration type gives a field another JSON name")
    let methods = try integrationSchema().methods
    let hasGet = methods.contains { if case .get = $0.call { true } else { false } }
    let hasSignedOut = methods.contains {
      if case .post(_, .signedOut) = $0.call { true } else { false }
    }
    let hasSignedIn = methods.contains {
      if case .post(_, .signedIn) = $0.call { true } else { false }
    }
    let shapes = Set(
      methods.compactMap { method in
        if case .post(let input, _) = method.call {
          "\(input == nil ? "no " : "")input, \(method.output == nil ? "no " : "")output"
        } else {
          nil
        }
      })
    let takesWhoCallsAlone = methods.contains {
      if case .post(nil, .signedIn) = $0.call { true } else { false }
    }
    #expect(hasGet, "no integration method is a get")
    #expect(hasSignedOut, "no integration method is a signed-out post")
    #expect(hasSignedIn, "no integration method is a signed-in post")
    #expect(
      shapes == ["input, output", "input, no output", "no input, output", "no input, no output"],
      "the integration posts do not hold each of the four shapes of a method")
    #expect(takesWhoCallsAlone, "no signed-in integration method takes an Input with no fields")
    #expect(
      try integrationSchema().errorBody == "ErrorBody",
      "the integration schema's error body is not the struct named ErrorBody")
  }

  @Test func theAppsTestsHoldTheirJudgments() throws {
    let wire = try fixture()
    let (swift, kotlin) = (try wire.swiftTest(), try wire.kotlinTest(package: kotlinPackage))
    for structure in wire.structures {
      let name = structure.name
      let text = WireFixture.swiftRawString(try wire.sample(of: structure).compact)
      #expect(
        swift.contains(
          "try #expect(roundTripped(API.\(name).self, \(text)) == \(text), \"\(name)\")\n"))
      #expect(
        swift.contains(
          "try #expect(Set([decoded(API.\(name).self, json)]) == [\(try wire.swiftBuilt(structure))], \"\(name) from \\(json)\")\n"
        ))
      #expect(
        kotlin.contains(
          "assertEquals(\"\(name)\", sample(\"\(name)\"), roundTripped(\(name).serializer(), sample(\"\(name)\")))\n"
        ))
      #expect(kotlin.contains("decoded(\(name).serializer(), json))\n"))
    }
    let note =
      #"API.Note(id: "", body: "", pinned: false, tags: [], length: 0, revision: 0, edits: [], flags: [], words: 0, marks: [])"#
    let one = note.replacing("words: 0", with: "words: 1")
    let kotlinNote =
      #"Note(id = "", body = "", pinned = false, tags = emptyList(), length = 0L, revision = 0L, limit = null, edits = emptyList(), title = null, locked = null, flags = emptyList(), words = 0L, views = null, marks = emptyList(), due = null)"#
    let due = { (seconds: String) in
      note.replacing(")", with: ", due: Date(timeIntervalSince1970: \(seconds)))")
    }
    for line in [
      "try #expect(samples().count == 12)",
      #"== [API.PutNote.Input(note: \#(note), shelf: "")], "PutNote.Input from \(json)")"#,
      #"== [API.Extra()], "Extra from \(json)")"#,
      "#expect(\(note).due == nil)",
      "        let url = URL(fileURLWithPath: #filePath)\n            "
        + String(repeating: ".deletingLastPathComponent()", count: 5) + "\n",
      "\nimport App\n",
      ##"#"{"code":null,"message":null,"retryAfter":null}"#"##,
      #"let keys = [\#(note): "none", \#(one): "one"]"#,
      "let made = \(due("1796976000.1234"))",
      ##"#expect(String(decoding: written, as: UTF8.self).contains(#""due":1796976000123"#))"##,
      "#expect(try decoder.decode(API.Note.self, from: written).due == Date(timeIntervalSince1970: 1796976000.123))",
      ##"#expect(try roundTripped(API.Note.self, #"{"due":71269749820}"#).contains(#""due":71269749820"#))"##,
      "decoder.dateDecodingStrategy = .iso8601",
      "encoder.dateEncodingStrategy = .iso8601",
      ##"#expect(try !String(decoding: encoder.encode(\##(note)), as: UTF8.self).contains(#""due""#))"##,
      "#expect(throws: EncodingError.self) { try encoder.encode(\(due(".infinity"))) }",
      ##"for text in [#""tomorrow""#, #""1796976000123""#] {"##,
    ] {
      #expect(swift.contains(line), "APIWireTests.swift has no \(line)")
    }
    #expect(!swift.contains("@testable"))
    for line in [
      "assertEquals(12, samples.size)",
      #"File("../../integration/wire.json")"#,
      #"assertEquals("Extra from $json", Extra, decoded(Extra.serializer(), json))"#,
      #"assertEquals("ErrorBody from $json", ErrorBody(code = "", message = "", retryAfter = 0.0), decoded(ErrorBody.serializer(), json))"#,
      #"assertEquals("PutDraft.Input from $json", PutDraft.Input(note = \#(kotlinNote), weight = 0.0), decoded(PutDraft.Input.serializer(), json))"#,
      "val written = ApiJson.encodeToJsonElement(Note.serializer(), \(kotlinNote)).jsonObject",
      #"assertEquals(JsonNull, written["due"])"#,
      #"val keys = mapOf(Note() to "none", Note(words = 1L) to "one")"#,
      "val made = Note(due = Instant.fromEpochSeconds(1796976000L, 123_400_000))",
      #"assertEquals(JsonPrimitive(1796976000123L), written["due"])"#,
      "assertEquals(Instant.fromEpochMilliseconds(1796976000123L), ApiJson.decodeFromJsonElement(Note.serializer(), written).due)",
      #"for (text in listOf("\"tomorrow\"", "\"1796976000123\"", "1796976000123.5")) {"#,
    ] {
      #expect(kotlin.contains(line), "ApiWireTest.kt has no \(line)")
    }
    for text in [swift, kotlin] {
      let helpers = text.components(separatedBy: "@Test")[0]
      #expect(!helpers.contains("#expect("), "a helper above the first @Test judges with #expect")
      #expect(
        !helpers.contains("assertEquals("),
        "a helper above the first @Test judges with assertEquals")
    }
  }

  /// With ONERPC_UPDATE exported, a gate run would rewrite a stale integration/ and pass.
  @Test(arguments: ["scripts/gate.sh", "integration.sh"])
  func theGatesScriptsRunSwiftTestWithTheUpdateVariableUnset(path: String) throws {
    let script = try String(contentsOf: root.appending(path: path), encoding: .utf8)
    let runs = script.components(separatedBy: "swift test").dropLast().filter {
      !($0.split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
        .trimmingCharacters(in: .whitespaces).hasPrefix("#")
    }
    #expect(!runs.isEmpty)
    for run in runs {
      #expect(
        run.hasSuffix("env -u ONERPC_UPDATE "),
        "\(path) runs swift test after \"…\(run.suffix(40))\": write env -u ONERPC_UPDATE before it"
      )
    }
  }

  @Test func theGateShowsOfAFailingTestRunWhatIntegrationShShows() throws {
    let lines = "'✘|↳|error:|Test run with'"
    for path in ["scripts/gate.sh", "integration.sh"] {
      let script = try String(contentsOf: root.appending(path: path), encoding: .utf8)
      #expect(
        script.contains(lines),
        "\(path) picks a failing run's lines by another pattern than \(lines)")
    }
  }

  /// A Mac that is off fails the gate in seconds, and not after the steps before apps.
  @Test func theGateChecksTheMacBeforeItsFirstStep() throws {
    let script = try String(contentsOf: root.appending(path: "scripts/gate.sh"), encoding: .utf8)
    let steps = script.components(separatedBy: "\n").filter {
      $0 == "reached" || $0.hasPrefix("run ")
    }
    #expect(steps.first == "reached", "scripts/gate.sh runs \(steps.first ?? "nothing") first")
  }

  @Test func theReadmeNamesEachStepIntegrationShPrints() throws {
    let script = try String(contentsOf: root.appending(path: "integration.sh"), encoding: .utf8)
    let readme = try String(contentsOf: root.appending(path: "README.md"), encoding: .utf8)
    let steps = Set(
      script.components(separatedBy: "\n").compactMap { line -> String? in
        let words = line.trimmingCharacters(in: .whitespaces)
        for call in ["result ", "swift_result ", "reduced_result "] where words.hasPrefix(call) {
          let rest = words.dropFirst(call.count)
          return rest.hasPrefix("\"")
            ? rest.dropFirst().split(separator: "\"").first.map(String.init)
            : rest.split(separator: " ").first.map(String.init)
        }
        return nil
      }.filter { !$0.hasPrefix("$") })
    #expect(steps.count == 8, "integration.sh's steps: \(steps.sorted())")
    for step in steps {
      #expect(
        readme.contains(step),
        "README.md's Tests section does not name integration.sh's step \(step)")
    }
  }

  @Test func theAppsTestFilesHoldWhatIntegrationShLooksFor() throws {
    let wire = try fixture()
    let (swift, kotlin) = (try wire.swiftTest(), try wire.kotlinTest(package: kotlinPackage))
    let script = try String(contentsOf: root.appending(path: "integration.sh"), encoding: .utf8)
    let swiftTests = swift.components(separatedBy: "\n    @Test func ").count - 1
    let kotlinTests = kotlin.components(separatedBy: "\n  @Test\n").count - 1
    #expect(
      script.contains("\nwire_tests=\(swiftTests)\n"),
      "APIWireTests.swift has \(swiftTests) tests: integration.sh's wire_tests is that number")
    #expect(
      kotlinTests == swiftTests,
      "ApiWireTest.kt has \(kotlinTests) tests and APIWireTests.swift \(swiftTests): integration.sh has one wire_tests for both"
    )
    #expect(
      swift.components(separatedBy: "\nstruct ").count - 1 == 1,
      "APIWireTests.swift has not one suite: with APIClientTests.swift's, integration.sh looks for \"in 2 suites\""
    )
    let classes = kotlin.components(separatedBy: "\nclass ").dropFirst().map {
      String($0.prefix { $0 != " " })
    }
    #expect(classes == ["ApiWireTest"], "integration.sh reads the report of the class ApiWireTest")
    #expect(
      script.contains("\nkotlin_reports=TEST-\(kotlinPackage)\n"),
      "Gradle names a Kotlin test class's report TEST-\(kotlinPackage).<class>.xml: integration.sh's kotlin_reports is what stands before the class"
    )
  }

  @Test(arguments: [
    ("client_tests", "integration/swift/Tests/AppTests/APIClientTests.swift", "\n  @Test"),
    ("server_tests", "integration/swift/Tests/ServerTests/APIServerTests.swift", "\n  @Test"),
    (
      "kotlin_client_tests", "integration/kotlin/src/test/kotlin/app/api/ApiClientTest.kt",
      "\n    @Test\n"
    ),
  ])
  func integrationShCountsTheTestsOfEachFileWrittenByHand(
    variable: String, path: String, mark: String
  ) throws {
    let script = try String(contentsOf: root.appending(path: "integration.sh"), encoding: .utf8)
    let file = try String(contentsOf: root.appending(path: path), encoding: .utf8)
    let tests = file.components(separatedBy: mark).count - 1
    #expect(
      script.contains("\n\(variable)=\(tests)\n"),
      "\(path) has \(tests) tests: integration.sh's \(variable) is that number")
  }

  @Test func theFixtureIsWrittenOneValueALineWithItsKeysSorted() {
    let value = JSON.object([
      "b": .list([.integer(9_007_199_254_740_995), .double(1.0 / 3)]),
      "a": .object(["x": .string("q\"\\"), "e": .object([:])]),
      "c": .list([]), "d": .bool(true),
    ])
    let want = """
      {
        "a": {
          "e": {},
          "x": "q\\"\\\\"
        },
        "b": [
          9007199254740995,
          0.3333333333333333
        ],
        "c": [],
        "d": true
      }
      """
    #expect(value.indented() == want)
    #expect(
      value.compact
        == #"{"a":{"e":{},"x":"q\"\\"},"b":[9007199254740995,0.3333333333333333],"c":[],"d":true}"#)
  }

  @Test func aSwiftRawStringOutlastsEveryQuoteAndHashInIt() {
    #expect(WireFixture.swiftRawString("plain") == ##"#"plain"#"##)
    #expect(WireFixture.swiftRawString(##"a"#b"##) == ###"##"a"#b"##"###)
    #expect(WireFixture.swiftRawString(###"a"##b"#c"###) == ####"###"a"##b"#c"###"####)
  }
}
