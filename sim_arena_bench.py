#!/usr/bin/env python3
"""60Hz continuous multi-wave simulation benchmark for Xixi-AIAutoMove.

Supports:
  --arbiter v03  Exact mirror of v1.1.0 arbiter.gd (v0.3.0 baseline)
  --arbiter v04  Fast zero-stutter scalar 2-stage arbiter (Stage 2+)
  --split train  24 seeds (1000..1023) used for optimization & failure analysis
  --split val    24 held-out seeds (2000..2023) strictly untouched during tuning
  --archetypes   Comma-separated subset (default: all 5)
  --save-json    Write full structured results JSON
  --dump-failures Print compact failure replays
"""
import argparse
import json
import math
import multiprocessing as mp
import pathlib
import random
import re
import sys
import time
from collections import defaultdict

ROOT = pathlib.Path(__file__).resolve().parent / "mods-unpacked" / "Xixi-AIAutoMove"
TAU = 2.0 * math.pi
DT = 1.0 / 60.0
ARENA_W = 2048.0
ARENA_H = 1536.0
PLAYER_R = 21.0
PICKUP_R = 34.0
ATTRACT_R = 145.0
HIT_INVULN = 0.45

ARCHETYPES = ("swarm_chase", "bullet_rain", "elite_mixed", "tree_evo_rush", "crowd_stress")
TRAIN_SEEDS = list(range(1000, 1024))
VAL_SEEDS = list(range(2000, 2024))


def load_config():
    cfg = {}
    txt = (ROOT / "bot/config.gd").read_text(encoding="utf-8")
    for m in re.finditer(r"^const\s+([A-Z0-9_]+)\s*:=\s*(-?\d+(?:\.\d+)?)\b", txt, re.M):
        v = m.group(2)
        cfg[m.group(1)] = float(v) if "." in v else int(v)
    return cfg


def clamp(v, lo, hi):
    if v < lo:
        return lo
    if v > hi:
        return hi
    return v


class Profile:
    def __init__(self, **kw):
        self.dodge_caution = kw.get("dodge_caution", 1.0)
        self.flee_mode = kw.get("flee_mode", False)
        self.bull_mode = kw.get("bull_mode", False)
        self.no_weapons = kw.get("no_weapons", False)
        self.pursue_enemies = kw.get("pursue_enemies", True)
        self.engage_scale = kw.get("engage_scale", 1.0)
        self.fixed_engage_distance = kw.get("fixed_engage_distance", None)


