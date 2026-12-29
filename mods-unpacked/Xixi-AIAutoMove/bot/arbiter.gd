extends Reference
class_name XixiBotArbiter

# Unified Expected-HP Arbiter (v0.2.0).
# Replaces summed potential-field forces with a single analytic scorer over
# 24 candidate headings + ZERO (stand still) + 2 bisection refinement rounds
# (effective 3.75 deg resolution). Integrates:
#   1. Slow-projectile fixed-distance lookahead + lethality HP scaling
#   2. Analytic closest-approach with real wall-slide velocity v_eff
#   3. Timed AOE animation windows & segmented blade hitboxes
#   4. Encirclement-aware minimum-damage breakout + stand/moving buffs
#   5. Built-in tree cutting, evo-route fruits, crate/fruit/loot pickups

const XixiBotConfig = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/config.gd")

var _prev_move: Vector2 = Vector2.ZERO
var _pin_hist: Array = []
var _pin_frames: int = 0


func compute_movement(state: Dictionary, profile) -> Vector2:
	var player: Dictionary = state.get("player", {})
	if player.empty():
		return Vector2.ZERO
	var p0: Vector2 = Vector2(float(player.get("x", 0.0)), float(player.get("y", 0.0)))
	var speed: float = max(float(player.get("speed", 350.0)), 60.0)
	var hp: float = max(float(player.get("hp", 1.0)), 1.0)
	var max_hp: float = max(float(player.get("max_hp", 1.0)), 1.0)
	var hp_ratio: float = clamp(hp / max_hp, 0.0, 1.0)
	var body_r: float = max(float(player.get("r", XixiBotConfig.ARB_PLAYER_RADIUS)), 8.0)
	var mitigation: float = clamp(float(player.get("mitigation", 1.0)), 0.1, 2.0)
	var caution: float = clamp(float(profile.dodge_caution), 0.7, 2.0) if profile != null else 1.0

	var arena: Dictionary = state.get("arena", {"width": 2048.0, "height": 1536.0})
	var bounds: Array = _arena_bounds(arena)
	var min_x: float = float(bounds[0])
	var min_y: float = float(bounds[1])
	var max_x: float = float(bounds[2])
	var max_y: float = float(bounds[3])
	var wall_edge: float = min(min(p0.x - min_x, max_x - p0.x), min(p0.y - min_y, max_y - p0.y))
	var escaping: bool = _update_pin(p0, speed, wall_edge)
	var pin_tangent: Vector2 = _wall_escape_tangent(p0, bounds) if escaping else Vector2.ZERO

	var enemies: Array = state.get("enemies", [])
	var bosses: Array = state.get("bosses", [])
	var dashes: Array = state.get("dashes", [])
	var projectiles: Array = state.get("projectiles", [])
	var aoes: Array = state.get("aoes", [])
	var lasers: Array = state.get("lasers", [])
	var hazards: Array = state.get("hazards", [])
	var weapons: Array = state.get("weapons", [])
	var loot: Array = state.get("loot", [])
	var loot_aliens: Array = state.get("loot_aliens", [])
	var consumables: Array = state.get("consumables", [])
	var trees: Array = state.get("trees", [])
	var evo_targets: Array = state.get("evo_targets", [])
	var turret_count: int = int(state.get("turret_count", 0))
	var turret_anchor: Dictionary = state.get("turret_anchor", {})

	var can_attack_moving: bool = bool(state.get("can_attack_while_moving", true))
	var has_stand_bonus: bool = bool(state.get("has_stand_bonus", false))
	var has_moving_bonus: bool = bool(state.get("has_moving_bonus", false))
	var is_flee: bool = profile != null and bool(profile.flee_mode)
	var is_bull_rush: bool = profile != null and bool(profile.bull_mode) and hp_ratio >= XixiBotConfig.BULL_ATTACK_HP_RATIO

	# Prepare compact threat arrays for fast inner-loop scoring.
	var threats: Array = _prepare_threats(
		p0, speed, hp, mitigation, caution,
		enemies, bosses, dashes, projectiles, aoes, hazards,
		is_bull_rush, is_flee
	)

	# Nearby active lasers (pre-culled).
	var max_laser_d: float = speed * XixiBotConfig.ARB_HORIZON + XixiBotConfig.LASER_DANGER_WIDTH * caution + 120.0
	var active_lasers: Array = []
	for l in lasers:
		var lo: Vector2 = Vector2(float(l.get("x", 0.0)), float(l.get("y", 0.0)))
		var ld: Vector2 = Vector2(float(l.get("dx", 1.0)), float(l.get("dy", 0.0)))
		if ld.length_squared() < 0.01:
			continue
		var ln: Vector2 = ld.normalized()
		if _point_to_ray_dist(p0, lo, ln) <= max_laser_d:
			var ldmg: float = max(float(l.get("dmg", 16.0)), 1.0)
			var lcoef: float = ldmg * mitigation * _lethality_mult(ldmg, hp, mitigation) * XixiBotConfig.ARB_W_LASER
			active_lasers.push_back([lo, ln, lcoef])

	# Combat / target context.
	var min_range: float = 99999.0
	var max_range: float = 0.0
	for w in weapons:
		var wr = w.get("max_range", 0)
		if wr != null and float(wr) > 0.0:
			var wf: float = float(wr)
			if wf < min_range:
				min_range = wf
			if wf > max_range:
				max_range = wf
	if max_range <= 0.0:
		max_range = XixiBotConfig.DEFAULT_ENGAGE_DISTANCE
	if min_range > 9000.0:
		min_range = max_range

	var engage_dist: float = _engage_distance(profile, hp_ratio, min_range, max_range)
	var has_target_in_range: bool = false
	var nearest_enemy_pos: Vector2 = Vector2.ZERO
	var nearest_enemy_d: float = INF
	for e in enemies:
		var ep: Vector2 = Vector2(float(e.get("x", 0.0)), float(e.get("y", 0.0)))
		var ed: float = (ep - p0).length() - float(e.get("r", 22.0))
		if ed < nearest_enemy_d:
			nearest_enemy_d = ed
			nearest_enemy_pos = ep
		if ed <= max_range:
			has_target_in_range = true
	for b in bosses:
		var bp: Vector2 = Vector2(float(b.get("x", 0.0)), float(b.get("y", 0.0)))
		var bd: float = (bp - p0).length() - float(b.get("r", 48.0))
		if bd < nearest_enemy_d:
			nearest_enemy_d = bd
			nearest_enemy_pos = bp
		if bd <= max_range:
			has_target_in_range = true

	# Precompute single best pickup / tree / evo-target / loot-alien goals.
	var goals: Array = _prepare_goals(p0, hp_ratio, min_range, weapons, profile, enemies, bosses, loot, loot_aliens, consumables, trees, evo_targets, is_flee)

	# Action space: 24 uniform headings + Vector2.ZERO (stand still).
	var n_dirs: int = XixiBotConfig.ARB_DIRS
	var best_dir: Vector2 = Vector2.ZERO
	var best_cost: float = 1e30

	for k in range(n_dirs):
		var ang: float = (TAU * float(k)) / float(n_dirs)
		var d: Vector2 = Vector2(cos(ang), sin(ang))
		var c: float = _cost(
			d, p0, speed, body_r, bounds, threats, active_lasers, goals,
			caution, engage_dist, nearest_enemy_pos, nearest_enemy_d, max_range,
			has_target_in_range, can_attack_moving, has_stand_bonus, has_moving_bonus,
			is_flee, is_bull_rush, escaping, pin_tangent, turret_count, turret_anchor, profile
		)
		if c < best_cost:
			best_cost = c
			best_dir = d

	# Evaluate standing still (index DIRS conceptually).
	var stand_cost: float = _cost(
		Vector2.ZERO, p0, speed, body_r, bounds, threats, active_lasers, goals,
		caution, engage_dist, nearest_enemy_pos, nearest_enemy_d, max_range,
		has_target_in_range, can_attack_moving, has_stand_bonus, has_moving_bonus,
		is_flee, is_bull_rush, escaping, pin_tangent, turret_count, turret_anchor, profile
	)
	if stand_cost < best_cost:
		best_cost = stand_cost
		best_dir = Vector2.ZERO

	# 2 rounds of bisection refinement around best heading -> 3.75 deg precision.
	if best_dir != Vector2.ZERO:
		var step: float = (TAU / float(n_dirs)) * 0.5
		for _r in range(XixiBotConfig.ARB_REFINE_ROUNDS):
			var improved: Vector2 = best_dir
			for s in [step, -step]:
				var rc: Vector2 = best_dir.rotated(float(s))
				var rc_cost: float = _cost(
					rc, p0, speed, body_r, bounds, threats, active_lasers, goals,
					caution, engage_dist, nearest_enemy_pos, nearest_enemy_d, max_range,
					has_target_in_range, can_attack_moving, has_stand_bonus, has_moving_bonus,
					is_flee, is_bull_rush, escaping, pin_tangent, turret_count, turret_anchor, profile
				)
				if rc_cost < best_cost:
					best_cost = rc_cost
					improved = rc
			best_dir = improved
			step *= 0.5

	_prev_move = best_dir
	return best_dir


