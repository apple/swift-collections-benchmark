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

final class TaskMeasurementTests: XCTestCase {
  /// Measures a trivial task and returns the number of times its body ran.
  func runCount(
    nested: Bool,
    iterations: Int,
    minDuration: Time,
    maxDuration: Time? = nil
  ) -> (runs: Int, wallClock: Time) {
    var options = Benchmark.Options()
    options.iterations = iterations
    options.minimumDuration = minDuration
    options.maximumDuration = maxDuration

    var runs = 0
    let task = Task<Int>("test") { input in
      return { timer in
        runs += 1
        if nested {
          timer.measure { blackHole(input) }
        } else {
          blackHole(input)
        }
      }
    }
    let start = Tick.now
    let result = task.measure(size: Size(1), input: 1, options: options)
    let wallClock = Time.since(start)
    XCTAssertNotNil(result)
    return (runs, wallClock)
  }

  func testNestedMeasurementHonorsMinimumDuration() {
    let minDuration = Time.seconds(0.05)
    let (runs, wallClock) = runCount(
      nested: true, iterations: 3, minDuration: minDuration)
    XCTAssertGreaterThanOrEqual(wallClock, minDuration)
    // A trivial task should run far more than `iterations` times within 50ms.
    XCTAssertGreaterThan(runs, 100)
  }

  func testNestedMeasurementHonorsIterations() {
    let (runs, _) = runCount(nested: true, iterations: 7, minDuration: .zero)
    XCTAssertEqual(runs, 7)
  }

  func testNestedMeasurementHonorsMaximumDuration() {
    let (_, wallClock) = runCount(
      nested: true,
      iterations: Int.max,
      minDuration: .seconds(10),
      maxDuration: .seconds(0.05))
    XCTAssertLessThan(wallClock, .seconds(5))
  }

  func testDirectAndNestedIterationCountsAgree() {
    let (direct, _) = runCount(nested: false, iterations: 5, minDuration: .zero)
    let (nested, _) = runCount(nested: true, iterations: 5, minDuration: .zero)
    XCTAssertEqual(direct, nested)
  }

  func testNestedMeasurementIsNotQuantizedToClockResolution() {
    // A nested measurement of a trivial closure used to report at least one
    // full clock tick (~42ns on Apple silicon) due to quantization, plus the
    // overhead of reading the clock. Batch averaging and overhead
    // compensation should bring it close to zero. (The bound is deliberately
    // loose to keep this test robust on noisy machines.)
    var options = Benchmark.Options()
    options.minimumDuration = .seconds(0.05)
    let task = Task<Int>("empty") { input in
      return { timer in timer.measure { blackHole(input) } }
    }
    let result = task.measure(size: Size(1), input: 1, options: options)
    XCTAssertNotNil(result)
    XCTAssertGreaterThan(result!, .zero)
    XCTAssertLessThan(result!, Time.seconds(10e-9))
  }
}
