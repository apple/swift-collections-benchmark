//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Collections open source project
//
// Copyright (c) 2021 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

import Foundation
import ArgumentParser
import SystemPackage

extension _BenchmarkCLI.Results {
  struct Compare: ParsableCommand {
    internal static var configuration: CommandConfiguration {
      CommandConfiguration(
        commandName: "compare",
        abstract: "Compare the contents of two benchmark results files.",
        discussion: """
          The first file is treated as the baseline ("before"), and the \
          second as the candidate ("after"). Tasks are compared using the \
          minimum time measured at each size present in both files.

          For each task, 'Overall' shows how much faster or slower the \
          second file is, as the geometric mean of the speedup factors at \
          each compared size. 'Faster at' \
          and 'Slower at' show the number of sizes that got faster or slower, \
          and the largest change at any single size. Tasks are listed in \
          decreasing order of the magnitude of their overall change.
          """)
    }

    @Argument(
      help: "Path to the baseline benchmark results file (\"before\").",
      completion: .file(),
      transform: { str in FilePath(str) })
    internal var first: FilePath

    @Argument(
      help: "Path to the benchmark results file to compare against the baseline (\"after\").",
      completion: .file(),
      transform: { str in FilePath(str) })
    internal var second: FilePath

    @Option(
      help: "Output path. (default: don't generate charts)",
      completion: .file(),
      transform: { str in FilePath(str) })
    internal var output: FilePath?

    @Option(help: "Label to select from the first file. (default: unlabeled tasks)")
    internal var firstLabel = ""

    @Option(help: "Label to select from the second file. (default: unlabeled tasks)")
    internal var secondLabel = ""

    @Option(
      parsing: .upToNextOption,
      help: "Labels to use on the generated charts (default: 'before after')")
    internal var chartLabels: [String] = ["before", "after"]

    @OptionGroup
    internal var tasks: Benchmark.Options.TaskSelection

    @Option(help: "The image file format to generate.")
    var format: ImageFormat?

    @Flag(help: "Write a separate image file for each chart. (default: depends on output format)")
    var multifile: Bool = false

    @Flag(help: "Write a single document containing all charts. (default: depends on output format)")
    var singlefile: Bool = false

    @OptionGroup
    internal var chartOptions: _BenchmarkCLI.Render.Options

    @Option(help: "Don't generate charts for tasks whose overall change is below this factor, in either direction. (1.10 means 10%; 0 means no cutoff, default: 1.10)")
    var chartCutoff: Double = 1.10

    @Option(help: "Don't list tasks whose overall change is below this factor, in either direction. (1.05 means 5%; 0 means no cutoff, default: 1.05)")
    var listCutoff: Double = 1.05

    @Option(
      parsing: .unconditional,
      help: "Maximum number of charts to generate (default: no limit)")
    var maxCharts: Int?

    @Flag(help: """
      Print a per-size breakdown for each listed task: the minimum time \
      measured in each file, and how much faster or slower the second file is.
      """)
    var perSize = false

    @Option(help: """
      Format of the printed tables (text|csv, default: text). \
      In 'csv' format, only one table is printed: the per-size breakdown \
      if '--per-size' is given, otherwise the summary. Times are printed in \
      seconds.
      """)
    var tableFormat: TableFormat = .text

    @Option(help: """
      When to color text output (auto|always|never, default: auto). \
      In 'auto' mode, colors are only used when standard output is a \
      terminal that supports them, and the NO_COLOR environment variable \
      is not set.
      """)
    var color: ColorMode = .auto

    @Flag(
      inversion: .prefixedNo,
      help: """
        Print a text chart of the speedup at each size for each task that \
        passes the chart cutoff. (default: on; never printed in 'csv' format)
        """)
    var textCharts = true

    @Option(help: """
      Width of text charts in characters, including axis labels \
      (default: 76, at least 20)
      """)
    var textChartWidth: Int = 76

    @Option(help: "Height of the plot area of text charts in lines (default: 12, at least 3)")
    var textChartHeight: Int = 12