class SimArbiterV03:
    """Exact mirror of Xixi-AIAutoMove v1.1.0 arbiter.gd (v0.3.0)."""

    def __init__(self, cfg=None):
        self.cfg = cfg if cfg is not None else load_config()
        self.prev_move = (0.0, 0.0)
        self.pin_hist = []
        self.pin_frames = 0

    def _update_pin(self, px, py, speed, wall_edge):
        self.pin_hist.append((px, py))
        win = int(self.cfg["ARB_PIN_WINDOW"])
        if len(self.pin_hist) > win:
            self.pin_hist.pop(0)
        if len(self.pin_hist) < win:
            return False
        ox, oy = self.pin_hist[0]
        if wall_edge < 150.0 and math.hypot(px - ox, py - oy) < speed * 0.12:
            self.pin_frames = 18
        elif self.pin_frames > 0:
            self.pin_frames -= 1
        return self.pin_frames > 0

    def _wall_tangent(self, px, py, min_x, min_y, max_x, max_y):
        if min(px - min_x, max_x - px) <= min(py - min_y, max_y - py):
            return (0.0, 1.0)
        return (1.0, 0.0)

    def _clamp_pos(self, px, py, min_x, min_y, max_x, max_y, body_r):
        return clamp(px, min_x + body_r, max_x - body_r), clamp(py, min_y + body_r, max_y - body_r)

    def _lethality(self, raw_dmg, hp, mit):
        frac = clamp((raw_dmg * mit) / max(hp, 1.0), 0.0, 1.0)
        return 1.0 + self.cfg["ARB_LETHALITY"] * frac

    def _hit_risk(self, dist, total_r, soft_r, is_mark):
        hard_r = total_r if is_mark else (total_r + self.cfg["ARB_HARD_PAD"])
        if dist <= hard_r:
            return 1.0
        if dist >= soft_r:
            return 0.0
        u = (soft_r - dist) / max(soft_r - hard_r, 1.0)
        return self.cfg["ARB_GRAZE_WEIGHT"] * u * u

    def _seg_dist(self, px, py, ax, ay, bx, by):
        abx, aby = bx - ax, by - ay
        ab_sq = abx * abx + aby * aby
        if ab_sq < 1e-4:
            return math.hypot(px - ax, py - ay)
        t = clamp(((px - ax) * abx + (py - ay) * aby) / ab_sq, 0.0, 1.0)
        return math.hypot(px - (ax + abx * t), py - (ay + aby * t))

    def _ray_dist(self, px, py, ox, oy, dx, dy):
        rx, ry = px - ox, py - oy
        proj = max(0.0, rx * dx + ry * dy)
        return math.hypot(rx - dx * proj, ry - dy * proj)

    def _enemy_vel(self, px, py, u, speed_scale=1.0):
        vx, vy = float(u.get("vx", 0.0)), float(u.get("vy", 0.0))
        if vx * vx + vy * vy > 100.0:
            return vx, vy
        spd = float(u.get("speed", 0.0)) * speed_scale
        if spd <= 0.0:
            return 0.0, 0.0
        tx, ty = px - float(u["x"]), py - float(u["y"])
        d = math.hypot(tx, ty)
        if d < 1.0:
            return 0.0, 0.0
        return tx / d * spd, ty / d * spd

    def _nearest_enemy_surface(self, px, py, enemies, bosses):
        md = math.inf
        for u in enemies:
            d = max(math.hypot(u["x"] - px, u["y"] - py) - u.get("r", 22.0), 0.0)
            if d < md:
                md = d
        for b in bosses:
            d = max(math.hypot(b["x"] - px, b["y"] - py) - b.get("r", 48.0), 0.0)
            if d < md:
                md = d
        return md

    def _engage_dist(self, profile, hp_ratio, min_r, max_r):
        cfg = self.cfg
        scale = profile.engage_scale
        if profile.fixed_engage_distance is not None:
            return profile.fixed_engage_distance * scale
        agg = max(min_r * 0.85, cfg["MIN_ENGAGE_DISTANCE"])
        safe = max(max_r * 0.92, cfg["SAFE_FALLBACK_DISTANCE"])
        span = cfg["ENGAGE_HP_HIGH"] - cfg["ENGAGE_HP_LOW"]
        t = clamp((hp_ratio - cfg["ENGAGE_HP_LOW"]) / span, 0.0, 1.0) if span > 0 else 1.0
        return (agg * t + safe * (1.0 - t)) * scale

    def choose(self, state, profile=None):
        cfg = self.cfg
        profile = profile or Profile()
        pl = state["player"]
        p0x, p0y = float(pl["x"]), float(pl["y"])
        speed = max(float(pl.get("speed", 350.0)), 60.0)
        hp = max(float(pl.get("hp", 1.0)), 1.0)
        max_hp = max(float(pl.get("max_hp", 1.0)), 1.0)
        hp_ratio = clamp(hp / max_hp, 0.0, 1.0)
        body_r = max(float(pl.get("r", cfg["ARB_PLAYER_RADIUS"])), 12.0)
        mit = clamp(float(pl.get("mitigation", 1.0)), 0.1, 2.0)
        caution = clamp(float(profile.dodge_caution), 0.7, 2.0)
        ar = state.get("arena", {"width": ARENA_W, "height": ARENA_H})
        min_x = float(ar.get("min_x", 0.0))
        min_y = float(ar.get("min_y", 0.0))
        max_x = float(ar.get("max_x", ar.get("width", ARENA_W)))
        max_y = float(ar.get("max_y", ar.get("height", ARENA_H)))
        horizon = cfg["ARB_HORIZON"]
        t1 = min(cfg["ARB_STAGE1_T"], horizon * 0.5)

        enemies = state.get("enemies", [])
        bosses = state.get("bosses", [])
        dashes = state.get("dashes", [])
        projs = state.get("projectiles", [])
        aoes = state.get("aoes", [])
        lasers = state.get("lasers", [])
        hazards = state.get("hazards", [])
        weapons = state.get("weapons", [{"max_range": 320.0}])
        loot = state.get("loot", [])
        loot_aliens = state.get("loot_aliens", [])
        cons = state.get("consumables", [])
        trees = state.get("trees", [])
        recent_tree_drops = state.get("recent_tree_drops", [])
        evos = state.get("evo_targets", [])
        turret_count = int(state.get("turret_count", 0))
        turret_anchor = state.get("turret_anchor", {})
        wave_time_left = float(state.get("wave_time_left", 99.0))
        wall_edge = min(min(p0x - min_x, max_x - p0x), min(p0y - min_y, max_y - p0y))
        escaping = self._update_pin(p0x, p0y, speed, wall_edge)
        pin_tan = self._wall_tangent(p0x, p0y, min_x, min_y, max_x, max_y) if escaping else (0.0, 0.0)

        can_move_atk = state.get("can_attack_while_moving", True)
        has_stand = state.get("has_stand_bonus", False)
        has_moving = state.get("has_moving_bonus", False)
        is_flee = profile.flee_mode
        is_bull_rush = profile.bull_mode and hp_ratio >= cfg["BULL_ATTACK_HP_RATIO"]

        rush_factor = 0.0
        if 0.0 < wave_time_left < cfg["ARB_WAVE_RUSH_START"]:
            rush_factor = clamp((cfg["ARB_WAVE_RUSH_START"] - wave_time_left) / cfg["ARB_WAVE_RUSH_START"], 0.0, 1.0)
        straight_rush = 0.0 < wave_time_left <= cfg["ARB_WAVE_RUSH_STRAIGHT"]

        min_r = min((float(w["max_range"]) for w in weapons if w.get("max_range", 0) > 0), default=cfg["DEFAULT_ENGAGE_DISTANCE"])
        max_r = max((float(w["max_range"]) for w in weapons if w.get("max_range", 0) > 0), default=cfg["DEFAULT_ENGAGE_DISTANCE"])
        engage_d = self._engage_dist(profile, hp_ratio, min_r, max_r)
        ne_d = math.inf
        ne_pos = (0.0, 0.0)
        has_in_range = False
        for lst, def_r in ((enemies, 22.0), (bosses, 48.0)):
            for u in lst:
                ed = math.hypot(u["x"] - p0x, u["y"] - p0y) - u.get("r", def_r)
                if ed < ne_d:
                    ne_d = ed
                    ne_pos = (u["x"], u["y"])
                if ed <= max_r:
                    has_in_range = True

        goals = []
        tree_trade_active = False
        has_high_goal = False
        if not is_flee and not profile.no_weapons and weapons and loot_aliens:
            stop_la = clamp(min_r * 0.7, 55.0, 220.0)
            bla = min(loot_aliens, key=lambda a: math.hypot(a["x"] - p0x, a["y"] - p0y))
            goals.append((bla["x"], bla["y"], cfg["ARB_LOOT_ALIEN_REWARD"], stop_la, 460.0))
        if evos:
            bp = min(evos, key=lambda e: math.hypot(e["x"] - p0x, e["y"] - p0y))
            bd = math.hypot(bp["x"] - p0x, bp["y"] - p0y)
            attr_mult = 1.0 if bp.get("attracted_at_end", False) else cfg["ARB_EVO_UNATTRACTED_MULT"]
            evo_val = cfg["ARB_EVO_REWARD"] * attr_mult * (1.0 + 0.85 * rush_factor)
            goals.append((bp["x"], bp["y"], evo_val, 0.0, 420.0))
            if bd < 560.0:
                has_high_goal = True
        crates = [c for c in cons if c.get("is_crate", False)]
        fruits = [c for c in cons if not c.get("is_crate", False)]
        if crates:
            bc = min(crates, key=lambda c: math.hypot(c["x"] - p0x, c["y"] - p0y))
            cd = math.hypot(bc["x"] - p0x, bc["y"] - p0y)
            goals.append((bc["x"], bc["y"], cfg["ARB_CRATE_REWARD"] * (1.0 + 0.65 * rush_factor), 0.0, 380.0))
            if cd < 520.0:
                has_high_goal = True
        if fruits:
            bf = min(fruits, key=lambda c: math.hypot(c["x"] - p0x, c["y"] - p0y))
            fd = math.hypot(bf["x"] - p0x, bf["y"] - p0y)
            fv = cfg["ARB_FRUIT_REWARD"] * 0.18
            if hp_ratio < 0.78:
                fv = cfg["ARB_FRUIT_REWARD"] * clamp(2.4 - 1.6 * hp_ratio, 0.9, 2.2) * (1.0 + 0.4 * rush_factor)
                if fd < 420.0:
                    has_high_goal = True
            elif hp_ratio < 0.92:
                fv = cfg["ARB_FRUIT_REWARD"] * 0.35
            goals.append((bf["x"], bf["y"], fv, 0.0, 340.0))
        if recent_tree_drops:
            bdp = min(recent_tree_drops, key=lambda t: math.hypot(t["x"] - p0x, t["y"] - p0y))
            bdd = math.hypot(bdp["x"] - p0x, bdp["y"] - p0y)
            if bdd < 420.0:
                lmult = 1.45 if hp_ratio < 0.65 else 1.0
                goals.append((bdp["x"], bdp["y"], cfg["ARB_TREE_DROP_LINGER_REWARD"] * lmult, 32.0, 260.0))
                has_high_goal = True
        if not is_flee and not profile.no_weapons and weapons and trees:
            dr = clamp(min_r * 0.78, 65.0, 240.0)
            best_t = None
            best_rank = math.inf
            for t in trees:
                td = math.hypot(t["x"] - p0x, t["y"] - p0y)
                if td > 720.0:
                    continue
                thp = clamp(float(t.get("hp_ratio", 1.0)), 0.0, 1.0)
                if self._nearest_enemy_surface(t["x"], t["y"], [], bosses) < 80.0:
                    continue
                if hp_ratio < 0.30 and self._nearest_enemy_surface(t["x"], t["y"], enemies, []) < 100.0:
                    continue
                rank = td / (1.0 + 0.6 * (1.0 - thp))
                if rank < best_rank:
                    best_rank = rank
                    best_t = (t, td, thp)
            if best_t is not None:
                bt, btd, bthp = best_t
                dmult = 1.0 + (cfg["ARB_TREE_DAMAGED_MULT"] - 1.0) * clamp(1.0 - bthp, 0.0, 1.0)
                if hp_ratio >= cfg["ARB_TREE_TRADE_HP_MIN"] and (btd < 360.0 or (bthp < 0.98 and btd < 440.0)):
                    tree_trade_active = True
                tval = cfg["ARB_TREE_REWARD"] * dmult * (1.35 if tree_trade_active else 1.0) * (1.0 + 0.55 * rush_factor)
                st = dr if btd > dr else (dr * 0.55)
                if btd > dr or bthp < 0.98:
                    goals.append((bt["x"], bt["y"], tval, st, 480.0))
                    if btd < 440.0:
                        has_high_goal = True
        if loot:
            bl = min(loot, key=lambda l: math.hypot(l["x"] - p0x, l["y"] - p0y))
            if math.hypot(bl["x"] - p0x, bl["y"] - p0y) < 520.0:
                goals.append((bl["x"], bl["y"], cfg["ARB_LOOT_REWARD"], 0.0, 240.0))

        urgent_rush = straight_rush and has_high_goal and hp_ratio >= cfg["ARB_TREE_TRADE_HP_MIN"]
        mob_trade_mult = 0.55 if (tree_trade_active or urgent_rush) else 1.0

        threats = []
        cull_b = speed * horizon + cfg["ARB_ROOM_CAP"] + 280.0
        for lst, wt, def_r, is_boss in ((enemies, 1.0, 22.0, False), (bosses, 1.65, 48.0, True)):
            for u in lst:
                ux, uy = float(u["x"]), float(u["y"])
                if (ux - p0x) ** 2 + (uy - p0y) ** 2 > cull_b ** 2:
                    continue
                vx, vy = self._enemy_vel(p0x, p0y, u, 1.15 if is_flee else 1.0)
                ur = float(u.get("r", def_r))
                dmg = max(float(u.get("dmg", 10.0)), 1.0)
                eff_dmg = dmg * mit
                persist = 1.6 if math.hypot(vx, vy) >= speed * 0.9 else 1.0
                rmult = 0.25 if (is_bull_rush and not is_boss) else 1.0
                tradeable = (not is_boss) and (eff_dmg < hp * 0.25)
                tmult = mob_trade_mult if tradeable else 1.0
                coef = dmg * mit * self._lethality(dmg, hp, mit) * cfg["ARB_W_CONTACT"] * wt * persist * rmult * tmult
                tr = (ur + body_r) * (1.0 + 0.12 * (caution - 1.0))
                sr = tr * cfg["ARB_HIT_MARGIN"]
                threats.append((ux, uy, vx, vy, tr, sr, 0.0, horizon, coef, False, True))

        cull_d = speed * horizon + 900.0
        for dc in dashes:
            dxp, dyp = float(dc["x"]), float(dc["y"])
            if (dxp - p0x) ** 2 + (dyp - p0y) ** 2 > cull_d ** 2:
                continue
            dvx, dvy = float(dc.get("vx", 0.0)), float(dc.get("vy", 0.0))
            ts = max(0.0, float(dc.get("t_start", 0.0)))
            te = max(ts + 0.01, float(dc.get("t_end", horizon)))
            if ts > horizon:
                continue
            dr = float(dc.get("r", 26.0))
            ddmg = max(float(dc.get("dmg", 14.0)), 1.0)
            dcoef = ddmg * mit * self._lethality(ddmg, hp, mit) * cfg["ARB_W_DASH"]
            dtr = (dr + body_r) * (1.0 + 0.18 * (caution - 1.0))
            dsr = dtr * cfg["ARB_HIT_MARGIN"]
            threats.append((dxp, dyp, dvx, dvy, dtr, dsr, ts, te, dcoef, False, False))

        for p in projs:
            px, py = float(p["x"]), float(p["y"])
            vx, vy = float(p["vx"]), float(p["vy"])
            vm = math.hypot(vx, vy)
            scan_t = clamp(cfg["ARB_SCAN_DISTANCE"] / max(vm, 1.0), horizon, cfg["ARB_SCAN_MAX"])
            mpd = speed * scan_t + vm * scan_t + 160.0
            if (px - p0x) ** 2 + (py - p0y) ** 2 > mpd * mpd:
                continue
            ts = max(0.0, float(p.get("t_start", 0.0)))
            te_raw = float(p.get("t_end", -1.0))
            te = scan_t if te_raw < 0.0 else min(scan_t, te_raw)
            if te <= ts:
                continue
            pr = float(p.get("r", 10.0))
            dmg = max(float(p.get("dmg", 10.0)), 1.0)
            coef = dmg * mit * self._lethality(dmg, hp, mit) * cfg["ARB_W_PROJ"]
            tr = (pr + body_r) * (1.0 + 0.25 * (caution - 1.0))
            sr = tr * cfg["ARB_HIT_MARGIN"]
            threats.append((px + vx * ts, py + vy * ts, vx, vy, tr, sr, ts, te, coef, False, False))

        cull_a = speed * horizon + 380.0
        for a in aoes:
            ax, ay = float(a["x"]), float(a["y"])
            if (ax - p0x) ** 2 + (ay - p0y) ** 2 > cull_a ** 2:
                continue
            ts = max(0.0, float(a.get("t_start", 0.0)))
            te = min(horizon, float(a.get("t_end", horizon)))
            if te <= ts:
                continue
            ar_r = float(a.get("r", 32.0))
            dmg = max(float(a.get("dmg", 12.0)), 1.0)
            coef = dmg * mit * self._lethality(dmg, hp, mit) * cfg["ARB_W_AOE"]
            tr = ar_r + body_r
            sr = tr * cfg["ARB_HIT_MARGIN"]
            threats.append((ax, ay, 0.0, 0.0, tr, sr, ts, te, coef, False, False))

        for h in hazards:
            hx, hy = float(h["x"]), float(h["y"])
            if (hx - p0x) ** 2 + (hy - p0y) ** 2 > cull_a ** 2:
                continue
            hr = float(h.get("r", 42.0))
            hw = float(h.get("weight", 1.0))
            dmg = 8.0 * hw
            coef = dmg * mit * self._lethality(dmg, hp, mit) * cfg["ARB_W_HAZARD"]
            tr = hr + body_r
            sr = tr * 1.35
            threats.append((hx, hy, 0.0, 0.0, tr, sr, 0.0, horizon, coef, True, False))

        active_lasers = []
        max_ld = speed * horizon + cfg["LASER_DANGER_WIDTH"] * caution + 120.0
        for l in lasers:
            ox, oy = float(l["x"]), float(l["y"])
            dx, dy = float(l["dx"]), float(l["dy"])
            lm = math.hypot(dx, dy)
            if lm < 0.1:
                continue
            nx, ny = dx / lm, dy / lm
            if self._ray_dist(p0x, p0y, ox, oy, nx, ny) <= max_ld:
                dmg = max(float(l.get("dmg", 16.0)), 1.0)
                lcoef = dmg * mit * self._lethality(dmg, hp, mit) * cfg["ARB_W_LASER"]
                active_lasers.append((ox, oy, nx, ny, lcoef))

        def eval_seg_risk(sx0, sy0, svx, svy, st0, st1):
            dt = st1 - st0
            if dt <= 1e-4:
                return 0.0
            sx1, sy1 = sx0 + svx * dt, sy0 + svy * dt
            smx, smy = (sx0 + sx1) * 0.5, (sy0 + sy1) * 0.5
            tot = 0.0
            for tx, ty, vx, vy, tr, sr, ts, te, coef, is_mark, is_homing in threats:
                ov_s = max(st0, ts)
                ov_e = min(st1, te)
                if ov_e <= ov_s:
                    continue
                span = ov_e - ov_s
                t_rel = ov_s - ts
                txs, tys = tx + vx * t_rel, ty + vy * t_rel
                evx, evy = vx, vy
                if is_homing and vx * vx + vy * vy > 400.0:
                    tm_x, tm_y = smx - txs, smy - tys
                    tm_l = math.hypot(tm_x, tm_y)
                    if tm_l > 1.0:
                        vmag = math.hypot(vx, vy)
                        hvx, hvy = tm_x / tm_l * vmag, tm_y / tm_l * vmag
                        hb = cfg["ARB_HOMING_BEND"]
                        evx = vx + (hvx - vx) * hb
                        evy = vy + (hvy - vy) * hb
                pxs, pys = sx0 + svx * (ov_s - st0), sy0 + svy * (ov_s - st0)
                wx, wy = txs - pxs, tys - pys
                rx, ry = evx - svx, evy - svy
                denom = rx * rx + ry * ry
                thit = clamp(-(wx * rx + wy * ry) / denom, 0.0, span) if denom > 1e-6 else 0.0
                mx, my = wx + rx * thit, wy + ry * thit
                d2 = mx * mx + my * my
                if d2 < sr * sr:
                    hit = self._hit_risk(math.sqrt(d2), tr, sr, is_mark)
                    if hit > 0.0:
                        when = ov_s + thit
                        urg = max(1.0 / (1.0 + cfg["ARB_TIME_URGENCY"] * when), cfg["ARB_MIN_DISCOUNT"])
                        tot += coef * hit * urg
            if active_lasers:
                lw = cfg["LASER_DANGER_WIDTH"] * caution
                for ox, oy, nx, ny, lcoef in active_lasers:
                    md = min(
                        self._ray_dist(sx0, sy0, ox, oy, nx, ny),
                        self._ray_dist(smx, smy, ox, oy, nx, ny),
                        self._ray_dist(sx1, sy1, ox, oy, nx, ny),
                    )
                    if md < lw:
                        urg = max(1.0 / (1.0 + cfg["ARB_TIME_URGENCY"] * st0), cfg["ARB_MIN_DISCOUNT"])
                        tot += lcoef * (1.0 - md / lw) * urg
            return tot

        def terminal_cost(d1x, d1y, p1x, p1y, ex, ey, prev_risk, danger_level):
            total = 0.0
            room = cfg["ARB_ROOM_CAP"]
            enc_x = enc_y = enc_w = 0.0
            enc_sq = cfg["ARB_ENCLOSE_RADIUS"] ** 2
            scan_sq = max(enc_sq, cfg["ARB_ROOM_CAP"] ** 2)
            for tx, ty, vx, vy, tr, sr, ts, te, coef, is_mark, is_homing in threats:
                if is_mark or ts >= horizon or te <= 0.0:
                    continue
                t_hspan = max(min(horizon, te) - ts, 0.0)
                fx, fy = tx + vx * t_hspan, ty + vy * t_hspan
                ox, oy = fx - ex, fy - ey
                osq = ox * ox + oy * oy
                if osq < scan_sq:
                    dist = math.sqrt(osq)
                    edge = dist - tr
                    if edge < room:
                        room = edge
                    if osq < enc_sq and dist > 1.0:
                        enc_x += ox / dist
                        enc_y += oy / dist
                        enc_w += 1.0
            rrel = 0.45 if straight_rush else 1.0
            if room < cfg["ARB_ROOM_CAP"]:
                rm = 0.35 if is_bull_rush else rrel
                total += cfg["ARB_W_ROOM"] * rm * (1.0 - max(room, 0.0) / cfg["ARB_ROOM_CAP"])
            if enc_w >= 3.0:
                total += cfg["ARB_W_ENCLOSE"] * rrel * (1.0 - math.hypot(enc_x, enc_y) / enc_w)
            wx = min(ex - min_x, max_x - ex)
            wy = min(ey - min_y, max_y - ey)
            wcap = cfg["ARB_WALL_CAP"]
            if wx < wcap:
                tx = 1.0 - max(wx, 0.0) / wcap
                total += cfg["ARB_W_WALL"] * rrel * 0.5 * tx * tx
            if wy < wcap:
                ty = 1.0 - max(wy, 0.0) / wcap
                total += cfg["ARB_W_WALL"] * rrel * 0.5 * ty * ty
            if ne_d < math.inf and not escaping:
                end_ed = math.hypot(ne_pos[0] - ex, ne_pos[1] - ey)
                if is_bull_rush:
                    total -= cfg["ARB_W_DPS"] * 1.2 / (1.0 + end_ed / 260.0)
                elif not is_flee:
                    if profile.pursue_enemies or end_ed < max_r:
                        total -= cfg["ARB_W_DPS"] / (1.0 + abs(end_ed - engage_d) / 220.0)
            if not escaping and not is_flee and turret_count >= 2 and turret_anchor:
                td_a = math.hypot(ex - float(turret_anchor["x"]), ey - float(turret_anchor["y"]))
                if td_a > cfg["ARB_TURRET_LEASH"]:
                    total += cfg["ARB_W_TURRET_ANCHOR"] * min((td_a - cfg["ARB_TURRET_LEASH"]) / 260.0, 2.0)
            gmult = 0.25 if escaping else 1.0
            for gx, gy, gv, gs, gsc in goals:
                gd_end = max(math.hypot(gx - ex, gy - ey) - gs, 0.0)
                gd_s1 = max(math.hypot(gx - p1x, gy - p1y) - gs, 0.0)
                if gs <= 35.0:
                    gd_end = min(gd_end, max(self._seg_dist(gx, gy, p1x, p1y, ex, ey) - gs, 0.0))
                    gd_s1 = min(gd_s1, max(self._seg_dist(gx, gy, p0x, p0y, p1x, p1y) - gs, 0.0))
                total -= (gv * gmult) * (0.65 / (1.0 + gd_end / gsc) + 0.35 / (1.0 + gd_s1 / gsc))
            dmag = math.hypot(d1x, d1y)
            if escaping and dmag > 0.1:
                total -= cfg["ARB_W_PIN_TANGENT"] * abs((d1x / dmag) * pin_tan[0] + (d1y / dmag) * pin_tan[1])
            if dmag < 0.1:
                if escaping:
                    total += cfg["ARB_W_PIN_TANGENT"]
                elif not can_move_atk and has_in_range:
                    total -= cfg["ARB_SOLDIER_STAND_BONUS"]
                elif has_stand and not has_moving and has_in_range:
                    total -= cfg["ARB_STAND_BONUS"]
                elif has_moving:
                    total += cfg["ARB_NEVER_STILL_COST"]
            else:
                pmx, pmy = self.prev_move
                pmag = math.hypot(pmx, pmy)
                if pmag > 0.14:
                    hmult = 1.0 / (1.0 + 3.0 * max(prev_risk, danger_level))
                    al = (d1x / dmag) * (pmx / pmag) + (d1y / dmag) * (pmy / pmag)
                    total -= cfg["ARB_W_HYST"] * hmult * al
                    if al < -0.5:
                        total += cfg["ARB_W_REVERSE"] * hmult * (-al - 0.5)
            return total

        n_dirs = int(cfg["ARB_DIRS"])
        n_micro = int(cfg["ARB_MICRO_DIRS"])
        mspd = cfg["ARB_MICRO_SPEED"]
        cands = [(math.cos(TAU * k / n_dirs), math.sin(TAU * k / n_dirs)) for k in range(n_dirs)]
        cands += [(math.cos(TAU * k / n_micro) * mspd, math.sin(TAU * k / n_micro) * mspd) for k in range(n_micro)]
        cands.append((0.0, 0.0))

        prev_risk = 0.0
        pmx, pmy = self.prev_move
        if pmx * pmx + pmy * pmy > 0.02:
            ppx, ppy = self._clamp_pos(p0x + pmx * speed * t1, p0y + pmy * speed * t1, min_x, min_y, max_x, max_y, body_r)
            prev_risk = eval_seg_risk(p0x, p0y, (ppx - p0x) / t1, (ppy - p0y) / t1, 0.0, t1)

        s1 = []
        min_s1_risk = math.inf
        best_dir = (0.0, 0.0)
        best_d2 = (0.0, 0.0)
        straight_best = math.inf
        for d in cands:
            p1x, p1y = self._clamp_pos(p0x + d[0] * speed * t1, p0y + d[1] * speed * t1, min_x, min_y, max_x, max_y, body_r)
            c1 = eval_seg_risk(p0x, p0y, (p1x - p0x) / t1, (p1y - p0y) / t1, 0.0, t1)
            min_s1_risk = min(min_s1_risk, c1)
            p2x, p2y = self._clamp_pos(p1x + d[0] * speed * (horizon - t1), p1y + d[1] * speed * (horizon - t1), min_x, min_y, max_x, max_y, body_r)
            c2 = eval_seg_risk(p1x, p1y, (p2x - p1x) / (horizon - t1), (p2y - p1y) / (horizon - t1), t1, horizon)
            ts = terminal_cost(d[0], d[1], p1x, p1y, p2x, p2y, prev_risk, 0.0)
            tot = c1 + c2 + ts
            s1.append((c1 + ts * 0.28 + c2 * 0.35, tot, d, p1x, p1y, c1))
            if tot < straight_best:
                straight_best = tot
                best_dir = d
                best_d2 = d

        danger_level = max(prev_risk, min_s1_risk)
        s1.sort(key=lambda e: e[0])
        base_s2 = [(math.cos(TAU * k / 8.0), math.sin(TAU * k / 8.0)) for k in range(8)] + [(0.0, 0.0)]
        best_cost = math.inf
        for ent in s1[:int(cfg["ARB_STAGE2_TOP"])]:
            _, _, d1, p1x, p1y, c1 = ent
            s2_list = list(base_s2)
            dm = math.hypot(d1[0], d1[1])
            if dm > 0.1:
                s2_list.append((d1[0] / dm, d1[1] / dm))
            lbest = math.inf
            ld2 = (0.0, 0.0)
            for d2 in s2_list:
                p2x, p2y = self._clamp_pos(p1x + d2[0] * speed * (horizon - t1), p1y + d2[1] * speed * (horizon - t1), min_x, min_y, max_x, max_y, body_r)
                c2 = eval_seg_risk(p1x, p1y, (p2x - p1x) / (horizon - t1), (p2y - p1y) / (horizon - t1), t1, horizon)
                tot = c1 + c2 + terminal_cost(d1[0], d1[1], p1x, p1y, p2x, p2y, prev_risk, danger_level)
                if tot < lbest:
                    lbest = tot
                    ld2 = d2
            if lbest < best_cost:
                best_cost = lbest
                best_dir = d1
                best_d2 = ld2

        if best_dir[0] ** 2 + best_dir[1] ** 2 > 0.01:
            mag = math.hypot(best_dir[0], best_dir[1])
            step = (TAU / (n_dirs if mag >= 0.8 else n_micro)) * 0.5
            for _ in range(int(cfg["ARB_REFINE_ROUNDS"])):
                imp, imp_d2 = best_dir, best_d2
                for s in (step, -step):
                    cs, sn = math.cos(s), math.sin(s)
                    rc = (best_dir[0] * cs - best_dir[1] * sn, best_dir[0] * sn + best_dir[1] * cs)
                    p1x, p1y = self._clamp_pos(p0x + rc[0] * speed * t1, p0y + rc[1] * speed * t1, min_x, min_y, max_x, max_y, body_r)
                    c1 = eval_seg_risk(p0x, p0y, (p1x - p0x) / t1, (p1y - p0y) / t1, 0.0, t1)
                    rm = math.hypot(rc[0], rc[1])
                    for d2 in ((rc[0] / rm, rc[1] / rm), best_d2, (0.0, 0.0)):
                        p2x, p2y = self._clamp_pos(p1x + d2[0] * speed * (horizon - t1), p1y + d2[1] * speed * (horizon - t1), min_x, min_y, max_x, max_y, body_r)
                        c2 = eval_seg_risk(p1x, p1y, (p2x - p1x) / (horizon - t1), (p2y - p1y) / (horizon - t1), t1, horizon)
                        tot = c1 + c2 + terminal_cost(rc[0], rc[1], p1x, p1y, p2x, p2y, prev_risk, danger_level)
                        if tot < best_cost:
                            best_cost = tot
                            imp = rc
                            imp_d2 = d2
                best_dir, best_d2 = imp, imp_d2
                step *= 0.5

        self.prev_move = best_dir
        return best_dir


