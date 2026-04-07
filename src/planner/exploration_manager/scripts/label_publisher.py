#!/usr/bin/env python3
import rospy
from std_msgs.msg import String

def main():
    rospy.init_node("label_publisher")
    label = rospy.get_param("~target_label", "chair")
    pub = rospy.Publisher("/detector/label", String, queue_size=1, latch=True)

    rospy.sleep(0.2)
    pub.publish(String(data=label))
    rospy.loginfo(f"Published latched /detector/label = {label}")

    rospy.spin()

if __name__ == "__main__":
    main()
