extends Reference
class_name XixiBotArbiter

# Unified Expected-HP Arbiter (v0.4.0 — Zero-Stutter Scalar 2-Stage).
# Key upgrades over v0.3.0:
#   1. Flat scalar float inner loops + threat capping (top 20 urgent threats,
#      top 16 room threats precomputed once/frame) -> >15x faster in crowded waves.
#   2. Precomputed trig tables + leg-1-only Stage-1 screen (25 cands) +
#      angularly diverse top-5 Stage-2 relative pivot fan (6 pivots) with
#      branch-and-bound early skip + 2-round bisection (5.6 deg precision).
#   3. Corner-aware open-space geometry (wall-aware room + corner penalty +
#      inward center pull + corner-escaping pin tangent) and homing terminal
#      clamping (eliminates phantom open room behind chasers).
#   4. Tree commitment inside weapon range until damaged, safe mob HP-trade,
#      stronger low-HP fruit pickup, and post-tree drop linger.

const XixiBotConfig = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/config.gd")

var _prev_move: Vector2 = Vector2.ZERO
var _pin_hist: Array = []
var _pin_frames: int = 0

# Precomputed candidate & pivot tables (zero per-frame sin/cos).
var _cands_x: Array = []
var _cands_y: Array = []
var _cands_is_micro: Array = []
var _cand_count: int = 0
var _pivot_cos: Array = []
var _pivot_sin: Array = []
var _pivot_is_zero: Array = []
var _pivot_count: int = 0
var _fallback_s2_x: Array = []
var _fallback_s2_y: Array = []
var _init_n_dirs: int = 0
var _init_n_micro: int = 0
var _init_micro_spd: float = 0.0

# Scratch flat arrays reused every frame to avoid GC churn.
var _tx: Array = []
var _ty: Array = []
var _tvx: Array = []
var _tvy: Array = []
var _ttr: Array = []
var _tsr: Array = []
var _tsr2: Array = []
var _tts: Array = []
var _tte: Array = []
var _tcoef: Array = []
var _tmark: Array = []
var _thoming: Array = []
var _tspd: Array = []
var _tcount: int = 0

var _rx: Array = []
var _ry: Array = []
var _rtr: Array = []
var _rcount: int = 0
var _oct_press: Array = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]

var _gx: Array = []
var _gy: Array = []
var _gv: Array = []
var _gs: Array = []
var _gsc: Array = []
var _gcount: int = 0

var _lx: Array = []
var _ly: Array = []
var _ldx: Array = []
var _ldy: Array = []
var _lcoef: Array = []
var _lcount: int = 0

var _s1_key: Array = []
var _s1_c1: Array = []
var _s1_dx: Array = []
var _s1_dy: Array = []
var _s1_p1x: Array = []
var _s1_p1y: Array = []
var _s1_micro: Array = []
var _s1_order: Array = []


func _init() -> void:
	_rebuild_tables()


func _rebuild_tables() -> void:
	var n_dirs: int = int(XixiBotConfig.ARB_DIRS)
	var n_micro: int = int(XixiBotConfig.ARB_MICRO_DIRS)
	var micro_spd: float = float(XixiBotConfig.ARB_MICRO_SPEED)
	_init_n_dirs = n_dirs
	_init_n_micro = n_micro
	_init_micro_spd = micro_spd
	_cands_x.clear()
	_cands_y.clear()
	_cands_is_micro.clear()
	for k in range(n_dirs):
		var ang: float = (TAU * float(k)) / float(n_dirs)
		_cands_x.push_back(cos(ang))
		_cands_y.push_back(sin(ang))
		_cands_is_micro.push_back(false)
	for k in range(n_micro):
		var mang: float = (TAU * float(k)) / float(n_micro)
		_cands_x.push_back(cos(mang) * micro_spd)
		_cands_y.push_back(sin(mang) * micro_spd)
		_cands_is_micro.push_back(true)
	_cands_x.push_back(0.0)
	_cands_y.push_back(0.0)
	_cands_is_micro.push_back(true)
	_cand_count = _cands_x.size()

	# Stage-2 d1-relative pivots: 0, +55, -55, +110, -110 deg + ZERO.
	_pivot_cos.clear()
	_pivot_sin.clear()
	_pivot_is_zero.clear()
	var pang_list: Array = [0.0, 0.95993, -0.95993, 1.91986, -1.91986]
	for pa in pang_list:
		var paf: float = float(pa)
		_pivot_cos.push_back(cos(paf))
		_pivot_sin.push_back(sin(paf))
		_pivot_is_zero.push_back(false)
	_pivot_cos.push_back(0.0)
	_pivot_sin.push_back(0.0)
	_pivot_is_zero.push_back(true)
	_pivot_count = _pivot_cos.size()

	# Fallback cardinal+diagonal directions when d1 == ZERO.
	_fallback_s2_x.clear()
	_fallback_s2_y.clear()
	for k in range(6):
		var fa: float = (TAU * float(k)) / 6.0
		_fallback_s2_x.push_back(cos(fa))
		_fallback_s2_y.push_back(sin(fa))


