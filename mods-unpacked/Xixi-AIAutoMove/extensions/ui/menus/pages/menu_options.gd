extends "res://ui/menus/pages/menu_options.gd"

var _fab_runner: Node = null
var _fab_tab: Button = null
var _fab_title: Label = null
var _fab_toggles: Dictionary = {}
var _fab_route_label: Label = null
var _fab_route_btns: Dictionary = {}
var _fab_lang_label: Label = null
var _fab_lang_btns: Dictionary = {}
var _fab_hint: Label = null


func _ready() -> void:
	# Godot 3 automatically invokes parent _ready() on extended scripts.
	# Keep injection idempotent in case another mod re-invokes _ready().
	if is_instance_valid(_fab_tab):
		return
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	var runners: Array = tree.get_nodes_in_group("xixi_ai_auto_move_runner")
	if runners.empty():
		return
	_fab_runner = runners[0]

	var tab_manager = $Buttons
	# Duplicate arrays so adding tabs never mutates shared packed-scene defaults.
	tab_manager.buttons_tab_np = tab_manager.buttons_tab_np.duplicate()
	tab_manager.buttons_tab = tab_manager.buttons_tab.duplicate()

	var tabs = $Buttons/HBoxContainer3/TabContainer
	var navigation = $Buttons/HBoxContainer2

	var page := MarginContainer.new()
	page.name = "XixiAIAutoMovePage"
	page.add_constant_override("margin_left", 32)
	page.add_constant_override("margin_right", 32)
	page.add_constant_override("margin_top", 24)
	page.add_constant_override("margin_bottom", 24)
	tabs.add_child(page)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	page.add_child(scroll)

	var content := VBoxContainer.new()
	content.size_flags_horizontal = SIZE_EXPAND_FILL
	content.add_constant_override("separation", 16)
	scroll.add_child(content)

	_fab_title = Label.new()
	_fab_title.text = "options_title"
	_fab_title.add_font_override("font", normal_font)
	content.add_child(_fab_title)

	var option_defs := [
		["enabled", "opt_enabled"],
		["auto_move", "opt_move"],
		["auto_shop", "opt_shop"],
		["auto_levelup", "opt_levelup"],
		["auto_crate", "opt_crate"],
		["temp_manual_override", "opt_temp_override"],
	]
	for item in option_defs:
		var key: String = item[0]
		var tr_id: String = item[1]
		var toggle := CheckButton.new()
		toggle.name = "FAB_" + key
		toggle.text = tr_id
		toggle.rect_min_size.y = 48
		toggle.add_font_override("font", normal_font)
		toggle.connect("toggled", self, "_on_fab_toggle", [key])
		content.add_child(toggle)
		_fab_toggles[key] = [toggle, tr_id]

	var route_row := HBoxContainer.new()
	route_row.add_constant_override("separation", 18)
	content.add_child(route_row)

	_fab_route_label = Label.new()
	_fab_route_label.text = "route_label"
	_fab_route_label.add_font_override("font", normal_font)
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
		rbtn.rect_min_size = Vector2(150, 44)
		rbtn.add_font_override("font", normal_font)
		rbtn.connect("pressed", self, "_on_fab_route_pressed", [rkey])
		route_row.add_child(rbtn)
		_fab_route_btns[rkey] = [rbtn, r_tr]

	var lang_row := HBoxContainer.new()
	lang_row.add_constant_override("separation", 18)
	content.add_child(lang_row)

	_fab_lang_label = Label.new()
	_fab_lang_label.text = "lang_label"
	_fab_lang_label.add_font_override("font", normal_font)
	lang_row.add_child(_fab_lang_label)

	var lang_defs := [
		["auto", "lang_auto"],
		["zh", "lang_zh"],
		["en", "lang_en"],
	]
	for ld in lang_defs:
		var lkey: String = ld[0]
		var l_tr: String = ld[1]
		var lbtn := Button.new()
		lbtn.text = l_tr
		lbtn.toggle_mode = true
		lbtn.rect_min_size = Vector2(150, 44)
		lbtn.add_font_override("font", normal_font)
		lbtn.connect("pressed", self, "_on_fab_lang_pressed", [lkey])
		lang_row.add_child(lbtn)
		_fab_lang_btns[lkey] = [lbtn, l_tr]

	_fab_hint = Label.new()
	_fab_hint.text = "options_hint"
	_fab_hint.autowrap = true
	_fab_hint.add_font_override("font", small_font)
	_fab_hint.add_color_override("font_color", Color(1.0, 0.92, 0.56))
	content.add_child(_fab_hint)

	_fab_tab = Button.new()
	_fab_tab.name = "XixiAIAutoMoveTab"
	_fab_tab.text = "AI Auto Move"
	_fab_tab.theme = navigation.get_node("Gameplay_but").theme
	_fab_tab.toggle_mode = true
	_fab_tab.group = tab_manager.buttons_tab[0].group
	_fab_tab.size_flags_horizontal = SIZE_EXPAND_FILL
	_fab_tab.size_flags_vertical = SIZE_EXPAND_FILL
	_fab_tab.add_font_override("font", normal_font)
	navigation.add_child(_fab_tab)
	navigation.move_child(_fab_tab, navigation.get_child_count() - 2)

	var index: int = tabs.get_tab_count() - 1
	tab_manager.buttons_tab_np.append(tab_manager.get_path_to(_fab_tab))
	tab_manager.buttons_tab.append(_fab_tab)
	_fab_tab.connect("pressed", tab_manager, "_change_tab", [index])

	if not _fab_runner.is_connected("settings_changed", self, "_fab_sync"):
		_fab_runner.connect("settings_changed", self, "_fab_sync")
	_fab_sync()


func _on_fab_toggle(value: bool, key: String) -> void:
	if is_instance_valid(_fab_runner):
		_fab_runner.set_option(key, value)


func _on_fab_route_pressed(route: String) -> void:
	if is_instance_valid(_fab_runner):
		_fab_runner.set_evo_route(route)


func _on_fab_lang_pressed(mode: String) -> void:
	if is_instance_valid(_fab_runner):
		_fab_runner.set_language_mode(mode)


func _fab_sync() -> void:
	if not is_instance_valid(_fab_runner):
		return
	if is_instance_valid(_fab_tab):
		_fab_tab.text = _fab_runner.tr_ui("tab_title")
	if is_instance_valid(_fab_title):
		_fab_title.text = _fab_runner.tr_ui("options_title")
	for key in _fab_toggles.keys():
		var pair: Array = _fab_toggles[key]
		var toggle: CheckButton = pair[0]
		if is_instance_valid(toggle):
			toggle.text = _fab_runner.tr_ui(str(pair[1]))
			toggle.set_pressed_no_signal(bool(_fab_runner.get(key)))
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
	if is_instance_valid(_fab_lang_label):
		_fab_lang_label.text = _fab_runner.tr_ui("lang_label")
	var cur_lang: String = str(_fab_runner.get("language_mode"))
	for lkey in _fab_lang_btns.keys():
		var lpair: Array = _fab_lang_btns[lkey]
		var lbtn: Button = lpair[0]
		if is_instance_valid(lbtn):
			lbtn.text = _fab_runner.tr_ui(str(lpair[1]))
			var lsel: bool = (lkey == cur_lang)
			lbtn.set_pressed_no_signal(lsel)
			lbtn.modulate = Color(0.72, 0.95, 1.0, 1.0) if lsel else Color(0.75, 0.75, 0.75, 0.85)
	if is_instance_valid(_fab_hint):
		_fab_hint.text = _fab_runner.tr_ui("options_hint")