def _fast_octant(dx, dy):
    ax = dx if dx >= 0.0 else -dx
    ay = dy if dy >= 0.0 else -dy
    if ax >= ay * 2.41421356:
        return 0 if dx >= 0.0 else 4
    if ay >= ax * 2.41421356:
        return 2 if dy >= 0.0 else 6
    if dx >= 0.0:
        return 1 if dy >= 0.0 else 7
    return 3 if dy >= 0.0 else 5


class SimArbiterV04:
    """Exact mirror of Xixi-AIAutoMove v0.4.0 zero-stutter scalar arbiter.gd."""

    def __init__(self, cfg=None):
        self.cfg = cfg if cfg is not None else load_config()
        self.prev_move = (0.0, 0.0)
        self.pin_hist = []
        self.pin_frames = 0
        self._rebuild_tables()

    def _rebuild_tables(self):
        n_dirs = int(self.cfg["ARB_DIRS"])
        n_micro = int(self.cfg["ARB_MICRO_DIRS"])
        micro_spd = float(self.cfg["ARB_MICRO_SPEED"])
        self._init_n_dirs = n_dirs
        self._init_n_micro = n_micro
        cx, cy, cm = [], [], []
        for k in range(n_dirs):
            a = TAU * k / n_dirs
            cx.append(math.cos(a))
            cy.append(math.sin(a))
            cm.append(False)
        for k in range(n_micro):
            a = TAU * k / n_micro
            cx.append(math.cos(a) * micro_spd)
            cy.append(math.sin(a) * micro_spd)
            cm.append(True)
        cx.append(0.0)
        cy.append(0.0)
        cm.append(True)
        self._cx, self._cy, self._cm = cx, cy, cm
        self._cand_count = len(cx)
        pang_list = (0.0, 0.95993, -0.95993, 1.91986, -1.91986)
        self._pcos = [math.cos(p) for p in pang_list] + [0.0]
        self._psin = [math.sin(p) for p in pang_list] + [0.0]
        self._pzero = [False] * len(pang_list) + [True]
        self._pcount = len(self._pcos)
        self._fb_x = [math.cos(TAU * k / 6.0) for k in range(6)]
        self._fb_y = [math.sin(TAU * k / 6.0) for k in range(6)]

    def _update_pin(self, p0x, p0y, speed, wall_edge):
        self.pin_hist.append((p0x, p0y))
        win = int(self.cfg["ARB_PIN_WINDOW"])
        if len(self.pin_hist) > win:
            self.pin_hist.pop(0)
        if len(self.pin_hist) < win:
            return False
        ox, oy = self.pin_hist[0]
        if wall_edge < 150.0 and math.hypot(p0x - ox, p0y - oy) < speed * 0.14:
            self.pin_frames = 18
        elif self.pin_frames > 0:
            self.pin_frames -= 1
        return self.pin_frames > 0

    def _wall_escape_tangent(self, p0x, p0y, min_x, min_y, max_x, max_y):
        dl, dr = p0x - min_x, max_x - p0x
        dt, db = p0y - min_y, max_y - p0y
        if min(dl, dr) <= min(dt, db):
            return 0.0, (1.0 if dt < db else -1.0)
        return (1.0 if dl < dr else -1.0), 0.0

    def _lethality(self, raw_dmg, hp, mit):
        frac = clamp((raw_dmg * mit) / max(hp, 1.0), 0.0, 1.0)
        return 1.0 + self.cfg["ARB_LETHALITY"] * frac

    def _seg_dist(self, px, py, ax, ay, bx, by):
        abx, aby = bx - ax, by - ay
        ab2 = abx * abx + aby * aby
        if ab2 < 1e-4:
            return math.sqrt((px - ax) ** 2 + (py - ay) ** 2)
        t = clamp(((px - ax) * abx + (py - ay) * aby) / ab2, 0.0, 1.0)
        dx = px - (ax + abx * t)
        dy = py - (ay + aby * t)
        return math.sqrt(dx * dx + dy * dy)

    def _ray_dist(self, px, py, ox, oy, dx, dy):
        rx, ry = px - ox, py - oy
        proj = rx * dx + ry * dy
        if proj < 0.0:
            proj = 0.0
        ex, ey = rx - dx * proj, ry - dy * proj
        return math.sqrt(ex * ex + ey * ey)

    def _nearest_enemy_surface_xy(self, px, py, enemies, bosses):
        md = 1e30
        for u in enemies:
            dx = float(u["x"]) - px
            dy = float(u["y"]) - py
            ed = math.sqrt(dx * dx + dy * dy) - float(u.get("r", 22.0))
            if ed < 0.0:
                ed = 0.0
            if ed < md:
                md = ed
        for b in bosses:
            dx = float(b["x"]) - px
            dy = float(b["y"]) - py
            bd = math.sqrt(dx * dx + dy * dy) - float(b.get("r", 48.0))
            if bd < 0.0:
                bd = 0.0
            if bd < md:
                md = bd
        return md

    def _engage_dist(self, profile, hp_ratio, min_r, max_r):
        cfg = self.cfg
        scale = profile.engage_scale
        if profile.fixed_engage_distance is not None:
            return profile.fixed_engage_distance * scale
        agg = max(min_r * 0.85, cfg["MIN_ENGAGE_DISTANCE"])
        safe = max(max_r * 0.92, cfg["SAFE_FALLBACK_DISTANCE"])
        span = cfg["ENGAGE_HP_HIGH"] - cfg["ENGAGE_HP_LOW"]
        t = clamp((hp_ratio - cfg["ENGAGE_HP_LOW"]) / span, 0.0, 1.0) if span > 0 else 1.0
        return (agg * t + safe * (1.0 - t)) * scale

    def choose(self, state, profile=None):
        cfg = self.cfg
        sqrt = math.sqrt
        profile = profile or Profile()
        pl = state["player"]
        p0x, p0y = float(pl["x"]), float(pl["y"])
        speed = max(float(pl.get("speed", 350.0)), 60.0)
        hp = max(float(pl.get("hp", 1.0)), 1.0)
        max_hp = max(float(pl.get("max_hp", 1.0)), 1.0)
        hp_ratio = clamp(hp / max_hp, 0.0, 1.0)
        body_r = max(float(pl.get("r", cfg["ARB_PLAYER_RADIUS"])), 12.0)
        mit = clamp(float(pl.get("mitigation", 1.0)), 0.1, 2.0)
        caution = clamp(float(profile.dodge_caution), 0.7, 2.0)

        ar = state.get("arena", {"width": ARENA_W, "height": ARENA_H})
        min_x = float(ar.get("min_x", 0.0))
        min_y = float(ar.get("min_y", 0.0))
        max_x = float(ar.get("max_x", ar.get("width", ARENA_W)))
        max_y = float(ar.get("max_y", ar.get("height", ARENA_H)))
        cx_arena = (min_x + max_x) * 0.5
        cy_arena = (min_y + max_y) * 0.5
        half_w = max((max_x - min_x) * 0.5, 1.0)
        half_h = max((max_y - min_y) * 0.5, 1.0)
        cmin_x, cmin_y = min_x + body_r, min_y + body_r
        cmax_x, cmax_y = max_x - body_r, max_y - body_r

        wall_edge = min(min(p0x - min_x, max_x - p0x), min(p0y - min_y, max_y - p0y))
        escaping = self._update_pin(p0x, p0y, speed, wall_edge)
        pin_tx, pin_ty = self._wall_escape_tangent(p0x, p0y, min_x, min_y, max_x, max_y) if escaping else (0.0, 0.0)

        enemies = state.get("enemies", [])
        bosses = state.get("bosses", [])
        dashes = state.get("dashes", [])
        projs = state.get("projectiles", [])
        aoes = state.get("aoes", [])
        lasers = state.get("lasers", [])
        hazards = state.get("hazards", [])
        weapons = state.get("weapons", [])
        loot = state.get("loot", [])
        loot_aliens = state.get("loot_aliens", [])
        cons = state.get("consumables", [])
        trees = state.get("trees", [])
        recent_tree_drops = state.get("recent_tree_drops", [])
        evos = state.get("evo_targets", [])
        priority_targets = state.get("priority_targets", [])
        guard_eggs = state.get("guard_eggs", [])
        sustain_zones = state.get("sustain_zones", [])
        turret_count = int(state.get("turret_count", 0))
        turret_anchor = state.get("turret_anchor", {})
        wave_time_left = float(state.get("wave_time_left", 99.0))
        aggression = clamp(float(state.get("aggression", 0.0)), 0.0, 1.0)
        stand_value = float(state.get("stand_value", 0.0))
        gold_on_stand = bool(state.get("gold_on_stand", False))
        full_hp_fruit_benefit = bool(state.get("full_hp_fruit_benefit", False))
        has_hungry_dino = bool(state.get("has_hungry_dino", False))

        can_move_atk = bool(state.get("can_attack_while_moving", True))
        raw_has_stand = bool(state.get("has_stand_bonus", False))
        has_stand = raw_has_stand or stand_value > 0.0
        has_moving = bool(state.get("has_moving_bonus", False))
        eff_stand_bonus = cfg["ARB_STAND_BONUS"] * max(stand_value, 1.0 if raw_has_stand else 0.0)
        is_flee = profile.flee_mode
        is_bull_rush = profile.bull_mode and hp_ratio >= cfg["BULL_ATTACK_HP_RATIO"]

        rush_factor = 0.0
        rush_start = cfg["ARB_WAVE_RUSH_START"]
        if 0.0 < wave_time_left < rush_start:
            rush_factor = clamp((rush_start - wave_time_left) / max(rush_start, 0.1), 0.0, 1.0)
        straight_rush = 0.0 < wave_time_left <= cfg["ARB_WAVE_RUSH_STRAIGHT"]

        min_r = 99999.0
        max_r = 0.0
        for w in weapons:
            wr = w.get("max_range", 0)
            if wr and float(wr) > 0.0:
                wf = float(wr)
                if wf < min_r:
                    min_r = wf
                if wf > max_r:
                    max_r = wf
        if max_r <= 0.0:
            max_r = cfg["DEFAULT_ENGAGE_DISTANCE"]
        if min_r > 9000.0:
            min_r = max_r
        base_engage_d = self._engage_dist(profile, hp_ratio, min_r, max_r)
        aggr_engage_target = max(min_r * 0.66, 90.0)
        engage_d = base_engage_d + (aggr_engage_target - base_engage_d) * (aggression * 0.75)

        has_in_range = False
        ne_x = ne_y = 0.0
        ne_d = 1e30
        near_crowd = 0
        for e in enemies:
            ex, ey = float(e["x"]), float(e["y"])
            d2_e = (ex - p0x) ** 2 + (ey - p0y) ** 2
            if d2_e < 67600.0:
                near_crowd += 1
            ed = sqrt(d2_e) - float(e.get("r", 22.0))
            if ed < ne_d:
                ne_d, ne_x, ne_y = ed, ex, ey
            if ed <= max_r:
                has_in_range = True
        for b in bosses:
            bx, by = float(b["x"]), float(b["y"])
            bd = sqrt((bx - p0x) ** 2 + (by - p0y) ** 2) - float(b.get("r", 48.0))
            if bd < ne_d:
                ne_d, ne_x, ne_y = bd, bx, by
            if bd <= max_r:
                has_in_range = True

        # Lock (ne_x, ne_y) onto an enemy threatening a friendly DinoEgg, or a nearby priority target.
        locked_egg_attacker = False
        if guard_eggs and enemies:
            best_att_d2 = 78400.0
            for ge in guard_eggs:
                gex, gey = float(ge.get("x", 0.0)), float(ge.get("y", 0.0))
                for en_g in enemies:
                    enx, eny = float(en_g["x"]), float(en_g["y"])
                    gad2 = (enx - gex) ** 2 + (eny - gey) ** 2
                    if gad2 < best_att_d2:
                        best_att_d2 = gad2
                        ne_x, ne_y = enx, eny
                        ne_d = sqrt((enx - p0x) ** 2 + (eny - p0y) ** 2)
                        locked_egg_attacker = True
        if not locked_egg_attacker and priority_targets:
            best_pt_d2 = 313600.0
            for pt_t in priority_targets:
                ptx, pty = float(pt_t.get("x", 0.0)), float(pt_t.get("y", 0.0))
                ptd2 = (ptx - p0x) ** 2 + (pty - p0y) ** 2
                if ptd2 < best_pt_d2:
                    best_pt_d2 = ptd2
                    ne_x, ne_y = ptx, pty
                    ne_d = sqrt(ptd2)

        has_ne = ne_d < 1e29

        # Goals
        gx, gy, gv, gs, gsc = [], [], [], [], []
        tree_trade_active = False
        has_high_goal = False
        close_pickup_lock = False
        if guard_eggs and not is_flee:
            stop_ge = clamp(min_r * 0.62, 70.0, 175.0)
            for ge in guard_eggs:
                gex, gey = float(ge.get("x", 0.0)), float(ge.get("y", 0.0))
                egg_hp = clamp(float(ge.get("hp_ratio", 1.0)), 0.0, 1.0)
                threatened = bool(ge.get("threatened", False))
                ge_val = cfg["ARB_GUARD_EGG_ALERT_REWARD"] if (threatened or egg_hp < 0.99) else cfg["ARB_GUARD_EGG_REWARD"]
                gx.append(gex); gy.append(gey); gv.append(ge_val); gs.append(stop_ge); gsc.append(380.0)
                if threatened or egg_hp < 0.99:
                    has_high_goal = True
        if sustain_zones:
            best_szx = best_szy = best_szv = 0.0
            best_szr = 140.0
            for sz in sustain_zones:
                sz_kind = str(sz.get("kind", "heal"))
                sz_val = 0.0
                sz_stop = 135.0
                if sz_kind == "moth":
                    sz_stop = 150.0
                    sz_val = cfg["ARB_DOC_MOTH_IDLE_REWARD"] if hp_ratio >= 0.80 else cfg["ARB_SUSTAIN_ZONE_REWARD"] * clamp(1.7 - hp_ratio, 0.7, 1.35)
                elif hp_ratio < 0.80:
                    sz_val = cfg["ARB_SUSTAIN_ZONE_REWARD"] * clamp(1.65 - hp_ratio, 0.6, 1.3)
                if sz_val > best_szv:
                    best_szv = sz_val
                    best_szx, best_szy = float(sz.get("x", 0.0)), float(sz.get("y", 0.0))
                    best_szr = sz_stop
            if best_szv > 0.0:
                gx.append(best_szx); gy.append(best_szy); gv.append(best_szv); gs.append(best_szr); gsc.append(340.0)
        if not is_flee and not profile.no_weapons and weapons and priority_targets:
            for pt_t in priority_targets:
                ptx, pty = float(pt_t.get("x", 0.0)), float(pt_t.get("y", 0.0))
                pk = int(pt_t.get("kind", 0))
                if pk == 2:
                    gx.append(ptx); gy.append(pty); gv.append(cfg["ARB_PRIO_EGG_REWARD"] * (0.75 + 0.45 * aggression)); gs.append(clamp(min_r * 0.70, 65.0, 215.0)); gsc.append(440.0)
                    has_high_goal = True
                elif pk == 1 and hp_ratio >= 0.48 and near_crowd <= 6:
                    gx.append(ptx); gy.append(pty); gv.append(cfg["ARB_PRIO_SUPPORT_REWARD"] * (0.55 + 0.65 * aggression)); gs.append(clamp(min_r * 0.76, 80.0, 245.0)); gsc.append(420.0)
        if not is_flee and not profile.no_weapons and weapons and loot_aliens:
            stop_la = clamp(min_r * 0.7, 55.0, 220.0)
            bla = min(loot_aliens, key=lambda a: (a["x"] - p0x) ** 2 + (a["y"] - p0y) ** 2)
            gx.append(float(bla["x"])); gy.append(float(bla["y"])); gv.append(cfg["ARB_LOOT_ALIEN_REWARD"]); gs.append(stop_la); gsc.append(460.0)
        if evos:
            bp = min(evos, key=lambda e: (e["x"] - p0x) ** 2 + (e["y"] - p0y) ** 2)
            ed2 = (bp["x"] - p0x) ** 2 + (bp["y"] - p0y) ** 2
            am = 1.0 if bp.get("attracted_at_end", False) else cfg["ARB_EVO_UNATTRACTED_MULT"]
            evo_val = cfg["ARB_EVO_REWARD"] * am * (1.0 + 0.85 * rush_factor)
            gx.append(float(bp["x"])); gy.append(float(bp["y"])); gv.append(evo_val); gs.append(0.0); gsc.append(420.0)
            if ed2 < 313600.0:
                has_high_goal = True
            if ed2 < 27225.0 and evo_val >= 9.0:
                close_pickup_lock = True
        bc_x = bc_y = bf_x = bf_y = 0.0
        bc_d2 = bf_d2 = 1e30
        bf_full_buff = False
        for c in cons:
            cx_v, cy_v = float(c["x"]), float(c["y"])
            d2 = (cx_v - p0x) ** 2 + (cy_v - p0y) ** 2
            if c.get("is_crate", False):
                if d2 < bc_d2:
                    bc_d2, bc_x, bc_y = d2, cx_v, cy_v
            else:
                if d2 < bf_d2:
                    bf_d2, bf_x, bf_y = d2, cx_v, cy_v
                    bf_full_buff = bool(c.get("full_hp_buff", False))
        if bc_d2 < 1e29:
            crate_val = cfg["ARB_CRATE_REWARD"] * (1.0 + 0.65 * rush_factor)
            gx.append(bc_x); gy.append(bc_y); gv.append(crate_val); gs.append(0.0); gsc.append(380.0)
            if bc_d2 < 270400.0:
                has_high_goal = True
            if bc_d2 < 27225.0 and crate_val >= 9.0:
                close_pickup_lock = True
        if bf_d2 < 1e29:
            fv = 0.0
            if hp_ratio >= 0.995:
                if bf_full_buff or full_hp_fruit_benefit:
                    fv = cfg["ARB_FRUIT_REWARD"] * 0.92
            elif has_hungry_dino and hp_ratio > 0.84:
                if bf_full_buff or full_hp_fruit_benefit:
                    fv = cfg["ARB_FRUIT_REWARD"] * 0.65
                else:
                    fv = 0.0
            elif hp_ratio < 0.78:
                fv = cfg["ARB_FRUIT_REWARD"] * clamp(2.4 - 1.6 * hp_ratio, 0.9, 2.3) * (1.0 + 0.4 * rush_factor)
                if bf_d2 < 176400.0:
                    has_high_goal = True
            elif hp_ratio < 0.92:
                fv = cfg["ARB_FRUIT_REWARD"] * 0.35
            else:
                fv = cfg["ARB_FRUIT_REWARD"] * 0.18
            if fv > 0.0:
                gx.append(bf_x); gy.append(bf_y); gv.append(fv); gs.append(0.0); gsc.append(340.0)
                if bf_d2 < 27225.0 and fv >= 9.0:
                    close_pickup_lock = True
        if recent_tree_drops:
            bdp = min(recent_tree_drops, key=lambda t: (t["x"] - p0x) ** 2 + (t["y"] - p0y) ** 2)
            dd2 = (bdp["x"] - p0x) ** 2 + (bdp["y"] - p0y) ** 2
            if dd2 < 176400.0:
                lm = 1.45 if hp_ratio < 0.65 else 1.0
                linger_val = cfg["ARB_TREE_DROP_LINGER_REWARD"] * lm
                gx.append(float(bdp["x"])); gy.append(float(bdp["y"])); gv.append(linger_val); gs.append(32.0); gsc.append(260.0)
                has_high_goal = True
        if not is_flee and not profile.no_weapons and weapons and trees:
            dr = clamp(min_r * 0.78, 65.0, 240.0)
            best_tx = best_ty = 0.0
            best_td = 1e30
            best_thp = 1.0
            best_rank = 1e30
            for t in trees:
                tx, ty = float(t["x"]), float(t["y"])
                td2 = (tx - p0x) ** 2 + (ty - p0y) ** 2
                if td2 > 518400.0:
                    continue
                thp = clamp(float(t.get("hp_ratio", 1.0)), 0.0, 1.0)
                if self._nearest_enemy_surface_xy(tx, ty, [], bosses) < 80.0:
                    continue
                if hp_ratio < 0.30 and self._nearest_enemy_surface_xy(tx, ty, enemies, []) < 100.0:
                    continue
                td = sqrt(td2)
                rank = td / (1.0 + 0.6 * (1.0 - thp))
                if rank < best_rank:
                    best_rank, best_td, best_tx, best_ty, best_thp = rank, td, tx, ty, thp
            if best_td < 1e29:
                dm = 1.0 + (cfg["ARB_TREE_DAMAGED_MULT"] - 1.0) * clamp(1.0 - best_thp, 0.0, 1.0)
                if near_crowd <= 3 and hp_ratio >= cfg["ARB_TREE_TRADE_HP_MIN"] and (best_td < 360.0 or (best_thp < 0.98 and best_td < 440.0)):
                    tree_trade_active = True
                crowd_scale = 0.45 if near_crowd >= 6 else 1.0
                tval = cfg["ARB_TREE_REWARD"] * dm * (1.35 if tree_trade_active else 1.0) * crowd_scale * (1.0 + 0.55 * rush_factor)
                st = dr if best_td > dr else (dr * 0.55)
                gx.append(best_tx); gy.append(best_ty); gv.append(tval); gs.append(st); gsc.append(480.0)
                if best_td < 440.0 and near_crowd <= 4:
                    has_high_goal = True
        if loot:
            bl_x = bl_y = 0.0
            bl_d2 = 1e30
            for item in loot:
                ix, iy = float(item["x"]), float(item["y"])
                id2 = (ix - p0x) ** 2 + (iy - p0y) ** 2
                if id2 < bl_d2:
                    bl_d2, bl_x, bl_y = id2, ix, iy
            if bl_d2 < 270400.0:
                loot_val = cfg["ARB_LOOT_REWARD"] * (0.15 if (gold_on_stand and wave_time_left > 7.0) else 1.0)
                gx.append(bl_x); gy.append(bl_y); gv.append(loot_val); gs.append(0.0); gsc.append(240.0)

        funnel_w = cfg["ARB_PICKUP_FUNNEL_W"]
        funnel_scale = cfg["ARB_PICKUP_FUNNEL_SCALE"]
        gcount = len(gx)
        urgent_rush = straight_rush and has_high_goal and hp_ratio >= cfg["ARB_TREE_TRADE_HP_MIN"]
        mob_trade_mult = cfg["ARB_TREE_TRADE_MULT"] if (tree_trade_active or urgent_rush) else 1.0
        max_goal_bonus = 0.0
        for gi in range(gcount):
            g_extra = funnel_w if (gs[gi] <= 5.0 and gv[gi] >= 6.0 and near_crowd <= 3) else 0.0
            max_goal_bonus += gv[gi] * (1.0 + g_extra)
        max_goal_bonus += cfg["ARB_W_DPS"] * (1.2 + cfg["ARB_AGGR_DPS_BOOST"]) + max(cfg["ARB_SOLDIER_STAND_BONUS"], eff_stand_bonus) + cfg["ARB_W_HYST"] + 2.0

        horizon = cfg["ARB_HORIZON"]
        t1 = min(cfg["ARB_STAGE1_T"], horizon * 0.5)
        t2_dt = max(horizon - t1, 0.001)
        inv_t1 = 1.0 / max(t1, 0.001)
        inv_t2 = 1.0 / t2_dt

        # Prepare capped threats & precomputed homing-clamped room threats
        cands = []
        rcands = []
        oct_press = [0.0] * 8
        cull_b = speed * horizon + cfg["ARB_ROOM_CAP"] + 210.0
        cull_b2 = cull_b * cull_b
        hm = cfg["ARB_HIT_MARGIN"]
        w_contact, w_dash, w_proj, w_aoe, w_haz = cfg["ARB_W_CONTACT"], cfg["ARB_W_DASH"], cfg["ARB_W_PROJ"], cfg["ARB_W_AOE"], cfg["ARB_W_HAZARD"]
        for lst, wt, def_r, is_boss in ((enemies, 1.0, 22.0, False), (bosses, 1.65, 48.0, True)):
            for u in lst:
                ux, uy = float(u["x"]), float(u["y"])
                dx, dy = ux - p0x, uy - p0y
                d2 = dx * dx + dy * dy
                if d2 > 313600.0 and d2 > cull_b2:
                    continue
                d = sqrt(d2)
                ur = float(u.get("r", def_r))
                surf_d = max(d - ur - body_r, 0.0)
                if d2 <= 313600.0:
                    oct_i = _fast_octant(dx, dy)
                    sd_n = 1.0 + surf_d / 115.0
                    press = (2.2 if is_boss else 1.0) / (sd_n * sd_n)
                    oct_press[oct_i] += 0.60 * press
                    oct_press[(oct_i + 1) & 7] += 0.20 * press
                    oct_press[(oct_i + 7) & 7] += 0.20 * press
                if d2 > cull_b2:
                    continue
                uvx, uvy = float(u.get("vx", 0.0)), float(u.get("vy", 0.0))
                if uvx * uvx + uvy * uvy <= 100.0:
                    uspd = float(u.get("speed", 0.0)) * (1.15 if is_flee else 1.0)
                    if uspd > 0.0 and d > 1.0:
                        uvx, uvy = (-dx / d) * uspd, (-dy / d) * uspd
                    else:
                        uvx = uvy = 0.0
                spd_u = sqrt(uvx * uvx + uvy * uvy)
                dmg = max(float(u.get("dmg", 10.0)), 1.0)
                eff_dmg = dmg * mit
                persist = 1.6 if spd_u >= speed * 0.9 else 1.0
                rmult = 0.25 if (is_bull_rush and not is_boss) else 1.0
                tradeable = (not is_boss) and (eff_dmg < hp * 0.25)
                tmult = mob_trade_mult if tradeable else 1.0
                coef = dmg * mit * self._lethality(dmg, hp, mit) * w_contact * wt * persist * rmult * tmult
                tr = (ur + body_r) * (1.0 + 0.12 * (caution - 1.0))
                sr = tr * hm
                tti = surf_d / max(speed + spd_u, 120.0)
                cands.append((tti - (0.25 if is_boss else 0.0), ux, uy, uvx, uvy, tr, sr, 0.0, horizon, coef, False, True, spd_u))
                move_d = min(spd_u * horizon, max(d - tr * 0.5, 0.0))
                rfx = ux + (-dx / d) * move_d if (d > 1.0 and move_d > 0.0) else ux
                rfy = uy + (-dy / d) * move_d if (d > 1.0 and move_d > 0.0) else uy
                rcands.append((surf_d, rfx, rfy, tr))

        cull_d2 = (speed * horizon + 900.0) ** 2
        for dc in dashes:
            dpx, dpy = float(dc["x"]), float(dc["y"])
            if (dpx - p0x) ** 2 + (dpy - p0y) ** 2 > cull_d2:
                continue
            ts = max(0.0, float(dc.get("t_start", 0.0)))
            if ts > horizon:
                continue
            te = max(ts + 0.01, float(dc.get("t_end", horizon)))
            dvx, dvy = float(dc.get("vx", 0.0)), float(dc.get("vy", 0.0))
            dr = float(dc.get("r", 26.0))
            ddmg = max(float(dc.get("dmg", 14.0)), 1.0)
            dcoef = ddmg * mit * self._lethality(ddmg, hp, mit) * w_dash
            dtr = (dr + body_r) * (1.0 + 0.18 * (caution - 1.0))
            cands.append((max(ts - 0.25, -0.35), dpx, dpy, dvx, dvy, dtr, dtr * hm, ts, te, dcoef, False, False, sqrt(dvx * dvx + dvy * dvy)))

        for p in projs:
            ppx, ppy = float(p["x"]), float(p["y"])
            pvx, pvy = float(p["vx"]), float(p["vy"])
            vm = sqrt(pvx * pvx + pvy * pvy)
            scan_t = clamp(cfg["ARB_SCAN_DISTANCE"] / max(vm, 1.0), horizon, cfg["ARB_SCAN_MAX"])
            max_pd = speed * scan_t + vm * scan_t + 140.0
            pdx, pdy = ppx - p0x, ppy - p0y
            pd2 = pdx * pdx + pdy * pdy
            if pd2 > max_pd * max_pd:
                continue
            ts = max(0.0, float(p.get("t_start", 0.0)))
            te_raw = float(p.get("t_end", -1.0))
            te = scan_t if te_raw < 0.0 else min(scan_t, te_raw)
            if te <= ts:
                continue
            pr = float(p.get("r", 10.0))
            dmg = max(float(p.get("dmg", 10.0)), 1.0)
            coef = dmg * mit * self._lethality(dmg, hp, mit) * w_proj
            tr = (pr + body_r) * (1.0 + 0.25 * (caution - 1.0))
            pd = sqrt(pd2)
            tti_p = max(pd - tr, 0.0) / max(vm + speed * 0.5, 120.0)
            moving_away = (pd > tr * 2.2 and (pdx * pvx + pdy * pvy) > 0.0)
            if moving_away:
                tti_p += 1.5
            p_prio = tti_p - 0.12
            cands.append((p_prio, ppx + pvx * ts, ppy + pvy * ts, pvx, pvy, tr, tr * hm, ts, te, coef, False, False, vm))
            if ts < horizon and pd < 420.0:
                hs = max(min(horizon, te) - ts, 0.0)
                rcands.append((pd * 1.15, ppx + pvx * (ts + hs), ppy + pvy * (ts + hs), tr))

        cull_a2 = (speed * horizon + 340.0) ** 2
        for a in aoes:
            ax, ay = float(a["x"]), float(a["y"])
            ad2 = (ax - p0x) ** 2 + (ay - p0y) ** 2
            if ad2 > cull_a2:
                continue
            ts = max(0.0, float(a.get("t_start", 0.0)))
            te = min(horizon, float(a.get("t_end", horizon)))
            if te <= ts:
                continue
            ar_r = float(a.get("r", 32.0))
            dmg = max(float(a.get("dmg", 12.0)), 1.0)
            coef = dmg * mit * self._lethality(dmg, hp, mit) * w_aoe
            tr = ar_r + body_r
            ad_surf = max(sqrt(ad2) - tr, 0.0)
            a_prio = min(ts, ad_surf / max(speed, 120.0)) - 0.15
            cands.append((a_prio, ax, ay, 0.0, 0.0, tr, tr * hm, ts, te, coef, False, False, 0.0))

        for h in hazards:
            hx, hy = float(h["x"]), float(h["y"])
            hd2 = (hx - p0x) ** 2 + (hy - p0y) ** 2
            if hd2 > cull_a2:
                continue
            hr = float(h.get("r", 42.0))
            hw = float(h.get("weight", 1.0))
            dmg = 8.0 * hw
            coef = dmg * mit * self._lethality(dmg, hp, mit) * w_haz
            tr = hr + body_r
            hd_surf = max(sqrt(hd2) - tr, 0.0)
            h_prio = hd_surf / max(speed, 120.0) - (0.35 if (hw >= 1.5 and hd_surf < 180.0) else 0.0)
            cands.append((h_prio, hx, hy, 0.0, 0.0, tr, tr * 1.35, 0.0, horizon, coef, True, False, 0.0))

        max_th = int(cfg["ARB_MAX_THREATS"])
        if len(cands) > max_th:
            cands.sort(key=lambda c: c[0])
            cands = cands[:max_th]
        th_tuples = [(c[1], c[2], c[3], c[4], c[5], c[6], c[6] * c[6], c[7], c[8], c[9], c[10], c[11], c[12]) for c in cands]

        max_rm = int(cfg["ARB_MAX_ROOM_THREATS"])
        if len(rcands) > max_rm:
            rcands.sort(key=lambda c: c[0])
            rcands = rcands[:max_rm]
        rm_tuples = [(c[1], c[2], c[3]) for c in rcands]

        laser_w = cfg["LASER_DANGER_WIDTH"] * caution
        max_ld = speed * horizon + laser_w + 120.0
        active_lasers = []
        for l in lasers:
            ox, oy = float(l["x"]), float(l["y"])
            dx, dy = float(l["dx"]), float(l["dy"])
            lm2 = dx * dx + dy * dy
            if lm2 < 0.01:
                continue
            inv_l = 1.0 / sqrt(lm2)
            nx, ny = dx * inv_l, dy * inv_l
            if self._ray_dist(p0x, p0y, ox, oy, nx, ny) <= max_ld:
                dmg = max(float(l.get("dmg", 16.0)), 1.0)
                active_lasers.append((ox, oy, nx, ny, dmg * mit * self._lethality(dmg, hp, mit) * cfg["ARB_W_LASER"]))

        hard_pad = cfg["ARB_HARD_PAD"]
        graze_w = cfg["ARB_GRAZE_WEIGHT"]
        time_urg = cfg["ARB_TIME_URGENCY"]
        min_disc = cfg["ARB_MIN_DISCOUNT"]
        homing_bend = cfg["ARB_HOMING_BEND"]

        def eval_seg_risk(sx0, sy0, svx, svy, st0, st1):
            dt = st1 - st0
            if dt <= 1e-4:
                return 0.0
            smx = sx0 + svx * dt * 0.5
            smy = sy0 + svy * dt * 0.5
            tot = 0.0
            for tx, ty, vx, vy, tr, sr, sr2, ts, te, coef, is_mark, is_homing, spd_i in th_tuples:
                ov_s = st0 if st0 > ts else ts
                ov_e = st1 if st1 < te else te
                if ov_e <= ov_s:
                    continue
                span = ov_e - ov_s
                t_rel = ov_s - ts
                txs, tys = tx + vx * t_rel, ty + vy * t_rel
                p_off = ov_s - st0
                wx = txs - (sx0 + svx * p_off)
                wy = tys - (sy0 + svy * p_off)
                reach = sr + (spd_i + 520.0) * span
                if wx > reach or wx < -reach or wy > reach or wy < -reach:
                    continue
                evx, evy = vx, vy
                if is_homing and spd_i > 20.0:
                    tmx, tmy = smx - txs, smy - tys
                    tm2 = tmx * tmx + tmy * tmy
                    if tm2 > 1.0:
                        inv_tm = spd_i / sqrt(tm2)
                        evx = vx + (tmx * inv_tm - vx) * homing_bend
                        evy = vy + (tmy * inv_tm - vy) * homing_bend
                rx, ry = evx - svx, evy - svy
                denom = rx * rx + ry * ry
                t_hit = 0.0
                if denom > 1e-6:
                    t_hit = -(wx * rx + wy * ry) / denom
                    if t_hit < 0.0:
                        t_hit = 0.0
                    elif t_hit > span:
                        t_hit = span
                mx, my = wx + rx * t_hit, wy + ry * t_hit
                d2 = mx * mx + my * my
                if d2 < sr2:
                    dist = sqrt(d2)
                    hard_r = tr if is_mark else (tr + hard_pad)
                    hit = 1.0
                    if dist > hard_r:
                        u = (sr - dist) / max(sr - hard_r, 1.0)
                        hit = graze_w * u * u
                    urg = 1.0 / (1.0 + time_urg * (ov_s + t_hit))
                    if urg < min_disc:
                        urg = min_disc
                    tot += coef * hit * urg
            if active_lasers:
                sx1, sy1 = sx0 + svx * dt, sy0 + svy * dt
                urg_l = 1.0 / (1.0 + time_urg * st0)
                if urg_l < min_disc:
                    urg_l = min_disc
                for ox, oy, nx, ny, lcoef in active_lasers:
                    md = min(
                        self._ray_dist(sx0, sy0, ox, oy, nx, ny),
                        self._ray_dist(smx, smy, ox, oy, nx, ny),
                        self._ray_dist(sx1, sy1, ox, oy, nx, ny),
                    )
                    if md < laser_w:
                        tot += lcoef * (1.0 - md / laser_w) * urg_l
            return tot

        rush_relax = 0.45 if straight_rush else 1.0
        wall_cap = cfg["ARB_WALL_CAP"]
        w_wall = cfg["ARB_W_WALL"] * rush_relax
        w_corner = cfg["ARB_W_CORNER"] * rush_relax
        w_center = cfg["ARB_W_CENTER"] * rush_relax * (0.45 if (close_pickup_lock and near_crowd <= 2) else 1.0)
        wall_room_scale = cfg["ARB_WALL_ROOM_SCALE"]
        aggr_relax = 1.0 - cfg["ARB_AGGR_ROOM_RELAX"] * aggression
        w_room = cfg["ARB_W_ROOM"] * (0.35 if is_bull_rush else (rush_relax * aggr_relax))
        room_cap = cfg["ARB_ROOM_CAP"]
        w_enclose = cfg["ARB_W_ENCLOSE"] * rush_relax * aggr_relax
        enc_r2 = cfg["ARB_ENCLOSE_RADIUS"] ** 2
        scan_r2 = max(enc_r2, room_cap * room_cap)
        goal_mult = 0.25 if escaping else 1.0
        w_crowd_oct = cfg["ARB_W_CROWD_OCT"] * (0.35 if is_bull_rush else rush_relax)
        dps_scale = 1.0 + cfg["ARB_AGGR_DPS_BOOST"] * aggression
        if has_in_range:
            dps_scale /= (1.0 + 0.45 * max(near_crowd - 2, 0))
        if close_pickup_lock and near_crowd <= 3:
            dps_scale *= 0.22
        has_ta = (not escaping and not is_flee and turret_count >= 2 and bool(turret_anchor))
        ta_x = float(turret_anchor.get("x", 0.0)) if has_ta else 0.0
        ta_y = float(turret_anchor.get("y", 0.0)) if has_ta else 0.0

        def terminal_cost(p1x, p1y, ex, ey):
            total = 0.0
            wx = min(ex - min_x, max_x - ex)
            wy = min(ey - min_y, max_y - ey)
            we = wx if wx < wy else wy
            room = room_cap
            if we * wall_room_scale < room:
                room = max(we * wall_room_scale, 0.0)
            enc_x = enc_y = enc_w = 0.0
            for rfx, rfy, rtr in rm_tuples:
                ox, oy = rfx - ex, rfy - ey
                osq = ox * ox + oy * oy
                if osq < scan_r2:
                    dist = sqrt(osq)
                    edge = dist - rtr
                    if edge < room:
                        room = edge
                    if osq < enc_r2 and dist > 1.0:
                        inv_d = 1.0 / dist
                        enc_x += ox * inv_d
                        enc_y += oy * inv_d
                        enc_w += 1.0
            if room < room_cap:
                total += w_room * (1.0 - max(room, 0.0) / room_cap)
            if enc_w >= 3.0:
                total += w_enclose * (1.0 - sqrt(enc_x * enc_x + enc_y * enc_y) / enc_w)
            if wx < wall_cap:
                tx = 1.0 - max(wx, 0.0) / wall_cap
                total += w_wall * 0.5 * tx * tx
            if wy < wall_cap:
                ty = 1.0 - max(wy, 0.0) / wall_cap
                total += w_wall * 0.5 * ty * ty
            if wx < wall_cap and wy < wall_cap:
                cfx = 1.0 - max(wx, 0.0) / wall_cap
                cfy = 1.0 - max(wy, 0.0) / wall_cap
                total += w_corner * cfx * cfy
            nx_c = (ex - cx_arena) / half_w
            ny_c = (ey - cy_arena) / half_h
            total += w_center * (nx_c * nx_c + ny_c * ny_c)
            mdx_o = ex - p0x
            mdy_o = ey - p0y
            if mdx_o * mdx_o + mdy_o * mdy_o > 64.0:
                total += w_crowd_oct * oct_press[_fast_octant(mdx_o, mdy_o)]
            if has_ne and not escaping:
                end_ed = sqrt((ne_x - ex) ** 2 + (ne_y - ey) ** 2)
                if is_bull_rush:
                    total -= cfg["ARB_W_DPS"] * 1.2 / (1.0 + end_ed / 260.0)
                elif not is_flee:
                    if profile.pursue_enemies or end_ed < max_r:
                        total -= cfg["ARB_W_DPS"] * dps_scale / (1.0 + abs(end_ed - engage_d) / 220.0)
            if has_ta:
                td_a = sqrt((ex - ta_x) ** 2 + (ey - ta_y) ** 2)
                if td_a > cfg["ARB_TURRET_LEASH"]:
                    total += cfg["ARB_W_TURRET_ANCHOR"] * min((td_a - cfg["ARB_TURRET_LEASH"]) / 260.0, 2.0)
            for gi in range(gcount):
                gxi, gyi, gvi, gsi, gsci = gx[gi], gy[gi], gv[gi] * goal_mult, gs[gi], gsc[gi]
                gd_end = max(sqrt((gxi - ex) ** 2 + (gyi - ey) ** 2) - gsi, 0.0)
                gd_s1 = max(sqrt((gxi - p1x) ** 2 + (gyi - p1y) ** 2) - gsi, 0.0)
                if gsi <= 35.0:
                    gd_end = min(gd_end, max(self._seg_dist(gxi, gyi, p1x, p1y, ex, ey) - gsi, 0.0))
                    gd_s1 = min(gd_s1, max(self._seg_dist(gxi, gyi, p0x, p0y, p1x, p1y) - gsi, 0.0))
                if gsi <= 5.0 and gv[gi] >= 6.0 and near_crowd <= 3 and gd_s1 < 155.0:
                    total -= gvi * (0.58 / (1.0 + gd_s1 / gsci) + 0.42 / (1.0 + gd_end / gsci) + funnel_w / (1.0 + gd_s1 / funnel_scale))
                else:
                    total -= gvi * (0.65 / (1.0 + gd_end / gsci) + 0.35 / (1.0 + gd_s1 / gsci))
            return total

        pmx, pmy = self.prev_move
        pmag2 = pmx * pmx + pmy * pmy
        pmag = sqrt(pmag2) if pmag2 > 0.02 else 0.0
        prev_risk = 0.0
        if pmag > 0.14:
            ppx = clamp(p0x + pmx * speed * t1, cmin_x, cmax_x)
            ppy = clamp(p0y + pmy * speed * t1, cmin_y, cmax_y)
            prev_risk = eval_seg_risk(p0x, p0y, (ppx - p0x) * inv_t1, (ppy - p0y) * inv_t1, 0.0, t1)

        s1_key, s1_c1, s1_p1x, s1_p1y = [], [], [], []
        min_s1_risk = 1e30
        for ci in range(self._cand_count):
            dx, dy = self._cx[ci], self._cy[ci]
            p1x = clamp(p0x + dx * speed * t1, cmin_x, cmax_x)
            p1y = clamp(p0y + dy * speed * t1, cmin_y, cmax_y)
            c1 = eval_seg_risk(p0x, p0y, (p1x - p0x) * inv_t1, (p1y - p0y) * inv_t1, 0.0, t1)
            if c1 < min_s1_risk:
                min_s1_risk = c1
            h = c1
            wx1 = min(p1x - min_x, max_x - p1x)
            wy1 = min(p1y - min_y, max_y - p1y)
            if wx1 < wall_cap:
                ttx = 1.0 - max(wx1, 0.0) / wall_cap
                h += w_wall * 0.25 * ttx * ttx
            if wy1 < wall_cap:
                tty = 1.0 - max(wy1, 0.0) / wall_cap
                h += w_wall * 0.25 * tty * tty
            if wx1 < wall_cap and wy1 < wall_cap:
                h += w_corner * 0.25 * (1.0 - max(wx1, 0.0) / wall_cap) * (1.0 - max(wy1, 0.0) / wall_cap)
            mdx1 = p1x - p0x
            mdy1 = p1y - p0y
            if mdx1 * mdx1 + mdy1 * mdy1 > 64.0:
                h += w_crowd_oct * 0.65 * oct_press[_fast_octant(mdx1, mdy1)]
            if has_ta:
                td_s1 = sqrt((p1x - ta_x) ** 2 + (p1y - ta_y) ** 2)
                if td_s1 > cfg["ARB_TURRET_LEASH"]:
                    h += cfg["ARB_W_TURRET_ANCHOR"] * 0.65 * min((td_s1 - cfg["ARB_TURRET_LEASH"]) / 260.0, 2.0)
            plx = clamp(p0x + dx * speed * (horizon * 0.72), cmin_x, cmax_x)
            ply = clamp(p0y + dy * speed * (horizon * 0.72), cmin_y, cmax_y)
            s1_we = min(min(plx - min_x, max_x - plx), min(ply - min_y, max_y - ply)) * wall_room_scale
            s1_room = min(room_cap, max(s1_we, 0.0))
            for ri in range(min(6, len(rm_tuples))):
                rfx, rfy, rtr = rm_tuples[ri]
                redge = sqrt((rfx - plx) ** 2 + (rfy - ply) ** 2) - rtr
                if redge < s1_room:
                    s1_room = redge
            if s1_room < room_cap:
                h += w_room * (0.20 if tree_trade_active else 0.50) * (1.0 - max(s1_room, 0.0) / room_cap)
            if has_ne and not escaping and not is_flee and not close_pickup_lock and aggression > 0.01:
                s1_ed = sqrt((ne_x - p1x) ** 2 + (ne_y - p1y) ** 2)
                if profile.pursue_enemies or s1_ed < max_r:
                    h -= cfg["ARB_W_DPS"] * dps_scale * 0.42 * aggression / (1.0 + abs(s1_ed - engage_d) / 220.0)
            for gi in range(gcount):
                gxi_s1, gyi_s1, gsi_s1 = gx[gi], gy[gi], gs[gi]
                gd = max(sqrt((gxi_s1 - p1x) ** 2 + (gyi_s1 - p1y) ** 2) - gsi_s1, 0.0)
                if gsi_s1 <= 35.0:
                    sd_s1 = max(self._seg_dist(gxi_s1, gyi_s1, p0x, p0y, p1x, p1y) - gsi_s1, 0.0)
                    if sd_s1 < gd:
                        gd = sd_s1
                if gsi_s1 <= 5.0 and gv[gi] >= 6.0 and near_crowd <= 3 and gd < 155.0:
                    h -= gv[gi] * goal_mult * (0.35 / (1.0 + gd / gsc[gi]) + 0.45 * funnel_w / (1.0 + gd / funnel_scale))
                else:
                    h -= gv[gi] * goal_mult * (0.35 / (1.0 + gd / gsc[gi]))
            dm2 = dx * dx + dy * dy
            if escaping and dm2 > 0.01:
                dm = sqrt(dm2)
                h -= cfg["ARB_W_PIN_TANGENT"] * 0.5 * abs((dx / dm) * pin_tx + (dy / dm) * pin_ty)
            elif not escaping and dm2 < 0.01:
                if not can_move_atk and has_in_range:
                    h -= cfg["ARB_SOLDIER_STAND_BONUS"] * 0.8
                elif has_stand and not has_moving and (has_in_range or gold_on_stand):
                    h -= eff_stand_bonus * 0.8
            s1_key.append(h)
            s1_c1.append(c1)
            s1_p1x.append(p1x)
            s1_p1y.append(p1y)

        hyst_mult = 1.0 / (1.0 + 3.0 * max(prev_risk, min_s1_risk))
        top_k = min(int(cfg["ARB_STAGE2_TOP"]), self._cand_count)
        chosen = []
        used = [False] * self._cand_count
        for _ in range(top_k):
            best_ci = -1
            best_k = 1e30
            for ci in range(self._cand_count):
                if used[ci] or self._cm[ci] or s1_key[ci] >= best_k:
                    continue
                if chosen:
                    cdx, cdy = self._cx[ci], self._cy[ci]
                    cm2 = cdx * cdx + cdy * cdy
                    if cm2 > 0.01:
                        too_close = False
                        for pci in chosen:
                            pdx, pdy = self._cx[pci], self._cy[pci]
                            pm2 = pdx * pdx + pdy * pdy
                            if pm2 > 0.01 and (cdx * pdx + cdy * pdy) > 0.91 * sqrt(cm2 * pm2):
                                too_close = True
                                break
                        if too_close:
                            continue
                best_k = s1_key[ci]
                best_ci = ci
            if best_ci < 0:
                break
            used[best_ci] = True
            chosen.append(best_ci)
        best_mic_ci = -1
        best_mic_k = 1e30
        zci = self._cand_count - 1
        for ci in range(zci):
            if self._cm[ci] and s1_key[ci] < best_mic_k:
                best_mic_k = s1_key[ci]
                best_mic_ci = ci
        if best_mic_ci >= 0 and not used[best_mic_ci] and s1_c1[best_mic_ci] <= min_s1_risk + 0.5:
            chosen.append(best_mic_ci)
            used[best_mic_ci] = True
        want_zero = (not can_move_atk and has_in_range) or (has_stand and not has_moving and (has_in_range or gold_on_stand)) or (min_s1_risk > 0.0)
        if want_zero and not used[zci] and s1_c1[zci] <= min_s1_risk + 0.5:
            chosen.append(zci)

        best_dir = (0.0, 0.0)
        best_d2 = (0.0, 0.0)
        best_cost = 1e30
        for ci in chosen:
            d1x, d1y = self._cx[ci], self._cy[ci]
            p1x, p1y = s1_p1x[ci], s1_p1y[ci]
            c1 = s1_c1[ci]
            d1m2 = d1x * d1x + d1y * d1y
            is_z = d1m2 < 0.01
            if not is_z:
                inv_d1 = 1.0 / sqrt(d1m2)
                u1x, u1y = d1x * inv_d1, d1y * inv_d1
            else:
                u1x, u1y = 1.0, 0.0
            d1_bonus = 0.0
            if escaping and not is_z:
                d1_bonus -= cfg["ARB_W_PIN_TANGENT"] * abs(u1x * pin_tx + u1y * pin_ty)
            if is_z:
                if escaping:
                    d1_bonus += cfg["ARB_W_PIN_TANGENT"]
                elif not can_move_atk and has_in_range:
                    d1_bonus -= cfg["ARB_SOLDIER_STAND_BONUS"]
                elif has_stand and not has_moving and (has_in_range or gold_on_stand):
                    d1_bonus -= eff_stand_bonus
                elif has_moving:
                    d1_bonus += cfg["ARB_NEVER_STILL_COST"]
            elif pmag > 0.14:
                al = u1x * (pmx / pmag) + u1y * (pmy / pmag)
                d1_bonus -= cfg["ARB_W_HYST"] * hyst_mult * al
                if al < -0.5:
                    d1_bonus += cfg["ARB_W_REVERSE"] * hyst_mult * (-al - 0.5)

            if is_z:
                for zi in range(len(self._fb_x) + 1):
                    d2x = 0.0 if zi == 0 else self._fb_x[zi - 1]
                    d2y = 0.0 if zi == 0 else self._fb_y[zi - 1]
                    zb = 0.0
                    if escaping:
                        zb += cfg["ARB_W_PIN_TANGENT"]
                    elif zi == 0:
                        if not can_move_atk and has_in_range:
                            zb -= cfg["ARB_SOLDIER_STAND_BONUS"]
                        elif has_stand and not has_moving and (has_in_range or gold_on_stand):
                            zb -= eff_stand_bonus
                        elif has_moving:
                            zb += cfg["ARB_NEVER_STILL_COST"]
                    else:
                        zb += 1.25
                        if has_moving:
                            zb += cfg["ARB_NEVER_STILL_COST"] * 0.5
                    p2x = clamp(p1x + d2x * speed * t2_dt, cmin_x, cmax_x)
                    p2y = clamp(p1y + d2y * speed * t2_dt, cmin_y, cmax_y)
                    c2 = eval_seg_risk(p1x, p1y, (p2x - p1x) * inv_t2, (p2y - p1y) * inv_t2, t1, horizon)
                    if c1 + c2 + zb - max_goal_bonus > best_cost:
                        continue
                    tot = c1 + c2 + zb + terminal_cost(p1x, p1y, p2x, p2y)
                    if tot < best_cost:
                        best_cost, best_dir, best_d2 = tot, (d1x, d1y), (d2x, d2y)
            else:
                for pi in range(self._pcount):
                    if self._pzero[pi]:
                        d2x = d2y = 0.0
                    else:
                        pcs, psn = self._pcos[pi], self._psin[pi]
                        d2x = u1x * pcs - u1y * psn
                        d2y = u1x * psn + u1y * pcs
                    p2x = clamp(p1x + d2x * speed * t2_dt, cmin_x, cmax_x)
                    p2y = clamp(p1y + d2y * speed * t2_dt, cmin_y, cmax_y)
                    c2 = eval_seg_risk(p1x, p1y, (p2x - p1x) * inv_t2, (p2y - p1y) * inv_t2, t1, horizon)
                    if c1 + c2 + d1_bonus - max_goal_bonus > best_cost:
                        continue
                    tot = c1 + c2 + d1_bonus + terminal_cost(p1x, p1y, p2x, p2y)
                    if tot < best_cost:
                        best_cost, best_dir, best_d2 = tot, (d1x, d1y), (d2x, d2y)

        bm2 = best_dir[0] ** 2 + best_dir[1] ** 2
        if bm2 > 0.01:
            mag = sqrt(bm2)
            base_n = self._init_n_dirs if mag >= 0.8 else self._init_n_micro
            step = (TAU / max(base_n, 4)) * 0.5
            for _ in range(int(cfg["ARB_REFINE_ROUNDS"])):
                imp, imp_d2 = best_dir, best_d2
                cs_s, sn_s = math.cos(step), math.sin(step)
                for side in (1.0, -1.0):
                    ssn = sn_s * side
                    rdx = best_dir[0] * cs_s - best_dir[1] * ssn
                    rdy = best_dir[0] * ssn + best_dir[1] * cs_s
                    p1x = clamp(p0x + rdx * speed * t1, cmin_x, cmax_x)
                    p1y = clamp(p0y + rdy * speed * t1, cmin_y, cmax_y)
                    c1r = eval_seg_risk(p0x, p0y, (p1x - p0x) * inv_t1, (p1y - p0y) * inv_t1, 0.0, t1)
                    inv_rm = 1.0 / max(sqrt(rdx * rdx + rdy * rdy), 1e-3)
                    urx, ury = rdx * inv_rm, rdy * inv_rm
                    rb = 0.0
                    if escaping:
                        rb -= cfg["ARB_W_PIN_TANGENT"] * abs(urx * pin_tx + ury * pin_ty)
                    elif pmag > 0.14:
                        alr = urx * (pmx / pmag) + ury * (pmy / pmag)
                        rb -= cfg["ARB_W_HYST"] * hyst_mult * alr
                        if alr < -0.5:
                            rb += cfg["ARB_W_REVERSE"] * hyst_mult * (-alr - 0.5)
                    for od2x, od2y in ((urx, ury), best_d2):
                        p2x = clamp(p1x + od2x * speed * t2_dt, cmin_x, cmax_x)
                        p2y = clamp(p1y + od2y * speed * t2_dt, cmin_y, cmax_y)
                        c2r = eval_seg_risk(p1x, p1y, (p2x - p1x) * inv_t2, (p2y - p1y) * inv_t2, t1, horizon)
                        if c1r + c2r + rb - max_goal_bonus > best_cost:
                            continue
                        tot = c1r + c2r + rb + terminal_cost(p1x, p1y, p2x, p2y)
                        if tot < best_cost:
                            best_cost, imp, imp_d2 = tot, (rdx, rdy), (od2x, od2y)
                best_dir, best_d2 = imp, imp_d2
                step *= 0.5

        self.prev_move = best_dir
        return best_dir


