# OneRPC

Agents write this project entirely, and it is fully optimized for agent vibe coding, debugging, and RSI.

Writes both sides' code of an API from one schema: the Swift file a Swift server and its Swift apps compile, and, when
asked, the Kotlin file of an Android app and the Swift file of the server's handlers. The first two hold the API's types
with their JSON names and one client function per method; the server's holds one function per method for the server to
write, so a method the server does not handle does not compile. A missing or null key reads as the field's zero value,
so a server can drop a field without breaking an app already installed. The Swift types are public, `Codable`,
`Hashable` and `Sendable`, with a public memberwise init that takes each field, an optional one (`T?`, `Date?`)
defaulting to nil: a field added to the schema is an argument every place that builds the type gives.

The schema is plain Swift in a folder no target compiles, which `OneRPC` reads as syntax. A method is an enum that
says who calls it and holds what it takes and what it answers; a struct two methods share is declared beside them.
Each struct's `var` properties are its fields, and a field's JSON name is its property's own name (or its raw value
in a `CodingKeys` enum the struct declares).

```swift
// Schema/Notes.swift
import Foundation

struct Note {
  var id: String
  var due: Date?
}

enum PutNote: SignedIn {
  struct Input {
    var note: Note
  }

  struct Output {
    var note: Note
  }
}

enum ListNotes: Get {
  struct Output {
    var notes: [Note]
  }
}

struct ErrorBody: Error {
  var code: String
  var message: String
}
```

- `enum Name: SignedIn` is a method of a signed-in caller, `enum Name: SignedOut` one called before sign-in; each
  holds `struct Input` and `struct Output`, with no fields when it takes or answers nothing. Its path is the path
  prefix and `Name`, sent as a POST of its input's JSON.
- `enum Name: Get` holds `struct Output` alone: it is sent as a GET with no body and called signed out, as a cache in
  front of the server can answer it.
- A schema struct outside the methods is one their fields hold, or the one written `: Error`, the schema's error body:
  every schema has exactly one, the body of each response of another status than 200, which a client function throws and
  a server's failure gives. It has at least one field. One no method reaches or that inherits more is refused.
- A file's top level holds `import` lines, schema structs and methods, nothing else: a struct inside another
  declaration is refused, and so is an enum with no marker (a field holds no enum: write it as `String`).
- A method's name begins with a capital letter and is ASCII letters, digits and `_`, as its path is; it is no
  struct's name and no name the generated files use. Its `Input` and `Output` are its own: no field holds them.

## Fields

