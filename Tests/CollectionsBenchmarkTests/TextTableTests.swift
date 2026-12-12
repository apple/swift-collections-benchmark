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

final class TextTableTests: XCTestCase {
  func sampleTable() -> _TextTable {
    var table = _TextTable([.init("task", .left), .init("size"), .init("time")])
    table.append(["a", "1", "10ns"])
    table.append(["longer, \"quoted\"", "1024", "1.5µs"])
    return table
  }

  func testText() {
    let expected = """
      > task              size   time
      > a                    1   10ns
      > longer, "quoted"  1024  1.5µs

      """
    XCTAssertEqual(sampleTable().render(.text, indent: "> "), expected)
  }

  func testCSV() {
    let expected =
      "task,size,time\n"
      + "a,1,10ns\n"
      + #""longer, ""quoted""",1024,1.5µs"# + "\n"
    XCTAssertEqual(sampleTable().render(.csv), expected)
  }

  func testEmptyTable() {
    let table = _TextTable([.init("x"), .init("y", .left)])
    XCTAssertEqual(table.render(.text), "x  y\n")
    XCTAssertEqual(table.render(.csv), "x,y\n")
  }

  func testCells() {
    XCTAssertEqual(TableFormat.text.cell(Time.seconds(1.5e-6)), "1.5µs")
    XCTAssertEqual(TableFormat.csv.cell(Time.seconds(1.5e-6)), "1.5e-06")
    XCTAssertEqual(TableFormat.text.cell(nil as Time?), "")
    XCTAssertEqual(TableFormat.text.cell(1.23456), "1.235")
    XCTAssertEqual(TableFormat.csv.cell(1.23456), "1.23456")
  }

  func testColoredText() {
    var table = _TextTable([.init("task", .left), .init("change", .left)])
    table.append(["fast", "2.00× faster"], style: .green)
    table.append(["slow one", "1.25× slower"], style: .red)
    table.append(["same", "same"])

    let esc = "\u{1B}["
    let expected = """
      > \(esc)1mtask      change\(esc)0m
      > \(esc)32mfast      2.00× faster\(esc)0m
      > \(esc)31mslow one  1.25× slower\(esc)0m
      > same      same

      """
    XCTAssertEqual(table.render(.text, indent: "> ", colors: true), expected)

    // Without colors, there must be no escape sequences at all.
    let plain = table.render(.text, indent: "> ", colors: false)
    XCTAssertFalse(plain.contains("\u{1B}"))
    // Colors must not change the layout.
    let stripped = expected
      .replacingOccurrences(of: "\(esc)1m", with: "")
      .replacingOccurrences(of: "\(esc)32m", with: "")
      .replacingOccurrences(of: "\(esc)31m", with: "")
      .replacingOccurrences(of: "\(esc)0m", with: "")
    XCTAssertEqual(plain, stripped)

    // CSV output is never colored.
    XCTAssertFalse(table.render(.csv, colors: true).contains("\u{1B}"))
  }

  func testColorAutoDetection() {
    let term = ["TERM": "xterm-256color"]
    XCTAssertTrue(ColorMode._autoDetect(isTerminal: true, environment: term))
    XCTAssertFalse(ColorMode._autoDetect(isTerminal: false, environment: term))
    XCTAssertFalse(ColorMode._autoDetect(isTerminal: true, environment: [:]))
    XCTAssertFalse(ColorMode._autoDetect(isTerminal: true, environment: ["TERM": "dumb"]))
    XCTAssertFalse(ColorMode._autoDetect(
      isTerminal: true, environment: term.merging(["NO_COLOR": "1"]) { $1 }))
    // An empty NO_COLOR doesn't disable colors.
    XCTAssertTrue(ColorMode._autoDetect(
      isTerminal: true, environment: term.merging(["NO_COLOR": ""]) { $1 }))

    XCTAssertTrue(ColorMode.always.isEnabled(environment: ["NO_COLOR": "1"]))
    XCTAssertFalse(ColorMode.never.isEnabled(environment: term))
  }
}