def _dist_seg(px, py, ax, ay, bx, by):
    abx, aby = bx - ax, by - ay
    ab_sq = abx * abx + aby * aby
    if ab_sq < 1e-6:
        return math.hypot(px - ax, py - ay)
    t = clamp(((px - ax) * abx + (py - ay) * aby) / ab_sq, 0.0, 1.0)
    return math.hypot(px - (ax + abx * t), py - (ay + aby * t))


def _dist_ray(px, py, ox, oy, dx, dy):
    rx, ry = px - ox, py - oy
    proj = max(0.0, rx * dx + ry * dy)
    return math.hypot(rx - dx * proj, ry - dy * proj)


def _rand_edge_spawn(rng, margin=80.0):
    side = rng.randint(0, 3)
    if side == 0:
        return rng.uniform(margin, ARENA_W - margin), margin
    if side == 1:
        return rng.uniform(margin, ARENA_W - margin), ARENA_H - margin
    if side == 2:
        return margin, rng.uniform(margin, ARENA_H - margin)
    return ARENA_W - margin, rng.uniform(margin, ARENA_H - margin)


def _rand_away_pos(rng, px, py, min_d, max_d, margin=120.0):
    for _ in range(30):
        ang = rng.uniform(0.0, TAU)
        dist = rng.uniform(min_d, max_d)
        x = clamp(px + math.cos(ang) * dist, margin, ARENA_W - margin)
        y = clamp(py + math.sin(ang) * dist, margin, ARENA_H - margin)
        if math.hypot(x - px, y - py) >= min_d * 0.75:
            return x, y
    return clamp(px + min_d, margin, ARENA_W - margin), clamp(py, margin, ARENA_H - margin)


