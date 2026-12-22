@testable import Core
import Foundation
import Testing

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// A stand-in for gh that never ends. exec keeps one process, so terminate closes the pipes.
private func makeHangingGh() throws -> URL {
  let scriptURL = FileManager.default.temporaryDirectory.appending(path: "hanging-gh-\(UUID().uuidString)")
  try Data("#!/bin/sh\nexec /bin/sleep 60\n".utf8).write(to: scriptURL)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
  return scriptURL
}

@Test func runnerReturnsOutputAndExitStatus() async throws {
  let output = try await GhRunner.run(path: "/bin/sh", arguments: ["-c", "echo out; echo err >&2; exit 3"], readsStandardError: true)
  #expect(output.exitStatus == 3)
  #expect(String(decoding: output.standardOutput, as: UTF8.self) == "out\n")
  #expect(String(decoding: output.standardError, as: UTF8.self) == "err\n")
}

@Test func runnerDrainsOutputLargerThanThePipeBuffer() async throws {
  // 200 KB on each pipe is more than the 64 KB pipe buffer.
  let script = "head -c 204800 /dev/zero; head -c 204800 /dev/zero >&2"
  let output = try await GhRunner.run(path: "/bin/sh", arguments: ["-c", script], readsStandardError: true, timeout: .seconds(10))
  #expect(output.standardOutput.count == 204_800)
  #expect(output.standardError.count == 204_800)
}

@Test func runnerStopsAProcessAtTheTimeLimit() async {
  let clock = ContinuousClock()
  let start = clock.now
  await #expect(throws: GhRunner.Failure.timedOut) {
    try await GhRunner.run(path: "/bin/sleep", arguments: ["60"], readsStandardError: true, timeout: .seconds(1))
  }
  #expect(clock.now - start < .seconds(5))
}

@Test func runnerReportsALaunchFailure() async {
  await #expect(throws: GhRunner.Failure.launchFailed) {
    try await GhRunner.run(path: "/nonexistent/gh", arguments: [], readsStandardError: false)
  }
}

@Test func runnerAddsExtraEnvironmentToTheInheritedOne() async throws {
  let inheritedHome = try #require(ProcessInfo.processInfo.environment["HOME"])
  let output = try await GhRunner.run(
    path: "/bin/sh", arguments: ["-c", "echo \"$RUNWAY_TEST_VALUE:$HOME\""],
    readsStandardError: false, extraEnvironment: ["RUNWAY_TEST_VALUE": "set"]
  )
  #expect(String(decoding: output.standardOutput, as: UTF8.self) == "set:\(inheritedHome)\n")
}

@Test func runnerExtraEnvironmentOverridesAnInheritedKey() async throws {
  let output = try await GhRunner.run(
    path: "/bin/sh", arguments: ["-c", "echo \"$HOME\""],
    readsStandardError: false, extraEnvironment: ["HOME": "/runway-test-home"]
  )
  #expect(String(decoding: output.standardOutput, as: UTF8.self) == "/runway-test-home\n")
}

@Test func runnerGivesTheProcessAnEmptyStdin() async throws {
  // read fails on EOF at once; with an open stdin it would wait until the time limit.
  let output = try await GhRunner.run(
    path: "/bin/sh", arguments: ["-c", "read answer; echo \"exit $?\""],
    readsStandardError: false, timeout: .seconds(5)
  )
  #expect(String(decoding: output.standardOutput, as: UTF8.self) == "exit 1\n")
}

@Test func runnerSendsInterruptAtTheTimeLimitWhenAsked() async throws {
  let markerURL = FileManager.default.temporaryDirectory.appending(path: "interrupt-marker-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: markerURL) }
  // Like brew update: clean up on SIGINT, then exit. The sleep runs in the background so the trap fires at once.
  // A background job ignores SIGINT in a non-interactive shell, so the trap stops it with SIGTERM.
  let script = "trap 'kill $!; touch \"$0\"; exit 130' INT; /bin/sleep 60 & wait"
  await #expect(throws: GhRunner.Failure.timedOut) {
    try await GhRunner.run(
      path: "/bin/sh", arguments: ["-c", script, markerURL.path],
      readsStandardError: false, timeout: .seconds(1), interruptsAtTimeLimit: true
    )
  }
  #expect(FileManager.default.fileExists(atPath: markerURL.path))
}

