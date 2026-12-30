extends Reference
class_name XixiBotI18n

# Built-in bilingual localization (Simplified Chinese / English).
# Concise labels with no parenthetical notes.

const _ZH := {
	"tab_title": "AI自动走位",
	"options_title": "AI自动走位",
	"opt_enabled": "启用 AI",
	"opt_move": "自动走位",
	"opt_shop": "自动商店",
	"opt_upgrade": "自动升级与开箱",
	"route_label": "路线",
	"route_prompt": "选择路线",
	"route_mutation": "异变",
	"route_meca": "机械",
	"route_random": "随机",
	"hud_ai_on": "AI 开",
	"hud_ai_off": "AI 关",
	"hud_ai_paused": "AI 暂停",
}

const _EN := {
	"tab_title": "AI Auto Move",
	"options_title": "AI Auto Move",
	"opt_enabled": "Enable AI",
	"opt_move": "Auto Move",
	"opt_shop": "Auto Shop",
	"opt_upgrade": "Auto Level-Up & Crate",
	"route_label": "Route",
	"route_prompt": "Choose Route",
	"route_mutation": "Mutation",
	"route_meca": "Meca",
	"route_random": "Random",
	"hud_ai_on": "AI ON",
	"hud_ai_off": "AI OFF",
	"hud_ai_paused": "AI Paused",
}


static func is_chinese(mode: String = "auto", game_lang: String = "") -> bool:
	if mode == "zh":
		return true
	if mode == "en":
		return false
	var gl: String = game_lang.to_lower()
	if gl.begins_with("zh"):
		return true
	if gl != "":
		return false
	var loc: String = str(TranslationServer.get_locale()).to_lower()
	return loc.begins_with("zh")


static func tr_key(key: String, mode: String = "auto", game_lang: String = "") -> String:
	var table: Dictionary = _ZH if is_chinese(mode, game_lang) else _EN
	if table.has(key):
		return str(table[key])
	if _EN.has(key):
		return str(_EN[key])
	return key
