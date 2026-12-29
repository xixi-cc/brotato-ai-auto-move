extends Reference
class_name XixiBotI18n

# Built-in bilingual localization (Simplified Chinese / English).
# mode: "auto" (follows Brotato's language setting / OS locale), "zh", or "en".

const _ZH := {
	"tab_title": "AI自动走位",
	"options_title": "AI自动走位 设置",
	"opt_enabled": "AI 托管总开关（快捷键 F8）",
	"opt_move": "自动走位（含安全时主动砍树）",
	"opt_shop": "自动商店购买（含自动进入下一波）",
	"opt_levelup": "自动升级加点",
	"opt_crate": "自动开箱子（自动拾取或回收）",
	"opt_temp_override": "手动方向键仅临时接管（松手恢复自动走位）",
	"cb_enabled": "启用 AI",
	"cb_move": "自动走位",
	"cb_shop": "自动商店",
	"cb_levelup": "自动升级",
	"cb_crate": "自动开箱",
	"route_label": "进化路线：",
	"route_none": "不限",
	"route_mutation": "异变路线",
	"route_meca": "机械路线",
	"lang_label": "界面语言：",
	"lang_auto": "自动 / Auto",
	"lang_zh": "中文",
	"lang_en": "English",
	"diff_hint": "选好开关后，直接点击上方任意难度（D0–D6）即可开局；局内按 F8 随时开关，ESC 设置中可调更多选项",
	"options_hint": "说明：难度选择界面点击任意难度（D0–D6）即可按上述开关开局；局内按 F8 随时开关。\n若同时启用 PCY-AutoNextWave 等自动过商店 Mod，请关闭其中一方的自动商店功能以免冲突。",
	"hud_paused": "AI托管: 已手动暂停 [按F8恢复]",
	"hud_off": "AI托管: 关 [F8]",
	"hud_on_fmt": "AI托管: 开 [F8] (%s%s)",
	"hud_none": "无子项",
	"hud_move": "走",
	"hud_shop": "商",
	"hud_levelup": "升",
	"hud_crate": "箱",
	"hud_route_mutation": " | 异变",
	"hud_route_meca": " | 机械",
	"bot_not_found": "[Xixi:AIAutoMove] 未在场景树中找到 XixiBotRunner",
}

const _EN := {
	"tab_title": "AI Auto Move",
	"options_title": "AI Auto Move Settings",
	"opt_enabled": "Enable AI Bot (Hotkey F8)",
	"opt_move": "Auto Move (incl. safe tree cutting)",
	"opt_shop": "Auto Shop (buy, combine & next wave)",
	"opt_levelup": "Auto Level-Up",
	"opt_crate": "Auto Crate (take or recycle)",
	"opt_temp_override": "Temporary Manual Override (resume on release)",
	"cb_enabled": "Enable AI",
	"cb_move": "Auto Move",
	"cb_shop": "Auto Shop",
	"cb_levelup": "Auto Level-Up",
	"cb_crate": "Auto Crate",
	"route_label": "Evo Route:",
	"route_none": "Any",
	"route_mutation": "Mutation",
	"route_meca": "Meca",
	"lang_label": "Language:",
	"lang_auto": "Auto",
	"lang_zh": "中文",
	"lang_en": "English",
	"diff_hint": "Pick your toggles and click any difficulty (D0–D6) to start. Press F8 in-game to toggle, or open ESC > Options > AI Auto Move.",
	"options_hint": "Tip: Choose any difficulty (D0–D6) to start with these toggles; press F8 anytime in-game.\nIf you also run an auto-next-wave mod, disable auto-shop on one side to avoid conflicts.",
	"hud_paused": "AI Bot: Manual Pause [F8]",
	"hud_off": "AI Bot: OFF [F8]",
	"hud_on_fmt": "AI Bot: ON [F8] (%s%s)",
	"hud_none": "None",
	"hud_move": "Move",
	"hud_shop": "Shop",
	"hud_levelup": "Lvl",
	"hud_crate": "Crate",
	"hud_route_mutation": " | Mutation",
	"hud_route_meca": " | Meca",
	"bot_not_found": "[Xixi:AIAutoMove] XixiBotRunner not found in scene tree",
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
