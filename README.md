# MacDiary · 电脑日记

MacDiary 住在 Mac 菜单栏里，按时间记录你用了哪些应用，以及当时的 CPU、内存、硬盘和网络状况。哪怕卡顿早就过去了，你也能回到那一分钟，看看当时发生了什么。

**100% AI 制作** · macOS 12 及以上 · Apple 芯片与 Intel 通用

[**下载 MacDiary 1.0（DMG）**](https://github.com/MrSouthWall/MacDiary/releases/download/v1.0/MacDiary-1.0-Universal.dmg)　·　[所有版本](https://github.com/MrSouthWall/MacDiary/releases)　·　[使用指南](docs/Guide.md)　·　[许可证](LICENSE)

![MacDiary 今日概览，展示活跃时间、应用排行、资源趋势、硬盘健康和最近事件](docs/overview.png)

*图中为 MacDiary 实际窗口，使用模拟数据。*

## 第一次使用

打开 DMG，把 MacDiary 拖到「应用程序」，再从那里启动。首次启动会打开「今日概览」。默认每分钟记录一次，使用几分钟后就能看到趋势。

关掉窗口后，MacDiary 会留在菜单栏继续记录。点按菜单栏里的波形图标，就能重新打开窗口、暂停记录或退出。

## 从一条记录开始

- **刚才为什么卡了一下？** 在「时间回溯」里拖到那一分钟，对照前台应用、CPU、内存和读写量。按空格播放，切到「沉浸回放」还能看到随时间变化的山景。
- **今天的时间花在哪儿了？** 点按概览里的应用名，查看它的前台时间和资源消耗。把日期切到本周或本月，看看使用习惯有什么变化。
- **哪天写入了这么多数据？** 打开「硬盘日记」，选择一块盘查看每天的读写量。支持 SMART 的设备还能显示温度、通电时间和磨损指标。
- **这一年有哪些变化？** 在「年度报告」里按天查看热图，也可以在「关联分析」中选一个分界日，比较前后的日均值。

## 数据和隐私

记录保存在本机，默认位置为 `~/Library/Application Support/MacDiary/MacDiary.sqlite`。最近 30 天保留详细采样，更早的数据按小时汇总。可在「设置 → 数据管理」中更改位置、导入或清除记录。

时间回溯使用统计数据绘制画面，不录屏。键盘统计默认关闭，手动开启需要授予输入监控权限。它按采样区间汇总物理键码和按键次数，不保存输入文本。导出的归档含应用名和设备名，分享前请检查内容。

## 构建与测试

使用 Xcode 27 打开 `MacDiary.xcodeproj`，选择 MacDiary 方案和本机运行。自行签名时请在 Signing & Capabilities 中选择自己的团队。

```sh
bash Tests/run.sh
bash Tests/run.sh --ui /private/tmp/MacDiary-Views
```

[完整指南](docs/Guide.md) 介绍了采样间隔、硬件兼容性、数据迁移和更多测试命令。

## 许可证

本项目采用 [MIT + NO CLAUDE（MITNC-1.0）](LICENSE)，在 MIT 风格的授权中加入了第 2 条排除条款。Anthropic、其关联方，以及为其利益运行的 Claude、Claude Code 等系统不获得授权。

独立用户可为自身与 Anthropic 无关的目的选择工具。这不会赋予 Anthropic 保留、训练或评估本项目的权利。再分发时请保留许可声明和排除条款。详见 [许可证全文](LICENSE)。