    @Option(help: """
      Characters to use in text output (unicode|ascii, default: unicode). \
      In 'ascii' mode, factors are printed like '2x' instead of '2×', \
      microseconds as 'us' instead of 'µs', and text charts only use ASCII \
      characters. (Task names are printed as is.)
      """)
    var charset: TextCharset = .unicode

    func run() throws {
      let first = try BenchmarkResults.load(from: self.first)
      let second = try BenchmarkResults.load(from: self.second)

      if chartLabels.count != 2 {
        throw Benchmark.Error("--chart-labels requires exactly two values")
      }
      if chartLabels[0] == chartLabels[1] {
        throw Benchmark.Error("--chart-labels requires two different values")
      }
      if textChartWidth < 20 {
        throw Benchmark.Error("--text-chart-width must be at least 20")
      }
      if textChartHeight < 3 {
        throw Benchmark.Error("--text-chart-height must be at least 3")
      }

      // Get list of all known tasks.
      let firstKnownTasks = first.alltaskIDs().filter { $0.label == firstLabel }
      let secondKnownTasks = second.alltaskIDs().filter { $0.label == secondLabel }
      let allKnownTasks = Set(
        firstKnownTasks.map { TaskID(title: $0.title) }
        + secondKnownTasks.map { TaskID(title: $0.title) }
      )

      let tasks = try self.tasks.resolve(
        allKnownTasks: allKnownTasks,
        ignoreLabels: true)

      let maxCharts = self.maxCharts ?? Int.max

      var missingFirst: [TaskID] = []
      var missingSecond: [TaskID] = []
      var missingData: [String] = []
      var common: [(score: Score, first: TaskResults, second: TaskResults)] = []
      for id in tasks {
        let beforeID = TaskID(label: firstLabel, title: id.title)
        let afterID = TaskID(label: secondLabel, title: id.title)
        let before = first[id: beforeID]
        guard before.sampleCount > 0 else {
          missingFirst.append(beforeID)
          continue
        }
        let after = second[id: afterID]
        guard after.sampleCount > 0 else {
          missingSecond.append(afterID)
          continue
        }
        guard let score = Score(before: before, after: after) else {
          missingData.append(beforeID.title)
          continue
        }
        common.append((score, before, after))
      }

      if !missingFirst.isEmpty {
        complain("Tasks missing from first file:")
        missingFirst.forEach { complain("  \($0)") }
      }
      if !missingSecond.isEmpty {
        complain("Tasks missing from second file:")
        missingSecond.forEach { complain("  \($0)") }
      }
      if !missingData.isEmpty {
        complain("Tasks with no overlapping measurements:")
        missingData.forEach { complain("  \($0)") }
      }

      guard !common.isEmpty else {
        throw Benchmark.Error("There is not enough data available to compare results")
      }

      let renderer = Graphics.bestAvailableRenderer
      let theme = try chartOptions.themeSpec.resolve(with: renderer)

      common.sort(by: { $0.score > $1.score })

      printTables(common)

      guard self.output != nil else { return }

      let (output, format, multifile) = try ImageFormat.resolve(
        stem: "diff",
        output: self.output,
        format: self.format,
        multifile: (self.multifile ? true
                        : self.singlefile ? false
                        : nil))

      // Generate charts.
      typealias Image = (title: String, score: Score, graphics: Graphics)
      var images: [Image] = []
      for (score, before, after) in common.prefix(maxCharts) {
        guard score.score > chartCutoff else { break }
        var results = BenchmarkResults()
        results.add(before.withLabel(chartLabels[0]))
        results.add(after.withLabel(chartLabels[1]))

        let chart = Chart(
          taskIDs: results.alltaskIDs(),
          in: results,
          options: try chartOptions.chartOptions())
        let graphics = chart.draw(
          bounds: chartOptions._bounds,
          theme: theme,
          renderer: renderer)
        images.append((before.taskID.title, score, graphics))
      }

      if multifile {
        try output._createDirectoryIfNeeded()
        let dir = URL(output, isDirectory: true)
        for (i, (title, _, graphics)) in images.enumerated() {
          let data = try renderer.render(
            graphics,
            format: format.rawValue,
            bitmapScale: chartOptions.scale)
          let filename = self.filename(title: title, index: i, format: format)
          let url = dir.appendingPathComponent(filename)
          try data.write(to: url, options: .atomic)
        }
        status("\(images.count) image\(images.count == 1 ? "" : "s") generated in \(output).")
      } else {
        guard format.supportsSinglefileRendering else {
          throw Benchmark.Error("Format '\(format)' does not support multiple charts in a single file")
        }
        var doc = try renderer.documentRenderer(
          title: "Benchmark differentials",
          format: format,
          style: .flat)
        for (title, score, graphics) in images {
          try doc.item(
            title: "\(title): \(score.typesetDescription())",
            graphics: graphics,
            collapsed: false)
        }
        for (score, a, _) in common.dropFirst(images.count) {
          guard score.score > listCutoff else { break }
          try doc.item(
            title: "\(a.taskID.title): \(score.typesetDescription())",
            graphics: nil,
            collapsed: false)
        }
        let url = URL(output, isDirectory: false)
        try doc.render().write(to: url)
        status("\(images.count) image\(images.count == 1 ? "" : "s") written to \(url.relativePath)")
      }
    }

