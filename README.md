# AprilTag 方块

生成带 AprilTag 的方块、标定板和多方块组合。macOS 版顶部可切换三种模式。

- **单方块**可设置边长、嵌入深度和六个面的码 ID，支持 `tag36h11` 和 `tagStandard41h12`。Windows 版提供单方块模式。
- **标定板**可按行列布置 AprilTag 或 ArUco，也可单独调整码的位置和大小，并开关网格间的黑色方块。SVG 按实际毫米尺寸输出。
- **多方块组合**支持三维摆放。单击方块，拖动 Roll、Pitch 或 Yaw 环以旋转。双击方块，拖动世界 X、Y 或 Z 轴以移动。`⌘N` 新建方块，`⇧⌘C` 切换中心吸附，`⇧⌘E` 切换边缘吸附。相交的方块可在导出时融合。

## Windows 版

从 [Windows 下载页](https://github.com/zheng-honghua/Apriltagcube/releases/tag/v1.1.0-windows) 下载 `AprilTagCube-Windows-x64.zip`，完整解压后打开 `AprilTagCube.exe`。压缩包包含 Python 和 CAD 运行库，运行时无需另外安装。Windows 11 ARM64 可通过 x64 模拟运行。

从源码构建时，使用带 Tcl/Tk 的 Windows x64 Python 3.13，在仓库根目录执行以下命令。

```powershell
python -m pip install -r .\源码\windows-requirements.txt
python .\源码\build_windows.py
```

生成程序位于 `dist/AprilTagCube/`。

## macOS 版

从 [macOS 下载页](https://github.com/zheng-honghua/Apriltagcube/releases/tag/v1.3.0) 下载 `AprilTagCube-macOS-arm64.zip`，解压后打开 `AprilTag方块.app`。适用于 Apple 芯片及 macOS 14 或以上。应用内置导出依赖，采用临时签名，尚未经过 Apple 公证。

源码构建需要 Xcode Command Line Tools 和 [uv](https://docs.astral.sh/uv/getting-started/installation/)。在终端进入仓库目录后运行：

```sh
./源码/安装与构建.command
```

脚本会在当前用户的 Application Support 目录安装 Python 3.13 和 Open CASCADE 运行环境（如果尚未安装），并在仓库根目录生成 `AprilTag方块.app`。双击打开即可。

使用 `./源码/安装与构建.command --portable` 可在 `dist/macos/` 生成自带运行库的应用。

## 导出和打印

- **STEP** 导出带颜色的 AP242 实体装配，适合在 CAD 中查看和编辑。
- **打印 3MF** 将白色方块和黑色码图作为同一个对象的两个零件导出。用 Bambu Studio 导入后，选择实际机型和喷嘴，把两个零件分配到对应的耗材，再切片。黑色嵌件与方块表面齐平。

[60 mm 双色示例](examples/AprilTag_ID0_60mm.3mf) 的六面均为 `tag36h11` ID 0，码图边长 50 mm，嵌入深度 0.8 mm。已用 Bambu Studio 的 P1S、0.4 mm 喷嘴和 0.2 mm 层高预设验证切片，首层和末层均有两色。使用其他参数时，请在切片预览中确认码图完整。

AprilTag 码表取自 [AprilRobotics AprilTag 3.4.5](https://github.com/AprilRobotics/apriltag/tree/v3.4.5)，许可见 [AprilTag-LICENSE.txt](源码/AprilTag-LICENSE.txt)。
ArUco 码表由 OpenCV 4.12 的预定义字典生成，许可见 [OpenCV-LICENSE.txt](源码/OpenCV-LICENSE.txt)。
