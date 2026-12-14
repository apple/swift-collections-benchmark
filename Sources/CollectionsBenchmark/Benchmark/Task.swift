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

public struct Task<Input> {
  public let title: String
  public let maxSize: Int?
  public let file: StaticString
  public let line: UInt
  public let body: (Input) -> Benchmark.TaskBody?

  public init(
    _ title: String,
    on input: Input.Type = Input.self,
    maxSize: Int? = nil,
    file: StaticString = #filePath,
    line: UInt = #line,
    body: @escaping (Input) -> Benchmark.TaskBody?
  ) {
    if let error = TaskID._validateTitle(title) {
      preconditionFailure("'\(title)': \(error)", file: (file), line: line)
    }
    self.title = title
    self.maxSize = maxSize
    self.file = file
    self.line = line
    self.body = body
  }
}

extension Task: CustomStringConvertible {
  public var description: String {
    title
  }
}

extension Task {
  public func measure(
    size: Size,
    input: Input,
    options: Benchmark.Options
  ) -> Time? {
    _measure(size: size, inputs: [input], options: options)
  }

  /// Measure this task at `size`, rotating through instances of it prepared
  /// for each of `inputs`, so that repeated runs don't keep processing the
  /// same input. (See `Benchmark._automaticInputPoolSize(for:)` for why.)
  ///
  /// Each instance is prepared by calling `body` with one of the inputs. We
  /// stop preparing more instances once preparation has taken at least
  /// `options.minimumDuration`, so that tasks with expensive setup code don't
  /// take too long.
  internal func _measure(
    size: Size,
    inputs: [Input],
    options: Benchmark.Options
  ) -> Time? {
    precondition(!inputs.isEmpty)
    if let maxSize = self.maxSize, size.rawValue > maxSize {
      _debug("Ignoring '\(title)' at size \(size)")
      return nil
    }
    var instances: [Benchmark.TaskBody] = []
    let setupStart = Tick.now
    for input in inputs {
      guard let instance = self.body(input) else {
        _debug("Ignoring '\(title)' at size \(size)")
        return nil
      }
      instances.append(instance)
      if Time.since(setupStart) >= options.minimumDuration { break }
    }

    let minDuration = options.minimumDuration
    let maxDuration = options.maximumDuration ?? .eternity
    let wallClockStart = Tick.now

    // Measure the task once to get a rough estimate for its length and to
    // determine if it can be measured through bulk iteration.
    //
    // For short tasks, the first measurement can wildly overestimate the
    // actual length because it runs with cold caches. This is fine, as
    // we run short tasks multiple times, and we adjust iteration counts as
    // we go.

    let (firstTime, hasNestedMeasurement) = Timer._measureFirst(instances[0])
    var rotation = Timer._Rotation(instances, next: 1)

    // Run the task in batches, and report the lowest per-iteration average
    // across all batches.
    //
    // For tasks without a nested measurement, we time each batch as a whole,
    // which amortizes the cost of reading the clock across the batch.
    //
    // For tasks with a nested measurement, we must read the clock around
    // each individual run. Individual samples are quantized to the clock's
    // resolution (~42ns on Apple silicon), and they include the overhead of
    // `Timer.measure` itself (~40ns on an M1 Pro, mostly reading the clock and
    // the barriers around it). Taking the minimum of such samples
    // would systematically underestimate short tasks (by up to a few ticks),
    // so instead we average samples within each batch (which averages out
    // the quantization error), take a low percentile of the batch averages
    // (see `Timer._lowPercentile(of:)`), and subtract the overhead of an
    // empty nested measurement, calibrated the same way.
    //
    // Don't run the task more than `batchSize` number of times before
    // stopping to collect statistics. Batching iterations like this reduces
    // the chance that outlier runs will corrupt the results.
    // (Inconvenient context switches can add delays that can sometimes
    // take orders of magnitude longer than the task itself.)
    //
    // Keep going until we have both collected at least `options.iterations`
    // samples (including the first one) and spent at least `minDuration` of
    // wall clock time, unless we run past `maxDuration`. (The wall clock time
    // includes any setup code outside nested measurements.)
    //
    // Nested measurements adjust their batch size based on the duration of
    // the task: the average of a batch of quantized samples still has some
    // noise (~2ns for 100 samples of a short task). So for short tasks, we use
    // larger batches to reduce this noise. Long tasks don't need this, and
    // they benefit from having more batches to choose from.
    var batchSize = 100
    var minNestedBatchAverage: Time? = nil
    var nestedBatchAverages: [Time] = []

    // (The first measurement of a nested task is a single quantized sample,
    // so it doesn't compete with batch averages.)
    var minTime: Time? = hasNestedMeasurement ? nil : firstTime
    var iteration = 1
    while true {
      let wallClockDuration = Time.since(wallClockStart)
      if wallClockDuration > maxDuration {
        // We ran out of time. Stop measuring.
        break
      }

      var batch: Int
      if wallClockDuration < minDuration {
        let averageDuration = wallClockDuration.seconds / Double(iteration)
        let remainingDuration = minDuration.seconds - wallClockDuration.seconds
        let remainingIterationEstimate =
          Int((remainingDuration / averageDuration).rounded(.up))
        batch = max(1, min(batchSize, remainingIterationEstimate))
        if hasNestedMeasurement {
          // Don't let nested batches get too short to average out the
          // quantization of individual samples, even if that means slightly
          // overshooting `minDuration`. (A batch with only a sample or two of
          // a short task would just measure a whole number of clock ticks.)
          let sample = minNestedBatchAverage ?? firstTime
          batch = max(batch, Timer._minimumNestedBatchSize(
            forSampleDuration: sample, limit: batchSize))
        }
      } else if iteration < options.iterations {
        batch = max(1, min(batchSize, options.iterations - iteration))
      } else {
        // We've done enough measurements. Stop measuring.
        break
      }

      if hasNestedMeasurement {
        let average = Timer._nestedBatchMeasure(iterations: batch, &rotation)
        nestedBatchAverages.append(average)
        let best = min(minNestedBatchAverage ?? average, average)
        minNestedBatchAverage = best
        batchSize = Timer._nestedBatchSize(forSampleDuration: best)
      } else {
        var time = Timer._iteratingMeasure(iterations: batch, &rotation)
        if instances.count > 1 {
          // Compensate for the cost of rotating through instances.
          time = Swift.max(
            Time(time.duration - Timer._rotationOverhead.duration),
            Time.picosecond)
        }
        minTime = min(minTime ?? time, time)
      }
      iteration += batch
    }

    let result: Time
    if hasNestedMeasurement {
      // If we never got to run a full batch, fall back to the first sample.
      let average = Timer._lowPercentile(of: nestedBatchAverages) ?? firstTime
      result = max(
        average._subtractingNestedOverhead(), Timer._nestedMinimumResult)
    } else {
      result = minTime ?? firstTime
    }
    _debug("""
      \(hasNestedMeasurement ? "nested" : "direct"), \
      iterations: \(iteration), result: \(result)
      """)
    return result
  }
}
