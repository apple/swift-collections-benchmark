//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Collections open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

import Foundation
import ArgumentParser

#if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import Darwin
#elseif os(Linux) || os(FreeBSD) || os(OpenBSD)
// The C library module depends on the toolchain, not just the OS
// (e.g., the static Linux SDK uses Musl).
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#elseif os(Android)
import Android
#elseif os(Windows)
import ucrt
#endif

/// When to use ANSI escape sequences to color terminal output.
internal enum ColorMode: String, CaseIterable, Sendable, ExpressibleByArgument {
  /// Use colors if the output is a terminal that supports them.
  case auto
  /// Always use colors.
  case always
  /// Never use colors.
  case never
}

extension ColorMode {
  /// Returns true if colored output should be written to the given file
  /// descriptor (standard output by default).
  internal func isEnabled(
    fileDescriptor: Int32 = 1,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    switch self {
    case .always: return true
    case .never: return false
    case .auto:
      return Self._autoDetect(
        isTerminal: _isTerminal(fileDescriptor),
        environment: environment)
    }
  }

  /// The automatic color detection logic: use colors only if the output is
  /// a terminal, the terminal type is known to be capable of displaying
  /// them, and the user hasn't opted out by setting `NO_COLOR`
  /// (see https://no-color.org).
  internal static func _autoDetect(
    isTerminal: Bool,
    environment: [String: String]
  ) -> Bool {
    guard isTerminal else { return false }
    if let noColor = environment["NO_COLOR"], !noColor.isEmpty { return false }
    guard let term = environment["TERM"], !term.isEmpty, term != "dumb" else {
      return false
    }
    return true
  }
}

/// The set of characters to use in text output.
internal enum TextCharset: String, CaseIterable, Sendable, ExpressibleByArgument {
  /// Unicode characters: `×` and `µ` in values, and box drawing and Braille
  /// characters in text charts.
  case unicode
  /// Plain ASCII characters only.
  case ascii
}

extension TextCharset {
  /// The multiplication sign used in factors like "2×".
  internal var times: String {
    self == .unicode ? "×" : "x"
  }

  /// A human-readable description of a time value, such as "1.5µs"
  /// (or "1.5us" in ASCII).
  internal func text(_ time: Time) -> String {
    let result = time.description
    guard self == .ascii else { return result }
    return result.replacingOccurrences(of: "µ", with: "u")
  }
}

/// Returns true if the given file descriptor refers to a terminal.
internal func _isTerminal(_ fileDescriptor: Int32) -> Bool {
#if os(Windows)
  return _isatty(fileDescriptor) != 0
#elseif os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS) || os(Linux) || os(FreeBSD) || os(OpenBSD) || os(Android)
  return isatty(fileDescriptor) != 0
#else
  return false
#endif
}

/// A text style that can be applied to terminal output using ANSI escape
/// sequences.
internal enum _TextStyle: Sendable {
  case bold
  case dim
  case green
  case red

  internal var _escapeCode: String {
    switch self {
    case .bold: return "\u{1B}[1m"
    case .dim: return "\u{1B}[2m"
    case .green: return "\u{1B}[32m"
    case .red: return "\u{1B}[31m"
    }
  }

  internal static var _reset: String { "\u{1B}[0m" }

  /// Wrap `text` in the escape sequences for this style.
  internal func apply(to text: String) -> String {
    _escapeCode + text + Self._reset
  }
}
