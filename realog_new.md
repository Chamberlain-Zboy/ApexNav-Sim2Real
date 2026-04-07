# 运行
TF树已配置，正常运行时tf树可见frames.pdf
world → base_link → lidar
                  → camera_link

**go2侧**：

终端 1
```bash
ssh unitree@192.168.123.18

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=192.168.123.18
unset ROS_HOSTNAME

# 指定master
roscore
```

终端 2
```bash
ssh unitree@192.168.123.18

cd livox_ws/
source devel/setup.bash
roslaunch livox_ros_driver2 msg_MID360.launch 
```

终端 3
```bash
ssh unitree@192.168.123.18

cd catkin_ws/
source /home/unitree/livox_ws/devel/setup.bash 
source devel/setup.bash
roslaunch fast_lio mapping_mid360.launch
```
终端 4
```bash
ssh unitree@192.168.123.18

cd catkin_ws/
source devel/setup.bash
roslaunch realsense2_camera rs_camera.launch \
depth_width:=424 depth_height:=240 depth_fps:=6 \
color_width:=424 color_height:=240 color_fps:=6 \
align_depth:=true

```

**主机docker侧**：

终端 1
```bash
xhost +local:root

sudo docker run -it --rm \
  --gpus all \
  --net=host \
  -e DISPLAY=$DISPLAY \
  -v /tmp/.X11-unix:/tmp/.X11-unix:rw \
  -e NVIDIA_VISIBLE_DEVICES=all \
  -e NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics \
  -v /home/ubt2204/docker_12.4_22.04/:/mnt/data/ \
  -w /mnt/data \
  apexnav:stable_v2 \
  bash


# 网络配置加入到~/.bahsrc中，注意，此时master指定为go2,无需roscore
vim ~/.bashrc

export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME

echo "192.168.123.18 ubuntu" >> /etc/hosts

source ～/.bashrc

roson
cd catkin_ws/
source devel/setup.bash
conda activate apexnav
roslaunch go2_bridge go2_system.launch
```

终端 2
```bash
sed -i 's/^export NUMS=.*/export NUMS="<id>"/' ~/.bashrc
source ~/.bashrc

sudo docker exec -it "$NUMS" bash

roson
cd ApexNav/
# 启动后端4个模型
./vlm_back.sh
```

终端 3
```bash
sudo docker exec -it "$NUMS" bash

roson
cd ApexNav/
source ./devel/setup.bash
# 启动RVIZ可视化过程以及手动设定探索区域
roslaunch exploration_manager rviz_traj.launch
```

终端 4
```bash
sudo docker exec -it "$NUMS" bash

roson
conda activate apexnav
cd ApexNav/
source ./devel/setup.bash
# 核心节点，实现：
# 1. 真实话题的remap，参数配置，
# 2. 探索目标的发布
# 3. 对探索轨迹的追踪和MPC控制器
# 4. 启动algorithm_traj.xml（探索逻辑在这里启动）
roslaunch exploration_manager exploration_traj.launch 2>&1 | tee output.log
```

终端 5
```bash
sudo docker exec -it "$NUMS" bash

roson
conda activate apexnav
cd ApexNav/
source ./devel/setup.bash
# VLM检测和点云处理
python ./real_world_test_example/real_world_test_habitat.py
```

## 如果部署到其他机器人

如果后续要把这套系统迁移到其他机器人平台，建议按下面顺序做。核心思路是把“定位参考系”“机器人中心参考系”“真实传感器安装参考系”分开，不要混在一起。

### 1. 先明确需要接入的最小输入

ApexNav 真实部署最小依赖的输入有 3 个：

- 机器人中心位姿：`/apexnav/odom`
- 相机在世界系下的位姿：`/apexnav/sensor_pose`
- 对齐到彩色相机的深度图：`/camera/aligned_depth_to_color/image_raw`

此外，控制侧需要能够接收 `/cmd_vel`。

### 2. 先确定 TF 语义，再写桥接

推荐统一采用下面的语义：

```text
world -> base_link
world -> lio_link / vio_link / slam_link
base_link -> lidar
base_link -> camera_link
camera_link -> camera_color_optical_frame
```

其中：

- `base_link` 表示机器人中心，供规划与控制使用，应尽量保持水平。
- `lio_link` / `vio_link` / `slam_link` 表示定位算法输出的参考系，不要直接等同于真实 `lidar`。
- `lidar` 表示真实雷达物理安装位姿。
- `camera_color_optical_frame` 必须与深度图和 `camera_info` 对齐。

### 3. 修改桥接节点

如果新机器人不是 Go2，也至少需要保留两类桥接：

- 里程计桥接：把定位算法输出的 `world -> slam_ref` 转成 `world -> base_link`，发布 `/apexnav/odom`
- 相机位姿桥接：从 TF 树查询 `world -> camera_color_optical_frame`，发布 `/apexnav/sensor_pose`

如果定位算法输出的姿态已经是水平参考系，则转换到 `base_link` 时通常先只补平移，不要把真实传感器安装俯仰角重复补进去。

### 4. 重新标定并替换外参

迁移到新机器人时必须重新测量并修改：

- `base_link -> lidar`
- `base_link -> camera_link`
- 如果定位算法有独立参考系，还要明确 `base_link -> slam_ref`

不要直接沿用 Go2 的参数。尤其是传感器安装高度、前后偏移、相机俯仰角，都会直接影响建图和起步规划。

### 5. 使用真实深度话题对应的相机内参

必须以实际使用的深度图话题对应的 `camera_info` 为准，例如：

```bash
rostopic echo -n 1 /camera/aligned_depth_to_color/camera_info
```

然后把其中的 `fx / fy / cx / cy` 同步写入 `exploration_traj.launch`。不要手填旧分辨率的内参，否则物体点云和深度建图都会偏。

### 6. 检查 TF 是否连通

在 RViz 或通过 `tf_echo` 确认下面几条是否成立：

- `world -> base_link` 平地静止时基本水平
- `base_link -> lidar` 符合真实安装角
- `world -> camera_color_optical_frame` 能正常查询到

如果 `camera_color_optical_frame` 没有连到 `world`，则 `/apexnav/sensor_pose` 不可信，后续物体点云和深度建图都会出问题。

### 7. 先验证固定点规划，再验证自主搜索

迁移到新机器人时建议按下面顺序验证：

1. 先只启动定位、深度、桥接、RViz
2. 检查 TF、深度图、机器人模型显示是否正常
3. 再启动 `exploration_traj.launch`
4. 先验证固定点导航是否能成功生成并执行轨迹
5. 最后再启动 `real_world_test_habitat.py`，验证目标检测和自主搜索

### 8. 起步失败通常不是控制问题，而是初始建图不充分

如果启动后原地点击固定点目标失败，但人工遥控前进一点后又成功，通常说明：

- 起点附近自由空间还没建出来
- 相机视角有限，起点周围存在大量 unknown
- 规划器把 unknown 当成碰撞

这时可以先人工移动一点，或者后续增加“起步前建图预热”动作，而不是一开始就大改控制器。


