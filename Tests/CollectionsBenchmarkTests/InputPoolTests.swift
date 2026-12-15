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

final class InputPoolTests: XCTestCase {
  func testInputPoolOption() throws {
    func parse(_ s: String) throws -> Int? { try Benchmark.Options._parseInputPoolSize(s) }
    XCTAssertNil(try parse("auto"))
    XCTAssertNil(try parse("AUTO"))
    XCTAssertEqual(try parse("1"), 1)
    XCTAssertEqual(try parse("64"), 64)
    XCTAssertThrowsError(try parse("0"))
    XCTAssertThrowsError(try parse("-3"))
    XCTAssertThrowsError(try parse("many"))
    XCTAssertNil(Benchmark.Options().inputPoolSize)
  }

  func testAutomaticInputPoolSize() {
    func pool(_ size: Int) -> Int { Benchmark._automaticInputPoolSize(for: Size(size)) }
    XCTAssertEqual(pool(0), 512)
    XCTAssertEqual(pool(1), 512)
    XCTAssertEqual(pool(512), 512)
    XCTAssertEqual(pool(1024), 256)
    XCTAssertEqual(pool(4096), 64)
    XCTAssertEqual(pool(16384), 16)
    XCTAssertEqual(pool(262144), 1)
    XCTAssertEqual(pool(1 << 20), 1)
  }

  func testRotatesThroughAllInputs() throws {
    var prepared: [Int] = []
    var runs: [Int: Int] = [:]
    let task = Task<Int>("t") { input in
      prepared.append(input)
      return { _ in runs[input, default: 0] += 1 }
    }
    var options = Benchmark.Options()
    options.minimumDuration = .seconds(0.01)
    let result = task._measure(size: 1, inputs: [10, 20, 30], options: options)
    XCTAssertNotNil(result)
    XCTAssertEqual(prepared, [10, 20, 30])
    XCTAssertEqual(Set(runs.keys), [10, 20, 30])
    // Rotation spreads runs evenly across instances.
    let counts = runs.values
    XCTAssertLessThanOrEqual(counts.max()! - counts.min()!, 1, "\(runs)")
  }

  func testRotatesNestedMeasurements() throws {
    var runs: [Int: Int] = [:]
    let task = Task<Int>("t") { input in
      return { timer in timer.measure { runs[input, default: 0] += 1 } }
    }
    var options = Benchmark.Options()
    options.minimumDuration = .seconds(0.01)
    XCTAssertNotNil(task._measure(size: 1, inputs: [1, 2, 3, 4], options: options))
    XCTAssertEqual(Set(runs.keys), [1, 2, 3, 4])
  }

  func testSetupBudget() {
    // With no time budget for setup, only the first instance is prepared.
    var prepared = 0
    let task = Task<Int>("t") { _ in
      prepared += 1
      return { _ in }
    }
    var options = Benchmark.Options()
    options.minimumDuration = .zero
    XCTAssertNotNil(task._measure(size: 1, inputs: Array(0 ..< 10), options: options))
    XCTAssertEqual(prepared, 1)
  }

  func testSkippedSize() {
    let task = Task<Int>("t") { input in input == 2 ? nil : { _ in } }
    XCTAssertNil(task._measure(size: 1, inputs: [1, 2, 3], options: Benchmark.Options()))
  }

  func testSingleInputMeasureIsUnchanged() {
    var runs = 0
    let task = Task<Int>("t") { _ in { _ in runs += 1 } }
    XCTAssertNotNil(task.measure(size: 1, input: 0, options: Benchmark.Options()))
    XCTAssertGreaterThan(runs, 0)
  }
}