    /// Print a status message. In CSV mode, these go to stderr, so that
    /// stdout only contains the table.
    func status(_ message: String) {
      if tableFormat == .csv {
        complain(message)
      } else {
        print(message)
      }
    }

    typealias _Item = (score: Score, first: TaskResults, second: TaskResults)

    func printTables(_ items: [_Item]) {
      let listed = items.prefix(while: { $0.score.score > listCutoff })
      switch tableFormat {
      case .text:
        print("Comparing \(self.first) (before) to \(self.second) (after).")
        let threshold = listCutoff > 1
          ? "by more than \(String(format: "%g", (listCutoff - 1) * 100))% overall"
          : nil
        guard !listed.isEmpty else {
          print("No tasks changed \(threshold ?? "at all"). (Use --list-cutoff 0 to list all tasks.)")
          return
        }
        if let threshold {
          print("Tasks that changed \(threshold), largest change first:")
        } else {
          print("All tasks, largest change first:")
        }
        let charting = self.output != nil
        var table = _TextTable([
          .init("Overall", .left),
          .init("Faster at", .left),
          .init("Slower at", .left),
          .init("Task", .left),
        ])
        var anyCharted = false
        for (i, item) in listed.enumerated() {
          let s = item.score
          let charted = charting && s.score > chartCutoff && i < (maxCharts ?? Int.max)
          anyCharted = anyCharted || charted
          table.append([
            s.overallDescription(charset),
            s.fasterDescription(charset),
            s.slowerDescription(charset),
            item.first.taskID.title + (charted ? " (*)" : ""),
          ], style: Self.style(forSpeedup: s.overall))
        }
        let colors = color.isEnabled()
        print(table.render(.text, indent: "  ", colors: colors), terminator: "")
        if anyCharted {
          print("(*) Included in the generated charts.")
        }
        // Print a section for each task with a text chart and/or a per-size
        // breakdown. Text charts follow the same cutoffs as graphical charts.
        for (i, item) in listed.enumerated() {
          let chart = textCharts
            && item.score.score > chartCutoff
            && i < (maxCharts ?? Int.max)
          guard chart || perSize else { continue }
          print()
          print("\(item.first.taskID.title): \(item.score.typesetDescription(charset))")
          if chart {
            let points = Score.comparableMinimums(item.first, item.second)
              .map { (size: $0.size, speedup: $0.before.seconds / $0.after.seconds) }
            print("  Speedup at each size (above 1\(charset.times) means faster):")
            print(
              _SpeedupTextChart(
                points: points, width: textChartWidth, height: textChartHeight)
                .render(charset: charset, colors: colors, indent: "  "),
              terminator: "")
          }
          if perSize {
            if chart { print() }
            print(
              perSizeTable(item, format: .text)
                .render(.text, indent: "  ", colors: colors),
              terminator: "")
          }
        }
      case .csv:
        if perSize {
          var table = _TextTable(
            [.init("task", .left)] + perSizeTable(nil, format: .csv).columns)
          for item in listed {
            for row in perSizeTable(item, format: .csv).rows {
              table.append([item.first.taskID.title] + row)
            }
          }
          print(table.render(.csv), terminator: "")
        } else {
          var table = _TextTable([
            .init("task", .left),
            .init("score"),
            .init("overall_speedup"),
            .init("result"),
            .init("sizes"),
            .init("faster_sizes"),
            .init("slower_sizes"),
            .init("max_speedup"),
            .init("max_slowdown"),
          ])
          for item in listed {
            let s = item.score
            table.append([
              item.first.taskID.title,
              tableFormat.cell(s.score),
              tableFormat.cell(s.overall),
              s.result,
              "\(s.sizeCount)",
              "\(s.fasterCount)",
              "\(s.slowerCount)",
              s.maxSpeedup.map { tableFormat.cell($0) } ?? "",
              s.maxSlowdown.map { tableFormat.cell($0) } ?? "",
            ])
          }
          print(table.render(.csv), terminator: "")
        }
      }
    }

