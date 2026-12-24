import Testing

@testable import OrcaCore

struct TextGenerationFailureTests {
  @Test func aFailureKeepsItsCodeAndPlainValues() {
    let failure = TextGenerationFailure(
      [
        "success": false, "error": "Claude CLI command failed with code 2: no key", "errorCode": "cliFailedWithDetail",
        "errorParams": ["label": "Claude", "exitCode": 2], "errorDetail": "no key",
      ], fallback: "x")
    #expect(failure.code == "cliFailedWithDetail")
    #expect(failure.params == ["label": "Claude", "exitCode": "2"])
    #expect(failure.detail == "no key")
    #expect(TextGenerationFailure(["success": false], fallback: "x").message == "x")
  }
}
