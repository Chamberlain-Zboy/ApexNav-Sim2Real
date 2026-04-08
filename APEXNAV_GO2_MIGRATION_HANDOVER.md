# ApexNav 从同事环境迁移到当前主机并部署 GO2 的交接与排障总结

本文档面向已经了解 ApexNav、ROS、GO2 基本链路的维护者，目标不是重复部署命令，而是回答下面 3 个问题：

1. 同事原来的项目迁到当前主机后，真正遇到了哪些问题。
2. 这些问题分别为什么会发生，后来是怎么解决的。
3. 当前这套 GO2 版本的 ApexNav，稳定基线是什么，后面应该如何理解和继续维护。

如果你只想按当前稳定方式启动，请优先看 `real_world_test_example/GO2_CONDA_DEPLOY.md`。  
如果你想理解 ApexNav 是如何从仿真迁到真机的，请看根目录另一份文档 `APEXNAV_SIM2REAL_DEEP_DIVE.md`。

这里特别说明一下分工：

- 本文保留具体 bug、报错、现象、根因、解决方式。
- `APEXNAV_SIM2REAL_DEEP_DIVE.md` 只讲系统结构、传感器链路和代码逻辑差异，不再重复这些排障个案。

---

## 1. 当前稳定部署架构

当前仓库已经不再以同事最初的 Docker 工作流为主，而是收口成了：

- 主机端：
  - `conda` 环境 `apexnav-real`
  - ApexNav 代码、VLM 四服务、真机感知节点、真机规划节点、RViz
- GO2 端：
  - ROS Master
  - Livox 驱动
  - FAST_LIO
  - RealSense
  - Unitree 底层控制网络接口

当前实机链路可以概括成：

```text
GO2: Livox + FAST_LIO + RealSense + ROS Master
   -> /Odometry + TF + RGB/Depth

主机:
  run_go2_platform_bridge_real.sh
   -> /apexnav/odom
   -> /apexnav/sensor_pose
   -> /cmd_vel -> go2_control_bridge -> GO2

  run_real_perception.sh
   -> /apexnav/perception/color/image_raw
   -> /apexnav/perception/aligned_depth_to_color/image_raw
   -> /detector/detect_img
   -> /detector/clouds_with_scores
   -> /blip2/cosine_score

  run_exploration_real.sh
   -> exploration_node
   -> traj_server
   -> /planning/trajectory
   -> /cmd_vel
```

和同事最初方案相比，当前稳定版本有 5 个本质变化：

1. Docker 被 `conda` 工作流替代。
2. GO2 平台桥接被收口到 `scripts/run_go2_platform_bridge_real.sh`。
3. 真实传感器输入统一桥接到 ApexNav 需要的 `/apexnav/*` 语义。
4. 真机默认支持自动启动 VLN，不再必须靠 RViz 点 `2D Nav Goal`。
5. 真机感知、建图、控制链路都增加了为 GO2 和 RealSense 做的鲁棒性适配。

---

## 2. 迁移中遇到的问题与解决方式

这一节按模块整理，不按时间线写。

### 2.1 环境与依赖

#### 问题 1：同事方案依赖 Docker，迁到当前主机后维护成本太高

现象：

- 原始文档大量依赖 Docker 容器、`docker exec`、容器内 `roson` 等约定。
- 同一台主机上既要管 ROS、GPU、X11，又要管容器网络和卷挂载，调试成本很高。

根因：

- 原方案把 Python 依赖、ROS 工作区、VLM 服务、GUI 显示都包在 Docker 里，适合“固定实验环境”，不适合当前这种频繁排障的真机部署。

解决：

- 重建为 `conda` 环境 `apexnav-real`。
- 新增并收口了这套主机侧脚本：
  - `scripts/setup_conda_real.sh`
  - `scripts/activate_apexnav_real.sh`
  - `scripts/build_catkin_real.sh`
  - `scripts/check_apexnav_real.sh`

结论：

- 当前主机默认工作流已经是 `conda` 版，不再以 Docker 为准。

#### 问题 2：`cv_bridge`、Python 包和 ROS 依赖在 Conda 环境里容易不齐

现象：

- `real_world_test_habitat.py` 起不来。
- `cv2`、`numpy`、`cv_bridge` 相关导入报错。

根因：

