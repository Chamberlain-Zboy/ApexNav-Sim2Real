#!/usr/bin/env python
# -*- coding: utf-8 -*-

import os
import sys
import rospy
import numpy as np
import math
import cv2
from cv_bridge import CvBridge
import message_filters
import tf.transformations as tft

import hydra
from omegaconf import DictConfig

from sensor_msgs.msg import Image
from nav_msgs.msg import Odometry
from std_msgs.msg import Float64, String
from plan_env.msg import MultipleMasksWithConfidence

current_dir = os.path.dirname(os.path.realpath(__file__))
parent_dir = os.path.dirname(current_dir)
sys.path.append(parent_dir)

from vlm.utils.get_object_utils import get_object
from vlm.utils.get_itm_message import get_itm_message_cosine
from llm.answer_reader.answer_reader import read_answer
from basic_utils.object_point_cloud_utils.object_point_cloud import convert_to_pointcloud2
from basic_utils.object_point_cloud_utils.geometry_utils import too_offset


def pose_msg_to_matrix(sensor_pose_msg):
    """Convert ROS Odometry pose to a 4x4 homogeneous transform."""
    pos = sensor_pose_msg.pose.pose.position
    quat = sensor_pose_msg.pose.pose.orientation
    T = tft.quaternion_matrix([quat.x, quat.y, quat.z, quat.w])
    T[0:3, 3] = np.array([pos.x, pos.y, pos.z], dtype=np.float32)
    return T


def transform_points(T_world_sensor, points_sensor):
    """Transform Nx3 points from sensor frame to world frame."""
    if points_sensor.size == 0:
        return points_sensor
    homogeneous = np.hstack((points_sensor, np.ones((points_sensor.shape[0], 1), dtype=np.float32)))
    transformed = np.dot(T_world_sensor, homogeneous.T).T
    return transformed[:, :3]


def extract_object_cloud_optical_frame(
    depth_m,
    object_mask,
    fx,
    fy,
    cx,
    cy,
    max_points=6000,
    sample_stride=0,
):
    """
    Extract 3D points in the ROS optical frame:
    x right, y down, z forward.
    """
    final_mask = (object_mask * 255).astype(np.uint8)
    final_mask = cv2.erode(final_mask, None, iterations=1)

    v, u = np.where(final_mask > 0)
    if len(v) == 0:
        return np.empty((0, 3), dtype=np.float32)

    if sample_stride <= 0:
        sample_stride = max(1, int(round(max(depth_m.shape[:2]) / 640.0)))
    if sample_stride > 1:
        v = v[::sample_stride]
        u = u[::sample_stride]
    if max_points > 0 and len(v) > max_points:
        keep = np.linspace(0, len(v) - 1, num=max_points, dtype=np.int32)
        v = v[keep]
        u = u[keep]

    z = depth_m[v, u]
    valid = np.isfinite(z) & (z > 1e-6)
    if not np.any(valid):
        return np.empty((0, 3), dtype=np.float32)

    v = v[valid]
    u = u[valid]
    z = z[valid]

    x = (u.astype(np.float32) - cx) * z / fx
    y = (v.astype(np.float32) - cy) * z / fy
    return np.stack((x, y, z), axis=-1).astype(np.float32)


