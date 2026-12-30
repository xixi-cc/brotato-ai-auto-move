# Steam 创意工坊发布资料 — AI自动走位 / AI Auto Move (`Xixi-AIAutoMove`)

> **推荐标题**：`AI自动走位 / AI Auto Move`
> **推荐标签**：`Utilities`、`GUI`、`New Mechanics`（与游戏自带 `steam_data.json` 标签列表一致）
> **封面图**：`preview.png`（512×512 PNG，< 1MB）
> **发布包**：`dist/Xixi-AIAutoMove.zip`（顶层路径 `mods-unpacked/Xixi-AIAutoMove/...`，纯 GDScript，无 `.dll` / 二进制文件）
> **兼容版本**：Brotato `1.1.15` ~ `1.2.0.8`，ModLoader `6.0.0` ~ `6.3.0`（支持本体、深渊 DLC 与远古恐慌 DLC）
> **互斥提示**：与原版 `BlackTriangle-FullAutoBot` 互斥，请只启用其中一个。

---

## 一、可直接复制粘贴的创意工坊简介（中英双语）

```text
[h1]AI自动走位 / AI Auto Move (v1.3.0)[/h1]

[b]单 Mod 内置中英双语 · 自动跟随游戏语言，也可在设置中随时切换（Auto / 中文 / English）[/b]
[b]Built-in CN/EN UI · Auto-follows game language, or switch anytime in Options (Auto / 中文 / English)[/b]

[h2]中文介绍[/h2]
基于 Unified Expected-HP Arbiter（统一期望扣血仲裁器）重构的高精度自动走位与可选全自动托管 Mod。纯 GDScript 编写，无任何 `.dll` 或外部程序，开源且安全。

[b]核心特性：[/b]
[list]
[*] [b]零卡顿标量两阶段仲裁器（60Hz）[/b]：18 全速方向 + 6 灵巧微步 + 原地 + 第二阶段 5 支点扇形与二分细化，80+ 怪潮提速 >12×；120 波留出验证集总受击下降 48.1%，砍树率 98.3%，残血吃果率 100%，目标进化果 97.9%，误吃对立果 0。
[*] [b]极简界面与第 1 波选路线弹窗[/b]：移除选角与难度界面的多余控件；第 1 波弹窗内置清晰中文字体（异变 / 机械 / 随机，支持 1 / 2 / 3 快捷键）。
[*] [b]拾取对齐与满血吃果纪律[/b]：修正 ItemPickupArea 与 Hurtbox 的 12px 偏移并加入怪群门控近距漏斗，消除果子/进化果附近徘徊；满血时不误吃普通果（保留满血吃果增益/爆炸道具例外），持有 HungryHungryDinosaur 且高血量时留果给宠物。
[*] [b]战力进攻校准与道具/敌人战术取舍[/b]：DPS 充足时主动拉近输出；护卫友方恐龙蛋并锁定攻击者；优先点杀敌方卵/辅助/治疗/刷怪怪；利用 DocMoth / Garden / 治疗炮台收益区；尊重 Streamer 站立生钱与汽油桶水洼增益；强化砍树坚持度、掉果停留与波末直冲。
[*] [b]64 角色商店/升级策略与 Bug 修复[/b]：保留全角色模板，修复原版真实百分比护甲公式、升级界面刷新失效、开箱武器限制遗漏，并加入温和性价比排序。
[/list]

[b]使用方法：[/b]
[olist]
[*] 确保 Steam 启动选项包含 [code]--enable-mods[/code]。
[*] 第 1 波开局弹窗选择路线（异变 / 机械 / 随机，支持点击或按 1 / 2 / 3）。
[*] 局内按 [b]F8[/b] 随时开关 AI 托管；打开 [b]ESC → 设置 → AI自动走位[/b] 可调整开关（启用 AI / 自动走位 / 自动商店 / 自动升级与开箱）与路线。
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
[*] [b]Zero-Stutter Scalar 2-Stage Arbiter (60Hz)[/b]: 18 full-speed headings + 6 nimble micro-steps + stand-still + Stage-2 pivot fan & bisection, >12x faster in 80+ enemy crowds. Held-out 120-wave benchmark: -48.1% total hits vs v1.1.0, 98.3% tree rate, 100% low-HP fruit pickup, 97.9% target evo pickup, 0 wrong-route fruits.
[*] [b]Minimalist UI & Wave-1 Route Popup[/b]: Clean character/difficulty screens; Wave 1 opens a crisp CJK-font popup (Mutation / Meca / Random, hotkeys 1 / 2 / 3).
[*] [b]Anti-Orbit Pickups & Full-HP Fruit Discipline[/b]: Fixed 12px ItemPickupArea/Hurtbox offset with a crowd-gated close pickup funnel; skips normal fruits at full HP unless full-HP fruit buff/explosion items apply, and saves fruits for HungryHungryDinosaur at high HP.
[*] [b]Calibrated Aggression & Tactical Mastery[/b]: Presses in when build DPS is high; guards friendly DinoEgg pets; prioritizes enemy eggs/buffers/healers/spawners; uses DocMoth, Garden, and Healing Turret zones; honors Streamer stand-still gold and petrol puddle buffs; stronger tree commitment, drop linger, and wave-end rush.
[*] [b]64-Character Build Profiles & Fixes[/b]: Fixes real percentage armor math, level-up reroll detection, crate weapon restrictions, and gentle price-efficiency ordering.
[/list]

[b]How to Use:[/b]
[olist]
[*] Ensure Steam launch options include [code]--enable-mods[/code].
[*] Choose your evolution route at the start of Wave 1 (Mutation / Meca / Random — click or press 1 / 2 / 3).
[*] Press [b]F8[/b] anytime in-game to toggle AI, or open [b]ESC > Options > AI Auto Move[/b] for streamlined toggles (Enable AI / Auto Move / Auto Shop / Auto Level-Up & Crate) and route selection.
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
