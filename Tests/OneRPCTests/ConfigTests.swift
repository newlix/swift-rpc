import Testing

@testable import OneRPC

private func config() -> Config {
  Config(
    pathPrefix: "v1/", schemaFolder: "Schema/", swiftFolder: "Sources/API/",
    kotlin: Kotlin(sourceRoot: "android/", package: "app.api"), server: nil)
}

private let packageRule =
  "is not names joined by dots, \"app.api\", each a letter then letters, digits and _, and no word Kotlin reserves"

struct ConfigTests {
  @Test(arguments: ["app..api", ".app", "app."])
  func aPackageWithNoNameBeforeOrAfterADotIsRefused(package: String) {
    var config = config()
    config.kotlin?.package = package
    #expect(throws: Refusal("kotlin.package \"\(package)\" \(packageRule)")) {
      _ = try checked(config)
    }
  }

  @Test func aKotlinPackageNameIsALetterThenLettersDigitsAndUnderscores() throws {
    var config = config()
    config.kotlin?.package = "app.my_api2"
    _ = try checked(config)
  }

  @Test func aPathPrefixFolderMayHoldAHyphenAndADot() throws {
    var config = config()
    config.pathPrefix = "my-api/v1.2/"
    _ = try checked(config)
  }

  @Test func theThreeFilesHaveFixedNamesInTheirFoldersAndTheKotlinFileIsUnderItsPackagesFolders()
    throws
  {
    var config = config()
    config.kotlin = Kotlin(sourceRoot: "../android/src/", package: "com.example.api")
    config.server = Server(folder: "Sources/Server/", apiModule: "API")
    let checked = try checked(config)
    #expect(checked.apiPath == "Sources/API/API.generated.swift")
    #expect(checked.server?.path == "Sources/Server/API.server.generated.swift")
    #expect(checked.kotlin?.path == "../android/src/com/example/api/Api.generated.kt")
  }

  @Test(arguments: [
    ("schemaFolder", "the schema's folder, \"Schema/\""),
    ("swiftFolder", "the folder API.generated.swift goes to, \"Sources/API/\""),
    ("server.folder", "the folder API.server.generated.swift goes to, \"Sources/Server/\""),
    ("server.apiModule", "the module that compiles API.generated.swift, \"API\""),
    ("kotlin.sourceRoot", "the Kotlin source root, \"android/app/src/main/java/\""),
    ("kotlin.package", "the package Api.generated.kt declares, \"app.api\""),
  ])
  func anEmptyValueIsRefusedWithWhatToWrite(name: String, write: String) {
    #expect(throws: Refusal("\(name) is \"\"; write \(write)")) {
      _ = try checked(try config(setting: name, to: ""))
    }
  }

  @Test(arguments: [
    ("schemaFolder", "Schema", "the schema's folder, \"Schema/\""),
    ("swiftFolder", "Sources/API", "the folder API.generated.swift goes to, \"Sources/API/\""),
    (
      "swiftFolder", "Sources/API/Placeholder.swift",
      "the folder API.generated.swift goes to, \"Sources/API/\""
    ),
    (
      "server.folder", "Sources/Server",
      "the folder API.server.generated.swift goes to, \"Sources/Server/\""
    ),
    (
      "kotlin.sourceRoot", "android/app/src/main/java/app/api/Api.generated.kt",
      "the Kotlin source root, \"android/app/src/main/java/\""
    ),
  ])
  func aFolderThatDoesNotEndInASlashIsRefusedWithWhatToWrite(
    name: String, folder: String, write: String
  ) {
    #expect(throws: Refusal("\(name) \"\(folder)\" does not end in /; write \(write)")) {
      _ = try checked(try config(setting: name, to: folder))
    }
  }

  @Test func aSwiftFolderThatComesBackIntoTheSchemaFolderThroughDotDotIsRefused() {
    var config = config()
    config.swiftFolder = "Sources/../Schema/"
    #expect(
      throws: Refusal(
        "swiftFolder \"Sources/../Schema/\" is inside schemaFolder \"Schema/\", where its file would be read as schema; write a folder the server and the apps compile"
      )
    ) {
      _ = try checked(config)
    }
  }

  @Test(arguments: [
    ("../shared/Schema/", "../shared/Schema/"),
    ("../Schema/", "../Schema/Sub/"),
    ("../", "Sources/API/"),
    ("../../", "../"),
    ("./", "./"),
  ])
  func aSwiftFolderInsideASchemaFolderThatDotDotPlacesIsRefused(
    schemaFolder: String, swiftFolder: String
  ) {
    var config = config()
    config.schemaFolder = schemaFolder
    config.swiftFolder = swiftFolder
    #expect(
      throws: Refusal(
        "swiftFolder \"\(swiftFolder)\" is inside schemaFolder \"\(schemaFolder)\", where its file would be read as schema; write a folder the server and the apps compile"
      )
    ) {
      _ = try checked(config)
    }
  }

  @Test(arguments: [
    ("../shared/Schema/", "Sources/API/"),
    ("../shared/Schema/", "shared/Schema/"),
    ("Schema/", "../Schema/"),
    ("../", "../../"),
    ("./", "../"),
  ])
  func aSwiftFolderOutsideASchemaFolderThatDotDotPlacesIsTaken(
    schemaFolder: String, swiftFolder: String
  )
    throws
  {
    var config = config()
    config.schemaFolder = schemaFolder
    config.swiftFolder = swiftFolder
    _ = try checked(config)
  }

  @Test(arguments: [
    (
      Server(folder: "Sources/Server/", apiModule: "Sources/API"),
      "OneRPC: server.apiModule \"Sources/API\" is not a module's name, a letter then letters, digits and _; write the module that compiles API.generated.swift, \"API\""
    ),
    (
      Server(folder: "Schema/Server/", apiModule: "API"),
      "OneRPC: server.folder \"Schema/Server/\" is inside schemaFolder \"Schema/\", where its file would be read as schema; write a folder the server alone compiles"
    ),
    (
      Server(folder: "./Sources/Server/../API/", apiModule: "API"),
      "OneRPC: server.folder \"./Sources/Server/../API/\" is swiftFolder, which the apps compile; write the folder of a server's module that imports API"
    ),
    (
      Server(folder: "Sources/API/", apiModule: "API"),
      "OneRPC: server.folder \"Sources/API/\" is swiftFolder, which the apps compile; write the folder of a server's module that imports API"
    ),
  ])
  func aServerThatCannotBeWrittenIsRefused(server: Server, refusal: String) {
    var config = config()
    config.server = server
    #expect(throws: Refusal(String(refusal.dropFirst("OneRPC: ".count)))) {
      try checked(config)
    }
  }
}

/// The name given to config(setting:to:) is no value of a Config.
private struct NoSuchValue: Error {
  let name: String
}

/// A Config with a server and a Kotlin file, and one of its values, named as a refusal names it, set.
private func config(setting name: String, to value: String) throws(NoSuchValue) -> Config {
  var config = config()
  config.server = Server(folder: "Sources/Server/", apiModule: "API")
  switch name {
  case "schemaFolder": config.schemaFolder = value
  case "swiftFolder": config.swiftFolder = value
  case "server.folder": config.server?.folder = value
  case "server.apiModule": config.server?.apiModule = value
  case "kotlin.sourceRoot": config.kotlin?.sourceRoot = value
  case "kotlin.package": config.kotlin?.package = value
  default: throw NoSuchValue(name: name)
  }
  return config
}
