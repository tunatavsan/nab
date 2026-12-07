import Foundation
import Testing

@testable import NabAI

@Suite("Provider status")
struct ModelChoiceTests {
    @Test func statusLabels() {
        #expect(
            ProviderStatus.cli(found: true).label == "Ready" && ProviderStatus.cli(found: false).label == "Not found")
        #expect(
            ProviderStatus.key(saved: false).label == "Add key" && ProviderStatus.key(saved: true).label == "Key saved")
        #expect(ProviderStatus.server(running: true).label == "Running")
        #expect(ProviderStatus.server(running: false).label == "Not running")
        #expect(ProviderStatus.address("http://x/v1").label == "http://x/v1")
        #expect(ProviderStatus.ready.isPositive && !ProviderStatus.notRunning.isPositive)
    }

    @Test func providersAreSplitIntoCommonAndMore() {
        #expect(Set(ProviderKind.common + ProviderKind.more) == Set(ProviderKind.allCases))
        #expect(ProviderKind.common.count == 5)
    }

    @Test func executableIsTheFirstWordOfTheCommand() {
        #expect(ProviderProbe.executable(in: ProviderKind.claudeCLI.defaultCommand) == "claude")
        #expect(ProviderProbe.executable(in: "FOO=1 /opt/bin/codex exec") == "/opt/bin/codex")
        #expect(ProviderProbe.executable(in: "") == nil)
        #expect(ProviderProbe.executable(in: "$(rm -rf x)") == nil)
    }

    @Test func modelsURLFollowsTheServerAddress() {
        #expect(
            ProviderProbe.modelsURL(baseURL: "http://localhost:11434/v1/")?.absoluteString
                == "http://localhost:11434/v1/models")
        #expect(ProviderProbe.modelsURL(baseURL: "nonsense") == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func cliLookupUsesTheLoginShell() async {
        #expect(await ProviderProbe.cliFound(command: "ls -l"))
        #expect(!(await ProviderProbe.cliFound(command: "nab-no-such-tool-xyz")))
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedPortIsNotRunning() async {
        #expect(!(await ProviderProbe.serverRunning(baseURL: "http://127.0.0.1:1/v1")))
    }
}
