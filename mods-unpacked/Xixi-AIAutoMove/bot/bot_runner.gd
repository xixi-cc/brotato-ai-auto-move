extends Node

# Main bot loop. Replaces the Python WebSocket client of the old prototype:
# everything runs in-process so the mod is self-contained (no external deps).
#
# Activated on the difficulty screen (or via F8 / Options menu).
# _physics_process drives enabled subsystems (movement / shop / level-up / crate).

const LOG_NAME = "Xixi:AIAutoMove:Runner"
const SETTINGS_PATH := "user://xixi_ai_auto_move_settings.json"

signal settings_changed()

# Persistent user settings.
var enabled: bool = true
var auto_move: bool = true
var auto_shop: bool = true
var auto_levelup: bool = true
var auto_crate: bool = true
var evo_route: String = "none"
var language_mode: String = "auto"
var temp_manual_override: bool = true

# Compatibility flag kept in sync with enabled and manual pause state.
var active: bool = true
var _run_disabled_by_manual: bool = false

# Lightweight status HUD.
var _hud_layer: CanvasLayer = null
var _hud_label: Label = null

# Movement direction applied by player_movement_behavior_ext via the
# bot.current_move_vector path.
var current_move_vector: Vector2 = Vector2.ZERO

# Decision sub-systems (instantiated once). Use preload paths instead of
# class_name references so the script parses cleanly even before ModLoader
# has registered the mod's class_name table.
const _CONFIG_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/config.gd")
const _I18N_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/i18n.gd")
const _PROFILES_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/build_profiles.gd")
const _SHOP_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/shop_strategy.gd")
const _FIELD_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/potential_field.gd")
var _profiles
var _shop
var _field
var _aoe_window_cache: Dictionary = {}

# Action throttle (the game UI doesn't react well to back-to-back inputs).
var _last_shop_action_at: float = 0.0
var _last_levelup_action_at: float = 0.0
var _last_crate_action_at: float = 0.0
const ACTION_INTERVAL = 0.25

# Stat names whose live values we need for combat valuation.
const _STAT_NAMES = [
	"max_hp", "armor", "dodge", "speed", "hp_regeneration", "lifesteal",
	"crit_chance", "crit_damage", "attack_speed", "percent_damage", "damage",
	"ranged_damage", "melee_damage", "elemental_damage", "range",
	"harvesting", "engineering", "luck",
]


func _ready() -> void:
	pause_mode = Node.PAUSE_MODE_PROCESS
	add_to_group("xixi_ai_auto_move_runner")
	_load_settings()
	active = enabled
	_profiles = _PROFILES_SCRIPT.new()
	_shop = _SHOP_SCRIPT.new()
	_field = _FIELD_SCRIPT.new()
	_setup_hud()
	ModLoaderLog.info("BotRunner ready (enabled=%s move=%s shop=%s lvl=%s crate=%s evo=%s lang=%s temp=%s)" % [
		str(enabled), str(auto_move), str(auto_shop), str(auto_levelup), str(auto_crate), evo_route, language_mode, str(temp_manual_override)
	], LOG_NAME)


# ─────────────────────────── settings / HUD ───────────────────────────────────

func is_bot_active() -> bool:
	return enabled and not _run_disabled_by_manual


func is_move_active() -> bool:
	return is_bot_active() and auto_move


func on_new_run_starting() -> void:
	_run_disabled_by_manual = false
	active = enabled
	_update_hud()


func on_manual_input_override() -> void:
	if not temp_manual_override:
		_run_disabled_by_manual = true
		active = false
		current_move_vector = Vector2.ZERO
		_update_hud()
		emit_signal("settings_changed")


func set_option(key: String, value: bool) -> void:
	match key:
		"enabled":
			enabled = value
			_run_disabled_by_manual = false
			active = value
		"auto_move":
			auto_move = value
		"auto_shop":
			auto_shop = value
		"auto_levelup":
			auto_levelup = value
		"auto_crate":
			auto_crate = value
		"temp_manual_override":
			temp_manual_override = value
		_:
			return
	if not is_move_active():
		current_move_vector = Vector2.ZERO
	_save_settings()
	_update_hud()
	emit_signal("settings_changed")


func set_evo_route(route: String) -> void:
	if not (route in ["none", "mutation", "meca"]):
		return
	evo_route = route
	_save_settings()
	_update_hud()
	emit_signal("settings_changed")


func set_language_mode(mode: String) -> void:
	if not (mode in ["auto", "zh", "en"]):
		return
	language_mode = mode
	_save_settings()
	_update_hud()
	emit_signal("settings_changed")


func tr_ui(key: String) -> String:
	var game_lang: String = ""
	var pd = get_node_or_null("/root/ProgressData")
	if pd != null:
		var st = pd.get("settings")
		if typeof(st) == TYPE_DICTIONARY and st.has("language"):
			game_lang = str(st["language"])
	return _I18N_SCRIPT.tr_key(key, language_mode, game_lang)


func toggle_enabled() -> void:
	if is_bot_active():
		set_option("enabled", false)
	else:
		_run_disabled_by_manual = false
		set_option("enabled", true)


func _load_settings() -> void:
	var f := File.new()
	if not f.file_exists(SETTINGS_PATH):
		return
	if f.open(SETTINGS_PATH, File.READ) != OK:
		return
	var text: String = f.get_as_text()
	f.close()
	var parsed = JSON.parse(text)
	if parsed.error != OK or typeof(parsed.result) != TYPE_DICTIONARY:
		return
	var d: Dictionary = parsed.result
	if d.has("enabled") and typeof(d["enabled"]) == TYPE_BOOL:
		enabled = d["enabled"]
	if d.has("auto_move") and typeof(d["auto_move"]) == TYPE_BOOL:
		auto_move = d["auto_move"]
	if d.has("auto_shop") and typeof(d["auto_shop"]) == TYPE_BOOL:
		auto_shop = d["auto_shop"]
	if d.has("auto_levelup") and typeof(d["auto_levelup"]) == TYPE_BOOL:
		auto_levelup = d["auto_levelup"]
	if d.has("auto_crate") and typeof(d["auto_crate"]) == TYPE_BOOL:
		auto_crate = d["auto_crate"]
	if d.has("evo_route") and typeof(d["evo_route"]) == TYPE_STRING:
		var r: String = d["evo_route"]
		if r in ["none", "mutation", "meca"]:
			evo_route = r
	if d.has("language_mode") and typeof(d["language_mode"]) == TYPE_STRING:
		var lm: String = d["language_mode"]
		if lm in ["auto", "zh", "en"]:
			language_mode = lm
	if d.has("temp_manual_override") and typeof(d["temp_manual_override"]) == TYPE_BOOL:
		temp_manual_override = d["temp_manual_override"]


