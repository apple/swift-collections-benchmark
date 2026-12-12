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

#if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import Darwin
#endif

/// Try to make sure the current thread is scheduled in a way that is suitable
/// for taking measurements, and return a list of messages describing what we
/// found and changed. Messages with `isWarning` set indicate conditions that
/// we could not fix, which are likely to distort measurements.
///
/// On Darwin, processes launched from throttled contexts (such as some CI
/// agents or background jobs) may be confined to efficiency cores, slowing
/// down tasks by a factor of 2-10x, with high variance. This function:
///
/// - Removes the Darwin background policy from the process, if set. (This
///   is what `taskpolicy -b` sets; it can be reverted from within the
///   process.)
/// - Raises the QoS class of the current thread to user-interactive. This
///   helps when we inherited a lower QoS class, but not if the QoS class has
///   been clamped by our parent (e.g., via `taskpolicy -c background`). We
///   cannot detect clamping directly, so we warn if the initial QoS class
///   was background or below.
///
/// On other platforms, this currently does nothing.
internal func _prepareSchedulingForMeasurements(
) -> [(message: String, isWarning: Bool)] {
  var messages: [(message: String, isWarning: Bool)] = []
  #if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
  if getpriority(PRIO_DARWIN_PROCESS, 0) != 0 {
    _ = setpriority(PRIO_DARWIN_PROCESS, 0, 0)
    if getpriority(PRIO_DARWIN_PROCESS, 0) != 0 {
      messages.append((
        """
        WARNING: Process is running with background priority, which can \
        severely slow down tasks and make measurements unreliable.
        """,
        true))
    } else {
      messages.append((
        "Note: Process was running with background priority; reverted it.",
        false))
    }
  }

  let initialQoS = qos_class_self()
  if initialQoS != QOS_CLASS_USER_INTERACTIVE {
    _ = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
  }
  if
    initialQoS != QOS_CLASS_UNSPECIFIED,
    initialQoS.rawValue <= QOS_CLASS_BACKGROUND.rawValue
  {
    messages.append((
      """
      WARNING: Process was launched with \(_qosName(initialQoS)) QoS. \
      If this was enforced by the launching process (e.g., via \
      `taskpolicy -c`), tasks may be confined to efficiency cores, \
      making measurements unreliable.
      """,
      true))
  }
  #endif
  return messages
}

#if os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
private func _qosName(_ qos: qos_class_t) -> String {
  switch qos {
  case QOS_CLASS_USER_INTERACTIVE: return "user-interactive"
  case QOS_CLASS_USER_INITIATED: return "user-initiated"
  case QOS_CLASS_DEFAULT: return "default"
  case QOS_CLASS_UTILITY: return "utility"
  case QOS_CLASS_BACKGROUND: return "background"
  case QOS_CLASS_UNSPECIFIED: return "unspecified"
  default: return "unknown (\(qos.rawValue))"
  }
}
#endif
