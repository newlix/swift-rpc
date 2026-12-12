/// An error body that holds a number JSON cannot write is answered {}, which reads as the error body with no field
/// set.
func serverText(
  methods: [Method], errorBody: String, apiModule: String, schemaFolder: String
) -> String {
  var signedOut = ""
  var signedIn = ""
  var answers = ""
  var wrongVerbs = ""
  for method in methods {
    let function = swiftName(lowercasingFirst(method.name))
    let name = method.name
    let returned = method.output.map { " -> API.\($0.name)" } ?? ""
    // a method with no output is answered {}, the JSON of a type with no field
    let handled = { (call: String) in
      let (declared, bound, body) =
        method.output.map {
          (
            "            let output: API.\($0.name)\n", "output = ",
            "try Failed.output(output, of: \"\(name)\")"
          )
        } ?? ("", "", "Data(\"{}\".utf8)")
      return """
        \(declared)            do { \(bound)try await \(call) } catch { throw .failed(method: "\(name)", error) }
                    let response = APIResponse(status: 200, body: \(body))
                    return APIAnswer(response: response, outcome: .output(method: "\(name)"), unwritableErrorBody: nil)

        """
    }
    switch method.call {
    case .get:
      signedOut += "    func \(function)() async throws(Failure)\(returned)\n"
      answers += "        case .get(name: \"\(name)\"):\n"
      answers += handled("signedOut.\(function)()")
      wrongVerbs += "        case .post(name: \"\(name)\", _):\n"
      wrongVerbs +=
        "            throw .unanswered(.wrongVerb(method: \"\(name)\", allowed: .get))\n"
    case .post(let input, let access):
      answers += "        case .post(name: \"\(name)\", let body):\n"
      // a method with no input reads its body as a type with no field: any JSON, and a body that is no JSON is
      // unreadable input
      let read =
        "            let \(input.map { "input: API.\($0.name)" } ?? "_: APINothing") = try Failed.input(body, of: \"\(name)\")\n"
      let (parameter, argument) = input.map { ("_ input: API.\($0.name)", "input") } ?? ("", "")
      switch access {
      case .signedOut:
        signedOut += "    func \(function)(\(parameter)) async throws(Failure)\(returned)\n"
        answers += read + handled("signedOut.\(function)(\(argument))")
      case .signedIn:
        let comma = input == nil ? "" : ", "
        signedIn +=
          "    func \(function)(\(parameter)\(comma)as identity: Identity) async throws(Failure)\(returned)\n"
        answers += "            let caller: SignedIn.Identity\n"
        answers +=
          "            do { caller = try await identity() } catch { throw .failed(method: \"\(name)\", error) }\n"
        answers += read + handled("signedIn.\(function)(\(argument)\(comma)as: caller)")
      }
      wrongVerbs += "        case .get(name: \"\(name)\"):\n"
      wrongVerbs +=
        "            throw .unanswered(.wrongVerb(method: \"\(name)\", allowed: .post))\n"
    }
  }
  var out = header(schemaFolder: schemaFolder)
  out += """

    \(["Foundation", apiModule].sorted().map { "import \($0)" }.joined(separator: "\n"))


    """
  var generics: [String] = []
  var handlers: [String] = []
  if !signedOut.isEmpty {
    out += """
      /// The methods a caller has before it signs in.
      public protocol APISignedOutHandler: Sendable {
          /// What a method throws: an APIFailure, answered as its status and body.
          associatedtype Failure: APIFailure

      \(signedOut)}


      """
    generics.append("SignedOut: APISignedOutHandler")
    handlers.append("signedOut: SignedOut")
  }
  if !signedIn.isEmpty {
    out += """
      /// The methods of a signed-in caller, each given who calls.
      public protocol APISignedInHandler: Sendable {
          /// Who calls, as the server knows them.
          associatedtype Identity: Sendable
          /// What a method throws: an APIFailure, answered as its status and body.
          associatedtype Failure: APIFailure

      \(signedIn)}


      """
    generics.append("SignedIn: APISignedInHandler")
    handlers.append("signedIn: SignedIn")
    handlers.append("identity: () async throws(SignedIn.Failure) -> SignedIn.Identity")
    // without it the closure is sent off the caller's actor, and one that reads the actor's state does not compile
    handlers.append("isolation: isolated (any Actor)? = #isolation")
  }
  let failure = signedIn.isEmpty ? "SignedOut.Failure" : "SignedIn.Failure"
  let oneFailure =
    signedOut.isEmpty || signedIn.isEmpty ? "" : " where SignedOut.Failure == SignedIn.Failure"
  let hasPost = methods.contains { if case .post = $0.call { true } else { false } }
  let takesNothing = methods.contains { if case .post(nil, _) = $0.call { true } else { false } }
  out += """
    /// A request apiAnswer answers itself, with neither a handler's output nor what one threw, and why.
    public enum APIUnanswered: Hashable, Sendable {
        /// The API has no method of this name.
        case noSuchMethod(name: String)
        /// The method is sent with the other verb, allowed.
        case wrongVerb(method: String, allowed: APIVerb)
        /// The body is not the method's input as JSON.
        case unreadableInput(method: String, why: String)
        /// The handler's output is one JSON cannot hold (a Double that is no number): the server's fault.
        case unwritableOutput(method: String, why: String)

        /// The status apiAnswer answers it with.
        public var status: Int {
            switch self {
            case .noSuchMethod: 404
            case .wrongVerb: 405
            case .unreadableInput: 400
            case .unwritableOutput: 500
            }
        }
    }

    /// What a handler throws: the response the caller is answered with in place of the method's output.
    public protocol APIFailure: Error {
        /// The status of its response. 200 is an output's alone: a failure that gives it is answered 500.
        var status: Int { get }
        var body: API.\(errorBody) { get }
        /// What the caller is told when apiAnswer answers the request itself, under that case's own status.
        static func body(of unanswered: APIUnanswered) -> API.\(errorBody)
    }

    /// What apiAnswer gives for one request: the response to send, and what it was answered from.
    public struct APIAnswer<Failure: APIFailure>: Sendable {
        /// The status and body the server sends as they are.
        public let response: APIResponse
        public let outcome: Outcome
        /// Why the outcome's error body is one JSON cannot hold, the response then 500 and {}; nil when it was written.
        public let unwritableErrorBody: String?

        /// What a response was answered from.
        public enum Outcome: Sendable {
            /// The handler's output of this method, answered 200.
            case output(method: String)
            /// What the method's handler\(signedIn.isEmpty ? "" : " or identity") threw, answered 500 when its status is 200.
            case failed(method: String, Failure)
            /// A request apiAnswer answered itself.
            case unanswered(APIUnanswered)
        }
    }

    extension APIAnswer: Equatable where Failure: Equatable {}
    extension APIAnswer.Outcome: Equatable where Failure: Equatable {}

    /// The answer to one request, whatever comes of it: 200 and the JSON of the method's output, its keys sorted,
    /// from the handler the request names; the status and the JSON of the body of what was thrown; or, for a request
    /// it answers itself, an APIUnanswered's status and the JSON of Failure.body(of:).\(signedIn.isEmpty ? "" : " identity is called for a\n/// signed-in method alone, before its input is read, and its closure is written { () async throws(Failure) in … }.")
    public func apiAnswer<\(generics.joined(separator: ", "))>(
        to request: APIRequest, \(handlers.joined(separator: ", "))
    ) async -> APIAnswer<\(failure)>\(oneFailure) {
        typealias Failed = APIAnswerError<\(failure)>
        do throws(Failed) {
            switch request {
    \(answers)\(wrongVerbs)        case .get(let name), .post(let name, _):
                throw .unanswered(.noSuchMethod(name: name))
            }
        } catch {
            return error.answer
        }
    }

    \(takesNothing ? serverNothing : "")private enum APIAnswerError<Failure: APIFailure>: Error {
        case unanswered(APIUnanswered)
        case failed(method: String, Failure)

        var answer: APIAnswer<Failure> {
            let status: Int
            let body: API.\(errorBody)
            let outcome: APIAnswer<Failure>.Outcome
            switch self {
            case .unanswered(let unanswered):
                status = unanswered.status
                body = Failure.body(of: unanswered)
                outcome = .unanswered(unanswered)
            case .failed(let method, let failure):
                status = failure.status == 200 ? 500 : failure.status
                body = failure.body
                outcome = .failed(method: method, failure)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                let response = APIResponse(status: status, body: try encoder.encode(body))
                return APIAnswer(response: response, outcome: outcome, unwritableErrorBody: nil)
            } catch {
                let response = APIResponse(status: 500, body: Data("{}".utf8))
                return APIAnswer(response: response, outcome: outcome, unwritableErrorBody: "\\(error)")
            }
        }

    \(hasPost ? serverInput : "")    static func output<Output: Encodable>(_ output: Output, of method: String) throws(Self) -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                return try encoder.encode(output)
            } catch {
                throw .unanswered(.unwritableOutput(method: method, why: "\\(error)"))
            }
        }
    }

    """
  return out
}

private let serverInput = #"""
      static func input<Input: Decodable>(_ body: Data, of method: String) throws(Self) -> Input {
          do {
              return try JSONDecoder().decode(Input.self, from: body)
          } catch {
              throw .unanswered(.unreadableInput(method: method, why: "\(error)"))
          }
      }


  """#

private let serverNothing = """
  /// What the body of a method with no input is read as.
  private struct APINothing: Decodable {}


  """
