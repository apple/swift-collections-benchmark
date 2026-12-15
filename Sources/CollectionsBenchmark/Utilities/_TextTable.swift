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

/// The output format of tabular data printed by the command line tool.
internal enum TableFormat: String, CaseIterable, Sendable, ExpressibleByArgument {
  /// Human-readable text with aligned columns and abbreviated units.
  case text
  /// Comma-separated values (RFC 4180), with a header row. Times are printed
  /// in seconds, at full precision.
  case csv
}

/// A simple table of strings that can be rendered as aligned text or as CSV.
internal struct _TextTable {
  internal enum Alignment {
    case left
    case right
  }

  internal struct Column {
    var title: String
    var alignment: Alignment

    init(_ title: String, _ alignment: Alignment = .right) {
      self.title = title
      self.alignment = alignment
    }
  }

  internal var columns: [Column]
  internal var rows: [[String]] = []
  /// The style of each row, applied when rendering colored text.
  internal var rowStyles: [_TextStyle?] = []
  /// The style of the header row, applied when rendering colored text.
  internal var headerStyle: _TextStyle? = .bold

  internal init(_ columns: [Column]) {
    self.columns = columns
  }

  internal mutating func append(_ row: [String], style: _TextStyle? = nil) {
    precondition(row.count == columns.count, "Mismatching column count")
    rows.append(row)
    rowStyles.append(style)
  }

  /// Render the table in the given format. If `colors` is true, text output
  /// includes ANSI escape sequences to apply row styles. (CSV output is
  /// never colored.)
  internal func render(
    _ format: TableFormat,
    indent: String = "",
    colors: Bool = false
  ) -> String {
    switch format {
    case .text: return _renderText(indent: indent, colors: colors)
    case .csv: return _renderCSV()
    }
  }

  internal func _renderText(indent: String, colors: Bool) -> String {
    var widths = columns.map { $0.title.count }
    for row in rows {
      for (i, cell) in row.enumerated() {
        widths[i] = Swift.max(widths[i], cell.count)
      }
    }
    func line(_ cells: [String], style: _TextStyle?) -> String {
      var result = ""
      for (i, cell) in cells.enumerated() {
        let padding = String(repeating: " ", count: widths[i] - cell.count)
        let isLast = (i == cells.count - 1)
        switch columns[i].alignment {
        case .left: result += isLast ? cell : cell + padding
        case .right: result += padding + cell
        }
        if !isLast { result += "  " }
      }
      // Apply styles after padding, so escape sequences don't affect the
      // column alignment.
      if colors, let style {
        result = style.apply(to: result)
      }
      return indent + result + "\n"
    }
    var result = line(columns.map { $0.title }, style: headerStyle)
    for (row, style) in zip(rows, rowStyles) {
      result += line(row, style: style)
    }
    return result
  }

  internal func _renderCSV() -> String {
    func escape(_ cell: String) -> String {
      guard cell.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline })
      else { return cell }
      return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
    func line(_ cells: [String]) -> String {
      cells.map(escape).joined(separator: ",") + "\n"
    }
    var result = line(columns.map { $0.title })
    for row in rows {
      result += line(row)
    }
    return result
  }
}

extension TableFormat {
  /// Format a time value for a table cell in this format.
  internal func cell(_ time: Time?, charset: TextCharset = .unicode) -> String {
    guard let time else { return "" }
    switch self {
    case .text: return charset.text(time)
    case .csv: return "\(time.seconds)"
    }
  }

  /// Format a dimensionless ratio for a table cell in this format.
  internal func cell(_ value: Double) -> String {
    switch self {
    case .text: return String(format: "%.3f", value)
    case .csv: return "\(value)"
    }
  }
}