A field is written `var name: Type`, where the name begins with a small letter and is not `self` or `hashValue` (a
JSON name of another spelling is a case's raw value in `CodingKeys`), and the type is `String`, `Bool`, `Int`, `Int64`
(Kotlin `Long` for both; 64 bits on every server and phone these run on), `Double`, `Date?`, `T?` (never `T??`), `[T]`
or a schema struct, found by its own name, which begins with a capital letter. A schema struct holds fields and a
`CodingKeys` enum, nothing else, and its `CodingKeys` holds cases alone, one for each field. A field named by a word
Swift reserves is written between backticks in the schema; one named by a word Kotlin reserves is written plain, and
the generated Kotlin file puts it between backticks.

## Refusals

What `generate`, `write` and `staleFiles` cannot write they refuse by throwing one `Refusal`, every fault on a line
of its own (a file that cannot be read or written throws Foundation's own error): the `Config`'s by its values'
order, and with one the schema is not read; else the schema's by file path then line, each with the way to write it:

```
OneRPC: Schema/Notes.swift:5: Note.due has type Date; a time is a field of type Date?, nil for no time
OneRPC: Schema/Notes.swift:11: Body is declared inside PutNote.Input; declare it at the top level
```

## Generate

```swift
// swift-tools-version: 6.2
// Package.swift: only the generate executable depends on OneRPC, which brings swift-syntax; the test target
// depends on generate, and no target the server or an app links depends on either
import PackageDescription

let package = Package(
  name: "server",
  platforms: [.macOS(.v13)],
  dependencies: [.package(url: "https://github.com/newlix/OneRPC.git", branch: "main")],
  targets: [
    .target(name: "API"),
    .executableTarget(name: "generate", dependencies: [.product(name: "OneRPC", package: "OneRPC")]),
    .testTarget(name: "GenerateTests", dependencies: ["generate"]),
  ]
)
```

```swift
// Sources/generate/main.swift
import Foundation
import OneRPC

func config() -> Config {
  Config(
    pathPrefix: "v1/", schemaFolder: "Schema/", swiftFolder: "Sources/API/",
    kotlin: Kotlin(sourceRoot: "android/app/src/main/java/", package: "app.api"), server: nil)
}

/// The package's folder. A function: a global of main.swift is not initialized when the test imports it.
func root() -> URL {
  URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

do {
  try write(config(), root: root())
} catch {
  print(error)
  exit(1)
}
```

```sh
# once, before the first run: SwiftPM refuses a target whose folder is missing
mkdir -p Sources/API
swift run generate
swift test
```

`swift run generate` writes the files and makes the folders they are in. A test of the repository reads the
same `config()` and `root()` and fails while a generated file differs from what the schema generates. It binds the
paths first, so its failure prints them:

```swift
// Tests/GenerateTests/GenerateTests.swift
import Foundation
import OneRPC
import Testing

@testable import generate

@Test func theGeneratedFilesAreWhatTheSchemaGenerates() throws {
  let stale = try staleFiles(config(), root: root())
  #expect(stale == [], "not what Schema/ generates: swift run generate, and commit the result")
}
```

## Config

- `pathPrefix`: what every method's path starts with, relative to the server's base URL: `""` or folders each ending
  in a slash, `"v1/"`. The Swift file holds it as `API.pathPrefix`.
- `schemaFolder`: the schema's folder, ending in `/`, read with its subfolders.
- `swiftFolder`: the folder `API.generated.swift` is written to, a target the server and the apps compile.
- `kotlin`: `Kotlin(sourceRoot:package:)`, the Kotlin source root folder and the package the file declares
  (`app.api`); the file is `Api.generated.kt` under the package's folders,
  `android/app/src/main/java/app/api/Api.generated.kt`. `kotlin: nil` writes no Kotlin file.
- `server`: `Server(folder:apiModule:)`, the folder `API.server.generated.swift`, the server's handlers, is written
  to, and the module that compiles `API.generated.swift`, which it imports. The folder is outside `swiftFolder`, and
  `swiftFolder` outside it: a target the apps do not compile, and a target compiles its subfolders.
  `server: nil` writes no server file.
- Each folder is relative to the root given and ends in `/`; it may leave root (`../android/`). `swiftFolder` and
  `server.folder` are outside `schemaFolder`. The files' names are fixed, so tools and agents can tell a generated
  file by its name, and generating overwrites no other file.

## Client

Each method is a function on `APITransport` (in Kotlin, `ApiTransport`), which the app implements with `send` alone:
it sends the request's verb, path and body and returns the status and body the server answered, whatever the status.
The function writes its input and reads its output itself, so the wire format is no coder of the app's. Who needs a
token is `send`'s business. A method whose `Input` has no field has a function that takes no input, `ping()`, and
posts `{}`; one whose `Output` has no field has a function that returns nothing, and reads any JSON as its answer (in
Kotlin, any JSON object). No type is generated for either.

```swift
struct HTTP: APITransport {
  let server: URL

  func send(_ request: APIRequest) async throws -> APIResponse {
    var sent = URLRequest(url: server.appending(path: request.path))
    sent.httpMethod = request.verb.rawValue
    sent.httpBody = request.body
    let (body, answer) = try await URLSession.shared.data(for: sent)
    guard let answer = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return APIResponse(status: answer.statusCode, body: body)
  }
}

let output = try await HTTP(server: server).putNote(API.PutNote.Input(note: note))
```

`send` reads the request's `verb`, `path` and `body`; its cases, `.get(name:)` and `.post(name:body:)`, are what a
server gives `apiAnswer`. A function throws `APICallError<Failure>`, `Failure` being what `send` throws, each case
with the method's name: `.sendFailed` with what `send` threw, a timeout after the request reached the server too, so
the server may have run the method; `.refused` for an answer of another status than 200, with the status and the
schema's error body read from it; `.unreadableAnswer` for a body that is not JSON of what its status says it holds;
and `.unwritableInput` for an input JSON cannot hold, before anything is sent. In Kotlin a function throws
`ApiRefused`, `ApiUnreadableAnswer` or `ApiUnwritableInput`, each an `ApiCallException`, and what `send` threw as it
is.

```swift
do {
  try await http.putNote(input)
} catch .refused(_, 409, let error) {
  show(error.message)
}
```

Any JSON object another machine answered with (a proxy's 502) is `.refused` too, its error body with no field set,
told apart by its status.

## Server

The server's file holds `apiAnswer`, `APIAnswer`, `APIFailure`, `APIUnanswered` and the handler protocols, two, each
with one function per method: `APISignedOutHandler`, and `APISignedInHandler`, whose functions also take who calls, a
type the server chooses as `Identity`. A function throws `Failure`, the one error type the server chooses for both
protocols and for `identity`. It is an `APIFailure`: it gives the `status` and the `body`, the schema's error body, of
the response it is answered as, and the body of a request `apiAnswer` answers itself. A method whose `Input` has no
field has a function that takes no input (a signed-in one, who calls alone: `func signOut(as identity: Identity)`),
and one whose `Output` has no field has a function that returns nothing. An API with no method of one kind has no
protocol of that kind. The file imports Foundation and `apiModule` alone.

```swift
enum Refused: APIFailure {
  case notSignedIn
  case noSuchNote(id: String)

  var status: Int {
    switch self {
    case .notSignedIn: 401
    case .noSuchNote: 404
    }
  }

  var body: API.ErrorBody { … }

  static func body(of unanswered: APIUnanswered) -> API.ErrorBody {
    switch unanswered {
    case .noSuchMethod: API.ErrorBody(code: "noSuchMethod", message: "")
    case .wrongVerb: API.ErrorBody(code: "wrongVerb", message: "")
    case .unreadableInput: API.ErrorBody(code: "unreadableInput", message: "")
    case .unwritableOutput: API.ErrorBody(code: "serverFault", message: "")
    }
  }
}
```

```swift
struct SignedIn: APISignedInHandler {
  func putNote(_ input: API.PutNote.Input, as identity: UserID) async throws(Refused) -> API.PutNote.Output {
    …
  }
}
```

The server turns each HTTP request into an `APIRequest`: a GET into `.get(name:)` and a POST into
`.post(name:body:)`, the name being the path after `API.pathPrefix` and the body the bytes the server read and
bounded.

```swift
/// path is the request's path below the server's base URL, with no slash before it: "v1/PutNote".
func apiRequest(verb: String, path: String, body: Data) -> APIRequest? {
  guard path.hasPrefix(API.pathPrefix) else { return nil }
  let name = String(path.dropFirst(API.pathPrefix.count))
  switch verb {
  case "GET": return .get(name: name)
  case "POST": return .post(name: name, body: body)
  default: return nil
  }
}
```

A path outside the prefix, and a verb that is neither GET nor POST, are no `APIRequest`, so `apiAnswer` never sees
them and has no `APIUnanswered` of their own for them: the server answers them itself, 404 with the JSON of
`Refused.body(of: .noSuchMethod(name: path))`, the whole path as the name.

`apiAnswer` answers one request: the server gives it the `APIRequest`, its handlers, and `identity`, which
reads who calls from the request and throws when nobody is signed in. It calls `identity` for a signed-in method
alone, before it reads the input. It starts no task of its own, and when the API has a signed-in method it runs on the
caller's actor, so `identity` may read what that actor holds.

```swift
// received: the HTTP request the server read
guard let request = apiRequest(verb: received.verb, path: received.path, body: received.body) else { … }
let answer = await apiAnswer(to: request, signedOut: SignedOut(), signedIn: SignedIn()) {
  () async throws(Refused) in try await userID(of: received)
}
```

It throws nothing: every request gets an `APIAnswer<Refused>`. The server sends its `response`, the status and body of
an `APIResponse`, as they are, and logs its `outcome`, what the response was answered from. `.output(method:)` is a
handled request: a 200 with the output as JSON, its keys sorted, the same bytes each time, `{}` for a method with no
output. `.failed(method:_:)` holds what the handler or `identity` threw, answered as its `status` with its `body` as
JSON; a 200 is an output's alone, so a failure that gives 200 is answered 500. `.unanswered` holds the `APIUnanswered`
of a request `apiAnswer` answers itself, with its own status and `Failure.body(of:)`: `.noSuchMethod`, a name that is
not a method's letter for letter (404); `.wrongVerb`, a get that was posted or a post that was got (405);
`.unreadableInput`, a body that is not the method's input, or for a method with no input no JSON at all (400);
`.unwritableOutput`, an output JSON cannot hold, a `Double` that is no number (500). An error body JSON cannot hold is
answered 500 with `{}`, under the outcome it was the body of, and `unwritableErrorBody` says why; it is nil for every
other answer. The `identity` closure says its type, `() async throws(Refused) in`, even one that throws nothing: the
compiler refuses it without.

## Time

A time is a field of type `Date?`, the one form for it: `Date`, `[Date]`, `Date??` and `Foundation.Date?` are refused.

On the wire it is the whole number of milliseconds since 1970 in UTC, `1796976000123`, which JavaScript's
`Date.getTime()` gives and `new Date(ms)` takes; no time is no key as Swift writes it and `null` as Kotlin does, and
both read either. The apps hold a Swift `Date?` and a Kotlin `kotlin.time.Instant?`, `nil` and `null` for no time or a
missing key; the generated types read and write the number themselves, so the client's and the server's coders need
no date strategy, and a coder of the app's own (a cache on disk) reads and writes the same whatever its date strategy.
A time the app made is written as the nearest millisecond by both: a Swift `Date` holds seconds as a `Double`, a hair
under some whole milliseconds, so dropping what is finer would write the millisecond before.

## Tests

The wire format (JSON names, zero values for missing keys, number precision, times) is tested on this module's own
schema, `Tests/OneRPCTests/Fixtures/Wire.swift`, whose fields hold every shape `generate` takes; a test fails when
it takes a shape no such field holds. `integration/` holds what the module writes from it: the two generated API
files and the server's, a sample of every type in `wire.json`, and each app's wire tests; the client tests and the
server tests beside them are written by hand. Each number's sample is one a narrower reader changes (an odd `Int` or
`Int64` above 2^53, a `Double` a third past an integer, a time off the whole second).

The server's file changes shape with the API: it declares a handler protocol only for a kind of method the API has,
and `apiAnswer` takes `identity` and runs on the caller's actor only when a method is signed-in. The integration
schema has every kind, so `integration/reduced` holds the files of five APIs that have fewer, each from a schema
under `Tests/OneRPCTests/ReducedFixtures/` (gets alone, signed-in posts alone, signed-out posts alone, a get with
signed-in posts, signed-out with signed-in posts), and beside each server file a `Handlers.swift` written by hand:
the handlers, a call of `apiAnswer` and a client call.

`swift test` fails while a generated file under `integration/` is stale, and `ONERPC_UPDATE=1 swift test` rewrites
them.

`./integration.sh <mac-ssh-host>`, from Linux, runs these steps and prints each as ran and passed or FAILED, with its
seconds, or as NOT RUN. Above a FAILED line it prints what the failing test wanted and got. The Mac's steps run beside
the others and are printed last, with the seconds the Mac measured:
- generated: the module's test that `integration/` holds what the module writes now;
- swift (Linux), swift (Darwin): `swift test` in `integration/swift`, on Linux and on the Mac given. The wire tests:
  every type decodes its sample and encodes it back digit for digit, reads a missing, null or unknown key as its zero
  values, is built by its memberwise init (with each argument that is not optional, the optional ones nil; in Kotlin
  with no argument) as a dictionary key apart from one of another `Int`, and writes a time the app made as the nearest
  millisecond, refuses a text where a time goes and writes no time as no key (in Kotlin, as null).
  The client tests: a function sends its verb, its path and its
  input's JSON, reads its output, takes no input and returns nothing for a method that has none, and throws each case of
  `APICallError`. The server tests: `apiAnswer` answers each kind of method from its handler, one with no input or no
  output too, writes the same bytes each time, answers each failure and each unanswered request with its status and
  error body and gives its outcome, and answers each client function given it as the transport;
- swift (missing conformance): on Linux, the tests' handlers without one method's function, and their failure
  without its body of an unanswered request, do not compile;
- swift (reduced APIs, Linux), swift (reduced APIs, Darwin): `swift build` in `integration/reduced`, every warning
  an error, on Linux and on the Mac;
- readme: on Linux, the package this README tells a consumer to write, made of its own code blocks: each block
  whose first line is `// <path>.swift`, `Package.swift` with its dependency pointed at this checkout, and the commands
  block, run as it is written. It passes when `swift run generate` wrote the files and the package's one test
  passed. The package stays in `.build/readme/` with its build products;
- kotlin: `scripts/kotlin-lint.sh lint`, then `./gradlew test` in `integration/kotlin`, the same wire tests and
  client tests. The lint is ktfmt's check of the layout of the Kotlin written by hand
  (`scripts/kotlin-lint.sh format` rewrites it) and detekt with `integration/kotlin/detekt.yml` on that and on the
  generated Kotlin; it fetches its jars once, into `~/.cache/onerpc-gate`.

It exits non-zero unless each ran and passed. The Mac's steps are NOT RUN for a Mac ssh does not reach and for one
with no `swift`, each with that reason.

## Gate

```
scripts/gate.sh <mac-ssh-host>
```

It first checks that the Mac answers ssh, and fails at once when it does not. Then its steps: `format`, swift-format's
lint with `.swift-format` (`scripts/swift-format.sh format` rewrites the files it names); `acceptance`, no `@testable`
in `Tests/AcceptanceTests`; `build`, with every warning an error; `test`, `swift test`, of which a failure prints the
failing tests' lines alone; and `apps`, `./integration.sh` with its steps' lines. It prints each step with its
seconds, then `gate: ok`. Both scripts run `swift test` with `ONERPC_UPDATE` unset: they check `integration/` and
never rewrite it.
