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

import Foundation
import ArgumentParser
import SystemPackage

extension _BenchmarkCLI.Results {
  struct Complexity: ParsableCommand {
    internal static var configuration: CommandConfiguration {
      CommandConfiguration(
        commandName: "complexity",
        abstract: "Estimate how the measured time of each task scales with its input size.",
        discussion: """
          For each task, this compares the minimum time measured at each \
          size against a set of common growth rates: O(1), O(log n), O(n), \
          O(n log n), O(n²), and O(n³). Dividing the times by the right \
          growth rate leaves a roughly constant cost per unit of work; the \
          'drift' of a growth rate is how much that normalized cost still \
          grows (or shrinks) from the smallest to the largest analyzed \
          size. A growth rate fits if its drift is within '--tolerance', \
          allowing for the uncertainty of the estimate, and if the \
          normalized cost doesn't stray from its trend by more than the \
          square of the tolerance at any size (which allows for bumps like \
          cache effects, but rejects curves that bend the wrong way).

          Small sizes are often dominated by overheads that grow slower \
          than the task's asymptotic cost. To see past these, only the \
          upper half of each task's size range (on a logarithmic scale) is \
          analyzed by default; use '--min-size' and '--max-size' to choose \
          the range explicitly. In addition, a growth rate also fits if it \
          does so once lower-order terms (the next slower growth rate and a \
          constant overhead) are subtracted from the measurements, as long \
          as the leading term accounts for most of the time at the largest \
          size.

          The result is 'clear' if exactly one growth rate fits, \
          'ambiguous' if several do (for example, O(n) and O(n log n) are \
          hard to tell apart over a narrow range), 'unclear' if none do \
          (the closest ones are listed), 'irregular' if the measurements \
          are too scattered to judge their shape, and 'insufficient' if \
          there aren't enough sizes, or they span too narrow a range. A \
          result is 'tentative' if the growth rate is still visibly \
          changing within the analyzed range, which suggests that it \
          hasn't settled into its asymptotic behavior yet.

          This reports the apparent complexity of the measured time, \
          including effects like caching that a theoretical analysis would \
          ignore. Note that the time is that of the task as a whole: a task \
          that performs n lookups in a collection of size n is expected to \
          be O(n) times the complexity of a single lookup. Use \
          '--amortized' to analyze the time per element instead.
          """)
    }

    @Argument(
      help: "Path to a benchmark results file.",
      completion: .file(),
      transform: { str in FilePath(str) })
    internal var input: FilePath

    @OptionGroup
    internal var tasks: Benchmark.Options.TaskSelection

    @Option(help: """
      Smallest size to analyze. \
      (default: the geometric midpoint of each task's size range)
      """)
    internal var minSize: Size?

    @Option(help: "Largest size to analyze. (default: no limit)")
    internal var maxSize: Size?

    @Flag(help: """
      Divide times by their corresponding input size, to analyze the time \
      spent on each element. This also considers O(1/n) and O(log n/n) \
      growth rates.
      """)
    internal var amortized = false

    @Option(help: """
      The largest drift of the normalized cost, as a factor in either \
      direction, at which a growth rate still counts as fitting the data. \
      (1.25 means 25%)
      """)
    internal var tolerance: Double = 1.25

    @Flag(help: "Print how well each growth rate fits each task.")
    internal var details = false

    @Option(help: """
      Format of the printed tables (text|csv, default: text). \
      In 'csv' format, only one table is printed: the per-growth-rate \
      details if '--details' is given, otherwise the summary.
      """)
    internal var tableFormat: TableFormat = .text

    @Option(help: """
      When to color text output (auto|always|never, default: auto). \
      In 'auto' mode, colors are only used when standard output is a \
      terminal that supports them, and the NO_COLOR environment variable \
      is not set.
      """)
    internal var color: ColorMode = .auto

    @Option(help: """
      Characters to use in text output (unicode|ascii, default: unicode). \
      In 'ascii' mode, growth rates are printed like 'O(n^2)' instead of \
      'O(n²)'. (Task names are printed as is.)
      """)
    internal var charset: TextCharset = .unicode

    func validate() throws {
      guard tolerance >= 1 else {
        throw ValidationError("--tolerance must be at least 1")
      }
      if let minSize, let maxSize, minSize > maxSize {
        throw ValidationError("--min-size must not be larger than --max-size")
      }
    }

