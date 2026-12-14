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

internal import _CollectionsBenchmarkShims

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
  /// many samples averages out the quantization error, as long as samples
  /// start at random points relative to the clock's ticks. A loop with a
  /// very stable period can violate this by settling into a fixed phase
  /// relationship with the clock: then the quantization errors add up instead
  /// of canceling out, skewing entire batches by several nanoseconds. (The
  /// barriers in `measure` make the loop period very stable, so this is a
  /// real risk.) To prevent it, we wait a short, random amount of time between
  /// samples.
  internal static func _nestedBatchMeasure(
    iterations: Int,
    _ body: (inout Timer) -> Void
  ) -> Time {
    precondition(iterations > 0)
    var rng = _XorShiftGenerator()
    var total = Duration.zero
    for _ in 0 ..< iterations {
      total += _nestedMeasure(body).duration
      _randomDelay(Int(truncatingIfNeeded: rng.next() & 7))
    }
    return Time(total / iterations)
  }

  /// Wait a short time by making `count` opaque function calls. (Each takes
  /// a few nanoseconds.)
  @inline(never)
  internal static func _randomDelay(_ count: Int) {
    var i = 0
    while i < count { i = identity(i) &+ 1 }
  }

  /// A set of task instances (prepared for different inputs) to run in
  /// rotation, and the index of the next one to run.
  internal struct _Rotation {
    let instances: [(inout Timer) -> Void]
    var next: Int

    init(_ instances: [(inout Timer) -> Void], next: Int = 0) {
      precondition(!instances.isEmpty)
      self.instances = instances
      self.next = next % instances.count
    }
  }

  /// Run the instances in `rotation` `iterations` times in total (each one
  /// after the other, wrapping around), and return the average time per run,
  /// measured for the batch as a whole.
  internal static func _iteratingMeasure(
    iterations: Int,
    _ rotation: inout _Rotation
  ) -> Time {
    if rotation.instances.count == 1 {
      return _iteratingMeasure(iterations: iterations, rotation.instances[0])
    }
    precondition(iterations > 0)
    var timer = Timer(_expectNested: false)
    let count = rotation.instances.count
    var next = rotation.next
    let elapsed = rotation.instances.withUnsafeBufferPointer { instances in
      let start = Tick.now
      for _ in 0 ..< iterations {
        instances[next](&timer)
        next += 1
        if next == count { next = 0 }
      }
      let end = Tick.now
      return end.elapsedTime(since: start)
    }
    rotation.next = next
    return Time(elapsed._orIfZero(Tick.resolution).duration / iterations)
  }

  /// The extra time per run that rotating through several instances adds
  /// to bulk measurements, compared to repeatedly running a single one.
  ///
  /// Calling a closure loaded from an array costs a few nanoseconds more than
  /// calling one held in a local (~3–4ns on an M1 Pro, likely due to
  /// reference counting); we found no way to avoid this in Swift. It adds up
  /// for cheap tasks, so we calibrate it once per process (with empty
  /// instances, in alternating batches with a single one) and subtract it
  /// from bulk measurements that rotate. (For expensive tasks, it is lost
  /// in the noise.)
  internal static let _rotationOverhead: Time = {
    let instances: [(inout Timer) -> Void] = (0 ..< 64).map { i in
      let input = [i]
      return { _ in blackHole(input.count) }
    }
    var rotating = _Rotation(instances)
    var single = _Rotation([instances[0]])
    var bestRotating = Time.eternity
    var bestSingle = Time.eternity
    for _ in 0 ..< 200 {
      bestRotating = min(bestRotating, _iteratingMeasure(iterations: 1000, &rotating))
      bestSingle = min(bestSingle, _iteratingMeasure(iterations: 1000, &single))
    }
    let overhead = Time(Swift.max(.zero, bestRotating.duration - bestSingle.duration))
    _debug("Calibrated rotation overhead: \(overhead)")
    return overhead
  }()

  /// Like `_nestedBatchMeasure(iterations:_:)`, but rotating through the
  /// instances in `rotation`.
  internal static func _nestedBatchMeasure(
    iterations: Int,
    _ rotation: inout _Rotation
  ) -> Time {
    precondition(iterations > 0)
    var rng = _XorShiftGenerator()
    var total = Duration.zero
    let count = rotation.instances.count
    for _ in 0 ..< iterations {
      total += _nestedMeasure(rotation.instances[rotation.next]).duration
      rotation.next += 1
      if rotation.next == count { rotation.next = 0 }
      _randomDelay(Int(truncatingIfNeeded: rng.next() & 7))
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

  /// Returns the smallest number of nested samples worth averaging in a
  /// batch, for a task whose nested measurements take about `duration` each:
  /// enough to last about 20µs, but between 1 and `limit`. (Samples of long
  /// tasks are much longer than the clock resolution, so they don't need
  /// averaging.)
  internal static func _minimumNestedBatchSize(
    forSampleDuration duration: Time,
    limit: Int
  ) -> Int {
    guard duration.seconds > 0 else { return limit }
    let estimate = (20e-6 / duration.seconds).rounded(.up)
    return Int(max(1, min(Double(limit), estimate)))
  }

  /// The overhead of a nested `Timer.measure` call, i.e., the time it reports
  /// for an empty closure. This mostly consists of the cost of reading the
  /// clock and the barriers around it. It is calibrated once per process,
  /// using the same method that we use to measure tasks: the low percentile
  /// of batch averages.
  internal static let _nestedOverhead: Time = {
    let body: (inout Timer) -> Void = { timer in timer.measure {} }
    let averages = (0 ..< 200).map { _ in
      _nestedBatchMeasure(iterations: _nestedBatchSize, body)
    }
    let overhead = _lowPercentile(of: averages)!
    _debug("Calibrated nested measurement overhead: \(overhead)")
    return overhead
  }()

  /// Returns the 10th percentile of a list of nested batch averages, or nil
  /// if the list is empty.
  ///
  /// We use this rather than the minimum to summarize nested measurements.
  /// Like the minimum, it ignores batches slowed down by interruptions such
  /// as context switches. But batch averages still have some random noise
  /// left over from the quantization of individual samples, and the minimum
  /// of many such averages lands deep in the low tail of this noise, by an
  /// amount that depends on the number and size of batches. That made results
  /// several nanoseconds too low, because tasks are measured with a different
  /// number of batches than the calibration of the overhead. A low percentile
  /// is much less sensitive to this. (With fewer than 10 batches, it is the
  /// same as the minimum.)
  internal static func _lowPercentile(of averages: [Time]) -> Time? {
    guard !averages.isEmpty else { return nil }
    let sorted = averages.sorted()
    return sorted[(sorted.count - 1) / 10]
  }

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
  
  /// Measure the time it takes to execute `body`.
  ///
  /// Call this from a task body to time only part of it, excluding setup
  /// code. This changes how the task is timed: each run is timed
  /// individually, in isolation from the code around it, and the calibrated
  /// overhead of reading the clock is subtracted. By contrast, tasks that
  /// don't call this are timed in batches of back-to-back runs, which can
  /// overlap in the processor. So the two kinds of tasks can report slightly
  /// different times for the same code; don't compare one with the other.
  /// Nested measurements can't resolve durations below about 10ns, so keep
  /// `body` long, e.g. by repeating a short operation many times inside it.
  ///
  /// The clock reads are each preceded by a barrier that waits for all
  /// earlier instructions to complete. Without them, the processor could
  /// start executing `body` while untimed code before it is still running
  /// (hiding up to ~10ns of its duration in our tests), or read the clock at
  /// the end before `body` has finished. (There is deliberately no barrier
  /// right after the first clock read: that would make `body` start from an
  /// empty pipeline, inflating results by ~14ns in our tests, in a way that
  /// calibrating for an empty `body` does not cancel out.)
  @inline(never)
  public mutating func measure(_ body: () -> Void) {
    precondition(_expectNested != false,
                 "Inconsistent timer use: Unexpected call to Timer.measure")
    _collectionsBenchmarkTimingBarrier()
    let start = Tick.now
    body()
    _collectionsBenchmarkTimingBarrier()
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

/// A small, fast pseudo-random number generator (xorshift64), used to pick
/// delays between nested measurements. It doesn't need to be high quality,
/// just cheap and unpredictable enough to randomize timing.
internal struct _XorShiftGenerator: RandomNumberGenerator {
  private var state: UInt64

  init() {
    var seed: UInt64 = 0
    while seed == 0 {  // xorshift gets stuck at zero
      var system = SystemRandomNumberGenerator()
      seed = system.next()
    }
    state = seed
  }

  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

