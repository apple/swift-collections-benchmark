//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Collections open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

import Foundation // for Bundle

#if os(macOS) || os(Linux) || os(Windows)
import Dispatch
import Subprocess
import Synchronization
#endif
#if os(macOS)
import System // Subprocess uses the system's FilePath on Apple platforms
#elseif os(Linux) || os(Windows)
import SystemPackage
#endif

/// Runs benchmark cycles in separate child processes.
///
/// Some sources of variation are fixed for the lifetime of a process, such
/// as the random seed of hashed collections, memory layout, and the
/// calibration of timer overheads. Within a single process, these show up as
/// a consistent bias that only becomes visible when comparing separate runs.
/// Running each cycle in a fresh process turns them into variation between
/// cycles instead, where results comparisons can account for them.
///
/// The parent process re-executes itself with the same arguments, except
/// that each child runs a single cycle (`--cycles 1 --cycle-process`), and
/// only the first child uses the requested `--mode`; the rest append. The
/// children write their results directly to the output file, and their
/// output goes to the parent's standard output and error.
internal enum _CycleProcesses {
  /// True if this platform supports running cycles in separate processes.
  static var isSupported: Bool {
    #if os(macOS) || os(Linux) || os(Windows)
    return true
    #else
    return false
    #endif
  }

  /// Options that take a value, which we override in child processes.
  static let _overriddenOptions = ["--cycles", "--mode"]
  /// Flags that we override in child processes.
  static let _overriddenFlags = ["--cycle-process"]

  /// Returns the command-line arguments for a child process that runs a
  /// single cycle in `mode`, given the arguments of the parent process
  /// (not including the executable path).
  static func childArguments(
    _ arguments: [String],
    mode: _Document.Mode
  ) -> [String] {
    var result: [String] = []
    var i = arguments.startIndex
    while i < arguments.endIndex {
      let argument = arguments[i]
      i += 1
      if argument == "--" {
        // Everything after this is a positional argument.
        result.append(contentsOf: arguments[(i - 1)...])
        break
      }
      if _overriddenOptions.contains(argument) {
        i += 1 // Skip the value, too.
        continue
      }
      if _overriddenOptions.contains(where: { argument.hasPrefix($0 + "=") }) {
        continue
      }
      if _overriddenFlags.contains(argument) {
        continue
      }
      result.append(argument)
    }
    // Insert our options before any `--` separator.
    let overrides = ["--cycles", "1", "--mode", mode.rawValue, "--cycle-process"]
    if let separator = result.firstIndex(of: "--") {
      result.insert(contentsOf: overrides, at: separator)
    } else {
      result.append(contentsOf: overrides)
    }
    return result
  }

  /// Run `cycles` cycles (or keep running cycles indefinitely, if nil), each
  /// in a new child process. The first child uses `firstMode`; the rest
  /// append to its results.
  static func run(cycles: Int?, firstMode: _Document.Mode) throws {
    let executable = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let parentArguments = Array(CommandLine.arguments.dropFirst())
    var cycle = 0
    while cycles.map({ cycle < $0 }) ?? true {
      let mode = cycle == 0 ? firstMode : .append
      let arguments = childArguments(parentArguments, mode: mode)
      try _runChild(executable: executable, arguments: arguments)
      cycle += 1
    }
  }

  /// Run the executable at `executable` with `arguments`, passing through
  /// its standard output and error, and wait for it to finish. Throws an
  /// error if it fails to launch or doesn't exit successfully.
  ///
  /// - Precondition: Must be called from synchronous code that isn't running
  ///   inside a Swift concurrency task.
  static func _runChild(executable: String, arguments: [String]) throws {
    #if os(macOS) || os(Linux) || os(Windows)
    // The command-line interface is synchronous, but Subprocess is async, so
    // we start a task and block this thread until it finishes. This is only
    // safe if the task never needs the blocked thread:
    //
    // - Blocking a thread of the cooperative thread pool (i.e., calling this
    //   from async code) could starve the pool, so we check that we aren't
    //   running in a task.
    // - A task that inherits actor isolation (e.g., the main actor's, if
    //   called from top-level code) could be scheduled on the very thread
    //   we're blocking, deadlocking. A detached task never inherits isolation.
    precondition(
      withUnsafeCurrentTask { $0 == nil },
      "Internal error: _runChild must not be called from async code")
    let outcome = Mutex<Result<TerminationStatus, any Swift.Error>?>(nil)
    let done = DispatchSemaphore(value: 0)
    _Concurrency.Task.detached {
      let result: Result<TerminationStatus, any Swift.Error>
      do {
        let execution = try await Subprocess.run(
          .path(.init(executable)),
          arguments: Arguments(arguments),
          output: .currentStandardOutput,
          error: .currentStandardError)
        result = .success(execution.terminationStatus)
      } catch {
        result = .failure(error)
      }
      outcome.withLock { $0 = result }
      done.signal()
    }
    done.wait()
    let status = try outcome.withLock { $0! }.get()
    guard status.isSuccess else {
      throw Benchmark.Error("Benchmark cycle process failed (\(status))")
    }
    #else
    fatalError("Running cycles in separate processes isn't supported on this platform")
    #endif
  }
}