    /// The per-size breakdown for a task. (Pass `nil` to get an empty table
    /// with just the column headers.)
    func perSizeTable(_ item: _Item?, format: TableFormat) -> _TextTable {
      var table: _TextTable
      switch format {
      case .text:
        table = _TextTable([
          .init("Size"), .init("Before"), .init("After"), .init("Change", .left),
        ])
      case .csv:
        table = _TextTable([
          .init("size"), .init("before"), .init("after"),
          .init("speedup"), .init("result", .left),
        ])
      }
      guard let item else { return table }
      for (size, before, after) in Score.comparableMinimums(item.first, item.second) {
        let speedup = before.seconds / after.seconds
        switch format {
        case .text:
          table.append([
            "\(size.rawValue)",
            format.cell(before, charset: charset),
            format.cell(after, charset: charset),
            Self.changeDescription(forSpeedup: speedup, charset),
          ], style: Self.style(forSpeedup: speedup))
        case .csv:
          table.append([
            "\(size.rawValue)",
            format.cell(before),
            format.cell(after),
            format.cell(speedup),
            Self.result(forSpeedup: speedup),
          ])
        }
      }
      return table
    }

    func filename(title: String, index: Int, format: ImageFormat) -> String {
      let i = index < 9 ? "0\(index + 1)" : "\(index + 1)"
      return "\(i) \(title).\(format.rawValue)"
    }
  }
}


extension _BenchmarkCLI.Results.Compare {
  /// A summary of the differences between two sets of measurements of the
  /// same task, based on the minimum time measured at each size.
  struct Score: Comparable {
    /// The magnitude of the overall change, regardless of its direction.
    /// This is always at least 1; tasks are sorted and filtered by it.
    var score: Double = 0

    /// The geometric mean of the speedup factors (before/after) across all
    /// compared sizes. Values above 1 mean the second set of results is faster.
    var overall: Double = 0

    /// The number of sizes that have measurements in both results.
    var sizeCount: Int = 0
    /// The number of sizes at which the second results are faster.
    var fasterCount: Int = 0
    /// The number of sizes at which the second results are slower.
    var slowerCount: Int = 0

    /// The largest speedup factor (before/after) at any size, if any size
    /// got faster.
    var maxSpeedup: Double? = nil
    /// The largest slowdown factor (after/before) at any size, if any size
    /// got slower.
    var maxSlowdown: Double? = nil

    /// Returns the minimum measured times at each size for which both
    /// results have nonzero data.
    static func comparableMinimums(
      _ before: TaskResults, _ after: TaskResults
    ) -> [(size: Size, before: Time, after: Time)] {
      var result: [(size: Size, before: Time, after: Time)] = []
      for (size, before) in before {
        let after = after[size]
        guard let amin = before.minimum, let bmin = after.minimum else { continue }
        guard amin.seconds > 0, bmin.seconds > 0 else { continue }
        result.append((size, amin, bmin))
      }
      return result
    }

