# AI自动走位 / AI Auto Move (`Xixi-AIAutoMove`)

![AI Auto Move](preview.png)

> **单 Mod 内置中英双语（Auto / 中文 / English）· 纯 GDScript，无 `.dll` 或任何二进制文件**  
> **Built-in CN/EN UI (Auto / 中文 / English) · Pure GDScript, zero DLLs or native binaries**

基于 **Unified Expected-HP Arbiter（统一期望扣血仲裁器）** 重构的 Brotato 高精度自动走位与可选全自动托管 Mod。  
A high-precision auto-dodge and optional full-run bot for Brotato powered by a **Unified Expected-HP Arbiter**.

---

## 核心特性 / Key Features

### 中文
- **零卡顿标量两阶段仲裁器（60Hz）**：18 全速方向 + 6 灵巧微步（半速）+ 原地 + 第二阶段 5 支点扇形与二分细化，在 80+ 怪潮下提速 **>12×**（实测第 6 波怪潮平均 `< 2.2 ms`）。留出 120 波连续仿真验证中，总受击次数相对 `v1.1.0` 下降 **48.1%**（`2.60 → 1.35`/波），砍树完成率 **98.3%**、残血吃果率 **100%**、目标进化果拾取率 **97.9%**、误吃对立果 **0**。
- **极简界面与第 1 波选路线弹窗**：移除角色与难度选择界面的额外控件；进入第 1 波时弹出清晰中文字体路线选择（`异变 / 机械 / 随机`，支持快捷键 `1 / 2 / 3` 或点击）。
- **拾取坐标对齐与满血吃果纪律**：修正角色 `ItemPickupArea` 与 `Hurtbox` 之间 `12px` 垂直偏移，加入怪群门控的近距拾取漏斗，消除果子/进化果附近徘徊；满血时不误吃普通果子（保留满血吃果加属性/爆炸道具例外），持有 `HungryHungryDinosaur` 且高血量时主动留果给宠物。
- **战力进攻校准与道具/敌人战术取舍**：DPS 充足时主动拉近输出并保持硬威胁躲避；护卫友方 `DinoEgg` 恐龙蛋并锁定附近攻击者；优先点杀敌方卵/孵化者与辅助/治疗/刷怪怪；利用 `DocMoth` / `Garden` / 治疗炮台收益区；尊重 `Streamer` 站立生钱与汽油桶水洼增益；砍树坚持度强化、掉果停留与波末直冲。
- **深度实战感知**：冲锋怪蓄力走廊提前让道、Boss/精英动画时间窗（可穿过未激活预警走廊）、细长刀光多段拆解、怪身旋转环绕弹幕（Pivot）、激光射线、刷怪红叉、酸液潭、油潭、地图坑洞与毒果避让，自动过滤幻影弹幕与魅惑友军。
- **64 角色商店/升级策略与 Bug 修复**：保留全角色模板，修复真实百分比护甲公式、升级界面刷新失效、开箱武器限制遗漏，并加入温和性价比排序。

### English
- **Zero-Stutter Scalar 2-Stage Arbiter (60Hz)**: 18 full-speed headings + 6 nimble half-speed micro-steps + stand-still, plus a Stage-2 pivot fan and bisection refinement — **>12× faster** in 80+ enemy crowds (`< 2.2 ms` avg in live Wave 6). On the held-out 120-wave continuous benchmark, total hits dropped **48.1%** vs `v1.1.0` (`2.60 → 1.35`/wave) with **98.3%** tree rate, **100%** low-HP fruit pickup, **97.9%** target evo-fruit pickup, and **0** wrong-route fruits eaten.
- **Minimalist UI & Crisp Wave-1 Route Popup**: Clean character and difficulty screens with no added clutter; Wave 1 opens a clear CJK-font route popup (`Mutation / Meca / Random`, click or press `1 / 2 / 3`).
- **Anti-Orbit Pickup Alignment & Full-HP Fruit Discipline**: Fixed the `12px` vertical offset between `ItemPickupArea` and `Hurtbox` and added a crowd-gated close pickup funnel to eliminate fruit/evo hovering. Skips normal fruits at full HP unless build items grant full-HP fruit stats or explosions, and saves fruits for `HungryHungryDinosaur` at high HP.
- **Calibrated Combat Aggression & Tactical Mastery**: Presses in proactively when build DPS is high while preserving hard threat dodging; guards friendly `DinoEgg` pets and locks onto nearby attackers; prioritizes enemy eggs/hatchers and buffer/healer/spawner units; uses `DocMoth`, `Garden`, and Healing Turret sustain zones; honors `Streamer` stand-still gold generation and petrol puddle buffs; stronger tree-cutting commitment, post-tree drop linger, and wave-end rush.
- **Rich Threat Perception**: Charger dash wind-up corridors, animation hitbox windows (sprint through unarmed telegraphs), segmented blade hitboxes, Pivot-mounted orbiters, laser beams, spawn telegraphs, acid/petrol puddles, holes, poisoned fruits, plus phantom-projectile and charmed-ally filtering.
- **64-Character Build Profiles & Fixes**: Fixes real percentage armor math, level-up reroll detection, crate weapon restrictions, and gentle price-efficiency ordering.

---

## 兼容性 / Compatibility

- **Brotato**: `1.1.15` ~ `1.2.0.8`（支持本体、深渊 DLC 与远古恐慌 DLC / Base game, Abyssal Terrors & Primal Dread DLC）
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

- **第 1 波开局弹窗**：选择路线 `异变 / 机械 / 随机`（`Mutation / Meca / Random`），支持鼠标点击或按快捷键 `1 / 2 / 3`。
- **`F8`**：局内随时开关 AI 托管；启用手动临时接管时，按移动方向键可随时接管走位。
- **`ESC → 设置 → AI自动走位` / `ESC > Options > AI Auto Move`**：精简开关（`启用 AI`、`自动走位`、`自动商店`、`自动升级与开箱`）与路线选择。

---

## 开发测试与打包 / Development & Packaging

```bash
# 运行离线仿真回归测试（24/24 场景）
python3 test_arbiter_sim.py

# 运行 60Hz 连续多波次独立留出验证集基准（5 类场景 × 24 种子 = 120 波）
python3 sim_arena_bench.py --arbiter v04 --split val

# 重新构建发布压缩包 dist/Xixi-AIAutoMove.zip
./build_release.sh
```

---

## 开源协议与致谢 / License & Credits

本项目遵循 **[GNU GPL-3.0](LICENSE)** 开源协议，完整致谢见 [CREDITS.md](CREDITS.md)：

- **Black Triangle / HelpFreedom** — *Full Auto Bot* (`GPL-3.0`)：原版 64 角色 Bot 框架与商店策略。
- **boardengineer** — *BOTato 2.0* (`MIT`)：Arbiter 期望扣血评分、动画时间窗读取与刀光多段拆解设计。