- 真实感知节点既需要 ROS Python 包，也需要 `opencv-python`、`numpy`、`cv_bridge` 同时兼容。
- Conda 和系统 ROS 混用时，最容易出现 ABI 和包路径问题。

解决：

- 通过 `scripts/bootstrap_cv_bridge.sh` 在仓库内拉取并编译 `vision_opencv`。
- 通过 `scripts/run_real_perception.sh` 启动前显式检查：
  - ROS Master 是否可达
  - `numpy` / `cv2` 是否能正确导入

结论：

- 真实感知节点不是“能 import 就行”，而是必须保证 ROS 包和 Conda 包同时匹配。

#### 问题 3：`exploration_node` 存在已知最终链接问题

现象：

- `catkin_make` 最后一阶段偶发失败。
- 但其他目标已经编译完成，失败集中在 `exploration_node` 最终链接。

根因：

- 当前环境存在一个已知的 `exploration_node` 与 `libcurl` 的最终链接问题。

解决：

- `scripts/build_catkin_real.sh` 已内置自动识别并调用 `scripts/relink_exploration_node.sh` 重链。

结论：

- 当前仓库已经把这个问题收口进构建脚本，不需要手工修。

---

### 2.2 ROS 网络与主从机

#### 问题 4：多个终端“闪退”，本质上是 ROS Master 不通

现象：

- 终端 2、3、4、5 看起来像“脚本闪退”。
- `rostopic hz` 报 `Unable to communicate with master!`
- `real_world_node.log`、`roslaunch` 日志里出现 `Connection refused`。

根因：

- 不是 ApexNav 节点本身崩了，而是 GO2 侧 ROS Master 没启动、没连通，或者主机终端没正确导出：
  - `ROS_MASTER_URI`
  - `ROS_IP`
  - `ROS_HOSTNAME`

解决：

- 明确把 GO2 设为 ROS Master。
- 主机每个终端统一先执行：

```bash
export ROS_MASTER_URI=http://192.168.123.18:11311
export ROS_IP=$(hostname -I | awk '{print $1}')
unset ROS_HOSTNAME
```

- 必要时把 GO2 地址写入 `/etc/hosts`。

结论：

- 当前这套系统里，大量“终端闪退”首先都要按“网络不通”排查，而不是先怀疑算法节点崩溃。

---

### 2.3 TF 与话题桥接

#### 问题 5：GO2 原始话题语义和 ApexNav 需要的语义不一致

现象：

- GO2 侧明明有 `/Odometry`、RGB、Depth，但 ApexNav 仍然不工作。
- 规划器起不来，或者建图明显不对。

根因：

- ApexNav 真机最小依赖不是“任意里程计和任意深度图”，而是语义明确的 4 类输入：
  - `/apexnav/odom`
  - `/apexnav/sensor_pose`
  - RGB
  - 与 RGB 对齐的 Depth
- GO2 原始 `/Odometry` 只能代表定位参考位姿，不等于 ApexNav 真正需要的机器人中心位姿和相机位姿。

解决：

- 新增并收口 `scripts/go2_fastlio_bridge.py`。
- 由 `scripts/run_go2_platform_bridge_real.sh` 负责：
  - `/Odometry -> /apexnav/odom`
  - `TF(world -> camera_color_optical_frame) -> /apexnav/sensor_pose`
  - 启动可选的 GO2 底层控制桥

结论：

- 迁移到任何真实机器人平台，最先要对齐的是“话题语义”和“TF 语义”，不是先改算法。

#### 问题 6：`/apexnav/sensor_pose` 不能直接偷懒用 base pose

现象：

- 建图高度过滤异常。
- 目标点云位置漂。
- RViz 里看起来机器人和相机视角对不上。

根因：

- `sensor_pose` 应该表示相机在世界系下的位姿，而不是 `base_link` 的位姿。
- 真实系统里相机有安装外参、俯角、相机光学坐标系旋转，这些都不能忽略。

解决：

- 平台桥显式读取：
  - `base_link -> camera_link`
  - `camera_link -> camera_color_optical_frame`
- 再结合里程计计算相机世界位姿。

结论：

- `/apexnav/sensor_pose` 是真机链路里最关键但也最容易被忽略的一个接口。

#### 问题 7：相机俯角不对会直接导致建图和 frontier 错

现象：

- `MapROS Filter` 中大量 `height_kept=0`
- 连续报：
  - `No coverable frontier`
  - `No passable frontier`