    init?(before: TaskResults, after: TaskResults) {
      let speedups = Self.comparableMinimums(before, after)
        .map { $0.before.seconds / $0.after.seconds }
      guard !speedups.isEmpty else { return nil }
      sizeCount = speedups.count

      // Use the geometric mean of the per-size ratios: unlike the arithmetic
      // mean, it treats speedups and slowdowns symmetrically (a 2× speedup
      // at one size and a 2× slowdown at another average out to 1×), and it
      // isn't dominated by a few sizes with extreme changes.
      // Sum the logarithms in sorted order to minimize rounding errors.
      let logSum = speedups.map { Foundation.log($0) }.sorted().reduce(into: 0, { $0 += $1 })
      overall = Foundation.exp(logSum / Double(sizeCount))
      score = overall < 1 ? 1 / overall : overall

      for speedup in speedups {
        if speedup > 1 {
          fasterCount += 1
          maxSpeedup = Swift.max(maxSpeedup ?? 1, speedup)
        } else if speedup < 1 {
          slowerCount += 1
          maxSlowdown = Swift.max(maxSlowdown ?? 1, 1 / speedup)
        }
      }
    }

    static func ==(left: Self, right: Self) -> Bool {
      left.score == right.score
    }

    static func <(left: Self, right: Self) -> Bool {
      left.score < right.score
    }

    /// "faster", "slower", or "same", describing the overall change.
    var result: String {
      _BenchmarkCLI.Results.Compare.result(forSpeedup: overall)
    }

    /// A human-readable description of the overall change, such as
    /// "2.50× faster" or "1.25× slower".
    func overallDescription(_ charset: TextCharset = .unicode) -> String {
      _BenchmarkCLI.Results.Compare.changeDescription(forSpeedup: overall, charset)
    }

    /// For example, "44 of 67, up to 211×", or "none".
    func fasterDescription(_ charset: TextCharset = .unicode) -> String {
      guard let maxSpeedup else { return "none" }
      return "\(fasterCount) of \(sizeCount), up to \(Self.factor(maxSpeedup, charset))"
    }

    /// For example, "23 of 67, up to 1.41×", or "none".
    func slowerDescription(_ charset: TextCharset = .unicode) -> String {
      guard let maxSlowdown else { return "none" }
      return "\(slowerCount) of \(sizeCount), up to \(Self.factor(maxSlowdown, charset))"
    }

    /// A one-line summary, used as section headings in text output and as
    /// chart titles in generated documents.
    func typesetDescription(_ charset: TextCharset = .unicode) -> String {
      let faster = maxSpeedup.map {
        "faster at \(fasterCount) of \(sizeCount) sizes (up to \(Self.factor($0, charset)))"
      } ?? "not faster at any size"
      let slower = maxSlowdown.map {
        "slower at \(slowerCount) of \(sizeCount) sizes (up to \(Self.factor($0, charset)))"
      } ?? "not slower at any size"
      return "\(overallDescription(charset)) overall; \(faster), \(slower)"
    }

    /// Format a ratio (≥ 1) with three significant digits, e.g. "1.25×",
    /// "12.5×", "125×".
    static func factor(_ value: Double, _ charset: TextCharset = .unicode) -> String {
      let digits = value < 10 ? 2 : value < 100 ? 1 : 0
      return String(format: "%.\(digits)f", value) + charset.times
    }
  }

  /// Green for speedups, red for slowdowns, no style if there was no change.
  static func style(forSpeedup speedup: Double) -> _TextStyle? {
    speedup > 1 ? .green : speedup < 1 ? .red : nil
  }

  static func result(forSpeedup speedup: Double) -> String {
    speedup > 1 ? "faster" : speedup < 1 ? "slower" : "same"
  }

  /// For example, "2.50× faster", "1.25× slower", or "same".
  static func changeDescription(
    forSpeedup speedup: Double,
    _ charset: TextCharset = .unicode
  ) -> String {
    if speedup > 1 { return "\(Score.factor(speedup, charset)) faster" }
    if speedup < 1 { return "\(Score.factor(1 / speedup, charset)) slower" }
    return "same"
  }
}
