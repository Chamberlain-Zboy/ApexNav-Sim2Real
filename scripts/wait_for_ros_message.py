#!/usr/bin/env python3

import argparse
import sys

import rospy


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--topic", required=True, help="ROS topic to wait for.")
    parser.add_argument(
        "--timeout",
        type=float,
        default=5.0,
        help="Seconds to wait for one message.",
    )
    parser.add_argument(
        "--label",
        default="topic",
        help="Human-readable label for logging.",
    )
    args = parser.parse_args()

    rospy.init_node("wait_for_ros_message", anonymous=True, disable_signals=True)

    try:
        rospy.wait_for_message(args.topic, rospy.AnyMsg, timeout=args.timeout)
    except rospy.ROSException as exc:
        print(
            f"[error] Failed to receive {args.label} message on {args.topic} within {args.timeout:.1f}s: {exc}",
            file=sys.stderr,
        )
        return 1

    print(f"[ok] Received {args.label} message on {args.topic}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