func _lethality_mult(raw_dmg: float, hp: float, mitigation: float) -> float:
	var frac: float = clamp((raw_dmg * mitigation) / max(hp, 1.0), 0.0, 1.0)
	return 1.0 + XixiBotConfig.ARB_LETHALITY * frac


func _prepare_threats(
		p0: Vector2, speed: float, hp: float, mitigation: float, caution: float,
		enemies: Array, bosses: Array, dashes: Array, projectiles: Array, aoes: Array, hazards: Array,
		is_bull_rush: bool, is_flee: bool
	) -> Array:
	var out: Array = []
	var horizon: float = XixiBotConfig.ARB_HORIZON
	var cull_body: float = speed * horizon + XixiBotConfig.ARB_ROOM_CAP + 280.0
	var cull_body_sq: float = cull_body * cull_body
	var body_r_player: float = XixiBotConfig.ARB_PLAYER_RADIUS

	# 1. Enemies & Bosses (real velocity + radius + persistence if faster than player).
	var enemy_lists: Array = [[enemies, 1.0, 22.0], [bosses, 1.6, 48.0]]
	for el in enemy_lists:
		var list: Array = el[0]
		var weight: float = float(el[1])
		var def_r: float = float(el[2])
		for u in list:
			var up: Vector2 = Vector2(float(u.get("x", 0.0)), float(u.get("y", 0.0)))
			if (up - p0).length_squared() > cull_body_sq:
				continue
			var uv: Vector2 = _enemy_velocity(p0, u, 1.15 if is_flee else 1.0)
			var ur: float = float(u.get("r", def_r))
			var dmg: float = max(float(u.get("dmg", 10.0)), 1.0)
			var persist: float = 1.6 if uv.length() >= speed * 0.9 else 1.0
			var rush_mult: float = 0.25 if (is_bull_rush and def_r < 35.0) else 1.0
			var coef: float = dmg * mitigation * _lethality_mult(dmg, hp, mitigation) * XixiBotConfig.ARB_W_CONTACT * weight * persist * rush_mult
			var total_r: float = (ur + body_r_player) * (1.0 + 0.12 * (caution - 1.0))
			var soft_r: float = total_r * XixiBotConfig.ARB_HIT_MARGIN
			out.push_back([up, uv, total_r, soft_r * soft_r, 0.0, horizon, coef, false])

	# 1b. Charger dash corridors (timed [t_start, t_end] launch lane).
	var dash_cull: float = speed * horizon + 900.0
	var dash_cull_sq: float = dash_cull * dash_cull
	for dc in dashes:
		var dp: Vector2 = Vector2(float(dc.get("x", 0.0)), float(dc.get("y", 0.0)))
		if (dp - p0).length_squared() > dash_cull_sq:
			continue
		var dv: Vector2 = Vector2(float(dc.get("vx", 0.0)), float(dc.get("vy", 0.0)))
		var t_start: float = max(0.0, float(dc.get("t_start", 0.0)))
		var t_end: float = max(t_start + 0.01, float(dc.get("t_end", horizon)))
		if t_start > horizon:
			continue
		var dr: float = float(dc.get("r", 26.0))
		var ddmg: float = max(float(dc.get("dmg", 14.0)), 1.0)
		var dcoef: float = ddmg * mitigation * _lethality_mult(ddmg, hp, mitigation) * XixiBotConfig.ARB_W_DASH
		var dtotal_r: float = (dr + body_r_player) * (1.0 + 0.18 * (caution - 1.0))
		var dsoft_r: float = dtotal_r * XixiBotConfig.ARB_HIT_MARGIN
		out.push_back([dp, dv, dtotal_r, dsoft_r * dsoft_r, t_start, t_end, dcoef, false])

	# 2. Moving projectiles (slow-bullet dynamic distance lookahead).
	for p in projectiles:
		var pp: Vector2 = Vector2(float(p.get("x", 0.0)), float(p.get("y", 0.0)))
		var pv: Vector2 = Vector2(float(p.get("vx", 0.0)), float(p.get("vy", 0.0)))
		var v_mag: float = pv.length()
		var scan_t: float = clamp(XixiBotConfig.ARB_SCAN_DISTANCE / max(v_mag, 1.0), horizon, XixiBotConfig.ARB_SCAN_MAX)
		var max_p_dist: float = speed * scan_t + v_mag * scan_t + 160.0
		if (pp - p0).length_squared() > max_p_dist * max_p_dist:
			continue
		var t_start: float = max(0.0, float(p.get("t_start", 0.0)))
		var t_end_raw: float = float(p.get("t_end", -1.0))
		var t_end: float = scan_t if t_end_raw < 0.0 else min(scan_t, t_end_raw)
		if t_end <= t_start:
			continue
		var pr: float = float(p.get("r", 10.0))
		var dmg: float = max(float(p.get("dmg", 10.0)), 1.0)
		var coef: float = dmg * mitigation * _lethality_mult(dmg, hp, mitigation) * XixiBotConfig.ARB_W_PROJ
		var total_r: float = (pr + body_r_player) * (1.0 + 0.25 * (caution - 1.0))
		var soft_r: float = total_r * XixiBotConfig.ARB_HIT_MARGIN
		var p_at_start: Vector2 = pp + pv * t_start
		out.push_back([p_at_start, pv, total_r, soft_r * soft_r, t_start, t_end, coef, false])

	# 3. Timed AOEs (pillars / segmented blade hitboxes with animation clocks).
	var aoe_cull: float = speed * horizon + 380.0
	var aoe_cull_sq: float = aoe_cull * aoe_cull
	for a in aoes:
		var ap: Vector2 = Vector2(float(a.get("x", 0.0)), float(a.get("y", 0.0)))
		if (ap - p0).length_squared() > aoe_cull_sq:
			continue
		var t_start: float = max(0.0, float(a.get("t_start", 0.0)))
		var t_end: float = min(horizon, float(a.get("t_end", horizon)))
		if t_end <= t_start:
			continue
		var ar: float = float(a.get("r", 32.0))
		var dmg: float = max(float(a.get("dmg", 12.0)), 1.0)
		var coef: float = dmg * mitigation * _lethality_mult(dmg, hp, mitigation) * XixiBotConfig.ARB_W_AOE
		var total_r: float = ar + body_r_player
		var soft_r: float = total_r * XixiBotConfig.ARB_HIT_MARGIN
		out.push_back([ap, Vector2.ZERO, total_r, soft_r * soft_r, t_start, t_end, coef, false])

	# 4. Hazards (red-X spawns, acid puddles, poisoned fruits, wrong-route evo fruits).
	for h in hazards:
		var hp_pos: Vector2 = Vector2(float(h.get("x", 0.0)), float(h.get("y", 0.0)))
		if (hp_pos - p0).length_squared() > aoe_cull_sq:
			continue
		var hr: float = float(h.get("r", 42.0))
		var hw: float = float(h.get("weight", 1.0))
		var h_dmg: float = 8.0 * hw
		var coef: float = h_dmg * mitigation * _lethality_mult(h_dmg, hp, mitigation) * XixiBotConfig.ARB_W_HAZARD
		var total_r: float = hr + body_r_player
		var soft_r: float = total_r * 1.35
		out.push_back([hp_pos, Vector2.ZERO, total_r, soft_r * soft_r, 0.0, horizon, coef, true])

	return out


