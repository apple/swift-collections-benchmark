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

final class ComplexityTests: XCTestCase {
  typealias Analysis = _BenchmarkCLI.Results.Complexity.Analysis
  typealias Model = _BenchmarkCLI.Results.Complexity.Model

  /// The sizes `run` measures by default: 1 to 1M, with a few sizes
  /// between each power of two.
  func defaultSizes(upTo max: Int = 1 << 20) -> [Int] {
    Size.sizes(for: Size(1) ... Size(max), significantDigits: 2).map { $0.rawValue }
  }

  /// Task results whose time at each size is given by `time`, perturbed
  /// by a deterministic pseudo-random factor within `noise` in either
  /// direction (1 means no noise).
  func results(
    sizes: [Int],
    noise: Double = 1,
    _ time: (Double) -> Double
  ) -> TaskResults {
    var results = TaskResults(id: TaskID(title: "task"))
    var state: UInt64 = 0x9E3779B97F4A7C15
    for size in sizes {
      // xorshift64
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let u = Double(state >> 11) / Double(1 << 53) // in 0..<1
      let factor = Foundation.pow(noise, 2 * u - 1)
      results.add(size: Size(size), time: .seconds(time(Double(size)) * factor))
    }
    return results
  }

  func log2(_ n: Double) -> Double { Foundation.log2(Swift.max(n, 2)) }

  func testPureGrowthRates() {
    let cases: [(Model, (Double) -> Double)] = [
      (.constant, { _ in 1e-8 }),
      (.logarithmic, { n in 1e-8 * self.log2(n) }),
      (.linear, { n in 1e-9 * n }),
      (.quasilinear, { n in 1e-9 * n * self.log2(n) }),
      (.quadratic, { n in 1e-12 * n * n }),
      (.cubic, { n in 1e-15 * n * n * n }),
    ]
    for (model, time) in cases {
      let a = Analysis(results(sizes: defaultSizes(), noise: 1.05, time))
      XCTAssertEqual(a.result, .clear, "\(model.name(.ascii))")
      XCTAssertEqual(a.matches.map { $0.model }, [model], "\(model.name(.ascii))")
      XCTAssertFalse(a.isTentative, "\(model.name(.ascii))")
    }
  }

  func testDefaultRangeIsUpperHalf() throws {
    let a = Analysis(results(sizes: defaultSizes()) { n in 1e-9 * n })
    let range = try XCTUnwrap(a.range)
    XCTAssertEqual(range.lowerBound, 1024)
    XCTAssertEqual(range.upperBound, Size(1 << 20))
  }

  func testExplicitRange() throws {
    let a = Analysis(
      results(sizes: defaultSizes()) { n in 1e-9 * n },
      minSize: 16, maxSize: 4096)
    let range = try XCTUnwrap(a.range)
    XCTAssertEqual(range.lowerBound, 16)
    XCTAssertEqual(range.upperBound, 4096)
    XCTAssertEqual(a.result, .clear)
  }

  func testOverheadAtSmallSizes() {
    // A quadratic task with a large linear overhead; the overhead still
    // accounts for 7% of the time at n = 1k.
    let a = Analysis(results(sizes: defaultSizes(upTo: 8192)) { n in
      0.08e-9 * n * n + 6e-9 * n
    })
    XCTAssertEqual(a.result, .clear)
    XCTAssertEqual(a.matches.map { $0.model }, [.quadratic])
    XCTAssertEqual(a.matches.first?.isDirectMatch, false)
    XCTAssertEqual(a.note(.ascii), "after subtracting a lower-order term")
  }

  func testConstantOverheadOverFullRange() {
    // A linear task with a large fixed overhead, analyzed from size 1.
    let a = Analysis(
      results(sizes: defaultSizes(), noise: 1.05) { n in 1e-9 * n + 1e-6 },
      minSize: 1)
    XCTAssertEqual(a.result, .clear)
    XCTAssertEqual(a.matches.map { $0.model }, [.linear])
  }

  func testLowerOrderTermDoesNotHideSlowerGrowth() {
    // Linear data could be fit by a tiny O(n log n) term plus an O(n) term,
    // but the leading term needs to dominate for that to count.
    let a = Analysis(results(sizes: defaultSizes(), noise: 1.05) { n in 1e-9 * n })
    let quasilinear = a.fits.first { $0.model == .quasilinear }
    XCTAssertEqual(quasilinear?.isMatch, false)
  }