func _save_settings() -> void:
	var data := {
		"enabled": enabled,
		"auto_move": auto_move,
		"auto_shop": auto_shop,
		"auto_levelup": auto_levelup,
		"auto_crate": auto_crate,
		"evo_route": evo_route,
		"language_mode": language_mode,
		"temp_manual_override": temp_manual_override,
	}
	var f := File.new()
	if f.open(SETTINGS_PATH, File.WRITE) != OK:
		return
	f.store_string(JSON.print(data, "\t"))
	f.close()


func _setup_hud() -> void:
	_hud_layer = CanvasLayer.new()
	_hud_layer.layer = 99
	add_child(_hud_layer)
	_hud_label = Label.new()
	_hud_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud_label.align = Label.ALIGN_RIGHT
	_hud_label.rect_size = Vector2(384, 28)
	_hud_label.add_color_override("font_color_shadow", Color(0, 0, 0, 0.85))
	_hud_label.add_constant_override("shadow_offset_x", 1)
	_hud_label.add_constant_override("shadow_offset_y", 1)
	_hud_label.hide()
	_hud_layer.add_child(_hud_label)


func _update_hud() -> void:
	if _hud_label == null or not is_instance_valid(_hud_label):
		return
	var scene = get_tree().current_scene
	if scene == null or get_tree().paused:
		_hud_label.hide()
		return
	var in_run: bool = (scene is Main) or _is_shop_scene(scene)
	if not in_run:
		_hud_label.hide()
		return
	_hud_label.visible = true
	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	_hud_label.rect_position = Vector2(vp_size.x - 400.0, vp_size.y - 62.0)
	_hud_label.rect_size = Vector2(384.0, 28.0)
	if _run_disabled_by_manual:
		_hud_label.text = tr_ui("hud_paused")
		_hud_label.add_color_override("font_color", Color(1.0, 0.78, 0.4))
	elif enabled:
		var flags := []
		if auto_move: flags.append(tr_ui("hud_move"))
		if auto_shop: flags.append(tr_ui("hud_shop"))
		if auto_levelup: flags.append(tr_ui("hud_levelup"))
		if auto_crate: flags.append(tr_ui("hud_crate"))
		var summary: String = PoolStringArray(flags).join("/") if not flags.empty() else tr_ui("hud_none")
		var route_tag: String = ""
		if evo_route == "mutation":
			route_tag = tr_ui("hud_route_mutation")
		elif evo_route == "meca":
			route_tag = tr_ui("hud_route_meca")
		_hud_label.text = tr_ui("hud_on_fmt") % [summary, route_tag]
		_hud_label.add_color_override("font_color", Color(0.7, 1.0, 0.76))
	else:
		_hud_label.text = tr_ui("hud_off")
		_hud_label.add_color_override("font_color", Color(0.85, 0.85, 0.85, 0.85))


func _is_shop_scene(scene) -> bool:
	if scene == null or not is_instance_valid(scene):
		return false
	return scene is BaseShop or (scene.has_method("_on_GoButton_pressed") and scene.has_method("_get_shop_items_container"))


func _input(event) -> void:
	if event is InputEventKey and event.pressed and not event.echo and (event.scancode == KEY_F8 or event.physical_scancode == KEY_F8):
		toggle_enabled()
		get_tree().set_input_as_handled()


func _physics_process(_delta: float) -> void:
	# PlayerMovementBehavior extension reads `current_move_vector` directly
	# (bypasses Input.action_press, which only supports unit-strength axis
	# components — diagonal moves stuttered). Just keep the vector updated.
	_update_hud()
	if get_tree().paused or not is_bot_active():
		current_move_vector = Vector2.ZERO
		return
	var scene = get_tree().current_scene
	if scene == null: return
	if scene is Main:
		_handle_combat(scene)
		return
	if _is_shop_scene(scene):
		current_move_vector = Vector2.ZERO
		if auto_shop:
			_handle_shop(scene)
		return
	current_move_vector = Vector2.ZERO
	_handle_overlay(scene)


# ───────────────────────────── combat ─────────────────────────────────────────

func _handle_combat(main) -> void:
	if not auto_move:
		current_move_vector = Vector2.ZERO
		_handle_overlay(main)
		return
	var state = _gather_combat_state(main)
	if state.empty():
		current_move_vector = Vector2.ZERO
		_handle_overlay(main)
		return
	var profile = _profiles.get_profile(state.get("character", ""))
	# Unified expected-HP arbiter runs cleanly at full 60Hz (no symmetry stall).
	current_move_vector = _field.compute_movement(state, profile)
	# Drive overlays that can fire mid-wave (level-up / crate).
	_handle_overlay(main)