- 建图只出局部一块，或者 RViz 没有有效地图

根因：

- 相机实际朝向与配置中的 `base_to_camera_pitch` 不一致。
- 深度点投影到世界系后，大量点被落在地面以下或过滤范围外。

解决：

- 在 GO2 bridge 默认配置中补了真实机身安装俯角。
- 最终当前机器上稳定可用的是：
  - `BASE_TO_CAMERA_PITCH=0.35`
  - `FLATTEN_BASE_ROLL_PITCH=true`

结论：

- 你们这次最典型的“建图不对”并不是前沿搜索逻辑坏了，而是相机外参和 2D 规划参考系没对齐。

---

### 2.4 VLM 服务与感知节点

#### 问题 8：VLM 服务“脚本返回了”，但不代表模型真的可用

现象：

- 运行 `./scripts/run_vlm_real.sh` 后终端马上返回。
- `nvidia-smi` 没明显变化，怀疑四个模型没起。

根因：

- 早期最容易误判“后台进程起了但端口还没 ready”。
- BLIP2 首次启动还会有较长模型准备时间。

解决：

- 当前 `scripts/run_vlm_real.sh` 已经改成：
  - 先杀旧端口
  - 后台拉起四个服务
  - 轮询端口直到真正 ready
  - 超时或子进程失败时打印对应日志

结论：

- 现在判断四个模型是否可用，优先看端口和日志，不要只看显存。

#### 问题 9：主机终端 4 感知节点会闪退

现象：

- 运行 `run_real_perception.sh` 后终端直接退出。
- `/detector/detect_img`、`/blip2/cosine_score`、桥接后的 RGB/Depth 都没消息。

根因：

- 终端 4 不是一个“无条件常驻脚本”，它会在启动前检查多个前提：
  - ROS Master 是否可达
  - Python 依赖能否导入
  - 图像桥是否收到数据
- 任意一项失败，脚本会直接退出。

解决：

- 当前脚本已经在失败时明确打印原因和 hint。
- 启动顺序被明确为：
  1. GO2 侧 roscore / Livox / FAST_LIO / RealSense
  2. 主机 VLM
  3. 主机平台桥
  4. 主机感知节点
  5. 主机规划节点

结论：

- 终端 4 “闪退”通常不是 Python 代码随机崩，而是前置依赖不成立。

#### 问题 10：`detect_img` 和 BLIP2 分数曾经突然消失

现象：

- 之前 RViz 里能看到检测框，后来突然没有了。
- `rostopic hz /detector/detect_img` 显示 `no new messages`
- `rostopic hz /blip2/cosine_score` 也没有数据

根因：

- 真实部署里原始 raw 图像链路不稳定。
- 感知节点没拿到连续的 RGB/Depth，后续检测与 ITM 都不会继续跑。

解决：

- 当前 `scripts/run_real_perception.sh` 默认启用了本地 compressed 图像桥：
  - 从 `/camera/color/image_raw/compressed` 解压到 `/apexnav/perception/color/image_raw`
  - 从 `/camera/aligned_depth_to_color/image_raw/compressedDepth` 解压到 `/apexnav/perception/aligned_depth_to_color/image_raw`
- 同时显式等待桥接后话题真正收到图像。

结论：

- 当前版本里，感知侧稳定性的核心不是 VLM 本身，而是图像输入链路是否持续稳定。

#### 问题 11：感知是否正常，不能只看一个话题

当前判断感知是否正常，至少要同时满足：

- `/apexnav/perception/color/image_raw` 有消息
- `/apexnav/perception/aligned_depth_to_color/image_raw` 有消息
- `/detector/detect_img` 有消息
- `/detector/clouds_with_scores` 有消息
- `/blip2/cosine_score` 有消息
- `~/.ros/log/real_world_node.log` 没有持续报错

结论：

- 检测框没了，不一定是 detector 挂了；可能是前面的 RGB/Depth 桥断了。

---

### 2.5 建图与前沿搜索

#### 问题 12：最初 RViz 空白，没有可视化建图

现象：

- RViz 能打开，但地图层没有有效内容。
- `/grid_map/occupied` 有时有消息，但 `/grid_map/depth_cloud` 没新消息。

根因：

- 规划节点的深度输入没有真正接上，或接上后深度投影全部被高度过滤掉了。

解决：

