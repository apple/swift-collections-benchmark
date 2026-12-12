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

/// A grid of dots that gets rendered as text, with each character cell
/// covering a small rectangle of dots.
internal struct _DotCanvas {
  /// The number of character cells in each row.
  let columns: Int
  /// The number of rows of character cells.
  let rows: Int
  /// The number of dots covered by each character cell, horizontally.
  let cellWidth: Int
  /// The number of dots covered by each character cell, vertically.
  let cellHeight: Int

  private var _dots: [Bool]

  init(columns: Int, rows: Int, charset: TextCharset) {
    self.columns = columns
    self.rows = rows
    switch charset {
    case .unicode: (cellWidth, cellHeight) = (2, 4) // Braille patterns
    case .ascii: (cellWidth, cellHeight) = (1, 2) // ' . :
    }
    _dots = Array(repeating: false, count: columns * cellWidth * rows * cellHeight)
  }

  var width: Int { columns * cellWidth }
  var height: Int { rows * cellHeight }

  subscript(x: Int, y: Int) -> Bool {
    get {
      guard x >= 0, x < width, y >= 0, y < height else { return false }
      return _dots[y * width + x]
    }
    set {
      guard x >= 0, x < width, y >= 0, y < height else { return }
      _dots[y * width + x] = newValue
    }
  }

  /// Draw a straight line between two dots (inclusive), using Bresenham's
  /// algorithm.
  mutating func drawLine(from start: (x: Int, y: Int), to end: (x: Int, y: Int)) {
    var (x, y) = start
    let dx = abs(end.x - x), sx = x < end.x ? 1 : -1
    let dy = -abs(end.y - y), sy = y < end.y ? 1 : -1
    var error = dx + dy
    while true {
      self[x, y] = true
      if x == end.x && y == end.y { break }
      let e2 = 2 * error
      if e2 >= dy { error += dy; x += sx }
      if e2 <= dx { error += dx; y += sy }
    }
  }

  /// The dots that are set in the given character cell, as (x, y) offsets
  /// within the cell.
  func dots(column: Int, row: Int) -> [(x: Int, y: Int)] {
    var result: [(x: Int, y: Int)] = []
    for dy in 0 ..< cellHeight {
      for dx in 0 ..< cellWidth {
        if self[column * cellWidth + dx, row * cellHeight + dy] {
          result.append((dx, dy))
        }
      }
    }
    return result
  }

  /// The character depicting the given cell, or nil if the cell is empty.
  func character(column: Int, row: Int) -> Character? {
    let dots = self.dots(column: column, row: row)
    guard !dots.isEmpty else { return nil }
    if cellWidth == 2 && cellHeight == 4 {
      // Braille patterns encode their eight dots in the low byte of
      // U+2800...U+28FF, in this (historical) order.
      let bits: [[UInt32]] = [
        [0x01, 0x08],
        [0x02, 0x10],
        [0x04, 0x20],
        [0x40, 0x80],
      ]
      let pattern = dots.reduce(into: UInt32(0)) { $0 |= bits[$1.y][$1.x] }
      return Character(Unicode.Scalar(0x2800 + pattern)!)
    }
    let top = dots.contains { $0.y == 0 }
    let bottom = dots.contains { $0.y == 1 }
    return top && bottom ? ":" : top ? "'" : "."
  }
}

/// A text chart showing the speedup factor (before/after) of a benchmark
/// task at each measured input size, on log-log scales, with a reference
/// line at 1× (no change).
///
/// If the points carry significance information (i.e., whether each change
/// exceeds the noise at its size), the chart distinguishes significant
/// changes: only those are colored green or red (changes within the noise
/// are dimmed), and a row of markers below the plot shows which sizes got
/// significantly faster (▲) or slower (▼), so that this is visible without
/// colors too.
internal struct _SpeedupTextChart {
  struct Point {
    var size: Size
    /// The speedup factor. Values above 1 mean the second set of results
    /// was faster.
    var speedup: Double
    /// Whether the change exceeds the noise at this size, if known.
    var isSignificant: Bool?
  }