    func run() throws {
      let results = try BenchmarkResults.load(from: input)
      let taskIDs = try tasks.resolve(
        allKnownTasks: results.alltaskIDs(),
        ignoreLabels: false)

      var analyses: [(id: TaskID, analysis: Analysis)] = []
      for id in taskIDs {
        let analysis = Analysis(
          results[id: id],
          minSize: minSize,
          maxSize: maxSize,
          amortized: amortized,
          tolerance: tolerance)
        analyses.append((id, analysis))
      }

      switch tableFormat {
      case .text:
        printText(analyses)
      case .csv:
        printCSV(analyses)
      }
    }

    func printText(_ analyses: [(id: TaskID, analysis: Analysis)]) {
      let colors = color.isEnabled()
      let what = amortized ? "time per element" : "time"
      let range = minSize == nil && maxSize == nil
        ? "the upper half of each task's size range"
        : "sizes \(minSize.map { "\($0)" } ?? "1")\(charset.dash)\(maxSize.map { "\($0)" } ?? "max")"
      print("Apparent complexity of the measured \(what) in \(input), based on \(range):")
      var table = _TextTable([
        .init("Complexity", .left),
        .init("Result", .left),
        .init("Exponent"),
        .init("Sizes", .left),
        .init("Task", .left),
      ])
      for (id, a) in analyses {
        table.append([
          a.complexityDescription(charset),
          a.resultDescription(charset),
          a.exponent.map { Self.exponentDescription($0) } ?? "",
          a.rangeDescription(charset),
          id.description,
        ], style: Self.style(for: a.result))
      }
      print(table.render(.text, indent: "  ", colors: colors), terminator: "")

      guard details else { return }
      for (id, a) in analyses where !a.fits.isEmpty {
        print()
        print("\(id): \(a.complexityDescription(charset)) (\(a.resultDescription(charset)))")
        print(detailsTable(a, format: .text).render(.text, indent: "  ", colors: colors),
              terminator: "")
      }
    }

    func printCSV(_ analyses: [(id: TaskID, analysis: Analysis)]) {
      if details {
        var table = _TextTable(
          [.init("task", .left)] + detailsTable(nil, format: .csv).columns)
        for (id, a) in analyses {
          for row in detailsTable(a, format: .csv).rows {
            table.append([id.description] + row)
          }
        }
        print(table.render(.csv), terminator: "")
        return
      }
      var table = _TextTable([
        .init("task", .left),
        .init("complexity", .left),
        .init("result", .left),
        .init("tentative", .left),
        .init("best_fit", .left),
        .init("exponent"),
        .init("min_size"),
        .init("max_size"),
        .init("sizes"),
        .init("drift"),
        .init("note", .left),
      ])
      for (id, a) in analyses {
        let best = a.matches.first
        table.append([
          id.description,
          a.complexityDescription(.ascii),
          a.result.rawValue,
          a.isTentative ? "yes" : "no",
          best.map { $0.model.name(.ascii) } ?? "",
          a.exponent.map { tableFormat.cell($0) } ?? "",
          a.range.map { "\($0.lowerBound.rawValue)" } ?? "",
          a.range.map { "\($0.upperBound.rawValue)" } ?? "",
          "\(a.sizeCount)",
          best.map { tableFormat.cell(Foundation.exp($0.residualDrift)) } ?? "",
          a.note(.ascii) ?? "",
        ])
      }
      print(table.render(.csv), terminator: "")
    }

