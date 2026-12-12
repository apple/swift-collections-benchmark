//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift Collections open source project
//
// Copyright (c) 2021 - 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

public struct Timer {
  internal var _expectNested: Bool? = nil
  public var elapsedTime: Time? = nil {
    didSet {
      precondition(_expectNested != false,
                   "Inconsistent timer use: Unexpected call to Timer.elapsedTime setter")
    }
  }
  
  public init() {}
  
  internal init(_expectNested: Bool?) {
    self._expectNested = _expectNested
  }
  
  internal static func _measureFirst(
    _ body: (inout Timer) -> Void
  ) -> (elapsedTime: Time, hasNestedMeasurement: Bool) {
    var timer = Timer(_expectNested: nil)
    let start = Tick.now
    body(&timer)
    let end = Tick.now
    let elapsed = timer.elapsedTime ?? end.elapsedTime(since: start)
    return (elapsedTime: elapsed._orIfZero(Tick.resolution),
            hasNestedMeasurement: timer.elapsedTime != nil)
  }

  /// Run `body` once, returning the duration of its nested measurement.
  ///
  /// The result is not rounded up to the clock resolution: zero-length
  /// samples are significant when we average many of them.
  internal static func _nestedMeasure(_ body: (inout Timer) -> Void) -> Time {
    var timer = Timer(_expectNested: true)
    body(&timer)
    guard let elapsed = timer.elapsedTime else {
      fatalError("Inconsistent timer use: Expected call to Timer.measure")
    }
    return elapsed
  }

  /// Run `body` `iterations` times, returning the average duration of its
  /// nested measurements.
  ///
  /// Each individual sample is quantized to the clock resolution; averaging
  /// many samples averages out the quantization error.
  internal static func _nestedBatchMeasure(
    iterations: Int,
    _ body: (inout Timer) -> Void
  ) -> Time {
    precondition(iterations > 0)
    var total = Duration.zero
    for _ in 0 ..< iterations {
      total += _nestedMeasure(body).duration
    }
    return Time(total / iterations)
  }

  /// The maximum number of nested samples to average in a single batch.
  internal static let _nestedBatchSize = 1000

  /// Returns the number of nested samples to average in a single batch, for
  /// a task whose nested measurements take about `duration` each.
  ///
  /// We aim for batches lasting about 20µs, using between 100 and
  /// `_nestedBatchSize` samples. Short tasks need large batches to average out
  /// quantization noise; for long tasks, small batches are less likely to be
  /// disturbed by context switches.
  internal static func _nestedBatchSize(forSampleDuration duration: Time) -> Int {
    let target = 20e-6
    guard duration.seconds > 0 else { return _nestedBatchSize }
    let estimate = (target / duration.seconds).rounded(.up)
    return Int(max(100, min(Double(_nestedBatchSize), estimate)))
  }

  /// The overhead of a nested `Timer.measure` call, i.e., the time it reports
  /// for an empty closure. This mostly consists of the cost of reading the
  /// clock. It is calibrated once per process, using the same batch-averaging
  /// method that we use to measure tasks.
  internal static let _nestedOverhead: Time = {
    let body: (inout Timer) -> Void = { timer in timer.measure {} }
    var best = Time.eternity
    for _ in 0 ..< 200 {
      best = min(best, _nestedBatchMeasure(iterations: _nestedBatchSize, body))
    }
    _debug("Calibrated nested measurement overhead: \(best)")
    return best
  }()

  /// The smallest result we report for a nested measurement.
  ///
  /// Nested measurements can't reliably resolve durations below a few
  /// nanoseconds: they are dominated by the cost and resolution of the clock.
  /// Results must be positive, as they get plotted on logarithmic scales;
  /// we use a floor of 1ns rather than something much smaller to avoid
  /// reporting wildly exaggerated speedups between such tasks.
  internal static let _nestedMinimumResult: Time = .nanosecond

  internal static func _iteratingMeasure(
    iterations: Int,
    _ body: (inout Timer) -> Void
  ) -> Time {
    precondition(iterations > 0)
    var timer = Timer(_expectNested: false)
    let start = Tick.now
    for _ in 0 ..< iterations {
      body(&timer)
    }
    let end = Tick.now
    let elapsed = end.elapsedTime(since: start)._orIfZero(Tick.resolution)
    return Time(elapsed.duration / iterations)
  }
  
  @inline(never)
  public mutating func measure(_ body: () -> Void) {
    precondition(_expectNested != false,
                 "Inconsistent timer use: Unexpected call to Timer.measure")
    let start = Tick.now
    body()
    let end = Tick.now
    elapsedTime = end.elapsedTime(since: start)
    _expectNested = false
  }
}

extension Time {
  /// Returns this time minus the calibrated overhead of a nested
  /// `Timer.measure` call. The result may be zero or negative.
  internal func _subtractingNestedOverhead() -> Time {
    Time(duration - Timer._nestedOverhead.duration)
  }
}