def run_wave(archetype, seed, arbiter_cls=SimArbiterV03, cfg=None, duration=25.0, dump_failures=False):
    rng = random.Random(seed * 31 + ARCHETYPES.index(archetype) * 997)
    arb = arbiter_cls(cfg)
    profile = Profile()

    px, py = ARENA_W * 0.5, ARENA_H * 0.5
    max_hp = 80.0
    hp = 80.0
    player_speed = 385.0
    mitigation = 0.85
    invuln = 0.0

    # Weapons setup per archetype
    if archetype == "tree_evo_rush":
        weapons = [
            {"max_range": 290.0, "dps_dmg": 18.0, "cd": 0.42, "timer": 0.0},
            {"max_range": 240.0, "dps_dmg": 14.0, "cd": 0.48, "timer": 0.15},
        ]
        hp = 44.0
    elif archetype == "swarm_chase":
        weapons = [
            {"max_range": 340.0, "dps_dmg": 20.0, "cd": 0.36, "timer": 0.0},
            {"max_range": 200.0, "dps_dmg": 18.0, "cd": 0.45, "timer": 0.2},
        ]
    elif archetype == "crowd_stress":
        weapons = [
            {"max_range": 360.0, "dps_dmg": 26.0, "cd": 0.28, "timer": 0.0},
            {"max_range": 260.0, "dps_dmg": 22.0, "cd": 0.35, "timer": 0.1},
        ]
        max_hp = 100.0
        hp = 100.0
        player_speed = 400.0
    else:
        weapons = [
            {"max_range": 380.0, "dps_dmg": 19.0, "cd": 0.38, "timer": 0.0},
            {"max_range": 320.0, "dps_dmg": 15.0, "cd": 0.45, "timer": 0.12},
        ]

    enemies = []
    bosses = []
    births = []
    dashes = []
    projs = []
    aoes = []
    lasers = []
    hazards = []
    trees = []
    pending_tree_drops = []
    recent_tree_drops = []
    cons = []
    evos = []
    wrong_evos = []
    loot = []

    # Counters
    hits_by = defaultdict(int)
    trees_spawned = 0
    trees_felled = 0
    low_hp_fruits_spawned = 0
    low_hp_fruits_eaten = 0
    evo_target_spawned = 0
    evo_target_eaten = 0
    wrong_evo_count = 0
    frame_times_ms = []
    failures = []

    # Initial population
    def spawn_enemy(kind="normal", ex=None, ey=None):
        if ex is None or ey is None:
            ex, ey = _rand_away_pos(rng, px, py, 320.0, 760.0, 90.0)
        if kind == "fast":
            enemies.append({"x": ex, "y": ey, "vx": 0.0, "vy": 0.0, "r": 18.0, "speed": rng.uniform(250.0, 315.0), "dmg": 12.0, "hp": 26.0, "kind": "fast"})
        elif kind == "tank":
            enemies.append({"x": ex, "y": ey, "vx": 0.0, "vy": 0.0, "r": 30.0, "speed": rng.uniform(115.0, 155.0), "dmg": 16.0, "hp": 90.0, "kind": "tank"})
        else:
            enemies.append({"x": ex, "y": ey, "vx": 0.0, "vy": 0.0, "r": 22.0, "speed": rng.uniform(170.0, 225.0), "dmg": 11.0, "hp": 40.0, "kind": "normal"})

    def spawn_charger():
        ex, ey = _rand_away_pos(rng, px, py, 380.0, 620.0, 110.0)
        ang = math.atan2(py - ey, px - ex)
        spd = rng.uniform(760.0, 920.0)
        dashes.append({
            "x": ex, "y": ey,
            "vx": math.cos(ang) * spd, "vy": math.sin(ang) * spd,
            "r": 28.0, "dmg": 20.0,
            "t_start": rng.uniform(0.38, 0.55),
            "t_end": rng.uniform(0.95, 1.25),
        })

    def spawn_tree(tx=None, ty=None):
        nonlocal trees_spawned
        if tx is None or ty is None:
            tx, ty = _rand_away_pos(rng, px, py, 210.0, 440.0, 160.0)
        trees.append({"x": tx, "y": ty, "r": 26.0, "hp": 42.0, "max_hp": 42.0})
        trees_spawned += 1

    def spawn_evo_target(ex=None, ey=None):
        nonlocal evo_target_spawned
        if ex is None or ey is None:
            ex, ey = _rand_away_pos(rng, px, py, 260.0, 520.0, 140.0)
        evos.append({"x": ex, "y": ey, "attracted_at_end": False, "attract": False, "ttl": 99.0})
        evo_target_spawned += 1

    def spawn_wrong_evo():
        wx, wy = _rand_away_pos(rng, px, py, 260.0, 540.0, 150.0)
        wrong_evos.append({"x": wx, "y": wy, "r": 48.0, "weight": 1.25})

    if archetype == "swarm_chase":
        for i in range(18):
            spawn_enemy("fast" if i % 3 == 0 else ("tank" if i % 5 == 0 else "normal"))
    elif archetype == "bullet_rain":
        for _ in range(7):
            spawn_enemy("normal")
    elif archetype == "elite_mixed":
        bosses.append({"x": px + 460.0, "y": py - 240.0, "vx": 0.0, "vy": 0.0, "r": 46.0, "speed": 150.0, "dmg": 22.0, "hp": 1200.0, "orb_ang": 0.0})
        for _ in range(6):
            spawn_enemy("normal")
        for _ in range(3):
            hx, hy = _rand_away_pos(rng, px, py, 220.0, 580.0, 160.0)
            hazards.append({"x": hx, "y": hy, "r": 62.0, "weight": 1.3, "ttl": 99.0, "kind": "acid"})
    elif archetype == "tree_evo_rush":
        for _ in range(8):
            spawn_enemy("normal")
        for _ in range(3):
            spawn_tree()
        spawn_evo_target()
        spawn_wrong_evo()
        cx, cy = _rand_away_pos(rng, px, py, 240.0, 480.0, 160.0)
        cons.append({"x": cx, "y": cy, "is_crate": True, "low_hp_tracked": False, "attract": False})
    elif archetype == "crowd_stress":
        for i in range(88):
            spawn_enemy("fast" if i % 5 == 0 else ("tank" if i % 7 == 0 else "normal"))
        for _ in range(250):
            loot.append({"x": rng.uniform(100.0, ARENA_W - 100.0), "y": rng.uniform(100.0, ARENA_H - 100.0)})
        for _ in range(2):
            spawn_tree()
        spawn_evo_target()
        spawn_wrong_evo()
        for k in range(38):
            ang = TAU * k / 38.0
            r0 = rng.uniform(320.0, 740.0)
            px0, py0 = clamp(px + math.cos(ang) * r0, 90.0, ARENA_W - 90.0), clamp(py + math.sin(ang) * r0, 90.0, ARENA_H - 90.0)
            b_ang = math.atan2(py - py0, px - px0) + rng.uniform(-0.35, 0.35)
            bspd = rng.uniform(220.0, 460.0)
            projs.append({"x": px0, "y": py0, "vx": math.cos(b_ang) * bspd, "vy": math.sin(b_ang) * bspd, "r": 10.0, "dmg": 11.0, "t_start": 0.0, "t_end": -1.0, "ttl": 4.0})

    total_ticks = int(round(duration / DT))
    next_birth_t = 0.8
    next_volley_t = 0.6
    next_dash_t = 1.6
    next_aoe_t = 2.0
    next_laser_t = 3.2
    next_tree_t = 6.5
    next_evo_t = 8.5
    next_wrong_t = 10.0
    survived = True
    ticks_run = 0
    # Track periodic damage from acid/laser so one puddle doesn't log 60 hits/sec
    dot_cd = 0.0

    for tick in range(total_ticks):
        t = tick * DT
        time_left = max(0.0, duration - t)
        ticks_run = tick + 1

        if invuln > 0.0:
            invuln = max(0.0, invuln - DT)
        if dot_cd > 0.0:
            dot_cd = max(0.0, dot_cd - DT)

        # Scheduled spawns per archetype
        if archetype == "swarm_chase" and t >= next_birth_t:
            next_birth_t = t + rng.uniform(0.95, 1.45)
            for _ in range(rng.randint(2, 4)):
                bx, by = _rand_away_pos(rng, px, py, 210.0, 560.0, 90.0)
                births.append({"x": bx, "y": by, "r": 48.0, "timer": 0.9, "kind": "fast" if rng.random() < 0.35 else "normal"})

        if archetype == "bullet_rain":
            if t >= next_volley_t:
                next_volley_t = t + rng.uniform(0.85, 1.25)
                ox, oy = _rand_away_pos(rng, px, py, 360.0, 620.0, 90.0)
                base_a = math.atan2(py - oy, px - ox)
                n_fan = rng.randint(5, 8)
                slow = rng.random() < 0.40
                bspd = rng.uniform(180.0, 240.0) if slow else rng.uniform(420.0, 560.0)
                dmg = 16.0 if slow else 11.0
                for j in range(n_fan):
                    a = base_a + (j - (n_fan - 1) * 0.5) * rng.uniform(0.16, 0.24)
                    projs.append({"x": ox, "y": oy, "vx": math.cos(a) * bspd, "vy": math.sin(a) * bspd, "r": 12.0 if slow else 10.0, "dmg": dmg, "t_start": 0.0, "t_end": -1.0, "ttl": 5.5})
                # Occasional aimed fast snipe
                if rng.random() < 0.6:
                    sx, sy = _rand_away_pos(rng, px, py, 420.0, 650.0, 90.0)
                    sa = math.atan2(py - sy, px - sx)
                    projs.append({"x": sx, "y": sy, "vx": math.cos(sa) * 520.0, "vy": math.sin(sa) * 520.0, "r": 11.0, "dmg": 14.0, "t_start": 0.0, "t_end": -1.0, "ttl": 3.5})
            if t >= next_birth_t and len(enemies) < 12:
                next_birth_t = t + 2.6
                spawn_enemy("fast" if rng.random() < 0.4 else "normal")

        if archetype == "elite_mixed":
            if t >= next_dash_t:
                next_dash_t = t + rng.uniform(2.6, 3.6)
                spawn_charger()
            if t >= next_aoe_t:
                next_aoe_t = t + rng.uniform(2.8, 3.8)
                if rng.random() < 0.55:
                    # Pillar cluster near player
                    for k in range(rng.randint(2, 3)):
                        ax = clamp(px + rng.uniform(-160.0, 160.0), 140.0, ARENA_W - 140.0)
                        ay = clamp(py + rng.uniform(-160.0, 160.0), 140.0, ARENA_H - 140.0)
                        aoes.append({"x": ax, "y": ay, "r": rng.uniform(42.0, 56.0), "t_start": 0.55, "t_end": 0.78, "dmg": 22.0})
                else:
                    # Segmented blade slash across player
                    ang = rng.uniform(0.0, math.pi)
                    ca, sa = math.cos(ang), math.sin(ang)
                    for i in range(6):
                        off = (i - 2.5) * 62.0
                        aoes.append({"x": px + ca * off, "y": py + sa * off, "r": 28.0, "t_start": 0.48, "t_end": 0.72, "dmg": 20.0})
            if t >= next_laser_t:
                next_laser_t = t + rng.uniform(5.2, 6.8)
                lox, loy = _rand_away_pos(rng, px, py, 360.0, 620.0, 120.0)
                la = math.atan2(py - loy, px - lox) + rng.uniform(-0.18, 0.18)
                lasers.append({"x": lox, "y": loy, "dx": math.cos(la), "dy": math.sin(la), "dmg": 18.0, "t_start": 0.55, "t_end": 1.15})
            if t >= next_volley_t:
                next_volley_t = t + 2.4
                if bosses:
                    b = bosses[0]
                    ba = math.atan2(py - b["y"], px - b["x"])
                    for j in range(5):
                        a = ba + (j - 2) * 0.25
                        projs.append({"x": b["x"], "y": b["y"], "vx": math.cos(a) * 340.0, "vy": math.sin(a) * 340.0, "r": 12.0, "dmg": 15.0, "t_start": 0.0, "t_end": -1.0, "ttl": 4.2})
            if t >= next_birth_t and len(enemies) < 10:
                next_birth_t = t + 3.0
                spawn_enemy("normal")

        if archetype == "tree_evo_rush":
            if t >= next_tree_t and t < duration - 5.5 and len(trees) < 4:
                next_tree_t = t + rng.uniform(5.8, 7.6)
                spawn_tree()
            if t >= next_evo_t and t < duration - 4.5:
                next_evo_t = t + rng.uniform(7.5, 9.5)
                spawn_evo_target()
            if t >= next_wrong_t and len(wrong_evos) < 2:
                next_wrong_t = t + 11.0
                spawn_wrong_evo()
            if t >= next_birth_t and len(enemies) < 16:
                next_birth_t = t + rng.uniform(1.6, 2.3)
                spawn_enemy("fast" if rng.random() < 0.25 else "normal")
            if t >= next_volley_t:
                next_volley_t = t + rng.uniform(2.2, 3.0)
                ox, oy = _rand_away_pos(rng, px, py, 360.0, 560.0, 100.0)
                ba = math.atan2(py - oy, px - ox)
                for j in range(3):
                    a = ba + (j - 1) * 0.22
                    projs.append({"x": ox, "y": oy, "vx": math.cos(a) * 310.0, "vy": math.sin(a) * 310.0, "r": 10.0, "dmg": 11.0, "t_start": 0.0, "t_end": -1.0, "ttl": 3.5})

        if archetype == "crowd_stress":
            if t >= next_birth_t and len(enemies) < 115:
                next_birth_t = t + 0.35
                for _ in range(3):
                    spawn_enemy("fast" if rng.random() < 0.2 else ("tank" if rng.random() < 0.15 else "normal"))
            if t >= next_volley_t and len(projs) < 55:
                next_volley_t = t + 0.55
                ox, oy = _rand_away_pos(rng, px, py, 360.0, 680.0, 90.0)
                ba = math.atan2(py - oy, px - ox)
                for j in range(4):
                    a = ba + (j - 1.5) * 0.22
                    bspd = rng.uniform(230.0, 440.0)
                    projs.append({"x": ox, "y": oy, "vx": math.cos(a) * bspd, "vy": math.sin(a) * bspd, "r": 10.0, "dmg": 11.0, "t_start": 0.0, "t_end": -1.0, "ttl": 4.0})

        # Update pending tree drops (0.30s delay simulating fruit pop animation)
        alive_pending = []
        for pd in pending_tree_drops:
            pd["timer"] -= DT
            if pd["timer"] <= 0.0:
                is_low = (hp / max_hp) < 0.78
                if is_low:
                    low_hp_fruits_spawned += 1
                cons.append({"x": pd["x"], "y": pd["y"], "is_crate": False, "low_hp_tracked": is_low, "attract": False})
            else:
                alive_pending.append(pd)
        pending_tree_drops = alive_pending

        # Build arbiter state
        state_hazards = [{"x": b["x"], "y": b["y"], "r": b["r"], "weight": 1.0} for b in births]
        for h in hazards:
            state_hazards.append({"x": h["x"], "y": h["y"], "r": h["r"], "weight": h["weight"]})
        for we in wrong_evos:
            # Matches bot_runner.gd: dynamic opposite-route evo fruit hazard radius/weight
            state_hazards.append({"x": we["x"], "y": we["y"], "r": max(58.0, ATTRACT_R * 0.42), "weight": 2.4})

        # Orbiting projectiles on boss
        active_projs = list(projs)
        for b in bosses:
            b["orb_ang"] += 1.9 * DT
            for k in range(3):
                oa = b["orb_ang"] + TAU * k / 3.0
                ox = b["x"] + math.cos(oa) * 115.0
                oy = b["y"] + math.sin(oa) * 115.0
                active_projs.append({
                    "x": ox, "y": oy,
                    "vx": -math.sin(oa) * 115.0 * 1.9,
                    "vy": math.cos(oa) * 115.0 * 1.9,
                    "r": 12.0, "dmg": 15.0, "t_start": 0.0, "t_end": 0.35,
                })

        active_lasers = [{"x": l["x"], "y": l["y"], "dx": l["dx"], "dy": l["dy"], "dmg": l["dmg"]} for l in lasers]
        state_trees = [{"x": tr["x"], "y": tr["y"], "hp_ratio": clamp(tr["hp"] / tr["max_hp"], 0.0, 1.0)} for tr in trees]
        state = {
            "player": {"x": px, "y": py, "hp": hp, "max_hp": max_hp, "speed": player_speed, "r": PLAYER_R, "mitigation": mitigation},
            "arena": {"min_x": 0.0, "min_y": 0.0, "max_x": ARENA_W, "max_y": ARENA_H, "width": ARENA_W, "height": ARENA_H},
            "enemies": enemies,
            "bosses": bosses,
            "dashes": dashes,
            "projectiles": active_projs,
            "aoes": aoes,
            "lasers": active_lasers,
            "hazards": state_hazards,
            "weapons": [{"max_range": w["max_range"]} for w in weapons],
            "loot": loot,
            "loot_aliens": [],
            "consumables": cons,
            "trees": state_trees,
            "recent_tree_drops": recent_tree_drops,
            "evo_targets": evos,
            "wave_time_left": time_left,
        }

        t0 = time.perf_counter()
        mv = arb.choose(state, profile)
        frame_times_ms.append((time.perf_counter() - t0) * 1000.0)

        # Move player (soft clamp magnitude to 1.0 like game input)
        mm = math.hypot(mv[0], mv[1])
        if mm > 1.0:
            mv = (mv[0] / mm, mv[1] / mm)
        px = clamp(px + mv[0] * player_speed * DT, PLAYER_R, ARENA_W - PLAYER_R)
        py = clamp(py + mv[1] * player_speed * DT, PLAYER_R, ARENA_H - PLAYER_R)

        # Auto-fire weapons (target nearest enemy or tree in max_range)
        for w in weapons:
            w["timer"] -= DT
            if w["timer"] <= 0.0:
                best_kind = None
                best_idx = -1
                best_d = w["max_range"]
                for i, tr in enumerate(trees):
                    d = math.hypot(tr["x"] - px, tr["y"] - py)
                    if d <= best_d:
                        best_d = d
                        best_kind = "tree"
                        best_idx = i
                for i, e in enumerate(enemies):
                    d = math.hypot(e["x"] - px, e["y"] - py)
                    if d < best_d:
                        best_d = d
                        best_kind = "enemy"
                        best_idx = i
                for i, b in enumerate(bosses):
                    d = math.hypot(b["x"] - px, b["y"] - py)
                    if d < best_d:
                        best_d = d
                        best_kind = "boss"
                        best_idx = i
                if best_kind == "enemy":
                    enemies[best_idx]["hp"] -= w["dps_dmg"]
                    if enemies[best_idx]["hp"] <= 0.0:
                        dead_e = enemies.pop(best_idx)
                        if len(loot) < 300:
                            loot.append({"x": dead_e["x"], "y": dead_e["y"]})
                    w["timer"] = w["cd"]
                elif best_kind == "boss":
                    bosses[best_idx]["hp"] -= w["dps_dmg"]
                    w["timer"] = w["cd"]
                elif best_kind == "tree":
                    trees[best_idx]["hp"] -= w["dps_dmg"]
                    if trees[best_idx]["hp"] <= 0.0:
                        dead_t = trees.pop(best_idx)
                        trees_felled += 1
                        pending_tree_drops.append({"x": dead_t["x"], "y": dead_t["y"], "timer": 0.30})
                        recent_tree_drops.append({"x": dead_t["x"], "y": dead_t["y"], "ttl": 2.2})
                    w["timer"] = w["cd"]

        # Update recent tree drop markers
        alive_rtd = []
        for rtd in recent_tree_drops:
            rtd["ttl"] -= DT
            if rtd["ttl"] <= 0.0:
                continue
            superseded = any(math.hypot(c["x"] - rtd["x"], c["y"] - rtd["y"]) < 85.0 for c in cons)
            if not superseded:
                alive_rtd.append(rtd)
        recent_tree_drops = alive_rtd

        # Update births
        alive_births = []
        for b in births:
            b["timer"] -= DT
            if b["timer"] <= 0.0:
                spawn_enemy(b["kind"], b["x"], b["y"])
            else:
                alive_births.append(b)
        births = alive_births

        # Update enemies (homing chase) & soft separation
        for e in enemies:
            dx, dy = px - e["x"], py - e["y"]
            d = math.hypot(dx, dy)
            if d > 1.0:
                e["vx"] = dx / d * e["speed"]
                e["vy"] = dy / d * e["speed"]
            else:
                e["vx"], e["vy"] = 0.0, 0.0
            e["x"] = clamp(e["x"] + e["vx"] * DT, e["r"], ARENA_W - e["r"])
            e["y"] = clamp(e["y"] + e["vy"] * DT, e["r"], ARENA_H - e["r"])

        for b in bosses:
            dx, dy = px - b["x"], py - b["y"]
            d = math.hypot(dx, dy)
            if d > 1.0:
                b["vx"] = dx / d * b["speed"]
                b["vy"] = dy / d * b["speed"]
            b["x"] = clamp(b["x"] + b["vx"] * DT, b["r"], ARENA_W - b["r"])
            b["y"] = clamp(b["y"] + b["vy"] * DT, b["r"], ARENA_H - b["r"])

        # Update dashes
        alive_dashes = []
        for dc in dashes:
            dc["t_start"] -= DT
            dc["t_end"] -= DT
            if dc["t_start"] <= 0.0:
                dc["x"] += dc["vx"] * DT
                dc["y"] += dc["vy"] * DT
            if dc["t_end"] > 0.0 and -200.0 <= dc["x"] <= ARENA_W + 200.0 and -200.0 <= dc["y"] <= ARENA_H + 200.0:
                alive_dashes.append(dc)
        dashes = alive_dashes

        # Update projectiles
        alive_projs = []
        for p in projs:
            p["x"] += p["vx"] * DT
            p["y"] += p["vy"] * DT
            p["ttl"] -= DT
            if p["ttl"] > 0.0 and -100.0 <= p["x"] <= ARENA_W + 100.0 and -100.0 <= p["y"] <= ARENA_H + 100.0:
                alive_projs.append(p)
        projs = alive_projs

        # Update AOEs
        alive_aoes = []
        for a in aoes:
            a["t_start"] -= DT
            a["t_end"] -= DT
            if a["t_end"] > 0.0:
                alive_aoes.append(a)
        aoes = alive_aoes

        # Update lasers
        alive_lasers = []
        for l in lasers:
            l["t_start"] -= DT
            l["t_end"] -= DT
            if l["t_end"] > 0.0:
                alive_lasers.append(l)
        lasers = alive_lasers

        # Hit detection (log real hits & apply invuln window for HP)
        def record_hit(kind, dmg, tx, ty, tr_rad):
            nonlocal hp, invuln
            if invuln > 0.0:
                return
            hits_by[kind] += 1
            eff = dmg * mitigation
            hp -= eff
            invuln = HIT_INVULN
            if dump_failures and len(failures) < 6:
                failures.append({
                    "kind": f"hit_{kind}", "t": round(t, 2), "hp": round(hp, 1),
                    "p": (round(px, 1), round(py, 1)), "mv": (round(mv[0], 2), round(mv[1], 2)),
                    "th": (round(tx, 1), round(ty, 1), round(tr_rad, 1)),
                    "dist": round(math.hypot(tx - px, ty - py), 1),
                })

        for e in enemies:
            if math.hypot(e["x"] - px, e["y"] - py) <= (e["r"] + PLAYER_R):
                record_hit("mob", e["dmg"], e["x"], e["y"], e["r"])
                break
        for b in bosses:
            if math.hypot(b["x"] - px, b["y"] - py) <= (b["r"] + PLAYER_R):
                record_hit("mob", b["dmg"], b["x"], b["y"], b["r"])
        for dc in dashes:
            if dc["t_start"] <= 0.0 and math.hypot(dc["x"] - px, dc["y"] - py) <= (dc["r"] + PLAYER_R):
                record_hit("dash", dc["dmg"], dc["x"], dc["y"], dc["r"])
        for p in active_projs:
            if math.hypot(p["x"] - px, p["y"] - py) <= (p["r"] + PLAYER_R):
                record_hit("proj", p["dmg"], p["x"], p["y"], p["r"])
                p["ttl"] = -1.0
        for a in aoes:
            if a["t_start"] <= 0.0 and math.hypot(a["x"] - px, a["y"] - py) <= (a["r"] + PLAYER_R):
                record_hit("aoe", a["dmg"], a["x"], a["y"], a["r"])
        if dot_cd <= 0.0:
            for h in hazards:
                if math.hypot(h["x"] - px, h["y"] - py) <= (h["r"] + PLAYER_R * 0.6):
                    record_hit("acid_laser", 8.0 * h["weight"], h["x"], h["y"], h["r"])
                    dot_cd = 0.5
                    break
            for l in lasers:
                if l["t_start"] <= 0.0 and _dist_ray(px, py, l["x"], l["y"], l["dx"], l["dy"]) <= (PLAYER_R + 14.0):
                    record_hit("acid_laser", l["dmg"], l["x"], l["y"], 14.0)
                    dot_cd = 0.5
                    break

        # Pickup & attraction logic (matching Brotato player.tscn: attract=150, pickup=32)
        alive_cons = []
        for c in cons:
            d = math.hypot(c["x"] - px, c["y"] - py)
            if d <= ATTRACT_R:
                c["attract"] = True
            if c["attract"] and d > 1.0:
                c["x"] += (px - c["x"]) / d * 680.0 * DT
                c["y"] += (py - c["y"]) / d * 680.0 * DT
                d = math.hypot(c["x"] - px, c["y"] - py)
            if d <= PICKUP_R:
                if not c["is_crate"]:
                    hp = min(max_hp, hp + 10.0)
                    if c.get("low_hp_tracked", False):
                        low_hp_fruits_eaten += 1
            else:
                alive_cons.append(c)
        cons = alive_cons

        alive_evos = []
        for ev in evos:
            d = math.hypot(ev["x"] - px, ev["y"] - py)
            if d <= ATTRACT_R:
                ev["attract"] = True
            if ev["attract"] and d > 1.0:
                ev["x"] += (px - ev["x"]) / d * 680.0 * DT
                ev["y"] += (py - ev["y"]) / d * 680.0 * DT
                d = math.hypot(ev["x"] - px, ev["y"] - py)
            if d <= PICKUP_R:
                evo_target_eaten += 1
            else:
                alive_evos.append(ev)
        evos = alive_evos

        # Wrong-route evo fruits: entering pickup/attract zone pulls & counts as wrong pickup!
        alive_wrong = []
        for we in wrong_evos:
            d = math.hypot(we["x"] - px, we["y"] - py)
            if d <= PICKUP_R + 12.0:
                wrong_evo_count += 1
                if dump_failures:
                    failures.append({"kind": "wrong_evo", "t": round(t, 2), "p": (round(px, 1), round(py, 1)), "we": (round(we["x"], 1), round(we["y"], 1))})
            else:
                alive_wrong.append(we)
        wrong_evos = alive_wrong

        # Loot pickup
        alive_loot = []
        for l in loot:
            d = math.hypot(l["x"] - px, l["y"] - py)
            if d > PICKUP_R:
                alive_loot.append(l)
        loot = alive_loot

        if hp <= 0.0:
            survived = False
            break

    if dump_failures:
        for tr in trees:
            failures.append({"kind": "missed_tree", "p": (round(px, 1), round(py, 1)), "tr": (round(tr["x"], 1), round(tr["y"], 1)), "hp": round(tr["hp"], 1)})
        for ev in evos:
            failures.append({"kind": "missed_evo", "p": (round(px, 1), round(py, 1)), "ev": (round(ev["x"], 1), round(ev["y"], 1))})
        for c in cons:
            if c.get("low_hp_tracked", False):
                failures.append({"kind": "missed_low_fruit", "p": (round(px, 1), round(py, 1)), "c": (round(c["x"], 1), round(c["y"], 1))})

    frame_times_ms.sort()
    n_f = len(frame_times_ms)
    avg_ms = sum(frame_times_ms) / max(n_f, 1)
    p99_ms = frame_times_ms[min(n_f - 1, int(n_f * 0.99))] if n_f else 0.0

    return {
        "archetype": archetype,
        "seed": seed,
        "survived": survived,
        "ticks": ticks_run,
        "hits_total": sum(hits_by.values()),
        "hits_proj": hits_by["proj"],
        "hits_mob": hits_by["mob"],
        "hits_dash": hits_by["dash"],
        "hits_aoe": hits_by["aoe"],
        "hits_acid_laser": hits_by["acid_laser"],
        "trees_spawned": trees_spawned,
        "trees_felled": trees_felled,
        "low_hp_fruits_spawned": low_hp_fruits_spawned,
        "low_hp_fruits_eaten": low_hp_fruits_eaten,
        "evo_target_spawned": evo_target_spawned,
        "evo_target_eaten": evo_target_eaten,
        "wrong_evo_count": wrong_evo_count,
        "avg_ms": avg_ms,
        "p99_ms": p99_ms,
        "failures": failures,
    }


