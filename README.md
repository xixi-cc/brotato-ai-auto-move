# AI自动走位 / AI Auto Move (`Xixi-AIAutoMove`)

![AI Auto Move](preview.png)

> **单 Mod 内置中英双语（Auto / 中文 / English）· 纯 GDScript，无 `.dll` 或任何二进制文件**  
> **Built-in CN/EN UI (Auto / 中文 / English) · Pure GDScript, zero DLLs or native binaries**

基于 **Unified Expected-HP Arbiter（统一期望扣血仲裁器）** 重构的 Brotato 高精度自动走位与可选全自动托管 Mod。  
A high-precision auto-dodge and optional full-run bot for Brotato powered by a **Unified Expected-HP Arbiter**.

---

## 核心特性 / Key Features

### 中文
- **独立模块开关 + 自选难度（D0–D6）**：可分别开关「自动走位 / 自动商店 / 自动升级 / 自动开箱 / 手动方向键临时接管」，选好开关后点击任意难度即可开局（不再强制 D6）。
- **期望扣血仲裁走位（60Hz）**：24 方向 + 原地 + 2 轮二分细化（3.75° 精度），结合慢速弹幕动态预警、残血致死率缩放、墙面真实滑移与卡角脱困（Pin Escape）。
- **深度实战感知**：冲锋怪蓄力走廊提前让道、Boss/精英动画时间窗（可穿过未激活预警走廊）、细长刀光多段拆解、怪身旋转环绕弹幕（Pivot）、激光射线、刷怪红叉、酸液潭、油潭、地图坑洞与毒果避让，自动过滤幻影弹幕与魅惑友军。
- **内置收益与路线策略**：安全时自动砍树与追杀宝箱怪、满血积极捡宝箱、炮台/工程流温和守家锚点，支持开局三选一进化路线（不限 / 异变路线 / 机械路线，主动吃目标果并绕开另一路线果）。
- **站桩 / 移动增益识别**：士兵、雕像、变色龙在安全期自动站桩输出，来弹瞬间闪避；疾行者等移动增益构筑保持不停步。
- **64 角色商店/升级策略与 Bug 修复**：保留全角色模板，修复真实百分比护甲公式、升级界面刷新失效、开箱武器限制遗漏，并加入温和性价比排序。

### English
- **Per-Feature Toggles & Any Difficulty (D0–D6)**: Independently toggle Auto Move, Auto Shop, Auto Level-Up, Auto Crate, and Temporary Manual Override, then click any difficulty (D0–D6) to start.
- **Expected-HP Arbiter (60Hz)**: 24 headings + stand-still + 2 bisection rounds (3.75° effective resolution), slow-projectile distance lookahead, low-HP lethality scaling, real wall-slide velocity, and pin-escape tangent sliding.
- **Rich Threat Perception**: Charger dash wind-up corridors, animation hitbox windows (sprint through unarmed telegraphs), segmented blade hitboxes, Pivot-mounted orbiters, laser beams, spawn telegraphs, acid/petrol puddles, holes, poisoned fruits, plus phantom-projectile and charmed-ally filtering.
- **Built-In Objectives & Evo Routes**: Safe tree cutting, loot-alien chasing, crate pickup even at full HP, turret anchor leash for engineering builds, and selectable evolution route (Any / Mutation / Meca).
- **Stand-Still & Moving Buff Support**: Soldier, Statue, and Chameleon stand still when safe and dodge immediately on threats; moving-buff builds never stall.
- **64-Character Build Profiles & Fixes**: Fixes real percentage armor math, level-up reroll detection, crate weapon restrictions, and gentle price-efficiency ordering.

---

## 兼容性 / Compatibility

- **Brotato**: `1.1.15` ~ `1.2.0.8`（支持本体与深渊 DLC 全角色 / Base game & Abyssal Terrors DLC）
- **ModLoader**: `6.0.0` ~ `6.3.0`
- **互斥提示 / Conflict**: 与原版 `BlackTriangle-FullAutoBot` 互斥，请只启用其中一个。/ Incompatible with `BlackTriangle-FullAutoBot` — enable only one.
- **搭配提示 / Note**: 若同时使用其他自动过商店 / 自动下一波 Mod（如 `PCY-AutoNextWave`），请关闭其中一方的自动商店功能以免冲突。

---

## 安装方法 / Manual Installation

1. 前往 [Releases](https://github.com/xixi-cc/brotato-ai-auto-move/releases) 下载 `Xixi-AIAutoMove.zip`（建议同时核对 `SHA256SUMS.txt`）。**不要解压！ / Do NOT unzip!**
2. 按游戏版本放入对应目录：
   - **Steam 版 / Steam Version**（已在 Brotato `1.2.0.8` + ModLoader `6.3.0` 实测验证）：  
     Steam 版启用了 `steam_workshop_enabled = true`，ModLoader 只扫描创意工坊已订阅 Mod 的目录。请将 `Xixi-AIAutoMove.zip` 直接放入任意一个**已订阅**的 Brotato 创意工坊 Mod 文件夹内（若尚未订阅任何 Mod，先随便订阅一个小 Mod）：
     ```text
     <SteamLibrary>\steamapps\workshop\content\1942280\<已订阅的WorkshopID>\Xixi-AIAutoMove.zip
     ```
   - **非 Steam 版 / Non-Steam Version**（Epic / GOG）：  
     放入 `<Brotato安装目录>\mods\Xixi-AIAutoMove.zip`。
3. 在 Steam 中右键 **Brotato → 属性 → 通用 → 启动选项**，填入：
   ```text
   --enable-mods
   ```
4. 若此前订阅或启用了原版 `BlackTriangle-FullAutoBot`，请取消订阅或在 `%APPDATA%\Brotato\mod_user_profiles.json` 中将其设为 `"is_active": false`（若放在同一目录保留原文件，请务必确认它是 `false`）。
5. 启动游戏即可使用。

> **为什么暂时通过 GitHub Release 发布？**  
> 2026 年 12 月下旬起，Brotato Steam 创意工坊因恶意 `.dll` 安全整治暂时关闭了新 Mod 上传，预计假期后改为人工审核制重开。本 Mod 为纯 GDScript 实现，待创意工坊审核通道重开后也会同步提交。

---

## 使用说明 / Controls

- **难度选择界面底部**：配置快捷开关与进化路线（机器人图标为总开关），点击任意难度 D0–D6 开局。
- **`F8`**：局内随时开关 AI 托管。
- **`ESC → 设置 → AI自动走位` / `ESC > Options > AI Auto Move`**：调整全部开关与界面语言（`Auto` / `中文` / `English`）。

---

## 开发测试与打包 / Development & Packaging

```bash
# 运行离线仿真回归测试（12/12 场景）
python3 test_arbiter_sim.py

# 重新构建发布压缩包 dist/Xixi-AIAutoMove.zip
./build_release.sh
```

---

## 开源协议与致谢 / License & Credits

本项目遵循 **[GNU GPL-3.0](LICENSE)** 开源协议，完整致谢见 [CREDITS.md](CREDITS.md)：

- **Black Triangle / HelpFreedom** — *Full Auto Bot* (`GPL-3.0`)：原版 64 角色 Bot 框架与商店策略。
- **boardengineer** — *BOTato 2.0* (`MIT`)：Arbiter 期望扣血评分、动画时间窗读取与刀光多段拆解设计。
