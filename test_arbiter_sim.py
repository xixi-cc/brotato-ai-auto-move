#!/usr/bin/env python3
"""Offline simulation test harness mirroring mods-unpacked/Xixi-AIAutoMove/bot/arbiter.gd (v0.5.0)."""
import math
import pathlib
import re
import sys

import sim_arena_bench as _bench

ROOT = pathlib.Path(__file__).resolve().parent / "mods-unpacked" / "Xixi-AIAutoMove"


def load_config():
    return _bench.load_config()


CFG = load_config()
TAU = 2.0 * math.pi
Profile = _bench.Profile


class SimArbiter(_bench.SimArbiterV04):
    """Thin alias to SimArbiterV04 mirroring arbiter.gd v0.5.0."""
    def __init__(self, cfg=None):
        super().__init__(cfg)


def run_tests():
    passed = 0
    total = 24

    def check(name, cond, detail):
        nonlocal passed
        status = "PASS" if cond else "FAIL"
        print(f"[{status}] {name}: {detail}")
        if cond:
            passed += 1

    # 1. Mirror-bullet trap: two head-on bullets on X axis -> must slip vertically (full or nimble micro-step)
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "projectiles": [
            {"x": 850, "y": 768, "vx": 420, "vy": 0, "r": 12, "dmg": 14},
            {"x": 1150, "y": 768, "vx": -420, "vy": 0, "r": 12, "dmg": 14},
        ],
    })
    dmag1 = math.hypot(*d)
    check("1. Mirror-bullet trap", dmag1 > 0.35 and abs(d[1]) / dmag1 > 0.75, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 2. Slow high-damage bullet behind player -> must dodge perpendicularly (not flee +X into same line)
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 30, "max_hp": 50, "speed": 300},
        "projectiles": [
            {"x": 680, "y": 768, "vx": 200, "vy": 0, "r": 14, "dmg": 20},
        ],
        "enemies": [{"x": 500, "y": 768, "speed": 100, "r": 22, "dmg": 10}],
    })
    check("2. Slow bullet lookahead", abs(d[1]) >= 0.40, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 3. Pillar timing corridor: sprint left through unarmed telegraph
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 450},
        "enemies": [{"x": 1120, "y": 768, "vx": -180, "vy": 0, "r": 24, "dmg": 15}],
        "aoes": [
            {"x": 1000, "y": 648, "r": 65, "t_start": 0.0, "t_end": 0.5, "dmg": 25},
            {"x": 1000, "y": 888, "r": 65, "t_start": 0.0, "t_end": 0.5, "dmg": 25},
            {"x": 900, "y": 768, "r": 45, "t_start": 0.55, "t_end": 0.68, "dmg": 25},
        ],
    })
    check("3. Timed AOE corridor", d[0] < -0.75, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 4. Segmented blade slash along X axis -> perpendicular escape along Y
    blade_segs = [{"x": 820 + i * 70, "y": 768, "r": 30, "t_start": 0.25, "t_end": 0.45, "dmg": 25} for i in range(6)]
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "aoes": blade_segs,
    })
    check("4. Segmented blade dodge", abs(d[1]) > 0.75, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 5. Wall-slide under pressure
    d = SimArbiter().choose({
        "player": {"x": 60, "y": 768, "hp": 40, "max_hp": 50, "speed": 400},
        "enemies": [{"x": 220, "y": 768, "vx": -200, "vy": 0, "r": 24, "dmg": 15}],
    })
    check("5. Wall-slide escape", abs(d[1]) > 0.65 and d[0] >= -0.35, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 6. Encirclement gap breakout + low-HP lethality refuses lethal bait fruit
    ring = []
    for k in range(12):
        ang = TAU * k / 12.0
        if abs(ang - math.pi * 0.5) < 0.5:
            continue
        ring.append({"x": 1000 + math.cos(ang) * 180, "y": 768 + math.sin(ang) * 180, "r": 26, "dmg": 18, "speed": 120})
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 12, "max_hp": 60, "speed": 420},
        "enemies": ring,
        "consumables": [{"x": 1000, "y": 588, "is_crate": False}],
    })
    check("6. Encirclement gap & lethality", d[1] > 0.65, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 7. Built-in tree cutting + evo route fruit vs wrong-route hazard
    d_tree = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "trees": [{"x": 1350, "y": 768}],
        "weapons": [{"max_range": 220}],
    })
    d_evo = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "evo_targets": [{"x": 1000, "y": 1020, "attracted_at_end": False}],
        "hazards": [{"x": 1000, "y": 580, "r": 48, "weight": 1.25}],
    })
    check("7. Tree & evo-route", d_tree[0] > 0.7 and d_evo[1] > 0.7,
          f"tree_dir=({d_tree[0]:.2f},{d_tree[1]:.2f}) evo_dir=({d_evo[0]:.2f},{d_evo[1]:.2f})")

    # 8. Stand-still buffs (Soldier / Statue) vs moving buff (Speedy)
    safe_ctx = {
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "enemies": [{"x": 1310, "y": 768, "r": 22, "dmg": 10, "speed": 60}],
        "weapons": [{"max_range": 420}],
    }
    d_soldier = SimArbiter().choose(dict(safe_ctx, can_attack_while_moving=False))
    d_statue = SimArbiter().choose(dict(safe_ctx, has_stand_bonus=True))
    d_soldier_dodge = SimArbiter().choose(dict(
        safe_ctx,
        can_attack_while_moving=False,
        projectiles=[{"x": 1150, "y": 768, "vx": -400, "vy": 0, "r": 12, "dmg": 18}],
    ))
    d_speedy = SimArbiter().choose(dict(safe_ctx, has_moving_bonus=True))
    ok8 = (d_soldier == (0.0, 0.0) and d_statue == (0.0, 0.0)
           and d_soldier_dodge != (0.0, 0.0) and d_speedy != (0.0, 0.0))
    check("8. Stand/moving buffs", ok8,
          f"soldier={d_soldier} statue={d_statue} dodge=({d_soldier_dodge[0]:.2f},{d_soldier_dodge[1]:.2f}) speedy=({d_speedy[0]:.2f},{d_speedy[1]:.2f})")

    # 9. Charger dash corridor wind-up
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "dashes": [{"x": 760, "y": 768, "vx": 900, "vy": 0, "r": 30, "dmg": 22, "t_start": 0.35, "t_end": 0.9}],
    })
    check("9. Charger dash wind-up", abs(d[1]) > 0.7, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 10. Petrol puddle / Hole hazard avoidance
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "hazards": [{"x": 1140, "y": 768, "r": 70, "weight": 1.35}],
        "evo_targets": [{"x": 1350, "y": 768, "attracted_at_end": False}],
    })
    check("10. Hole/petrol detour", abs(d[1]) > 0.35, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 11. Loot alien chase + turret anchor leash
    d_la = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "loot_aliens": [{"x": 1400, "y": 768}],
        "weapons": [{"max_range": 240}],
    })
    d_turret = SimArbiter().choose({
        "player": {"x": 1450, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "turret_count": 3,
        "turret_anchor": {"x": 900, "y": 768},
        "weapons": [{"max_range": 240}],
    })
    check("11. Loot alien & turret anchor", d_la[0] > 0.75 and d_turret[0] < -0.65,
          f"loot_dir=({d_la[0]:.2f},{d_la[1]:.2f}) turret_dir=({d_turret[0]:.2f},{d_turret[1]:.2f})")

    # 12. Pin-escape sliding window
    arb = SimArbiter()
    d_pin = (0.0, 0.0)
    for _ in range(21):
        d_pin = arb.choose({
            "player": {"x": 40, "y": 768, "hp": 40, "max_hp": 50, "speed": 400},
            "enemies": [{"x": 160, "y": 768, "r": 24, "dmg": 12, "speed": 100}],
        })
    check("12. Pin-escape tangent slide", abs(d_pin[1]) > 0.75 and arb.pin_frames > 0,
          f"dir=({d_pin[0]:.2f}, {d_pin[1]:.2f}) pin_frames={arb.pin_frames}")

    # 13. Tree commitment: damaged tree with nearby non-lethal mob at 80% HP -> closes in toward tree while arcing safely around mob!
    d_commit = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 48, "max_hp": 60, "speed": 380},
        "trees": [{"x": 1260, "y": 768, "hp_ratio": 0.35}],
        "enemies": [{"x": 1320, "y": 768, "r": 20, "dmg": 6, "speed": 80}],
        "weapons": [{"max_range": 180}],
    })
    d_before = math.hypot(1260 - 1000, 0)
    d_after = math.hypot(1260 - (1000 + d_commit[0] * 380 * 0.24), 768 - (768 + d_commit[1] * 380 * 0.24))
    check("13. Tree commit with nearby mob", d_commit[0] > 0.30 and d_after < d_before,
          f"dir=({d_commit[0]:.2f}, {d_commit[1]:.2f}) dist={d_before:.1f}->{d_after:.1f}")

    # 14. Post-tree drop linger & low-HP fruit pickup
    d_linger = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 22, "max_hp": 60, "speed": 380},
        "recent_tree_drops": [{"x": 1220, "y": 768}],
        "enemies": [{"x": 760, "y": 768, "r": 20, "dmg": 8, "speed": 100}],
    })
    d_fruit = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 20, "max_hp": 60, "speed": 380},
        "consumables": [{"x": 1200, "y": 768, "is_crate": False}],
        "loot": [{"x": 720, "y": 768}],
    })
    lmag = math.hypot(*d_linger)
    ok14 = (lmag > 0.1 and (d_linger[0] / lmag) > 0.75 and d_fruit[0] > 0.75)
    check("14. Tree-drop linger & low-HP fruit", ok14,
          f"linger=({d_linger[0]:.2f},{d_linger[1]:.2f}) fruit=({d_fruit[0]:.2f},{d_fruit[1]:.2f})")

    # 15. Wave-end straight rush toward unattracted evo fruit (2.5s left)
    d_rush = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 60, "speed": 420},
        "wave_time_left": 2.5,
        "evo_targets": [{"x": 1340, "y": 768, "attracted_at_end": False}],
        "enemies": [{"x": 1180, "y": 670, "r": 20, "dmg": 8, "speed": 90}],
    })
    check("15. Wave-end straight rush evo", d_rush[0] > 0.75,
          f"dir=({d_rush[0]:.2f}, {d_rush[1]:.2f})")

    # 16. 2-Stage nimble dodge: bullet corridor on X + close pursuing mob -> clean escape with zero collision
    d_agile = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 40, "max_hp": 60, "speed": 420},
        "projectiles": [
            {"x": 1160, "y": 738, "vx": -380, "vy": 0, "r": 12, "dmg": 16},
            {"x": 1160, "y": 808, "vx": -380, "vy": 0, "r": 12, "dmg": 16},
        ],
        "enemies": [{"x": 850, "y": 768, "speed": 220, "r": 24, "dmg": 16}],
    })
    check("16. 2-Stage agile micro-dodge", abs(d_agile[1]) > 0.55 and d_agile[0] >= -0.35,
          f"dir=({d_agile[0]:.2f}, {d_agile[1]:.2f})")

    # 17. Corner trap escape: near (40, 40) with chaser coming diagonally -> break out toward arena center
    d_corner = SimArbiter().choose({
        "player": {"x": 45, "y": 45, "hp": 50, "max_hp": 60, "speed": 400},
        "enemies": [{"x": 190, "y": 190, "r": 24, "dmg": 14, "speed": 150}],
    })
    check("17. Corner trap escape", (d_corner[0] > 0.35 or d_corner[1] > 0.35) and not (d_corner[0] < 0 and d_corner[1] < 0),
          f"dir=({d_corner[0]:.2f}, {d_corner[1]:.2f})")

    # 18. 8-octant macro crowd breakout: dense pack on +X (even beyond top-24 threats) -> steer toward -X open space
    swarm = [{"x": 1000 + 260 + (k % 7) * 35, "y": 768 + (k // 7 - 2) * 55, "r": 22, "dmg": 10, "speed": 140} for k in range(35)]
    d_oct = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 60, "max_hp": 60, "speed": 400},
        "enemies": swarm,
    })
    check("18. Octant macro-crowd breakout", d_oct[0] < -0.5,
          f"dir=({d_oct[0]:.2f}, {d_oct[1]:.2f})")

    # 19. Full-HP fruit discipline vs fruit-buff item (and HungryHungryDinosaur conservation)
    arb19 = SimArbiter()
    px19, py19 = 1000.0, 768.0
    min_d19 = 1e9
    for _ in range(25):
        dm19 = arb19.choose({
            "player": {"x": px19, "y": py19, "hp": 60, "max_hp": 60, "speed": 380},
            "consumables": [{"x": 1120, "y": 768, "is_crate": False}],
            "hazards": [{"x": 1120, "y": 768, "r": 30, "weight": 0.55}],
            "full_hp_fruit_benefit": False,
        })
        px19 += dm19[0] * 380.0 / 60.0
        py19 += dm19[1] * 380.0 / 60.0
        min_d19 = min(min_d19, math.hypot(px19 - 1120.0, py19 - 768.0))
    d_full_buff = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 60, "max_hp": 60, "speed": 380},
        "consumables": [{"x": 1120, "y": 768, "is_crate": False, "full_hp_buff": True}],
        "full_hp_fruit_benefit": True,
    })
    d_dino_skip = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 54, "max_hp": 60, "speed": 380},
        "consumables": [{"x": 1120, "y": 768, "is_crate": False}],
        "loot": [{"x": 860, "y": 768}],
        "has_hungry_dino": True,
    })
    ok19 = (min_d19 > 53.0 and d_full_buff[0] > 0.7 and d_dino_skip[0] < -0.4)
    check("19. Full-HP fruit discipline", ok19,
          f"no_buff_min_d={min_d19:.1f}px buff={d_full_buff[0]:.2f} dino_skip={d_dino_skip[0]:.2f}")

    # 20. Anti-orbit 60Hz multi-frame fruit/evo capture (fruit 115px away + enemy kiting pull)
    arb20 = SimArbiter()
    px20, py20 = 1000.0, 768.0
    fx20, fy20 = 1115.0, 768.0
    min_d20 = 1e9
    for _t in range(45):
        dm20 = arb20.choose({
            "player": {"x": px20, "y": py20, "hp": 36, "max_hp": 60, "speed": 380},
            "consumables": [{"x": fx20, "y": fy20, "is_crate": False}],
            "enemies": [{"x": 960.0, "y": 980.0, "r": 22, "dmg": 10, "speed": 110}],
            "weapons": [{"max_range": 280}],
        })
        px20 += dm20[0] * 380.0 / 60.0
        py20 += dm20[1] * 380.0 / 60.0
        min_d20 = min(min_d20, math.hypot(px20 - fx20, py20 - fy20))
    check("20. Anti-orbit fruit capture", min_d20 < 20.0, f"min_dist={min_d20:.1f}px")

    # 21. Calibrated combat aggression: presses closer at aggression=0.9 than 0.0, still dodges bullet
    base21 = {
        "player": {"x": 1000, "y": 768, "hp": 60, "max_hp": 60, "speed": 380},
        "enemies": [{"x": 1360, "y": 768, "r": 22, "dmg": 8, "speed": 20}],
        "weapons": [{"max_range": 380}],
    }
    d_passive = SimArbiter().choose(dict(base21, aggression=0.0))
    d_aggr = SimArbiter().choose(dict(base21, aggression=0.9))
    d_aggr_dodge = SimArbiter().choose(dict(
        base21, aggression=0.9,
        projectiles=[{"x": 1140, "y": 768, "vx": -420, "vy": 0, "r": 12, "dmg": 18}],
    ))
    ok21 = (d_aggr[0] > d_passive[0] + 0.15 and abs(d_aggr_dodge[1]) > 0.65)
    check("21. Calibrated aggression & dodge", ok21,
          f"passive={d_passive[0]:.2f} aggr={d_aggr[0]:.2f} dodge=({d_aggr_dodge[0]:.2f},{d_aggr_dodge[1]:.2f})")

    # 22. Dino Egg protection: threatened friendly egg pulls player into cover & locks attacker
    d_egg = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 60, "max_hp": 60, "speed": 400},
        "guard_eggs": [{"x": 1280, "y": 768, "hp_ratio": 0.75, "threatened": True}],
        "enemies": [
            {"x": 760, "y": 768, "r": 22, "dmg": 8, "speed": 80},
            {"x": 1350, "y": 768, "r": 22, "dmg": 8, "speed": 90},
        ],
        "weapons": [{"max_range": 220}],
    })
    check("22. Dino Egg bodyguard", d_egg[0] > 0.70, f"dir=({d_egg[0]:.2f}, {d_egg[1]:.2f})")

    # 23. Priority enemy egg hunt & Streamer gold_on_stand discipline
    arb23 = SimArbiter()
    px23, py23 = 1000.0, 768.0
    for _ in range(40):
        dm23 = arb23.choose({
            "player": {"x": px23, "y": py23, "hp": 55, "max_hp": 60, "speed": 380},
            "enemies": [
                {"x": 820, "y": 768, "r": 20, "dmg": 8, "speed": 60},
                {"x": 1310, "y": 768, "r": 24, "dmg": 10, "speed": 0},
            ],
            "priority_targets": [{"x": 1310, "y": 768, "kind": 2}],
            "weapons": [{"max_range": 220}],
            "aggression": 0.5,
        })
        px23 += dm23[0] * 380.0 / 60.0
        py23 += dm23[1] * 380.0 / 60.0
    egg_d_after = math.hypot(1310.0 - px23, 768.0 - py23)
    d_streamer = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 60, "max_hp": 60, "speed": 380},
        "loot": [{"x": 1180, "y": 768}],
        "wave_time_left": 20.0,
        "gold_on_stand": True,
        "stand_value": 2.0,
        "has_stand_bonus": True,
    })
    check("23. Priority egg & Streamer stand", egg_d_after < 220.0 and d_streamer == (0.0, 0.0),
          f"egg_dist=310.0->{egg_d_after:.1f} streamer={d_streamer}")

    # 24. Sustain zone (DocMoth / HealingTurret): low-HP player moves into zone
    arb24 = SimArbiter()
    px24, py24 = 1000.0, 768.0
    for _ in range(60):
        dm24 = arb24.choose({
            "player": {"x": px24, "y": py24, "hp": 26, "max_hp": 60, "speed": 380},
            "sustain_zones": [{"x": 1290, "y": 768, "kind": "heal", "r": 140}],
            "enemies": [{"x": 760, "y": 768, "r": 22, "dmg": 8, "speed": 70}],
        })
        px24 += dm24[0] * 380.0 / 60.0
        py24 += dm24[1] * 380.0 / 60.0
    heal_d_after = math.hypot(1290.0 - px24, 768.0 - py24)
    d_moth = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 58, "max_hp": 60, "speed": 380},
        "sustain_zones": [{"x": 1290, "y": 768, "kind": "moth", "r": 155}],
    })
    check("24. Sustain zones (heal/moth)", heal_d_after < 140.0 and d_moth[0] > 0.65,
          f"heal_dist=290.0->{heal_d_after:.1f} moth=({d_moth[0]:.2f},{d_moth[1]:.2f})")

    print(f"\nSUMMARY: {passed}/{total} scenarios passed")
    return 0 if passed == total else 1


if __name__ == "__main__":
    sys.exit(run_tests())
