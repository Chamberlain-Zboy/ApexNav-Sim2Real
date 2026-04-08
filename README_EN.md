<div align="right">

[简体中文](./README.md) | English

</div>

# ApexNav-Sim2Real

ApexNav GO2 real-world deployment guide.

## 0. Scope

- ApexNav runs on the host in environment `apexnav-real`
- GO2 side provides ROS Master, localization, camera, and low-level control
- Required model weights are prepared (YOLO / GroundingDINO / SAM)
- The workflow uses `scripts/run_*_real.sh` and does not use Docker

## 1. Minimal Inputs and TF Semantics

Required inputs:

- `/apexnav/odom`: robot body pose, `nav_msgs/Odometry`
- `/apexnav/sensor_pose`: camera pose in world frame, `nav_msgs/Odometry`
- `/camera/color/image_raw`: RGB image
- `/camera/aligned_depth_to_color/image_raw`: RGB-aligned depth image (`16UC1` or `32FC1`)

Control output:

- `/cmd_vel`: `geometry_msgs/Twist`

Recommended TF tree:

```text
world -> base_link -> lidar
                  -> camera_link
camera_link -> camera_color_optical_frame
```

Common mistakes:

- Using `base_link` pose as `/apexnav/sensor_pose` (must be camera pose)
- RGB and depth are not aligned
- `camera_color_optical_frame` does not match the depth `camera_info`

## 2. One-Time Setup

If `apexnav-real` already exists, start from build:

```bash
cd /home/ubt2204/ApexNav
./scripts/setup_conda_real.sh
./scripts/bootstrap_cv_bridge.sh
./scripts/build_catkin_real.sh
./scripts/check_apexnav_real.sh
```

Notes:

- `bootstrap_cv_bridge.sh` clones `vision_opencv` (`noetic`) into `src/vision_opencv`
- `build_catkin_real.sh` outputs to `build_real/`, `devel_real/`, and `install_real/`
- `build_catkin_real.sh` includes automatic relink handling for `exploration_node`

## 3. GO2-Side Startup

Before starting GO2-side nodes, prepare all ApexNav model weights and dependency repositories, and make sure ApexNav runs normally in Habitat simulator.

Example GO2 IP below is `192.168.123.18`; replace with your own.  
`livox_ros_driver2`, `fast_lio`, and `realsense2_camera` are not included in this repository and should be available in GO2 workspaces.

### Terminal 1: Start ROS Master

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

roscore
```

### Terminal 2: Start Livox Driver

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd livox_ws/
source devel/setup.bash
roslaunch livox_ros_driver2 msg_MID360.launch
```

### Terminal 3: Start FAST_LIO

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd catkin_ws/
source /home/unitree/livox_ws/devel/setup.bash
source devel/setup.bash
roslaunch fast_lio mapping_mid360.launch
```

### Terminal 4: Start RealSense

```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

cd catkin_ws/
source devel/setup.bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=424 depth_height:=240 depth_fps:=20 \
  color_width:=424 color_height:=240 color_fps:=20 \
  align_depth:=true
```

Higher resolution options:

```bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=848 depth_height:=480 depth_fps:=30 \
  color_width:=848 color_height:=480 color_fps:=30 \
  align_depth:=true
```

```bash
roslaunch realsense2_camera rs_camera.launch \
  depth_width:=1280 depth_height:=720 depth_fps:=30 \
  color_width:=1280 color_height:=720 color_fps:=30 \
  align_depth:=true
```

## 4. Host-Side Startup

Run this network setup in every host terminal first:

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME
```

If hostname resolution fails on host:

```bash
echo "192.168.123.18 go2 ubuntu" | sudo tee -a /etc/hosts
```

Recommended startup order: terminals 1, 2, 4, 5 are required; terminal 3 (recording) is optional.

### Host Terminal 1: Start 4 VLM Services (required)

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

./scripts/run_vlm_real.sh
```

### Host Terminal 2: Start GO2 Platform Bridge (required)

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export INPUT_ODOM_TOPIC=/Odometry
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export CMD_VEL_TOPIC=/cmd_vel

export BASE_TO_LIO_X=0.0
export BASE_TO_LIO_Y=0.0
export BASE_TO_LIO_Z=0.0

export BASE_TO_CAMERA_X=0.36
export BASE_TO_CAMERA_Y=0.0
export BASE_TO_CAMERA_Z=0.045
export BASE_TO_CAMERA_ROLL=0.0
export BASE_TO_CAMERA_PITCH=0.35
export BASE_TO_CAMERA_YAW=0.0

export FLATTEN_BASE_ROLL_PITCH=true
export GO2_MAX_WZ=0.8
export GO2_MIN_TURN_WZ=0.35

./scripts/run_go2_platform_bridge_real.sh
```

