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

import XCTest
@testable import CollectionsBenchmark

final class CycleProcessesTests: XCTestCase {
  func child(_ arguments: [String], _ mode: _Document.Mode = .append) -> [String] {
    _CycleProcesses.childArguments(arguments, mode: mode)
  }

  func testOverridesCyclesAndMode() {
    XCTAssertEqual(
      child(["run", "out.json", "--cycles", "5", "--mode", "replace-all", "--tasks", "a"],
            .replaceAll),
      ["run", "out.json", "--tasks", "a",
       "--cycles", "1", "--mode", "replace-all", "--cycle-process"])
  }

  func testLaterChildrenAppend() {
    XCTAssertEqual(
      child(["run", "out.json", "--cycles", "5", "--mode", "replace-all"], .append),
      ["run", "out.json", "--cycles", "1", "--mode", "append", "--cycle-process"])
  }

  func testEqualsForms() {
    XCTAssertEqual(
      child(["run", "--cycles=3", "out.json", "--mode=replace"]),
      ["run", "out.json", "--cycles", "1", "--mode", "append", "--cycle-process"])
  }

  func testUnlimitedCyclesAndExistingFlag() {
    XCTAssertEqual(
      child(["library", "run", "out.json", "--library", "lib.json", "--cycle-process"]),
      ["library", "run", "out.json", "--library", "lib.json",
       "--cycles", "1", "--mode", "append", "--cycle-process"])
  }

  func testLeavesOtherOptionsAlone() {
    XCTAssertEqual(
      child(["run", "out.json", "--min-duration", "20ms", "--input-pool", "1",
             "--no-isolate-cycles", "--label", "cycles"]),
      ["run", "out.json", "--min-duration", "20ms", "--input-pool", "1",
       "--no-isolate-cycles", "--label", "cycles",
       "--cycles", "1", "--mode", "append", "--cycle-process"])
  }

  func testSeparator() {
    XCTAssertEqual(
      child(["run", "--cycles", "3", "--", "--cycles"]),
      ["run", "--cycles", "1", "--mode", "append", "--cycle-process", "--", "--cycles"])
  }
}