- 规划默认改成消费本地桥接后的深度：
  - `/apexnav/perception/aligned_depth_to_color/image_raw`
- 并增加：
  - 自动读取当前 `camera_info`
  - 相机高度辅助地面估计
  - 更宽容的 frontier 搜索时间和 unknown 策略

结论：

- “RViz 没图”首先要查深度投影是否成立，而不是先改前沿参数。

#### 问题 13：启动就提示探索完成，但实际上根本没探索

现象：

- 一启动就出现 `Finish exploration!`
- 或者很快进入 `No coverable frontier`

根因：

- 初始建图不够，起点周围自由空间还没被建立出来。
- 早期版本在启动 warmup 阶段过早把“无 frontier”当成“探索结束”。

解决：

- 在真实 FSM 中增加启动 warmup 重试窗口。
- 在没有真正执行过轨迹前，遇到 `No frontier` 先重试，而不是立刻结束。

结论：

- 真机上“刚启动就 finish”通常不是真结束，而是初始建图还没热起来。

#### 问题 14：`height_kept=0`、`No coverable frontier` 是这次最关键的地图错误信号

现象：

- 日志中连续出现：
  - `height_kept=0`
  - `after_outlier=0`
  - `No coverable frontier`

根因：

- 深度点都落在了过滤区间外，或者全部被当成地面以下点删掉了。
- 常见原因有：
  - 相机俯角错
  - 相机高度设置错
  - 深度输入不是对齐到彩色相机的那一路

解决：

- 调整相机俯角和高度估计。
- 放宽真实模式下的高度过滤。
- 保证深度和 RGB 真正对齐。

结论：

- 这是“地图输入错”的典型症状，不是 frontier 算法本体错。

---

### 2.6 自动启动与状态机

#### 问题 15：原始流程需要在 RViz 点 `2D Nav Goal` 才开始

现象：

- 规划节点启动后停在等待触发状态。
- 必须手工点 RViz 的 `2D Nav Goal` 才进入 VLN。

根因：

- 原始真实轨迹流程沿用了仿真中的手动触发习惯。

解决：

- 真实 FSM 默认开启：
  - `auto_start_vln=true`
  - `auto_start_delay=1.0`
- 当前逻辑是：
  - 启动
  - 等待必要输入 ready
  - 等待初始扫描结束
  - 自动转入 `PLAN_TRAJ`

结论：

- 现在默认不需要在 RViz 手工点 `2D Nav Goal`。

#### 问题 16：一开始 GO2 不动，人工转一下才会动

现象：

- 系统起起来了，但 GO2 原地不动。
- 人工转动或人为让它移动后，规划反而开始正常。

根因：

- 这通常不是“控制器完全坏了”，而是：
  - 初始视野太窄，起点周围 unknown 太多
  - 初始建图不足
  - 真实系统缺少仿真里那种天然全局观测

解决：

- 在 `traj_server` 中加入初始化扫描动作。
- 当前版本支持程序控制的预扫描，不再完全依赖手工推动。

结论：

- 真机起步难，很多时候本质是“先得把初始可通行空间看出来”。

---

### 2.7 轨迹跟踪与 GO2 底层控制

#### 问题 17：GO2 会扭来扭去，但不真正前进

现象：

- 日志里能看到规划在不断给轨迹。
- GO2 实际表现为左右扭、偶尔挪一点、然后又停。

根因：

- 真正的主矛盾不是 TSP 慢，而是执行层频繁出现：
  - `Odom far from traj after grace period. Stop!!!`
- 每次 stop 后，FSM 又进入新一轮 `PLAN_TRAJ -> EXEC_TRAJ -> REPLAN`。
- 同时 GO2 底层对小角速度存在“身体摆动但不迈腿”的真实死区。

解决：

- 真机控制链加入了：
  - 更大的角速度上限
  - 最小转向角速度
  - 转向时最小前进速度
  - 指令平滑
  - 更适合 GO2 的初始化扫描

结论：

- “扭来扭去”不是单纯规划问题，而是规划、轨迹跟踪、底层步态三者共同作用的结果。

#### 问题 18：到目标后不停止，或者到目标后还转圈

现象：

- 目标已经明显接近，但 GO2 还在继续绕。
- 或者目标到了以后仍然继续旋转。

根因：

- 早期 stop 流程没有彻底清空 active trajectory 和 target-angle 状态。

解决：

