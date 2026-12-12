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

import XCTest
@testable import CollectionsBenchmark

final class CompareScoreTests: XCTestCase {
  typealias Score = _BenchmarkCLI.Results.Compare.Score

  /// Returns a pair of task results where the time at each given size
  /// changes by the corresponding speedup factor.
  func results(speedups: [Int: Double]) -> (TaskResults, TaskResults) {
    var before = TaskResults(id: TaskID(title: "task"))
    var after = TaskResults(id: TaskID(title: "task"))
    for (size, speedup) in speedups {
      let time = 1e-6 * Double(size)
      before.add(size: Size(size), time: .seconds(time))
      after.add(size: Size(size), time: .seconds(time / speedup))
    }
    return (before, after)
  }

  func testGeometricMean() throws {
    let (before, after) = results(speedups: [1: 2, 2: 8])
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.overall, 4, accuracy: 1e-9)
    XCTAssertEqual(score.score, 4, accuracy: 1e-9)
    XCTAssertEqual(score.result, "faster")
    XCTAssertEqual(score.sizeCount, 2)
    XCTAssertEqual(score.fasterCount, 2)
    XCTAssertEqual(score.slowerCount, 0)
    XCTAssertEqual(try XCTUnwrap(score.maxSpeedup), 8, accuracy: 1e-9)
    XCTAssertNil(score.maxSlowdown)
    XCTAssertEqual(score.overallDescription(), "4.00× faster")
    XCTAssertEqual(score.fasterDescription(), "2 of 2, up to 8.00×")
    XCTAssertEqual(score.slowerDescription(), "none")
  }

  func testSymmetricChangesCancelOut() throws {
    let (before, after) = results(speedups: [1: 2, 2: 0.5])
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.overall, 1, accuracy: 1e-9)
    XCTAssertEqual(score.score, 1, accuracy: 1e-9)
    XCTAssertEqual(score.fasterCount, 1)
    XCTAssertEqual(score.slowerCount, 1)
    XCTAssertEqual(try XCTUnwrap(score.maxSlowdown), 2, accuracy: 1e-9)
  }

  func testSlowdown() throws {
    let (before, after) = results(speedups: [1: 0.8, 2: 0.8, 4: 0.8])
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.overall, 0.8, accuracy: 1e-9)
    XCTAssertEqual(score.score, 1.25, accuracy: 1e-9)
    XCTAssertEqual(score.result, "slower")
    XCTAssertEqual(score.overallDescription(), "1.25× slower")
    XCTAssertEqual(score.fasterDescription(), "none")
    XCTAssertEqual(score.slowerDescription(), "3 of 3, up to 1.25×")
  }

  func testOutlierDoesNotDominate() throws {
    // An arithmetic mean would report this as ~250× faster.
    let (before, after) = results(speedups: [1: 1, 2: 1, 4: 1, 8: 1000])
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.overall, Foundation.pow(1000, 0.25), accuracy: 1e-9)
  }

  func testNoOverlap() {
    var before = TaskResults(id: TaskID(title: "task"))
    var after = TaskResults(id: TaskID(title: "task"))
    before.add(size: 1, time: .seconds(1))
    after.add(size: 2, time: .seconds(1))
    XCTAssertNil(Score(before: before, after: after))
  }

  func testFactorFormatting() {
    XCTAssertEqual(Score.factor(1.2345), "1.23×")
    XCTAssertEqual(Score.factor(12.345), "12.3×")
    XCTAssertEqual(Score.factor(123.45), "123×")
    XCTAssertEqual(Score.factor(1.2345, .ascii), "1.23x")
    XCTAssertEqual(_BenchmarkCLI.Results.Compare.changeDescription(forSpeedup: 0.5, .ascii), "2.00x slower")
  }

  /// Returns task results with the given measurements (in nanoseconds) at
  /// size 1.
  func results(nanoseconds: [Double]) -> TaskResults {
    var results = TaskResults(id: TaskID(title: "task"))
    for ns in nanoseconds {
      results.add(size: 1, time: .seconds(ns * 1e-9))
    }
    return results
  }

  func testNoiseEstimate() {
    func noise(_ ns: [Double]) -> Double {
      Score.noise(of: results(nanoseconds: ns)[Size(1)])
    }
    XCTAssertEqual(noise([10]), 0)
    XCTAssertEqual(noise([10, 10, 10]), 0, accuracy: 1e-9)
    // Median over minimum, independent of order.
    XCTAssertEqual(noise([30, 10, 20]), Foundation.log(2), accuracy: 1e-9)
    // Even counts use the mean of the two middle values.
    XCTAssertEqual(noise([10, 20, 40, 1000]), Foundation.log(3), accuracy: 1e-9)
  }

  func testChangeWithinNoiseIsNotCounted() throws {
    // Each side has a noise estimate of log(1.2), so the threshold is 1.44×.
    let before = results(nanoseconds: [100, 120, 130])
    let after = results(nanoseconds: [130, 156, 170])  // 1.3× slower
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.overall, 100.0 / 130, accuracy: 1e-9)
    XCTAssertEqual(score.slowerCount, 0)
    XCTAssertNil(score.maxSlowdown)
    XCTAssertEqual(score.slowerDescription(), "none")

    let c = try XCTUnwrap(
      Score.comparisons(before, after, sizeCutoff: 1.05).first)
    XCTAssertEqual(c.threshold, 1.44, accuracy: 1e-9)
    XCTAssertFalse(c.isSignificant)
  }

  func testChangeBeyondNoiseIsCounted() throws {
    let before = results(nanoseconds: [100, 120, 130])
    let after = results(nanoseconds: [150, 180, 200])  // 1.5× slower
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.slowerCount, 1)
    XCTAssertEqual(try XCTUnwrap(score.maxSlowdown), 1.5, accuracy: 1e-9)
  }

  func testSizeCutoff() throws {
    // Without noise estimates (a single cycle), only the cutoff applies.
    let (before, after) = results(speedups: [1: 1.03, 2: 1.10])
    let score = try XCTUnwrap(Score(before: before, after: after))
    XCTAssertEqual(score.fasterCount, 1)
    XCTAssertEqual(try XCTUnwrap(score.maxSpeedup), 1.10, accuracy: 1e-9)

    let all = try XCTUnwrap(Score(before: before, after: after, sizeCutoff: 0))
    XCTAssertEqual(all.fasterCount, 2)
  }
}