### Host Terminal 3: Start Recording Guard (optional)

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export DISPLAY=${DISPLAY:-:0}

./scripts/run_record_real.sh
```

### Host Terminal 4: Start Perception Node (required)

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw

./scripts/run_real_perception.sh
```

### Host Terminal 5: Start Planner and Trajectory Tracking (required)

```bash
cd /home/ubt2204/ApexNav
source ./scripts/activate_apexnav_real.sh

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

export TARGET_LABEL="storage bin"
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/apexnav/perception/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/cmd_vel

./scripts/run_exploration_real.sh 2>&1 | tee output.log
```

This step starts the mission automatically; no manual trigger is required.

## 5. Only Three Things You Usually Need to Modify

### Topic names

Default bridge topics:

```bash
export INPUT_ODOM_TOPIC=/Odometry
export ODOM_TOPIC=/apexnav/odom
export SENSOR_POSE_TOPIC=/apexnav/sensor_pose
export RGB_TOPIC=/camera/color/image_raw
export DEPTH_TOPIC=/camera/aligned_depth_to_color/image_raw
export CMD_VEL_TOPIC=/cmd_vel
```

If your platform uses different topic names, override them accordingly.

### Platform extrinsics

Bridge script relies on:

- `BASE_TO_LIO_*`: `base_link -> lio_link`
- `BASE_TO_CAMERA_*`: `base_link -> camera_link`

Default values:

```bash
export BASE_TO_LIO_X=0.0
export BASE_TO_LIO_Y=0.0
export BASE_TO_LIO_Z=0.0

export BASE_TO_CAMERA_X=0.36
export BASE_TO_CAMERA_Y=0.0
export BASE_TO_CAMERA_Z=0.045
```

### Camera intrinsics for depth stream

Always read from live `camera_info`:

```bash
rostopic echo -n 1 /camera/aligned_depth_to_color/camera_info
```

Set `fx / fy / cx / cy` from matrix `K`:

```bash
export CAMERA_FX=...
export CAMERA_FY=...
export CAMERA_CX=...
export CAMERA_CY=...
```

## 6. Six Checks Before Field Test

### Check 1: GO2 raw inputs are publishing

```bash
rostopic hz /Odometry
rostopic hz /camera/color/image_raw
rostopic hz /camera/aligned_depth_to_color/image_raw
```

### Check 2: core topics exist

```bash
rostopic list | egrep "/apexnav/odom|/apexnav/sensor_pose|/apexnav/perception/aligned_depth_to_color/image_raw|/camera/color/image_raw|/camera/aligned_depth_to_color/image_raw|/cmd_vel"
```

### Check 3: odometry and camera pose are updating

```bash
rostopic echo -n 1 /apexnav/odom
rostopic echo -n 1 /apexnav/sensor_pose
```

### Check 4: depth encoding is correct

```bash
rostopic echo -n 1 /apexnav/perception/aligned_depth_to_color/image_raw/encoding
```

### Check 5: TF is connected

```bash
rosrun tf tf_echo world base_link
rosrun tf tf_echo world camera_color_optical_frame
```

### Check 6: environment is complete

```bash
./scripts/check_apexnav_real.sh
```

## 9. Migration to Other Robots

### 1. Keep minimal inputs first

As long as the new platform provides:

- `/apexnav/odom`
- `/apexnav/sensor_pose`
- `/camera/color/image_raw`
- `/camera/aligned_depth_to_color/image_raw`

and consumes `/cmd_vel`, ApexNav can be integrated.

### 2. Standardize TF semantics before writing bridge code

Recommended:

```text
world -> base_link
world -> slam_link
base_link -> lidar
base_link -> camera_link
camera_link -> camera_color_optical_frame
```

### 3. At least two bridge functions are required

- Odometry bridge: localization output -> `/apexnav/odom`
- Camera pose bridge: `world -> camera_color_optical_frame` -> `/apexnav/sensor_pose`

### 4. Recalibrate extrinsics

At minimum, re-measure:

- `base_link -> lidar`
- `base_link -> camera_link`
- and `base_link -> slam_ref` if localization uses a dedicated reference frame

### 5. Recommended validation order

1. Start localization, depth, bridge, and RViz only
2. Verify TF, depth stream, and robot model
3. Start `run_exploration_real.sh`
4. Validate point-to-point navigation first
5. Start `run_real_perception.sh` to validate detection and autonomous exploration