func _prepare_goals(
		p0: Vector2, hp_ratio: float, min_range: float, weapons: Array, profile,
		enemies: Array, bosses: Array, loot: Array, loot_aliens: Array, consumables: Array,
		trees: Array, evo_targets: Array, is_flee: bool
	) -> Array:
	var goals: Array = []

	# Loot aliens (high-value chase targets for weapon-bearing non-flee characters).
	var no_wpn: bool = profile != null and bool(profile.no_weapons)
	if not is_flee and not no_wpn and not weapons.empty() and not loot_aliens.empty():
		var stop_la: float = clamp(min_range * 0.7, 55.0, 220.0)
		var best_lap: Vector2 = Vector2.ZERO
		var best_lad: float = INF
		for la in loot_aliens:
			var lap: Vector2 = Vector2(float(la.get("x", 0.0)), float(la.get("y", 0.0)))
			var lad: float = (lap - p0).length()
			if lad < best_lad:
				best_lad = lad
				best_lap = lap
		if best_lad < INF:
			goals.push_back([best_lap, XixiBotConfig.ARB_LOOT_ALIEN_REWARD, stop_la, 460.0])

	# Evo-route fruits (never auto-collected at wave end -> high reward).
	if not evo_targets.empty():
		var best_ep: Vector2 = Vector2.ZERO
		var best_ed: float = INF
		for et in evo_targets:
			var ep: Vector2 = Vector2(float(et.get("x", 0.0)), float(et.get("y", 0.0)))
			var ed: float = (ep - p0).length()
			if ed < best_ed:
				best_ed = ed
				best_ep = ep
		if best_ed < INF:
			goals.push_back([best_ep, XixiBotConfig.ARB_EVO_REWARD, 0.0, 380.0])

	# Crates (always worthwhile) & healing fruits (stronger when low HP).
	var best_cp: Vector2 = Vector2.ZERO
	var best_cd: float = INF
	var best_fp: Vector2 = Vector2.ZERO
	var best_fd: float = INF
	for c in consumables:
		var cp: Vector2 = Vector2(float(c.get("x", 0.0)), float(c.get("y", 0.0)))
		var cd: float = (cp - p0).length()
		if bool(c.get("is_crate", false)):
			if cd < best_cd:
				best_cd = cd
				best_cp = cp
		else:
			if cd < best_fd:
				best_fd = cd
				best_fp = cp
	if best_cd < INF:
		goals.push_back([best_cp, XixiBotConfig.ARB_CRATE_REWARD, 0.0, 340.0])
	if best_fd < INF:
		var fruit_val: float = XixiBotConfig.ARB_FRUIT_REWARD * (0.25 if hp_ratio >= 0.8 else clamp(1.35 - hp_ratio, 0.6, 1.35))
		if fruit_val > 0.5:
			goals.push_back([best_fp, fruit_val, 0.0, 300.0])

	# Built-in tree cutting (only for weapon-bearing non-flee characters).
	if not is_flee and not no_wpn and not weapons.empty() and not trees.empty():
		var desired_r: float = clamp(min_range * 0.78, 65.0, 260.0)
		var best_tp: Vector2 = Vector2.ZERO
		var best_td: float = INF
		for t in trees:
			var tp: Vector2 = Vector2(float(t.get("x", 0.0)), float(t.get("y", 0.0)))
			var td: float = (tp - p0).length()
			if td >= best_td:
				continue
			if _nearest_enemy_surface_dist(tp, enemies, bosses) < 115.0:
				continue
			best_td = td
			best_tp = tp
		if best_td < INF and best_td > desired_r:
			goals.push_back([best_tp, XixiBotConfig.ARB_TREE_REWARD, desired_r, 450.0])

	# Nearest material pickup (gentle tie-breaker when safe).
	if not loot.empty():
		var best_lp: Vector2 = Vector2.ZERO
		var best_ld: float = INF
		for item in loot:
			var ip: Vector2 = Vector2(float(item.get("x", 0.0)), float(item.get("y", 0.0)))
			var id: float = (ip - p0).length()
			if id < best_ld:
				best_ld = id
				best_lp = ip
		if best_ld < 520.0:
			goals.push_back([best_lp, XixiBotConfig.ARB_LOOT_REWARD, 0.0, 240.0])

	return goals


