#!/usr/bin/env python3

import math
from typing import Optional, Tuple

import numpy as np
import rospy
import tf
import tf2_ros
from geometry_msgs.msg import TransformStamped
from nav_msgs.msg import Odometry
from tf.transformations import (
    euler_from_quaternion,
    inverse_matrix,
    quaternion_from_euler,
    quaternion_from_matrix,
    quaternion_matrix,
    translation_from_matrix,
)


def normalize_quaternion(quat: Tuple[float, float, float, float]) -> Tuple[float, float, float, float]:
    x, y, z, w = quat
    norm = math.sqrt(x * x + y * y + z * z + w * w)
    if norm < 1e-12:
        return (0.0, 0.0, 0.0, 1.0)
    return (x / norm, y / norm, z / norm, w / norm)


def pose_to_matrix(
    translation: Tuple[float, float, float],
    quaternion: Tuple[float, float, float, float],
) -> np.ndarray:
    matrix = quaternion_matrix(normalize_quaternion(quaternion))
    matrix[0:3, 3] = np.array(translation, dtype=np.float64)
    return matrix


def matrix_to_pose(matrix: np.ndarray) -> Tuple[Tuple[float, float, float], Tuple[float, float, float, float]]:
    translation = translation_from_matrix(matrix)
    quaternion = normalize_quaternion(tuple(quaternion_from_matrix(matrix)))
    return (
        (float(translation[0]), float(translation[1]), float(translation[2])),
        quaternion,
    )


def odom_to_matrix(msg: Odometry) -> np.ndarray:
    position = msg.pose.pose.position
    orientation = msg.pose.pose.orientation
    return pose_to_matrix(
        (position.x, position.y, position.z),
        (orientation.x, orientation.y, orientation.z, orientation.w),
    )


def transform_to_matrix(msg: TransformStamped) -> np.ndarray:
    translation = msg.transform.translation
    rotation = msg.transform.rotation
    return pose_to_matrix(
        (translation.x, translation.y, translation.z),
        (rotation.x, rotation.y, rotation.z, rotation.w),
    )


def fill_odom_from_matrix(
    msg: Odometry,
    matrix: np.ndarray,
    stamp: rospy.Time,
    frame_id: str,
    child_frame_id: str,
) -> None:
    translation, quaternion = matrix_to_pose(matrix)
    msg.header.stamp = stamp
    msg.header.frame_id = frame_id
    msg.child_frame_id = child_frame_id
    msg.pose.pose.position.x = translation[0]
    msg.pose.pose.position.y = translation[1]
    msg.pose.pose.position.z = translation[2]
    msg.pose.pose.orientation.x = quaternion[0]
    msg.pose.pose.orientation.y = quaternion[1]
    msg.pose.pose.orientation.z = quaternion[2]
    msg.pose.pose.orientation.w = quaternion[3]


def make_transform(
    parent: str,
    child: str,
    translation: Tuple[float, float, float],
    quaternion: Tuple[float, float, float, float],
) -> TransformStamped:
    msg = TransformStamped()
    msg.header.stamp = rospy.Time.now()
    msg.header.frame_id = parent
    msg.child_frame_id = child
    msg.transform.translation.x = translation[0]
    msg.transform.translation.y = translation[1]
    msg.transform.translation.z = translation[2]
    msg.transform.rotation.x = quaternion[0]
    msg.transform.rotation.y = quaternion[1]
    msg.transform.rotation.z = quaternion[2]
    msg.transform.rotation.w = quaternion[3]
    return msg


