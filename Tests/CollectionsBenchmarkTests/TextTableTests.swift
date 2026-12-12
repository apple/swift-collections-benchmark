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
}