func _gather_combat_state(main) -> Dictionary:
	var state = {
		"phase": "combat",
		"wave": RunData.current_wave,
		"character": _character_id(),
	}
	var es = main.get_node_or_null("EntitySpawner")
	if es == null: return state

	# Player (include mitigation & collision radius for expected-HP scoring)
	var player_mitigation: float = _compute_player_mitigation()
	var players = []
	for p in es._players:
		if not is_instance_valid(p) or p.dead: continue
		players.append({
			"x": p.global_position.x,
			"y": p.global_position.y,
			"hp": p.current_stats.health,
			"max_hp": p.max_stats.health,
			"speed": p.max_stats.speed,
			"r": _extract_unit_radius(p, _CONFIG_SCRIPT.ARB_PLAYER_RADIUS),
			"mitigation": player_mitigation,
		})
	state["players"] = players
	if not players.empty(): state["player"] = players[0]

	# Enemies / bosses / dashes / loot aliens / attached Pivot orbiters
	var wave_dmg_fallback: float = 8.0 + 2.0 * float(max(RunData.current_wave, 1))
	var enemies = []
	var bosses = []
	var dashes = []
	var loot_aliens = []
	var orbit_projs = []
	var unit_groups: Array = [[es.enemies, false, 22.0, wave_dmg_fallback], [es.bosses, true, 48.0, wave_dmg_fallback * 1.5]]
	for ug in unit_groups:
		var ulist = ug[0]
		var is_boss: bool = bool(ug[1])
		var def_r: float = float(ug[2])
		var def_dmg: float = float(ug[3])
		for u in ulist:
			if not is_instance_valid(u) or u.dead: continue
			if ("_pending_die" in u) and u._pending_die: continue
			# Skip allied charmed enemies.
			if u.has_method("get_charmed_by_player_index") and int(u.get_charmed_by_player_index()) != -1:
				continue
			# Collect attached Pivot-mounted orbiting projectiles (not in %EnemyProjectiles).
			_collect_pivot_orbiters(u, wave_dmg_fallback, orbit_projs)
			# Loot aliens flee and drop crates -> chase them instead of fleeing!
			if ("is_loot" in u) and u.is_loot:
				loot_aliens.append({"x": u.global_position.x, "y": u.global_position.y})
				continue
			var udmg: float = _extract_unit_damage(u, def_dmg)
			var urad: float = _extract_unit_radius(u, def_r)
			var uspd: float = _extract_unit_live_speed(u)
			# Dash corridor (charger winding up or mid-charge).
			var dash: Dictionary = _extract_dash_corridor(u, udmg, urad, uspd)
			if not dash.empty():
				dashes.append(dash)
				continue
			var uv: Vector2 = _extract_unit_vel(u, uspd)
			var entry: Dictionary = {
				"x": u.global_position.x,
				"y": u.global_position.y,
				"vx": uv.x,
				"vy": uv.y,
				"r": urad,
				"dmg": udmg,
				"hp": u.current_stats.health,
				"speed": uspd,
			}
			if is_boss:
				bosses.append(entry)
			else:
				enemies.append(entry)
	state["enemies"] = enemies
	state["bosses"] = bosses
	state["dashes"] = dashes
	state["loot_aliens"] = loot_aliens

	# Projectiles, timed AOEs (pillars/blades with animation clocks) & Lasers
	var projs = orbit_projs
	var aoes = []
	var lasers = []
	var projs_node = main.get_node_or_null("%EnemyProjectiles")
	if projs_node:
		for proj in projs_node.get_children():
			if not is_instance_valid(proj) or not proj.visible: continue
			if not proj.is_inside_tree(): continue
			if not ("global_position" in proj): continue
			if "delayAfterShot" in proj:
				var rot: float = float(proj.global_rotation) if "global_rotation" in proj else 0.0
				lasers.append({
					"x": proj.global_position.x,
					"y": proj.global_position.y,
					"dx": cos(rot),
					"dy": sin(rot),
					"dmg": _extract_proj_damage(proj, wave_dmg_fallback * 1.2),
				})
				continue
			var vel: Vector2 = Vector2.ZERO
			if "velocity" in proj and proj.velocity != null:
				vel = proj.velocity
			var pdmg: float = _extract_proj_damage(proj, wave_dmg_fallback)
			var anim = null
			if "_anim_player" in proj and proj._anim_player != null:
				anim = proj._anim_player
			elif proj.has_method("get_node_or_null"):
				anim = proj.get_node_or_null("AnimationPlayer")
			var has_playing_anim: bool = anim != null and is_instance_valid(anim) and anim.has_method("is_playing") and anim.is_playing() and anim.current_animation != ""
			var ap_prof: Dictionary = _aoe_profile(anim) if has_playing_anim else {"arm": _CONFIG_SCRIPT.ARB_AOE_ARM_FALLBACK, "disarm": _CONFIG_SCRIPT.ARB_AOE_DISARM_FALLBACK, "swept": false, "windowed": false}
			var now_t: float = float(anim.current_animation_position) if has_playing_anim else 0.0

			if vel.length_squared() < 100.0:
				var t_start: float = 0.0
				var t_end: float = _CONFIG_SCRIPT.ARB_HORIZON
				if has_playing_anim:
					t_start = max(0.0, float(ap_prof.get("arm", _CONFIG_SCRIPT.ARB_AOE_ARM_FALLBACK)) - now_t)
					t_end = max(0.0, float(ap_prof.get("disarm", _CONFIG_SCRIPT.ARB_AOE_DISARM_FALLBACK)) - now_t)
					if t_end <= 0.0:
						continue
				var segs: Array = _stationary_segments(proj, ap_prof)
				for seg in segs:
					var sp: Vector2 = seg[0]
					var sr: float = float(seg[1])
					aoes.append({
						"x": sp.x,
						"y": sp.y,
						"r": sr,
						"t_start": t_start,
						"t_end": t_end,
						"dmg": pdmg,
					})
			else:
				# Filter non-animated phantom projectiles whose hitbox is already disabled.
				if (not has_playing_anim or not bool(ap_prof.get("windowed", false))) and ("_hitbox" in proj) and proj._hitbox != null:
					var hb = proj._hitbox
					if ("active" in hb) and not hb.active:
						continue
					if hb.has_method("is_disabled") and hb.is_disabled():
						continue
				var pt_start: float = 0.0
				var pt_end: float = -1.0
				if has_playing_anim and bool(ap_prof.get("windowed", false)):
					pt_start = max(0.0, float(ap_prof.get("arm", 0.0)) - now_t)
					pt_end = max(0.0, float(ap_prof.get("disarm", 0.0)) - now_t)
					if pt_end <= 0.0:
						continue
				projs.append({
					"x": proj.global_position.x,
					"y": proj.global_position.y,
					"vx": vel.x,
					"vy": vel.y,
					"r": _extract_proj_radius(proj),
					"dmg": pdmg,
					"t_start": pt_start,
					"t_end": pt_end,
				})
	state["projectiles"] = projs
	state["aoes"] = aoes
	state["lasers"] = lasers

	# Hazards: enemy spawn telegraphs (active_births), acid puddles, petrol puddles & holes
	var hazards = []
	if "active_births" in es and es.active_births != null:
		for birth in es.active_births:
			if not is_instance_valid(birth) or not birth.visible: continue
			if not ("global_position" in birth): continue
			if ("type" in birth) and int(birth.type) != 0: continue
			if ("_current_time_before_spawn" in birth) and float(birth._current_time_before_spawn) > 0.9:
				continue
			hazards.append({
				"x": birth.global_position.x,
				"y": birth.global_position.y,
				"r": 48.0,
				"weight": 1.0,
			})
	if "_gpe_spawner" in main and main._gpe_spawner != null and "_gpe_container" in main._gpe_spawner:
		var gpe_container = main._gpe_spawner._gpe_container
		if gpe_container != null and is_instance_valid(gpe_container):
			for h in gpe_container.get_children():
				if not is_instance_valid(h) or not h.visible: continue
				if not ("global_position" in h): continue
				var is_acid: bool = ("damage_per_tick" in h)
				var is_petrol: bool = ("speed_malus" in h)
				var is_hole: bool = ("RADIUS_SIZE" in h)
				if not is_acid and not is_petrol and not is_hole: continue
				if h.has_method("is_active") and not h.is_active(): continue
				var sx: float = abs(float(h.scale.x)) if "scale" in h else 1.0
				var hr: float = 60.0 * sx
				var hw: float = 1.3
				if is_hole:
					hr = float(h.RADIUS_SIZE) if float(h.RADIUS_SIZE) > 0.0 else 65.0
					hw = 1.35
				else:
					hw = 1.3 if is_acid else 0.85
					if ("collision" in h) and h.collision != null and ("shape" in h.collision) and h.collision.shape != null and ("radius" in h.collision.shape):
						hr = float(h.collision.shape.radius) * sx
				hr = clamp(hr, 30.0, 160.0)
				hazards.append({
					"x": h.global_position.x,
					"y": h.global_position.y,
					"r": hr,
					"weight": hw,
				})
	var fcs = ZoneService.get("forbidden_circles")
	if typeof(fcs) == TYPE_ARRAY:
		for fc in fcs:
			var fpos = null
			var frad: float = 60.0
			if typeof(fc) == TYPE_ARRAY and fc.size() >= 2 and (fc[0] is Vector2):
				fpos = fc[0]
				frad = float(fc[1])
			elif typeof(fc) == TYPE_DICTIONARY and fc.has("pos") and (fc["pos"] is Vector2):
				fpos = fc["pos"]
				frad = float(fc.get("radius", 60.0))
			if fpos == null: continue
			var dup: bool = false
			for eh in hazards:
				if (Vector2(float(eh["x"]), float(eh["y"])) - fpos).length_squared() < 400.0:
					dup = true
					break
			if not dup:
				hazards.append({
					"x": fpos.x,
					"y": fpos.y,
					"r": clamp(frad, 30.0, 160.0),
					"weight": 1.35,
				})
	state["hazards"] = hazards

	# Player structures / turrets centroid (anchor for engineer-style play).
	var turret_sum: Vector2 = Vector2.ZERO
	var turret_count: int = 0
	if ("structures" in es) and es.structures != null:
		for st in es.structures:
			if not is_instance_valid(st): continue
			if ("dead" in st) and st.dead: continue
			if not ("global_position" in st): continue
			turret_sum += st.global_position
			turret_count += 1
	if turret_count > 0:
		var tc: Vector2 = turret_sum / float(turret_count)
		state["turret_anchor"] = {"x": tc.x, "y": tc.y}
	state["turret_count"] = turret_count

	# Loot
	var loot = []
	var mats = main.get_node_or_null("%Materials")
	if mats:
		for item in mats.get_children():
			if not is_instance_valid(item) or not item.visible: continue
			loot.append({"x": item.global_position.x, "y": item.global_position.y})
	state["loot"] = loot

	# Trees (neutral destructibles in EntitySpawner.neutrals) — built into auto_move.
	var trees = []
	if ("neutrals" in es) and es.neutrals != null:
		for n in es.neutrals:
			if not is_instance_valid(n): continue
			if ("dead" in n) and n.dead: continue
			if not ("global_position" in n): continue
			trees.append({"x": n.global_position.x, "y": n.global_position.y})
	state["trees"] = trees

	# Consumables (classify fruits, crates, poisoned fruits, and evo fruits)
	var cons = []
	var evo_targets = []
	var cons_node = main.get_node_or_null("%Consumables")
	if cons_node:
		for c in cons_node.get_children():
			if not is_instance_valid(c) or not c.visible: continue
			if not ("global_position" in c): continue
			var cid: String = ""
			if ("consumable_data" in c) and c.consumable_data != null and ("my_id" in c.consumable_data):
				cid = str(c.consumable_data.my_id)
			if cid == "consumable_poisoned_fruit":
				hazards.append({
					"x": c.global_position.x,
					"y": c.global_position.y,
					"r": 42.0,
					"weight": 1.0,
				})
				continue
			if cid == "mutant_consumable_fruit":
				if evo_route == "mutation":
					evo_targets.append({"x": c.global_position.x, "y": c.global_position.y})
				elif evo_route == "meca":
					hazards.append({
						"x": c.global_position.x,
						"y": c.global_position.y,
						"r": 48.0,
						"weight": 1.1,
					})
				continue
			if cid == "mutation_consumable_fruit":
				if evo_route == "mutation":
					evo_targets.append({"x": c.global_position.x, "y": c.global_position.y})
				continue
			if cid == "meca_consumable_fruit":
				if evo_route == "meca":
					evo_targets.append({"x": c.global_position.x, "y": c.global_position.y})
				elif evo_route == "mutation":
					hazards.append({
						"x": c.global_position.x,
						"y": c.global_position.y,
						"r": 48.0,
						"weight": 1.1,
					})
				continue
			if cid == "meca_parts_consumable":
				if evo_route == "meca":
					evo_targets.append({"x": c.global_position.x, "y": c.global_position.y})
				continue
			var is_crate: bool = (cid == "consumable_item_box" or cid == "consumable_legendary_item_box")
			cons.append({"x": c.global_position.x, "y": c.global_position.y, "is_crate": is_crate})
	state["consumables"] = cons
	state["evo_targets"] = evo_targets
	state["hazards"] = hazards

	# Weapons (with max_range — drives engagement distance)
	var weapons = []
	for w in RunData.get_player_weapons(0):
		if w == null or w.stats == null: continue
		weapons.append({
			"type": "ranged" if w.type == 1 else "melee",
			"max_range": w.stats.max_range,
			"damage": w.stats.damage,
			"cooldown": w.stats.cooldown,
		})
	state["weapons"] = weapons

	# Stand-still & moving buff flags (Soldier / Statue / Chameleon / Speedy etc)
	state["can_attack_while_moving"] = RunData.get_player_effect(Keys.can_attack_while_moving_hash, 0) > 0
	var stand_bonus: bool = false
	var k_snm = Keys.get("temp_stats_while_not_moving_hash")
	var k_esm = Keys.get("effect_stat_while_not_moving_hash")
	if k_snm != null and _extract_effect_nonempty(int(k_snm)):
		stand_bonus = true
	elif k_esm != null and _extract_effect_nonempty(int(k_esm)):
		stand_bonus = true
	state["has_stand_bonus"] = stand_bonus
	var moving_bonus: bool = false
	var k_sm = Keys.get("temp_stats_while_moving_hash")
	var k_em = Keys.get("effect_stat_while_moving_hash")
	if k_sm != null and _extract_effect_nonempty(int(k_sm)):
		moving_bonus = true
	elif k_em != null and _extract_effect_nonempty(int(k_em)):
		moving_bonus = true
	state["has_moving_bonus"] = moving_bonus

	# Arena (prefer actual EntitySpawner bounds, fallback to zone_data)
	if ("_zone_min_pos" in es) and ("_zone_max_pos" in es) and es._zone_min_pos != null and es._zone_max_pos != null and es._zone_max_pos.x > es._zone_min_pos.x and es._zone_max_pos.y > es._zone_min_pos.y:
		var zmin: Vector2 = es._zone_min_pos
		var zmax: Vector2 = es._zone_max_pos
		state["arena"] = {
			"min_x": zmin.x,
			"min_y": zmin.y,
			"max_x": zmax.x,
			"max_y": zmax.y,
			"width": zmax.x - zmin.x,
			"height": zmax.y - zmin.y,
		}
	else:
		var zone_data = _get_current_zone_data()
		var aw: float = float(zone_data.width * 64) if zone_data else 2048.0
		var ah: float = float(zone_data.height * 64) if zone_data else 1536.0
		state["arena"] = {
			"min_x": 0.0,
			"min_y": 0.0,
			"max_x": aw,
			"max_y": ah,
			"width": aw,
			"height": ah,
		}
	return state