  /// The data points, sorted by size.
  var points: [Point]

  /// The total width of the chart in characters, including the vertical
  /// axis and its labels (but not the indentation). The default fits in an
  /// 80-column terminal even with some indentation, while leaving enough
  /// room to label every other power of two on the horizontal axis for
  /// sizes between 1 and 1M.
  var width: Int = 76
  /// The number of character rows in the plot area.
  var height: Int = 12

  init(points: [Point], width: Int = 76, height: Int = 12) {
    self.points = points
      .filter { $0.speedup.isFinite && $0.speedup > 0 }
      .sorted { $0.size < $1.size }
    self.width = width
    self.height = height
  }

  init(points: [(size: Size, speedup: Double)], width: Int = 76, height: Int = 12) {
    self.init(
      points: points.map { Point(size: $0.size, speedup: $0.speedup) },
      width: width,
      height: height)
  }

  /// True if the points carry significance information.
  var hasSignificance: Bool {
    points.contains { $0.isSignificant != nil }
  }

  func render(charset: TextCharset, colors: Bool, indent: String = "") -> String {
    guard !points.isEmpty else { return indent + "(no data)\n" }
    let rows = Swift.max(height, 3)
    let cellHeight = _DotCanvas(columns: 1, rows: 1, charset: charset).cellHeight
    let dotHeight = rows * cellHeight

    // Vertical scale: log10 of the speedup, always including 1× (no change),
    // and spanning at least a factor of 1.5 so that noise doesn't get blown
    // up to fill the entire chart.
    let ys = points.map { log10($0.speedup) }
    var yMin = Swift.min(ys.min()!, 0)
    var yMax = Swift.max(ys.max()!, 0)
    let minimumSpan = log10(1.5)
    if yMax - yMin < minimumSpan {
      let padding = (minimumSpan - (yMax - yMin)) / 2
      yMin -= padding
      yMax += padding
    }
    let margin = (yMax - yMin) * 0.04
    yMin -= margin
    yMax += margin
    func dotY(_ y: Double) -> Int {
      Int(((yMax - y) / (yMax - yMin) * Double(dotHeight - 1)).rounded())
    }
    let baselineDot = dotY(0)
    let baselineRow = baselineDot / cellHeight

    // Vertical axis labels: pick "nice" factors (1, 2, 5 × 10^n), preferring
    // 1× and powers of ten, keeping labeled rows at least two rows apart.
    var yLabels: [Int: String] = [:]
    // (These loops are spelled out to keep the type checker happy.)
    let mantissas: [(value: Double, priority: Int)] = [(1, 1), (5, 2), (2, 3)]
    var candidates: [(value: Double, priority: Int)] = []
    for exponent in -6 ... 6 {
      let scale: Double = pow(10, Double(exponent))
      for mantissa in mantissas {
        let value: Double = mantissa.value * scale
        let y: Double = log10(value)
        guard y >= yMin, y <= yMax else { continue }
        let isOne = (exponent == 0 && mantissa.value == 1)
        candidates.append((value, isOne ? 0 : mantissa.priority))
      }
    }
    candidates.sort { $0.priority < $1.priority }
    for (value, _) in candidates {
      let row = dotY(log10(value)) / cellHeight
      guard yLabels.keys.allSatisfy({ abs($0 - row) >= 2 }) else { continue }
      yLabels[row] = Self.factorLabel(value, charset: charset)
    }
    // If that left the chart with too few labels to read magnitudes from,
    // also label the extreme data values (rounded to two digits).
    if yLabels.count < 3 {
      for y in [ys.max()!, ys.min()!] where y != 0 {
        let value = Double(String(format: "%.2g", pow(10, y)))!
        let row = dotY(y) / cellHeight
        guard yLabels.keys.allSatisfy({ abs($0 - row) >= 2 }) else { continue }
        yLabels[row] = Self.factorLabel(value, charset: charset)
      }
    }
    // As a last resort, label the top and bottom rows with the bounds of
    // the vertical axis, so that the scale can always be read.
    if yLabels.count < 2 {
      for (row, y) in [(0, yMax), (rows - 1, yMin)] {
        let value = Double(String(format: "%.2g", pow(10, y)))!
        guard yLabels.keys.allSatisfy({ abs($0 - row) >= 2 }) else { continue }
        yLabels[row] = Self.factorLabel(value, charset: charset)
      }
    }
    let labelWidth = yLabels.values.map { $0.count }.max() ?? 0

    // The plot area gets whatever is left after the labels and the axis.
    let columns = Swift.max(width - labelWidth - 2, 8)
    var canvas = _DotCanvas(columns: columns, rows: rows, charset: charset)

    // Horizontal scale: log2 of the input size.
    var xMin = log2(Double(points.first!.size.rawValue))
    var xMax = log2(Double(points.last!.size.rawValue))
    if xMax - xMin < 1 { xMin -= 0.5; xMax += 0.5 }
    func dotX(_ x: Double) -> Int {
      Int(((x - xMin) / (xMax - xMin) * Double(canvas.width - 1)).rounded())
    }

    // Plot the curve.
    var dots: [(x: Int, y: Int)] = []
    for point in points {
      let x: Double = log2(Double(point.size.rawValue))
      let y: Double = log10(point.speedup)
      dots.append((x: dotX(x), y: dotY(y)))
    }
    if dots.count == 1 {
      canvas[dots[0].x, dots[0].y] = true
    }
    for (a, b) in zip(dots, dots.dropFirst()) {
      canvas.drawLine(from: a, to: b)
    }

    // The character column of each point, and (if we know which changes are
    // significant) the nearest point to each column, which decides whether
    // to color the curve there.
    let pointColumns = dots.map { $0.x / canvas.cellWidth }
    let showSignificance = hasSignificance
    var nearestPoint: [Int] = []
    if showSignificance {
      nearestPoint = (0 ..< columns).map { column in
        let center = column * canvas.cellWidth + canvas.cellWidth / 2
        return dots.indices.min {
          abs(dots[$0].x - center) < abs(dots[$1].x - center)
        }!
      }
    }

    // Horizontal axis ticks: powers of two, thinned out so that labels
    // (up to four characters wide) don't collide.
    let columnsPerDoubling = Double(columns) / (xMax - xMin)
    let step = [1, 2, 3, 4, 5, 10].first { Double($0) * columnsPerDoubling >= 6 } ?? 20
    var xTicks: [(column: Int, label: String)] = []
    let kMin = Swift.max(Int(xMin.rounded(.up)), 0)
    let kMax = Swift.min(Int(xMax.rounded(.down)), 61)
    if kMin <= kMax {
      for k in kMin ... kMax where k % step == 0 {
        let column = dotX(Double(k)) / canvas.cellWidth
        xTicks.append((column, Size(1 << k).description))
      }
    }

    let unicode = (charset == .unicode)
    var result = ""
    for row in 0 ..< rows {
      var line = indent
      let label = yLabels[row] ?? ""
      line += String(repeating: " ", count: labelWidth - label.count) + label + " "
      if yLabels[row] != nil {
        line += row == baselineRow ? (unicode ? "┼" : "+") : (unicode ? "┤" : "+")
      } else {
        line += unicode ? "│" : "|"
      }
      var currentStyle: _TextStyle? = nil
      var cells = ""
      for column in 0 ..< columns {
        var style: _TextStyle? = nil
        let character: Character
        if let c = canvas.character(column: column, row: row) {
          character = c
          if colors {
            // Color dots above the baseline green, and below it red. If we
            // know which changes are significant, dim the parts of the curve
            // that are within the noise instead.
            let cellDots = canvas.dots(column: column, row: row)
              .map { row * canvas.cellHeight + $0.y }
            let above = cellDots.filter { $0 < baselineDot }.count
            let below = cellDots.filter { $0 > baselineDot }.count
            if showSignificance, points[nearestPoint[column]].isSignificant != true {
              style = .dim
            } else {
              style = above > below ? .green : below > above ? .red : nil
            }
          }
        } else if row == baselineRow {
          character = unicode ? "┄" : "-"
        } else {
          character = " "
        }
        if colors, style != currentStyle {
          if currentStyle != nil { cells += _TextStyle._reset }
          if let style { cells += style._escapeCode }
          currentStyle = style
        }
        cells.append(character)
      }
      if currentStyle != nil { cells += _TextStyle._reset }
      line += cells
      // Trim trailing whitespace (but not inside escape sequences).
      while line.last == " " { line.removeLast() }
      result += line + "\n"
    }

    // Significance markers: a row showing which sizes got significantly
    // faster or slower, aligned with the plot.
    let fasterMark: Character = unicode ? "▲" : "^"
    let slowerMark: Character = unicode ? "▼" : "v"
    if showSignificance {
      // For each column, the largest significant change (as a log factor).
      var strongest: [Double?] = Array(repeating: nil, count: columns)
      for (i, point) in points.enumerated()
      where point.isSignificant == true && point.speedup != 1 {
        let column = pointColumns[i]
        guard column < columns else { continue }
        let y = log10(point.speedup)
        if abs(y) > abs(strongest[column] ?? 0) { strongest[column] = y }
      }
      var line = indent + String(repeating: " ", count: labelWidth + 2)
      if strongest.allSatisfy({ $0 == nil }) {
        line += "(no size changed beyond the noise)"
      } else {
        var currentStyle: _TextStyle? = nil
        for y in strongest {
          let style: _TextStyle? = y == nil ? nil : y! > 0 ? .green : .red
          if colors, style != currentStyle {
            if currentStyle != nil { line += _TextStyle._reset }
            if let style { line += style._escapeCode }
            currentStyle = style
          }
          line.append(y == nil ? " " : y! > 0 ? fasterMark : slowerMark)
        }
        if currentStyle != nil { line += _TextStyle._reset }
      }
      while line.last == " " { line.removeLast() }
      result += line + "\n"
    }

    // Horizontal axis.
    var axis = Array(repeating: unicode ? "─" : "-", count: columns)
    for tick in xTicks where tick.column < columns {
      axis[tick.column] = unicode ? "┬" : "+"
    }
    result += indent + String(repeating: " ", count: labelWidth + 1)
    result += (unicode ? "└" : "+") + axis.joined() + "\n"

    var labels = Array(repeating: Character(" "), count: labelWidth + 2 + columns)
    var nextFree = 0
    for tick in xTicks {
      // Center labels on their ticks, but keep them within the chart.
      var start = labelWidth + 2 + tick.column - (tick.label.count - 1) / 2
      start = Swift.min(Swift.max(start, 0), labels.count - tick.label.count)
      guard start >= nextFree else { continue }
      for (i, c) in tick.label.enumerated() { labels[start + i] = c }
      nextFree = start + tick.label.count + 1
    }
    var labelLine = String(labels)
    while labelLine.last == " " { labelLine.removeLast() }
    result += indent + labelLine + "\n"

    if showSignificance {
      result += indent + "\(fasterMark)/\(slowerMark): faster/slower by more than the noise at that size"
      result += colors ? "; dimmed: within noise\n" : "\n"
    }
    return result
  }

  /// Format an axis label for a speedup factor, e.g. "1×", "0.5×", "20×",
  /// "10k×".
  static func factorLabel(_ value: Double, charset: TextCharset) -> String {
    let times = charset == .unicode ? "×" : "x"
    if value >= 1_000_000 { return String(format: "%gM", value / 1_000_000) + times }
    if value >= 10_000 { return String(format: "%gk", value / 1000) + times }
    return String(format: "%g", value) + times
  }
}