    /// A table listing how well each growth rate fits a task. (Pass `nil` to
    /// get an empty table with just the column headers.)
    func detailsTable(_ analysis: Analysis?, format: TableFormat) -> _TextTable {
      var table: _TextTable
      switch format {
      case .text:
        table = _TextTable([
          .init("Growth rate", .left),
          .init("Drift", .left),
          .init("Max deviation", .left),
          .init("Minus lower-order terms", .left),
          .init("Fits", .left),
        ])
      case .csv:
        table = _TextTable([
          .init("model", .left),
          .init("drift"),
          .init("uncertainty"),
          .init("deviation"),
          .init("lower_order_terms", .left),
          .init("leading_share"),
          .init("lower_order_drift"),
          .init("lower_order_uncertainty"),
          .init("lower_order_deviation"),
          .init("fits", .left),
        ])
      }
      guard let analysis else { return table }
      for fit in analysis.fits {
        switch format {
        case .text:
          let lowerOrder = fit.lowerOrder.map { l in
            let terms = l.terms.map { $0.name(charset) }.joined(separator: ", ")
            let share = String(format: "leading term %.0f%%", l.leadingShare * 100)
            guard let shape = l.shape else { return "\(terms): \(share)" }
            return "\(terms): \(share), "
              + Self.driftDescription(shape.drift, shape.uncertainty, charset)
              + ", max deviation " + Self.factor(Foundation.exp(shape.deviation), charset)
          } ?? ""
          table.append([
            fit.model.name(charset),
            Self.driftDescription(fit.drift, fit.uncertainty, charset),
            Self.factor(Foundation.exp(fit.shape.deviation), charset),
            lowerOrder,
            Self.fitsDescription(fit),
          ], style: fit.isMatch ? .bold : .dim)
        case .csv:
          let l = fit.lowerOrder
          table.append([
            fit.model.name(.ascii),
            format.cell(Foundation.exp(fit.drift)),
            format.cell(Foundation.exp(fit.uncertainty)),
            format.cell(Foundation.exp(fit.shape.deviation)),
            l.map { $0.terms.map { $0.name(.ascii) }.joined(separator: ";") } ?? "",
            l.map { format.cell($0.leadingShare) } ?? "",
            l?.shape.map { format.cell(Foundation.exp($0.drift)) } ?? "",
            l?.shape.map { format.cell(Foundation.exp($0.uncertainty)) } ?? "",
            l?.shape.map { format.cell(Foundation.exp($0.deviation)) } ?? "",
            fit.isDirectMatch ? "yes"
              : fit.isMatch ? "minus_lower_order_terms"
              : "no",
          ])
        }
      }
      return table
    }

    /// Whether a growth rate fits, and how.
    static func fitsDescription(_ fit: Fit) -> String {
      if fit.isDirectMatch { return "yes" }
      if fit.isMatch { return "yes, minus lower-order terms" }
      return "no"
    }

    static func style(for result: Analysis.Result) -> _TextStyle? {
      switch result {
      case .clear: return nil
      case .ambiguous: return nil
      case .unclear: return .red
      case .irregular: return .red
      case .insufficient: return .dim
      }
    }

    /// For example, "grows 2.00× ±1.05×", "shrinks 1.50× ±1.10×", or
    /// "flat ±1.02×".
    static func driftDescription(
      _ drift: Double,
      _ uncertainty: Double,
      _ charset: TextCharset
    ) -> String {
      let factor = Foundation.exp(Swift.abs(drift))
      let d = factor < 1.005 ? "flat"
        : (drift > 0 ? "grows " : "shrinks ") + Self.factor(factor, charset)
      guard uncertainty.isFinite else { return d }
      return d + " \(charset.plusMinus)" + Self.factor(Foundation.exp(uncertainty), charset)
    }

    /// Format a ratio (≥ 1) with three significant digits, e.g. "1.25×".
    static func factor(_ value: Double, _ charset: TextCharset) -> String {
      _BenchmarkCLI.Results.Compare.Score.factor(value, charset)
    }

    /// For example, "n^1.07".
    static func exponentDescription(_ exponent: Double) -> String {
      // Avoid printing "-0.00".
      let e = Swift.abs(exponent) < 0.005 ? 0 : exponent
      return String(format: "n^%.2f", e)
    }
  }
}

extension _BenchmarkCLI.Results.Complexity {
  /// A growth rate of the form n^power * (log n)^logPower.
  struct Model: Hashable {
    var power: Int
    var logPower: Int

    static let inverse = Model(power: -1, logPower: 0)
    static let inverseLogarithmic = Model(power: -1, logPower: 1)
    static let constant = Model(power: 0, logPower: 0)
    static let logarithmic = Model(power: 0, logPower: 1)
    static let linear = Model(power: 1, logPower: 0)
    static let quasilinear = Model(power: 1, logPower: 1)
    static let quadratic = Model(power: 2, logPower: 0)
    static let cubic = Model(power: 3, logPower: 0)

    /// The growth rates considered for task times, in increasing order.
    static let standard: [Model] = [
      .constant, .logarithmic, .linear, .quasilinear, .quadratic, .cubic,
    ]