func _extract_unit_live_speed(u) -> float:
	var spd: float = 0.0
	if ("current_stats" in u) and u.current_stats != null and ("speed" in u.current_stats):
		spd = float(u.current_stats.speed)
	if "bonus_speed" in u and u.bonus_speed != null:
		spd += float(u.bonus_speed)
	if "decaying_bonus_speed" in u and u.decaying_bonus_speed != null:
		spd += float(u.decaying_bonus_speed)
	return max(spd, 0.0)


func _extract_unit_vel(u, live_speed: float = -1.0) -> Vector2:
	if "linear_velocity" in u and u.linear_velocity != null:
		var lv: Vector2 = u.linear_velocity
		if lv.length() > 10.0:
			return lv
	if "_current_movement" in u and u._current_movement != null:
		var cm: Vector2 = u._current_movement
		if cm.length() > 0.05:
			var spd: float = live_speed if live_speed >= 0.0 else _extract_unit_live_speed(u)
			return cm.normalized() * spd
	return Vector2.ZERO


func _extract_dash_corridor(u, dmg: float, radius: float, live_speed: float) -> Dictionary:
	if not ("_current_attack_behavior" in u) or u._current_attack_behavior == null:
		return {}
	var beh = u._current_attack_behavior
	if not ("_charge_direction" in beh) or not ("charge_speed" in beh):
		return {}
	var in_flight: bool = ("_move_locked" in u) and bool(u._move_locked)
	var can_move: bool = ("_can_move" in u) and bool(u._can_move)
	var winding_up: bool = (not can_move) and (not in_flight)
	if not winding_up and not in_flight:
		return {}
	if winding_up and ("target_calculation_timing" in beh) and int(beh.target_calculation_timing) != 0:
		return {}
	var cdir = beh._charge_direction
	if not (cdir is Vector2) or cdir.length_squared() < 0.01:
		return {}
	var dir: Vector2 = cdir.normalized()
	var dash_speed: float = live_speed + (float(beh.charge_speed) if not in_flight else 0.0)
	var launch_delay: float = 0.0
	if winding_up and ("_animation_player" in u) and u._animation_player != null and is_instance_valid(u._animation_player):
		var anim = u._animation_player
		if anim.has_method("is_playing") and anim.is_playing():
			var ps: float = max(float(anim.playback_speed), 0.01)
			launch_delay = max(0.4 - float(anim.current_animation_position), 0.0) / ps
	var t_end: float = _CONFIG_SCRIPT.ARB_HORIZON
	if ("_unlock_move_timer" in beh) and beh._unlock_move_timer != null:
		var timer = beh._unlock_move_timer
		var left: float = float(timer.time_left) if in_flight else float(timer.wait_time)
		t_end = launch_delay + max(left, 0.0)
	return {
		"x": u.global_position.x,
		"y": u.global_position.y,
		"vx": dir.x * dash_speed,
		"vy": dir.y * dash_speed,
		"r": radius,
		"dmg": dmg,
		"t_start": launch_delay,
		"t_end": t_end,
	}


