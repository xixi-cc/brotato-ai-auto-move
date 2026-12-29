#!/usr/bin/env python3
"""Offline simulation test harness mirroring mods-unpacked/Xixi-AIAutoMove/bot/arbiter.gd."""
import math
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent / "mods-unpacked" / "Xixi-AIAutoMove"


def load_config():
    cfg = {}
    txt = (ROOT / "bot/config.gd").read_text(encoding="utf-8")
    for m in re.finditer(r"^const\s+([A-Z0-9_]+)\s*:=\s*(-?\d+(?:\.\d+)?)\b", txt, re.M):
        v = m.group(2)
        cfg[m.group(1)] = float(v) if "." in v else int(v)
    return cfg


CFG = load_config()
TAU = 2.0 * math.pi


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


class Profile:
    def __init__(self, **kw):
        self.dodge_caution = kw.get("dodge_caution", 1.0)
        self.flee_mode = kw.get("flee_mode", False)
        self.bull_mode = kw.get("bull_mode", False)
        self.no_weapons = kw.get("no_weapons", False)
        self.pursue_enemies = kw.get("pursue_enemies", True)
        self.engage_scale = kw.get("engage_scale", 1.0)
        self.fixed_engage_distance = kw.get("fixed_engage_distance", None)


class SimArbiter:
    def __init__(self):
        self.prev_move = (0.0, 0.0)
        self.pin_hist = []
        self.pin_frames = 0

    def _update_pin(self, px, py, speed, wall_edge):
        self.pin_hist.append((px, py))
        win = int(CFG["ARB_PIN_WINDOW"])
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

    def _lethality(self, raw_dmg, hp, mit):
        frac = clamp((raw_dmg * mit) / max(hp, 1.0), 0.0, 1.0)
        return 1.0 + CFG["ARB_LETHALITY"] * frac

    def _taper(self, dist, radii):
        if dist <= radii:
            return 1.0
        soft = radii * CFG["ARB_HIT_MARGIN"]
        if dist >= soft:
            return 0.0
        return (soft - dist) / max(soft - radii, 1.0)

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
        scale = profile.engage_scale
        if profile.fixed_engage_distance is not None:
            return profile.fixed_engage_distance * scale
        agg = max(min_r * 0.85, CFG["MIN_ENGAGE_DISTANCE"])
        safe = max(max_r * 0.92, CFG["SAFE_FALLBACK_DISTANCE"])
        span = CFG["ENGAGE_HP_HIGH"] - CFG["ENGAGE_HP_LOW"]
        t = clamp((hp_ratio - CFG["ENGAGE_HP_LOW"]) / span, 0.0, 1.0) if span > 0 else 1.0
        return (agg * t + safe * (1.0 - t)) * scale

    def choose(self, state, profile=None):
        profile = profile or Profile()
        pl = state["player"]
        p0x, p0y = float(pl["x"]), float(pl["y"])
        speed = max(float(pl.get("speed", 350.0)), 60.0)
        hp = max(float(pl.get("hp", 1.0)), 1.0)
        max_hp = max(float(pl.get("max_hp", 1.0)), 1.0)
        hp_ratio = clamp(hp / max_hp, 0.0, 1.0)
        body_r = max(float(pl.get("r", CFG["ARB_PLAYER_RADIUS"])), 8.0)
        mit = clamp(float(pl.get("mitigation", 1.0)), 0.1, 2.0)
        caution = clamp(float(profile.dodge_caution), 0.7, 2.0)
        ar = state.get("arena", {"width": 2048.0, "height": 1536.0})
        min_x = float(ar.get("min_x", 0.0))
        min_y = float(ar.get("min_y", 0.0))
        max_x = float(ar.get("max_x", ar.get("width", 2048.0)))
        max_y = float(ar.get("max_y", ar.get("height", 1536.0)))
        horizon = CFG["ARB_HORIZON"]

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
        evos = state.get("evo_targets", [])
        turret_count = int(state.get("turret_count", 0))
        turret_anchor = state.get("turret_anchor", {})
        wall_edge = min(min(p0x - min_x, max_x - p0x), min(p0y - min_y, max_y - p0y))
        escaping = self._update_pin(p0x, p0y, speed, wall_edge)
        pin_tan = self._wall_tangent(p0x, p0y, min_x, min_y, max_x, max_y) if escaping else (0.0, 0.0)

        can_move_atk = state.get("can_attack_while_moving", True)
        has_stand = state.get("has_stand_bonus", False)
        has_moving = state.get("has_moving_bonus", False)
        is_flee = profile.flee_mode
        is_bull_rush = profile.bull_mode and hp_ratio >= CFG["BULL_ATTACK_HP_RATIO"]

        threats = []
        pr_body = CFG["ARB_PLAYER_RADIUS"]
        cull_b = speed * horizon + CFG["ARB_ROOM_CAP"] + 280.0
        for lst, wt, def_r in ((enemies, 1.0, 22.0), (bosses, 1.6, 48.0)):
            for u in lst:
                ux, uy = float(u["x"]), float(u["y"])
                if (ux - p0x) ** 2 + (uy - p0y) ** 2 > cull_b ** 2:
                    continue
                vx, vy = self._enemy_vel(p0x, p0y, u, 1.15 if is_flee else 1.0)
                ur = float(u.get("r", def_r))
                dmg = max(float(u.get("dmg", 10.0)), 1.0)
                persist = 1.6 if math.hypot(vx, vy) >= speed * 0.9 else 1.0
                rmult = 0.25 if (is_bull_rush and def_r < 35.0) else 1.0
                coef = dmg * mit * self._lethality(dmg, hp, mit) * CFG["ARB_W_CONTACT"] * wt * persist * rmult
                tr = (ur + pr_body) * (1.0 + 0.12 * (caution - 1.0))
                sr = tr * CFG["ARB_HIT_MARGIN"]
                threats.append((ux, uy, vx, vy, tr, sr * sr, 0.0, horizon, coef, False))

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
            dcoef = ddmg * mit * self._lethality(ddmg, hp, mit) * CFG["ARB_W_DASH"]
            dtr = (dr + pr_body) * (1.0 + 0.18 * (caution - 1.0))
            dsr = dtr * CFG["ARB_HIT_MARGIN"]
            threats.append((dxp, dyp, dvx, dvy, dtr, dsr * dsr, ts, te, dcoef, False))

        for p in projs:
            px, py = float(p["x"]), float(p["y"])
            vx, vy = float(p["vx"]), float(p["vy"])
            vm = math.hypot(vx, vy)
            scan_t = clamp(CFG["ARB_SCAN_DISTANCE"] / max(vm, 1.0), horizon, CFG["ARB_SCAN_MAX"])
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
            coef = dmg * mit * self._lethality(dmg, hp, mit) * CFG["ARB_W_PROJ"]
            tr = (pr + pr_body) * (1.0 + 0.25 * (caution - 1.0))
            sr = tr * CFG["ARB_HIT_MARGIN"]
            threats.append((px + vx * ts, py + vy * ts, vx, vy, tr, sr * sr, ts, te, coef, False))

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
            coef = dmg * mit * self._lethality(dmg, hp, mit) * CFG["ARB_W_AOE"]
            tr = ar_r + pr_body
            sr = tr * CFG["ARB_HIT_MARGIN"]
            threats.append((ax, ay, 0.0, 0.0, tr, sr * sr, ts, te, coef, False))

        for h in hazards:
            hx, hy = float(h["x"]), float(h["y"])
            if (hx - p0x) ** 2 + (hy - p0y) ** 2 > cull_a ** 2:
                continue
            hr = float(h.get("r", 42.0))
            hw = float(h.get("weight", 1.0))
            dmg = 8.0 * hw
            coef = dmg * mit * self._lethality(dmg, hp, mit) * CFG["ARB_W_HAZARD"]
            tr = hr + pr_body
            sr = tr * 1.35
            threats.append((hx, hy, 0.0, 0.0, tr, sr * sr, 0.0, horizon, coef, True))

        active_lasers = []
        max_ld = speed * horizon + CFG["LASER_DANGER_WIDTH"] * caution + 120.0
        for l in lasers:
            ox, oy = float(l["x"]), float(l["y"])
            dx, dy = float(l["dx"]), float(l["dy"])
            lm = math.hypot(dx, dy)
            if lm < 0.1:
                continue
            nx, ny = dx / lm, dy / lm
            if self._ray_dist(p0x, p0y, ox, oy, nx, ny) <= max_ld:
                dmg = max(float(l.get("dmg", 16.0)), 1.0)
                lcoef = dmg * mit * self._lethality(dmg, hp, mit) * CFG["ARB_W_LASER"]
                active_lasers.append((ox, oy, nx, ny, lcoef))

        min_r = min((float(w["max_range"]) for w in weapons if w.get("max_range", 0) > 0), default=CFG["DEFAULT_ENGAGE_DISTANCE"])
        max_r = max((float(w["max_range"]) for w in weapons if w.get("max_range", 0) > 0), default=CFG["DEFAULT_ENGAGE_DISTANCE"])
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
        if not is_flee and not profile.no_weapons and weapons and loot_aliens:
            stop_la = clamp(min_r * 0.7, 55.0, 220.0)
            bla = min(loot_aliens, key=lambda a: math.hypot(a["x"] - p0x, a["y"] - p0y))
            goals.append((bla["x"], bla["y"], CFG["ARB_LOOT_ALIEN_REWARD"], stop_la, 460.0))
        if evos:
            bp = min(evos, key=lambda e: math.hypot(e["x"] - p0x, e["y"] - p0y))
            goals.append((bp["x"], bp["y"], CFG["ARB_EVO_REWARD"], 0.0, 380.0))
        crates = [c for c in cons if c.get("is_crate", False)]
        fruits = [c for c in cons if not c.get("is_crate", False)]
        if crates:
            bc = min(crates, key=lambda c: math.hypot(c["x"] - p0x, c["y"] - p0y))
            goals.append((bc["x"], bc["y"], CFG["ARB_CRATE_REWARD"], 0.0, 340.0))
        if fruits:
            bf = min(fruits, key=lambda c: math.hypot(c["x"] - p0x, c["y"] - p0y))
            fv = CFG["ARB_FRUIT_REWARD"] * (0.25 if hp_ratio >= 0.8 else clamp(1.35 - hp_ratio, 0.6, 1.35))
            if fv > 0.5:
                goals.append((bf["x"], bf["y"], fv, 0.0, 300.0))
        if not is_flee and not profile.no_weapons and weapons and trees:
            dr = clamp(min_r * 0.78, 65.0, 260.0)
            safe_trees = [t for t in trees if self._nearest_enemy_surface(t["x"], t["y"], enemies, bosses) >= 115.0]
            if safe_trees:
                bt = min(safe_trees, key=lambda t: math.hypot(t["x"] - p0x, t["y"] - p0y))
                if math.hypot(bt["x"] - p0x, bt["y"] - p0y) > dr:
                    goals.append((bt["x"], bt["y"], CFG["ARB_TREE_REWARD"], dr, 450.0))
        if loot:
            bl = min(loot, key=lambda l: math.hypot(l["x"] - p0x, l["y"] - p0y))
            if math.hypot(bl["x"] - p0x, bl["y"] - p0y) < 520.0:
                goals.append((bl["x"], bl["y"], CFG["ARB_LOOT_REWARD"], 0.0, 240.0))

        def cost(dx, dy):
            ex = clamp(p0x + dx * speed * horizon, min_x + body_r, max_x - body_r)
            ey = clamp(p0y + dy * speed * horizon, min_y + body_r, max_y - body_r)
            vex, vey = (ex - p0x) / horizon, (ey - p0y) / horizon
            total = 0.0
            room = CFG["ARB_ROOM_CAP"]
            enc_x = enc_y = enc_w = 0.0
            enc_sq = CFG["ARB_ENCLOSE_RADIUS"] ** 2
            scan_sq = max(enc_sq, CFG["ARB_ROOM_CAP"] ** 2)
            for tx, ty, vx, vy, tr, ssq, ts, te, coef, is_mark in threats:
                span = te - ts
                if span > 0.0:
                    wx = tx - (p0x + vex * ts)
                    wy = ty - (p0y + vey * ts)
                    rx, ry = vx - vex, vy - vey
                    denom = rx * rx + ry * ry
                    thit = clamp(-(wx * rx + wy * ry) / denom, 0.0, span) if denom > 1e-6 else 0.0
                    mx, my = wx + rx * thit, wy + ry * thit
                    d2 = mx * mx + my * my
                    if d2 < ssq:
                        hit = self._taper(math.sqrt(d2), tr)
                        if hit > 0.0:
                            when = ts + thit
                            disc = max(1.0 - CFG["ARB_TIME_DISCOUNT"] * when / horizon, CFG["ARB_MIN_DISCOUNT"])
                            total += coef * hit * disc
                if is_mark:
                    continue
                if ts >= horizon or te <= 0.0:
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
            if active_lasers:
                lw = CFG["LASER_DANGER_WIDTH"] * caution
                mx, my = p0x + vex * (horizon * 0.5), p0y + vey * (horizon * 0.5)
                for ox, oy, nx, ny, lcoef in active_lasers:
                    md = min(
                        self._ray_dist(p0x, p0y, ox, oy, nx, ny),
                        self._ray_dist(mx, my, ox, oy, nx, ny),
                        self._ray_dist(ex, ey, ox, oy, nx, ny),
                    )
                    if md < lw:
                        total += lcoef * (1.0 - md / lw)
            if room < CFG["ARB_ROOM_CAP"]:
                rm = 0.35 if is_bull_rush else 1.0
                total += CFG["ARB_W_ROOM"] * rm * (1.0 - max(room, 0.0) / CFG["ARB_ROOM_CAP"])
            if enc_w >= 3.0:
                total += CFG["ARB_W_ENCLOSE"] * (1.0 - math.hypot(enc_x, enc_y) / enc_w)
            wx = min(ex - min_x, max_x - ex)
            wy = min(ey - min_y, max_y - ey)
            wcap = CFG["ARB_WALL_CAP"]
            if wx < wcap:
                tx = 1.0 - max(wx, 0.0) / wcap
                total += CFG["ARB_W_WALL"] * 0.5 * tx * tx
            if wy < wcap:
                ty = 1.0 - max(wy, 0.0) / wcap
                total += CFG["ARB_W_WALL"] * 0.5 * ty * ty
            if ne_d < math.inf and not escaping:
                end_ed = math.hypot(ne_pos[0] - ex, ne_pos[1] - ey)
                if is_bull_rush:
                    total -= CFG["ARB_W_DPS"] * 1.2 / (1.0 + end_ed / 260.0)
                elif not is_flee:
                    if profile.pursue_enemies or end_ed < max_r:
                        total -= CFG["ARB_W_DPS"] / (1.0 + abs(end_ed - engage_d) / 220.0)
            if not escaping and not is_flee and turret_count >= 2 and turret_anchor:
                td_a = math.hypot(ex - float(turret_anchor["x"]), ey - float(turret_anchor["y"]))
                if td_a > CFG["ARB_TURRET_LEASH"]:
                    total += CFG["ARB_W_TURRET_ANCHOR"] * min((td_a - CFG["ARB_TURRET_LEASH"]) / 260.0, 2.0)
            gmult = 0.25 if escaping else 1.0
            for gx, gy, gv, gs, gsc in goals:
                gd = max(math.hypot(gx - ex, gy - ey) - gs, 0.0)
                total -= (gv * gmult) / (1.0 + gd / gsc)
            if escaping and (dx != 0.0 or dy != 0.0):
                total -= CFG["ARB_W_PIN_TANGENT"] * abs(dx * pin_tan[0] + dy * pin_tan[1])
            if dx == 0.0 and dy == 0.0:
                if escaping:
                    total += CFG["ARB_W_PIN_TANGENT"]
                elif not can_move_atk and has_in_range:
                    total -= CFG["ARB_SOLDIER_STAND_BONUS"]
                elif has_stand and not has_moving and has_in_range:
                    total -= CFG["ARB_STAND_BONUS"]
                elif has_moving:
                    total += CFG["ARB_NEVER_STILL_COST"]
            else:
                pmx, pmy = self.prev_move
                if pmx * pmx + pmy * pmy > 0.25:
                    al = dx * pmx + dy * pmy
                    total -= CFG["ARB_W_HYST"] * al
                    if al < -0.5:
                        total += CFG["ARB_W_REVERSE"] * (-al - 0.5)
            return total

        n_dirs = int(CFG["ARB_DIRS"])
        best_dir = (0.0, 0.0)
        best_cost = math.inf
        for k in range(n_dirs):
            a = TAU * k / n_dirs
            d = (math.cos(a), math.sin(a))
            c = cost(*d)
            if c < best_cost:
                best_cost = c
                best_dir = d
        sc = cost(0.0, 0.0)
        if sc < best_cost:
            best_cost = sc
            best_dir = (0.0, 0.0)
        if best_dir != (0.0, 0.0):
            step = (TAU / n_dirs) * 0.5
            for _ in range(int(CFG["ARB_REFINE_ROUNDS"])):
                imp = best_dir
                for s in (step, -step):
                    cs, sn = math.cos(s), math.sin(s)
                    rx = best_dir[0] * cs - best_dir[1] * sn
                    ry = best_dir[0] * sn + best_dir[1] * cs
                    rc = cost(rx, ry)
                    if rc < best_cost:
                        best_cost = rc
                        imp = (rx, ry)
                best_dir = imp
                step *= 0.5
        self.prev_move = best_dir
        return best_dir