func compute_movement(state: Dictionary, profile) -> Vector2:
	var player: Dictionary = state.get("player", {})
	if player.empty():
		return Vector2.ZERO
	var p0x: float = float(player.get("x", 0.0))
	var p0y: float = float(player.get("y", 0.0))
	var speed: float = max(float(player.get("speed", 350.0)), 60.0)
	var hp: float = max(float(player.get("hp", 1.0)), 1.0)
	var max_hp: float = max(float(player.get("max_hp", 1.0)), 1.0)
	var hp_ratio: float = clamp(hp / max_hp, 0.0, 1.0)
	var body_r: float = max(float(player.get("r", XixiBotConfig.ARB_PLAYER_RADIUS)), 12.0)
	var mitigation: float = clamp(float(player.get("mitigation", 1.0)), 0.1, 2.0)
	var caution: float = clamp(float(profile.dodge_caution), 0.7, 2.0) if profile != null else 1.0

	var arena: Dictionary = state.get("arena", {"width": 2048.0, "height": 1536.0})
	var min_x: float = 0.0
	var min_y: float = 0.0
	var max_x: float = float(arena.get("width", 2048.0))
	var max_y: float = float(arena.get("height", 1536.0))
	if arena.has("min_x") and arena.has("max_x") and arena.has("min_y") and arena.has("max_y"):
		min_x = float(arena["min_x"])
		min_y = float(arena["min_y"])
		max_x = float(arena["max_x"])
		max_y = float(arena["max_y"])
	var cx_arena: float = (min_x + max_x) * 0.5
	var cy_arena: float = (min_y + max_y) * 0.5
	var half_w: float = max((max_x - min_x) * 0.5, 1.0)
	var half_h: float = max((max_y - min_y) * 0.5, 1.0)
	var cmin_x: float = min_x + body_r
	var cmin_y: float = min_y + body_r
	var cmax_x: float = max_x - body_r
	var cmax_y: float = max_y - body_r

	var wall_edge: float = min(min(p0x - min_x, max_x - p0x), min(p0y - min_y, max_y - p0y))
	var escaping: bool = _update_pin(p0x, p0y, speed, wall_edge)
	var pin_tx: float = 0.0
	var pin_ty: float = 0.0
	if escaping:
		var pt: Vector2 = _wall_escape_tangent(p0x, p0y, min_x, min_y, max_x, max_y)
		pin_tx = pt.x
		pin_ty = pt.y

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
	var recent_tree_drops: Array = state.get("recent_tree_drops", [])
	var evo_targets: Array = state.get("evo_targets", [])
	var priority_targets: Array = state.get("priority_targets", [])
	var guard_eggs: Array = state.get("guard_eggs", [])
	var sustain_zones: Array = state.get("sustain_zones", [])
	var turret_count: int = int(state.get("turret_count", 0))
	var turret_anchor: Dictionary = state.get("turret_anchor", {})
	var wave_time_left: float = float(state.get("wave_time_left", 99.0))
	var aggression: float = clamp(float(state.get("aggression", 0.0)), 0.0, 1.0)
	var stand_value: float = float(state.get("stand_value", 0.0))
	var gold_on_stand: bool = bool(state.get("gold_on_stand", false))
	var full_hp_fruit_benefit: bool = bool(state.get("full_hp_fruit_benefit", false))
	var has_hungry_dino: bool = bool(state.get("has_hungry_dino", false))

	var can_attack_moving: bool = bool(state.get("can_attack_while_moving", true))
	var has_stand_bonus: bool = bool(state.get("has_stand_bonus", false)) or stand_value > 0.0
	var has_moving_bonus: bool = bool(state.get("has_moving_bonus", false))
	var eff_stand_bonus: float = XixiBotConfig.ARB_STAND_BONUS * max(stand_value, 1.0 if bool(state.get("has_stand_bonus", false)) else 0.0)
	var is_flee: bool = profile != null and bool(profile.flee_mode)
	var is_bull_rush: bool = profile != null and bool(profile.bull_mode) and hp_ratio >= XixiBotConfig.BULL_ATTACK_HP_RATIO

	var rush_factor: float = 0.0
	var rush_start: float = XixiBotConfig.ARB_WAVE_RUSH_START
	if wave_time_left > 0.0 and wave_time_left < rush_start:
		rush_factor = clamp((rush_start - wave_time_left) / max(rush_start, 0.1), 0.0, 1.0)
	var straight_rush: bool = (wave_time_left > 0.0 and wave_time_left <= XixiBotConfig.ARB_WAVE_RUSH_STRAIGHT)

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

	var base_engage_dist: float = _engage_distance(profile, hp_ratio, min_range, max_range)
	var aggr_engage_target: float = max(min_range * 0.66, 90.0)
	var engage_dist: float = base_engage_dist + (aggr_engage_target - base_engage_dist) * (aggression * 0.75)
	var has_target_in_range: bool = false
	var ne_x: float = 0.0
	var ne_y: float = 0.0
	var ne_d: float = 1e30
	var near_crowd: int = 0
	for e in enemies:
		var ex: float = float(e.get("x", 0.0))
		var ey: float = float(e.get("y", 0.0))
		var d2_e: float = (ex - p0x) * (ex - p0x) + (ey - p0y) * (ey - p0y)
		if d2_e < 67600.0:
			near_crowd += 1
		var ed: float = sqrt(d2_e) - float(e.get("r", 22.0))
		if ed < ne_d:
			ne_d = ed
			ne_x = ex
			ne_y = ey
		if ed <= max_range:
			has_target_in_range = true
	for b in bosses:
		var bx: float = float(b.get("x", 0.0))
		var by: float = float(b.get("y", 0.0))
		var bd: float = sqrt((bx - p0x) * (bx - p0x) + (by - p0y) * (by - p0y)) - float(b.get("r", 48.0))
		if bd < ne_d:
			ne_d = bd
			ne_x = bx
			ne_y = by
		if bd <= max_range:
			has_target_in_range = true

	# Lock (ne_x, ne_y) onto an enemy threatening a friendly DinoEgg, or a nearby priority target.
	var locked_egg_attacker: bool = false
	if not guard_eggs.empty() and not enemies.empty():
		var best_att_d2: float = 78400.0
		for ge in guard_eggs:
			var gex: float = float(ge.get("x", 0.0))
			var gey: float = float(ge.get("y", 0.0))
			for en_g in enemies:
				var enx: float = float(en_g.get("x", 0.0))
				var eny: float = float(en_g.get("y", 0.0))
				var gad2: float = (enx - gex) * (enx - gex) + (eny - gey) * (eny - gey)
				if gad2 < best_att_d2:
					best_att_d2 = gad2
					ne_x = enx
					ne_y = eny
					ne_d = sqrt((enx - p0x) * (enx - p0x) + (eny - p0y) * (eny - p0y))
					locked_egg_attacker = true
	if not locked_egg_attacker and not priority_targets.empty():
		var best_pt_d2: float = 313600.0
		for pt_t in priority_targets:
			var ptx: float = float(pt_t.get("x", 0.0))
			var pty: float = float(pt_t.get("y", 0.0))
			var ptd2: float = (ptx - p0x) * (ptx - p0x) + (pty - p0y) * (pty - p0y)
			if ptd2 < best_pt_d2:
				best_pt_d2 = ptd2
				ne_x = ptx
				ne_y = pty
				ne_d = sqrt(ptd2)

	var has_ne: bool = ne_d < 1e29

	# Goals (packed into flat arrays).
	var goal_flags: int = _prepare_goals(
		p0x, p0y, hp_ratio, min_range, weapons, profile, enemies, bosses,
		loot, loot_aliens, consumables, trees, recent_tree_drops,
		evo_targets, priority_targets, guard_eggs, sustain_zones,
		is_flee, rush_factor, near_crowd, aggression, wave_time_left,
		full_hp_fruit_benefit, has_hungry_dino, gold_on_stand
	)
	var tree_trade_active: bool = (goal_flags & 1) != 0
	var has_high_goal: bool = (goal_flags & 2) != 0
	var close_pickup_lock: bool = (goal_flags & 4) != 0
	var has_urgent_rush_goal: bool = straight_rush and has_high_goal and hp_ratio >= XixiBotConfig.ARB_TREE_TRADE_HP_MIN
	var mob_trade_mult: float = XixiBotConfig.ARB_TREE_TRADE_MULT if (tree_trade_active or has_urgent_rush_goal) else 1.0

	var funnel_w: float = XixiBotConfig.ARB_PICKUP_FUNNEL_W
	var funnel_scale: float = XixiBotConfig.ARB_PICKUP_FUNNEL_SCALE
	var max_goal_bonus: float = 0.0
	for gi in range(_gcount):
		var g_extra: float = funnel_w if (float(_gs[gi]) <= 5.0 and float(_gv[gi]) >= 6.0 and near_crowd <= 3) else 0.0
		max_goal_bonus += float(_gv[gi]) * (1.0 + g_extra)
	max_goal_bonus += XixiBotConfig.ARB_W_DPS * (1.2 + XixiBotConfig.ARB_AGGR_DPS_BOOST) + max(XixiBotConfig.ARB_SOLDIER_STAND_BONUS, eff_stand_bonus) + XixiBotConfig.ARB_W_HYST + 2.0

	# Pack capped flat threat arrays & precomputed room threats.
	var horizon: float = XixiBotConfig.ARB_HORIZON
	var t1: float = min(XixiBotConfig.ARB_STAGE1_T, horizon * 0.5)
	var t2_dt: float = max(horizon - t1, 0.001)
	_prepare_threats(
		p0x, p0y, speed, body_r, hp, mitigation, caution, horizon,
		enemies, bosses, dashes, projectiles, aoes, hazards,
		is_bull_rush, is_flee, mob_trade_mult
	)

	# Pack nearby active lasers.
	_lx.clear()
	_ly.clear()
	_ldx.clear()
	_ldy.clear()
	_lcoef.clear()
	_lcount = 0
	var laser_w: float = XixiBotConfig.LASER_DANGER_WIDTH * caution
	var max_laser_d: float = speed * horizon + laser_w + 120.0
	for l in lasers:
		var lox: float = float(l.get("x", 0.0))
		var loy: float = float(l.get("y", 0.0))
		var ldx: float = float(l.get("dx", 1.0))
		var ldy: float = float(l.get("dy", 0.0))
		var lmag2: float = ldx * ldx + ldy * ldy
		if lmag2 < 0.01:
			continue
		var inv_l: float = 1.0 / sqrt(lmag2)
		var lnx: float = ldx * inv_l
		var lny: float = ldy * inv_l
		if _ray_dist(p0x, p0y, lox, loy, lnx, lny) <= max_laser_d:
			var ldmg: float = max(float(l.get("dmg", 16.0)), 1.0)
			_lx.push_back(lox)
			_ly.push_back(loy)
			_ldx.push_back(lnx)
			_ldy.push_back(lny)
			_lcoef.push_back(ldmg * mitigation * _lethality_mult(ldmg, hp, mitigation) * XixiBotConfig.ARB_W_LASER)
			_lcount += 1

	var pmx: float = _prev_move.x
	var pmy: float = _prev_move.y
	var pmag2: float = pmx * pmx + pmy * pmy
	var pmag: float = sqrt(pmag2) if pmag2 > 0.02 else 0.0
	var prev_risk: float = 0.0
	if pmag > 0.14:
		var ppx: float = clamp(p0x + pmx * speed * t1, cmin_x, cmax_x)
		var ppy: float = clamp(p0y + pmy * speed * t1, cmin_y, cmax_y)
		prev_risk = _eval_seg_risk(p0x, p0y, (ppx - p0x) / t1, (ppy - p0y) / t1, 0.0, t1, laser_w)

	var rush_relax: float = 0.45 if straight_rush else 1.0
	var wall_cap: float = XixiBotConfig.ARB_WALL_CAP
	var w_wall: float = XixiBotConfig.ARB_W_WALL * rush_relax
	var w_corner: float = XixiBotConfig.ARB_W_CORNER * rush_relax
	var w_center: float = XixiBotConfig.ARB_W_CENTER * rush_relax * (0.45 if (close_pickup_lock and near_crowd <= 2) else 1.0)
	var goal_mult: float = 0.25 if escaping else 1.0
	var has_turret_anchor: bool = (not escaping and not is_flee and turret_count >= 2 and not turret_anchor.empty())
	var ta_x: float = float(turret_anchor.get("x", 0.0)) if has_turret_anchor else 0.0
	var ta_y: float = float(turret_anchor.get("y", 0.0)) if has_turret_anchor else 0.0
	var w_crowd_oct: float = XixiBotConfig.ARB_W_CROWD_OCT * (0.35 if is_bull_rush else rush_relax)
	var aggr_relax: float = 1.0 - XixiBotConfig.ARB_AGGR_ROOM_RELAX * aggression
	var dps_scale: float = (1.0 + XixiBotConfig.ARB_AGGR_DPS_BOOST * aggression)
	if has_target_in_range:
		dps_scale /= (1.0 + 0.45 * float(max(near_crowd - 2, 0)))
	if close_pickup_lock and near_crowd <= 3:
		dps_scale *= 0.22

	# Stage 1: Evaluate leg 1 ONLY across all candidates + cheap heuristic key.
	_s1_key.clear()
	_s1_c1.clear()
	_s1_dx.clear()
	_s1_dy.clear()
	_s1_p1x.clear()
	_s1_p1y.clear()
	_s1_micro.clear()
	_s1_order.clear()
	var min_s1_risk: float = 1e30
	var inv_t1: float = 1.0 / max(t1, 0.001)
	var wall_room_scale: float = XixiBotConfig.ARB_WALL_ROOM_SCALE
	var w_room: float = XixiBotConfig.ARB_W_ROOM * (0.35 if is_bull_rush else (rush_relax * aggr_relax))
	var room_cap: float = XixiBotConfig.ARB_ROOM_CAP
	var w_enclose: float = XixiBotConfig.ARB_W_ENCLOSE * rush_relax * aggr_relax
	var enc_r2: float = XixiBotConfig.ARB_ENCLOSE_RADIUS * XixiBotConfig.ARB_ENCLOSE_RADIUS
	var scan_r2: float = max(enc_r2, room_cap * room_cap)

	for ci in range(_cand_count):
		var dx: float = float(_cands_x[ci])
		var dy: float = float(_cands_y[ci])
		var is_mic: bool = bool(_cands_is_micro[ci])
		var p1x: float = clamp(p0x + dx * speed * t1, cmin_x, cmax_x)
		var p1y: float = clamp(p0y + dy * speed * t1, cmin_y, cmax_y)
		var c1: float = _eval_seg_risk(p0x, p0y, (p1x - p0x) * inv_t1, (p1y - p0y) * inv_t1, 0.0, t1, laser_w)
		if c1 < min_s1_risk:
			min_s1_risk = c1

		# Super-cheap Stage-1 heuristic (wall + corner + nearest goal pull).
		var h: float = c1
		var wx1: float = min(p1x - min_x, max_x - p1x)
		var wy1: float = min(p1y - min_y, max_y - p1y)
		if wx1 < wall_cap:
			var ttx: float = 1.0 - max(wx1, 0.0) / wall_cap
			h += w_wall * 0.25 * ttx * ttx
		if wy1 < wall_cap:
			var tty: float = 1.0 - max(wy1, 0.0) / wall_cap
			h += w_wall * 0.25 * tty * tty
		if wx1 < wall_cap and wy1 < wall_cap:
			var cfx: float = 1.0 - max(wx1, 0.0) / wall_cap
			var cfy: float = 1.0 - max(wy1, 0.0) / wall_cap
			h += w_corner * 0.25 * cfx * cfy
		var mdx1 = p1x - p0x
		var mdy1 = p1y - p0y
		if mdx1 * mdx1 + mdy1 * mdy1 > 64.0:
			h += w_crowd_oct * 0.65 * _oct_press[_fast_octant(mdx1, mdy1)]
		# Fast O(8) Stage-1 lookahead room check prevents picking blind alleys into mob clusters.
		var plx: float = clamp(p0x + dx * speed * (horizon * 0.72), cmin_x, cmax_x)
		var ply: float = clamp(p0y + dy * speed * (horizon * 0.72), cmin_y, cmax_y)
		var s1_we: float = min(min(plx - min_x, max_x - plx), min(ply - min_y, max_y - ply)) * wall_room_scale
		var s1_room: float = min(room_cap, max(s1_we, 0.0))
		if has_turret_anchor:
			var tdx_s1 = p1x - ta_x
			var tdy_s1 = p1y - ta_y
			var td_s1 = sqrt(tdx_s1 * tdx_s1 + tdy_s1 * tdy_s1)
			if td_s1 > XixiBotConfig.ARB_TURRET_LEASH:
				h += XixiBotConfig.ARB_W_TURRET_ANCHOR * 0.65 * min((td_s1 - XixiBotConfig.ARB_TURRET_LEASH) / 260.0, 2.0)
		var rlim: int = 6 if _rcount > 6 else _rcount
		for ri in range(rlim):
			var rdx = _rx[ri] - plx
			var rdy = _ry[ri] - ply
			var redge = sqrt(rdx * rdx + rdy * rdy) - _rtr[ri]
			if redge < s1_room:
				s1_room = redge
		if s1_room < room_cap:
			var s1_rm_w: float = w_room * (0.20 if tree_trade_active else 0.50)
			h += s1_rm_w * (1.0 - max(s1_room, 0.0) / room_cap)
		if has_ne and not escaping and not is_flee and not close_pickup_lock and aggression > 0.01:
			var s1_edx: float = ne_x - p1x
			var s1_edy: float = ne_y - p1y
			var s1_ed: float = sqrt(s1_edx * s1_edx + s1_edy * s1_edy)
			var pursue_s1: bool = profile == null or bool(profile.pursue_enemies)
			if pursue_s1 or s1_ed < max_range:
				h -= XixiBotConfig.ARB_W_DPS * dps_scale * 0.42 * aggression / (1.0 + abs(s1_ed - engage_dist) / 220.0)
		for gi in range(_gcount):
			var gxi_s1: float = float(_gx[gi])
			var gyi_s1: float = float(_gy[gi])
			var gsi_s1: float = float(_gs[gi])
			var gvi_raw: float = float(_gv[gi])
			var dxg: float = gxi_s1 - p1x
			var dyg: float = gyi_s1 - p1y
			var gd: float = max(sqrt(dxg * dxg + dyg * dyg) - gsi_s1, 0.0)
			if gsi_s1 <= 35.0:
				var sd_s1: float = max(_seg_dist(gxi_s1, gyi_s1, p0x, p0y, p1x, p1y) - gsi_s1, 0.0)
				if sd_s1 < gd:
					gd = sd_s1
			if gsi_s1 <= 5.0 and gvi_raw >= 6.0 and near_crowd <= 3 and gd < 155.0:
				h -= gvi_raw * goal_mult * (0.35 / (1.0 + gd / float(_gsc[gi])) + 0.45 * funnel_w / (1.0 + gd / funnel_scale))
			else:
				h -= gvi_raw * goal_mult * (0.35 / (1.0 + gd / float(_gsc[gi])))
		if escaping and (dx * dx + dy * dy) > 0.01:
			var dm_e: float = sqrt(dx * dx + dy * dy)
			h -= XixiBotConfig.ARB_W_PIN_TANGENT * 0.5 * abs((dx / dm_e) * pin_tx + (dy / dm_e) * pin_ty)
		elif not escaping and (dx * dx + dy * dy) < 0.01:
			if not can_attack_moving and has_target_in_range:
				h -= XixiBotConfig.ARB_SOLDIER_STAND_BONUS * 0.8
			elif has_stand_bonus and not has_moving_bonus and (has_target_in_range or gold_on_stand):
				h -= eff_stand_bonus * 0.8

		_s1_key.push_back(h)
		_s1_c1.push_back(c1)
		_s1_dx.push_back(dx)
		_s1_dy.push_back(dy)
		_s1_p1x.push_back(p1x)
		_s1_p1y.push_back(p1y)
		_s1_micro.push_back(is_mic)
		_s1_order.push_back(ci)

	var danger_level: float = max(prev_risk, min_s1_risk)
	var hyst_mult: float = 1.0 / (1.0 + 3.0 * danger_level)

	# Selection of angularly diverse top-K Stage-1 survivors (insertion order indices).
	var top_k: int = int(min(XixiBotConfig.ARB_STAGE2_TOP, _cand_count))
	var chosen_idx: Array = []
	var used: Array = []
	for _u in range(_cand_count):
		used.push_back(false)

	# Pass 1: pick angularly diverse FULL-SPEED directions (dot < 0.82 ~ 35 deg) so micro-steps never starve gap escapes.
	for _slot in range(top_k):
		var best_ci: int = -1
		var best_k: float = 1e30
		for ci in range(_cand_count):
			if bool(used[ci]) or bool(_s1_micro[ci]):
				continue
			var kv: float = float(_s1_key[ci])
			if kv >= best_k:
				continue
			if not chosen_idx.empty():
				var cdx: float = float(_s1_dx[ci])
				var cdy: float = float(_s1_dy[ci])
				var cm2: float = cdx * cdx + cdy * cdy
				if cm2 > 0.01:
					var too_close: bool = false
					for prev_ci in chosen_idx:
						var pdx: float = float(_s1_dx[prev_ci])
						var pdy: float = float(_s1_dy[prev_ci])
						var pm2: float = pdx * pdx + pdy * pdy
						if pm2 > 0.01 and (cdx * pdx + cdy * pdy) > 0.91 * sqrt(cm2 * pm2):
							too_close = true
							break
					if too_close:
						continue
			best_k = kv
			best_ci = ci
		if best_ci < 0:
			break
		used[best_ci] = true
		chosen_idx.push_back(best_ci)

	# Pass 2: include the single best micro-step (nimble half-speed sidestep) when Stage-1 competitive.
	var best_micro_ci: int = -1
	var best_micro_k: float = 1e30
	var zero_ci: int = _cand_count - 1
	for ci in range(_cand_count - 1):
		if bool(_s1_micro[ci]) and float(_s1_key[ci]) < best_micro_k:
			best_micro_k = float(_s1_key[ci])
			best_micro_ci = ci
	if best_micro_ci >= 0 and not bool(used[best_micro_ci]) and float(_s1_c1[best_micro_ci]) <= min_s1_risk + 0.5:
		chosen_idx.push_back(best_micro_ci)
		used[best_micro_ci] = true

	# Pass 3: include ZERO only when stand bonus applies, escaping isn't active, or moving has risk.
	var want_zero: bool = (not can_attack_moving and has_target_in_range) or (has_stand_bonus and not has_moving_bonus and (has_target_in_range or gold_on_stand)) or (min_s1_risk > 0.0)
	if want_zero and not used[zero_ci] and _s1_c1[zero_ci] <= min_s1_risk + 0.5:
		chosen_idx.push_back(zero_ci)
		used[zero_ci] = true

	# Stage 2: d1-relative pivot fan with branch-and-bound pruning.
	var best_dir_x: float = 0.0
	var best_dir_y: float = 0.0
	var best_d2_x: float = 0.0
	var best_d2_y: float = 0.0
	var best_cost: float = 1e30
	var inv_t2: float = 1.0 / t2_dt

	for ci in chosen_idx:
		var d1x: float = float(_s1_dx[ci])
		var d1y: float = float(_s1_dy[ci])
		var p1x: float = float(_s1_p1x[ci])
		var p1y: float = float(_s1_p1y[ci])
		var c1: float = float(_s1_c1[ci])
		var d1m2: float = d1x * d1x + d1y * d1y
		var is_d1_zero: bool = d1m2 < 0.01
		var u1x: float = 1.0
		var u1y: float = 0.0
		if not is_d1_zero:
			var inv_d1: float = 1.0 / sqrt(d1m2)
			u1x = d1x * inv_d1
			u1y = d1y * inv_d1

		# Precompute d1-independent terminal terms (hyst + pin + stand/moving bonus).
		var d1_bonus: float = 0.0
		if escaping and not is_d1_zero:
			d1_bonus -= XixiBotConfig.ARB_W_PIN_TANGENT * abs(u1x * pin_tx + u1y * pin_ty)
		if is_d1_zero:
			if escaping:
				d1_bonus += XixiBotConfig.ARB_W_PIN_TANGENT
			elif not can_attack_moving and has_target_in_range:
				d1_bonus -= XixiBotConfig.ARB_SOLDIER_STAND_BONUS
			elif has_stand_bonus and not has_moving_bonus and (has_target_in_range or gold_on_stand):
				d1_bonus -= eff_stand_bonus
			elif has_moving_bonus:
				d1_bonus += XixiBotConfig.ARB_NEVER_STILL_COST
		elif pmag > 0.14:
			var al: float = u1x * (pmx / pmag) + u1y * (pmy / pmag)
			d1_bonus -= XixiBotConfig.ARB_W_HYST * hyst_mult * al
			if al < -0.5:
				d1_bonus += XixiBotConfig.ARB_W_REVERSE * hyst_mult * (-al - 0.5)

		if is_d1_zero:
			# Check ZERO->ZERO first (only true full-horizon standstill earns stand bonus),
			# plus 6 spread escapes with a small procrastination cost so MPC acts immediately.
			var z_count: int = _fallback_s2_x.size() + 1
			for zi in range(z_count):
				var d2x: float = 0.0 if zi == 0 else float(_fallback_s2_x[zi - 1])
				var d2y: float = 0.0 if zi == 0 else float(_fallback_s2_y[zi - 1])
				var zb: float = 0.0
				if escaping:
					zb += XixiBotConfig.ARB_W_PIN_TANGENT
				elif zi == 0:
					if not can_attack_moving and has_target_in_range:
						zb -= XixiBotConfig.ARB_SOLDIER_STAND_BONUS
					elif has_stand_bonus and not has_moving_bonus and (has_target_in_range or gold_on_stand):
						zb -= eff_stand_bonus
					elif has_moving_bonus:
						zb += XixiBotConfig.ARB_NEVER_STILL_COST
				else:
					zb += 1.25
					if has_moving_bonus:
						zb += XixiBotConfig.ARB_NEVER_STILL_COST * 0.5
				var p2x: float = clamp(p1x + d2x * speed * t2_dt, cmin_x, cmax_x)
				var p2y: float = clamp(p1y + d2y * speed * t2_dt, cmin_y, cmax_y)
				var c2: float = _eval_seg_risk(p1x, p1y, (p2x - p1x) * inv_t2, (p2y - p1y) * inv_t2, t1, horizon, laser_w)
				if c1 + c2 + zb - max_goal_bonus > best_cost:
					continue
				var term: float = _terminal_cost_scalar(
					p0x, p0y, p1x, p1y, p2x, p2y,
					min_x, min_y, max_x, max_y, cx_arena, cy_arena, half_w, half_h,
					wall_cap, w_wall, w_corner, w_center, wall_room_scale,
					w_room, room_cap, w_enclose, enc_r2, scan_r2, w_crowd_oct, dps_scale,
					has_ne, ne_x, ne_y, max_range, engage_dist,
					is_flee, is_bull_rush, escaping, goal_mult,
					has_turret_anchor, ta_x, ta_y, profile, near_crowd
				)
				var tot: float = c1 + c2 + zb + term
				if tot < best_cost:
					best_cost = tot
					best_dir_x = d1x
					best_dir_y = d1y
					best_d2_x = d2x
					best_d2_y = d2y
		else:
			for pi in range(_pivot_count):
				var d2x: float = 0.0
				var d2y: float = 0.0
				if not bool(_pivot_is_zero[pi]):
					var pcs: float = float(_pivot_cos[pi])
					var psn: float = float(_pivot_sin[pi])
					d2x = u1x * pcs - u1y * psn
					d2y = u1x * psn + u1y * pcs
				var p2x: float = clamp(p1x + d2x * speed * t2_dt, cmin_x, cmax_x)
				var p2y: float = clamp(p1y + d2y * speed * t2_dt, cmin_y, cmax_y)
				var c2: float = _eval_seg_risk(p1x, p1y, (p2x - p1x) * inv_t2, (p2y - p1y) * inv_t2, t1, horizon, laser_w)
				if c1 + c2 + d1_bonus - max_goal_bonus > best_cost:
					continue
				var term: float = _terminal_cost_scalar(
					p0x, p0y, p1x, p1y, p2x, p2y,
					min_x, min_y, max_x, max_y, cx_arena, cy_arena, half_w, half_h,
					wall_cap, w_wall, w_corner, w_center, wall_room_scale,
					w_room, room_cap, w_enclose, enc_r2, scan_r2, w_crowd_oct, dps_scale,
					has_ne, ne_x, ne_y, max_range, engage_dist,
					is_flee, is_bull_rush, escaping, goal_mult,
					has_turret_anchor, ta_x, ta_y, profile, near_crowd
				)
				var tot: float = c1 + c2 + d1_bonus + term
				if tot < best_cost:
					best_cost = tot
					best_dir_x = d1x
					best_dir_y = d1y
					best_d2_x = d2x
					best_d2_y = d2y

	# 2 rounds of fast bisection refinement around best non-zero heading.
	var bm2: float = best_dir_x * best_dir_x + best_dir_y * best_dir_y
	if bm2 > 0.01:
		var mag: float = sqrt(bm2)
		var base_n: int = _init_n_dirs if mag >= 0.8 else _init_n_micro
		var step: float = (TAU / float(max(base_n, 4))) * 0.5
		for _r in range(XixiBotConfig.ARB_REFINE_ROUNDS):
			var imp_dx: float = best_dir_x
			var imp_dy: float = best_dir_y
			var imp_d2x: float = best_d2_x
			var imp_d2y: float = best_d2_y
			var cs_s: float = cos(step)
			var sn_s: float = sin(step)
			for side in [1.0, -1.0]:
				var s_sn: float = sn_s * float(side)
				var rdx: float = best_dir_x * cs_s - best_dir_y * s_sn
				var rdy: float = best_dir_x * s_sn + best_dir_y * cs_s
				var p1x: float = clamp(p0x + rdx * speed * t1, cmin_x, cmax_x)
				var p1y: float = clamp(p0y + rdy * speed * t1, cmin_y, cmax_y)
				var c1r: float = _eval_seg_risk(p0x, p0y, (p1x - p0x) * inv_t1, (p1y - p0y) * inv_t1, 0.0, t1, laser_w)
				var inv_rm: float = 1.0 / max(sqrt(rdx * rdx + rdy * rdy), 0.001)
				var urx: float = rdx * inv_rm
				var ury: float = rdy * inv_rm
				var rd_bonus: float = 0.0
				if escaping:
					rd_bonus -= XixiBotConfig.ARB_W_PIN_TANGENT * abs(urx * pin_tx + ury * pin_ty)
				elif pmag > 0.14:
					var alr: float = urx * (pmx / pmag) + ury * (pmy / pmag)
					rd_bonus -= XixiBotConfig.ARB_W_HYST * hyst_mult * alr
					if alr < -0.5:
						rd_bonus += XixiBotConfig.ARB_W_REVERSE * hyst_mult * (-alr - 0.5)
				for oi in range(2):
					var od2x: float = urx if oi == 0 else best_d2_x
					var od2y: float = ury if oi == 0 else best_d2_y
					var p2x: float = clamp(p1x + od2x * speed * t2_dt, cmin_x, cmax_x)
					var p2y: float = clamp(p1y + od2y * speed * t2_dt, cmin_y, cmax_y)
					var c2r: float = _eval_seg_risk(p1x, p1y, (p2x - p1x) * inv_t2, (p2y - p1y) * inv_t2, t1, horizon, laser_w)
					if c1r + c2r + rd_bonus - max_goal_bonus > best_cost:
						continue
					var term_r: float = _terminal_cost_scalar(
						p0x, p0y, p1x, p1y, p2x, p2y,
						min_x, min_y, max_x, max_y, cx_arena, cy_arena, half_w, half_h,
						wall_cap, w_wall, w_corner, w_center, wall_room_scale,
						w_room, room_cap, w_enclose, enc_r2, scan_r2, w_crowd_oct, dps_scale,
						has_ne, ne_x, ne_y, max_range, engage_dist,
						is_flee, is_bull_rush, escaping, goal_mult,
						has_turret_anchor, ta_x, ta_y, profile, near_crowd
					)
					var tot_r: float = c1r + c2r + rd_bonus + term_r
					if tot_r < best_cost:
						best_cost = tot_r
						imp_dx = rdx
						imp_dy = rdy
						imp_d2x = od2x
						imp_d2y = od2y
			best_dir_x = imp_dx
			best_dir_y = imp_dy
			best_d2_x = imp_d2x
			best_d2_y = imp_d2y
			step *= 0.5

	var out: Vector2 = Vector2(best_dir_x, best_dir_y)
	_prev_move = out
	return out


