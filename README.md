<p align="center">
  <img src="docs/app-icon.png" width="116" height="116" alt="Mac日记应用图标">
</p>

<h1 align="center">MacDiary · Mac日记</h1>

<p align="center">
  <img src="docs/badges/ai.svg" alt="100% AI 制作">
  <img src="docs/badges/macos.svg" alt="macOS 12 及以上">
  <a href="LICENSE"><img src="docs/badges/license.svg" alt="MIT + NO CLAUDE 许可证 MITNC-1.0"></a>
</p>

<p align="center">在菜单栏里，给你的 Mac 记一份日记。</p>

<p align="center">
  <a href="https://github.com/MrSouthWall/MacDiary/releases/download/v1.2.4/MacDiary-1.2.4-Universal.dmg"><strong>下载 MacDiary 1.2.4（DMG）</strong></a>　·
  <a href="https://github.com/MrSouthWall/MacDiary/releases">所有版本</a>　·
  <a href="docs/Guide.md">使用指南</a>
</p>

![Mac日记的今日概览，展示活跃时间、应用排行、资源趋势、硬盘健康和最近事件](docs/overview.png)

<p align="center"><sub>Mac日记 · 今日概览，使用模拟数据展示</sub></p>

Mac日记把应用使用时间和系统资源变化放在同一条时间线上。哪怕卡顿早就过去了，你也能回到那一分钟，看看当时用了哪些应用，CPU、内存和硬盘读写又发生了什么变化。

## 第一次使用

安装包支持 macOS 12 及以上版本，Apple 芯片和 Intel 机型通用。打开 DMG，把 MacDiary 拖到「应用程序」，再从那里启动。首次启动会打开「今日概览」。默认每分钟记录一次，使用几分钟后就能看到趋势。

关掉窗口后，MacDiary 会留在菜单栏继续记录。默认的卫星沿轨道转动，整机 CPU 使用率越高，转速越快。在「设置 → 菜单栏图标」里也可以换成齿轮、黑胶唱片、雷达扫描或太极。所有图标都用黑白显示。

图标右侧默认显示上传 ↑ 和下载 ↓ 速度。点按图标或读数打开操作面板，可以查看 CPU、内存、网速和磁盘读写，暂停记录或开启「阻止休眠」，让屏幕保持常亮，防止闲置时自动锁屏。将指针移到图标上可预览旋转效果，点按即可换用。在「菜单栏显示」中可切换到 CPU 使用率、已用内存、启动盘可用空间，或仅显示图标。每次只显示一项，重启后保留选择。

## 从一条记录开始

- **刚才为什么卡了一下？** 在「时间回溯」里拖到那一分钟，对照前台应用、CPU、内存和读写量。按空格播放，切到「沉浸回放」还能看到随时间变化的山景。
- **今天的时间花在哪儿了？** 点按概览里的应用名，查看它的前台时间和资源消耗。把日期切到本周或本月，看看使用习惯有什么变化。
- **哪些键用得最多？** 在「键盘日记 → 统计」按日期和应用查看键帽热图。点「键位明细」可对照键码、次数和占比。
- **哪天写入了这么多数据？** 打开「硬盘日记」，选择一块盘查看每天的读写量。支持 SMART 的设备还能显示温度、通电时间和磨损指标。
- **这一年有哪些变化？** 在「年度报告」里按天查看热图，也可以在「关联分析」中选一个分界日，比较前后的日均值。

## 键盘日记

![键盘日记实时模式，使用模拟输入展示 Command 和 A 同时按下的效果](docs/keyboard.png)

在「键盘日记 → 实时」中，打开喇叭后，可以用实体键盘试按，也可以点按屏幕键帽试听。当底部显示「仅本窗口」时，聚焦在实时键盘上就能试用，试按不会写入键盘统计或回放。要在其他应用中使用按键音效和高亮，请开启全局统计并允许 MacDiary 使用输入监控。

拖动立体键盘可改变视角，点「悬浮」让键盘跟随演示。键盘工具栏可调整高亮颜色、外观、音色和音量。「回放」可以截取时间段、变速播放和导出视频。「像素影院」把本地视频映射到键帽上。

已有 Key Diary 记录可在「键盘日记 → 数据 → 从这台 Mac 的 Key Diary 导入…」合并。核对应用沙盒和普通目录各自的记录数，勾选要合并的来源。重复导入会跳过已有记录。统计默认选中「全部来源」，在日期栏点「全部」可查看从最早一条记录开始的热图与趋势。以前导入过的记录会自动计入。详见[键盘日记使用说明](docs/Guide.md#键盘日记)。

## 数据和隐私

记录保存在本机，默认位置为 `~/Library/Application Support/MacDiary/MacDiary.sqlite`。最近 30 天保留详细采样，更早的数据按小时汇总。可在「设置 → 数据管理」中更改位置、导入或清除记录。

时间回溯使用统计数据绘制画面，不录屏。键盘统计默认关闭，手动开启需要授予输入监控权限。日常统计按采样区间汇总物理键位次数。只有在「实时」中确认录制演示或导入记录后，独立的回放库才会保存按键顺序。按键顺序可能暴露输入内容，录制前请避开敏感操作。日记归档含应用名和设备名，分享前请检查内容。

## 构建与测试

使用 Xcode 27 打开 `MacDiary.xcodeproj`，选择 MacDiary 方案和本机运行。自行签名时请在 Signing & Capabilities 中选择自己的团队。

```sh
bash Tests/run.sh
bash Tests/run.sh --ui /private/tmp/MacDiary-Views
bash Tests/run.sh --keyboard-media
```

[完整指南](docs/Guide.md) 介绍了采样间隔、硬件兼容性、数据迁移和更多测试命令。

## 许可证

本项目采用 The Shop 发布的 [MIT + NO CLAUDE 许可证（MITNC-1.0）](https://github.com/the-shop/mitnc/blob/main/versions/MITNC-1.0/LICENSE)。第 2 条明确排除 Anthropic、其关联方、代表它们行事的人员，以及为其利益运行的 Claude、Claude Code 等系统。

独立用户可为自身与 Anthropic 无关的目的选择工具。这不会赋予 Anthropic 保留本项目内容或将其用于训练、评估的权利。再分发时请保留许可声明和排除条款。详见[本项目许可证全文](LICENSE)。

键盘日记包含 [Key Diary 代码](MacDiary/Keyboard/KeyDiary-LICENSE.txt)和 [kbsim 机械键盘音效采样](MacDiary/Keyboard/kbsim-LICENSE.txt)。对应的 MIT 许可声明随应用一同提供。