def run_tests():
    passed = 0
    total = 12

    def check(name, cond, detail):
        nonlocal passed
        status = "PASS" if cond else "FAIL"
        print(f"[{status}] {name}: {detail}")
        if cond:
            passed += 1

    # 1. Mirror-bullet trap: two head-on bullets on X axis -> must slip vertically
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "projectiles": [
            {"x": 850, "y": 768, "vx": 420, "vy": 0, "r": 12, "dmg": 14},
            {"x": 1150, "y": 768, "vx": -420, "vy": 0, "r": 12, "dmg": 14},
        ],
    })
    check("1. Mirror-bullet trap", abs(d[1]) > 0.85, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 2. Slow high-damage bullet behind player (200 px/s, 320px away) -> must NOT run away along +X
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 30, "max_hp": 50, "speed": 300},
        "projectiles": [
            {"x": 680, "y": 768, "vx": 200, "vy": 0, "r": 14, "dmg": 20},
        ],
        "enemies": [{"x": 500, "y": 768, "speed": 100, "r": 22, "dmg": 10}],
    })
    check("2. Slow bullet lookahead", abs(d[1]) > 0.5, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 3. Pillar timing corridor: enemy pressures from right (+X), live pillars block +Y and -Y,
    #    and -X has a narrow unarmed telegraph pillar (r=45, t_start=0.55, t_end=0.68).
    #    Player at 450 px/s reaches x=752 at t=0.55 (148px past x=900), clearing it with ZERO damage!
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 450},
        "enemies": [{"x": 1120, "y": 768, "vx": -180, "vy": 0, "r": 24, "dmg": 15}],
        "aoes": [
            {"x": 1000, "y": 648, "r": 65, "t_start": 0.0, "t_end": 0.5, "dmg": 25},  # up: live
            {"x": 1000, "y": 888, "r": 65, "t_start": 0.0, "t_end": 0.5, "dmg": 25},  # down: live
            {"x": 900, "y": 768, "r": 45, "t_start": 0.55, "t_end": 0.68, "dmg": 25},  # left: unarmed telegraph!
        ],
    })
    check("3. Timed AOE corridor", d[0] < -0.85, f"dir=({d[0]:.2f}, {d[1]:.2f}) (sprints through telegraph corridor)")

    # 4. Segmented blade slash along X axis -> perpendicular escape along Y
    blade_segs = [{"x": 820 + i * 70, "y": 768, "r": 30, "t_start": 0.25, "t_end": 0.45, "dmg": 25} for i in range(6)]
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "aoes": blade_segs,
    })
    check("4. Segmented blade dodge", abs(d[1]) > 0.85, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 5. Wall-slide under pressure: pinned near left wall with enemy to the right -> slides up/down along wall
    d = SimArbiter().choose({
        "player": {"x": 60, "y": 768, "hp": 40, "max_hp": 50, "speed": 400},
        "enemies": [{"x": 220, "y": 768, "vx": -200, "vy": 0, "r": 24, "dmg": 15}],
    })
    check("5. Wall-slide escape", abs(d[1]) > 0.7 and d[0] >= -0.35, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 6. Encirclement gap breakout + low-HP lethality refuses lethal bait fruit
    ring = []
    for k in range(12):
        ang = TAU * k / 12.0
        if abs(ang - math.pi * 0.5) < 0.5:  # leave open gap downward (+Y)
            continue
        ring.append({"x": 1000 + math.cos(ang) * 180, "y": 768 + math.sin(ang) * 180, "r": 26, "dmg": 18, "speed": 120})
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 12, "max_hp": 60, "speed": 420},
        "enemies": ring,
        "consumables": [{"x": 1000, "y": 588, "is_crate": False}],  # bait right inside enemy wall (-Y)
    })
    check("6. Encirclement gap & lethality", d[1] > 0.75, f"dir=({d[0]:.2f}, {d[1]:.2f}) (exits +Y gap, ignores -Y bait)")

    # 7. Built-in tree cutting + evo route fruit vs wrong-route hazard
    d_tree = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "trees": [{"x": 1350, "y": 768}],
        "weapons": [{"max_range": 220}],
    })
    d_evo = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "evo_targets": [{"x": 1000, "y": 1020}],  # mutation fruit below (+Y)
        "hazards": [{"x": 1000, "y": 580, "r": 48, "weight": 1.1}],  # meca fruit above (-Y)
    })
    check("7. Tree & evo-route", d_tree[0] > 0.75 and d_evo[1] > 0.75,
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
          f"soldier={d_soldier} statue={d_statue} dodge={d_soldier_dodge} speedy={d_speedy}")

    # 9. Charger dash corridor wind-up (t_start=0.35 along +X at 900 px/s) -> dodge perpendicularly
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "dashes": [{"x": 760, "y": 768, "vx": 900, "vy": 0, "r": 30, "dmg": 22, "t_start": 0.35, "t_end": 0.9}],
    })
    check("9. Charger dash wind-up", abs(d[1]) > 0.75, f"dir=({d[0]:.2f}, {d[1]:.2f})")

    # 10. Petrol puddle / Hole hazard avoidance (direct path blocked by hole -> steer around)
    d = SimArbiter().choose({
        "player": {"x": 1000, "y": 768, "hp": 50, "max_hp": 50, "speed": 400},
        "hazards": [{"x": 1140, "y": 768, "r": 70, "weight": 1.35}],
        "evo_targets": [{"x": 1350, "y": 768}],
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
    check("11. Loot alien & turret anchor", d_la[0] > 0.8 and d_turret[0] < -0.7,
          f"loot_dir=({d_la[0]:.2f},{d_la[1]:.2f}) turret_dir=({d_turret[0]:.2f},{d_turret[1]:.2f})")

    # 12. Pin-escape sliding window triggers tangential slide along left wall
    arb = SimArbiter()
    d_pin = (0.0, 0.0)
    for _ in range(21):
        d_pin = arb.choose({
            "player": {"x": 40, "y": 768, "hp": 40, "max_hp": 50, "speed": 400},
            "enemies": [{"x": 160, "y": 768, "r": 24, "dmg": 12, "speed": 100}],
        })
    check("12. Pin-escape tangent slide", abs(d_pin[1]) > 0.8 and arb.pin_frames > 0,
          f"dir=({d_pin[0]:.2f}, {d_pin[1]:.2f}) pin_frames={arb.pin_frames}")

    print(f"\nSUMMARY: {passed}/{total} scenarios passed")
    return 0 if passed == total else 1


if __name__ == "__main__":
    sys.exit(run_tests())