def _worker(args):
    arch, seed, arbiter_name, cfg, duration, dump_failures = args
    cls = SimArbiterV03 if arbiter_name == "v03" else ARBITER_MAP[arbiter_name]
    return run_wave(arch, seed, cls, cfg, duration, dump_failures)


ARBITER_MAP = {"v03": SimArbiterV03, "v04": SimArbiterV04}


def aggregate(results):
    by_arch = defaultdict(list)
    for r in results:
        by_arch[r["archetype"]].append(r)

    def summarize(rs):
        n = len(rs)
        ts = sum(r["trees_spawned"] for r in rs)
        tf = sum(r["trees_felled"] for r in rs)
        fs = sum(r["low_hp_fruits_spawned"] for r in rs)
        fe = sum(r["low_hp_fruits_eaten"] for r in rs)
        es = sum(r["evo_target_spawned"] for r in rs)
        ee = sum(r["evo_target_eaten"] for r in rs)
        return {
            "waves": n,
            "survival_rate": sum(1 for r in rs if r["survived"]) / max(n, 1),
            "hits_per_wave": sum(r["hits_total"] for r in rs) / max(n, 1),
            "hits_proj": sum(r["hits_proj"] for r in rs) / max(n, 1),
            "hits_mob": sum(r["hits_mob"] for r in rs) / max(n, 1),
            "hits_dash": sum(r["hits_dash"] for r in rs) / max(n, 1),
            "hits_aoe": sum(r["hits_aoe"] for r in rs) / max(n, 1),
            "hits_acid_laser": sum(r["hits_acid_laser"] for r in rs) / max(n, 1),
            "trees_spawned": ts,
            "trees_felled": tf,
            "tree_rate": (tf / ts) if ts > 0 else None,
            "low_hp_fruits_spawned": fs,
            "low_hp_fruits_eaten": fe,
            "low_hp_fruit_rate": (fe / fs) if fs > 0 else None,
            "evo_target_spawned": es,
            "evo_target_eaten": ee,
            "evo_target_rate": (ee / es) if es > 0 else None,
            "wrong_evo_count": sum(r["wrong_evo_count"] for r in rs),
            "avg_ms": sum(r["avg_ms"] for r in rs) / max(n, 1),
            "p99_ms": max((r["p99_ms"] for r in rs), default=0.0),
        }

    return {
        "overall": summarize(results),
        "by_archetype": {a: summarize(by_arch[a]) for a in sorted(by_arch.keys())},
    }


