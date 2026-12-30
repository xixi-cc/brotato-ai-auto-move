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
var auto_upgrade: bool = true
var auto_levelup: bool = true
var auto_crate: bool = true
var evo_route: String = "random"
var language_mode: String = "auto"
var temp_manual_override: bool = true

# Compatibility flag kept in sync with enabled and manual pause state.
var active: bool = true
var _run_disabled_by_manual: bool = false

# In-run route selection & wave tracking.
var _active_run_route: String = ""
var _route_prompted_for_run: bool = false
var _prev_trees: Dictionary = {}
var _recent_tree_drops: Array = []
var _last_wave_seen: int = -1

# Lightweight status HUD & Wave-1 route prompt popup.
var _hud_layer: CanvasLayer = null
var _hud_label: Label = null
var _last_hud_text: String = ""
var _last_hud_color: Color = Color(1, 1, 1, 1)
var _last_hud_pos: Vector2 = Vector2(-1, -1)
var _last_hud_visible: bool = false
var _route_popup: Control = null
var _route_popup_title: Label = null
var _route_popup_btns: Dictionary = {}

# Per-wave static enemy metadata cache (eliminates per-frame get_children / reflection).
var _unit_meta_cache: Dictionary = {}

# 20-frame cached tactical build snapshot (zero per-frame RunData reflection cost).
var _tac_cache_tick: int = -1000
var _tac_frame_idx: int = 0
var _tac_full_hp_fruit_benefit: bool = false
var _tac_explode_on_fruit: bool = false
var _tac_instant_mutant_attract: bool = false
var _tac_instant_meca_attract: bool = false
var _tac_has_puddle_buff: bool = false
var _tac_stand_value: float = 0.0
var _tac_gold_on_stand: bool = false
var _tac_has_stand_bonus: bool = false
var _tac_has_moving_bonus: bool = false
var _tac_est_dps: float = 25.0

# Opt-in lightweight combat telemetry (OFF by default; gated by flag file).
const TELEMETRY_FLAG_PATH := "user://xixi_enable_telemetry.flag"
const TELEMETRY_TIMESCALE_FLAG_PATH := "user://xixi_telemetry_timescale.flag"
const TELEMETRY_OUT_PATH := "user://xixi_telemetry.jsonl"
var _tel_enabled: bool = false
var _tel_timescale: float = 1.0
var _tel_wave_active: bool = false
var _tel_wave: int = -1
var _tel_prev_hp: float = -1.0
var _tel_prev_pos: Vector2 = Vector2.ZERO
var _tel_prev_cmd_dist: float = 0.0
var _tel_cmd_sum: float = 0.0
var _tel_actual_sum: float = 0.0
var _tel_frames: int = 0
var _tel_gather_sum_us: int = 0
var _tel_compute_sum_us: int = 0
var _tel_total_ms_samples: Array = []
var _tel_hits_total: int = 0
var _tel_hits_by: Dictionary = {}
var _tel_max_enemies: int = 0
var _tel_max_projs: int = 0
var _tel_trees_seen: Dictionary = {}
var _tel_trees_felled: int = 0
var _tel_low_fruits_seen: Dictionary = {}
var _tel_low_fruits_eaten: int = 0
var _tel_evo_tgt_seen: Dictionary = {}
var _tel_evo_tgt_eaten: int = 0
var _tel_evo_wrg_seen: Dictionary = {}
var _tel_evo_wrg_eaten: int = 0
var _tel_attract_r: float = 150.0
var _tel_last_seen_cons_pos: Dictionary = {}
var _tel_last_wave_survived: bool = true
var _tel_last_nearest: Dictionary = {}
var _tel_last_wave_time_left: float = 99.0

# Movement direction applied by player_movement_behavior_ext via the
# bot.current_move_vector path.
var current_move_vector: Vector2 = Vector2.ZERO