class RealWorldNode:
    def __init__(self, cfg):
        self.config = cfg

        rospy.init_node("real_world_node", anonymous=False)

        self.bridge = CvBridge()

        self.sensor_pose_topic = rospy.get_param("~sensor_pose_topic", "/apexnav/sensor_pose")
        self.odom_topic = rospy.get_param("~odom_topic", "/apexnav/odom")
        self.rgb_topic = rospy.get_param("~rgb_topic", "/camera/color/image_raw")
        self.depth_topic = rospy.get_param(
            "~depth_topic", "/camera/aligned_depth_to_color/image_raw"
        )
        self.sync_queue_size = int(rospy.get_param("~sync_queue_size", 10))
        self.sync_slop = float(rospy.get_param("~sync_slop", 0.20))
        self.detect_min_interval = float(rospy.get_param("~detect_min_interval", 0.0))
        self.value_min_interval = float(rospy.get_param("~value_min_interval", 0.5))
        self.max_object_points = int(rospy.get_param("~max_object_points", 6000))
        self.object_mask_stride = int(rospy.get_param("~object_mask_stride", 0))
        self.detector_confidence_threshold = float(
            rospy.get_param(
                "~detector_confidence_threshold",
                self.config.detector.get("object_confidence_threshold", 0.5),
            )
        )
        self.log_detection_summary = bool(rospy.get_param("~log_detection_summary", True))

        cfg_ds = self.config.habitat.simulator.agents.main_agent.sim_sensors.depth_sensor
        self.camera_min_depth = float(cfg_ds.min_depth)
        self.camera_max_depth = float(cfg_ds.max_depth)
        width = float(cfg_ds.width)
        height = float(cfg_ds.height)
        hfov = float(cfg_ds.hfov)
        default_fx = width / (2.0 * math.tan(hfov * math.pi / 360.0))
        default_fy = height / (2.0 * math.tan(hfov / width * height * math.pi / 360.0))
        self.fx = float(rospy.get_param("/exploration_node/map_ros/fx", default_fx))
        self.fy = float(rospy.get_param("/exploration_node/map_ros/fy", default_fy))
        self.cx = float(rospy.get_param("/exploration_node/map_ros/cx", width / 2.0))
        self.cy = float(rospy.get_param("/exploration_node/map_ros/cy", height / 2.0))

        # Configure subscribers
        self.rgb_sub_ = message_filters.Subscriber(self.rgb_topic, Image)
        self.depth_sub_ = message_filters.Subscriber(self.depth_topic, Image)
        self.sensor_pose_sub_ = message_filters.Subscriber(
            self.sensor_pose_topic, Odometry
        )

        rospy.Subscriber(self.odom_topic, Odometry, self.odom_callback, queue_size=10)

        # Configure publishers
        self.confidence_threshold_pub_ = rospy.Publisher(
            "/detector/confidence_threshold", Float64, queue_size=10
        )
        self.itm_score_pub_ = rospy.Publisher(
            "/blip2/cosine_score", Float64, queue_size=10
        )
        self.cld_with_score_pub_ = rospy.Publisher(
            "/detector/clouds_with_scores", MultipleMasksWithConfidence, queue_size=10
        )
        self.detect_img_pub_ = rospy.Publisher(
            "/detector/detect_img", Image, queue_size=1, latch=True
        )

        # Initialize detector
        # Synchronize RGB, depth and sensor_pose topics
        # self.sync_detect = message_filters.ApproximateTimeSynchronizer(
        #     [self.rgb_sub_, self.depth_sub_, self.sensor_pose_sub_],
        #     queue_size=5,
        #     slop=0.01,
        # )
        self.sync_detect = message_filters.ApproximateTimeSynchronizer(
            [self.rgb_sub_, self.depth_sub_, self.sensor_pose_sub_],
            queue_size=self.sync_queue_size,
            slop=self.sync_slop,
        )
        self.sync_detect.registerCallback(self.sync_detect_callback)

        # Initialize value module
        # (uses synchronized RGB/depth/sensor_pose messages)
        # self.sync_value = message_filters.ApproximateTimeSynchronizer(
        #     [self.rgb_sub_, self.depth_sub_, self.sensor_pose_sub_],
        #     queue_size=5,
        #     slop=0.01,
        # )
        self.sync_value = message_filters.ApproximateTimeSynchronizer(
            [self.rgb_sub_, self.depth_sub_, self.sensor_pose_sub_],
            queue_size=self.sync_queue_size,
            slop=self.sync_slop,
        )
        self.sync_value.registerCallback(self.sync_value_callback)

        # Initialize odometry handling
        self.robot_odom = None
        self.T_base_camera = None
        self.odom_stamp = None
        # Processing flags: ensure we don't start a new processing run
        # until the previous one finished (rate adapts to available compute)
        self.processing_detect = False
        self.processing_value = False
        self.last_detect_time = 0.0
        self.last_value_time = 0.0

        # LLM config (used when label is provided via topic)
        llm_cfg = self.config.llm
        self.llm_answer_path = llm_cfg.llm_answer_path
        self.llm_response_path = llm_cfg.llm_response_path
        self.llm_client = llm_cfg.llm_client.llm_client

        # Label will be provided via ROS topic `/detector/label` (std_msgs/String)
        # Initialize empty/defaults; actual values will be set in `label_callback`.
        self.label = None
        self.llm_answer = []
        self.room = None
        self.fusion_score = 0.0

        # Subscribe to label topic (published by `habitat_trajectory_test.py`)
        rospy.Subscriber("/detector/label", String, self.label_callback, queue_size=1)

        rospy.Timer(rospy.Duration(1.0), self.publish_confidence_threshold)
        rospy.loginfo(
            "RealWorldNode performance config: sync_queue=%d slop=%.3f detect_min_interval=%.3f "
            "value_min_interval=%.3f max_object_points=%d object_mask_stride=%d",
            self.sync_queue_size,
            self.sync_slop,
            self.detect_min_interval,
            self.value_min_interval,
            self.max_object_points,
            self.object_mask_stride,
        )

    def publish_detect_image(self, image_rgb, header=None):
        try:
            detect_msg = self.bridge.cv2_to_imgmsg(image_rgb, encoding="rgb8")
            if header is not None:
                detect_msg.header = header
            self.detect_img_pub_.publish(detect_msg)
        except Exception as e:
            rospy.logerr_throttle(5.0, "detect: Failed to publish detect_img: %s", e)

    def sync_detect_callback(self, rgb_msg, depth_msg, sensor_pose_msg):
        # If a detect run is already in progress, skip this invocation.
        if self.processing_detect:
            return
        now = rospy.get_time()
        if self.detect_min_interval > 0.0 and now - self.last_detect_time < self.detect_min_interval:
            return
        self.last_detect_time = now
        self.processing_detect = True
        rgb_cv = None
        try:
            rgb_cv = self.bridge.imgmsg_to_cv2(rgb_msg, desired_encoding="rgb8")
            depth_img = self.bridge.imgmsg_to_cv2(
                depth_msg, desired_encoding="passthrough"
            )
            if depth_msg.encoding == "16UC1":
                depth_m = depth_img.astype(np.float32) * 1e-3
            elif depth_msg.encoding == "32FC1":
                depth_m = depth_img.astype(np.float32)
            else:
                rospy.logwarn_throttle(
                    5.0, "Unsupported depth encoding for detection: %s", depth_msg.encoding
                )
                return

            cld_with_score_msg = MultipleMasksWithConfidence()
            cld_with_score_msg.point_clouds = []
            cld_with_score_msg.confidence_scores = []
            cld_with_score_msg.label_indices = []
            rospy.loginfo("detect: label: %s", self.label)
            # rospy.loginfo("detect: room: %s", self.room)

            # If label not yet received, skip detection until available
            if self.label is None:
                self.publish_detect_image(rgb_cv, rgb_msg.header)
                rospy.logwarn_throttle(5.0, "Waiting for target label on /detector/label")
                return

            detect_img, score_list, object_masks_list, label_list = get_object(
                self.label, rgb_cv, self.config.detector, self.llm_answer
            )

            if self.log_detection_summary:
                target_scores = [
                    float(score)
                    for score, label_idx in zip(score_list, label_list)
                    if label_idx == 0
                ]
                if target_scores:
                    score_text = ", ".join(f"{score:.2f}" for score in target_scores[:5])
                    rospy.loginfo_throttle(
                        1.0,
                        "detect: target=%s hits=%d scores=[%s]",
                        self.label,
                        len(target_scores),
                        score_text,
                    )
                else:
                    rospy.loginfo_throttle(
                        2.0,
                        "detect: target=%s no target detection in current frame",
                        self.label,
                    )

            T_world_sensor = pose_msg_to_matrix(sensor_pose_msg)

            obj_point_cloud_list = []
            for object_mask in object_masks_list:
                local_cloud = extract_object_cloud_optical_frame(
                    depth_m,
                    object_mask,
                    self.fx,
                    self.fy,
                    self.cx,
                    self.cy,
                    max_points=self.max_object_points,
                    sample_stride=self.object_mask_stride,
                )

                if local_cloud.shape[0] == 0:
                    obj_point_cloud_list.append(convert_to_pointcloud2(np.empty((0, 4), dtype=np.float32)))
                    continue

                within_range = (local_cloud[:, 2] <= self.camera_max_depth * 0.95).astype(np.float32)
                if too_offset(object_mask):
                    within_range = np.ones_like(local_cloud[:, 2], dtype=np.float32) * np.random.rand()
                else:
                    within_range[within_range == 0] = np.random.rand()

                world_cloud = transform_points(T_world_sensor, local_cloud)
                world_cloud = np.concatenate((world_cloud, within_range[:, None]), axis=1)
                obj_point_cloud_list.append(convert_to_pointcloud2(world_cloud))

            cld_with_score_msg.point_clouds = obj_point_cloud_list
            cld_with_score_msg.confidence_scores = score_list
            cld_with_score_msg.label_indices = label_list
            # Publish the detection image for visualization
            self.publish_detect_image(detect_img, rgb_msg.header)

            # Also publish the detected object clouds with scores so other nodes / RViz can use them
            self.cld_with_score_pub_.publish(cld_with_score_msg)
        except Exception as e:
            rospy.logerr("detect: Error in synchronized processing: %s", e)
            if rgb_cv is not None:
                self.publish_detect_image(rgb_cv, rgb_msg.header)
        finally:
            # mark processing complete so next invocation can proceed
            self.processing_detect = False

    def sync_value_callback(self, rgb_msg, depth_msg, sensor_pose_msg):
        # rospy.loginfo("value callback triggered")
        # If a value run is already in progress, skip this invocation.
        if self.processing_value:
            return
        now = rospy.get_time()
        if self.value_min_interval > 0.0 and now - self.last_value_time < self.value_min_interval:
            return
        self.last_value_time = now
        self.processing_value = True
        try:
            stamp = rgb_msg.header.stamp
            time_diff = abs((stamp - sensor_pose_msg.header.stamp).to_sec())
            # if time_diff > 0.1:
            if time_diff > 0.3:
                # If timestamps differ significantly, skip this pair
                return

            rgb_cv = self.bridge.imgmsg_to_cv2(rgb_msg, desired_encoding="rgb8")
            # rospy.loginfo("value: room: %s", self.room)

            cosine = get_itm_message_cosine(rgb_cv, self.label, self.room)
            rospy.loginfo("value: Computed cosine score: %.3f", cosine)
            itm_score_msg = Float64()
            itm_score_msg.data = cosine
            self.itm_score_pub_.publish(itm_score_msg)
        except Exception as e:
            rospy.logerr("value: Error in synchronized processing: %s", e)
        finally:
            self.processing_value = False

    def label_callback(self, msg):
        """Handle incoming label messages and update LLM answers if configured."""
        try:
            new_label = str(msg.data)
            if new_label == self.label:
                return
            self.label = new_label
            rospy.loginfo("Received target label: %s", self.label)
            # If LLM is configured, fetch LLM answer for the new label
            try:
                self.llm_answer, self.room, self.fusion_score = read_answer(
                    self.llm_answer_path, self.llm_response_path, self.label, self.llm_client
                )
            except Exception:
                # Non-fatal: proceed without LLM answer
                self.llm_answer = []
                self.room = None
                self.fusion_score = 0.0
        except Exception as e:
            rospy.logerr("label_callback: Error processing label message: %s", e)

    def odom_callback(self, msg):
        try:
            self.robot_odom = msg
            self.odom_stamp = msg.header.stamp
            if self.odom_stamp is not None:
                # self.publish_sensor_pose()
                self.odom_stamp = None
            # rospy.loginfo("odom: Received Odometry")
        except Exception as e:
            rospy.logerr("odom: Error processing Odometry: %s", e)

    def publish_confidence_threshold(self, event):
        confidence_threshold_msg = Float64()
        confidence_threshold_msg.data = self.detector_confidence_threshold
        self.confidence_threshold_pub_.publish(confidence_threshold_msg)

    def run(self):
        rospy.loginfo("RealWorldNode running. Waiting for sensor messages...")
        rospy.spin()


@hydra.main(version_base=None, config_path="config", config_name="real_world_test")
def main(cfg: DictConfig):
    node = RealWorldNode(cfg)
    node.run()


if __name__ == "__main__":
    main()
