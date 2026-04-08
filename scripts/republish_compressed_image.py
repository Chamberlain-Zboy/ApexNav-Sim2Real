#!/usr/bin/env python3

import argparse
import struct

import cv2
import numpy as np
import rospy
from sensor_msgs.msg import CompressedImage, Image


def numpy_to_image_msg(image, encoding, header):
    msg = Image()
    msg.header = header
    msg.height = int(image.shape[0])
    msg.width = int(image.shape[1])
    msg.encoding = encoding
    msg.is_bigendian = 0

    if image.ndim == 2:
        msg.step = int(image.shape[1] * image.dtype.itemsize)
    else:
        msg.step = int(image.shape[1] * image.shape[2] * image.dtype.itemsize)

    msg.data = image.tobytes()
    return msg


class CompressedRepublisher:
    def __init__(self, input_topic, output_topic, transport):
        self.input_topic = input_topic
        self.output_topic = output_topic
        self.transport = transport
        self.logged_first_frame = False

        self.pub = rospy.Publisher(self.output_topic, Image, queue_size=1)
        self.sub = rospy.Subscriber(
            self.input_topic,
            CompressedImage,
            self.callback,
            queue_size=1,
            buff_size=2**24,
        )

    def callback(self, msg):
        try:
            image_msg = self.decode_message(msg)
            self.pub.publish(image_msg)
            if not self.logged_first_frame:
                rospy.loginfo(
                    "Compressed bridge active: %s -> %s (%s)",
                    self.input_topic,
                    self.output_topic,
                    image_msg.encoding,
                )
                self.logged_first_frame = True
        except Exception as exc:
            rospy.logerr_throttle(
                2.0,
                "Compressed bridge failed for %s: %s",
                self.input_topic,
                exc,
            )

    def decode_message(self, msg):
        if self.transport == "compressed":
            return self.decode_color(msg)
        if self.transport == "compressedDepth":
            return self.decode_depth(msg)
        raise ValueError(f"Unsupported transport: {self.transport}")

    def decode_color(self, msg):
        np_arr = np.frombuffer(msg.data, dtype=np.uint8)
        decoded = cv2.imdecode(np_arr, cv2.IMREAD_COLOR)
        if decoded is None:
            raise RuntimeError("cv2.imdecode returned None for compressed color image")

        original_encoding = msg.format.split(";", 1)[0].strip() or "bgr8"
        if original_encoding == "rgb8":
            decoded = cv2.cvtColor(decoded, cv2.COLOR_BGR2RGB)
            encoding = "rgb8"
        elif original_encoding == "mono8":
            decoded = cv2.imdecode(np_arr, cv2.IMREAD_GRAYSCALE)
            if decoded is None:
                raise RuntimeError("cv2.imdecode returned None for mono8 compressed image")
            encoding = "mono8"
        else:
            encoding = "bgr8"

        return numpy_to_image_msg(decoded, encoding, msg.header)

    def decode_depth(self, msg):
        original_encoding = msg.format.split(";", 1)[0].strip() or "16UC1"
        payload = msg.data[12:]
        decoded = cv2.imdecode(np.frombuffer(payload, dtype=np.uint8), cv2.IMREAD_UNCHANGED)
        if decoded is None:
            raise RuntimeError("cv2.imdecode returned None for compressed depth image")

        if original_encoding == "16UC1":
            if decoded.dtype != np.uint16:
                decoded = decoded.astype(np.uint16)
            return numpy_to_image_msg(decoded, "16UC1", msg.header)

        if original_encoding == "32FC1":
            _, depth_quant_a, depth_quant_b = struct.unpack("iff", msg.data[:12])
            inv_depth = decoded.astype(np.float32)
            depth = np.zeros_like(inv_depth, dtype=np.float32)
            valid = inv_depth > 0
            depth[valid] = depth_quant_a / (inv_depth[valid] - depth_quant_b)
            return numpy_to_image_msg(depth, "32FC1", msg.header)

        raise RuntimeError(f"Unsupported compressed depth encoding: {original_encoding}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--input-topic", required=True)
    parser.add_argument("--output-topic", required=True)
    parser.add_argument("--transport", choices=["compressed", "compressedDepth"], required=True)
    args = parser.parse_args()

    rospy.init_node("republish_compressed_image", anonymous=True)
    CompressedRepublisher(args.input_topic, args.output_topic, args.transport)
    rospy.spin()


if __name__ == "__main__":
    main()