func _lethality_mult(raw_dmg: float, hp: float, mitigation: float) -> float:
	var frac: float = clamp((raw_dmg * mitigation) / max(hp, 1.0), 0.0, 1.0)
	return 1.0 + XixiBotConfig.ARB_LETHALITY * frac


func _prepare_threats(
		p0x: float, p0y: float, speed: float, body_r: float, hp: float, mitigation: float, caution: float, horizon: float,
		enemies: Array, bosses: Array, dashes: Array, projectiles: Array, aoes: Array, hazards: Array,
		is_bull_rush: bool, is_flee: bool, mob_trade_mult: float
	) -> void:
	# Build candidate list with urgency score so we keep the top N most critical threats.
	var cands: Array = []
	var room_cands: Array = []
	var cull_b: float = speed * horizon + XixiBotConfig.ARB_ROOM_CAP + 210.0
	var cull_b2: float = cull_b * cull_b
	var hit_margin: float = XixiBotConfig.ARB_HIT_MARGIN
	var w_contact: float = XixiBotConfig.ARB_W_CONTACT
	var w_dash: float = XixiBotConfig.ARB_W_DASH
	var w_proj: float = XixiBotConfig.ARB_W_PROJ
	var w_aoe: float = XixiBotConfig.ARB_W_AOE
	var w_haz: float = XixiBotConfig.ARB_W_HAZARD
	for oi in range(8):
		_oct_press[oi] = 0.0

	var enemy_lists: Array = [[enemies, 1.0, 22.0, false], [bosses, 1.65, 48.0, true]]
	for el in enemy_lists:
		var list: Array = el[0]
		var weight: float = float(el[1])
		var def_r: float = float(el[2])
		var is_boss: bool = bool(el[3])
		for u in list:
			var ux: float = float(u.get("x", 0.0))
			var uy: float = float(u.get("y", 0.0))
			var dx: float = ux - p0x
			var dy: float = uy - p0y
			var d2: float = dx * dx + dy * dy
			if d2 > 313600.0 and d2 > cull_b2:
				continue
			var d: float = sqrt(d2)
			var ur: float = float(u.get("r", def_r))
			var surf_d: float = max(d - ur - body_r, 0.0)
			if d2 <= 313600.0:
				var oct: int = _fast_octant(dx, dy)
				var sd_n: float = 1.0 + surf_d / 115.0
				var press: float = (2.2 if is_boss else 1.0) / (sd_n * sd_n)
				_oct_press[oct] = _oct_press[oct] + 0.60 * press
				var o_p1: int = (oct + 1) & 7
				var o_m1: int = (oct + 7) & 7
				_oct_press[o_p1] = _oct_press[o_p1] + 0.20 * press
				_oct_press[o_m1] = _oct_press[o_m1] + 0.20 * press
			if d2 > cull_b2:
				continue
			var uvx: float = float(u.get("vx", 0.0))
			var uvy: float = float(u.get("vy", 0.0))
			if uvx * uvx + uvy * uvy <= 100.0:
				var uspd: float = float(u.get("speed", 0.0)) * (1.15 if is_flee else 1.0)
				if uspd > 0.0 and d > 1.0:
					uvx = (-dx / d) * uspd
					uvy = (-dy / d) * uspd
				else:
					uvx = 0.0
					uvy = 0.0
			var spd_u: float = sqrt(uvx * uvx + uvy * uvy)
			var dmg: float = max(float(u.get("dmg", 10.0)), 1.0)
			var eff_dmg: float = dmg * mitigation
			var persist: float = 1.6 if spd_u >= speed * 0.9 else 1.0
			var rush_mult: float = 0.25 if (is_bull_rush and not is_boss) else 1.0
			var tradeable: bool = (not is_boss) and (eff_dmg < hp * 0.25)
			var trade_mult: float = mob_trade_mult if tradeable else 1.0
			var coef: float = dmg * mitigation * _lethality_mult(dmg, hp, mitigation) * w_contact * weight * persist * rush_mult * trade_mult
			var total_r: float = (ur + body_r) * (1.0 + 0.12 * (caution - 1.0))
			var soft_r: float = total_r * hit_margin
			var tti: float = surf_d / max(speed + spd_u, 120.0)
			var prio: float = tti - (0.25 if is_boss else 0.0)
			cands.push_back([prio, ux, uy, uvx, uvy, total_r, soft_r, 0.0, horizon, coef, false, true, spd_u])
			# Homing-clamped future position (never overshoots behind player!).
			var adv: float = spd_u * horizon
			var stop_d: float = max(d - total_r * 0.5, 0.0)
			var move_d: float = min(adv, stop_d)
			var rfx: float = ux
			var rfy: float = uy
			if d > 1.0 and move_d > 0.0:
				rfx = ux + (-dx / d) * move_d
				rfy = uy + (-dy / d) * move_d
			room_cands.push_back([surf_d, rfx, rfy, total_r])

	var dash_cull: float = speed * horizon + 900.0
	var dash_cull2: float = dash_cull * dash_cull
	for dc in dashes:
		var dpx: float = float(dc.get("x", 0.0))
		var dpy: float = float(dc.get("y", 0.0))
		var ddx: float = dpx - p0x
		var ddy: float = dpy - p0y
		if ddx * ddx + ddy * ddy > dash_cull2:
			continue
		var t_start: float = max(0.0, float(dc.get("t_start", 0.0)))
		if t_start > horizon:
			continue
		var t_end: float = max(t_start + 0.01, float(dc.get("t_end", horizon)))
		var dvx: float = float(dc.get("vx", 0.0))
		var dvy: float = float(dc.get("vy", 0.0))
		var dr: float = float(dc.get("r", 26.0))
		var ddmg: float = max(float(dc.get("dmg", 14.0)), 1.0)
		var dcoef: float = ddmg * mitigation * _lethality_mult(ddmg, hp, mitigation) * w_dash
		var dtr: float = (dr + body_r) * (1.0 + 0.18 * (caution - 1.0))
		cands.push_back([max(t_start - 0.25, -0.35), dpx, dpy, dvx, dvy, dtr, dtr * hit_margin, t_start, t_end, dcoef, false, false, sqrt(dvx * dvx + dvy * dvy)])

	for p in projectiles:
		var ppx: float = float(p.get("x", 0.0))
		var ppy: float = float(p.get("y", 0.0))
		var pvx: float = float(p.get("vx", 0.0))
		var pvy: float = float(p.get("vy", 0.0))
		var v_mag: float = sqrt(pvx * pvx + pvy * pvy)
		var scan_t: float = clamp(XixiBotConfig.ARB_SCAN_DISTANCE / max(v_mag, 1.0), horizon, XixiBotConfig.ARB_SCAN_MAX)
		var max_pd: float = speed * scan_t + v_mag * scan_t + 140.0
		var pdx: float = ppx - p0x
		var pdy: float = ppy - p0y
		var pd2: float = pdx * pdx + pdy * pdy
		if pd2 > max_pd * max_pd:
			continue
		var t_start: float = max(0.0, float(p.get("t_start", 0.0)))
		var t_end_raw: float = float(p.get("t_end", -1.0))
		var t_end: float = scan_t if t_end_raw < 0.0 else min(scan_t, t_end_raw)
		if t_end <= t_start:
			continue
		var pr: float = float(p.get("r", 10.0))
		var dmg: float = max(float(p.get("dmg", 10.0)), 1.0)
		var coef: float = dmg * mitigation * _lethality_mult(dmg, hp, mitigation) * w_proj
		var tr: float = (pr + body_r) * (1.0 + 0.25 * (caution - 1.0))
		var sr: float = tr * hit_margin
		var pd: float = sqrt(pd2)
		var tti_p: float = max(pd - tr, 0.0) / max(v_mag + speed * 0.5, 120.0)
		var moving_away: bool = (pd > tr * 2.2 and (pdx * pvx + pdy * pvy) > 0.0)
		if moving_away:
			tti_p += 1.5
		var p_prio: float = tti_p - 0.12
		cands.push_back([p_prio, ppx + pvx * t_start, ppy + pvy * t_start, pvx, pvy, tr, sr, t_start, t_end, coef, false, false, v_mag])
		if t_start < horizon and pd < 420.0:
			var hs: float = max(min(horizon, t_end) - t_start, 0.0)
			room_cands.push_back([pd * 1.15, ppx + pvx * (t_start + hs), ppy + pvy * (t_start + hs), tr])

	var aoe_cull: float = speed * horizon + 340.0
	var aoe_cull2: float = aoe_cull * aoe_cull
	for a in aoes:
		var ax: float = float(a.get("x", 0.0))
		var ay: float = float(a.get("y", 0.0))
		var adx: float = ax - p0x
		var ady: float = ay - p0y
		var ad2: float = adx * adx + ady * ady
		if ad2 > aoe_cull2:
			continue
		var t_start: float = max(0.0, float(a.get("t_start", 0.0)))
		var t_end: float = min(horizon, float(a.get("t_end", horizon)))
		if t_end <= t_start:
			continue
		var ar: float = float(a.get("r", 32.0))
		var dmg: float = max(float(a.get("dmg", 12.0)), 1.0)
		var coef: float = dmg * mitigation * _lethality_mult(dmg, hp, mitigation) * w_aoe
		var tr: float = ar + body_r
		var sr: float = tr * hit_margin
		var ad_surf: float = max(sqrt(ad2) - tr, 0.0)
		var a_prio: float = min(t_start, ad_surf / max(speed, 120.0)) - 0.15
		cands.push_back([a_prio, ax, ay, 0.0, 0.0, tr, sr, t_start, t_end, coef, false, false, 0.0])

	for h in hazards:
		var hx: float = float(h.get("x", 0.0))
		var hy: float = float(h.get("y", 0.0))
		var hdx: float = hx - p0x
		var hdy: float = hy - p0y
		var hd2: float = hdx * hdx + hdy * hdy
		if hd2 > aoe_cull2:
			continue
		var hr: float = float(h.get("r", 42.0))
		var hw: float = float(h.get("weight", 1.0))
		var hdmg: float = 8.0 * hw
		var coef: float = hdmg * mitigation * _lethality_mult(hdmg, hp, mitigation) * w_haz
		var tr: float = hr + body_r
		var sr: float = tr * 1.35
		var hd_surf: float = max(sqrt(hd2) - tr, 0.0)
		var h_prio: float = hd_surf / max(speed, 120.0) - (0.35 if (hw >= 1.5 and hd_surf < 180.0) else 0.0)
		cands.push_back([h_prio, hx, hy, 0.0, 0.0, tr, sr, 0.0, horizon, coef, true, false, 0.0])

	if cands.size() > XixiBotConfig.ARB_MAX_THREATS:
		cands.sort_custom(self, "_sort_first")
	var keep_n: int = int(min(cands.size(), XixiBotConfig.ARB_MAX_THREATS))
	_tx.clear()
	_ty.clear()
	_tvx.clear()
	_tvy.clear()
	_ttr.clear()
	_tsr.clear()
	_tsr2.clear()
	_tts.clear()
	_tte.clear()
	_tcoef.clear()
	_tmark.clear()
	_thoming.clear()
	_tspd.clear()
	_tcount = keep_n
	for i in range(keep_n):
		var c: Array = cands[i]
		var sr_v: float = float(c[6])
		_tx.push_back(float(c[1]))
		_ty.push_back(float(c[2]))
		_tvx.push_back(float(c[3]))
		_tvy.push_back(float(c[4]))
		_ttr.push_back(float(c[5]))
		_tsr.push_back(sr_v)
		_tsr2.push_back(sr_v * sr_v)
		_tts.push_back(float(c[7]))
		_tte.push_back(float(c[8]))
		_tcoef.push_back(float(c[9]))
		_tmark.push_back(bool(c[10]))
		_thoming.push_back(bool(c[11]))
		_tspd.push_back(float(c[12]))

	if room_cands.size() > XixiBotConfig.ARB_MAX_ROOM_THREATS:
		room_cands.sort_custom(self, "_sort_first")
	var rkeep_n: int = int(min(room_cands.size(), XixiBotConfig.ARB_MAX_ROOM_THREATS))
	_rx.clear()
	_ry.clear()
	_rtr.clear()
	_rcount = rkeep_n
	for ri in range(rkeep_n):
		var rc: Array = room_cands[ri]
		_rx.push_back(float(rc[1]))
		_ry.push_back(float(rc[2]))
		_rtr.push_back(float(rc[3]))


