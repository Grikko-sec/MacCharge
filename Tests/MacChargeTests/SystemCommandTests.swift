import Foundation
import Testing
@testable import MacCharge

@Test func commandDrainsOutputLargerThanPipeCapacity() async throws {
    let output = try await SystemCommand.run("/usr/bin/head", arguments: ["-c", "200000", "/dev/zero"], maximumOutputBytes: 250_000)
    #expect(output.utf8.count == 200_000)
}

@Test func commandRejectsOversizedOutput() async {
    do {
        _ = try await SystemCommand.run("/usr/bin/head", arguments: ["-c", "200000", "/dev/zero"], maximumOutputBytes: 1_024)
        Issue.record("Oversized command response was accepted")
    } catch SystemCommandError.outputLimitExceeded {
        // Expected: bounded storage and the child is reaped before return.
    } catch { Issue.record("Unexpected error: \(error)") }
}

@Test func commandTimeoutKillsChildIgnoringTermination() async {
    let clock = ContinuousClock()
    let start = clock.now
    do {
        _ = try await SystemCommand.run("/bin/sh", arguments: ["-c", "trap '' TERM; exec /bin/sleep 30"], timeout: 0.3)
        Issue.record("Unresponsive child unexpectedly succeeded")
    } catch SystemCommandError.timedOut {
        #expect(clock.now - start < .seconds(3))
    } catch { Issue.record("Unexpected error: \(error)") }
}

@Test func commandTimeoutDoesNotWaitForInheritedPipeInDescendant() async {
    let clock = ContinuousClock()
    let started = clock.now
    do {
        // Only this fixture's shell is terminated. Its short-lived child keeps
        // stdout open after the shell exits, reproducing a stuck pipe reader.
        _ = try await SystemCommand.run("/bin/sh", arguments: ["-c", "trap '' TERM; /bin/sleep 3 & wait"], timeout: 0.2)
        Issue.record("Timed-out parent unexpectedly succeeded")
    } catch SystemCommandError.timedOut {
        #expect(clock.now - started < .seconds(2), "Inherited stdout must not extend the deadline")
    } catch { Issue.record("Unexpected error: \(error)") }
}
