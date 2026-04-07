#!/usr/bin/env python3

import argparse
import sys

import rospy
from sensor_msgs.msg import CameraInfo


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--topic",
        default="/camera/aligned_depth_to_color/camera_info",
        help="CameraInfo topic to read intrinsics from.",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=5.0,
        help="Seconds to wait for one CameraInfo message.",
    )
    args = parser.parse_args()

    rospy.init_node("resolve_camera_intrinsics", anonymous=True, disable_signals=True)

    try:
        msg = rospy.wait_for_message(args.topic, CameraInfo, timeout=args.timeout)
    except rospy.ROSException as exc:
        print(
            f"[error] Failed to read CameraInfo from {args.topic} within {args.timeout:.1f}s: {exc}",
            file=sys.stderr,
        )
        return 1

    fx = float(msg.K[0])
    fy = float(msg.K[4])
    cx = float(msg.K[2])
    cy = float(msg.K[5])

    print(f"export CAMERA_FX={fx}")
    print(f"export CAMERA_FY={fy}")
    print(f"export CAMERA_CX={cx}")
    print(f"export CAMERA_CY={cy}")
    print(f"export CAMERA_WIDTH={int(msg.width)}")
    print(f"export CAMERA_HEIGHT={int(msg.height)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