    /// The growth rates considered for amortized times, in increasing
    /// order. (Dividing an O(1) time by n gives O(1/n), and so on.)
    static let amortized: [Model] = [.inverse, .inverseLogarithmic] + standard

    /// The natural logarithm of this growth rate at size `n`.
    func logValue(_ n: Double) -> Double {
      // Use log2(n) for the logarithmic factor, so that it is 1 (rather
      // than 0) at n == 2; we never evaluate it for smaller sizes.
      var result = Double(power) * Foundation.log(n)
      if logPower > 0 {
        result += Double(logPower) * Foundation.log(Foundation.log2(Swift.max(n, 2)))
      }
      return result
    }

    /// For example, "O(n log n)" or "O(n²)" (or "O(n^2)" in ASCII).
    func name(_ charset: TextCharset) -> String {
      let log = logPower == 0 ? nil : logPower == 1 ? "log n" : "log^\(logPower) n"
      let n: String?
      switch power {
      case 0: n = nil
      case 1: n = "n"
      case 2: n = charset == .unicode ? "n²" : "n^2"
      case 3: n = charset == .unicode ? "n³" : "n^3"
      default: n = "n^\(power)"
      }
      if power == -1 {
        return "O(\(log ?? "1")/n)"
      }
      let parts = [n, log].compactMap { $0 }
      return "O(\(parts.isEmpty ? "1" : parts.joined(separator: " ")))"
    }
  }

  /// How a series of measurements deviates from a growth rate.
  struct Shape {
    /// How much the normalized cost (the measured time divided by the
    /// growth rate) changes over the analyzed size range, along its least
    /// squares trend line, as the natural logarithm of the factor. Positive
    /// values mean the time grows faster than the model; negative values
    /// mean it grows slower.
    var drift: Double
    /// The uncertainty of `drift` due to measurement noise, as the
    /// half-width of its ~95% confidence interval (in natural logarithm
    /// units).
    var uncertainty: Double
    /// The largest deviation of the normalized cost from its trend line
    /// at any size (in natural logarithm units). This is large if the
    /// normalized cost isn't monotonic, e.g., if the curve bends.
    var deviation: Double
  }

  /// How well a growth rate fits a series of measurements.
  struct Fit {
    var model: Model
    /// How the measurements deviate from the growth rate.
    var shape: Shape
    /// True if the shape is within the tolerance.
    var isDirectMatch: Bool
    /// How well the growth rate fits once lower-order terms are subtracted
    /// from the measurements, if that makes sense.
    var lowerOrder: LowerOrderFit?

    var drift: Double { shape.drift }
    var uncertainty: Double { shape.uncertainty }

    /// True if this growth rate fits the data with lower-order terms, but
    /// not directly.
    var isLowerOrderMatch: Bool {
      !isDirectMatch && (lowerOrder?.isMatch ?? false)
    }

    /// True if this growth rate fits the data, either directly or with
    /// lower-order terms.
    var isMatch: Bool {
      isDirectMatch || isLowerOrderMatch
    }

    /// The drift of the variant that fits, or the direct drift if neither
    /// does.
    var residualDrift: Double {
      if isLowerOrderMatch, let shape = lowerOrder?.shape {
        return shape.drift
      }
      return drift
    }
  }

  /// How well a growth rate fits a series of measurements after subtracting
  /// lower-order terms.
  struct LowerOrderFit {
    /// The lower-order growth rates subtracted.
    var terms: [Model]
    /// The fraction of the fitted time that is due to the leading term, at
    /// the largest analyzed size.
    var leadingShare: Double
    /// How the measurements, minus the lower-order terms, deviate from the
    /// growth rate, or nil if the lower-order terms account for most of the
    /// time at too many sizes.
    var shape: Shape?
    /// True if the leading term dominates and the shape is within the
    /// tolerance.
    var isMatch: Bool
  }

  struct Analysis {
    enum Result: String {
      /// Exactly one growth rate fits.
      case clear
      /// More than one growth rate fits.
      case ambiguous
      /// No growth rate fits.
      case unclear
      /// The measurements are too irregular to judge.
      case irregular
      /// There isn't enough data to judge.
      case insufficient
    }

    typealias Point = (size: Size, x: Double, y: Double)

