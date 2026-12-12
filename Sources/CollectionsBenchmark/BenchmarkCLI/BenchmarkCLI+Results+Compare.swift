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

          A size only counts as faster or slower if its change exceeds both \
          '--size-cutoff' and the noise measured at that size. The noise is \
          estimated from the spread of measurements across cycles in each \
          file (the ratio of the median to the minimum), so it needs results \
          with several cycles; at least 3, preferably 5. Changes within the \
          noise are shown as such in per-size breakdowns. This can't account \
          for noise that only shows up between separate runs, so an A/A \
          comparison of two runs of the same build is still the best way to \
          learn the noise floor.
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

    @Option(help: """
      Don't count a size as faster or slower unless its change exceeds this \
      factor, in either direction, as well as the noise measured across \
      cycles at that size. (1.05 means 5%; 0 means no minimum, default: 1.05)
      """)
    var sizeCutoff: Double = 1.05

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
        guard let score = Score(before: before, after: after, sizeCutoff: sizeCutoff) else {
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

      warnAboutCycleCounts(common)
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

        var chart = Chart(
          taskIDs: results.alltaskIDs(),
          in: results,
          options: try chartOptions.chartOptions())
        // Fade the parts of the curves that didn't change beyond the noise.
        let comparisons = Score.comparisons(before, after, sizeCutoff: sizeCutoff)
        let significant = Set(comparisons.filter { $0.isSignificant }.map { $0.size })
        chart._significance = Chart._Significance(
          compared: Set(comparisons.map { $0.size }),
          significant: significant,
          caption: significant.isEmpty
            ? "no size changed beyond the noise"
            : "faded: no change beyond the noise")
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
            let points = Score.comparisons(
              item.first, item.second, sizeCutoff: sizeCutoff
            ).map {
              _SpeedupTextChart.Point(
                size: $0.size, speedup: $0.speedup, isSignificant: $0.isSignificant)
            }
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
          .init("Size"), .init("Before"), .init("After"), .init("Noise"),
          .init("Change", .left),
        ])
      case .csv:
        table = _TextTable([
          .init("size"), .init("before"), .init("after"),
          .init("speedup"), .init("threshold"), .init("result", .left),
        ])
      }
      guard let item else { return table }
      let comparisons = Score.comparisons(
        item.first, item.second, sizeCutoff: sizeCutoff)
      for c in comparisons {
        switch format {
        case .text:
          let change = Self.changeDescription(forSpeedup: c.speedup, charset)
          table.append([
            "\(c.size.rawValue)",
            format.cell(c.before, charset: charset),
            format.cell(c.after, charset: charset),
            String(format: "±%.1f%%", (c.threshold - 1) * 100),
            c.isSignificant || c.speedup == 1 ? change : "\(change) (within noise)",
          ], style: c.isSignificant ? Self.style(forSpeedup: c.speedup) : nil)
        case .csv:
          table.append([
            "\(c.size.rawValue)",
            format.cell(c.before),
            format.cell(c.after),
            format.cell(c.speedup),
            format.cell(c.threshold),
            c.isSignificant ? Self.result(forSpeedup: c.speedup) : "same",
          ])
        }
      }
      return table
    }

    /// Print warnings about measurements that don't have enough cycles to
    /// estimate noise, or whose cycle counts differ a lot between the two
    /// files. (Minimum times tend to decrease as more cycles are measured,
    /// which biases comparisons in favor of the file with more cycles.)
    func warnAboutCycleCounts(_ items: [_Item]) {
      var firstCounts: [Int] = []
      var secondCounts: [Int] = []
      for item in items {
        for (size, sample) in item.first {
          let other = item.second[size]
          guard sample.count > 0, other.count > 0 else { continue }
          firstCounts.append(sample.count)
          secondCounts.append(other.count)
        }
      }
      guard !firstCounts.isEmpty else { return }
      let minimumCycles = 3
      for (path, counts) in [(self.first, firstCounts), (self.second, secondCounts)] {
        let few = counts.filter { $0 < minimumCycles }.count
        guard few > 0 else { continue }
        complain("""
          Note: \(few) of \(counts.count) compared measurements in \(path) \
          have fewer than \(minimumCycles) cycles, which isn't enough to \
          estimate noise. Changes at those sizes are only compared \
          against --size-cutoff. (Use '--cycles 5' or more.)
          """)
      }
      func median(_ values: [Int]) -> Int { values.sorted()[values.count / 2] }
      let (a, b) = (median(firstCounts), median(secondCounts))
      if Swift.max(a, b) >= 2 * Swift.min(a, b) {
        complain("""
          Note: The files have different numbers of cycles (typically \(a) \
          vs. \(b)). Minimum times tend to decrease as more cycles are \
          measured, which biases the comparison in favor of \
          \(a > b ? self.first : self.second).
          """)
      }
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
    /// The number of sizes at which the second results are faster, by more
    /// than the size cutoff and the measured noise.
    var fasterCount: Int = 0
    /// The number of sizes at which the second results are slower, by more
    /// than the size cutoff and the measured noise.
    var slowerCount: Int = 0

    /// The largest speedup factor (before/after) at any size that
    /// significantly got faster.
    var maxSpeedup: Double? = nil
    /// The largest slowdown factor (after/before) at any size that
    /// significantly got slower.
    var maxSlowdown: Double? = nil

    /// The comparison of two sets of measurements at a single size.
    struct SizeComparison {
      var size: Size
      /// The minimum time measured in the first results.
      var before: Time
      /// The minimum time measured in the second results.
      var after: Time
      /// The speedup factor (before/after). Values above 1 mean the second
      /// results are faster.
      var speedup: Double
      /// The smallest factor (≥ 1) by which the time must change, in either
      /// direction, to count as faster or slower: the larger of the size
      /// cutoff and the noise measured in both results.
      var threshold: Double

      /// True if the change exceeds the threshold.
      var isSignificant: Bool {
        Swift.max(speedup, 1 / speedup) > threshold
      }
    }

    /// Estimates the noise of a sample of measurements (taken in separate
    /// cycles) as the natural logarithm of the ratio of its median to its
    /// minimum. This is zero if there is only a single measurement.
    ///
    /// Because comparisons use the minimum, the relevant noise is how far
    /// the minimum may be from typical values. Comparing two runs of the
    /// same build, the difference between their minimums at a given size was
    /// within the sum of their noise estimates for over 90% of sizes.
    static func noise(of sample: Sample) -> Double {
      let times = sample.times
      guard let min = times.first, min.seconds > 0 else { return 0 }
      let c = times.count
      let median = c % 2 == 1
        ? times[c / 2].seconds
        : (times[c / 2 - 1].seconds + times[c / 2].seconds) / 2
      return Foundation.log(median / min.seconds)
    }

    /// Compares the minimum measured times at each size for which both
    /// results have nonzero data.
    static func comparisons(
      _ before: TaskResults,
      _ after: TaskResults,
      sizeCutoff: Double
    ) -> [SizeComparison] {
      let cutoff = Foundation.log(Swift.max(sizeCutoff, 1))
      var result: [SizeComparison] = []
      for (size, b) in before {
        let a = after[size]
        guard let bmin = b.minimum, let amin = a.minimum else { continue }
        guard bmin.seconds > 0, amin.seconds > 0 else { continue }
        let noise = Self.noise(of: b) + Self.noise(of: a)
        result.append(SizeComparison(
          size: size,
          before: bmin,
          after: amin,
          speedup: bmin.seconds / amin.seconds,
          threshold: Foundation.exp(Swift.max(cutoff, noise))))
      }
      return result
    }

    init?(before: TaskResults, after: TaskResults, sizeCutoff: Double = 1.05) {
      let comparisons = Self.comparisons(before, after, sizeCutoff: sizeCutoff)
      guard !comparisons.isEmpty else { return nil }
      let speedups = comparisons.map { $0.speedup }
      sizeCount = speedups.count

      // Use the geometric mean of the per-size ratios: unlike the arithmetic
      // mean, it treats speedups and slowdowns symmetrically (a 2× speedup
      // at one size and a 2× slowdown at another average out to 1×), and it
      // isn't dominated by a few sizes with extreme changes.
      // Sum the logarithms in sorted order to minimize rounding errors.
      // (This includes changes within the noise at each size; averaging over
      // many sizes reduces their effect.)
      let logSum = speedups.map { Foundation.log($0) }.sorted().reduce(into: 0, { $0 += $1 })
      overall = Foundation.exp(logSum / Double(sizeCount))
      score = overall < 1 ? 1 / overall : overall

      for comparison in comparisons where comparison.isSignificant {
        let speedup = comparison.speedup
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