  func testBetweenGrowthRates() {
    let a = Analysis(results(sizes: defaultSizes()) { n in 1e-10 * Foundation.pow(n, 1.5) })
    XCTAssertEqual(a.result, .unclear)
    XCTAssertEqual(a.exponent ?? 0, 1.5, accuracy: 1e-6)
    let (below, above) = a.bracket
    XCTAssertEqual(below, .quasilinear)
    XCTAssertEqual(above, .quadratic)
    XCTAssertEqual(a.complexityDescription(.unicode), "O(n log n)–O(n²)?")
    XCTAssertEqual(a.complexityDescription(.ascii), "O(n log n)-O(n^2)?")
  }

  func testAmbiguousOverNarrowRange() {
    // Over a single order of magnitude, O(n) and O(n log n) differ by less
    // than the tolerance.
    let a = Analysis(
      results(sizes: defaultSizes()) { n in 1e-9 * n * self.log2(n) },
      minSize: 100_000)
    XCTAssertEqual(a.result, .ambiguous)
    XCTAssertTrue(a.matches.contains { $0.model == .linear })
    XCTAssertTrue(a.matches.contains { $0.model == .quasilinear })
    XCTAssertEqual(a.complexityDescription(.unicode), "O(n) or O(n log n)")
  }

  func testIrregular() {
    // Times that vary by up to 10× in either direction.
    let a = Analysis(results(sizes: defaultSizes(), noise: 10) { n in 1e-9 * n })
    XCTAssertEqual(a.result, .irregular)
    XCTAssertEqual(a.complexityDescription(.unicode), "?")
  }

  func testCliff() {
    // A task that stops doing work above a certain size.
    let a = Analysis(results(sizes: defaultSizes(upTo: 16384)) { n in
      n <= 8192 ? 1e-10 * n * n : 1e-9
    })
    XCTAssertNotEqual(a.result, .clear)
    XCTAssertNotEqual(a.result, .ambiguous)
  }

  func testTentative() {
    // Quadratic up to 32k, then linear. Lower-order terms can't explain a
    // slope that decreases.
    let a = Analysis(results(sizes: defaultSizes()) { n in
      1e-9 * n * n / (n + 32768)
    })
    XCTAssertEqual(a.result, .unclear)
    XCTAssertTrue(a.isTentative)
    XCTAssertEqual(a.resultDescription(.ascii), "unclear, tentative: between growth rates")
  }

  func testLargeConstantOverhead() {
    // Constant up to 32k, then quadratic: this is a quadratic task with
    // a large fixed cost.
    let a = Analysis(results(sizes: defaultSizes(), noise: 1.05) { n in
      Swift.max(1e-3, 1e-12 * n * n)
    })
    XCTAssertEqual(a.result, .clear)
    XCTAssertEqual(a.matches.map { $0.model }, [.quadratic])
    XCTAssertFalse(a.isTentative)
  }

  func testCurvatureIsNotNoise() {
    // A smoothly bending curve has very little point-to-point noise.
    let a = Analysis(
      results(sizes: defaultSizes()) { n in 1e-9 * n + 1e-6 },
      minSize: 1)
    XCTAssertLessThan(a.noise ?? .infinity, 0.01)
  }

  func testInsufficientSizes() {
    let a = Analysis(results(sizes: [1, 1000, 1_000_000]) { n in 1e-9 * n })
    XCTAssertEqual(a.result, .insufficient)
    XCTAssertEqual(a.note(.ascii), "only 3 sizes")
  }

  func testInsufficientRange() {
    let a = Analysis(
      results(sizes: Array(100 ... 400)) { n in 1e-9 * n },
      minSize: 100)
    XCTAssertEqual(a.result, .insufficient)
    XCTAssertEqual(a.note(.ascii), "size range too narrow")
  }

  func testNoData() {
    let a = Analysis(TaskResults(id: TaskID(title: "task")))
    XCTAssertEqual(a.result, .insufficient)
    XCTAssertEqual(a.note(.ascii), "no data")
    XCTAssertEqual(a.rangeDescription(.ascii), "none")
  }

  func testAmortized() {
    let constant = Analysis(
      results(sizes: defaultSizes()) { _ in 1e-8 }, amortized: true)
    XCTAssertEqual(constant.matches.map { $0.model }, [.inverse])
    let linear = Analysis(
      results(sizes: defaultSizes()) { n in 1e-9 * n }, amortized: true)
    XCTAssertEqual(linear.matches.map { $0.model }, [.constant])
  }

  func testModelNames() {
    let names = Model.amortized.map { $0.name(.unicode) }
    XCTAssertEqual(names, [
      "O(1/n)", "O(log n/n)", "O(1)", "O(log n)", "O(n)", "O(n log n)",
      "O(n²)", "O(n³)",
    ])
    XCTAssertEqual(Model.quadratic.name(.ascii), "O(n^2)")
    XCTAssertEqual(Model.cubic.name(.ascii), "O(n^3)")
  }
}
