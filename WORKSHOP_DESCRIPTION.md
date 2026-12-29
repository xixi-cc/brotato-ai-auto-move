# Steam 创意工坊发布资料 — AI自动走位 / AI Auto Move (`Xixi-AIAutoMove`)

> **推荐标题**：`AI自动走位 / AI Auto Move`
> **推荐标签**：`Utilities`、`GUI`、`New Mechanics`（与游戏自带 `steam_data.json` 标签列表一致）
> **封面图**：`preview.png`（512×512 PNG，< 1MB）
> **发布包**：`dist/Xixi-AIAutoMove.zip`（顶层路径 `mods-unpacked/Xixi-AIAutoMove/...`，纯 GDScript，无 `.dll` / 二进制文件）
> **兼容版本**：Brotato `1.1.15` ~ `1.2.0.8`，ModLoader `6.0.0` ~ `6.3.0`（支持本体与深渊 DLC 全角色）
> **互斥提示**：与原版 `BlackTriangle-FullAutoBot` 互斥，请只启用其中一个。

---

## 一、可直接复制粘贴的创意工坊简介（中英双语）

```text
[h1]AI自动走位 / AI Auto Move (v1.0.0)[/h1]

[b]单 Mod 内置中英双语 · 自动跟随游戏语言，也可在设置中随时切换（Auto / 中文 / English）[/b]
[b]Built-in CN/EN UI · Auto-follows game language, or switch anytime in Options (Auto / 中文 / English)[/b]

[h2]中文介绍[/h2]
基于 Unified Expected-HP Arbiter（统一期望扣血仲裁器）重构的高精度自动走位与可选全自动托管 Mod。纯 GDScript 编写，无任何 `.dll` 或外部程序，开源且安全。

[b]核心特性：[/b]
[list]
[*] [b]独立模块开关 + 自选难度（D0–D6）[/b]：可分别开关「自动走位 / 自动商店 / 自动升级 / 自动开箱 / 手动方向键临时接管」，选好开关后直接点击任意难度开局（不再强制 D6）。
[*] [b]期望扣血仲裁走位（60Hz）[/b]：24 方向 + 原地 + 2 轮二分细化（3.75° 精度），结合慢速弹幕动态预警、残血致死率缩放、墙面真实滑移与卡角脱困（Pin Escape）。
[*] [b]深度实战感知[/b]：冲锋怪蓄力走廊提前让道、Boss/精英动画时间窗（可穿过未激活预警走廊）、细长刀光多段拆解、怪身旋转环绕弹幕（Pivot）、激光射线、刷怪红叉、酸液潭、油潭、地图坑洞与毒果避让，自动过滤幻影弹幕与魅惑友军。
[*] [b]内置收益与路线策略[/b]：安全时自动砍树与追杀宝箱怪、满血积极捡宝箱、炮台/工程流温和守家锚点，并支持开局三选一进化路线（不限 / 异变路线 / 机械路线，主动吃目标果并绕开另一路线果）。
[*] [b]站桩 / 移动增益识别[/b]：士兵、雕像、变色龙在安全期自动站桩输出，来弹瞬间闪避；疾行者等移动增益构筑保持不停步。
[*] [b]64 角色商店/升级策略与 Bug 修复[/b]：保留全角色模板，修复原版真实百分比护甲公式、升级界面刷新失效、开箱武器限制遗漏，并加入温和性价比排序。
[/list]

[b]使用方法：[/b]
[olist]
[*] 确保 Steam 启动选项包含 [code]--enable-mods[/code]。
[*] 难度选择界面底部配置快捷开关与进化路线（机器人图标为总开关），点击任意难度 D0–D6 即可开局。
[*] 局内按 [b]F8[/b] 随时开关 AI 托管；打开 [b]ESC → 设置 → AI自动走位[/b] 可调整全部开关和界面语言。
[/olist]

[b]兼容性提示：[/b]
[list]
[*] 请勿与原版 [i]BlackTriangle-FullAutoBot[/i] 同时启用。
[*] 若同时使用其他自动过商店 / 自动下一波 Mod（如 PCY-AutoNextWave），请关闭其中一方的自动商店功能以免冲突。
[/list]

[hr][/hr]

[h2]English Description[/h2]
A high-precision auto-dodge and optional full-run bot powered by a [b]Unified Expected-HP Arbiter[/b]. Written in pure GDScript (no DLLs or native binaries).

[b]Key Features:[/b]
[list]
[*] [b]Per-Feature Toggles & Any Difficulty (D0–D6)[/b]: Toggle Auto Move, Auto Shop, Auto Level-Up, Auto Crate, and Temporary Manual Override independently. Click any difficulty (D0–D6) to launch.
[*] [b]Expected-HP Arbiter (60Hz)[/b]: 24 headings + stand-still + 2 bisection rounds (3.75° effective resolution), slow-projectile distance lookahead, low-HP lethality scaling, real wall-slide velocity, and pin-escape tangent sliding.
[*] [b]Rich Threat Perception[/b]: Charger dash wind-up corridors, animation hitbox windows (sprint through unarmed telegraphs), segmented blade hitboxes, Pivot-mounted orbiters, laser beams, spawn telegraphs, acid/petrol puddles, holes, poisoned fruits, plus phantom-projectile and charmed-ally filtering.
[*] [b]Built-In Objectives & Evo Routes[/b]: Safe tree cutting, loot-alien chasing, crate pickup even at full HP, turret anchor leash for engineering builds, and selectable evolution route (Any / Mutation / Meca).
[*] [b]Stand-Still & Moving Buff Support[/b]: Soldier, Statue, and Chameleon stand still when safe and dodge immediately on threats; moving-buff builds never stall.
[*] [b]64-Character Build Profiles & Fixes[/b]: Fixes real percentage armor math, level-up reroll detection, crate weapon restrictions, and gentle price-efficiency ordering.
[/list]

[b]How to Use:[/b]
[olist]
[*] Ensure Steam launch options include [code]--enable-mods[/code].
[*] Configure toggles and Evo Route on the bottom bar of the difficulty screen (the robot icon toggles AI on/off), then click any difficulty (D0–D6).
[*] Press [b]F8[/b] anytime in-game to toggle AI, or open [b]ESC > Options > AI Auto Move[/b] for all options and language selection.
[/olist]

[b]Compatibility:[/b]
[list]
[*] Incompatible with the original [i]BlackTriangle-FullAutoBot[/i] — enable only one of them.
[*] If using another auto-next-wave mod, disable auto-shop on one side to avoid conflicts.
[/list]

[hr][/hr]

[h2]License & Credits / 协议与致谢[/h2]
Released under [b]GNU GPL-3.0[/b]. Source code includes full [code]LICENSE[/code] and [code]CREDITS.md[/code].
[list]
[*] [b]Black Triangle / HelpFreedom[/b] — [i]Full Auto Bot[/i] (GPL-3.0), original 64-character bot framework & shop strategies.
[*] [b]boardengineer[/b] — [i]BOTato 2.0[/i] (MIT), Arbiter expected-HP scoring, animation window reading & blade segmentation design.
[/list]
```

