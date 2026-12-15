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

#ifndef COLLECTIONS_BENCHMARK_SHIMS_H
#define COLLECTIONS_BENCHMARK_SHIMS_H

/// Wait until all preceding instructions have completed before executing
/// any subsequent ones.
///
/// Reading the clock does not necessarily wait for earlier instructions to
/// finish. Without this barrier, the processor can execute the timed code in
/// parallel with untimed code that precedes it, hiding part of its duration,
/// and it can read the clock at the end of a measurement before the timed
/// code has finished. Calling this immediately before each clock read
/// prevents both.
///
/// This is an instruction synchronization barrier (`ISB`) on ARM64, and a
/// load fence (`LFENCE`) on x86. On other architectures, it does nothing.
static inline __attribute__((always_inline))
void _collectionsBenchmarkTimingBarrier(void) {
#if defined(__aarch64__) || defined(__arm64__)
  __builtin_arm_isb(15); // ISB SY
#elif defined(__x86_64__) || defined(__i386__)
  __builtin_ia32_lfence();
#endif
}

#endif // COLLECTIONS_BENCHMARK_SHIMS_H