func _cost(
		d: Vector2, p0: Vector2, speed: float, body_r: float, bounds: Array,
		threats: Array, active_lasers: Array, goals: Array, caution: float,
		engage_dist: float, nearest_enemy_pos: Vector2, nearest_enemy_d: float,
		max_range: float, has_target_in_range: bool,
		can_attack_moving: bool, has_stand_bonus: bool, has_moving_bonus: bool,
		is_flee: bool, is_bull_rush: bool, escaping: bool, pin_tangent: Vector2,
		turret_count: int, turret_anchor: Dictionary, profile
	) -> float:
	var horizon: float = XixiBotConfig.ARB_HORIZON
	var min_x: float = float(bounds[0])
	var min_y: float = float(bounds[1])
	var max_x: float = float(bounds[2])
	var max_y: float = float(bounds[3])

	# Real wall-slide clamping -> effective velocity v_eff.
	var p_end: Vector2 = p0 + d * (speed * horizon)
	p_end.x = clamp(p_end.x, min_x + body_r, max_x - body_r)
	p_end.y = clamp(p_end.y, min_y + body_r, max_y - body_r)
	var v_eff: Vector2 = (p_end - p0) / horizon

	var total: float = 0.0
	var room: float = XixiBotConfig.ARB_ROOM_CAP
	var enc_sum: Vector2 = Vector2.ZERO
	var enc_w: float = 0.0
	var enclose_sq: float = XixiBotConfig.ARB_ENCLOSE_RADIUS * XixiBotConfig.ARB_ENCLOSE_RADIUS
	var scan_sq: float = max(enclose_sq, XixiBotConfig.ARB_ROOM_CAP * XixiBotConfig.ARB_ROOM_CAP)

	for th in threats:
		var t_pos: Vector2 = th[0]
		var t_vel: Vector2 = th[1]
		var t_rad: float = float(th[2])
		var t_soft_sq: float = float(th[3])
		var t_start: float = float(th[4])
		var t_end: float = float(th[5])
		var t_coef: float = float(th[6])
		var is_mark: bool = bool(th[7])

		var span: float = t_end - t_start
		if span > 0.0:
			var w: Vector2 = t_pos - (p0 + v_eff * t_start)
			var rel: Vector2 = t_vel - v_eff
			var denom: float = rel.length_squared()
			var t_hit: float = clamp(-w.dot(rel) / denom, 0.0, span) if denom > 0.000001 else 0.0
			var miss: Vector2 = w + rel * t_hit
			var d2: float = miss.length_squared()
			if d2 < t_soft_sq:
				var hit: float = _taper(sqrt(d2), t_rad)
				if hit > 0.0:
					var when_t: float = t_start + t_hit
					var discount: float = max(1.0 - XixiBotConfig.ARB_TIME_DISCOUNT * when_t / horizon, XixiBotConfig.ARB_MIN_DISCOUNT)
					total += t_coef * hit * discount

		if is_mark:
			continue
		# Time-align future position to t = horizon (fixes slow-bullet 2.4s vs 0.8s mismatch).
		if t_start >= horizon or t_end <= 0.0:
			continue
		var t_horizon_span: float = max(min(horizon, t_end) - t_start, 0.0)
		var p_future: Vector2 = t_pos + t_vel * t_horizon_span
		var off: Vector2 = p_future - p_end
		var off_sq: float = off.length_squared()
		if off_sq < scan_sq:
			var dist: float = sqrt(off_sq)
			var edge: float = dist - t_rad
			if edge < room:
				room = edge
			if off_sq < enclose_sq and dist > 1.0:
				enc_sum += off / dist
				enc_w += 1.0

	# Active laser beams (sample start / mid / end along effective trajectory).
	if not active_lasers.empty():
		var laser_w: float = XixiBotConfig.LASER_DANGER_WIDTH * caution
		var p_mid: Vector2 = p0 + v_eff * (horizon * 0.5)
		for l in active_lasers:
			var lo: Vector2 = l[0]
			var ln: Vector2 = l[1]
			var lcoef: float = float(l[2])
			var d0: float = _point_to_ray_dist(p0, lo, ln)
			var d1: float = _point_to_ray_dist(p_mid, lo, ln)
			var d2l: float = _point_to_ray_dist(p_end, lo, ln)
			var min_ld: float = min(d0, min(d1, d2l))
			if min_ld < laser_w:
				total += lcoef * (1.0 - min_ld / laser_w)

	# Room & encirclement shaping (naturally finds weakest gap under surround).
	if room < XixiBotConfig.ARB_ROOM_CAP:
		var room_mult: float = 0.35 if is_bull_rush else 1.0
		total += XixiBotConfig.ARB_W_ROOM * room_mult * (1.0 - max(room, 0.0) / XixiBotConfig.ARB_ROOM_CAP)
	if enc_w >= 3.0:
		var mean_len: float = enc_sum.length() / enc_w
		total += XixiBotConfig.ARB_W_ENCLOSE * (1.0 - mean_len)

	# Per-axis wall proximity (corners cost double).
	var wx: float = min(p_end.x - min_x, max_x - p_end.x)
	var wy: float = min(p_end.y - min_y, max_y - p_end.y)
	var wall_cap: float = XixiBotConfig.ARB_WALL_CAP
	if wx < wall_cap:
		var tx: float = 1.0 - max(wx, 0.0) / wall_cap
		total += XixiBotConfig.ARB_W_WALL * 0.5 * tx * tx
	if wy < wall_cap:
		var ty: float = 1.0 - max(wy, 0.0) / wall_cap
		total += XixiBotConfig.ARB_W_WALL * 0.5 * ty * ty

	# Combat positioning reward (keep enemies inside ideal weapon engage distance).
	if nearest_enemy_d < INF and not escaping:
		var end_ed: float = (nearest_enemy_pos - p_end).length()
		if is_bull_rush:
			total -= XixiBotConfig.ARB_W_DPS * 1.2 / (1.0 + end_ed / 260.0)
		elif not is_flee:
			var pursue: bool = profile == null or bool(profile.pursue_enemies)
			if pursue or end_ed < max_range:
				var diff_e: float = abs(end_ed - engage_dist)
				total -= XixiBotConfig.ARB_W_DPS * (1.0 / (1.0 + diff_e / 220.0))

	# Turret-anchor pull for engineer-style builds (>= 2 turrets on field).
	if not escaping and not is_flee and turret_count >= 2 and not turret_anchor.empty():
		var ta: Vector2 = Vector2(float(turret_anchor.get("x", 0.0)), float(turret_anchor.get("y", 0.0)))
		var td_a: float = (p_end - ta).length()
		if td_a > XixiBotConfig.ARB_TURRET_LEASH:
			total += XixiBotConfig.ARB_W_TURRET_ANCHOR * min((td_a - XixiBotConfig.ARB_TURRET_LEASH) / 260.0, 2.0)

	# Goals: loot aliens, evo-route fruits, crates, fruits, trees, loot.
	var goal_mult: float = 0.25 if escaping else 1.0
	for g in goals:
		var gpos: Vector2 = g[0]
		var gval: float = float(g[1]) * goal_mult
		var gstop: float = float(g[2])
		var gscale: float = float(g[3])
		var gd: float = max((gpos - p_end).length() - gstop, 0.0)
		total -= gval / (1.0 + gd / gscale)

	# Pin-escape bonus: reward sliding tangentially along the nearest wall.
	if escaping and d != Vector2.ZERO and pin_tangent.length_squared() > 0.25:
		total -= XixiBotConfig.ARB_W_PIN_TANGENT * abs(d.dot(pin_tangent))

	# Stand-still vs moving buff handling.
	if d == Vector2.ZERO:
		if escaping:
			total += XixiBotConfig.ARB_W_PIN_TANGENT
		elif not can_attack_moving and has_target_in_range:
			total -= XixiBotConfig.ARB_SOLDIER_STAND_BONUS
		elif has_stand_bonus and not has_moving_bonus and has_target_in_range:
			total -= XixiBotConfig.ARB_STAND_BONUS
		elif has_moving_bonus:
			total += XixiBotConfig.ARB_NEVER_STILL_COST
	else:
		# Hysteresis & anti-reversal (zero latency replacement for low-pass smoothing).
		if _prev_move.length_squared() > 0.25:
			var align: float = d.dot(_prev_move)
			total -= XixiBotConfig.ARB_W_HYST * align
			if align < -0.5:
				total += XixiBotConfig.ARB_W_REVERSE * (-align - 0.5)

	return total