func _collect_pivot_orbiters(u, fallback_dmg: float, out: Array) -> void:
	var acc_speed: float = 1.0
	var acc = RunData.get("current_run_accessibility_settings")
	if acc != null and ("speed" in acc):
		acc_speed = float(acc.speed)
	for child in u.get_children():
		if not is_instance_valid(child): continue
		if not ("rotation_speed" in child) or not ("direction" in child): continue
		var omega: float = float(child.direction) * float(child.rotation_speed) * acc_speed
		var pivot_pos: Vector2 = child.global_position
		for orb in child.get_children():
			if not is_instance_valid(orb) or not orb.visible: continue
			if not ("global_position" in orb): continue
			if ("_hitbox" in orb) and orb._hitbox != null:
				var hb = orb._hitbox
				if ("active" in hb) and not hb.active: continue
				if hb.has_method("is_disabled") and hb.is_disabled(): continue
			var opos: Vector2 = orb.global_position
			var r_vec: Vector2 = opos - pivot_pos
			var vel: Vector2 = Vector2(-r_vec.y, r_vec.x) * omega
			var odmg: float = _extract_proj_damage(orb, fallback_dmg)
			var orad: float = _extract_proj_radius(orb)
			out.append({
				"x": opos.x,
				"y": opos.y,
				"vx": vel.x,
				"vy": vel.y,
				"r": orad,
				"dmg": odmg,
				"t_start": 0.0,
				"t_end": 0.35,
			})
			# Short lookahead point to cover curved arc drift.
			var mid_r: Vector2 = r_vec.rotated(omega * 0.25)
			var mid_pos: Vector2 = pivot_pos + mid_r
			out.append({
				"x": mid_pos.x,
				"y": mid_pos.y,
				"vx": 0.0,
				"vy": 0.0,
				"r": orad,
				"dmg": odmg,
				"t_start": 0.15,
				"t_end": 0.4,
			})


func _extract_unit_radius(u, default_r: float) -> float:
	if "radius" in u and u.radius != null:
		var rv: float = float(u.radius)
		if rv > 0.0:
			return rv
	if ("_hitbox" in u) and u._hitbox != null and ("_collision" in u._hitbox) and u._hitbox._collision != null and ("shape" in u._hitbox._collision) and u._hitbox._collision.shape != null:
		var sh = u._hitbox._collision.shape
		if sh is CircleShape2D:
			return float(sh.radius)
		if sh is RectangleShape2D:
			return max(float(sh.extents.x), float(sh.extents.y))
	return default_r


func _extract_unit_damage(u, fallback: float) -> float:
	if ("_hitbox" in u) and u._hitbox != null and ("damage" in u._hitbox):
		var hd: float = float(u._hitbox.damage)
		if hd > 0.0:
			return hd
	if ("current_stats" in u) and u.current_stats != null and ("damage" in u.current_stats):
		var sd: float = float(u.current_stats.damage)
		if sd > 0.0:
			return sd
	return fallback


func _extract_proj_radius(proj) -> float:
	if ("_hitbox" in proj) and proj._hitbox != null and ("_collision" in proj._hitbox) and proj._hitbox._collision != null and ("shape" in proj._hitbox._collision) and proj._hitbox._collision.shape != null:
		var sh = proj._hitbox._collision.shape
		if sh is CircleShape2D:
			return max(float(sh.radius), 4.0)
		if sh is RectangleShape2D:
			return max(max(float(sh.extents.x), float(sh.extents.y)), 4.0)
	return 10.0


func _extract_proj_damage(proj, fallback: float) -> float:
	if ("_hitbox" in proj) and proj._hitbox != null and ("damage" in proj._hitbox):
		var hd: float = float(proj._hitbox.damage)
		if hd > 0.0:
			return hd
	return fallback