@Test func runnerWaitsForTheCleanupAfterTheInterrupt() async throws {
  let markerURL = FileManager.default.temporaryDirectory.appending(path: "cleanup-marker-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: markerURL) }
  let script = "trap 'kill $!; /bin/sleep 1; touch \"$0\"; exit 130' INT; /bin/sleep 60 & wait"
  let clock = ContinuousClock()
  let start = clock.now
  await #expect(throws: GhRunner.Failure.timedOut) {
    try await GhRunner.run(
      path: "/bin/sh", arguments: ["-c", script, markerURL.path],
      readsStandardError: false, timeout: .seconds(1), interruptsAtTimeLimit: true
    )
  }
  #expect(clock.now - start >= .seconds(1.9))
  #expect(clock.now - start < .seconds(5))
  #expect(FileManager.default.fileExists(atPath: markerURL.path))
}

@Test func tokenTimeoutIsANetworkError() async throws {
  let hangingGh = try makeHangingGh()
  defer { try? FileManager.default.removeItem(at: hangingGh) }
  let clock = ContinuousClock()
  let start = clock.now
  await #expect(throws: CopilotUsageError.network) {
    try await CopilotUsageClient.readGitHubToken(ghPath: hangingGh.path, timeout: .seconds(1))
  }
  #expect(clock.now - start < .seconds(5))
}

@Test func outcomesTimeoutIsASearchFailure() async {
  let clock = ContinuousClock()
  let start = clock.now
  await #expect(throws: GitHubOutcomesError.searchFailed) {
    try await GitHubOutcomesClient.runGh(ghPath: "/bin/sleep", arguments: ["60"], timeout: .seconds(1))
  }
  #expect(clock.now - start < .seconds(5))
}

// A real HTTP redirect, because a session that ignores its delegate would forward the token.
// The server answers at most two requests and stops after 10 seconds without one.
@Test func redirectIsRefused() async throws {
  let script = """
    import http.server
    class Handler(http.server.BaseHTTPRequestHandler):
      def do_GET(self):
        self.send_response(302 if self.path == "/start" else 200)
        self.send_header("Location", "/target")
        self.send_header("Content-Length", "0")
        self.end_headers()
      def log_message(self, *arguments): pass
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    server.timeout = 10
    print(server.server_port, flush=True)
    server.handle_request()
    server.handle_request()
    """
  let server = Process()
  server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
  server.arguments = ["-I", "-c", script]
  let portPipe = Pipe()
  server.standardOutput = portPipe
  try GhRunner.launch(server)
  defer { server.terminate() }
  let port = String(decoding: GhRunner.readChunk(from: portPipe.fileHandleForReading), as: UTF8.self).trimmingCharacters(in: .newlines)
  let session = CopilotUsageClient.makeSession()
  defer { session.finishTasksAndInvalidate() }
  let (_, response) = try await session.data(from: try #require(URL(string: "http://127.0.0.1:\(port)/start")))
  #expect((response as? HTTPURLResponse)?.statusCode == 302)
}

#if os(Linux)
@Test func readContinuesAfterASignal() async throws {
  var action = sigaction()
  // No SA_RESTART, so the signal interrupts a blocked read.
  action.__sigaction_handler.sa_handler = { _ in }
  var previousAction = sigaction()
  sigaction(SIGUSR1, &action, &previousAction)
  defer { sigaction(SIGUSR1, &previousAction, nil) }
  let pipe = Pipe()
  let chunk = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
    Thread.detachNewThread {
      // The thread inherits a mask that blocks SIGUSR1.
      var signals = sigset_t()
      sigemptyset(&signals)
      sigaddset(&signals, SIGUSR1)
      pthread_sigmask(SIG_UNBLOCK, &signals, nil)
      let reader = pthread_self()
      Thread.detachNewThread {
        // Time for the reader to block in read.
        Thread.sleep(forTimeInterval: 0.2)
        pthread_kill(reader, SIGUSR1)
        Thread.sleep(forTimeInterval: 0.2)
        pipe.fileHandleForWriting.write(Data("late".utf8))
      }
      continuation.resume(returning: GhRunner.readChunk(from: pipe.fileHandleForReading))
    }
  }
  #expect(chunk == Data("late".utf8))
}
#endif
