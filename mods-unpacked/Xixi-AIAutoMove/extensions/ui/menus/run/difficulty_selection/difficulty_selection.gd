extends "res://ui/menus/run/difficulty_selection/difficulty_selection.gd"

# Adds a toggleable robot button in the difficulty row plus an inline bilingual
# quick-settings bar at the bottom of the screen. Players configure the toggles
# and evolution route, then click any difficulty (D0–D6) to start the run.

const _ICON_PATH := "res://mods-unpacked/Xixi-AIAutoMove/assets/bot_button.png"

var _fab_btn: Button = null
var _fab_bar: PanelContainer = null
var _fab_checks: Dictionary = {}
var _fab_route_label: Label = null
var _fab_route_btns: Dictionary = {}
var _fab_hint: Label = null
var _fab_runner: Node = null


func _ready() -> void:
	._ready()
	_fab_runner = _find_bot_runner()
	_install_bot_button()
	_install_options_bar()
	if _fab_runner != null:
		if not _fab_runner.is_connected("settings_changed", self, "_sync_fab_ui"):
			_fab_runner.connect("settings_changed", self, "_sync_fab_ui")
	_sync_fab_ui()


func _install_bot_button() -> void:
	if _inventory1 == null or is_instance_valid(_fab_btn):
		return
	var existing = _inventory1.get_node_or_null("XixiAIAutoMoveBtn")
	if existing != null:
		_fab_btn = existing
		return
	var btn := Button.new()
	btn.name = "XixiAIAutoMoveBtn"
	btn.rect_min_size = Vector2(96, 96)
	btn.icon_align = Button.ALIGN_CENTER
	btn.expand_icon = true
	btn.toggle_mode = true
	var tex: Texture = _load_icon()
	if tex != null:
		btn.icon = tex
	btn.mouse_filter = Control.MOUSE_FILTER_STOP
	btn.focus_mode = Control.FOCUS_ALL
	btn.connect("pressed", self, "_on_bot_button_pressed")
	_inventory1.add_child(btn)
	_fab_btn = btn


func _install_options_bar() -> void:
	if is_instance_valid(_fab_bar):
		return
	var existing = get_node_or_null("XixiAIAutoMoveBar")
	if existing != null:
		_fab_bar = existing
		return
	var panel := PanelContainer.new()
	panel.name = "XixiAIAutoMoveBar"
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.09, 0.12, 0.84)
	style.border_color = Color(0.45, 0.68, 0.52, 0.65)
	style.set_border_width_all(2)
	style.set_corner_radius_all(10)
	style.content_margin_left = 20
	style.content_margin_right = 20
	style.content_margin_top = 12
	style.content_margin_bottom = 12
	panel.add_stylebox_override("panel", style)
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.anchor_top = 1.0
	panel.anchor_bottom = 1.0
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	panel.margin_left = -520
	panel.margin_right = 520
	panel.margin_top = -172
	panel.margin_bottom = -16
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)
	_fab_bar = panel

	var vbox := VBoxContainer.new()
	vbox.add_constant_override("separation", 8)
	panel.add_child(vbox)

	var hbox := HBoxContainer.new()
	hbox.alignment = BoxContainer.ALIGN_CENTER
	hbox.add_constant_override("separation", 24)
	vbox.add_child(hbox)

	var items := [
		["enabled", "cb_enabled"],
		["auto_move", "cb_move"],
		["auto_shop", "cb_shop"],
		["auto_levelup", "cb_levelup"],
		["auto_crate", "cb_crate"],
	]
	for item in items:
		var key: String = item[0]
		var tr_id: String = item[1]
		var cb := CheckBox.new()
		cb.text = tr_id
		cb.focus_mode = Control.FOCUS_ALL
		cb.mouse_filter = Control.MOUSE_FILTER_STOP
		cb.connect("toggled", self, "_on_fab_check_toggled", [key])
		hbox.add_child(cb)
		_fab_checks[key] = [cb, tr_id]

	var route_row := HBoxContainer.new()
	route_row.alignment = BoxContainer.ALIGN_CENTER
	route_row.add_constant_override("separation", 16)
	vbox.add_child(route_row)

	_fab_route_label = Label.new()
	_fab_route_label.text = "route_label"
	route_row.add_child(_fab_route_label)

	var route_defs := [
		["none", "route_none"],
		["mutation", "route_mutation"],
		["meca", "route_meca"],
	]
	for rd in route_defs:
		var rkey: String = rd[0]
		var r_tr: String = rd[1]
		var rbtn := Button.new()
		rbtn.text = r_tr
		rbtn.toggle_mode = true
		rbtn.rect_min_size = Vector2(116, 34)
		rbtn.focus_mode = Control.FOCUS_ALL
		rbtn.mouse_filter = Control.MOUSE_FILTER_STOP
		rbtn.connect("pressed", self, "_on_fab_route_pressed", [rkey])
		route_row.add_child(rbtn)
		_fab_route_btns[rkey] = [rbtn, r_tr]

	_fab_hint = Label.new()
	_fab_hint.text = "diff_hint"
	_fab_hint.align = Label.ALIGN_CENTER
	_fab_hint.autowrap = true
	_fab_hint.add_color_override("font_color", Color(1.0, 0.92, 0.56))
	vbox.add_child(_fab_hint)