func _taper(dist: float, radii: float) -> float:
	if dist <= radii:
		return 1.0
	var soft: float = radii * XixiBotConfig.ARB_HIT_MARGIN
	if dist >= soft:
		return 0.0
	return (soft - dist) / max(soft - radii, 1.0)


func _engage_distance(profile, hp_ratio: float, min_r: float, max_r: float) -> float:
	var scale: float = float(profile.engage_scale) if profile != null else 1.0
	if profile != null and profile.fixed_engage_distance != null:
		return float(profile.fixed_engage_distance) * scale
	var aggressive: float = max(min_r * 0.85, XixiBotConfig.MIN_ENGAGE_DISTANCE)
	var safe: float = max(max_r * 0.92, XixiBotConfig.SAFE_FALLBACK_DISTANCE)
	var span: float = XixiBotConfig.ENGAGE_HP_HIGH - XixiBotConfig.ENGAGE_HP_LOW
	var t: float = clamp((hp_ratio - XixiBotConfig.ENGAGE_HP_LOW) / span, 0.0, 1.0) if span > 0.0 else 1.0
	return (aggressive * t + safe * (1.0 - t)) * scale


func _arena_bounds(arena: Dictionary) -> Array:
	if arena.has("min_x") and arena.has("max_x") and arena.has("min_y") and arena.has("max_y"):
		return [float(arena["min_x"]), float(arena["min_y"]), float(arena["max_x"]), float(arena["max_y"])]
	return [0.0, 0.0, float(arena.get("width", 2048.0)), float(arena.get("height", 1536.0))]