func _compute_player_mitigation() -> float:
	var armor_raw = Utils.get_stat(Keys.generate_hash("stat_armor"), 0)
	var armor: float = float(armor_raw) if (typeof(armor_raw) == TYPE_INT or typeof(armor_raw) == TYPE_REAL) else 0.0
	var dodge_raw = Utils.get_stat(Keys.generate_hash("stat_dodge"), 0)
	var dodge_pct: float = float(dodge_raw) if (typeof(dodge_raw) == TYPE_INT or typeof(dodge_raw) == TYPE_REAL) else 0.0
	var cap_raw = RunData.get_player_effect(Keys.generate_hash("dodge_cap"), 0)
	var cap_pct: float = float(cap_raw) if (typeof(cap_raw) == TYPE_INT or typeof(cap_raw) == TYPE_REAL) else 60.0
	if cap_pct <= 0.0:
		cap_pct = 60.0
	var dodge: float = clamp(dodge_pct / 100.0, 0.0, cap_pct / 100.0)
	var armor_mult: float = 15.0 / (15.0 + armor) if armor >= 0.0 else (15.0 - 2.0 * armor) / (15.0 - armor)
	return clamp(armor_mult * (1.0 - dodge), 0.1, 2.0)


func _extract_effect_nonempty(hash_key: int) -> bool:
	var v = RunData.get_player_effect(hash_key, 0)
	if v == null:
		return false
	var t: int = typeof(v)
	if t == TYPE_ARRAY or t == TYPE_DICTIONARY:
		return not v.empty()
	if t == TYPE_BOOL:
		return v
	if t == TYPE_INT or t == TYPE_REAL:
		return float(v) != 0.0
	return false


func _held_value(keys: Array, at: float):
	var val = null
	for k in keys:
		if float(k[0]) <= at + 0.0001:
			val = k[1]
		else:
			break
	return val


func _aoe_profile(anim) -> Dictionary:
	var fallback: Dictionary = {
		"arm": _CONFIG_SCRIPT.ARB_AOE_ARM_FALLBACK,
		"disarm": _CONFIG_SCRIPT.ARB_AOE_DISARM_FALLBACK,
		"swept": false,
		"windowed": false,
	}
	if anim == null or not is_instance_valid(anim):
		return fallback
	var nm: String = str(anim.current_animation)
	if nm == "" or not anim.has_animation(nm):
		return fallback
	var track = anim.get_animation(nm)
	if track == null:
		return fallback
	var key: int = track.get_instance_id()
	if _aoe_window_cache.has(key):
		return _aoe_window_cache[key]

	var arm: float = -1.0
	var disarm: float = -1.0
	var pos_keys: Array = []
	var ext_keys: Array = []
	for ti in range(track.get_track_count()):
		var ttype: int = track.track_get_type(ti)
		if ttype == Animation.TYPE_METHOD:
			for ki in range(track.track_get_key_count(ti)):
				var when_t: float = float(track.track_get_key_time(ti, ki))
				var method_name: String = str(track.method_track_get_name(ti, ki))
				if method_name == "enable_hitbox":
					if arm < 0.0:
						arm = when_t
				elif method_name == "disable_hitbox" and arm >= 0.0 and disarm < 0.0:
					disarm = when_t
		elif ttype == Animation.TYPE_VALUE:
			var tpath: String = String(track.track_get_path(ti))
			if tpath.ends_with("Collision:position"):
				for ki in range(track.track_get_key_count(ti)):
					pos_keys.push_back([track.track_get_key_time(ti, ki), track.track_get_key_value(ti, ki)])
			elif tpath.ends_with("Collision:shape:extents"):
				for ki in range(track.track_get_key_count(ti)):
					ext_keys.push_back([track.track_get_key_time(ti, ki), track.track_get_key_value(ti, ki)])

	var prof: Dictionary = fallback.duplicate()
	if arm >= 0.0:
		prof["arm"] = arm
		prof["disarm"] = disarm if disarm >= 0.0 else float(track.length)
		prof["windowed"] = true

	if not pos_keys.empty() and not ext_keys.empty():
		var lo: Vector2 = Vector2(1e9, 1e9)
		var hi: Vector2 = Vector2(-1e9, -1e9)
		var seen: int = 0
		for k in pos_keys:
			var when2: float = float(k[0])
			if when2 < float(prof["arm"]) - 0.0001 or when2 > float(prof["disarm"]) + 0.0001:
				continue
			var c = k[1]
			var e = _held_value(ext_keys, when2)
			if e == null or not (c is Vector2) or not (e is Vector2):
				continue
			lo.x = min(lo.x, c.x - e.x)
			hi.x = max(hi.x, c.x + e.x)
			lo.y = min(lo.y, c.y - e.y)
			hi.y = max(hi.y, c.y + e.y)
			seen += 1
		if seen > 0:
			prof["swept"] = true
			prof["centre"] = (lo + hi) * 0.5
			prof["half"] = (hi - lo) * 0.5
	_aoe_window_cache[key] = prof
	return prof


func _stationary_segments(proj, prof: Dictionary) -> Array:
	var p_pos: Vector2 = proj.global_position
	var p_rot: float = float(proj.global_rotation) if "global_rotation" in proj else 0.0
	if not ("_hitbox" in proj) or proj._hitbox == null or not ("_collision" in proj._hitbox) or proj._hitbox._collision == null or proj._hitbox._collision.shape == null:
		return [[p_pos, 24.0]]
	var hb = proj._hitbox
	var col = hb._collision
	var base: Vector2 = hb.position + col.position
	var sh = col.shape

	if sh is RectangleShape2D:
		var half_long: float = float(sh.extents.x)
		var half_thin: float = float(sh.extents.y)
		if bool(prof.get("swept", false)):
			base = hb.position + prof["centre"]
			half_long = float(prof["half"].x)
			half_thin = float(prof["half"].y)
		var along: Vector2 = Vector2(1.0, 0.0)
		if half_thin > half_long:
			var tmp: float = half_long
			half_long = half_thin
			half_thin = tmp
			along = Vector2(0.0, 1.0)
		var n: int = int(clamp(ceil(half_long / max(half_thin, 1.0)), 1, _CONFIG_SCRIPT.ARB_BLADE_SEGMENTS_MAX))
		var r: float = max(half_thin, half_long / float(n)) * _CONFIG_SCRIPT.ARB_BLADE_MARGIN
		var out: Array = []
		for i in range(n):
			var t: float = -half_long + 2.0 * half_long * (float(i) + 0.5) / float(n)
			out.push_back([p_pos + (base + along * t).rotated(p_rot), r])
		return out

	var reach: float = _extract_proj_radius(proj)
	return [[p_pos + base.rotated(p_rot), min(reach * _CONFIG_SCRIPT.ARB_AOE_RADIUS_MULT, _CONFIG_SCRIPT.ARB_AOE_RADIUS_MAX)]]


# ───────────────────────────── shop ───────────────────────────────────────────