---

## 二、使用 `GodotWorkshopUtility.exe` 上传到 Steam 创意工坊步骤

> **重要状态提醒（2026-12-29）**：由于 2026 年 12 月 23 日起的创意工坊安全整治与官方假期，Brotato Steam 创意工坊的新增提交与审核**可能暂时处于关闭状态**（重开后将采用人工审核制）。本发布包已完全按合规要求准备好（纯 GDScript、无 `.dll`、附带 GPL-3.0 `LICENSE` 与 `CREDITS.md`），等官方审核通道重开后按以下步骤提交即可。

1. **确保 Steam 客户端已登录并保持运行**。
2. 已将发布包、封面图与文案资料复制到 `<发布包目录>\`：
   - `Xixi-AIAutoMove.zip`（Mod 发布包）
   - `preview.png`（512×512 PNG，< 1MB）
   - `steam_description_bbcode.txt`（可直接复制粘贴的纯 BBCode 中英双语简介）
   - `WORKSHOP_DESCRIPTION.md`（本说明文件）
3. 打开游戏安装目录下的上传工具：
   `<Brotato安装目录>\GodotWorkshopUtility.exe`
   （确认同目录下已有 `steam_data.json` 和 `steam_api64.dll`）。
4. 在上传工具界面填入：
   - **Select mod file**：选择 `<发布包目录>\Xixi-AIAutoMove.zip`
   - **Select preview image**：选择 `<发布包目录>\preview.png`
   - **Tags**：直接勾选 `Utilities`、`GUI`、`New Mechanics`（源自 `steam_data.json` 官方标签列表：`Characters`、`Weapons`、`Items`、`GUI`、`New Mechanics`、`Reworks`、`Cheats`、`Challenges`、`Utilities`、`Translations`）
   - **Workshop ID**：**首次发布留空**（上传成功后 Steam 会自动生成新 ID，以后更新版本再填入该 ID）
5. 点击 **Upload** 上传（提交即表示同意 Steam 创意工坊协议）。
6. 上传成功后，记下控制台打印的 **Workshop ID**，打开 `https://steamcommunity.com/sharedfiles/filedetails/?id=<WorkshopID>` 编辑条目信息：
   - 标题填：`AI自动走位 / AI Auto Move`
   - 简介粘贴 `steam_description_bbcode.txt` 全文（上方「一、中英双语简介」内容）
   - **先将可见性设为「仅好友 / 隐藏」**，自己订阅并带 `--enable-mods` 启动 Brotato 实测一遍（注意先取消订阅或禁用原版 `BlackTriangle-FullAutoBot`），确认加载与中英文切换完全正常后，再将可见性改为 **「公开」**（或等待官方审核通过）。