func _point_to_ray_dist(pt: Vector2, origin: Vector2, dir: Vector2) -> float:
	var rel: Vector2 = pt - origin
	var proj: float = max(0.0, rel.dot(dir))
	return (rel - dir * proj).length()


func _enemy_velocity(pos: Vector2, obj: Dictionary, speed_scale: float = 1.0) -> Vector2:
	var real_v: Vector2 = Vector2(float(obj.get("vx", 0.0)), float(obj.get("vy", 0.0)))
	if real_v.length_squared() > 100.0:
		return real_v
	var speed: float = float(obj.get("speed", 0.0)) * speed_scale
	if speed <= 0.0:
		return Vector2.ZERO
	var e_pos: Vector2 = Vector2(float(obj.get("x", 0.0)), float(obj.get("y", 0.0)))
	var toward: Vector2 = pos - e_pos
	var d: float = toward.length()
	if d < 1.0:
		return Vector2.ZERO
	return (toward / d) * speed


func _update_pin(p0: Vector2, speed: float, wall_edge: float) -> bool:
	_pin_hist.push_back(p0)
	var win: int = XixiBotConfig.ARB_PIN_WINDOW
	if _pin_hist.size() > win:
		_pin_hist.pop_front()
	if _pin_hist.size() < win:
		return false
	var oldest: Vector2 = _pin_hist[0]
	var net_move: float = (p0 - oldest).length()
	var stuck: bool = wall_edge < 150.0 and net_move < speed * 0.12
	if stuck:
		_pin_frames = 18
	elif _pin_frames > 0:
		_pin_frames -= 1
	return _pin_frames > 0


func _wall_escape_tangent(p0: Vector2, bounds: Array) -> Vector2:
	var dl: float = p0.x - float(bounds[0])
	var dr: float = float(bounds[2]) - p0.x
	var dt: float = p0.y - float(bounds[1])
	var db: float = float(bounds[3]) - p0.y
	var min_x_d: float = min(dl, dr)
	var min_y_d: float = min(dt, db)
	if min_x_d <= min_y_d:
		return Vector2(0.0, 1.0)
	return Vector2(1.0, 0.0)


func _nearest_enemy_surface_dist(pt: Vector2, enemies: Array, bosses: Array) -> float:
	var min_d: float = INF
	for e in enemies:
		var ep: Vector2 = Vector2(float(e.get("x", 0.0)), float(e.get("y", 0.0)))
		var ed: float = max((ep - pt).length() - float(e.get("r", 22.0)), 0.0)
		if ed < min_d:
			min_d = ed
	for b in bosses:
		var bp: Vector2 = Vector2(float(b.get("x", 0.0)), float(b.get("y", 0.0)))
		var bd: float = max((bp - pt).length() - float(b.get("r", 48.0)), 0.0)
		if bd < min_d:
			min_d = bd
	return min_d