func _handle_shop(shop) -> void:
	current_move_vector = Vector2.ZERO
	var now = OS.get_ticks_msec() / 1000.0
	if now - _last_shop_action_at < ACTION_INTERVAL: return
	var state = _gather_shop_state(shop)
	if state.empty(): return
	var profile = _profiles.get_profile(state.get("character", ""))
	var action: Dictionary = _shop.decide_shop(state, profile)
	if action.empty() or action.get("type", "") == "shop_go":
		_shop_go(shop)
	else:
		_apply_shop_action(shop, action)
	_last_shop_action_at = now


func _gather_shop_state(shop) -> Dictionary:
	var gold: int = RunData.get_player_gold(0)
	var state = {
		"phase": "shop",
		"wave": RunData.current_wave,
		"gold": gold,
		"character": _character_id(),
	}
	var reroll_price: int = 0
	if "_reroll_price" in shop and shop._reroll_price.size() > 0:
		reroll_price = shop._reroll_price[0]
	state["reroll_price"] = reroll_price

	var items = []
	var container = shop._get_shop_items_container(0)
	if container != null:
		for i in container._shop_items.size():
			var node = container._shop_items[i]
			if node == null or not node.active or node.item_data == null: continue
			var data = node.item_data
			var entry = {
				"slot": i,
				"id": data.my_id,
				"price": node.value,
				"tier": data.tier,
				"category": _item_category(data),
				"affordable": gold >= node.value,
				"locked": node.locked,
				"effects": _effects_to_list(data.effects),
				"tags": _item_tags(data),
				"locks_weapons": _item_locks_weapons(data),
				"blocks_healing": _item_blocks_healing(data),
			}
			if data is WeaponData:
				entry["weapon_type"] = "ranged" if data.type == 1 else "melee"
				entry["weapon_id"] = data.weapon_id
				entry["sets"] = _weapon_sets(data)
				entry["upgrades"] = data.upgrades_into != null and data.tier + 1 <= RunData.get_player_effect(Keys.max_weapon_tier_hash, 0)
				entry["can_buy"] = container._can_weapon_be_bought(node)
				entry["usable"] = _weapon_usable(data)
				if data.stats != null:
					entry["damage"] = data.stats.damage
					entry["cooldown"] = data.stats.cooldown
					entry["scaling"] = _weapon_scaling(data.stats)
					entry["crit_chance"] = data.stats.crit_chance
					entry["crit_damage"] = data.stats.crit_damage
					entry["is_healing"] = data.stats.is_healing
			items.append(entry)
	state["shop_items"] = items
	state["build"] = _build_dict()
	return state


func _apply_shop_action(shop, action: Dictionary) -> void:
	match action.get("type", ""):
		"shop_buy":
			var slot: int = int(action.get("slot", -1))
			var container = shop._get_shop_items_container(0)
			if container != null and slot >= 0 and slot < container._shop_items.size():
				var node = container._shop_items[slot]
				if node != null and node.active:
					container.on_shop_item_buy_button_pressed(node)
		"shop_lock", "shop_unlock":
			var slot: int = int(action.get("slot", -1))
			var container = shop._get_shop_items_container(0)
			if container != null and slot >= 0 and slot < container._shop_items.size():
				var node = container._shop_items[slot]
				if node != null and node.active:
					node.change_lock_status(action["type"] == "shop_lock")
		"shop_reroll":
			shop._on_RerollButton_pressed(0)
		"shop_combine":
			var idx: int = int(action.get("index", -1))
			var weapons = RunData.get_player_weapons(0)
			if idx >= 0 and idx < weapons.size():
				shop._on_item_combine_button_pressed(weapons[idx], 0)
		"shop_sell":
			var idx: int = int(action.get("index", -1))
			var weapons = RunData.get_player_weapons(0)
			if idx >= 0 and idx < weapons.size():
				shop._on_item_discard_button_pressed(weapons[idx], 0)


func _shop_go(shop) -> void:
	# Brotato names the "next wave" button GoButton. Method takes a player index.
	if shop.has_method("_on_GoButton_pressed"):
		shop._on_GoButton_pressed(0)
	elif shop.has_method("_on_ContinueButton_pressed"):
		shop._on_ContinueButton_pressed()


# ───────────────────────── level-up / crate overlay ───────────────────────────

func _handle_overlay(scene) -> void:
	if not auto_crate and not auto_levelup:
		return
	var ui = _get_upgrades_ui(scene)
	if ui == null or not ui.visible:
		return
	var pc = ui._get_player_container(0) if ui.has_method("_get_player_container") else null
	if pc == null or not pc.visible:
		return

	var now = OS.get_ticks_msec() / 1000.0

	# Crate (item box from a chest): compatible with both 1.1.15 and 1.2.0.8.
	var showing_crate: bool = (pc.has_method("is_showing_item") and pc.is_showing_item()) or ("_items_container" in pc and pc._items_container != null and pc._items_container.visible)
	if showing_crate:
		if not auto_crate:
			return
		if now - _last_crate_action_at < ACTION_INTERVAL:
			return
		_handle_crate_overlay(pc)
		_last_crate_action_at = now
		return

	# Level-up
	if not auto_levelup:
		return
	if now - _last_levelup_action_at < ACTION_INTERVAL:
		return

	var uis: Array = []
	if pc.has_method("_get_upgrade_uis"):
		uis = pc._get_upgrade_uis()
	var options: Array = []
	for i in range(uis.size()):
		var u = uis[i]
		if u == null or not u.visible: continue
		var data = u.get("upgrade_data") if "upgrade_data" in u else null
		if data == null: continue
		options.append({
			"index": i,
			"effects": _effects_to_list(data.effects),
			"tier": data.tier if "tier" in data else 0,
		})
	if options.empty():
		return

	var lvl_reroll_price: int = 0
	var lvl_reroll_count: int = 0
	if pc.has_method("_on_RerollButton_pressed"):
		if "_reroll_price" in pc and pc.get("_reroll_price") != null:
			lvl_reroll_price = int(pc.get("_reroll_price"))
		if "_reroll_count" in pc and pc.get("_reroll_count") != null:
			lvl_reroll_count = int(pc.get("_reroll_count"))
	var profile = _profiles.get_profile(_character_id())
	var state = {
		"options": options,
		"wave": RunData.current_wave,
		"gold": RunData.get_player_gold(0),
		"reroll_price": lvl_reroll_price,
		"reroll_count": lvl_reroll_count,
		"build": _build_dict(),
	}
	var action: Dictionary = _shop.decide_levelup(state, profile)
	match action.get("type", ""):
		"levelup_choose":
			var idx: int = int(action.get("index", -1))
			if idx >= 0 and idx < uis.size():
				var data = uis[idx].get("upgrade_data") if "upgrade_data" in uis[idx] else null
				if data != null:
					pc._on_choose_button_pressed(data)
		"levelup_reroll":
			if pc.has_method("_on_RerollButton_pressed"):
				pc._on_RerollButton_pressed()
	_last_levelup_action_at = now


