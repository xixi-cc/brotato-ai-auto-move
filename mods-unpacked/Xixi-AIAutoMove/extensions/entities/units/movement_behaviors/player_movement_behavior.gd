extends "res://entities/units/movement_behaviors/player_movement_behavior.gd"

# Hand the player's movement vector over to BotRunner when auto_move is active.
# Manual input (any direction key) takes priority. Depending on the
# `temp_manual_override` setting, manual input either overrides only while the
# key is held (default) or pauses the bot for the rest of the run until F8.

var _bot_runner_cache: Node = null


func get_movement() -> Vector2:
	var human: Vector2 = .get_movement()
	var runner: Node = _get_bot_runner()
	if runner == null or not runner.is_move_active():
		return human
	if human.length() > 0.05:
		runner.on_manual_input_override()
		return human
	return runner.current_move_vector


func _get_bot_runner() -> Node:
	if _bot_runner_cache != null and is_instance_valid(_bot_runner_cache):
		return _bot_runner_cache
	var tree: SceneTree = get_tree()
	if tree != null:
		var runners: Array = tree.get_nodes_in_group("xixi_ai_auto_move_runner")
		if not runners.empty():
			_bot_runner_cache = runners[0]
			return _bot_runner_cache
		# Known ModLoader path: /root/ModLoader/<mod_id>/BotRunner
		var root: Viewport = tree.get_root()
		var r = root.get_node_or_null("ModLoader/Xixi-AIAutoMove/XixiBotRunner")
		if r != null:
			_bot_runner_cache = r
			return r
		# Fallback: recursive scan up to a few levels.
		return _find_runner_recursive(root, 4)
	return null


func _find_runner_recursive(node: Node, depth: int) -> Node:
	if node == null or depth < 0:
		return null
	if node.name == "XixiBotRunner":
		_bot_runner_cache = node
		return node
	for c in node.get_children():
		var r = _find_runner_recursive(c, depth - 1)
		if r != null:
			return r
	return null