# Decision sub-systems (instantiated once). Use preload paths instead of
# class_name references so the script parses cleanly even before ModLoader
# has registered the mod's class_name table.
const _CONFIG_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/config.gd")
const _I18N_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/i18n.gd")
const _PROFILES_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/build_profiles.gd")
const _COMBAT_MODEL_SCRIPT = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/combat_model.gd")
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
	randomize()
	_load_settings()
	active = enabled
	_profiles = _PROFILES_SCRIPT.new()
	_shop = _SHOP_SCRIPT.new()
	_field = _FIELD_SCRIPT.new()
	_setup_hud()
	_refresh_telemetry_flags()
	ModLoaderLog.info("BotRunner ready (enabled=%s move=%s shop=%s upg=%s route=%s tel=%s)" % [
		str(enabled), str(auto_move), str(auto_shop), str(auto_upgrade), evo_route, str(_tel_enabled)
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
		"auto_upgrade":
			auto_upgrade = value
			auto_levelup = value
			auto_crate = value
		"auto_levelup":
			auto_levelup = value
			auto_upgrade = auto_levelup or auto_crate
		"auto_crate":
			auto_crate = value
			auto_upgrade = auto_levelup or auto_crate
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
	var norm: String = route
	if norm == "none":
		norm = "random"
	if not (norm in ["mutation", "meca", "random"]):
		return
	evo_route = norm
	if norm == "mutation" or norm == "meca":
		_active_run_route = norm
	elif _active_run_route != "":
		_active_run_route = "mutation" if (randi() % 2 == 0) else "meca"
	_save_settings()
	_update_hud()
	emit_signal("settings_changed")


func _get_active_evo_route() -> String:
	if _active_run_route == "mutation" or _active_run_route == "meca":
		return _active_run_route
	if evo_route == "mutation" or evo_route == "meca":
		_active_run_route = evo_route
		return _active_run_route
	_active_run_route = "mutation" if (randi() % 2 == 0) else "meca"
	return _active_run_route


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
	if d.has("auto_upgrade") and typeof(d["auto_upgrade"]) == TYPE_BOOL:
		auto_upgrade = d["auto_upgrade"]
		auto_levelup = auto_upgrade
		auto_crate = auto_upgrade
	else:
		if d.has("auto_levelup") and typeof(d["auto_levelup"]) == TYPE_BOOL:
			auto_levelup = d["auto_levelup"]
		if d.has("auto_crate") and typeof(d["auto_crate"]) == TYPE_BOOL:
			auto_crate = d["auto_crate"]
		auto_upgrade = auto_levelup or auto_crate
	if d.has("evo_route") and typeof(d["evo_route"]) == TYPE_STRING:
		var r: String = d["evo_route"]
		if r == "none":
			evo_route = "random"
		elif r in ["mutation", "meca", "random"]:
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
		"auto_upgrade": auto_upgrade,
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
	_hud_label.rect_size = Vector2(384, 34)
	if ResourceLoader.exists("res://resources/fonts/actual/base/font_26_outline.tres"):
		var hud_font = load("res://resources/fonts/actual/base/font_26_outline.tres")
		if hud_font != null:
			_hud_label.add_font_override("font", hud_font)
	_hud_label.add_color_override("font_color_shadow", Color(0, 0, 0, 0.85))
	_hud_label.add_constant_override("shadow_offset_x", 1)
	_hud_label.add_constant_override("shadow_offset_y", 1)
	_hud_label.hide()
	_hud_layer.add_child(_hud_label)
	_setup_route_popup()


func _make_route_btn_style(border_col: Color, bg_col: Color, border_w: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg_col
	sb.border_color = border_col
	sb.set_border_width_all(border_w)
	sb.set_corner_radius_all(8)
	sb.content_margin_left = 18
	sb.content_margin_right = 18
	sb.content_margin_top = 10
	sb.content_margin_bottom = 10
	return sb


func _setup_route_popup() -> void:
	_route_popup = Control.new()
	_route_popup.pause_mode = Node.PAUSE_MODE_PROCESS
	_route_popup.anchor_left = 0.0
	_route_popup.anchor_top = 0.0
	_route_popup.anchor_right = 1.0
	_route_popup.anchor_bottom = 1.0
	_route_popup.mouse_filter = Control.MOUSE_FILTER_STOP
	if ResourceLoader.exists("res://resources/themes/base_theme.tres"):
		var base_theme = load("res://resources/themes/base_theme.tres")
		if base_theme != null:
			_route_popup.theme = base_theme
	_route_popup.hide()
	_hud_layer.add_child(_route_popup)

	var title_font = null
	if ResourceLoader.exists("res://resources/fonts/actual/base/font_menus.tres"):
		title_font = load("res://resources/fonts/actual/base/font_menus.tres")
	var btn_font = null
	if ResourceLoader.exists("res://resources/fonts/actual/base/font_26_outline.tres"):
		btn_font = load("res://resources/fonts/actual/base/font_26_outline.tres")

	var dim := ColorRect.new()
	dim.anchor_left = 0.0
	dim.anchor_top = 0.0
	dim.anchor_right = 1.0
	dim.anchor_bottom = 1.0
	dim.color = Color(0.0, 0.0, 0.0, 0.52)
	_route_popup.add_child(dim)

	var center := CenterContainer.new()
	center.anchor_left = 0.0
	center.anchor_top = 0.0
	center.anchor_right = 1.0
	center.anchor_bottom = 1.0
	_route_popup.add_child(center)

	var panel := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.08, 0.11, 0.18, 0.97)
	sb.border_color = Color(0.32, 0.78, 0.94, 0.92)
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(12)
	sb.content_margin_left = 34
	sb.content_margin_right = 34
	sb.content_margin_top = 26
	sb.content_margin_bottom = 28
	panel.add_stylebox_override("panel", sb)
	center.add_child(panel)

	var vb := VBoxContainer.new()
	vb.add_constant_override("separation", 22)
	panel.add_child(vb)

	_route_popup_title = Label.new()
	_route_popup_title.align = Label.ALIGN_CENTER
	_route_popup_title.text = tr_ui("route_prompt")
	if title_font != null:
		_route_popup_title.add_font_override("font", title_font)
	_route_popup_title.add_color_override("font_color", Color(0.96, 0.98, 1.0))
	vb.add_child(_route_popup_title)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGN_CENTER
	hb.add_constant_override("separation", 18)
	vb.add_child(hb)

	var defs := [
		["mutation", "route_mutation", Color(0.76, 0.52, 0.98)],
		["meca", "route_meca", Color(0.30, 0.78, 0.98)],
		["random", "route_random", Color(0.45, 0.90, 0.65)],
	]
	_route_popup_btns.clear()
	for entry in defs:
		var rkey: String = entry[0]
		var tkey: String = entry[1]
		var accent: Color = entry[2]
		var btn := Button.new()
		btn.text = tr_ui(tkey)
		btn.rect_min_size = Vector2(152, 54)
		btn.focus_mode = Control.FOCUS_ALL
		if btn_font != null:
			btn.add_font_override("font", btn_font)
		var st_norm := _make_route_btn_style(accent, Color(0.13, 0.17, 0.26, 0.96), 2)
		var st_hi := _make_route_btn_style(accent.lightened(0.22), Color(0.20, 0.26, 0.39, 0.98), 3)
		var st_press := _make_route_btn_style(accent.lightened(0.35), Color(0.25, 0.33, 0.48, 1.0), 3)
		btn.add_stylebox_override("normal", st_norm)
		btn.add_stylebox_override("hover", st_hi)
		btn.add_stylebox_override("focus", st_hi)
		btn.add_stylebox_override("pressed", st_press)
		btn.add_color_override("font_color", Color(0.96, 0.98, 1.0))
		btn.add_color_override("font_color_hover", Color(1.0, 1.0, 1.0))
		btn.add_color_override("font_color_focus", Color(1.0, 1.0, 1.0))
		btn.add_color_override("font_color_pressed", Color(1.0, 1.0, 1.0))
		btn.connect("pressed", self, "_on_route_popup_choice", [rkey])
		hb.add_child(btn)
		_route_popup_btns[rkey] = [btn, tkey]


func _show_route_popup() -> void:
	if _route_popup == null or not is_instance_valid(_route_popup):
		return
	if is_instance_valid(_route_popup_title):
		_route_popup_title.text = tr_ui("route_prompt")
	for rkey in _route_popup_btns.keys():
		var pair: Array = _route_popup_btns[rkey]
		var btn: Button = pair[0]
		if is_instance_valid(btn):
			btn.text = tr_ui(str(pair[1]))
	_route_popup.show()
	get_tree().paused = true
	var focus_key: String = evo_route if _route_popup_btns.has(evo_route) else "random"
	if _route_popup_btns.has(focus_key):
		var fbtn: Button = _route_popup_btns[focus_key][0]
		if is_instance_valid(fbtn) and fbtn.is_inside_tree():
			fbtn.grab_focus()


func _on_route_popup_choice(choice: String) -> void:
	var norm: String = choice
	if not (norm in ["mutation", "meca", "random"]):
		norm = "random"
	evo_route = norm
	if norm == "random":
		_active_run_route = "mutation" if (randi() % 2 == 0) else "meca"
	else:
		_active_run_route = norm
	_route_prompted_for_run = true
	_save_settings()
	if _route_popup != null and is_instance_valid(_route_popup):
		_route_popup.hide()
	get_tree().paused = false
	_update_hud()
	emit_signal("settings_changed")


func _update_hud() -> void:
	if _hud_label == null or not is_instance_valid(_hud_label):
		return
	var scene = get_tree().current_scene
	if scene == null or get_tree().paused:
		if _last_hud_visible:
			_hud_label.hide()
			_last_hud_visible = false
		return
	var in_run: bool = (scene is Main) or _is_shop_scene(scene)
	if not in_run:
		if _last_hud_visible:
			_hud_label.hide()
			_last_hud_visible = false
		return
	if not _last_hud_visible:
		_hud_label.visible = true
		_last_hud_visible = true
	var vp_size: Vector2 = get_viewport().get_visible_rect().size
	var target_pos: Vector2 = Vector2(vp_size.x - 400.0, vp_size.y - 62.0)
	if target_pos != _last_hud_pos:
		_hud_label.rect_position = target_pos
		_hud_label.rect_size = Vector2(384.0, 28.0)
		_last_hud_pos = target_pos
	var next_txt: String = ""
	var next_col: Color = Color(0.85, 0.85, 0.85, 0.85)
	if _run_disabled_by_manual:
		next_txt = tr_ui("hud_ai_paused")
		next_col = Color(1.0, 0.78, 0.4)
	elif enabled:
		var route_txt: String = ""
		if _active_run_route == "mutation":
			route_txt = " · " + tr_ui("route_mutation")
		elif _active_run_route == "meca":
			route_txt = " · " + tr_ui("route_meca")
		next_txt = tr_ui("hud_ai_on") + route_txt
		next_col = Color(0.7, 1.0, 0.76)
	else:
		next_txt = tr_ui("hud_ai_off")
	if next_txt != _last_hud_text:
		_hud_label.text = next_txt
		_last_hud_text = next_txt
	if next_col != _last_hud_color:
		_hud_label.add_color_override("font_color", next_col)
		_last_hud_color = next_col


func _is_shop_scene(scene) -> bool:
	if scene == null or not is_instance_valid(scene):
		return false
	return scene is BaseShop or (scene.has_method("_on_GoButton_pressed") and scene.has_method("_get_shop_items_container"))


func _input(event) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if _route_popup != null and is_instance_valid(_route_popup) and _route_popup.visible:
			if event.scancode == KEY_1 or event.physical_scancode == KEY_1:
				_on_route_popup_choice("mutation")
				get_tree().set_input_as_handled()
				return
			if event.scancode == KEY_2 or event.physical_scancode == KEY_2:
				_on_route_popup_choice("meca")
				get_tree().set_input_as_handled()
				return
			if event.scancode == KEY_3 or event.physical_scancode == KEY_3:
				_on_route_popup_choice("random")
				get_tree().set_input_as_handled()
				return
			if event.scancode == KEY_ESCAPE or event.physical_scancode == KEY_ESCAPE:
				_on_route_popup_choice(evo_route)
				get_tree().set_input_as_handled()
				return
		if event.scancode == KEY_F8 or event.physical_scancode == KEY_F8:
			toggle_enabled()
			get_tree().set_input_as_handled()


func _physics_process(_delta: float) -> void:
	var scene = get_tree().current_scene
	if scene == null:
		current_move_vector = Vector2.ZERO
		_update_hud()
		return
	var is_main: bool = (scene is Main)
	var is_shop: bool = _is_shop_scene(scene)
	if not is_main and not is_shop:
		if _tel_wave_active:
			_tel_flush_wave()
		if _tel_enabled and Engine.time_scale != 1.0:
			Engine.time_scale = 1.0
		_route_prompted_for_run = false
		_active_run_route = ""
		_prev_trees.clear()
		_recent_tree_drops.clear()
		_unit_meta_cache.clear()
		_last_wave_seen = -1
		if _route_popup != null and is_instance_valid(_route_popup) and _route_popup.visible:
			_route_popup.hide()
		current_move_vector = Vector2.ZERO
		_update_hud()
		return
	if _route_popup != null and is_instance_valid(_route_popup) and _route_popup.visible:
		current_move_vector = Vector2.ZERO
		_update_hud()
		return
	if is_main:
		if RunData.current_wave != _last_wave_seen:
			if _tel_wave_active:
				_tel_flush_wave()
			_refresh_telemetry_flags()
			_prev_trees.clear()
			_recent_tree_drops.clear()
			_unit_meta_cache.clear()
			_tac_cache_tick = -1000
			_last_wave_seen = RunData.current_wave
		if not _route_prompted_for_run:
			var es_chk = scene.get_node_or_null("EntitySpawner")
			if RunData.current_wave == 1 and enabled:
				if es_chk != null and not es_chk._players.empty():
					current_move_vector = Vector2.ZERO
					_show_route_popup()
					_update_hud()
				return
			else:
				_get_active_evo_route()
				_route_prompted_for_run = true
	_update_hud()
	if get_tree().paused or not is_bot_active():
		if _tel_enabled and Engine.time_scale != 1.0:
			Engine.time_scale = 1.0
		current_move_vector = Vector2.ZERO
		return
	if is_main:
		if _tel_enabled and _tel_timescale > 1.0 and Engine.time_scale != _tel_timescale:
			Engine.time_scale = _tel_timescale
		_handle_combat(scene)
		return
	if is_shop:
		if _tel_wave_active:
			_tel_flush_wave()
		if _tel_enabled and Engine.time_scale != 1.0:
			Engine.time_scale = 1.0
		current_move_vector = Vector2.ZERO
		if auto_shop:
			_handle_shop(scene)
		return


# ───────────────────────────── combat ─────────────────────────────────────────

func _handle_combat(main) -> void:
	if not auto_move:
		current_move_vector = Vector2.ZERO
		_handle_overlay(main)
		return
	var t_g0: int = OS.get_ticks_usec() if _tel_enabled else 0
	var state = _gather_combat_state(main)
	if state.empty():
		current_move_vector = Vector2.ZERO
		_handle_overlay(main)
		return
	var t_c0: int = OS.get_ticks_usec() if _tel_enabled else 0
	var profile = _profiles.get_profile(state.get("character", ""))
	# Unified expected-HP arbiter runs cleanly at full 60Hz (zero-stutter scalar 2-stage).
	current_move_vector = _field.compute_movement(state, profile)
	if _tel_enabled:
		var t_c1: int = OS.get_ticks_usec()
		_tel_record_frame(state, current_move_vector, t_c0 - t_g0, t_c1 - t_c0, main)
	# Drive overlays that can fire mid-wave (level-up / crate).
	_handle_overlay(main)


func _gather_combat_state(main) -> Dictionary:
	var state = {
		"phase": "combat",
		"wave": RunData.current_wave,
		"character": _character_id(),
		"wave_time_left": 99.0,
	}
	var wt = main.get("_wave_timer")
	if wt == null and main.has_method("get_node_or_null"):
		wt = main.get_node_or_null("WaveTimer")
	if wt != null and is_instance_valid(wt) and ("time_left" in wt):
		state["wave_time_left"] = float(wt.time_left)
	var es = main.get_node_or_null("EntitySpawner")
	if es == null: return state

	# Refresh 20-frame tactical build snapshot (zero per-frame RunData reflection overhead).
	_tac_frame_idx += 1
	if _tac_frame_idx - _tac_cache_tick >= 20:
		_refresh_tactical_cache()
		_tac_cache_tick = _tac_frame_idx

	# Player (align player coordinate to Hurtbox/Collision center & compute ItemPickupArea offset)
	var player_mitigation: float = _compute_player_mitigation()
	var players = []
	var p0_pos: Vector2 = Vector2.ZERO
	var p_pick: Vector2 = Vector2.ZERO
	var pick_to_hurt: Vector2 = Vector2(0.0, 12.0)
	var has_p0: bool = false
	var p_hp: float = 1.0
	var p_max_hp: float = 1.0
	var p_hp_ratio: float = 1.0
	for p in es._players:
		if not is_instance_valid(p) or p.dead: continue
		var hurt_pos: Vector2 = p.global_position + Vector2(0.0, -12.0)
		var hb_col = p.get_node_or_null("Hurtbox/Collision")
		if hb_col != null and is_instance_valid(hb_col) and (hb_col is Node2D):
			hurt_pos = hb_col.global_position
		var pick_pos: Vector2 = p.global_position + Vector2(0.0, -24.0)
		var pk_col = p.get_node_or_null("ItemPickupArea/CollisionShape2D")
		if pk_col != null and is_instance_valid(pk_col) and (pk_col is Node2D):
			pick_pos = pk_col.global_position
		if not has_p0:
			p0_pos = hurt_pos
			p_pick = pick_pos
			pick_to_hurt = hurt_pos - pick_pos
			has_p0 = true
			p_hp = float(p.current_stats.health)
			p_max_hp = max(float(p.max_stats.health), 1.0)
			p_hp_ratio = clamp(p_hp / p_max_hp, 0.0, 1.0)
			if _tel_enabled:
				_tel_attract_r = _read_attract_radius(p)
		players.append({
			"x": hurt_pos.x,
			"y": hurt_pos.y,
			"hp": p.current_stats.health,
			"max_hp": p.max_stats.health,
			"speed": p.max_stats.speed,
			"r": _extract_unit_radius(p, _CONFIG_SCRIPT.ARB_PLAYER_RADIUS),
			"mitigation": player_mitigation,
		})
	state["players"] = players
	if not players.empty(): state["player"] = players[0]

	# Arena bounds (read early so aligned consumable coordinates stay inside playable bounds).
	var arena_min_x: float = 0.0
	var arena_min_y: float = 0.0
	var arena_max_x: float = 2048.0
	var arena_max_y: float = 1536.0
	if ("_zone_min_pos" in es) and ("_zone_max_pos" in es) and es._zone_min_pos != null and es._zone_max_pos != null and es._zone_max_pos.x > es._zone_min_pos.x and es._zone_max_pos.y > es._zone_min_pos.y:
		arena_min_x = float(es._zone_min_pos.x)
		arena_min_y = float(es._zone_min_pos.y)
		arena_max_x = float(es._zone_max_pos.x)
		arena_max_y = float(es._zone_max_pos.y)
	else:
		var zone_data_early = _get_current_zone_data()
		if zone_data_early != null:
			arena_max_x = float(zone_data_early.width * 64)
			arena_max_y = float(zone_data_early.height * 64)
	state["arena"] = {
		"min_x": arena_min_x,
		"min_y": arena_min_y,
		"max_x": arena_max_x,
		"max_y": arena_max_y,
		"width": arena_max_x - arena_min_x,
		"height": arena_max_y - arena_min_y,
	}

	# Enemies / bosses / dashes / loot aliens / priority targets / attached Pivot orbiters
	var wave_dmg_fallback: float = 8.0 + 2.0 * float(max(RunData.current_wave, 1))
	var enemies = []
	var bosses = []
	var dashes = []
	var loot_aliens = []
	var orbit_projs = []
	var priority_targets = []
	var best_prio_egg: Dictionary = {}
	var best_prio_egg_d2: float = 577600.0
	var best_prio_sup: Dictionary = {}
	var best_prio_sup_d2: float = 577600.0
	var near_crowd_cnt: int = 0
	var far_ne_entry: Dictionary = {}
	var far_ne_d2: float = 1e30
	var enemy_cull2: float = 980.0 * 980.0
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
			var uid: int = u.get_instance_id()
			var meta: Array
			if _unit_meta_cache.has(uid):
				meta = _unit_meta_cache[uid]
			else:
				var pivots: Array = []
				for ch in u.get_children():
					if is_instance_valid(ch) and ("rotation_speed" in ch) and ("direction" in ch):
						pivots.append(ch)
				var is_loot_u: bool = ("is_loot" in u) and bool(u.is_loot)
				var has_dash_u: bool = ("_current_attack_behavior" in u)
				var urad_c: float = _extract_unit_radius(u, def_r)
				var hb_c = u._hitbox if ("_hitbox" in u) else null
				var hb_col_c = hb_c._collision if (hb_c != null and is_instance_valid(hb_c) and ("_collision" in hb_c)) else null
				var prio_k: int = _classify_enemy_priority(u) if not is_boss else 0
				meta = [urad_c, is_loot_u, has_dash_u, pivots, hb_c, hb_col_c, prio_k]
				_unit_meta_cache[uid] = meta
			var upos: Vector2 = u.global_position
			var cached_col = meta[5]
			if cached_col != null and is_instance_valid(cached_col) and (cached_col is Node2D):
				upos = cached_col.global_position
			var ud2: float = (upos - p0_pos).length_squared() if has_p0 else 0.0
			if not is_boss and ud2 < 67600.0:
				near_crowd_cnt += 1
			# Loot aliens flee and drop crates -> always chase them!
			if bool(meta[1]):
				loot_aliens.append({"x": upos.x, "y": upos.y})
				continue
			var prio_kind: int = int(meta[6])
			if prio_kind == 2 and ud2 < best_prio_egg_d2:
				best_prio_egg_d2 = ud2
				best_prio_egg = {"x": upos.x, "y": upos.y, "kind": 2}
			elif prio_kind == 1 and ud2 < best_prio_sup_d2:
				best_prio_sup_d2 = ud2
				best_prio_sup = {"x": upos.x, "y": upos.y, "kind": 1}
			var cached_pivots: Array = meta[3]
			if not cached_pivots.empty() and ud2 <= 562500.0:
				_collect_pivot_orbiters_cached(cached_pivots, wave_dmg_fallback, orbit_projs)
			var urad: float = float(meta[0])
			var cached_hb = meta[4]
			var udmg: float = float(cached_hb.damage) if (cached_hb != null and is_instance_valid(cached_hb) and ("damage" in cached_hb) and float(cached_hb.damage) > 0.0) else _extract_unit_damage(u, def_dmg)
			var uspd: float = _extract_unit_live_speed(u)
			if bool(meta[2]) and not is_boss and ud2 <= enemy_cull2:
				var dash: Dictionary = _extract_dash_corridor(u, udmg, urad, uspd)
				if not dash.empty():
					dashes.append(dash)
					continue
			elif bool(meta[2]) and is_boss:
				var bdash: Dictionary = _extract_dash_corridor(u, udmg, urad, uspd)
				if not bdash.empty():
					dashes.append(bdash)
					continue
			if not is_boss and has_p0 and ud2 > enemy_cull2:
				if ud2 < far_ne_d2:
					far_ne_d2 = ud2
					far_ne_entry = {"x": upos.x, "y": upos.y, "vx": 0.0, "vy": 0.0, "r": urad, "dmg": udmg, "speed": uspd}
				continue
			var uv: Vector2 = _extract_unit_vel(u, uspd)
			var entry: Dictionary = {
				"x": upos.x,
				"y": upos.y,
				"vx": uv.x,
				"vy": uv.y,
				"r": urad,
				"dmg": udmg,
				"speed": uspd,
			}
			if is_boss:
				bosses.append(entry)
			else:
				enemies.append(entry)
	if enemies.empty() and bosses.empty() and not far_ne_entry.empty():
		enemies.append(far_ne_entry)
	if not best_prio_egg.empty():
		priority_targets.append(best_prio_egg)
	if not best_prio_sup.empty():
		priority_targets.append(best_prio_sup)
	state["enemies"] = enemies
	state["bosses"] = bosses
	state["dashes"] = dashes
	state["loot_aliens"] = loot_aliens
	state["priority_targets"] = priority_targets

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
			var p_pos: Vector2 = proj.global_position
			var pd2_chk: float = (p_pos - p0_pos).length_squared() if has_p0 else 0.0
			if vel.length_squared() < 100.0 and pd2_chk > 490000.0:
				continue
			if vel.length_squared() >= 100.0 and pd2_chk > 1000000.0:
				continue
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
				var proj_pos: Vector2 = proj.global_position
				if ("_hitbox" in proj) and proj._hitbox != null and ("_collision" in proj._hitbox) and proj._hitbox._collision != null and is_instance_valid(proj._hitbox._collision) and (proj._hitbox._collision is Node2D):
					proj_pos = proj._hitbox._collision.global_position
				projs.append({
					"x": proj_pos.x,
					"y": proj_pos.y,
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
				if is_petrol and not is_acid and _tac_has_puddle_buff: continue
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

	# Player structures / turrets centroid & sustain zones (HealingTurret / Garden).
	var turret_sum: Vector2 = Vector2.ZERO
	var turret_count: int = 0
	var sustain_zones: Array = []
	if ("structures" in es) and es.structures != null:
		for st in es.structures:
			if not is_instance_valid(st): continue
			if ("dead" in st) and st.dead: continue
			if not ("global_position" in st): continue
			var st_pos: Vector2 = st.global_position
			turret_sum += st_pos
			turret_count += 1
			var st_id: String = (str(st.filename) + " " + str(st.name)).to_lower()
			if ("healing" in st_id) or ("garden" in st_id):
				sustain_zones.append({"x": st_pos.x, "y": st_pos.y, "r": 140.0, "kind": "heal"})
	if turret_count > 0:
		var tc: Vector2 = turret_sum / float(turret_count)
		state["turret_anchor"] = {"x": tc.x, "y": tc.y}
	state["turret_count"] = turret_count

	# Friendly pets: DinoEgg bodyguard, DocMoth buff/heal zone, HungryHungryDinosaur detector.
	var guard_eggs: Array = []
	var has_hungry_dino: bool = false
	if ("pets" in es) and es.pets != null:
		for pt in es.pets:
			if not is_instance_valid(pt): continue
			if ("dead" in pt) and pt.dead: continue
			if not ("global_position" in pt): continue
			var pt_id: String = (str(pt.filename) + " " + str(pt.name)).to_lower()
			if "hungry_hungry_dinosaur" in pt_id:
				has_hungry_dino = true
			elif "dino_egg" in pt_id:
				var epos: Vector2 = pt.global_position
				var egg_hp: float = 1.0
				if ("current_stats" in pt) and pt.current_stats != null and ("max_stats" in pt) and pt.max_stats != null:
					if ("health" in pt.current_stats) and ("health" in pt.max_stats) and float(pt.max_stats.health) > 0.0:
						egg_hp = clamp(float(pt.current_stats.health) / float(pt.max_stats.health), 0.0, 1.0)
				var threatened: bool = false
				for en in enemies:
					var edx_g: float = float(en["x"]) - epos.x
					var edy_g: float = float(en["y"]) - epos.y
					if edx_g * edx_g + edy_g * edy_g <= 78400.0:
						threatened = true
						break
				guard_eggs.append({"x": epos.x, "y": epos.y, "hp_ratio": egg_hp, "threatened": threatened})
			elif "doc_moth" in pt_id:
				sustain_zones.append({"x": pt.global_position.x, "y": pt.global_position.y, "r": 155.0, "kind": "moth"})
	state["guard_eggs"] = guard_eggs
	state["sustain_zones"] = sustain_zones
	state["has_hungry_dino"] = has_hungry_dino

	# Loot (O(N) nearest-only scan — allocates at most 1 Dictionary instead of 300+)
	var loot = []
	var mats = main.get_node_or_null("%Materials")
	if mats and has_p0:
		var best_md2: float = 270400.0
		var best_mpos: Vector2 = Vector2.ZERO
		var found_m: bool = false
		for item in mats.get_children():
			if not is_instance_valid(item) or not item.visible: continue
			var mpos: Vector2 = item.global_position
			var md2: float = (mpos - p0_pos).length_squared()
			if md2 < best_md2:
				best_md2 = md2
				best_mpos = mpos
				found_m = true
		if found_m:
			loot.append({"x": best_mpos.x, "y": best_mpos.y})
	state["loot"] = loot

	# Trees (neutral destructibles in EntitySpawner.neutrals) — built into auto_move.
	var now_sec: float = float(OS.get_ticks_msec()) / 1000.0
	var trees = []
	var cur_trees: Dictionary = {}
	if ("neutrals" in es) and es.neutrals != null:
		for n in es.neutrals:
			if not is_instance_valid(n): continue
			if ("dead" in n) and n.dead: continue
			if not ("global_position" in n): continue
			var nid: int = n.get_instance_id()
			cur_trees[nid] = n.global_position
			var thp_ratio: float = 1.0
			if ("current_stats" in n) and n.current_stats != null and ("max_stats" in n) and n.max_stats != null:
				if ("health" in n.current_stats) and ("health" in n.max_stats) and float(n.max_stats.health) > 0.0:
					thp_ratio = clamp(float(n.current_stats.health) / float(n.max_stats.health), 0.0, 1.0)
			trees.append({"x": n.global_position.x, "y": n.global_position.y, "hp_ratio": thp_ratio})
	for old_id in _prev_trees.keys():
		if not cur_trees.has(old_id):
			var old_pos: Vector2 = _prev_trees[old_id]
			_recent_tree_drops.append({
				"x": old_pos.x,
				"y": old_pos.y,
				"expire_at": now_sec + _CONFIG_SCRIPT.ARB_TREE_DROP_TTL,
			})
	_prev_trees = cur_trees
	state["trees"] = trees

	# Consumables (merge %Consumables and main._consumables; align to ItemPickupArea offset; full-HP discipline).
	var cons = []
	var evo_targets = []
	var seen_cons: Dictionary = {}
	var raw_cons: Array = []
	var cons_node = main.get_node_or_null("%Consumables")
	if cons_node != null:
		for ch in cons_node.get_children():
			raw_cons.append(ch)
	var arr_cons = main.get("_consumables")
	if typeof(arr_cons) == TYPE_ARRAY:
		for ac in arr_cons:
			raw_cons.append(ac)
	var active_route: String = _get_active_evo_route()
	var is_full_hp: bool = (p_hp >= p_max_hp - 0.5)
	var cur_time_left: float = float(state["wave_time_left"])
	for c in raw_cons:
		if not is_instance_valid(c): continue
		if ("visible" in c) and not c.visible: continue
		if not ("global_position" in c): continue
		var cid_inst: int = c.get_instance_id()
		if seen_cons.has(cid_inst): continue
		seen_cons[cid_inst] = true
		if c.get("already_picked_up"): continue
		var c_raw_pos: Vector2 = c.global_position
		if c.get("attracted_by") != null and (c_raw_pos - p_pick).length_squared() < 8100.0:
			continue
		var c_aligned: Vector2 = Vector2(
			c_raw_pos.x + pick_to_hurt.x,
			clamp(c_raw_pos.y + pick_to_hurt.y, arena_min_y + 22.0, arena_max_y - 22.0)
		)
		var cd = c.get("consumable_data")
		var cid: String = ""
		var cname: String = ""
		var attracted_end: bool = false
		if cd != null:
			if "my_id" in cd:
				cid = str(cd.my_id).to_lower()
			if "name" in cd:
				cname = str(cd.name).to_lower()
			var ae = cd.get("attracted_at_end_of_wave")
			if ae != null:
				attracted_end = bool(ae)
		if ("poisoned" in cid) or ("poisoned" in cname):
			hazards.append({
				"x": c_aligned.x,
				"y": c_aligned.y,
				"r": 42.0,
				"weight": 1.0,
			})
			continue
		if cid == "mutant_consumable_fruit" or cid == "mutation_consumable_fruit" or ("mutant" in cid) or ("mutation" in cid):
			if active_route == "mutation":
				evo_targets.append({"x": c_aligned.x, "y": c_aligned.y, "attracted_at_end": attracted_end})
				if _tel_enabled:
					_tel_evo_tgt_seen[cid_inst] = true
			elif cid == "mutant_consumable_fruit":
				var opp_hr: float = max(58.0, _tel_attract_r * 0.45) if _tac_instant_mutant_attract else 36.0
				hazards.append({
					"x": c_aligned.x,
					"y": c_aligned.y,
					"r": opp_hr,
					"weight": 2.6,
				})
				if _tel_enabled:
					_tel_evo_wrg_seen[cid_inst] = true
			continue
		if cid == "meca_consumable_fruit" or cid == "meca_parts_consumable" or ("meca" in cid):
			if active_route == "meca":
				evo_targets.append({"x": c_aligned.x, "y": c_aligned.y, "attracted_at_end": attracted_end})
				if _tel_enabled:
					_tel_evo_tgt_seen[cid_inst] = true
			elif cid == "meca_consumable_fruit":
				var opp_mhr: float = max(58.0, _tel_attract_r * 0.45) if _tac_instant_meca_attract else 36.0
				hazards.append({
					"x": c_aligned.x,
					"y": c_aligned.y,
					"r": opp_mhr,
					"weight": 2.6,
				})
				if _tel_enabled:
					_tel_evo_wrg_seen[cid_inst] = true
			continue
		var is_crate: bool = ("item_box" in cid)
		if is_crate:
			cons.append({"x": c_aligned.x, "y": c_aligned.y, "is_crate": true})
		elif is_full_hp:
			var want_boom: bool = false
			if _tac_explode_on_fruit:
				if cur_time_left < 4.5:
					want_boom = true
				else:
					for en_b in enemies:
						var ebx: float = float(en_b["x"]) - c_raw_pos.x
						var eby: float = float(en_b["y"]) - c_raw_pos.y
						if ebx * ebx + eby * eby <= 57600.0:
							want_boom = true
							break
			if _tac_full_hp_fruit_benefit or want_boom:
				cons.append({"x": c_aligned.x, "y": c_aligned.y, "is_crate": false, "full_hp_buff": true})
			else:
				# Preserve ground fruit when full HP with no benefit item (or for HungryHungryDinosaur).
				hazards.append({
					"x": c_aligned.x,
					"y": c_aligned.y,
					"r": 30.0,
					"weight": 1.05 if has_hungry_dino else 0.55,
				})
		else:
			cons.append({"x": c_aligned.x, "y": c_aligned.y, "is_crate": false})

	# Prune expired tree-drop markers or markers superseded by a visible consumable nearby.
	var alive_drops: Array = []
	for td in _recent_tree_drops:
		if now_sec >= float(td.get("expire_at", 0.0)):
			continue
		var tpos: Vector2 = Vector2(float(td["x"]), float(td["y"]))
		var replaced: bool = false
		for cc in cons:
			if (Vector2(float(cc["x"]), float(cc["y"])) - tpos).length_squared() < 7225.0:
				replaced = true
				break
		if not replaced:
			for ec in evo_targets:
				if (Vector2(float(ec["x"]), float(ec["y"])) - tpos).length_squared() < 7225.0:
					replaced = true
					break
		if not replaced:
			alive_drops.append(td)
	_recent_tree_drops = alive_drops
	var aligned_drops: Array = []
	for atd in _recent_tree_drops:
		aligned_drops.append({
			"x": float(atd["x"]) + pick_to_hurt.x,
			"y": clamp(float(atd["y"]) + pick_to_hurt.y, arena_min_y + 22.0, arena_max_y - 22.0),
		})
	state["recent_tree_drops"] = aligned_drops
	state["consumables"] = cons
	state["evo_targets"] = evo_targets
	state["hazards"] = hazards
	state["full_hp_fruit_benefit"] = _tac_full_hp_fruit_benefit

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

	# Stand-still, moving buff flags & calibrated aggression (20-frame cached).
	state["can_attack_while_moving"] = RunData.get_player_effect(Keys.can_attack_while_moving_hash, 0) > 0
	state["has_stand_bonus"] = _tac_has_stand_bonus
	state["stand_value"] = _tac_stand_value
	state["gold_on_stand"] = _tac_gold_on_stand
	state["has_moving_bonus"] = _tac_has_moving_bonus

	var aggr: float = 0.0
	if p_hp_ratio >= 0.60 and near_crowd_cnt < 8:
		var hp_factor: float = clamp((p_hp_ratio - 0.58) / 0.34, 0.0, 1.0)
		var eff_hit_ref: float = max(wave_dmg_fallback * player_mitigation, 1.0)
		var tank_factor: float = clamp((p_hp / eff_hit_ref - 3.0) / 4.5, 0.0, 1.0)
		var ref_enemy_hp: float = 12.0 + 9.0 * float(max(RunData.current_wave, 1))
		var kill_factor: float = clamp((1.65 - ref_enemy_hp / max(_tac_est_dps, 1.0)) / 1.25, 0.0, 1.0)
		var crowd_damp: float = clamp(1.0 - float(max(near_crowd_cnt - 3, 0)) * 0.18, 0.0, 1.0)
		aggr = clamp(hp_factor * (0.45 * tank_factor + 0.55 * kill_factor) * crowd_damp, 0.0, 1.0)
	state["aggression"] = aggr
	return state


func _refresh_tactical_cache() -> void:
	_tac_full_hp_fruit_benefit = _any_effect_key_nonempty([
		"consumable_stats_while_max_hash",
		"effect_consumable_stat_while_max_hash",
		"effect_consumable_stat_while_max_limited_hash",
		"temp_consumable_stats_while_max_hash",
		"decaying_stats_on_consumable_hash",
		"stats_on_fruit_hash",
	])
	_tac_explode_on_fruit = _any_effect_key_nonempty([
		"explode_on_consumable_hash",
		"explode_on_consumable_burning_hash",
	])
	_tac_instant_mutant_attract = _any_effect_key_nonempty(["instant_mutant_fruit_attracting_hash"])
	_tac_instant_meca_attract = _any_effect_key_nonempty(["instant_meca_fruit_attracting_hash"])
	_tac_has_puddle_buff = _any_effect_key_nonempty(["temp_stats_while_being_in_puddle_hash"])

	var stand_val: float = 0.0
	var gold_stand: bool = _any_effect_key_nonempty(["effect_gold_while_not_moving_hash"])
	if gold_stand:
		stand_val += 1.55
	var snm_pts: float = _sum_effect_magnitude("temp_stats_while_not_moving_hash") + _sum_effect_magnitude("effect_stat_while_not_moving_hash")
	if snm_pts > 0.0:
		stand_val += clamp(snm_pts / 18.0, 0.45, 1.35)
	_tac_gold_on_stand = gold_stand
	_tac_stand_value = stand_val
	_tac_has_stand_bonus = stand_val > 0.0

	_tac_has_moving_bonus = _any_effect_key_nonempty([
		"temp_stats_while_moving_hash",
		"effect_stat_while_moving_hash",
		"effect_gold_while_moving_hash",
		"effect_structure_attack_speed_while_moving_hash",
	])

	var b: Dictionary = _build_dict()
	_tac_est_dps = max(_COMBAT_MODEL_SCRIPT.total_dps(b.get("weapons", []), b.get("stats", {})), 1.0)


func _any_effect_key_nonempty(key_names: Array) -> bool:
	for kn in key_names:
		var hk = Keys.get(str(kn))
		if hk != null and _extract_effect_nonempty(int(hk)):
			return true
	return false


func _sum_effect_magnitude(key_name: String) -> float:
	var hk = Keys.get(key_name)
	if hk == null:
		return 0.0
	var v = RunData.get_player_effect(int(hk), 0)
	if v == null:
		return 0.0
	var t: int = typeof(v)
	if t == TYPE_INT or t == TYPE_REAL:
		return abs(float(v))
	var acc: float = 0.0
	if t == TYPE_ARRAY:
		for item in v:
			if typeof(item) == TYPE_ARRAY and item.size() >= 2:
				if typeof(item[1]) == TYPE_INT or typeof(item[1]) == TYPE_REAL:
					acc += abs(float(item[1]))
			elif typeof(item) == TYPE_DICTIONARY and item.has("value"):
				var iv = item["value"]
				if typeof(iv) == TYPE_INT or typeof(iv) == TYPE_REAL:
					acc += abs(float(iv))
			elif typeof(item) == TYPE_INT or typeof(item) == TYPE_REAL:
				acc += abs(float(item))
	elif t == TYPE_DICTIONARY:
		for dk in v.keys():
			var dv = v[dk]
			if typeof(dv) == TYPE_INT or typeof(dv) == TYPE_REAL:
				acc += abs(float(dv))
	return acc


func _classify_enemy_priority(u) -> int:
	var eid: String = ""
	if "enemy_id" in u and u.enemy_id != null:
		eid = str(u.enemy_id).to_lower()
	var fn: String = str(u.filename).to_lower() if ("filename" in u and u.filename != null) else ""
	var tag: String = eid + " " + fn
	if ("dino_egg" in tag) or ("slasher_egg" in tag) or ("infected_slasher_egg" in tag):
		return 2
	var sup_ids := [
		"corrupted_buffer", "buffer", "healer", "bloated_spawner", "spawner",
		"harpymimus_looter", "looter", "evil_mob", "diplocaulus", "diplodocus",
		"silesaurus", "alamosaurus", "spider_crab", "mom", "monk",
	]
	for sid in sup_ids:
		if sid in tag:
			return 1
	return 0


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


func _collect_pivot_orbiters_cached(pivots: Array, fallback_dmg: float, out: Array) -> void:
	var acc_speed: float = 1.0
	var acc = RunData.get("current_run_accessibility_settings")
	if acc != null and ("speed" in acc):
		acc_speed = float(acc.speed)
	for child in pivots:
		if not is_instance_valid(child): continue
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


func _collect_pivot_orbiters(u, fallback_dmg: float, out: Array) -> void:
	var pivots: Array = []
	for child in u.get_children():
		if is_instance_valid(child) and ("rotation_speed" in child) and ("direction" in child):
			pivots.append(child)
	if not pivots.empty():
		_collect_pivot_orbiters_cached(pivots, fallback_dmg, out)


func _extract_unit_radius(u, default_r: float) -> float:
	if "radius" in u and u.radius != null:
		var rv: float = float(u.radius)
		if rv > 0.0:
			return rv
	if ("_hitbox" in u) and u._hitbox != null and ("_collision" in u._hitbox) and u._hitbox._collision != null and ("shape" in u._hitbox._collision) and u._hitbox._collision.shape != null:
		var col = u._hitbox._collision
		var sh = col.shape
		var sc: float = 1.0
		if col is Node2D:
			sc = clamp(max(abs(float(col.global_scale.x)), abs(float(col.global_scale.y))), 0.5, 4.0)
		if sh is CircleShape2D:
			return float(sh.radius) * sc
		if sh is RectangleShape2D:
			return max(float(sh.extents.x), float(sh.extents.y)) * sc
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
		var col = proj._hitbox._collision
		var sh = col.shape
		var sc: float = 1.0
		if col is Node2D:
			sc = clamp(max(abs(float(col.global_scale.x)), abs(float(col.global_scale.y))), 0.5, 4.0)
		if sh is CircleShape2D:
			return max(float(sh.radius) * sc, 4.0)
		if sh is RectangleShape2D:
			return max(max(float(sh.extents.x), float(sh.extents.y)) * sc, 4.0)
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


# ─────────────────────── opt-in local combat telemetry ────────────────────────

func _refresh_telemetry_flags() -> void:
	var f := File.new()
	_tel_enabled = f.file_exists(TELEMETRY_FLAG_PATH)
	_tel_timescale = 1.0
	if _tel_enabled and f.file_exists(TELEMETRY_TIMESCALE_FLAG_PATH):
		if f.open(TELEMETRY_TIMESCALE_FLAG_PATH, File.READ) == OK:
			var raw: String = f.get_as_text().strip_edges()
			f.close()
			if raw.is_valid_float():
				_tel_timescale = clamp(float(raw), 1.0, 2.0)


func _read_attract_radius(player) -> float:
	if player == null or not is_instance_valid(player):
		return 150.0
	var area = player.get_node_or_null("ItemAttractArea/CollisionShape2D")
	if area != null and ("shape" in area) and area.shape != null and ("radius" in area.shape):
		var sc: float = 1.0
		if area is Node2D:
			sc = max(abs(float(area.global_scale.x)), abs(float(area.global_scale.y)))
		return float(area.shape.radius) * sc
	return 150.0


func _tel_append_jsonl(record: Dictionary) -> void:
	var f := File.new()
	if f.file_exists(TELEMETRY_OUT_PATH):
		if f.open(TELEMETRY_OUT_PATH, File.READ_WRITE) != OK:
			return
		f.seek_end()
	else:
		if f.open(TELEMETRY_OUT_PATH, File.WRITE) != OK:
			return
	f.store_line(JSON.print(record))
	f.close()


func _tel_nearest_threat(ppos: Vector2, state: Dictionary) -> Dictionary:
	var best: Dictionary = {"type": "none", "dist": -1.0, "r": 0.0, "spd": 0.0}
	var best_sd: float = 1e30
	var groups := [
		["mob", state.get("enemies", [])],
		["boss", state.get("bosses", [])],
		["proj", state.get("projectiles", [])],
		["dash", state.get("dashes", [])],
		["aoe", state.get("aoes", [])],
		["hazard", state.get("hazards", [])],
	]
	for g in groups:
		var tname: String = str(g[0])
		var lst: Array = g[1]
		for obj in lst:
			var ox: float = float(obj.get("x", 0.0))
			var oy: float = float(obj.get("y", 0.0))
			var orad: float = float(obj.get("r", 10.0))
			var d: float = (Vector2(ox, oy) - ppos).length()
			var sd: float = d - orad
			if sd < best_sd:
				best_sd = sd
				var vx: float = float(obj.get("vx", 0.0))
				var vy: float = float(obj.get("vy", 0.0))
				best = {
					"type": tname,
					"dist": stepify(d, 0.1),
					"r": stepify(orad, 0.1),
					"spd": stepify(sqrt(vx * vx + vy * vy), 0.1),
				}
	return best


func _tel_record_frame(state: Dictionary, move_vec: Vector2, gather_us: int, compute_us: int, main) -> void:
	var pl: Dictionary = state.get("player", {})
	if pl.empty():
		return
	var cur_wave: int = int(state.get("wave", 0))
	var cur_hp: float = float(pl.get("hp", 0.0))
	var max_hp: float = max(float(pl.get("max_hp", 1.0)), 1.0)
	var cur_pos: Vector2 = Vector2(float(pl.get("x", 0.0)), float(pl.get("y", 0.0)))
	var cur_spd: float = float(pl.get("speed", 350.0))
	var total_ms: float = float(gather_us + compute_us) / 1000.0
	var time_left: float = float(state.get("wave_time_left", 99.0))

	if not _tel_wave_active:
		_tel_wave_active = true
		_tel_wave = cur_wave
		_tel_prev_hp = cur_hp
		_tel_prev_pos = cur_pos
		_tel_prev_cmd_dist = 0.0
		_tel_cmd_sum = 0.0
		_tel_actual_sum = 0.0
		_tel_frames = 0
		_tel_gather_sum_us = 0
		_tel_compute_sum_us = 0
		_tel_total_ms_samples.clear()
		_tel_hits_total = 0
		_tel_hits_by.clear()
		_tel_max_enemies = 0
		_tel_max_projs = 0
		_tel_trees_seen.clear()
		_tel_trees_felled = 0
		_tel_low_fruits_seen.clear()
		_tel_low_fruits_eaten = 0
		_tel_evo_tgt_seen.clear()
		_tel_evo_tgt_eaten = 0
		_tel_evo_wrg_seen.clear()
		_tel_evo_wrg_eaten = 0
		_tel_last_seen_cons_pos.clear()
		_tel_last_wave_survived = true
		_tel_last_nearest = {}
		_tel_last_wave_time_left = time_left

	_tel_frames += 1
	_tel_gather_sum_us += gather_us
	_tel_compute_sum_us += compute_us
	if _tel_total_ms_samples.size() < 4000:
		_tel_total_ms_samples.append(total_ms)
	_tel_last_wave_time_left = time_left

	var ne: int = state.get("enemies", []).size() + state.get("bosses", []).size()
	var np: int = state.get("projectiles", []).size()
	if ne > _tel_max_enemies:
		_tel_max_enemies = ne
	if np > _tel_max_projs:
		_tel_max_projs = np

	if _tel_prev_cmd_dist > 1.0:
		_tel_cmd_sum += _tel_prev_cmd_dist
		_tel_actual_sum += (cur_pos - _tel_prev_pos).length()
	_tel_prev_pos = cur_pos
	_tel_prev_cmd_dist = min(move_vec.length(), 1.0) * cur_spd * (1.0 / 60.0) * Engine.time_scale

	# Track trees seen & felled.
	var es = main.get_node_or_null("EntitySpawner")
	if es != null and ("neutrals" in es) and es.neutrals != null:
		var alive_t: Dictionary = {}
		for n in es.neutrals:
			if is_instance_valid(n) and not (("dead" in n) and n.dead):
				var tid: int = n.get_instance_id()
				alive_t[tid] = true
				if not _tel_trees_seen.has(tid):
					_tel_trees_seen[tid] = true
		for old_t in _tel_trees_seen.keys():
			if bool(_tel_trees_seen[old_t]) and not alive_t.has(old_t):
				_tel_trees_seen[old_t] = false
				_tel_trees_felled += 1

	# Track low-HP fruit pickups & evo pickups (approx by proximity when disappearing).
	var alive_cons: Dictionary = {}
	var cons_node = main.get_node_or_null("%Consumables")
	if cons_node != null:
		for c in cons_node.get_children():
			if not is_instance_valid(c) or not ("global_position" in c):
				continue
			var cid_i: int = c.get_instance_id()
			alive_cons[cid_i] = true
			_tel_last_seen_cons_pos[cid_i] = c.global_position
			var cd = c.get("consumable_data")
			var cid_s: String = str(cd.my_id).to_lower() if (cd != null and ("my_id" in cd)) else ""
			if cid_s == "consumable_fruit" and (cur_hp / max_hp) < 0.78 and not _tel_low_fruits_seen.has(cid_i):
				_tel_low_fruits_seen[cid_i] = true
	for k in _tel_low_fruits_seen.keys():
		if bool(_tel_low_fruits_seen[k]) and not alive_cons.has(k):
			_tel_low_fruits_seen[k] = false
			var lp: Vector2 = _tel_last_seen_cons_pos.get(k, Vector2(99999, 99999))
			if (lp - cur_pos).length() <= _tel_attract_r + 80.0:
				_tel_low_fruits_eaten += 1
	for k in _tel_evo_tgt_seen.keys():
		if bool(_tel_evo_tgt_seen[k]) and not alive_cons.has(k):
			_tel_evo_tgt_seen[k] = false
			var lp2: Vector2 = _tel_last_seen_cons_pos.get(k, Vector2(99999, 99999))
			if (lp2 - cur_pos).length() <= _tel_attract_r + 80.0:
				_tel_evo_tgt_eaten += 1
	for k in _tel_evo_wrg_seen.keys():
		if bool(_tel_evo_wrg_seen[k]) and not alive_cons.has(k):
			_tel_evo_wrg_seen[k] = false
			var lp3: Vector2 = _tel_last_seen_cons_pos.get(k, Vector2(99999, 99999))
			if (lp3 - cur_pos).length() <= _tel_attract_r + 80.0:
				_tel_evo_wrg_eaten += 1

	# Log actual damage events.
	if _tel_prev_hp >= 0.0 and cur_hp < _tel_prev_hp - 0.1:
		var nt: Dictionary = _tel_nearest_threat(cur_pos, state)
		var tt: String = str(nt.get("type", "unknown"))
		_tel_hits_total += 1
		_tel_hits_by[tt] = int(_tel_hits_by.get(tt, 0)) + 1
		_tel_last_nearest = nt
		_tel_append_jsonl({
			"event": "damage",
			"wave": cur_wave,
			"t_left": stepify(time_left, 0.01),
			"hp_before": stepify(_tel_prev_hp, 0.1),
			"hp_after": stepify(cur_hp, 0.1),
			"dmg": stepify(_tel_prev_hp - cur_hp, 0.1),
			"pos": [stepify(cur_pos.x, 0.1), stepify(cur_pos.y, 0.1)],
			"mv": [stepify(move_vec.x, 0.01), stepify(move_vec.y, 0.01)],
			"killer": nt,
			"enemies": ne,
			"projs": np,
			"total_ms": stepify(total_ms, 0.001),
		})
	if cur_hp <= 0.0:
		_tel_last_wave_survived = false
	_tel_prev_hp = cur_hp


func _tel_flush_wave() -> void:
	if not _tel_wave_active or _tel_frames <= 0:
		_tel_wave_active = false
		return
	var samples: Array = _tel_total_ms_samples.duplicate()
	samples.sort()
	var n_s: int = samples.size()
	var p99: float = float(samples[min(n_s - 1, int(float(n_s) * 0.99))]) if n_s > 0 else 0.0
	var g_avg: float = (float(_tel_gather_sum_us) / 1000.0) / float(_tel_frames)
	var c_avg: float = (float(_tel_compute_sum_us) / 1000.0) / float(_tel_frames)
	var track_ratio: float = (_tel_actual_sum / _tel_cmd_sum) if _tel_cmd_sum > 10.0 else 1.0
	_tel_append_jsonl({
		"event": "wave_summary",
		"wave": _tel_wave,
		"survived": _tel_last_wave_survived,
		"t_left_end": stepify(_tel_last_wave_time_left, 0.01),
		"frames": _tel_frames,
		"hits_total": _tel_hits_total,
		"hits_by": _tel_hits_by,
		"trees_seen": _tel_trees_seen.size(),
		"trees_felled": _tel_trees_felled,
		"trees_missed": max(_tel_trees_seen.size() - _tel_trees_felled, 0),
		"low_fruits_seen": _tel_low_fruits_seen.size(),
		"low_fruits_eaten": _tel_low_fruits_eaten,
		"evo_tgt_seen": _tel_evo_tgt_seen.size(),
		"evo_tgt_eaten": _tel_evo_tgt_eaten,
		"evo_wrg_seen": _tel_evo_wrg_seen.size(),
		"evo_wrg_eaten": _tel_evo_wrg_eaten,
		"max_enemies": _tel_max_enemies,
		"max_projs": _tel_max_projs,
		"gather_ms_avg": stepify(g_avg, 0.001),
		"compute_ms_avg": stepify(c_avg, 0.001),
		"total_ms_avg": stepify(g_avg + c_avg, 0.001),
		"total_ms_p99": stepify(p99, 0.001),
		"attract_r": stepify(_tel_attract_r, 0.1),
		"vel_track_ratio": stepify(track_ratio, 0.001),
		"route": _active_run_route,
	})
	_tel_wave_active = false