func _handle_crate_overlay(pc) -> void:
	# pc._item_data carries the offered item (weapon or item).
	var item_data = pc.get("_item_data") if "_item_data" in pc else null
	if item_data == null:
		# Consumables show up here too — let the game auto-take.
		if pc.has_method("_on_TakeButton_pressed"):
			pc._on_TakeButton_pressed()
		return
	var item := {
		"id": item_data.my_id if "my_id" in item_data else "",
		"tier": item_data.tier if "tier" in item_data else 0,
		"effects": _effects_to_list(item_data.effects) if "effects" in item_data else [],
		"tags": item_data.tags if "tags" in item_data and item_data.tags != null else [],
	}
	# Mark weapons separately so shop_strategy can check weapon restrictions.
	if item_data is WeaponData:
		item["category"] = "weapon"
		item["weapon_type"] = "ranged" if item_data.type == 1 else "melee"
		item["weapon_id"] = item_data.weapon_id if "weapon_id" in item_data else ""
		item["sets"] = _weapon_sets(item_data)
	else:
		item["category"] = "item"
	var profile = _profiles.get_profile(_character_id())
	var state = {
		"item": item,
		"wave": RunData.current_wave,
		"build": _build_dict(),
	}
	var action: Dictionary = _shop.decide_crate(state, profile)
	if action.get("type", "") == "crate_take" and pc.has_method("_on_TakeButton_pressed"):
		pc._on_TakeButton_pressed()
	elif pc.has_method("_on_DiscardButton_pressed"):
		pc._on_DiscardButton_pressed()


# ─────────────────────── shared helpers (ported from old mod) ─────────────────

func _get_active_player_container():
	var scene = get_tree().current_scene
	if scene == null: return null
	if scene.get("_entity_spawner") == null: return null
	var ui = _get_upgrades_ui(scene)
	if ui == null: return null
	if ui.has_method("_get_player_container"):
		return ui._get_player_container(0)
	return null


func _get_upgrades_ui(scene):
	if "_upgrades_ui" in scene: return scene._upgrades_ui
	if scene.has_method("get_node_or_null"):
		return scene.get_node_or_null("%UpgradesUI")
	return null


func _character_id() -> String:
	var c = RunData.get_player_character(0)
	return c.my_id if c != null else ""


func _get_current_zone_data():
	for zone in ZoneService.zones:
		if zone.my_id == RunData.current_zone:
			return zone
	if ZoneService.zones.size() > 0:
		return ZoneService.zones[0]
	return null


func _build_dict() -> Dictionary:
	var weapons = []
	for w in RunData.get_player_weapons(0):
		if w == null: continue
		var entry = {
			"id": w.my_id,
			"tier": w.tier,
			"type": "ranged" if w.type == 1 else "melee",
			"sets": _weapon_sets(w),
			"upgrades": w.upgrades_into != null and w.tier + 1 <= RunData.get_player_effect(Keys.max_weapon_tier_hash, 0),
			"index": RunData.get_player_weapons(0).find(w),
			"weapon_id": w.weapon_id,
		}
		if w.stats != null:
			entry["damage"] = w.stats.damage
			entry["cooldown"] = w.stats.cooldown
			entry["scaling"] = _weapon_scaling(w.stats)
			entry["crit_chance"] = w.stats.crit_chance
			entry["crit_damage"] = w.stats.crit_damage
			entry["is_healing"] = w.stats.is_healing
			entry["sell_value"] = ItemService.get_recycling_value(RunData.current_wave, w.value, 0, true)
		weapons.append(entry)
	return {
		"weapons": weapons,
		"stats": _current_stats(),
		"gain_mods": _stat_gain_mods(),
		"caps": _stat_caps(),
		"weapon_slots": RunData.get_player_effect(Keys.weapon_slot_hash, 0),
		"can_sell": not RunData.get_player_effect_bool(Keys.lock_current_weapons_hash, 0),
	}


func _weapon_sets(w) -> Array:
	var out = []
	if "sets" in w and w.sets != null:
		for s in w.sets:
			if s != null and "my_id" in s: out.append(s.my_id)
	return out


func _item_tags(data) -> Array:
	if "tags" in data and data.tags != null: return data.tags
	return []


func _item_locks_weapons(data) -> bool:
	if not ("effects" in data) or data.effects == null: return false
	for e in data.effects:
		if e == null: continue
		if "key" in e and e.key == "lock_current_weapons": return true
	return false


func _item_blocks_healing(data) -> bool:
	if not ("effects" in data) or data.effects == null: return false
	for e in data.effects:
		if e == null: continue
		if "key" in e and (e.key == "no_heal" or e.key == "dmg_when_heal"): return true
	return false


func _item_category(data) -> String:
	if data is WeaponData: return "weapon"
	return "item"


func _effects_to_list(effects) -> Array:
	var out = []
	if effects == null: return out
	for e in effects:
		if e == null: continue
		var entry = {"key": "", "value": 0, "sign": 3}
		if "key" in e: entry["key"] = e.key
		if "value" in e: entry["value"] = e.value
		if "effect_sign" in e: entry["sign"] = e.effect_sign
		out.append(entry)
	return out


func _current_stats() -> Dictionary:
	var out = {}
	for n in _STAT_NAMES:
		out["stat_" + n] = Utils.get_stat(Keys.generate_hash("stat_" + n), 0)
	return out


func _stat_caps() -> Dictionary:
	return {
		"stat_dodge": RunData.get_player_effect(Keys.generate_hash("dodge_cap"), 0),
		"stat_crit_chance": RunData.get_player_effect(Keys.generate_hash("crit_chance_cap"), 0),
		"stat_speed": RunData.get_player_effect(Keys.generate_hash("speed_cap"), 0),
	}


func _stat_gain_mods() -> Dictionary:
	var out = {}
	var c = RunData.get_player_character(0)
	if c == null: return out
	for eff in c.effects:
		if eff != null and "stats_modified" in eff and eff.stats_modified != null:
			for st in eff.stats_modified:
				out[st] = out.get(st, 0) + eff.value
	return out


func _weapon_scaling(stats) -> Array:
	var out = []
	if "scaling_stats" in stats and stats.scaling_stats != null:
		for s in stats.scaling_stats:
			if s.size() >= 2:
				var key = s[0]
				if typeof(key) == TYPE_INT:
					key = Keys.hash_to_string[key] if Keys.hash_to_string.has(key) else ""
				if key != "":
					out.append([key, s[1]])
	return out


func _weapon_usable(data) -> bool:
	var max_t = RunData.get_player_effect(Keys.max_weapon_tier_hash, 0)
	var min_t = RunData.get_player_effect(Keys.min_weapon_tier_hash, 0)
	if data.tier > max_t or data.tier < min_t: return false
	if RunData.get_player_effect_bool(Keys.no_melee_weapons_hash, 0) and data.type == 0: return false
	if RunData.get_player_effect_bool(Keys.no_ranged_weapons_hash, 0) and data.type == 1: return false
	return true
