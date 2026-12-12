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
import SystemPackage

extension _BenchmarkCLI.Results {
  struct Show: ParsableCommand {
    internal static var configuration: CommandConfiguration {
      CommandConfiguration(
        commandName: "show",
        abstract: "Print the measurements in a benchmark results file as a table.",
        discussion: """
          Prints one row per task and input size, listing the number of \
          samples collected and the minimum, mean, standard deviation, and \
          maximum of the measured times.

          In 'csv' format, times are printed in seconds, and sizes are \
          printed as plain integers.
          """)
    }

    @Argument(
      help: "Path to a benchmark results file.",
      completion: .file(),
      transform: { str in FilePath(str) })
    internal var input: FilePath

    @OptionGroup
    internal var tasks: Benchmark.Options.TaskSelection

    @Option(help: "Minimum size to print (default: no limit)")
    internal var minSize: Size?

    @Option(help: "Maximum size to print (default: no limit)")
    internal var maxSize: Size?

    @Flag(help: "Divide times by their corresponding input size, to get the time spent on each element.")
    internal var amortized = false

    @Option(help: "Discard data above this percentile (default: 100, i.e., keep all data)")
    internal var percentile: Double = 100

    @Option(help: "Output format (text|csv, default: text)")
    internal var tableFormat: TableFormat = .text

    @Option(help: """
      Characters to use in text output (unicode|ascii, default: unicode). \
      In 'ascii' mode, microseconds are printed as 'us' instead of 'µs'. \
      (Task names are printed as is.)
      """)
    internal var charset: TextCharset = .unicode

    func run() throws {
      let results = try BenchmarkResults.load(from: input)
      let taskIDs = try tasks.resolve(
        allKnownTasks: results.alltaskIDs(),
        ignoreLabels: false)

      let format = tableFormat
      var columns: [_TextTable.Column] = []
      if format == .csv {
        columns.append(.init("task", .left))
      }
      columns += [
        .init("size"),
        .init("samples"),
        .init("min"),
        .init("mean"),
        .init("stddev"),
        .init("max"),
      ]

      var csvTable = _TextTable(columns)
      for id in taskIDs {
        let task = results[id: id]
        var table = _TextTable(columns)
        for (size, sample) in task {
          if let minSize, size < minSize { continue }
          if let maxSize, size > maxSize { continue }
          let sample = sample.discardingPercentile(above: percentile)
          guard sample.count > 0 else { continue }
          func time(_ t: Time?) -> String {
            guard let t else { return "" }
            return format.cell(amortized ? t.amortized(over: size) : t, charset: charset)
          }
          var row: [String] = []
          if format == .csv {
            row.append(id.description)
          }
          row += [
            "\(size.rawValue)",
            "\(sample.count)",
            time(sample.minimum),
            time(sample.mean),
            time(sample.standardDeviation),
            time(sample.maximum),
          ]
          if format == .csv {
            csvTable.append(row)
          } else {
            table.append(row)
          }
        }
        if format == .text {
          print(id.description)
          if table.rows.isEmpty {
            print("  (no data)")
          } else {
            print(table.render(.text, indent: "  "), terminator: "")
          }
          print()
        }
      }
      if format == .csv {
        print(csvTable.render(.csv), terminator: "")
      }
    }
  }
}