- `traj_server stopCallback()` 现在会同时：
  - 清空 `receive_traj_`
  - 清空 `has_target_angle_`
  - 立即发零 `cmd_vel`

结论：

- 现在 stop 是“真停”，不是只停掉一部分逻辑。

#### 问题 19：TSP 重规划频率是不是太慢

现象：

- 主观上觉得全局换目标慢。

排查后结论：

- 当前问题的主因不是 TSP 计算慢。
- 从日志看，TSP 已经在较频繁地被重新触发，而且单次 TSP 求解耗时很短。
- 真正打断系统表现的是执行层反复 stop 和 replanning。

结论：

- 当前阶段不要把主要精力放在“继续提高 TSP 频率”，而要优先盯紧：
  - 轨迹跟踪误差
  - GO2 底层执行死区
  - `odom far from traj`

---

### 2.8 段错误与稳定性修复

#### 问题 20：`FrontierMap2D` 偶发段错误

现象：

- `exploration_node` 偶发在 frontier 搜索时崩溃。
- 调用栈落在 `searchFrontiers()`、`expandFrontier()` 一类函数。

根因：

- frontier 扩展过程中存在边界访问风险。

解决：

- 对 `FrontierMap2D` 相关搜索和 frontier 操作增加边界保护。

结论：

- 这类问题不是“地图不好导致算法退出”，而是明确的越界稳定性 bug。

#### 问题 21：`SDFMap2D::inputDepthCloud2D()` 偶发段错误

现象：

- 调用栈落在 `MapROS::depthPoseCallback -> SDFMap2D::inputDepthCloud2D`

根因：

- 深度点写入 map update 区域时存在边界保护不足。

解决：

- 对 `SDFMap2D` 及相关 update/clear inflate 链路增加边界保护。

结论：

- 当前版本已经针对这类偶发 segfault 做了补强。

---

## 3. 本次迁移实际做过的关键适配

从“论文仿真工程”到“当前 GO2 真机工程”，这次不是只改了几个 launch，而是做了下面这些真正的适配。

### 3.1 工作流层

- Docker 改为 Conda
- 新增一套 `run_*_real.sh` 脚本收口启动方式
- 构建、检测、重链都脚本化

### 3.2 平台层

- 新增 GO2 平台桥，统一接管：
  - odom 桥接
  - 相机位姿桥接
  - `/cmd_vel -> GO2` 底层控制桥

### 3.3 感知层

- 新增 compressed 图像桥，修复 raw 链路不稳定问题
- 感知启动前加入显式前提检查
- 自动读取相机内参，避免分辨率切换后手工改 `fx fy cx cy`

### 3.4 规划层

- 真实 FSM 支持自动启动 VLN
- 加入启动 warmup 重试，避免“刚启动就 finish”
- 放宽真实模式下 frontier 搜索、unknown 和局部目标 fallback

### 3.5 控制层

- `traj_server` 增加初始化扫描完成信号
- 初始扫描逻辑改得更适合 GO2
- stop 行为改成真正全停
- 增加更适合 GO2 的转向和跟踪参数

### 3.6 稳定性层

- `FrontierMap2D` 越界保护
- `SDFMap2D` 边界保护
- 若干真实部署特有的启动和桥接失败显式报错

---

## 4. 当前稳定运行基线

下面这些是当前版本建议默认遵守的基线。

### 4.1 软件基线

- 主机环境：`conda activate apexnav-real`
- 编译输出：`build_real/`、`devel_real/`、`install_real/`
- 主机侧所有启动统一走 `scripts/run_*_real.sh`

### 4.2 网络基线

- GO2 做 ROS Master
- 主机每个终端都显式设置 `ROS_MASTER_URI` 和 `ROS_IP`

### 4.3 话题基线

- `/apexnav/odom`
- `/apexnav/sensor_pose`
- `/apexnav/perception/color/image_raw`
- `/apexnav/perception/aligned_depth_to_color/image_raw`
- `/cmd_vel`

### 4.4 当前真机理解读

请把当前系统理解成：

- ApexNav 的核心探索思想仍然是原论文逻辑
- 真机版本额外多出来的是：
  - 输入桥接
  - 实时建图过滤
  - 连续轨迹跟踪
  - GO2 底层控制兼容

因此如果真机表现异常，优先怀疑顺序通常应该是：