    /// Analyses need at least this many sizes to be judged.
    static let minimumSizeCount = 5
    /// Analyses need the largest size to be at least this many times the
    /// smallest size to be judged.
    static let minimumRangeRatio = 8.0
    /// The measurements are considered too irregular to judge if the
    /// uncertainty of the drift, or the noise at individual sizes, exceeds
    /// this factor. (Neighboring growth rates like O(n) and O(n log n)
    /// differ by a drift of about 2× over three orders of magnitude of
    /// sizes.)
    static let maximumUncertainty = 2.0
    /// A growth rate only fits with lower-order terms if its leading term
    /// accounts for at least this fraction of the time at the largest size.
    /// This prevents a faster growth rate with a negligible coefficient
    /// from matching measurements that follow the lower-order terms.
    static let minimumLeadingShare = 0.5
    /// The growth rate is considered unsettled if the slope of the log-log
    /// curve differs by more than this between the lower and upper halves
    /// of the analyzed range. (For reference, the slope of O(n) and
    /// O(n log n) curves typically differs by about 0.1, while the slope of
    /// O(n) and O(n²) curves differs by 1.)
    static let unsettledSlopeDifference = 0.3

    var result: Result
    /// The range of sizes analyzed, if any.
    var range: ClosedRange<Size>?
    /// The number of sizes analyzed.
    var sizeCount: Int
    /// The slope of the least squares line through the log-log plot of the
    /// analyzed measurements.
    var exponent: Double?
    /// The estimated standard deviation of the measurement noise at
    /// individual sizes, in natural logarithm units.
    var noise: Double?
    /// How well each growth rate fits the data, in increasing order of
    /// growth.
    var fits: [Fit]
    /// The growth rates that fit the data, best fit first.
    var matches: [Fit]
    /// True if the slope is still visibly changing within the analyzed range.
    var isTentative: Bool

    init(
      _ task: TaskResults,
      minSize: Size? = nil,
      maxSize: Size? = nil,
      amortized: Bool = false,
      tolerance: Double = 1.25
    ) {
      var points: [Point] = []
      for (size, sample) in task {
        guard size.rawValue >= 1 else { continue }
        if let maxSize, size > maxSize { continue }
        if let minSize, size < minSize { continue }
        guard let time = sample.minimum, time.seconds > 0 else { continue }
        let t = amortized ? time.amortized(over: size) : time
        points.append((size, Foundation.log(Double(size.rawValue)), Foundation.log(t.seconds)))
      }
      if minSize == nil, let first = points.first, let last = points.last {
        // Keep only the upper half of the size range on a log scale, but
        // keep at least `minimumSizeCount` sizes, if possible.
        let midpoint = (first.x + last.x) / 2
        let keep = Swift.max(
          points.filter({ $0.x >= midpoint - 1e-9 }).count,
          Swift.min(Self.minimumSizeCount, points.count))
        points.removeFirst(points.count - keep)
      }
      self.init(
        points: points,
        tolerance: tolerance,
        models: amortized ? Model.amortized : Model.standard)
    }

