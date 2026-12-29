extends Reference
class_name XixiBotPotentialField

# Delegates movement decisions to the Unified Expected-HP Arbiter (v0.2.0).
# Preserves the public XixiBotPotentialField.compute_movement(state, profile) API.

const XixiBotArbiter = preload("res://mods-unpacked/Xixi-AIAutoMove/bot/arbiter.gd")

var _arbiter = null


func _init() -> void:
	_arbiter = XixiBotArbiter.new()


func compute_movement(state, profile) -> Vector2:
	if _arbiter == null:
		_arbiter = XixiBotArbiter.new()
	return _arbiter.compute_movement(state, profile)