func _sort_first(a: Array, b: Array) -> bool:
	return float(a[0]) < float(b[0])


func _eval_seg_risk(
		sx0: float, sy0: float, svx: float, svy: float, st0: float, st1: float, laser_w: float
	) -> float:
	var dt: float = st1 - st0
	if dt <= 0.0001:
		return 0.0
	var smx: float = sx0 + svx * dt * 0.5
	var smy: float = sy0 + svy * dt * 0.5
	var total: float = 0.0
	var hard_pad: float = XixiBotConfig.ARB_HARD_PAD
	var graze_w: float = XixiBotConfig.ARB_GRAZE_WEIGHT
	var time_urg: float = XixiBotConfig.ARB_TIME_URGENCY
	var min_disc: float = XixiBotConfig.ARB_MIN_DISCOUNT
	var homing_bend: float = XixiBotConfig.ARB_HOMING_BEND

	for i in range(_tcount):
		var ts = _tts[i]
		var te = _tte[i]
		var ov_s = st0 if st0 > ts else ts
		var ov_e = st1 if st1 < te else te
		if ov_e <= ov_s:
			continue
		var span = ov_e - ov_s
		var t_rel = ov_s - ts
		var vx = _tvx[i]
		var vy = _tvy[i]
		var txs = _tx[i] + vx * t_rel
		var tys = _ty[i] + vy * t_rel
		var p_off = ov_s - st0
		var wx = txs - (sx0 + svx * p_off)
		var wy = tys - (sy0 + svy * p_off)
		# Fast Manhattan bounding-box reject before homing sqrt / projection math.
		var spd_i = _tspd[i]
		var sr = _tsr[i]
		var reach = sr + (spd_i + 520.0) * span
		if abs(wx) > reach or abs(wy) > reach:
			continue
		var evx = vx
		var evy = vy
		if _thoming[i] and spd_i > 20.0:
			var tmx = smx - txs
			var tmy = smy - tys
			var tm2 = tmx * tmx + tmy * tmy
			if tm2 > 1.0:
				var inv_tm = spd_i / sqrt(tm2)
				evx = vx + (tmx * inv_tm - vx) * homing_bend
				evy = vy + (tmy * inv_tm - vy) * homing_bend
		var rx = evx - svx
		var ry = evy - svy
		var denom = rx * rx + ry * ry
		var t_hit = 0.0
		if denom > 0.000001:
			t_hit = -(wx * rx + wy * ry) / denom
			if t_hit < 0.0:
				t_hit = 0.0
			elif t_hit > span:
				t_hit = span
		var mx = wx + rx * t_hit
		var my = wy + ry * t_hit
		var d2 = mx * mx + my * my
		if d2 < _tsr2[i]:
			var dist = sqrt(d2)
			var tr = _ttr[i]
			var hard_r = tr if _tmark[i] else (tr + hard_pad)
			var hit = 1.0
			if dist > hard_r:
				var u = (sr - dist) / max(sr - hard_r, 1.0)
				hit = graze_w * u * u
			var urg = 1.0 / (1.0 + time_urg * (ov_s + t_hit))
			if urg < min_disc:
				urg = min_disc
			total += _tcoef[i] * hit * urg

	if _lcount > 0:
		var sx1: float = sx0 + svx * dt
		var sy1: float = sy0 + svy * dt
		var urg_l: float = 1.0 / (1.0 + time_urg * st0)
		if urg_l < min_disc:
			urg_l = min_disc
		for li in range(_lcount):
			var lox: float = float(_lx[li])
			var loy: float = float(_ly[li])
			var ldx: float = float(_ldx[li])
			var ldy: float = float(_ldy[li])
			var d0: float = _ray_dist(sx0, sy0, lox, loy, ldx, ldy)
			var dm: float = _ray_dist(smx, smy, lox, loy, ldx, ldy)
			var d1: float = _ray_dist(sx1, sy1, lox, loy, ldx, ldy)
			var md: float = d0 if d0 < dm else dm
			if d1 < md:
				md = d1
			if md < laser_w:
				total += float(_lcoef[li]) * (1.0 - md / laser_w) * urg_l

	return total