    /// Analyze the given points, where `x` is the natural logarithm of the
    /// size, and `y` is the natural logarithm of the time in seconds.
    /// The points must be sorted by size, and `models` must be in increasing
    /// order of growth.
    init(
      points: [Point],
      tolerance: Double,
      models: [Model]
    ) {
      self.sizeCount = points.count
      self.range = points.isEmpty ? nil : points.first!.size ... points.last!.size
      self.fits = []
      self.matches = []
      self.isTentative = false
      self.exponent = nil
      self.noise = nil

      guard
        points.count >= 2,
        let first = points.first, let last = points.last,
        last.x - first.x > 0
      else {
        self.result = .insufficient
        return
      }

      let xs = points.map { $0.x }
      let ys = points.map { $0.y }
      self.exponent = Self.regression(xs, ys).slope

      guard
        points.count >= Self.minimumSizeCount,
        last.x - first.x >= Foundation.log(Self.minimumRangeRatio)
      else {
        self.result = .insufficient
        return
      }

      let noise = Self.noise(xs, ys)
      self.noise = noise
      let allowed = Foundation.log(tolerance)
      // A growth rate fits if the normalized cost doesn't drift by more
      // than the tolerance, and it doesn't deviate from its trend by more
      // than the square of the tolerance at any size. The latter is looser,
      // to allow for bumps like cache effects in the middle of the range,
      // but it still rejects curves that bend the wrong way, which can
      // otherwise have little overall drift.
      func accepts(_ shape: Shape, noise: Double) -> Bool {
        Swift.abs(shape.drift) <= allowed + shape.uncertainty
          && shape.deviation <= 2 * allowed + 3 * noise
      }

      let constantIndex = models.firstIndex(of: .constant)
      for (i, model) in models.enumerated() {
        let shape = Self.shape(xs, ys, model, noise: noise)
        // Consider the next slower growth rate and a constant overhead as
        // lower-order terms.
        var terms: [Model] = []
        if i > 0 { terms.append(models[i - 1]) }
        if let c = constantIndex, c < i - 1 { terms.append(.constant) }
        let lowerOrder = terms.isEmpty ? nil : Self.lowerOrderFit(
          xs, ys, model, terms: terms, noise: noise, accepts: accepts)
        fits.append(Fit(
          model: model,
          shape: shape,
          isDirectMatch: accepts(shape, noise: noise),
          lowerOrder: lowerOrder))
      }
      matches = fits
        .filter { $0.isMatch }
        .sorted { Swift.abs($0.residualDrift) < Swift.abs($1.residualDrift) }

      // If the noise is too large, whether a growth rate "fits" says more
      // about the scatter of the data than its shape.
      let uncertainty = fits.map { $0.uncertainty }.min() ?? .infinity
      let limit = Foundation.log(Self.maximumUncertainty)
      if uncertainty > limit || noise > limit {
        self.result = .irregular
        return
      }

      switch matches.count {
      case 0: self.result = .unclear
      case 1: self.result = .clear
      default: self.result = .ambiguous
      }

      // Check whether the slope is still changing, by comparing the slopes
      // of the lower and upper halves of the range. Each half needs enough
      // points to have a meaningful slope. (This is expected if a growth
      // rate only fits with lower-order terms, so it isn't reported then.)
      let mid = (first.x + last.x) / 2
      let lower = points.filter { $0.x <= mid + 1e-9 }
      let upper = points.filter { $0.x >= mid - 1e-9 }
      let explainedByLowerOrder =
        !matches.isEmpty && matches.allSatisfy { !$0.isDirectMatch }
      if !explainedByLowerOrder, lower.count >= 3, upper.count >= 3 {
        let a = Self.regression(lower.map { $0.x }, lower.map { $0.y })
        let b = Self.regression(upper.map { $0.x }, upper.map { $0.y })
        let difference = Swift.abs(a.slope - b.slope)
        let error = 2 * noise * (1 / a.sxx.squareRoot() + 1 / b.sxx.squareRoot())
        isTentative = difference > Self.unsettledSlopeDifference + error
      }
    }

    /// Estimates the standard deviation of the noise in a series of log-log
    /// points, from how much each point deviates from the straight line
    /// through its two neighbors. Unlike the residuals of a fitted curve,
    /// this is barely affected by the curve's overall shape, as long as
    /// the sizes are reasonably dense.
    static func noise(_ xs: [Double], _ ys: [Double]) -> Double {
      guard xs.count >= 3 else { return 0 }
      var sum = 0.0
      for i in 1 ..< xs.count - 1 {
        let span = xs[i + 1] - xs[i - 1]
        guard span > 0 else { continue }
        let w = (xs[i + 1] - xs[i]) / span // weight of the left neighbor
        let interpolated = w * ys[i - 1] + (1 - w) * ys[i + 1]
        let d = ys[i] - interpolated
        // For independent noise with standard deviation σ at each point,
        // the variance of d is σ² (1 + w² + (1 - w)²).
        sum += d * d / (1 + w * w + (1 - w) * (1 - w))
      }
      return (sum / Double(xs.count - 2)).squareRoot()
    }

    /// How the given log-log points deviate from a growth rate.
    static func shape(
      _ xs: [Double], _ ys: [Double], _ model: Model, noise: Double
    ) -> Shape {
      let width = xs.last! - xs.first!
      let residuals = zip(xs, ys).map { x, y in y - model.logValue(Foundation.exp(x)) }
      let r = Self.regression(xs, residuals)
      var deviation = 0.0
      for (x, y) in zip(xs, residuals) {
        deviation = Swift.max(deviation, Swift.abs(y - (r.intercept + r.slope * x)))
      }
      return Shape(
        drift: r.slope * width,
        uncertainty: 2 * noise / r.sxx.squareRoot() * width,
        deviation: deviation)
    }

