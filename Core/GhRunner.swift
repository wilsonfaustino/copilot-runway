import Foundation
import Synchronization

// Runs a command line tool (gh, brew) without blocking a thread while it runs, and stops it after a time limit.
// Both pipes drain while the tool runs, so a full pipe cannot stop it.
enum GhRunner {
  // A tool can wait for ever, for example gh on a keychain prompt that nobody answers.
  static let defaultTimeout: Duration = .seconds(30)
  // After SIGINT, brew needs time to clean up and release its lock. A retry that starts too early hits that lock.
  static let interruptGracePeriod: Duration = .seconds(10)

  struct Output: Sendable {
    let exitStatus: Int32
    let standardOutput: Data
    let standardError: Data
  }

  enum Failure: Error, Equatable, Sendable {
    case launchFailed
    case timedOut
  }

  // stderr goes to /dev/null unless readsStandardError is true. stdin is always empty, so a prompt fails at once.
  // interruptsAtTimeLimit sends SIGINT instead of SIGTERM: brew update cleans up its fetch children on SIGINT only.
  // It also waits for the process to exit (up to interruptGracePeriod) before it reports the time limit.
  static func run(
    path: String,
    arguments: [String],
    readsStandardError: Bool,
    timeout: Duration = defaultTimeout,
    extraEnvironment: [String: String] = [:],
    interruptsAtTimeLimit: Bool = false
  ) async throws(Failure) -> Output {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    if !extraEnvironment.isEmpty {
      process.environment = ProcessInfo.processInfo.environment.merging(extraEnvironment) { _, extraValue in extraValue }
    }
    process.standardInput = FileHandle.nullDevice
    let outputPipe = Pipe()
    let errorPipe = readsStandardError ? Pipe() : nil
    process.standardOutput = outputPipe
    process.standardError = errorPipe ?? FileHandle.nullDevice
    var timeoutTask: Task<Void, Never>?
    let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Output, Failure>, Never>) in
      let run = RunState(continuation: continuation, openPipeCount: errorPipe == nil ? 1 : 2)
      process.terminationHandler = { run.exited(status: $0.terminationStatus) }
      do {
        try launch(process)
      } catch {
        run.end(with: .launchFailed)
        return
      }
      drain(outputPipe, isStandardError: false, into: run)
      if let errorPipe { drain(errorPipe, isStandardError: true, into: run) }
      timeoutTask = Task {
        do {
          try await Task.sleep(for: timeout)
        } catch {
          return
        }
        guard let continuation = run.claim() else { return }
        if interruptsAtTimeLimit {
          process.interrupt()
          let graceEnd = ContinuousClock.now + interruptGracePeriod
          while process.isRunning, ContinuousClock.now < graceEnd {
            try? await Task.sleep(for: .milliseconds(50))
          }
          if process.isRunning { process.terminate() }
        } else {
          process.terminate()
        }
        continuation.resume(returning: .failure(.timedOut))
      }
    }
    timeoutTask?.cancel()
    return try result.get()
  }

  // Swift concurrency threads block most signals. On Linux a child inherits that mask, so SIGTERM and SIGINT
  // never reach it. An empty mask during the launch lets the time limit stop the tool.
  static func launch(_ process: Process) throws {
    #if os(Linux)
    var emptyMask = sigset_t()
    var callerMask = sigset_t()
    sigemptyset(&emptyMask)
    pthread_sigmask(SIG_SETMASK, &emptyMask, &callerMask)
    defer { pthread_sigmask(SIG_SETMASK, &callerMask, nil) }
    #endif
    try process.run()
  }

  // Waits for output. Empty data is the end of the pipe.
  // On Linux, availableData crashes the app when a signal interrupts the read, so this reads again instead.
  static func readChunk(from handle: FileHandle) -> Data {
    #if os(Linux)
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let byteCount = read(handle.fileDescriptor, &buffer, buffer.count)
      if byteCount >= 0 { return Data(buffer.prefix(byteCount)) }
      if errno != EINTR { return Data() }
    }
    #else
    handle.availableData
    #endif
  }

  // On Linux, readabilityHandler can miss the end of the pipe when a tool exits fast, so a thread reads each pipe.
  private static func drain(_ pipe: Pipe, isStandardError: Bool, into run: RunState) {
    let handle = pipe.fileHandleForReading
    #if os(Linux)
    Thread.detachNewThread {
      var isOpen = true
      while isOpen { isOpen = run.read(from: handle, isStandardError: isStandardError) }
    }
    #else
    handle.readabilityHandler = { handle in
      // Without this, the handler keeps firing at the end of the pipe.
      if !run.read(from: handle, isStandardError: isStandardError) { handle.readabilityHandler = nil }
    }
    #endif
  }
}

// Hands the continuation to exactly one owner: the exit and pipe path, a launch failure, or the time limit.
private final class RunState: Sendable {
  private struct Fields: Sendable {
    var continuation: CheckedContinuation<Result<GhRunner.Output, GhRunner.Failure>, Never>?
    var openPipeCount: Int
    var exitStatus: Int32?
    var standardOutput = Data()
    var standardError = Data()
  }

  private let fields: Mutex<Fields>

  init(continuation: CheckedContinuation<Result<GhRunner.Output, GhRunner.Failure>, Never>, openPipeCount: Int) {
    fields = Mutex(Fields(continuation: continuation, openPipeCount: openPipeCount))
  }

  // Returns false at the end of the pipe, which is an empty chunk.
  func read(from handle: FileHandle, isStandardError: Bool) -> Bool {
    let chunk = GhRunner.readChunk(from: handle)
    finishIfDone { fields in
      if chunk.isEmpty {
        fields.openPipeCount -= 1
      } else if isStandardError {
        fields.standardError.append(chunk)
      } else {
        fields.standardOutput.append(chunk)
      }
    }
    return !chunk.isEmpty
  }

  func exited(status: Int32) {
    finishIfDone { $0.exitStatus = status }
  }

  // Returns the continuation only to the first caller. That caller must resume it, and the exit path then never does.
  func claim() -> CheckedContinuation<Result<GhRunner.Output, GhRunner.Failure>, Never>? {
    fields.withLock { fields in
      defer { fields.continuation = nil }
      return fields.continuation
    }
  }

  func end(with failure: GhRunner.Failure) {
    claim()?.resume(returning: .failure(failure))
  }

  private func finishIfDone(_ change: @Sendable (inout Fields) -> Void) {
    let finished = fields.withLock { fields -> (CheckedContinuation<Result<GhRunner.Output, GhRunner.Failure>, Never>, GhRunner.Output)? in
      change(&fields)
      guard fields.openPipeCount == 0, let exitStatus = fields.exitStatus, let continuation = fields.continuation else {
        return nil
      }
      fields.continuation = nil
      let output = GhRunner.Output(
        exitStatus: exitStatus,
        standardOutput: fields.standardOutput,
        standardError: fields.standardError
      )
      return (continuation, output)
    }
    if let (continuation, output) = finished { continuation.resume(returning: .success(output)) }
  }
}