func _terminal_cost_scalar(
		p0x: float, p0y: float, p1x: float, p1y: float, ex: float, ey: float,
		min_x: float, min_y: float, max_x: float, max_y: float,
		cx_arena: float, cy_arena: float, half_w: float, half_h: float,
		wall_cap: float, w_wall: float, w_corner: float, w_center: float, wall_room_scale: float,
		w_room: float, room_cap: float, w_enclose: float, enc_r2: float, scan_r2: float,
		w_crowd_oct: float, dps_scale: float,
		has_ne: bool, ne_x: float, ne_y: float, max_range: float, engage_dist: float,
		is_flee: bool, is_bull_rush: bool, escaping: bool, goal_mult: float,
		has_turret_anchor: bool, ta_x: float, ta_y: float, profile, near_crowd: int = 0
	) -> float:
	var total: float = 0.0
	var wx: float = min(ex - min_x, max_x - ex)
	var wy: float = min(ey - min_y, max_y - ey)
	var wall_edge: float = wx if wx < wy else wy

	# Wall-aware open room & encirclement (using precomputed room_threats).
	var room: float = room_cap
	if wall_edge * wall_room_scale < room:
		room = max(wall_edge * wall_room_scale, 0.0)
	var enc_x: float = 0.0
	var enc_y: float = 0.0
	var enc_w: float = 0.0
	for ri in range(_rcount):
		var ox = _rx[ri] - ex
		var oy = _ry[ri] - ey
		var osq = ox * ox + oy * oy
		if osq < scan_r2:
			var dist = sqrt(osq)
			var edge = dist - _rtr[ri]
			if edge < room:
				room = edge
			if osq < enc_r2 and dist > 1.0:
				var inv_d = 1.0 / dist
				enc_x += ox * inv_d
				enc_y += oy * inv_d
				enc_w += 1.0

	if room < room_cap:
		var rm_pos: float = room if room > 0.0 else 0.0
		total += w_room * (1.0 - rm_pos / room_cap)
	if enc_w >= 3.0:
		total += w_enclose * (1.0 - sqrt(enc_x * enc_x + enc_y * enc_y) / enc_w)

	# Quadratic wall repulsion + explicit corner trap penalty + gentle inward pull.
	if wx < wall_cap:
		var tx: float = 1.0 - max(wx, 0.0) / wall_cap
		total += w_wall * 0.5 * tx * tx
	if wy < wall_cap:
		var ty: float = 1.0 - max(wy, 0.0) / wall_cap
		total += w_wall * 0.5 * ty * ty
	if wx < wall_cap and wy < wall_cap:
		var cfx: float = 1.0 - max(wx, 0.0) / wall_cap
		var cfy: float = 1.0 - max(wy, 0.0) / wall_cap
		total += w_corner * cfx * cfy
	var nx_c: float = (ex - cx_arena) / half_w
	var ny_c: float = (ey - cy_arena) / half_h
	total += w_center * (nx_c * nx_c + ny_c * ny_c)
	var mdx_o = ex - p0x
	var mdy_o = ey - p0y
	if mdx_o * mdx_o + mdy_o * mdy_o > 64.0:
		total += w_crowd_oct * _oct_press[_fast_octant(mdx_o, mdy_o)]

	if has_ne and not escaping:
		var edx: float = ne_x - ex
		var edy: float = ne_y - ey
		var end_ed: float = sqrt(edx * edx + edy * edy)
		if is_bull_rush:
			total -= XixiBotConfig.ARB_W_DPS * 1.2 / (1.0 + end_ed / 260.0)
		elif not is_flee:
			var pursue: bool = profile == null or bool(profile.pursue_enemies)
			if pursue or end_ed < max_range:
				total -= XixiBotConfig.ARB_W_DPS * dps_scale / (1.0 + abs(end_ed - engage_dist) / 220.0)

	if has_turret_anchor:
		var tdx: float = ex - ta_x
		var tdy: float = ey - ta_y
		var td_a: float = sqrt(tdx * tdx + tdy * tdy)
		if td_a > XixiBotConfig.ARB_TURRET_LEASH:
			total += XixiBotConfig.ARB_W_TURRET_ANCHOR * min((td_a - XixiBotConfig.ARB_TURRET_LEASH) / 260.0, 2.0)

	var funnel_w: float = XixiBotConfig.ARB_PICKUP_FUNNEL_W
	var funnel_scale: float = XixiBotConfig.ARB_PICKUP_FUNNEL_SCALE
	for gi in range(_gcount):
		var gx: float = float(_gx[gi])
		var gy: float = float(_gy[gi])
		var raw_gv: float = float(_gv[gi])
		var gv: float = raw_gv * goal_mult
		var gs: float = float(_gs[gi])
		var gsc: float = float(_gsc[gi])
		var dx2: float = gx - ex
		var dy2: float = gy - ey
		var dx1: float = gx - p1x
		var dy1: float = gy - p1y
		var gd_end: float = max(sqrt(dx2 * dx2 + dy2 * dy2) - gs, 0.0)
		var gd_s1: float = max(sqrt(dx1 * dx1 + dy1 * dy1) - gs, 0.0)
		if gs <= 35.0:
			var sd2: float = max(_seg_dist(gx, gy, p1x, p1y, ex, ey) - gs, 0.0)
			if sd2 < gd_end:
				gd_end = sd2
			var sd1: float = max(_seg_dist(gx, gy, p0x, p0y, p1x, p1y) - gs, 0.0)
			if sd1 < gd_s1:
				gd_s1 = sd1
		if gs <= 5.0 and raw_gv >= 6.0 and near_crowd <= 3 and gd_s1 < 155.0:
			total -= gv * (0.58 / (1.0 + gd_s1 / gsc) + 0.42 / (1.0 + gd_end / gsc) + funnel_w / (1.0 + gd_s1 / funnel_scale))
		else:
			total -= gv * (0.65 / (1.0 + gd_end / gsc) + 0.35 / (1.0 + gd_s1 / gsc))

	return total