    /// Fit `a * model(n) + Σ b[j] * terms[j](n)` to the given log-log
    /// points with positive coefficients, minimizing the relative error,
    /// then measure the shape of the measurements minus the lower-order
    /// terms. (If some coefficients would be negative, this uses the best
    /// fit with a subset of the terms.)
    ///
    /// Returns nil if adding lower-order terms doesn't improve the fit.
    static func lowerOrderFit(
      _ xs: [Double], _ ys: [Double], _ model: Model,
      terms: [Model],
      noise: Double,
      accepts: (Shape, Double) -> Bool
    ) -> LowerOrderFit? {
      // The values of each function relative to the measured time, scaled
      // so their maximum is 1 to keep the arithmetic well-conditioned.
      func relative(_ m: Model) -> [Double] {
        let logs = zip(xs, ys).map { x, y in m.logValue(Foundation.exp(x)) - y }
        let top = logs.max()!
        return logs.map { Foundation.exp($0 - top) }
      }
      let columns = [relative(model)] + terms.map { relative($0) }

      // Try every subset that includes the leading term and at least one
      // lower-order term, and keep the best one with positive coefficients.
      var best: (subset: [Int], coefficients: [Double], error: Double)? = nil
      for mask in 1 ..< (1 << terms.count) {
        let subset = [0] + terms.indices.filter { mask & (1 << $0) != 0 }.map { $0 + 1 }
        let cols = subset.map { columns[$0] }
        guard
          let c = Self.leastSquares(cols),
          c.allSatisfy({ $0 > 0 })
        else { continue }
        var error = 0.0
        for i in xs.indices {
          let e = zip(c, cols).reduce(0, { $0 + $1.0 * $1.1[i] }) - 1
          error += e * e
        }
        if best == nil || error < best!.error {
          best = (subset, c, error)
        }
      }
      guard let best else { return nil }

      let leading = columns[0].map { $0 * best.coefficients[0] }
      var lower = Array(repeating: 0.0, count: xs.count)
      for (k, j) in best.subset.enumerated().dropFirst() {
        for i in xs.indices {
          lower[i] += best.coefficients[k] * columns[j][i]
        }
      }
      let top = xs.count - 1
      let share = leading[top] / (leading[top] + lower[top])
      let usedTerms = best.subset.dropFirst().map { terms[$0 - 1] }

      // Subtract the lower-order terms. This amplifies the relative noise
      // by the inverse of the remaining fraction, so skip sizes where the
      // lower-order terms account for most of the time.
      var xs2: [Double] = []
      var ys2: [Double] = []
      var smallestRest = 1.0
      for i in xs.indices {
        let rest = 1 - lower[i]
        guard rest >= minimumLeadingShare else { continue }
        xs2.append(xs[i])
        ys2.append(ys[i] + Foundation.log(rest))
        smallestRest = Swift.min(smallestRest, rest)
      }
      let amplifiedNoise = noise / smallestRest
      guard
        xs2.count >= minimumSizeCount,
        xs2.last! - xs2.first! >= Foundation.log(minimumRangeRatio)
      else {
        return LowerOrderFit(
          terms: usedTerms, leadingShare: share, shape: nil, isMatch: false)
      }
      let shape = Self.shape(xs2, ys2, model, noise: amplifiedNoise)
      return LowerOrderFit(
        terms: usedTerms,
        leadingShare: share,
        shape: shape,
        isMatch: share >= minimumLeadingShare && accepts(shape, amplifiedNoise))
    }

    /// Find the coefficients `c` that minimize Σ_i (Σ_j c[j] columns[j][i] - 1)²,
    /// by solving the normal equations with Gaussian elimination. Returns
    /// nil if the columns are (nearly) linearly dependent.
    static func leastSquares(_ columns: [[Double]]) -> [Double]? {
      let k = columns.count
      // Augmented matrix of the normal equations.
      var m = Array(repeating: Array(repeating: 0.0, count: k + 1), count: k)
      for r in 0 ..< k {
        for c in 0 ..< k {
          m[r][c] = zip(columns[r], columns[c]).reduce(0, { $0 + $1.0 * $1.1 })
        }
        m[r][k] = columns[r].reduce(0, +)
      }
      let scale = (0 ..< k).map { m[$0][$0] }.max() ?? 0
      guard scale > 0 else { return nil }
      for p in 0 ..< k {
        // Partial pivoting.
        let pivot = (p ..< k).max(by: { Swift.abs(m[$0][p]) < Swift.abs(m[$1][p]) })!
        guard Swift.abs(m[pivot][p]) > 1e-9 * scale else { return nil }
        m.swapAt(p, pivot)
        for r in 0 ..< k where r != p {
          let f = m[r][p] / m[p][p]
          for c in p ... k {
            m[r][c] -= f * m[p][c]
          }
        }
      }
      return (0 ..< k).map { m[$0][k] / m[$0][$0] }
    }

