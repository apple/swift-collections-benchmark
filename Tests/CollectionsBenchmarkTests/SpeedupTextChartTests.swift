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

final class SpeedupTextChartTests: XCTestCase {
  func chart(_ speedups: [Int: Double]) -> _SpeedupTextChart {
    _SpeedupTextChart(points: speedups.map { (Size($0.key), $0.value) })
  }

  func stripEscapes(_ string: String) -> String {
    string.replacingOccurrences(
      of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
  }

  func testLayout() {
    let c = chart([1: 0.5, 16: 1, 256: 4, 4096: 32])
    let text = c.render(charset: .unicode, colors: false)
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropLast()
    // Plot rows, the horizontal axis, and its labels.
    XCTAssertEqual(lines.count, c.height + 2)
    XCTAssertTrue(text.contains("1× ┼"), text)
    XCTAssertTrue(lines.contains { $0.contains("└") })
    XCTAssertTrue(lines.last!.contains("4k"), text)
    XCTAssertFalse(text.contains("\u{1B}"))
    // Something got plotted.
    XCTAssertTrue(text.unicodeScalars.contains { (0x2801 ... 0x28FF).contains($0.value) })
  }

  func testColorsDontAffectLayout() {
    let c = chart([1: 0.5, 16: 1, 256: 4, 4096: 32])
    let plain = c.render(charset: .unicode, colors: false, indent: "  ")
    let colored = c.render(charset: .unicode, colors: true, indent: "  ")
    XCTAssertTrue(colored.contains("\u{1B}[32m")) // speedups are green
    XCTAssertTrue(colored.contains("\u{1B}[31m")) // slowdowns are red
    XCTAssertEqual(stripEscapes(colored), plain)
  }

  func testASCII() {
    let text = chart([1: 0.5, 16: 1, 256: 4, 4096: 32])
      .render(charset: .ascii, colors: false)
    XCTAssertTrue(text.unicodeScalars.allSatisfy { $0.isASCII }, text)
    XCTAssertTrue(text.contains("1x +"), text)
  }

  func testDegenerateInputs() {
    XCTAssertEqual(
      _SpeedupTextChart(points: [] as [_SpeedupTextChart.Point])
        .render(charset: .unicode, colors: false),
      "(no data)\n")
    // A single point, and points with no change at all, must still render.
    for c in [chart([64: 2]), chart([1: 1, 2: 1, 4: 1])] {
      let text = c.render(charset: .unicode, colors: false)
      XCTAssertEqual(text.split(separator: "\n").count, c.height + 2, text)
      XCTAssertTrue(text.contains("1× ┼"), text)
    }
  }

  func testDimensions() {
    let points: [(size: Size, speedup: Double)] =
      (0 ... 20).map { (Size(1 << $0), pow(1.5, Double($0 - 4))) }
    for (width, height) in [(76, 12), (40, 5), (120, 20)] {
      let c = _SpeedupTextChart(points: points, width: width, height: height)
      for charset in TextCharset.allCases {
        let lines = c.render(charset: charset, colors: false)
          .split(separator: "\n", omittingEmptySubsequences: false).dropLast()
        XCTAssertEqual(lines.count, height + 2)
        XCTAssertTrue(lines.allSatisfy { $0.count <= width }, "\(width)x\(height)")
        // The plot area and axis fill the requested width exactly.
        XCTAssertEqual(lines[lines.count - 2].count, width)
      }
    }
    // The default width labels every other power of two up to 1M.
    let text = _SpeedupTextChart(points: points).render(charset: .unicode, colors: false)
    let labels = text.split(separator: "\n").last!.split(separator: " ")
    XCTAssertEqual(labels, ["1", "4", "16", "64", "256", "1k", "4k", "16k", "64k", "256k", "1M"])
  }

  func testFactorLabels() {
    XCTAssertEqual(_SpeedupTextChart.factorLabel(1, charset: .unicode), "1×")
    XCTAssertEqual(_SpeedupTextChart.factorLabel(0.5, charset: .unicode), "0.5×")
    XCTAssertEqual(_SpeedupTextChart.factorLabel(200, charset: .ascii), "200x")
    XCTAssertEqual(_SpeedupTextChart.factorLabel(20_000, charset: .unicode), "20k×")
    XCTAssertEqual(_SpeedupTextChart.factorLabel(5_000_000, charset: .unicode), "5M×")
  }

  func chart(_ points: [(size: Int, speedup: Double, isSignificant: Bool)]) -> _SpeedupTextChart {
    _SpeedupTextChart(points: points.map {
      _SpeedupTextChart.Point(
        size: Size($0.size), speedup: $0.speedup, isSignificant: $0.isSignificant)
    })
  }

  func lines(_ text: String) -> [Substring] {
    Array(text.split(separator: "\n", omittingEmptySubsequences: false).dropLast())
  }

  func testSignificanceMarkers() {
    let c = chart([
      (1, 0.5, true), (16, 1.02, false), (256, 4, true), (4096, 0.9, false),
    ])
    let lines = lines(c.render(charset: .unicode, colors: false))
    // Plot rows, the marker row, the horizontal axis, its labels, and the
    // legend.
    XCTAssertEqual(lines.count, c.height + 4)
    let markers = lines[c.height]
    // Only significant changes get markers, in the right direction & order.
    XCTAssertEqual(markers.filter { $0 == "▼" }.count, 1, String(markers))
    XCTAssertEqual(markers.filter { $0 == "▲" }.count, 1, String(markers))
    XCTAssertLessThan(markers.firstIndex(of: "▼")!, markers.firstIndex(of: "▲")!)
    XCTAssertTrue(lines[c.height + 1].contains("└"))
    XCTAssertTrue(lines.last!.contains("▲/▼"))
    XCTAssertFalse(lines.last!.contains("dimmed"))
  }

  func testSignificanceMarkersASCII() {
    let c = chart([(1, 0.5, true), (256, 4, true)])
    let text = c.render(charset: .ascii, colors: false)
    XCTAssertTrue(text.unicodeScalars.allSatisfy { $0.isASCII }, text)
    let markers = lines(text)[c.height]
    XCTAssertTrue(markers.contains("v"), text)
    XCTAssertTrue(markers.contains("^"), text)
  }

  func testNoSignificantChanges() {
    let c = chart([(1, 0.9, false), (16, 1.05, false), (256, 1.1, false)])
    let text = c.render(charset: .unicode, colors: false)
    let markers = lines(text)[c.height]
    XCTAssertTrue(markers.contains("(no size changed beyond the noise)"), text)
    XCTAssertFalse(markers.contains("▲") || markers.contains("▼"), text)
  }

  func testInsignificantChangesAreDimmed() {
    let noise = chart([(1, 0.5, false), (16, 1, false), (256, 4, false)])
    let colored = noise.render(charset: .unicode, colors: true)
    XCTAssertTrue(colored.contains("\u{1B}[2m"))   // dimmed
    XCTAssertFalse(colored.contains("\u{1B}[32m")) // not green
    XCTAssertFalse(colored.contains("\u{1B}[31m")) // not red
    XCTAssertTrue(colored.contains("dimmed: within noise"))

    let mixed = chart([(1, 0.5, true), (16, 1, false), (256, 4, true)])
    let text = mixed.render(charset: .unicode, colors: true)
    XCTAssertTrue(text.contains("\u{1B}[32m"))
    XCTAssertTrue(text.contains("\u{1B}[31m"))
    // Colors don't change the layout (apart from the legend).
    XCTAssertEqual(
      stripEscapes(text).replacingOccurrences(of: "; dimmed: within noise", with: ""),
      mixed.render(charset: .unicode, colors: false))
  }
}
