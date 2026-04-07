#!/usr/bin/env python3
import argparse
import os
import signal
import sys

import cv2
import rospy
from cv_bridge import CvBridge, CvBridgeError
from sensor_msgs.msg import Image


class RosImageRecorder:
    def __init__(self, topic: str, output_path: str, fps: float, codec: str) -> None:
        self.topic = topic
        self.output_path = output_path
        self.fps = fps
        self.codec = codec
        self.bridge = CvBridge()
        self.writer = None
        self.frame_size = None

        output_dir = os.path.dirname(os.path.abspath(output_path))
        os.makedirs(output_dir, exist_ok=True)

        rospy.on_shutdown(self.close)
        self.subscriber = rospy.Subscriber(topic, Image, self.callback, queue_size=1)

    def open_writer(self, width: int, height: int) -> None:
        fourcc = cv2.VideoWriter_fourcc(*self.codec)
        self.writer = cv2.VideoWriter(self.output_path, fourcc, self.fps, (width, height))
        if not self.writer.isOpened():
            raise RuntimeError(
                f"Failed to open video writer for {self.output_path} with codec {self.codec}"
            )
        self.frame_size = (width, height)
        rospy.loginfo(
            "Recording %s to %s at %.2f FPS (%dx%d)",
            self.topic,
            self.output_path,
            self.fps,
            width,
            height,
        )

    def callback(self, msg: Image) -> None:
        try:
            frame = self.bridge.imgmsg_to_cv2(msg, desired_encoding="bgr8")
        except CvBridgeError as exc:
            rospy.logwarn_throttle(5.0, "cv_bridge conversion failed: %s", exc)
            return

        height, width = frame.shape[:2]
        if self.writer is None:
            try:
                self.open_writer(width, height)
            except RuntimeError as exc:
                rospy.logerr(str(exc))
                rospy.signal_shutdown(str(exc))
                return

        if self.frame_size != (width, height):
            frame = cv2.resize(frame, self.frame_size, interpolation=cv2.INTER_AREA)

        self.writer.write(frame)

    def close(self) -> None:
        if self.writer is not None:
            self.writer.release()
            self.writer = None


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Record a ROS image topic to a video file.")
    parser.add_argument("--topic", required=True, help="ROS image topic to subscribe to")
    parser.add_argument("--output", required=True, help="Output video path")
    parser.add_argument("--fps", type=float, default=6.0, help="Video FPS to encode")
    parser.add_argument(
        "--codec",
        default="mp4v",
        help="FourCC codec for OpenCV VideoWriter, defaults to mp4v",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()

    if len(args.codec) != 4:
        print("--codec must be a 4-character FOURCC string.", file=sys.stderr)
        return 2

    rospy.init_node("record_ros_image", anonymous=True, disable_signals=True)

    recorder = RosImageRecorder(
        topic=args.topic,
        output_path=os.path.abspath(args.output),
        fps=args.fps,
        codec=args.codec,
    )

    def handle_signal(signum, _frame):
        rospy.loginfo("Received signal %s, stopping recorder for %s", signum, args.topic)
        rospy.signal_shutdown(f"signal {signum}")

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    try:
        rospy.spin()
    finally:
        recorder.close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
