# IP Camera (iOS) — 640×480 低延迟局域网摄像头

专为饼干检测项目设计，接口与 Android「IP Webcam」兼容，`Python/camera_capture.py` 无需任何改动。

## 功能（仅此而已）

- 后置相机 640×480 @30fps 采集，持续 JPEG 编码，只保留最新一帧（无缓冲积压）
- 内置 HTTP 服务，端口 **8080**：
  - `GET /shot.jpg` — 单帧抓拍，返回最新编码帧（延迟 ≈ 1 帧间隔 + 编码 + Wi-Fi 传输，局域网内通常几十毫秒）
  - `GET /videofeed` — MJPEG 实时流（浏览器 / OpenCV `VideoCapture` 可直接打开）
  - `GET /` — 浏览器预览页
- 屏幕常亮、界面显示本机 IP 和两个地址，无其他功能

## 在 Mac 上编译安装

1. 把整个 `IPCamera` 文件夹拷到 Mac，双击打开 `IPCamera.xcodeproj`（需 Xcode 15 或更新）。
2. 左侧选中项目 → TARGETS「IPCamera」→ **Signing & Capabilities**：
   - Team 选你的 Apple ID（个人免费账号即可）；
   - 若 Bundle Identifier `com.biscuit.IPCamera` 冲突，改成任意唯一值。
3. iPhone 用数据线连 Mac，顶部运行目标选你的 iPhone，按 **Cmd+R** 运行。
4. 首次运行：
   - iPhone 上「设置 → 通用 → VPN与设备管理」信任开发者证书（免费账号需要）；
   - App 弹出相机权限 → 允许；本地网络权限 → 允许。
5. 免费账号签名 7 天有效，过期后重新 Cmd+R 安装一次即可（付费开发者账号 1 年）。

> 注意：App 必须保持在前台且屏幕点亮（App 已自动禁止锁屏），iPhone 与电脑连同一 Wi-Fi。

## 与检测项目对接

App 界面会显示形如 `http://192.168.1.100:8080/shot.jpg` 的地址，直接替换原 IP Webcam 地址：

```bat
python Python\camera_capture.py --url "http://192.168.1.100:8080/shot.jpg" --out "Images\original\current.jpg"
```

- 单帧接口返回的就是 640×480 横向 JPEG，`letterbox` 不会再缩放。
- 视频流地址为 `http://192.168.1.100:8080/videofeed`，`camera_capture.py` 的备用流抓帧路径同样可用。
- 建议给 iPhone 在路由器上绑定静态 IP，避免地址变化。

## 延迟说明

- 采集→编码在手机上逐帧完成，`/shot.jpg` 永远返回"最新"一帧，不存在排队旧帧；
- MJPEG 推流对慢客户端直接丢帧，延迟不会累积；
- 实际端到端延迟主要由 Wi-Fi 质量决定，建议手机和电脑都连 5GHz 频段、靠近路由器。

## 文件结构

```
IPCamera/
├── IPCamera.xcodeproj/project.pbxproj
└── IPCamera/
    ├── IPCameraApp.swift      # SwiftUI 界面 + 预览
    ├── CameraStreamer.swift   # 640×480 采集 + JPEG 编码 + 最新帧缓存
    └── HTTPServer.swift       # Network.framework 实现的 HTTP/MJPEG 服务
```