func _prepare_goals(
		p0x: float, p0y: float, hp_ratio: float, min_range: float, weapons: Array, profile,
		enemies: Array, bosses: Array, loot: Array, loot_aliens: Array, consumables: Array,
		trees: Array, recent_tree_drops: Array, evo_targets: Array,
		priority_targets: Array, guard_eggs: Array, sustain_zones: Array,
		is_flee: bool, rush_factor: float, near_crowd: int = 0,
		aggression: float = 0.0, wave_time_left: float = 99.0,
		full_hp_fruit_benefit: bool = false, has_hungry_dino: bool = false,
		gold_on_stand: bool = false
	) -> int:
	_gx.clear()
	_gy.clear()
	_gv.clear()
	_gs.clear()
	_gsc.clear()
	_gcount = 0
	var tree_trade_active: bool = false
	var has_high_goal: bool = false
	var close_pickup_lock: bool = false
	var no_wpn: bool = profile != null and bool(profile.no_weapons)

	# Friendly DinoEgg bodyguard (highest tactical priority when threatened or damaged).
	if not guard_eggs.empty() and not is_flee:
		var stop_ge: float = clamp(min_range * 0.62, 70.0, 175.0)
		for ge in guard_eggs:
			var gex: float = float(ge.get("x", 0.0))
			var gey: float = float(ge.get("y", 0.0))
			var egg_hp: float = clamp(float(ge.get("hp_ratio", 1.0)), 0.0, 1.0)
			var threatened: bool = bool(ge.get("threatened", false))
			var ge_val: float = XixiBotConfig.ARB_GUARD_EGG_ALERT_REWARD if (threatened or egg_hp < 0.99) else XixiBotConfig.ARB_GUARD_EGG_REWARD
			_add_goal(gex, gey, ge_val, stop_ge, 380.0)
			if threatened or egg_hp < 0.99:
				has_high_goal = true

	# Friendly sustain zones (DocMoth aura / HealingTurret / Garden).
	if not sustain_zones.empty():
		var best_szx: float = 0.0
		var best_szy: float = 0.0
		var best_szv: float = 0.0
		var best_szr: float = 140.0
		for sz in sustain_zones:
			var sz_kind: String = str(sz.get("kind", "heal"))
			var sz_val: float = 0.0
			var sz_stop: float = 135.0
			if sz_kind == "moth":
				sz_stop = 150.0
				sz_val = XixiBotConfig.ARB_DOC_MOTH_IDLE_REWARD if hp_ratio >= 0.80 else XixiBotConfig.ARB_SUSTAIN_ZONE_REWARD * clamp(1.7 - hp_ratio, 0.7, 1.35)
			elif hp_ratio < 0.80:
				sz_val = XixiBotConfig.ARB_SUSTAIN_ZONE_REWARD * clamp(1.65 - hp_ratio, 0.6, 1.3)
			if sz_val > best_szv:
				best_szv = sz_val
				best_szx = float(sz.get("x", 0.0))
				best_szy = float(sz.get("y", 0.0))
				best_szr = sz_stop
		if best_szv > 0.0:
			_add_goal(best_szx, best_szy, best_szv, best_szr, 340.0)

	# Priority special enemies (kind=2: enemy eggs/hatchers; kind=1: buffers/healers/spawners/looters).
	if not is_flee and not no_wpn and not weapons.empty() and not priority_targets.empty():
		for pt_t in priority_targets:
			var ptx: float = float(pt_t.get("x", 0.0))
			var pty: float = float(pt_t.get("y", 0.0))
			var pk: int = int(pt_t.get("kind", 0))
			if pk == 2:
				_add_goal(ptx, pty, XixiBotConfig.ARB_PRIO_EGG_REWARD * (0.75 + 0.45 * aggression), clamp(min_range * 0.70, 65.0, 215.0), 440.0)
				has_high_goal = true
			elif pk == 1 and hp_ratio >= 0.48 and near_crowd <= 6:
				_add_goal(ptx, pty, XixiBotConfig.ARB_PRIO_SUPPORT_REWARD * (0.55 + 0.65 * aggression), clamp(min_range * 0.76, 80.0, 245.0), 420.0)

	if not is_flee and not no_wpn and not weapons.empty() and not loot_aliens.empty():
		var stop_la: float = clamp(min_range * 0.7, 55.0, 220.0)
		var best_lax: float = 0.0
		var best_lay: float = 0.0
		var best_lad2: float = 1e30
		for la in loot_aliens:
			var lax: float = float(la.get("x", 0.0))
			var lay: float = float(la.get("y", 0.0))
			var lad2: float = (lax - p0x) * (lax - p0x) + (lay - p0y) * (lay - p0y)
			if lad2 < best_lad2:
				best_lad2 = lad2
				best_lax = lax
				best_lay = lay
		if best_lad2 < 1e29:
			_add_goal(best_lax, best_lay, XixiBotConfig.ARB_LOOT_ALIEN_REWARD, stop_la, 460.0)

	if not evo_targets.empty():
		var best_ex: float = 0.0
		var best_ey: float = 0.0
		var best_ed2: float = 1e30
		var best_attracted: bool = false
		for et in evo_targets:
			var ex: float = float(et.get("x", 0.0))
			var ey: float = float(et.get("y", 0.0))
			var ed2: float = (ex - p0x) * (ex - p0x) + (ey - p0y) * (ey - p0y)
			if ed2 < best_ed2:
				best_ed2 = ed2
				best_ex = ex
				best_ey = ey
				best_attracted = bool(et.get("attracted_at_end", false))
		if best_ed2 < 1e29:
			var attr_mult: float = 1.0 if best_attracted else XixiBotConfig.ARB_EVO_UNATTRACTED_MULT
			var evo_val: float = XixiBotConfig.ARB_EVO_REWARD * attr_mult * (1.0 + 0.85 * rush_factor)
			_add_goal(best_ex, best_ey, evo_val, 0.0, 420.0)
			if best_ed2 < 313600.0:
				has_high_goal = true
			if best_ed2 < 27225.0 and evo_val >= 9.0:
				close_pickup_lock = true

	var best_cx: float = 0.0
	var best_cy: float = 0.0
	var best_cd2: float = 1e30
	var best_fx: float = 0.0
	var best_fy: float = 0.0
	var best_fd2: float = 1e30
	var best_f_full_buff: bool = false
	for c in consumables:
		var cx: float = float(c.get("x", 0.0))
		var cy: float = float(c.get("y", 0.0))
		var cd2: float = (cx - p0x) * (cx - p0x) + (cy - p0y) * (cy - p0y)
		if bool(c.get("is_crate", false)):
			if cd2 < best_cd2:
				best_cd2 = cd2
				best_cx = cx
				best_cy = cy
		else:
			if cd2 < best_fd2:
				best_fd2 = cd2
				best_fx = cx
				best_fy = cy
				best_f_full_buff = bool(c.get("full_hp_buff", false))
	if best_cd2 < 1e29:
		var crate_val: float = XixiBotConfig.ARB_CRATE_REWARD * (1.0 + 0.65 * rush_factor)
		_add_goal(best_cx, best_cy, crate_val, 0.0, 380.0)
		if best_cd2 < 270400.0:
			has_high_goal = true
		if best_cd2 < 27225.0 and crate_val >= 9.0:
			close_pickup_lock = true
	if best_fd2 < 1e29:
		var fruit_val: float = 0.0
		if hp_ratio >= 0.995:
			if best_f_full_buff or full_hp_fruit_benefit:
				fruit_val = XixiBotConfig.ARB_FRUIT_REWARD * 0.92
		elif has_hungry_dino and hp_ratio > 0.84:
			if best_f_full_buff or full_hp_fruit_benefit:
				fruit_val = XixiBotConfig.ARB_FRUIT_REWARD * 0.65
			else:
				fruit_val = 0.0
		elif hp_ratio < 0.78:
			fruit_val = XixiBotConfig.ARB_FRUIT_REWARD * clamp(2.4 - 1.6 * hp_ratio, 0.9, 2.3) * (1.0 + 0.4 * rush_factor)
			if best_fd2 < 176400.0:
				has_high_goal = true
		elif hp_ratio < 0.92:
			fruit_val = XixiBotConfig.ARB_FRUIT_REWARD * 0.35
		else:
			fruit_val = XixiBotConfig.ARB_FRUIT_REWARD * 0.18
		if fruit_val > 0.0:
			_add_goal(best_fx, best_fy, fruit_val, 0.0, 340.0)
			if best_fd2 < 27225.0 and fruit_val >= 9.0:
				close_pickup_lock = true

	if not recent_tree_drops.empty():
		var best_dx: float = 0.0
		var best_dy: float = 0.0
		var best_dd2: float = 1e30
		for td in recent_tree_drops:
			var tdx: float = float(td.get("x", 0.0))
			var tdy: float = float(td.get("y", 0.0))
			var dd2: float = (tdx - p0x) * (tdx - p0x) + (tdy - p0y) * (tdy - p0y)
			if dd2 < best_dd2:
				best_dd2 = dd2
				best_dx = tdx
				best_dy = tdy
		if best_dd2 < 176400.0:
			var linger_mult: float = 1.45 if hp_ratio < 0.65 else 1.0
			var linger_val: float = XixiBotConfig.ARB_TREE_DROP_LINGER_REWARD * linger_mult
			_add_goal(best_dx, best_dy, linger_val, 32.0, 260.0)
			has_high_goal = true

	if not is_flee and not no_wpn and not weapons.empty() and not trees.empty():
		var desired_r: float = clamp(min_range * 0.78, 65.0, 240.0)
		var best_tx: float = 0.0
		var best_ty: float = 0.0
		var best_td: float = 1e30
		var best_tree_hp: float = 1.0
		var best_rank: float = 1e30
		for t in trees:
			var tx: float = float(t.get("x", 0.0))
			var ty: float = float(t.get("y", 0.0))
			var td2: float = (tx - p0x) * (tx - p0x) + (ty - p0y) * (ty - p0y)
			if td2 > 518400.0:
				continue
			var thp: float = clamp(float(t.get("hp_ratio", 1.0)), 0.0, 1.0)
			if _nearest_enemy_surface_xy(tx, ty, [], bosses) < 80.0:
				continue
			if hp_ratio < 0.30 and _nearest_enemy_surface_xy(tx, ty, enemies, []) < 100.0:
				continue
			var td: float = sqrt(td2)
			var rank: float = td / (1.0 + 0.6 * (1.0 - thp))
			if rank < best_rank:
				best_rank = rank
				best_td = td
				best_tx = tx
				best_ty = ty
				best_tree_hp = thp
		if best_td < 1e29:
			var damaged_mult: float = 1.0 + (XixiBotConfig.ARB_TREE_DAMAGED_MULT - 1.0) * clamp(1.0 - best_tree_hp, 0.0, 1.0)
			if near_crowd <= 3 and hp_ratio >= XixiBotConfig.ARB_TREE_TRADE_HP_MIN and (best_td < 360.0 or (best_tree_hp < 0.98 and best_td < 440.0)):
				tree_trade_active = true
			var trade_bonus: float = 1.35 if tree_trade_active else 1.0
			var crowd_tree_scale: float = 0.45 if near_crowd >= 6 else 1.0
			var tree_val: float = XixiBotConfig.ARB_TREE_REWARD * damaged_mult * trade_bonus * crowd_tree_scale * (1.0 + 0.55 * rush_factor)
			var stop_t: float = desired_r if best_td > desired_r else (desired_r * 0.55)
			_add_goal(best_tx, best_ty, tree_val, stop_t, 480.0)
			if best_td < 440.0 and near_crowd <= 4:
				has_high_goal = true

	if not loot.empty():
		var best_lx: float = 0.0
		var best_ly: float = 0.0
		var best_ld2: float = 1e30
		for item in loot:
			var ix: float = float(item.get("x", 0.0))
			var iy: float = float(item.get("y", 0.0))
			var id2: float = (ix - p0x) * (ix - p0x) + (iy - p0y) * (iy - p0y)
			if id2 < best_ld2:
				best_ld2 = id2
				best_lx = ix
				best_ly = iy
		if best_ld2 < 270400.0:
			var loot_val: float = XixiBotConfig.ARB_LOOT_REWARD * (0.15 if (gold_on_stand and wave_time_left > 7.0) else 1.0)
			_add_goal(best_lx, best_ly, loot_val, 0.0, 240.0)

	return (1 if tree_trade_active else 0) | (2 if has_high_goal else 0) | (4 if close_pickup_lock else 0)