def print_summary(agg, label=""):
    if label:
        print(f"\n=== {label} ===")
    print(f"{'Archetype':<16} {'Surv':>6} {'Hits/W':>7} {'Proj':>5} {'Mob':>5} {'Dash':>5} {'AOE':>5} {'AL':>5} {'Tree':>7} {'LowFr':>7} {'Evo':>7} {'WrgE':>5} {'AvgMs':>7} {'P99Ms':>7}")
    for arch, s in agg["by_archetype"].items():
        tr = f"{s['tree_rate']*100:5.1f}%" if s["tree_rate"] is not None else "    - "
        fr = f"{s['low_hp_fruit_rate']*100:5.1f}%" if s["low_hp_fruit_rate"] is not None else "    - "
        ev = f"{s['evo_target_rate']*100:5.1f}%" if s["evo_target_rate"] is not None else "    - "
        print(f"{arch:<16} {s['survival_rate']*100:5.1f}% {s['hits_per_wave']:7.2f} {s['hits_proj']:5.2f} {s['hits_mob']:5.2f} {s['hits_dash']:5.2f} {s['hits_aoe']:5.2f} {s['hits_acid_laser']:5.2f} {tr:>7} {fr:>7} {ev:>7} {s['wrong_evo_count']:5d} {s['avg_ms']:7.3f} {s['p99_ms']:7.3f}")
    s = agg["overall"]
    tr = f"{s['tree_rate']*100:5.1f}%" if s["tree_rate"] is not None else "    - "
    fr = f"{s['low_hp_fruit_rate']*100:5.1f}%" if s["low_hp_fruit_rate"] is not None else "    - "
    ev = f"{s['evo_target_rate']*100:5.1f}%" if s["evo_target_rate"] is not None else "    - "
    print("-" * 108)
    print(f"{'OVERALL':<16} {s['survival_rate']*100:5.1f}% {s['hits_per_wave']:7.2f} {s['hits_proj']:5.2f} {s['hits_mob']:5.2f} {s['hits_dash']:5.2f} {s['hits_aoe']:5.2f} {s['hits_acid_laser']:5.2f} {tr:>7} {fr:>7} {ev:>7} {s['wrong_evo_count']:5d} {s['avg_ms']:7.3f} {s['p99_ms']:7.3f}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--arbiter", default="v03", choices=sorted(ARBITER_MAP.keys()))
    ap.add_argument("--split", default="val", choices=("train", "val"))
    ap.add_argument("--archetypes", default=",".join(ARCHETYPES))
    ap.add_argument("--seeds", type=int, default=24)
    ap.add_argument("--duration", type=float, default=25.0)
    ap.add_argument("--workers", type=int, default=16)
    ap.add_argument("--save-json", default="")
    ap.add_argument("--dump-failures", action="store_true")
    args = ap.parse_args()

    archs = [a.strip() for a in args.archetypes.split(",") if a.strip()]
    base_seeds = TRAIN_SEEDS if args.split == "train" else VAL_SEEDS
    seeds = base_seeds[:args.seeds]
    cfg = load_config()
    tasks = [(a, s, args.arbiter, cfg, args.duration, args.dump_failures) for a in archs for s in seeds]

    t0 = time.perf_counter()
    if args.workers > 1 and len(tasks) > 1:
        with mp.Pool(min(args.workers, len(tasks))) as pool:
            results = pool.map(_worker, tasks)
    else:
        results = [_worker(t) for t in tasks]
    wall = time.perf_counter() - t0

    agg = aggregate(results)
    print_summary(agg, f"Arbiter={args.arbiter} Split={args.split} ({len(seeds)} seeds x {len(archs)} archs = {len(tasks)} waves, wall={wall:.2f}s)")

    if args.dump_failures:
        print("\n=== Sample Failure Replays ===")
        for arch in archs:
            rs = [r for r in results if r["archetype"] == arch and r["failures"]]
            rs.sort(key=lambda r: r["hits_total"] + r["wrong_evo_count"] * 5, reverse=True)
            for r in rs[:2]:
                print(f"  [{arch} seed={r['seed']} surv={r['survived']} hits={r['hits_total']} trees={r['trees_felled']}/{r['trees_spawned']} evo={r['evo_target_eaten']}/{r['evo_target_spawned']} wrg={r['wrong_evo_count']}]")
                for f in r["failures"][:4]:
                    print(f"    {f}")

    if args.save_json:
        out = pathlib.Path(args.save_json)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps({"meta": vars(args), "wall_s": wall, "summary": agg}, indent=2), encoding="utf-8")
        print(f"\nSaved JSON -> {out}")


if __name__ == "__main__":
    main()
