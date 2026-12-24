import Testing

@testable import OrcaCore

@Suite struct PairingInstallLinkTests {
  @Test(arguments: [
    "https://apps.apple.com/app/id6766130217", "https://apps.apple.com/us/app/orca/id6766130217/",
    "https://orca.dev/download/android", "https://www.onorca.dev/download/android", " https://testflight.apple.com/join/YjeGMQBA\n",
    "https://github.com/stablyai/orca/releases/download/mobile-android-v1.2.3/app-release.apk",
  ]) func recognises(_ link: String) { #expect(PairingCode.isInstallLink(link)) }

  @Test(arguments: [
    "http://orca.dev/download/android", "https://orca.dev/download", "https://apps.apple.com/us/app/other/id1",
    "https://orca.dev.example.com/download/android", "https://github.com/other/orca/releases/download/mobile-android-v1/app-release.apk",
    "orca://pair?code=abc", "hello",
  ]) func leavesOtherCodes(_ text: String) { #expect(!PairingCode.isInstallLink(text)) }
}