1. ROS 网络
2. TF 与话题语义
3. RGB/Depth 输入
4. 相机外参和建图过滤
5. 控制执行层
6. 最后才是探索策略本身

### 4.5 当前建议的稳定启动顺序

虽然详细命令已经放在 `real_world_test_example/GO2_CONDA_DEPLOY.md`，但这里仍然给出当前默认顺序，作为交接基线：

1. GO2 侧启动 `roscore`
2. GO2 侧启动 Livox
3. GO2 侧启动 FAST_LIO
4. GO2 侧启动 RealSense
5. 主机侧启动 VLM 四服务
6. 主机侧启动 GO2 平台桥接
7. 主机侧启动感知节点
8. 主机侧启动规划与轨迹跟踪
9. 主机侧按需启动 RViz 和录像

之所以强调这个顺序，是因为当前大多数“节点闪退”“没有检测框”“没有地图”“规划直接退出”，都不是随机 bug，而是前置链路没 ready。

---

## 5. 仍然存在的风险与注意事项

当前系统已经能跑起来，但还远远不能说“完全工业级稳定”。

### 5.1 GO2 跟踪误差仍然是主风险

- 轨迹大方向可能是对的，但执行层仍可能因为偏差较大而反复 stop/replan。
- 这会让系统看起来像“探索策略不对”，但根因常常在控制闭环。

### 5.2 RealSense 高分辨率高帧率不一定更好

- 更高清晰度会增加带宽、延迟和整体负载。
- 当前实机不是无脑追求最高像素，而是要平衡：
  - 画面清晰度
  - 建图稳定性
  - 感知实时性

### 5.3 `No passable frontier` 往往不是 frontier 算法坏了

- 这个错误更多时候表示：
  - 地图输入不对
  - 自由空间没建出来
  - 起点附近 unknown 太多

### 5.4 TSP 不是当前主瓶颈

- 当前更大的问题仍然是执行层震荡和轨迹打断。

### 5.5 ROS Master 一断，全链路都会像“集体闪退”

- 这类问题极具迷惑性，后续维护时要始终优先排查主从机连通性。

---

## 6. 关键实现文件索引

下面这些文件是当前迁移成果的主入口，后续排障优先从这里读：

- `scripts/run_vlm_real.sh`
  - VLM 四服务启动、端口等待、日志输出
- `scripts/build_catkin_real.sh`
  - Conda 环境下真实工作区编译入口
- `scripts/relink_exploration_node.sh`
  - `exploration_node` 已知链接问题自动修复
- `scripts/run_go2_platform_bridge_real.sh`
  - GO2 平台桥接统一入口
- `scripts/go2_fastlio_bridge.py`
  - `/Odometry -> /apexnav/odom` 与 `/apexnav/sensor_pose` 的桥接实现
- `scripts/run_real_perception.sh`
  - 真机感知节点与图像桥接入口
- `real_world_test_example/real_world_test_habitat.py`
  - 真机感知前端、检测框发布、目标点云和 BLIP2 分数发布
- `scripts/run_exploration_real.sh`
  - 真机规划主入口、自动内参解析、真实参数注入
- `src/planner/exploration_manager/src/exploration_fsm_traj.cpp`
  - 真机状态机、自动启动、重规划、安全停逻辑
- `src/planner/trajectory_manager/src/traj_server.cpp`
  - 初始化扫描、轨迹跟踪、stop、目标角旋转、`cmd_vel` 输出
- `src/planner/plan_env/src/map_ros.cpp`
  - 真实深度建图、过滤、同步和对象点云接入
- `src/planner/plan_env/src/frontier_map2d.cpp`
  - frontier 搜索与越界保护
- `src/planner/plan_env/src/sdf_map2d.cpp`
  - 深度点写图与边界保护

---

## 7. 交接结论

把同事的 ApexNav 项目迁到当前主机并部署到 GO2，上面真正难的不是“把代码拷过来”，而是把一套原本主要面向仿真和 Docker 的系统，改造成一套能稳定接真实传感器、真实里程计、真实底层控制的系统。

这次迁移最终证明了 3 件事：

1. ApexNav 的核心语义探索算法可以复用到真机。
2. 真机落地时最难的不是语义模型本身，而是定位、建图、TF 语义和控制闭环。
3. 当前仓库已经完成第一轮可运行的 GO2 适配，但后续若要继续提升体验，优先方向仍然是执行稳定性，而不是继续堆更多感知模型。