    /// Ordinary least squares fit of a line to the given points.
    static func regression(
      _ xs: [Double], _ ys: [Double]
    ) -> (slope: Double, intercept: Double, sxx: Double) {
      precondition(xs.count == ys.count && xs.count >= 2)
      let n = Double(xs.count)
      let mx = xs.reduce(0, +) / n
      let my = ys.reduce(0, +) / n
      var sxx = 0.0
      var sxy = 0.0
      for (x, y) in zip(xs, ys) {
        sxx += (x - mx) * (x - mx)
        sxy += (x - mx) * (y - my)
      }
      guard sxx > 0 else { return (0, my, 0) }
      let slope = sxy / sxx
      return (slope, my - slope * mx, sxx)
    }

    /// The growth rates between which the measurements fall, if no growth
    /// rate fits. Either side is nil if the measurements grow slower than
    /// the slowest (or faster than the fastest) growth rate.
    var bracket: (below: Model?, above: Model?) {
      // `fits` is in increasing order of growth, so drifts are decreasing.
      let below = fits.last(where: { $0.drift > 0 })?.model
      let above = fits.first(where: { $0.drift < 0 })?.model
      return (below, above)
    }

    /// For example, "O(n log n)", "O(n) or O(n log n)", or
    /// "O(n)–O(n²)?".
    func complexityDescription(_ charset: TextCharset) -> String {
      switch result {
      case .insufficient, .irregular:
        return "?"
      case .clear, .ambiguous:
        // List the matches in order of growth, which reads better than
        // ordering them by fit.
        let names = fits.filter { $0.isMatch }.map { $0.model.name(charset) }
        return names.joined(separator: " or ") + (isTentative ? "?" : "")
      case .unclear:
        let (below, above) = bracket
        switch (below, above) {
        case let (below?, above?):
          return "\(below.name(charset))\(charset.dash)\(above.name(charset))?"
        case let (below?, nil):
          return "> \(below.name(charset))?"
        case let (nil, above?):
          return "< \(above.name(charset))?"
        case (nil, nil):
          return "?"
        }
      }
    }

    /// For example, "clear", "ambiguous, tentative: still changing", or
    /// "insufficient: only 3 sizes".
    func resultDescription(_ charset: TextCharset) -> String {
      var s = result.rawValue
      if isTentative { s += ", tentative" }
      if let note = note(charset) { s += ": \(note)" }
      return s
    }

    /// An explanation of the result, if needed.
    func note(_ charset: TextCharset) -> String? {
      switch result {
      case .insufficient:
        if sizeCount == 0 { return "no data" }
        if sizeCount < Self.minimumSizeCount {
          return "only \(sizeCount) size\(sizeCount == 1 ? "" : "s")"
        }
        return "size range too narrow"
      case .unclear:
        return "between growth rates"
      case .irregular:
        return "measurements too scattered"
      case .clear, .ambiguous:
        if isTentative { return "still changing" }
        if let best = matches.first, !best.isDirectMatch {
          // Don't name the lower-order term: it only stands in for any
          // slower-growing overhead.
          return "after subtracting a lower-order term"
        }
        return nil
      }
    }

    /// For example, "1k–1M (41)".
    func rangeDescription(_ charset: TextCharset) -> String {
      guard let range else { return "none" }
      return "\(range.lowerBound)\(charset.dash)\(range.upperBound) (\(sizeCount))"
    }
  }
}

extension TextCharset {
  /// A dash used for ranges, like "1k–1M".
  internal var dash: String {
    self == .unicode ? "–" : "-"
  }

  /// The plus-minus sign, like "±1.2×".
  internal var plusMinus: String {
    self == .unicode ? "±" : "+/-"
  }
}
