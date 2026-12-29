# Credits & Open-Source Attribution / 致谢与开源声明

**AI自动走位 / AI Auto Move (`Xixi-AIAutoMove`)** is distributed under the **GNU General Public License v3.0 (GPL-3.0)**. See [`LICENSE`](LICENSE) for full terms.

## Upstream Projects / 上游致谢

1. **Full Auto Bot (`BlackTriangle-FullAutoBot`)** by **Black Triangle / HelpFreedom**
   - Repository: https://github.com/HelpFreedom/brotato-full-autobot
   - License: **GPL-3.0**
   - Contribution: Original mod structure, 64-character build profiles, shop/level-up/crate decision framework, and combat valuation model.

2. **BOTato 2.0 (`boardengineer/botato`)** by **boardengineer**
   - Repository: https://github.com/boardengineer/botato
   - License: **MIT**
   - Contribution: Design inspiration for the Unified Expected-HP Arbiter movement scorer, animation hitbox-window reading, segmented blade hitboxes, dash-corridor lookahead, and wall-slide pin-escape concepts.

## Modifications in `Xixi-AIAutoMove` (v1.0.0)
- Replaced summed potential-field movement with a lightweight Unified Expected-HP Arbiter (24 headings + stand-still + 2-round bisection to 3.75°).
- Added dash-corridor wind-up dodging, timed AOE animation windows, blade segmentation, Pivot-mounted orbiter detection, petrol/acid/hole hazard avoidance, phantom-projectile filtering, `bonus_speed` accuracy, charmed-ally filtering, and loot-alien chasing.
- Built safe tree cutting directly into auto-move; added evolution-route selection (`Any` / `Mutation` / `Meca`) with active avoidance of poisoned fruits and opposite-route fruits.
- Added per-feature toggles (auto move, shop, level-up, crate, temporary manual override, `F8` hotkey), any-difficulty (`D0–D6`) launch support, turret-anchor play, and real-time armor/level-up-reroll/crate-restriction bug fixes.
- Added zero-dependency built-in bilingual UI (`Auto` / `中文` / `English`).
- Pure GDScript only — no `.dll` or native binaries.