func _add_goal(x: float, y: float, val: float, stop_r: float, scale_r: float) -> void:
	_gx.push_back(x)
	_gy.push_back(y)
	_gv.push_back(val)
	_gs.push_back(stop_r)
	_gsc.push_back(scale_r)
	_gcount += 1


func _engage_distance(profile, hp_ratio: float, min_r: float, max_r: float) -> float:
	var scale: float = float(profile.engage_scale) if profile != null else 1.0
	if profile != null and profile.fixed_engage_distance != null:
		return float(profile.fixed_engage_distance) * scale
	var aggressive: float = max(min_r * 0.85, XixiBotConfig.MIN_ENGAGE_DISTANCE)
	var safe: float = max(max_r * 0.92, XixiBotConfig.SAFE_FALLBACK_DISTANCE)
	var span: float = XixiBotConfig.ENGAGE_HP_HIGH - XixiBotConfig.ENGAGE_HP_LOW
	var t: float = clamp((hp_ratio - XixiBotConfig.ENGAGE_HP_LOW) / span, 0.0, 1.0) if span > 0.0 else 1.0
	return (aggressive * t + safe * (1.0 - t)) * scale


func _seg_dist(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
	var abx: float = bx - ax
	var aby: float = by - ay
	var ab2: float = abx * abx + aby * aby
	if ab2 < 0.0001:
		var dx0: float = px - ax
		var dy0: float = py - ay
		return sqrt(dx0 * dx0 + dy0 * dy0)
	var t: float = clamp(((px - ax) * abx + (py - ay) * aby) / ab2, 0.0, 1.0)
	var dx: float = px - (ax + abx * t)
	var dy: float = py - (ay + aby * t)
	return sqrt(dx * dx + dy * dy)


func _ray_dist(px: float, py: float, ox: float, oy: float, dx: float, dy: float) -> float:
	var rx: float = px - ox
	var ry: float = py - oy
	var proj: float = rx * dx + ry * dy
	if proj < 0.0:
		proj = 0.0
	var ex: float = rx - dx * proj
	var ey: float = ry - dy * proj
	return sqrt(ex * ex + ey * ey)


func _update_pin(p0x: float, p0y: float, speed: float, wall_edge: float) -> bool:
	_pin_hist.push_back(Vector2(p0x, p0y))
	var win: int = int(XixiBotConfig.ARB_PIN_WINDOW)
	if _pin_hist.size() > win:
		_pin_hist.pop_front()
	if _pin_hist.size() < win:
		return false
	var oldest: Vector2 = _pin_hist[0]
	var dx: float = p0x - oldest.x
	var dy: float = p0y - oldest.y
	var net_move: float = sqrt(dx * dx + dy * dy)
	var stuck: bool = wall_edge < 150.0 and net_move < speed * 0.14
	if stuck:
		_pin_frames = 18
	elif _pin_frames > 0:
		_pin_frames -= 1
	return _pin_frames > 0


func _wall_escape_tangent(p0x: float, p0y: float, min_x: float, min_y: float, max_x: float, max_y: float) -> Vector2:
	var dl: float = p0x - min_x
	var dr: float = max_x - p0x
	var dt: float = p0y - min_y
	var db: float = max_y - p0y
	var min_x_d: float = min(dl, dr)
	var min_y_d: float = min(dt, db)
	if min_x_d <= min_y_d:
		# Move vertically toward the center (away from closer top/bottom corner).
		return Vector2(0.0, 1.0 if dt < db else -1.0)
	return Vector2(1.0 if dl < dr else -1.0, 0.0)


func _fast_octant(dx: float, dy: float) -> int:
	# Branch-light 8-sector index matching floor(atan2(dy, dx) * 8/TAU + 0.5) mod 8.
	# tan(pi/8) = 0.41421356
	var ax: float = dx if dx >= 0.0 else -dx
	var ay: float = dy if dy >= 0.0 else -dy
	if ax >= ay * 2.41421356:
		return 0 if dx >= 0.0 else 4
	if ay >= ax * 2.41421356:
		return 2 if dy >= 0.0 else 6
	if dx >= 0.0:
		return 1 if dy >= 0.0 else 7
	return 3 if dy >= 0.0 else 5


func _nearest_enemy_surface_xy(px: float, py: float, enemies: Array, bosses: Array) -> float:
	var min_d: float = 1e30
	for e in enemies:
		var dx: float = float(e.get("x", 0.0)) - px
		var dy: float = float(e.get("y", 0.0)) - py
		var ed: float = max(sqrt(dx * dx + dy * dy) - float(e.get("r", 22.0)), 0.0)
		if ed < min_d:
			min_d = ed
	for b in bosses:
		var dx: float = float(b.get("x", 0.0)) - px
		var dy: float = float(b.get("y", 0.0)) - py
		var bd: float = max(sqrt(dx * dx + dy * dy) - float(b.get("r", 48.0)), 0.0)
		if bd < min_d:
			min_d = bd
	return min_d