class Go2FastLioBridge:
    def __init__(self) -> None:
        self.input_odom_topic = rospy.get_param("~input_odom_topic", "/Odometry")
        self.output_odom_topic = rospy.get_param("~output_odom_topic", "/apexnav/odom")
        self.sensor_pose_topic = rospy.get_param("~sensor_pose_topic", "/apexnav/sensor_pose")

        self.world_frame = rospy.get_param("~world_frame", "world")
        self.base_frame = rospy.get_param("~base_frame", "base_link")
        self.lio_frame = rospy.get_param("~lio_frame", "lio_link")
        self.camera_link_frame = rospy.get_param("~camera_link_frame", "camera_link")
        self.camera_optical_frame = rospy.get_param(
            "~camera_optical_frame", "camera_color_optical_frame"
        )

        self.publish_base_tf = bool(rospy.get_param("~publish_base_tf", True))
        self.publish_static_frames = bool(rospy.get_param("~publish_static_frames", True))
        self.flatten_roll_pitch = bool(rospy.get_param("~flatten_roll_pitch", False))

        self.base_to_lio = self._load_transform("~base_to_lio")
        self.base_to_camera = self._load_transform("~base_to_camera")

        self.odom_pub = rospy.Publisher(self.output_odom_topic, Odometry, queue_size=20)
        self.sensor_pose_pub = rospy.Publisher(self.sensor_pose_topic, Odometry, queue_size=20)
        self.tf_broadcaster = tf.TransformBroadcaster()
        self.static_tf_broadcaster = tf2_ros.StaticTransformBroadcaster()
        self.tf_buffer = tf2_ros.Buffer(cache_time=rospy.Duration(30.0))
        self.tf_listener = tf2_ros.TransformListener(self.tf_buffer)

        self.t_base_lio = pose_to_matrix(*self.base_to_lio)
        self.t_base_camera = pose_to_matrix(*self.base_to_camera)
        self.t_camera_link_optical: Optional[np.ndarray] = None
        self.warned_camera_tf = False

        if self.publish_static_frames:
            self._publish_static_transforms()

        rospy.Subscriber(self.input_odom_topic, Odometry, self.odom_callback, queue_size=20)

        rospy.loginfo(
            "go2_fastlio_bridge: %s -> %s, %s, base_to_camera=(%.3f, %.3f, %.3f)",
            self.input_odom_topic,
            self.output_odom_topic,
            self.sensor_pose_topic,
            self.base_to_camera[0][0],
            self.base_to_camera[0][1],
            self.base_to_camera[0][2],
        )

    def _load_transform(
        self, param_ns: str
    ) -> Tuple[Tuple[float, float, float], Tuple[float, float, float, float]]:
        x = float(rospy.get_param(f"{param_ns}/x", 0.0))
        y = float(rospy.get_param(f"{param_ns}/y", 0.0))
        z = float(rospy.get_param(f"{param_ns}/z", 0.0))
        roll = float(rospy.get_param(f"{param_ns}/roll", 0.0))
        pitch = float(rospy.get_param(f"{param_ns}/pitch", 0.0))
        yaw = float(rospy.get_param(f"{param_ns}/yaw", 0.0))
        quat = quaternion_from_euler(roll, pitch, yaw)
        return ((x, y, z), normalize_quaternion(tuple(quat)))

    def _publish_static_transforms(self) -> None:
        transforms = [
            make_transform(self.base_frame, self.lio_frame, *self.base_to_lio),
            make_transform(self.base_frame, self.camera_link_frame, *self.base_to_camera),
        ]
        self.static_tf_broadcaster.sendTransform(transforms)

    def _lookup_camera_optical_transform(self) -> bool:
        if self.t_camera_link_optical is not None:
            return True

        try:
            transform = self.tf_buffer.lookup_transform(
                self.camera_link_frame,
                self.camera_optical_frame,
                rospy.Time(0),
                rospy.Duration(0.2),
            )
        except (
            tf2_ros.LookupException,
            tf2_ros.ConnectivityException,
            tf2_ros.ExtrapolationException,
        ) as exc:
            if not self.warned_camera_tf:
                rospy.logwarn(
                    "go2_fastlio_bridge: waiting for TF %s -> %s: %s",
                    self.camera_link_frame,
                    self.camera_optical_frame,
                    str(exc),
                )
                self.warned_camera_tf = True
            return False

        self.t_camera_link_optical = transform_to_matrix(transform)
        self.warned_camera_tf = False
        rospy.loginfo(
            "go2_fastlio_bridge: resolved TF %s -> %s",
            self.camera_link_frame,
            self.camera_optical_frame,
        )
        return True

    def _maybe_flatten_base_orientation(self, matrix: np.ndarray) -> np.ndarray:
        if not self.flatten_roll_pitch:
            return matrix

        _, quat = matrix_to_pose(matrix)
        _, _, yaw = euler_from_quaternion(quat)
        flat_quat = quaternion_from_euler(0.0, 0.0, yaw)
        flattened = pose_to_matrix(matrix[0:3, 3], tuple(flat_quat))
        return flattened

    def _publish_base_tf(self, matrix: np.ndarray, stamp: rospy.Time) -> None:
        translation, quaternion = matrix_to_pose(matrix)
        self.tf_broadcaster.sendTransform(
            translation,
            quaternion,
            stamp,
            self.base_frame,
            self.world_frame,
        )

    def odom_callback(self, msg: Odometry) -> None:
        t_world_lio = odom_to_matrix(msg)
        t_world_base = np.dot(t_world_lio, inverse_matrix(self.t_base_lio))
        t_world_base = self._maybe_flatten_base_orientation(t_world_base)

        odom_msg = Odometry()
        fill_odom_from_matrix(odom_msg, t_world_base, msg.header.stamp, self.world_frame, self.base_frame)
        odom_msg.pose.covariance = msg.pose.covariance
        odom_msg.twist = msg.twist
        self.odom_pub.publish(odom_msg)

        if self.publish_base_tf:
            self._publish_base_tf(t_world_base, msg.header.stamp)

        if not self._lookup_camera_optical_transform():
            return

        t_world_camera_optical = np.dot(
            np.dot(t_world_base, self.t_base_camera),
            self.t_camera_link_optical,
        )

        sensor_pose_msg = Odometry()
        fill_odom_from_matrix(
            sensor_pose_msg,
            t_world_camera_optical,
            msg.header.stamp,
            self.world_frame,
            self.camera_optical_frame,
        )
        sensor_pose_msg.pose.covariance = msg.pose.covariance
        sensor_pose_msg.twist = msg.twist
        self.sensor_pose_pub.publish(sensor_pose_msg)


def main() -> None:
    rospy.init_node("go2_fastlio_bridge")
    Go2FastLioBridge()
    rospy.spin()


if __name__ == "__main__":
    main()
