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

final class ChartSignificanceTests: XCTestCase {
  let sizes = [1, 16, 256, 4096]

  func chart() -> Chart {
    var results = BenchmarkResults()
    for (label, factor) in [("before", 1.0), ("after", 0.5)] {
      var task = TaskResults(id: TaskID(label: label, title: "task"))
      for size in sizes {
        task.add(size: Size(size), time: .seconds(1e-6 * Double(size) * factor))
      }
      results.add(task)
    }
    return Chart(
      taskIDs: results.alltaskIDs(), in: results, options: Chart.Options())
  }

  func draw(_ chart: Chart) -> Graphics {
    chart.draw(
      bounds: Rectangle(x: 0, y: 0, width: 800, height: 400),
      theme: .light,
      renderer: DefaultRenderer())
  }

  /// Returns all elements of `elements`, including those in groups.
  func flatten(_ elements: [Graphics.Element]) -> [Graphics.Element] {
    elements.flatMap { element -> [Graphics.Element] in
      if case let .group(clippingRect: _, children) = element {
        return flatten(children)
      }
      return [element]
    }
  }

  /// The polylines drawn with a stroke, with their stroke colors.
  func strokedLines(_ elements: [Graphics.Element]) -> [(color: Color, points: [Point])] {
    flatten(elements).compactMap { element in
      guard
        case let .shape(shape) = element,
        shape.fill == nil,
        let stroke = shape.stroke,
        case let .lines(points) = shape.path
      else { return nil }
      return (stroke.color, points)
    }
  }

  func captions(_ graphics: Graphics) -> [String] {
    flatten(graphics.elements).compactMap { element in
      guard case let .text(text) = element else { return nil }
      return text.string
    }
  }

  func testAddCurveSplitsAtMidpoints() {
    let stroke = Stroke(width: 1, color: .black)
    let faded = Stroke(width: 1, color: Color.black.withAlphaFactor(Chart._fadedAlpha))
    let points = (0 ..< 4).map { Point(x: Double($0) * 10, y: 0) }
    var g = Graphics(bounds: Rectangle(x: 0, y: 0, width: 100, height: 100))
    chart()._addCurve(points, faded: [true, true, false, true], stroke: stroke, in: &g)
    let lines = strokedLines(g.elements)
    let fadedLines = lines.filter { $0.color == faded.color }.map { $0.points }
    let fullLines = lines.filter { $0.color == stroke.color }.map { $0.points }
    // Faded from the start to halfway between points 1 and 2, and from
    // halfway between points 2 and 3 to the end; full strength in between.
    XCTAssertEqual(fadedLines, [
      [Point(x: 0, y: 0), Point(x: 10, y: 0), Point(x: 15, y: 0)],
      [Point(x: 25, y: 0), Point(x: 30, y: 0)],
    ])
    XCTAssertEqual(fullLines, [
      [Point(x: 15, y: 0), Point(x: 20, y: 0), Point(x: 25, y: 0)],
    ])
    // Faded runs are drawn first, so full-strength ones end up on top.
    XCTAssertEqual(lines.last?.color, stroke.color)
  }

  func testAddCurveWithoutFading() {
    let stroke = Stroke(width: 1, color: .black)
    let points = (0 ..< 4).map { Point(x: Double($0) * 10, y: 0) }
    var g = Graphics(bounds: Rectangle(x: 0, y: 0, width: 100, height: 100))
    chart()._addCurve(points, faded: [false, false, false, false], stroke: stroke, in: &g)
    let lines = strokedLines(g.elements)
    XCTAssertEqual(lines.count, 1)
    XCTAssertEqual(lines.first?.points, points)
  }

  /// The colors that faded curves and hairlines are drawn with.
  var fadedColors: Set<Color> {
    let theme = Theme.light
    var colors: Set<Color> = [theme.hairlines.color.withAlphaFactor(Chart._fadedAlpha)]
    for i in 0 ..< 2 {
      colors.insert(theme._themeForCurve(index: i, of: 2).stroke.color
        .withAlphaFactor(Chart._fadedAlpha))
    }
    return colors
  }

  func testNoFadingWithoutSignificance() {
    let g = draw(chart())
    let colors = Set(strokedLines(g.elements).map { $0.color })
    XCTAssertTrue(colors.isDisjoint(with: fadedColors))
    XCTAssertFalse(captions(g).contains { $0.contains("noise") })
  }

  func testFadingInsignificantSizes() {
    var c = chart()
    c._significance = Chart._Significance(
      compared: Set(sizes.map { Size($0) }),
      significant: [Size(4096)],
      caption: "faded: no change beyond the noise")
    let g = draw(c)
    let colors = Set(strokedLines(g.elements).map { $0.color })
    // Both curves and their hairlines are faded somewhere...
    XCTAssertEqual(colors.intersection(fadedColors), fadedColors)
    // ...and drawn at full strength somewhere else.
    let theme = Theme.light
    XCTAssertTrue(colors.contains(theme._themeForCurve(index: 0, of: 2).stroke.color))
    XCTAssertTrue(colors.contains(theme._themeForCurve(index: 1, of: 2).stroke.color))
    XCTAssertTrue(captions(g).contains {
      $0.hasSuffix("; faded: no change beyond the noise") })
  }

  func testFadingRuns() {
    let runs = Chart._fadingRuns(
      xs: [10, 20, 40, 80],
      faded: [true, true, false, true],
      minX: 0, maxX: 100)
    XCTAssertEqual(runs.map { $0.faded }, [true, false, true])
    XCTAssertEqual(runs.map { $0.minX }, [0, 30, 60])
    XCTAssertEqual(runs.map { $0.maxX }, [30, 60, 100])
  }

  /// The fill colors of filled polygons, including those in nested groups.
  func fills(_ graphics: Graphics) -> Set<Color> {
    Set(flatten(graphics.elements).compactMap { element in
      guard case let .shape(shape) = element, case .lines = shape.path else { return nil }
      return shape.fill
    })
  }

  func testBandsFadeWithCurves() {
    let theme = Theme.light
    let bandColors = (0 ..< 2).map { theme._colorForBand(index: $0, of: 2) }
    let fadedBandColors = Set(bandColors.map { $0.withAlphaFactor(Chart._fadedAlpha) })

    XCTAssertTrue(fills(draw(chart())).isDisjoint(with: fadedBandColors))

    var c = chart()
    c._significance = Chart._Significance(
      compared: Set(sizes.map { Size($0) }),
      significant: [Size(4096)],
      caption: "")
    let colors = fills(draw(c))
    XCTAssertEqual(colors.intersection(fadedBandColors), fadedBandColors)
    XCTAssertTrue(colors.isSuperset(of: bandColors))
  }

  func testSizesThatWereNotComparedAreNotFaded() {
    let significance = Chart._Significance(
      compared: [Size(1), Size(16)], significant: [Size(16)], caption: "")
    XCTAssertTrue(significance.isFaded(Size(1)))
    XCTAssertFalse(significance.isFaded(Size(16)))
    XCTAssertFalse(significance.isFaded(Size(256)))
  }
}
