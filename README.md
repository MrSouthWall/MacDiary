<p align="center">
  <img src="MacDiary/Assets.xcassets/AppIcon.appiconset/MacDiary-256-1x.png" width="116" height="116" alt="Mac日记应用图标">
</p>

<h1 align="center">MacDiary · Mac日记</h1>

<p align="center">
  <img src="docs/badges/ai.svg" alt="100% AI 制作">
  <img src="docs/badges/macos.svg" alt="macOS 12 及以上">
  <a href="LICENSE"><img src="docs/badges/license.svg" alt="MIT + NO CLAUDE 许可证 MITNC-1.0"></a>
</p>

<p align="center">在菜单栏里，给你的 Mac 记一份日记。</p>

<p align="center">
  <a href="https://github.com/MrSouthWall/MacDiary/releases/download/v1.1/MacDiary-1.1-Universal.dmg"><strong>下载 MacDiary 1.1（DMG）</strong></a>　·
  <a href="https://github.com/MrSouthWall/MacDiary/releases">所有版本</a>　·
  <a href="docs/Guide.md">使用指南</a>
</p>

![Mac日记的今日概览，展示活跃时间、应用排行、资源趋势、硬盘健康和最近事件](docs/overview.png)

<p align="center"><sub>Mac日记 · 今日概览，使用模拟数据展示</sub></p>

Mac日记把应用使用时间和系统资源变化放在同一条时间线上。哪怕卡顿早就过去了，你也能回到那一分钟，看看当时用了哪些应用，CPU、内存和硬盘读写又发生了什么变化。

## 第一次使用

安装包支持 macOS 12 及以上版本，Apple 芯片和 Intel 机型通用。打开 DMG，把 MacDiary 拖到「应用程序」，再从那里启动。首次启动会打开「今日概览」。默认每分钟记录一次，使用几分钟后就能看到趋势。

关掉窗口后，MacDiary 会留在菜单栏继续记录。默认的卫星沿轨道转动，整机 CPU 使用率越高，转速越快。在「设置 → 菜单栏图标」里也可以换成齿轮、黑胶唱片、雷达扫描或太极。所有图标都用黑白显示。

图标右侧默认显示上传 ↑ 和下载 ↓ 速度。点按图标或读数打开操作面板，可以查看 CPU、内存、网速和磁盘读写，暂停记录或阻止电脑休眠。将指针移到图标上可预览旋转效果，点按即可换用。在「菜单栏显示」中可切换到 CPU 使用率、已用内存、启动盘可用空间，或仅显示图标。每次只显示一项，重启后保留选择。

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

本项目采用 The Shop 发布的 [MIT + NO CLAUDE 许可证（MITNC-1.0）](https://github.com/the-shop/mitnc/blob/main/versions/MITNC-1.0/LICENSE)。第 2 条明确排除 Anthropic、其关联方、代表它们行事的人员，以及为其利益运行的 Claude、Claude Code 等系统。

独立用户可为自身与 Anthropic 无关的目的选择工具。这不会赋予 Anthropic 保留本项目内容或将其用于训练、评估的权利。再分发时请保留许可声明和排除条款。详见[本项目许可证全文](LICENSE)。