func _on_fab_check_toggled(value: bool, key: String) -> void:
	if _fab_runner == null or not is_instance_valid(_fab_runner):
		_fab_runner = _find_bot_runner()
	if _fab_runner != null:
		_fab_runner.set_option(key, value)


func _on_fab_route_pressed(route: String) -> void:
	if _fab_runner == null or not is_instance_valid(_fab_runner):
		_fab_runner = _find_bot_runner()
	if _fab_runner != null:
		_fab_runner.set_evo_route(route)


func _on_bot_button_pressed() -> void:
	if _fab_runner == null or not is_instance_valid(_fab_runner):
		_fab_runner = _find_bot_runner()
	if _fab_runner != null:
		_fab_runner.set_option("enabled", not _fab_runner.enabled)
	else:
		printerr("[Xixi:AIAutoMove] XixiBotRunner not found in scene tree")


func _sync_fab_ui() -> void:
	if _fab_runner == null or not is_instance_valid(_fab_runner):
		_fab_runner = _find_bot_runner()
	if _fab_runner == null:
		return
	var is_on: bool = _fab_runner.enabled
	if is_instance_valid(_fab_btn):
		_fab_btn.set_pressed_no_signal(is_on)
		_fab_btn.modulate = Color(0.72, 1.0, 0.78, 1.0) if is_on else Color(0.45, 0.45, 0.45, 0.75)
	for key in _fab_checks.keys():
		var pair: Array = _fab_checks[key]
		var cb: CheckBox = pair[0]
		if is_instance_valid(cb):
			cb.text = _fab_runner.tr_ui(str(pair[1]))
			cb.set_pressed_no_signal(bool(_fab_runner.get(key)))
	if is_instance_valid(_fab_route_label):
		_fab_route_label.text = _fab_runner.tr_ui("route_label")
	var cur_route: String = str(_fab_runner.get("evo_route"))
	for rkey in _fab_route_btns.keys():
		var rpair: Array = _fab_route_btns[rkey]
		var rbtn: Button = rpair[0]
		if is_instance_valid(rbtn):
			rbtn.text = _fab_runner.tr_ui(str(rpair[1]))
			var selected: bool = (rkey == cur_route)
			rbtn.set_pressed_no_signal(selected)
			if selected:
				if rkey == "mutation":
					rbtn.modulate = Color(0.68, 1.0, 0.72, 1.0)
				elif rkey == "meca":
					rbtn.modulate = Color(0.62, 0.9, 1.0, 1.0)
				else:
					rbtn.modulate = Color(1.0, 0.95, 0.72, 1.0)
			else:
				rbtn.modulate = Color(0.75, 0.75, 0.75, 0.85)
	if is_instance_valid(_fab_hint):
		_fab_hint.text = _fab_runner.tr_ui("diff_hint")


func _on_element_pressed(element: InventoryElement, _inventory_player_index: int) -> void:
	if not difficulty_selected:
		if _fab_runner == null or not is_instance_valid(_fab_runner):
			_fab_runner = _find_bot_runner()
		if _fab_runner != null:
			_fab_runner.on_new_run_starting()
	._on_element_pressed(element, _inventory_player_index)


func _load_icon() -> Texture:
	# PNGs shipped inside a mod zip don't have .import metadata, so read the raw
	# bytes via File (through ModLoader's virtual filesystem) and build an
	# ImageTexture directly without triggering ResourceLoader errors.
	var f := File.new()
	if f.open(_ICON_PATH, File.READ) == OK:
		var buf: PoolByteArray = f.get_buffer(f.get_len())
		f.close()
		var img := Image.new()
		if img.load_png_from_buffer(buf) == OK:
			var itex := ImageTexture.new()
			itex.create_from_image(img, 0)
			return itex
	return null


func _find_bot_runner() -> Node:
	var tree: SceneTree = get_tree()
	if tree == null:
		return null
	var runners: Array = tree.get_nodes_in_group("xixi_ai_auto_move_runner")
	if not runners.empty():
		return runners[0]
	var root: Viewport = tree.get_root()
	var r = root.get_node_or_null("ModLoader/Xixi-AIAutoMove/XixiBotRunner")
	if r != null:
		return r
	return _find_node_by_name(root, "XixiBotRunner", 4)


func _find_node_by_name(node: Node, target: String, depth: int) -> Node:
	if node == null or depth < 0:
		return null
	if node.name == target:
		return node
	for c in node.get_children():
		var r = _find_node_by_name(c, target, depth - 1)
		if r != null:
			return r
	return null
