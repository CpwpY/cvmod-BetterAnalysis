extends Node
## BetterAnalysis — 比赛解说与赛后分析（实时纯模板字幕，本地离线，无需 API key）
## v0.1.0 P0：实时局面解说字幕 HUD + 设置。P1 回放/赛后复用同一事件引擎；P2 BYOK/TTS 仅预留、默认关闭。

const TAG := "[BetterAnalysis]"
const VERSION := "0.1.0"
const CONFIG_PATH := "user://BetterAnalysis.json"
const SETTINGS_PAGE := "显示"
const HUD_LAYER := 116
const TTS_PLACEHOLDER := true
const HUD_MIN_GAP := 140.0

const DEFAULT_CONFIG := {
	"enabled": true,
	"tone_mode": "mixed",
	"mix_light_ratio": 0.25,
	"frequency_tier": "many",
	"show_perfect_block_fail": false,
	"show_roster_change": false,
	"show_reception_process": false,
	"show_set_process": false,
	"font_size": 20.0,
	"opacity": 0.30,
	"offset_y": 0.0,
	"duration_scale": 1.0,
	"tts_enabled": false,
	"long_rally_touches": 8,
}

const TONE_IDS := ["mixed", "pro", "hype", "data", "light"]
const TONE_LABELS := ["混合（专业+轻松，默认）", "专业", "激情", "数据（手动切换）", "轻松"]
const FREQ_IDS := ["low", "standard", "many"]
const FREQ_LABELS := ["少（只关键分/局末）", "标准（每分一句+少量球中插播）", "多（默认）"]
const DUR_IDS := [0.8, 1.0, 1.15]
const DUR_LABELS := ["短（×0.8）", "标准（×1.0，默认）", "长（×1.15）"]

var _booted := false
var _root := ""
var _cfg: Dictionary = {}
var _engine: RefCounted = null
var _templates_ok := false
var _was_active := false
var _last_live_now := 0

# HUD
var _hud_layer: CanvasLayer = null
var _hud_root: Control = null
var _hud_panel: PanelContainer = null
var _hud_label: Label = null
var _hud_style: StyleBoxFlat = null
var _hud_toggle: Button = null
var _hud_toggle_rect: Rect2 = Rect2()
var _last_seq := -1
var _last_layout_key := ""
var _last_layout_metrics: Dictionary = {}

# Settings UI
var _settings_nodes: Array = []
var _ui: Dictionary = {}
var _ui_guard := false
var _next_settings_poll_ms := 0

# Perfect block signal binding
var _pb_conns: Dictionary = {}
var _pb_last: Dictionary = {}

# Test hooks (only used by isolated probes; no effect on normal play)
var _test_mode := false
var _test_force_visible := true
var _test_now_ms := 0
var _safe_override: Dictionary = {}

# ============================ Lifecycle ============================
func apply(mod_root: String) -> void:
	_booted = true
	_root = mod_root
	_load_config()
	_load_engine()
	_bind_player_signals()
	set_process(true)
	set_physics_process(true)
	print(TAG, " loaded version=", VERSION, " game=", Game.version, " config=", CONFIG_PATH, " templates=", _templates_ok)

func reset() -> void:
	_booted = false
	set_process(false)
	set_physics_process(false)
	_unbind_player_signals()
	_free_hud()
	_free_settings_ui()
	_was_active = false
	_last_seq = -1
	_last_layout_key = ""
	_last_layout_metrics = {}
	_test_mode = false
	if _engine != null:
		_engine.reset()

func uninstall(_mod_root: String) -> void:
	if FileAccess.file_exists(CONFIG_PATH):
		DirAccess.remove_absolute(CONFIG_PATH)

# ============================ Config ============================
func _load_engine() -> void:
	_templates_ok = false
	_engine = null
	var tpl_path := _root.path_join("ba_templates.gd")
	var eng_path := _root.path_join("ba_engine.gd")
	var tpl_script = load(tpl_path)
	var eng_script = load(eng_path)
	if tpl_script == null or eng_script == null:
		push_warning(TAG + " 引擎或模板脚本加载失败: " + tpl_path)
		return
	var cmap: Dictionary = tpl_script.get_script_constant_map()
	var t = cmap.get("T", {})
	var s = cmap.get("SAFE", {})
	var g = cmap.get("GENERIC", {})
	if not (t is Dictionary) or t.is_empty():
		push_warning(TAG + " 模板数据为空")
		return
	_engine = eng_script.new(t, s, g)
	_engine.set_config(_engine_cfg())
	_templates_ok = true

func _engine_cfg() -> Dictionary:
	return {
		"tone_mode": str(_cfg.get("tone_mode", "mixed")),
		"mix_light_ratio": float(_cfg.get("mix_light_ratio", 0.25)),
		"frequency_tier": str(_cfg.get("frequency_tier", "many")),
		"show_perfect_block_fail": bool(_cfg.get("show_perfect_block_fail", false)),
		"show_roster_change": bool(_cfg.get("show_roster_change", false)),
		"show_reception_process": bool(_cfg.get("show_reception_process", false)),
		"show_set_process": bool(_cfg.get("show_set_process", false)),
		"duration_scale": float(_cfg.get("duration_scale", 1.0)),
	}

func _apply_cfg_to_engine() -> void:
	if _engine != null:
		_engine.set_config(_engine_cfg())

func _load_config() -> void:
	_cfg = DEFAULT_CONFIG.duplicate(true)
	if not FileAccess.file_exists(CONFIG_PATH):
		return
	var f := FileAccess.open(CONFIG_PATH, FileAccess.READ)
	if f == null:
		return
	var txt := f.get_as_text()
	f.close()
	var data = JSON.parse_string(txt)
	if not (data is Dictionary):
		return
	for k in DEFAULT_CONFIG:
		if data.has(k):
			var dv = DEFAULT_CONFIG[k]
			var v = data[k]
			if dv is bool:
				_cfg[k] = bool(v)
			elif dv is int:
				_cfg[k] = int(v)
			elif dv is float:
				_cfg[k] = float(v)
			else:
				_cfg[k] = str(v)
	_sanitize_config()

func _sanitize_config() -> void:
	if not (str(_cfg.get("tone_mode", "mixed")) in TONE_IDS):
		_cfg["tone_mode"] = "mixed"
	if not (str(_cfg.get("frequency_tier", "many")) in FREQ_IDS):
		_cfg["frequency_tier"] = "many"
	_cfg["mix_light_ratio"] = clampf(float(_cfg.get("mix_light_ratio", 0.25)), 0.0, 0.5)
	_cfg["font_size"] = clampf(float(_cfg.get("font_size", 20.0)), 14.0, 28.0)
	_cfg["opacity"] = clampf(float(_cfg.get("opacity", 0.30)), 0.10, 0.70)
	_cfg["offset_y"] = clampf(float(_cfg.get("offset_y", 0.0)), -24.0, 24.0)
	_cfg["duration_scale"] = clampf(float(_cfg.get("duration_scale", 1.0)), 0.8, 1.2)
	_cfg["long_rally_touches"] = clampi(int(_cfg.get("long_rally_touches", 8)), 4, 20)
	_cfg["tts_enabled"] = false  # reserved for a later release; never enabled in 0.1.0
	_cfg["enabled"] = bool(_cfg.get("enabled", true))
	_cfg["show_perfect_block_fail"] = bool(_cfg.get("show_perfect_block_fail", false))
	_cfg["show_roster_change"] = bool(_cfg.get("show_roster_change", false))
	_cfg["show_reception_process"] = bool(_cfg.get("show_reception_process", false))
	_cfg["show_set_process"] = bool(_cfg.get("show_set_process", false))

func _save_config() -> void:
	var f := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify(_cfg, "  "))
	f.close()

func _set_cfg_value(key: String, value: Variant) -> void:
	_cfg[key] = value
	_sanitize_config()
	_apply_cfg_to_engine()
	_save_config()
	_refresh_touch_toggle_text()
	if not bool(_cfg.get("enabled", true)):
		_apply_caption({})
	_last_layout_key = ""

# ============================ Live tap ============================
func _is_game_active() -> bool:
	if not is_instance_valid(Game) or not is_instance_valid(GameCanvs):
		return false
	if not bool(Game.get("is_game_started")):
		return false
	if int(GameCanvs.get("state")) != int(GameCanvs.State.FIGHT):
		return false
	if bool(Game.get("in_replay_session")) or bool(ServerProcessor.get("is_replay")):
		return false
	if bool(Game.get("is_background_game")):
		return false
	return true

func _can_show_hud_context() -> bool:
	if not _is_game_active():
		return false
	if bool(Game.get("is_stop")):
		return false
	if Game.is_typing():
		return false
	if bool(Game.get("is_in_setting")):
		return false
	var st = GameCanvs.get("setting")
	if st != null and is_instance_valid(st) and bool(st.get("visible")):
		return false
	var menu = GameCanvs.get("menu")
	if menu != null and is_instance_valid(menu) and bool(menu.get("visible")):
		return false
	var pm = GameCanvs.get("player_message")
	if pm != null and is_instance_valid(pm) and bool(pm.get("visible")):
		return false
	var msgs = Game.get("messages")
	if msgs is Array and (msgs as Array).size() > 0:
		return false
	var mc = GameCanvs.get("message_control")
	if mc != null and is_instance_valid(mc) and mc is Control and (mc as Control).mouse_filter == Control.MOUSE_FILTER_STOP:
		return false
	# Native center message/tutorial text (FightControl/Message, e.g. new-player coaching lines): never cover it.
	var native_msg = GameCanvs.get("message")
	if native_msg is RichTextLabel and (native_msg as RichTextLabel).visible and (native_msg as RichTextLabel).text.strip_edges() != "":
		return false
	if Game.has_method("message_typing_left") and float(Game.call("message_typing_left")) > 0.0:
		return false
	# Player-card / shop overlay (opened with the card button or the new-player guide).
	var cc = GameCanvs.get("card_control")
	if cc != null and is_instance_valid(cc):
		if bool(cc.get("vis")):
			return false
		var cmain = cc.get("main_control")
		if cmain is CanvasItem and (cmain as CanvasItem).is_visible_in_tree():
			return false
		var cinfo = cc.get("info_panel")
		if cinfo is CanvasItem and (cinfo as CanvasItem).is_visible_in_tree():
			return false
	# New-player tutorial overlay/key panel are direct children of GameCanvs.
	for ch in GameCanvs.get_children():
		if ch is CanvasItem and (ch as CanvasItem).is_visible_in_tree():
			var cn := str(ch.name)
			if cn == "TutorialKeyPanel":
				return false
			if cn == "TutorialOverlay":
				var spot = ch.get_node_or_null("Spot")
				if spot is CanvasItem and (spot as CanvasItem).is_visible_in_tree():
					return false
	return true

func _ref_arr(p) -> Array:
	if p != null and is_instance_valid(p) and p.team != null:
		return [int(p.team.id), int(p.index)]
	return []

func _read_live_snapshot() -> Dictionary:
	var snap := {"active": false, "teams": {}, "players": {}, "ball": {}, "target": 25, "local_team": -1}
	if not _is_game_active():
		return snap
	var teams_node = Game.teams
	if teams_node == null:
		return snap
	var players_by_team := {1: {}, 2: {}}
	var local_team := -1
	var all_players = Game.players
	if all_players != null:
		for p in all_players:
			if p == null or not is_instance_valid(p) or p.team == null:
				continue
			var tid := int(p.team.id)
			if tid != 1 and tid != 2:
				continue
			var slot := int(p.index)
			if slot <= 0:
				slot = int(p.slot_key())
			if slot <= 0:
				continue
			var st := int(p.state)
			players_by_team[tid][slot] = {
				"state": st, "name": str(p.name_text), "hero": str(p.player_name),
				"shoot": int(p.shoot_score), "block": int(p.block_score), "ace": int(p.ace_score),
				"is_local": bool(p.is_local),
			}
			if local_team == -1 and bool(p.is_local) and st == 1:
				local_team = tid
	if players_by_team[1].is_empty() or players_by_team[2].is_empty():
		return snap
	for tid in [1, 2]:
		var tm = teams_node.get(tid)
		if tm == null:
			return snap
		snap["teams"][tid] = {"score": int(tm.score), "total": int(tm.total_score)}
	snap["players"] = players_by_team
	var b = RoundManager.ball
	if b == null or not is_instance_valid(b):
		return snap
	var ball := {
		"atker": _ref_arr(b.atker), "shooter": _ref_arr(b.shooter), "servicer": _ref_arr(b.servicer),
		"hit_times": int(b.hit_times), "is_falled": bool(b.is_falled), "is_service": bool(b.is_service),
		"is_serving": bool(RoundManager.is_serving), "pos": [float(b.global_position.x), float(b.global_position.y)],
		"vel": [float(b.velocity.x), float(b.velocity.y)], "disable": bool(b.disable), "state": int(b.state),
		"is_in": true,
	}
	if bool(b.is_falled):
		ball["is_in"] = bool(b.is_in)
	snap["ball"] = ball
	snap["target"] = int(Game.map.singal_target_score) if Game.map != null else 25
	snap["local_team"] = local_team
	snap["active"] = true
	return snap

func _physics_process(_delta: float) -> void:
	if not _booted or _test_mode:
		return
	if _engine == null:
		return
	_bind_player_signals()
	var now := Time.get_ticks_msec()
	if not _is_game_active():
		if _was_active:
			_engine.reset()
			_was_active = false
		return
	_was_active = true
	var snap := _read_live_snapshot()
	if not bool(snap.get("active", false)):
		return
	_last_live_now = now
	var allow := bool(_cfg.get("enabled", true)) and _can_show_hud_context()
	_engine.observe(snap, now, allow)

func _process(_delta: float) -> void:
	if not _booted:
		return
	var now := Time.get_ticks_msec()
	if now >= _next_settings_poll_ms:
		_next_settings_poll_ms = now + 400
		_ensure_settings_ui()
	_ensure_hud()
	_bind_player_signals()
	if _test_mode:
		_update_touch_toggle()
		return
	if _engine == null:
		return
	var allow := bool(_cfg.get("enabled", true)) and _can_show_hud_context()
	var cap: Dictionary = _engine.tick(Time.get_ticks_msec(), allow)
	_apply_caption(cap)
	_update_touch_toggle()

func _unhandled_input(event: InputEvent) -> void:
	if not _booted or not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo or ke.physical_keycode != KEY_F8:
		return
	if Game.is_typing():
		return
	var st = GameCanvs.get("setting")
	if st != null and is_instance_valid(st) and bool(st.get("visible")):
		return
	_toggle_enabled()
	get_viewport().set_input_as_handled()

func _toggle_enabled() -> void:
	var new_val := not bool(_cfg.get("enabled", true))
	_set_cfg_value("enabled", new_val)
	_refresh_settings_ui()
	if not new_val:
		_apply_caption({})
	print(TAG, " enabled=", new_val, " (F8)")

# ============================ Perfect block signal ============================
func _bind_player_signals() -> void:
	if not _booted:
		return
	# remove freed players
	for id in _pb_conns.keys():
		var rec: Dictionary = _pb_conns[id]
		var p = rec.get("p")
		if p == null or not is_instance_valid(p):
			_pb_conns.erase(id)
	for p in Game.players:
		if p == null or not is_instance_valid(p):
			continue
		var id := p.get_instance_id()
		if _pb_conns.has(id):
			continue
		if not p.has_signal("on_perfect_block_result"):
			continue
		var cb := Callable(self, "_on_player_perfect_block_result").bind(p)
		if not p.is_connected("on_perfect_block_result", cb):
			p.connect("on_perfect_block_result", cb)
		_pb_conns[id] = {"p": p, "cb": cb}

func _unbind_player_signals() -> void:
	for id in _pb_conns.keys():
		var rec: Dictionary = _pb_conns[id]
		var p = rec.get("p")
		var cb = rec.get("cb")
		if p != null and is_instance_valid(p) and cb is Callable and p.has_signal("on_perfect_block_result") and p.is_connected("on_perfect_block_result", cb):
			p.disconnect("on_perfect_block_result", cb)
	_pb_conns.clear()
	_pb_last.clear()

func _on_player_perfect_block_result(success: bool, p) -> void:
	if not _booted or _test_mode or _engine == null:
		return
	if p == null or not is_instance_valid(p) or p.team == null:
		return
	if not bool(_cfg.get("enabled", true)) or not _can_show_hud_context():
		return
	var team := int(p.team.id)
	var slot := int(p.index)
	var now := Time.get_ticks_msec()
	var dk := "%d:%d:%s" % [team, slot, str(success)]
	if now - int(_pb_last.get(dk, -100000)) < 350:
		return
	_pb_last[dk] = now
	var cap: Dictionary = _engine.perfect_block_event(team, slot, success, now, true)
	if not cap.is_empty():
		_apply_caption(cap)

# ============================ HUD ============================
func _is_mobile_device() -> bool:
	if GameCanvs != null and is_instance_valid(GameCanvs) and GameCanvs.has_method("is_mobile_app"):
		return bool(GameCanvs.call("is_mobile_app"))
	return OS.get_name() in ["Android", "iOS"]

func _is_touch_ui() -> bool:
	if _is_mobile_device():
		return true
	if DisplayServer.has_method("is_touchscreen_available"):
		return bool(DisplayServer.call("is_touchscreen_available"))
	return false

func _get_safe_insets(vp: Vector2) -> Dictionary:
	# Safe-area insets in logical canvas units. Only applied on mobile; desktop windowed uses 0 unless test override is set.
	if not _safe_override.is_empty():
		return {
			"left": clampf(float(_safe_override.get("left", 0.0)), 0.0, vp.x * 0.25),
			"top": clampf(float(_safe_override.get("top", 0.0)), 0.0, vp.y * 0.25),
			"right": clampf(float(_safe_override.get("right", 0.0)), 0.0, vp.x * 0.25),
			"bottom": clampf(float(_safe_override.get("bottom", 0.0)), 0.0, vp.y * 0.25),
			"source": "test_override",
		}
	if not _is_mobile_device():
		return {"left": 0.0, "top": 0.0, "right": 0.0, "bottom": 0.0, "source": "desktop"}
	var win_pos := Vector2(DisplayServer.window_get_position())
	var win_size := Vector2(DisplayServer.window_get_size())
	if win_size.x <= 0.0 or win_size.y <= 0.0:
		return {"left": 0.0, "top": 0.0, "right": 0.0, "bottom": 0.0, "source": "mobile_no_window"}
	var left_px := 0.0
	var top_px := 0.0
	var right_px := 0.0
	var bottom_px := 0.0
	var safe: Rect2i = DisplayServer.get_display_safe_area()
	if safe.size.x > 0 and safe.size.y > 0:
		var win_rect := Rect2(win_pos, win_size)
		var safe_rect := Rect2(Vector2(safe.position), Vector2(safe.size))
		left_px = maxf(left_px, safe_rect.position.x - win_rect.position.x)
		top_px = maxf(top_px, safe_rect.position.y - win_rect.position.y)
		right_px = maxf(right_px, win_rect.end.x - safe_rect.end.x)
		bottom_px = maxf(bottom_px, win_rect.end.y - safe_rect.end.y)
	if DisplayServer.has_method("get_display_cutouts"):
		var cuts = DisplayServer.call("get_display_cutouts")
		if cuts is Array:
			for c in cuts:
				if c is Rect2i and c.size.x > 0 and c.size.y > 0:
					var cr := Rect2(Vector2(c.position), Vector2(c.size))
					if cr.get_center().x < win_pos.x + win_size.x * 0.5:
						left_px = maxf(left_px, cr.end.x - win_pos.x + 4.0)
					else:
						right_px = maxf(right_px, win_pos.x + win_size.x - cr.position.x + 4.0)
					if cr.get_center().y < win_pos.y + win_size.y * 0.5:
						top_px = maxf(top_px, cr.end.y - win_pos.y + 4.0)
					else:
						bottom_px = maxf(bottom_px, win_pos.y + win_size.y - cr.position.y + 4.0)
	var sx := vp.x / win_size.x
	var sy := vp.y / win_size.y
	return {
		"left": clampf(left_px * sx, 0.0, vp.x * 0.25),
		"top": clampf(top_px * sy, 0.0, vp.y * 0.25),
		"right": clampf(right_px * sx, 0.0, vp.x * 0.25),
		"bottom": clampf(bottom_px * sy, 0.0, vp.y * 0.25),
		"source": "display_safe_area",
	}

func _push_unique_rect(arr: Array, r: Rect2) -> void:
	if r.size.x < 12.0 or r.size.y < 12.0:
		return
	for e in arr:
		var q: Rect2 = e
		if q.position.distance_to(r.position) < 1.5 and q.size.distance_to(r.size) < 1.5:
			return
	arr.append(r)

func _collect_occupied(vp: Vector2) -> Array:
	# Visible original bottom HUD controls: PC player cards and Android/MobileControl touch controls.
	# Invisible gesture zones (ActionDragControl) are intentionally excluded: the subtitle ignores input so touches pass through.
	var rects: Array = []
	var cc = GameCanvs.get_node_or_null("FightControl/CardControl")
	if cc != null:
		var stack: Array = [cc]
		var guard := 0
		while stack.size() > 0 and guard < 400:
			guard += 1
			var n = stack.pop_back()
			if n == null or not is_instance_valid(n):
				continue
			for ch in n.get_children():
				stack.append(ch)
				if ch is Control and (ch as Control).is_visible_in_tree():
					var r: Rect2 = (ch as Control).get_global_rect()
					if r.size.x >= 40.0 and r.size.x <= 200.0 and r.size.y >= 70.0 and r.size.y <= 190.0 and r.position.y >= vp.y * 0.72 and r.position.y < vp.y:
						_push_unique_rect(rects, r)
	var mc = GameCanvs.get("mobile_control")
	if mc != null and is_instance_valid(mc) and mc is CanvasItem and (mc as CanvasItem).is_visible_in_tree():
		for nm in ["MoveControl", "ActionButtonControl", "JumpBar"]:
			var n2 = mc.get_node_or_null(nm)
			if n2 is Control and (n2 as Control).is_visible_in_tree():
				_push_unique_rect(rects, (n2 as Control).get_global_rect())
		for ch2 in mc.get_children():
			if ch2 is Control and str(ch2.name) not in ["MoveControl", "ActionDragControl", "ActionButtonControl", "JumpBar", "MouseLine"] and (ch2 as Control).is_visible_in_tree():
				var r2: Rect2 = (ch2 as Control).get_global_rect()
				if r2.size.x >= 20.0 and r2.size.y >= 20.0 and r2.size.x < vp.x * 0.9 and r2.size.y < vp.y * 0.9:
					_push_unique_rect(rects, r2)
	return rects

func _allowed_top_for_span(xl: float, xr: float, top_base: float, bottom: float, occupied: Array, pad: float = 6.0) -> float:
	# Keep the bottom-anchored caption below any visible control that overlaps its horizontal span.
	var at := top_base
	for e in occupied:
		var r: Rect2 = e
		if minf(xr, r.end.x) - maxf(xl, r.position.x) <= 1.0:
			continue
		if r.end.y <= top_base or r.position.y >= bottom:
			continue
		if r.end.y >= bottom - 18.0:
			return bottom + 1.0
		at = maxf(at, r.end.y + pad)
	return minf(at, bottom)

func _find_free_span(vp: Vector2, occupied: Array, insets: Dictionary, bottom: float) -> Dictionary:
	var safe_l := maxf(4.0, float(insets.get("left", 0.0)) + 4.0)
	var safe_r := minf(vp.x - 4.0, vp.x - float(insets.get("right", 0.0)) - 4.0)
	var intervals: Array = [[safe_l, safe_r]]
	for e in occupied:
		var r: Rect2 = e
		if r.end.y <= bottom - 100.0 or r.position.y >= bottom:
			continue
		var cut_l := r.position.x - 9.0
		var cut_r := r.end.x + 9.0
		var next: Array = []
		for iv in intervals:
			var a: float = iv[0]
			var b: float = iv[1]
			if cut_r <= a or cut_l >= b:
				next.append([a, b])
			else:
				if cut_l > a + 1.0:
					next.append([a, minf(b, cut_l)])
				if cut_r < b - 1.0:
					next.append([maxf(a, cut_r), b])
		intervals = next
	var best_l := 0.0
	var best_r := 0.0
	var best_score := -1.0
	for iv in intervals:
		var a2: float = iv[0]
		var b2: float = iv[1]
		var w := b2 - a2
		if w < HUD_MIN_GAP:
			continue
		var mid := (a2 + b2) * 0.5
		var score := w - absf(mid - vp.x * 0.5) * 0.35
		if score > best_score:
			best_score = score
			best_l = a2
			best_r = b2
	if best_score < 0.0:
		return {}
	return {"ok": true, "left": best_l, "right": best_r, "width": best_r - best_l, "center_x": (best_l + best_r) * 0.5}

func _bottom_center_gap(vp: Vector2, occupied: Array, insets: Dictionary) -> Dictionary:
	var safe_l := maxf(4.0, float(insets.get("left", 0.0)) + 4.0)
	var safe_r := minf(vp.x - 4.0, vp.x - float(insets.get("right", 0.0)) - 4.0)
	var left_edge := -1.0
	var right_edge := -1.0
	for e in occupied:
		var r: Rect2 = e
		var cx: float = r.position.x + r.size.x * 0.5
		if cx < vp.x * 0.5:
			left_edge = maxf(left_edge, r.end.x)
		elif cx > vp.x * 0.5:
			if right_edge < 0.0:
				right_edge = r.position.x
			else:
				right_edge = minf(right_edge, r.position.x)
	if left_edge > 0.0 and right_edge > 0.0:
		var gl := maxf(safe_l, left_edge + 9.0)
		var gr := minf(safe_r, right_edge - 9.0)
		if gr - gl >= HUD_MIN_GAP:
			return {"ok": true, "left": gl, "right": gr, "width": gr - gl, "center_x": (gl + gr) * 0.5, "mode": "side-gap", "left_edge": left_edge, "right_edge": right_edge}
	var avail_w := maxf(80.0, safe_r - safe_l)
	var fb_w: float = minf(minf(vp.x * 0.52, 560.0), avail_w)
	var fb_l: float = clampf(vp.x * 0.5 - fb_w * 0.5, safe_l, maxf(safe_l, safe_r - fb_w))
	return {"ok": false, "left": fb_l, "right": fb_l + fb_w, "width": fb_w, "center_x": fb_l + fb_w * 0.5, "mode": "centered-fallback", "left_edge": left_edge, "right_edge": right_edge}

func _free_hud() -> void:
	if is_instance_valid(_hud_layer):
		_hud_layer.queue_free()
	_hud_layer = null
	_hud_root = null
	_hud_panel = null
	_hud_label = null
	_hud_style = null
	_hud_toggle = null
	_hud_toggle_rect = Rect2()
	_last_seq = -1
	_last_layout_key = ""

func _ensure_hud() -> void:
	if is_instance_valid(_hud_layer) and is_instance_valid(_hud_label) and is_instance_valid(_hud_root) and is_instance_valid(_hud_toggle):
		return
	if not _booted:
		return
	_free_hud()
	var layer := CanvasLayer.new()
	layer.name = "BetterAnalysisLayer"
	layer.layer = HUD_LAYER
	var tree := get_tree()
	if tree == null or tree.root == null:
		return
	tree.root.add_child(layer)
	var root := Control.new()
	root.name = "BA_HudRoot"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(root)
	var panel := PanelContainer.new()
	panel.name = "BA_SubtitlePanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.focus_mode = Control.FOCUS_NONE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.035, 0.055, 0.09, 0.30)
	style.border_color = Color(0.65, 0.85, 1.0, 0.16)
	style.set_border_width_all(1)
	style.set_corner_radius_all(9)
	style.content_margin_left = 12.0
	style.content_margin_right = 12.0
	style.content_margin_top = 6.0
	style.content_margin_bottom = 6.0
	panel.add_theme_stylebox_override("panel", style)
	root.add_child(panel)
	var label := Label.new()
	label.name = "BA_SubtitleLabel"
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.focus_mode = Control.FOCUS_NONE
	label.autowrap_mode = TextServer.AUTOWRAP_OFF
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, 0.95))
	label.add_theme_color_override("font_outline_color", Color(0.02, 0.035, 0.06, 0.88))
	label.add_theme_constant_override("outline_size", 4)
	label.add_theme_constant_override("line_spacing", 2)
	label.add_theme_font_size_override("font_size", int(clampf(float(_cfg.get("font_size", 20.0)), 14.0, 28.0)))
	panel.add_child(label)
	# Mobile-only floating touch toggle ("解说 开/关"). PC uses F8 and the settings switch.
	var toggle := Button.new()
	toggle.name = "BA_TouchToggle"
	toggle.text = "解说\n开"
	toggle.focus_mode = Control.FOCUS_NONE
	toggle.mouse_filter = Control.MOUSE_FILTER_STOP
	toggle.action_mode = BaseButton.ACTION_MODE_BUTTON_RELEASE
	toggle.add_theme_font_size_override("font_size", 14)
	toggle.add_theme_color_override("font_color", Color(0.92, 0.97, 1.0, 0.92))
	toggle.add_theme_color_override("font_pressed_color", Color(1.0, 1.0, 1.0, 1.0))
	for st_name in ["normal", "hover", "pressed", "focus", "disabled"]:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(0.035, 0.055, 0.09, 0.58 if st_name == "normal" else 0.78)
		sb.border_color = Color(0.65, 0.85, 1.0, 0.38)
		sb.set_border_width_all(1)
		sb.set_corner_radius_all(12)
		sb.content_margin_left = 4.0
		sb.content_margin_right = 4.0
		sb.content_margin_top = 3.0
		sb.content_margin_bottom = 3.0
		toggle.add_theme_stylebox_override(st_name, sb)
	toggle.pressed.connect(_on_touch_toggle_pressed)
	root.add_child(toggle)
	toggle.visible = false
	_hud_layer = layer
	_hud_root = root
	_hud_panel = panel
	_hud_label = label
	_hud_style = style
	_hud_toggle = toggle
	_hud_toggle_rect = Rect2()
	panel.visible = false
	_last_seq = -1
	_last_layout_key = ""

func _on_touch_toggle_pressed() -> void:
	_toggle_enabled()

func _refresh_touch_toggle_text() -> void:
	if is_instance_valid(_hud_toggle):
		_hud_toggle.text = "解说\n开" if bool(_cfg.get("enabled", true)) else "解说\n关"

func _update_touch_toggle() -> void:
	if not is_instance_valid(_hud_toggle) or not is_instance_valid(_hud_root):
		return
	var show_touch := _is_touch_ui()
	var ctx_ok := true if _test_mode else _can_show_hud_context()
	if not show_touch or not ctx_ok or not _booted:
		_hud_toggle.visible = false
		return
	var vp := get_viewport().get_visible_rect().size
	var insets := _get_safe_insets(vp)
	var occupied := _collect_occupied(vp)
	var w := 58.0
	var h := 48.0
	var safe_l := float(insets.get("left", 0.0)) + 6.0
	var safe_r := vp.x - float(insets.get("right", 0.0)) - 6.0
	var safe_t := float(insets.get("top", 0.0)) + 6.0
	var candidates: Array = []
	for frac in [0.34, 0.42, 0.50, 0.26, 0.58, 0.66]:
		candidates.append(Vector2(safe_l, clampf(vp.y * frac - h * 0.5, safe_t, vp.y - float(insets.get("bottom", 0.0)) - h - 6.0)))
		candidates.append(Vector2(safe_r - w, clampf(vp.y * frac - h * 0.5, safe_t, vp.y - float(insets.get("bottom", 0.0)) - h - 6.0)))
	var chosen := Vector2(safe_l, clampf(vp.y * 0.34, safe_t, vp.y - h - 6.0))
	for c in candidates:
		var r := Rect2(c, Vector2(w, h))
		if is_instance_valid(_hud_panel) and _hud_panel.visible:
			var pr := Rect2(_hud_panel.position, _hud_panel.size)
			if r.intersects(pr):
				continue
		var hit := false
		for e in occupied:
			if r.intersects(e):
				hit = true
				break
		if not hit:
			chosen = c
			break
	_hud_toggle.position = chosen
	_hud_toggle.size = Vector2(w, h)
	_hud_toggle.custom_minimum_size = Vector2(w, h)
	_hud_toggle_rect = Rect2(chosen, Vector2(w, h))
	_refresh_touch_toggle_text()
	_hud_toggle.visible = true

func _ground_canvas_y() -> float:
	var g = Game.get("ground")
	if g != null and is_instance_valid(g) and g is Line2D:
		var xf: Transform2D = (g as Line2D).get_global_transform_with_canvas()
		var y := (xf * Vector2.ZERO).y
		if is_finite(y) and y > 0.0:
			return y
	return -1.0

func _apply_caption(cap: Dictionary) -> void:
	if not is_instance_valid(_hud_root) or not is_instance_valid(_hud_panel) or not is_instance_valid(_hud_label):
		return
	if cap.is_empty():
		if _hud_panel.visible:
			_hud_panel.visible = false
		_last_seq = -1
		_last_layout_key = ""
		return
	var text := str(cap.get("text", ""))
	var seq := int(cap.get("seq", 0))
	var vp := get_viewport().get_visible_rect().size
	var gy := _ground_canvas_y()
	var tone := str(cap.get("tone", ""))
	var insets_key := _get_safe_insets(vp)
	var safe_key := "%s|%.1f|%.1f|%.1f|%.1f" % [str(insets_key.get("source", "")), float(insets_key.get("left", 0.0)), float(insets_key.get("right", 0.0)), float(insets_key.get("top", 0.0)), float(insets_key.get("bottom", 0.0))]
	var key := "%d|%s|%s|%.1f|%.1f|%.1f|%.2f|%.1f|%.1f|%.1f|%s|%s|%s" % [seq, text, tone, vp.x, vp.y, gy, float(_cfg.get("font_size", 20.0)), float(_cfg.get("opacity", 0.30)), float(_cfg.get("offset_y", 0.0)), float(_cfg.get("duration_scale", 1.0)), str(cap.get("event_id", "")), str(_is_mobile_device()), safe_key]
	if key == _last_layout_key and _hud_panel.visible:
		return
	_last_layout_key = key
	_layout_caption(text, seq, tone, vp, gy)
	_update_touch_toggle()

func _is_ascii_word_char(c: int) -> bool:
	return (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95 or c == 58 or c == 46 or c == 47 or c == 37 or c == 43 or c == 45 or c == 35 or c == 64

func _is_forbidden_line_start(ch: String) -> bool:
	return ch in ["，", "。", "！", "？", "；", "：", "、", "）", "》", "」", "』", "】", "”", "’", "…", ",", ".", "!", "?", ":", ";", ")", "]", "}"]

func _is_forbidden_line_end(ch: String) -> bool:
	return ch in ["（", "《", "「", "『", "【", "“", "‘", "(", "[", "{"]

func _text_width(fnt: Font, s: String, fs: int) -> float:
	return fnt.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x

func _wrap_caption_lines(text: String, fnt: Font, fs: int, max_w: float) -> Array:
	# Manual CJK-friendly wrapping: keep scores/ASCII words intact, never start a line with closing punctuation,
	# never end a line with an opening bracket/quote, and keep team-name middle dots joined.
	var raw: Array = []
	var i := 0
	while i < text.length():
		var ch := text.substr(i, 1)
		var c := ch.unicode_at(0)
		if c == 32 or c == 9:
			raw.append(" ")
			i += 1
		elif _is_ascii_word_char(c):
			var j := i + 1
			while j < text.length() and _is_ascii_word_char(text.substr(j, 1).unicode_at(0)):
				j += 1
			raw.append(text.substr(i, j - i))
			i = j
		else:
			raw.append(ch)
			i += 1
	var units: Array = []
	var join_next := false
	for t in raw:
		var ts := str(t)
		if ts == " ":
			units.append(" ")
			join_next = false
		elif ts == "·":
			if units.size() > 0 and str(units[units.size() - 1]) != " ":
				units[units.size() - 1] = str(units[units.size() - 1]) + "·"
			else:
				units.append("·")
			join_next = true
		elif join_next and units.size() > 0 and str(units[units.size() - 1]) != " ":
			units[units.size() - 1] = str(units[units.size() - 1]) + ts
			join_next = false
		elif _is_forbidden_line_start(ts):
			if units.size() > 0 and str(units[units.size() - 1]) != " ":
				units[units.size() - 1] = str(units[units.size() - 1]) + ts
			else:
				units.append(ts)
		elif _is_forbidden_line_end(ts):
			units.append(ts)
			join_next = true
		else:
			units.append(ts)
			join_next = false
	var max_width := maxf(max_w, 24.0)
	var lines: Array = []
	var cur := ""
	for u in units:
		var us := str(u)
		if us == " ":
			if cur != "" and not cur.ends_with(" "):
				cur += " "
			continue
		var test := cur + us
		if _text_width(fnt, test, fs) <= max_width:
			cur = test
		else:
			if cur.strip_edges() != "":
				lines.append(cur.strip_edges())
				cur = ""
			if _text_width(fnt, us, fs) <= max_width:
				cur = us
			else:
				for k in range(us.length()):
					var ch2 := us.substr(k, 1)
					if cur != "" and _text_width(fnt, cur + ch2, fs) > max_width:
						lines.append(cur.strip_edges())
						cur = ""
					cur += ch2
	if cur.strip_edges() != "":
		lines.append(cur.strip_edges())
	if lines.is_empty():
		lines.append("")
	return lines

func _measure_wrapped_lines(fnt: Font, lines: Array, fs: int) -> Vector2:
	var joined := "\n".join(PackedStringArray(lines))
	var sz: Vector2 = fnt.get_multiline_string_size(joined, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
	var maxw := 0.0
	for l in lines:
		maxw = maxf(maxw, _text_width(fnt, str(l), fs))
	return Vector2(maxw, sz.y)

func _layout_caption(text: String, seq: int, tone: String, vp: Vector2, gy: float) -> void:
	var ground_y := gy if gy > 0.0 else vp.y * 0.72
	var mobile := _is_mobile_device()
	var insets := _get_safe_insets(vp)
	var top_base := maxf(ground_y + 5.0, float(insets.get("top", 0.0)) + 4.0)
	var occupied := _collect_occupied(vp)
	var gap := _bottom_center_gap(vp, occupied, insets)
	var x_left: float = float(gap.get("left", 0.0))
	var x_right: float = float(gap.get("right", 0.0))
	var center_x: float = float(gap.get("center_x", vp.x * 0.5))
	var default_bottom := vp.y - maxf(26.0, vp.y * 0.045) - float(insets.get("bottom", 0.0))
	var off := clampf(float(_cfg.get("offset_y", 0.0)), -24.0, 24.0)
	var bottom := default_bottom + off
	bottom = clampf(bottom, top_base + 26.0, vp.y - maxf(10.0, float(insets.get("bottom", 0.0)) + 6.0))
	var allowed_top := _allowed_top_for_span(x_left, x_right, top_base, bottom, occupied)
	if bottom - allowed_top < 40.0:
		var alt := _find_free_span(vp, occupied, insets, bottom)
		if not alt.is_empty():
			x_left = float(alt["left"])
			x_right = float(alt["right"])
			center_x = float(alt["center_x"])
			gap["left"] = x_left
			gap["right"] = x_right
			gap["width"] = x_right - x_left
			gap["ok"] = true
			gap["mode"] = "free-span-fallback"
			allowed_top = _allowed_top_for_span(x_left, x_right, top_base, bottom, occupied)
	if bottom - allowed_top < 24.0:
		_hud_panel.visible = false
		return
	var width: float = maxf(80.0, x_right - x_left)
	var max_h: float = minf(bottom - allowed_top, 190.0)
	var opacity := clampf(float(_cfg.get("opacity", 0.30)), 0.10, 0.70)
	var density_scale := 1.12 if mobile else 1.0
	var base_fs := int(round(clampf(float(_cfg.get("font_size", 20.0)) * density_scale, 14.0, 34.0)))
	var pad_x := 12.0 * (1.10 if mobile else 1.0)
	var pad_y := 6.0 * (1.10 if mobile else 1.0)
	var wrap_w: float = maxf(80.0, width - pad_x * 2.0)
	_hud_style.bg_color = Color(0.035, 0.055, 0.09, opacity)
	_hud_style.border_color = Color(0.65, 0.85, 1.0, clampf(opacity * 0.55, 0.08, 0.35))
	_hud_style.content_margin_left = pad_x
	_hud_style.content_margin_right = pad_x
	_hud_style.content_margin_top = pad_y
	_hud_style.content_margin_bottom = pad_y
	_hud_label.modulate = Color(1, 1, 1, 1)
	_hud_label.add_theme_color_override("font_color", Color(1.0, 1.0, 1.0, clampf(0.78 + opacity * 0.45, 0.82, 0.98)))
	var fnt: Font = _hud_label.get_theme_font("font")
	var chosen_fs := 11
	var chosen_height := 0.0
	var chosen_w := 0.0
	var chosen_text := text
	var chosen_lines: Array = []
	var hpad_total := pad_x * 2.0
	var vpad_total := pad_y * 2.0
	var ok := false
	var min_fs := 11
	for fs in range(base_fs, min_fs - 1, -1):
		var ls := _wrap_caption_lines(text, fnt, fs, wrap_w)
		var mz := _measure_wrapped_lines(fnt, ls, fs)
		if mz.y + vpad_total <= max_h:
			chosen_fs = fs
			chosen_lines = ls
			chosen_height = mz.y
			chosen_w = minf(maxf(mz.x, 40.0), wrap_w)
			chosen_text = text
			ok = true
			break
	if not ok:
		# Extremely long names/templates: trim from the end with ellipsis until it fits the safe caption band.
		var chars := text.length()
		while chars > 5 and not ok:
			chars -= 1
			var t_to_try := text.substr(0, chars) + "…"
			for fs in range(base_fs, min_fs - 1, -1):
				var ls2 := _wrap_caption_lines(t_to_try, fnt, fs, wrap_w)
				var mz2 := _measure_wrapped_lines(fnt, ls2, fs)
				if mz2.y + vpad_total <= max_h:
					chosen_fs = fs
					chosen_lines = ls2
					chosen_height = mz2.y
					chosen_w = minf(maxf(mz2.x, 40.0), wrap_w)
					chosen_text = t_to_try
					ok = true
					break
	if not ok:
		chosen_fs = min_fs
		chosen_lines = _wrap_caption_lines(text, fnt, min_fs, wrap_w)
		var mz3 := _measure_wrapped_lines(fnt, chosen_lines, min_fs)
		chosen_height = minf(mz3.y, maxf(1.0, max_h - vpad_total))
		chosen_w = minf(maxf(mz3.x, 40.0), wrap_w)
		chosen_text = text
	var panel_w: float = clampf(chosen_w + hpad_total + 4.0, minf(width, 150.0), width)
	# Multi-line captions use the full measured gap width; single-line captions shrink to the text width.
	if chosen_lines.size() > 1:
		panel_w = width
	var panel_h: float = minf(chosen_height + vpad_total + 2.0, max_h + 2.0)
	_hud_label.add_theme_font_size_override("font_size", chosen_fs)
	_hud_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_hud_label.text = "\n".join(PackedStringArray(chosen_lines))
	_hud_label.custom_minimum_size = Vector2(0, 0)
	_hud_label.size = Vector2(wrap_w, chosen_height)
	_hud_panel.size = Vector2(panel_w, panel_h)
	_hud_panel.custom_minimum_size = Vector2.ZERO
	var safe_l := float(insets.get("left", 0.0)) + 4.0
	var safe_r := vp.x - float(insets.get("right", 0.0)) - 4.0
	var px: float = clampf(center_x - panel_w * 0.5, maxf(4.0, safe_l), maxf(maxf(4.0, safe_l), minf(x_right, safe_r) - panel_w))
	var py: float = maxf(bottom - panel_h, allowed_top)
	_hud_panel.position = Vector2(px, py)
	_hud_panel.visible = true
	_hud_root.visible = true
	_last_layout_metrics = {
		"seq": seq, "text": chosen_text, "full_text": text, "tone": tone, "font_size": chosen_fs,
		"panel_rect": [px, py, panel_w, panel_h], "x": px, "y": py, "w": panel_w, "h": panel_h,
		"bottom": py + panel_h, "top": py, "ground_y": ground_y, "top_limit": top_base, "allowed_top": allowed_top,
		"viewport": [vp.x, vp.y], "gap_ok": bool(gap.get("ok", false)), "gap_width": width, "gap_mode": str(gap.get("mode", "")), "gap_left": x_left, "gap_right": x_right,
		"center_x": center_x, "font_default": base_fs, "opacity": opacity, "truncated": chosen_text != text,
		"wrapped_lines": chosen_lines.duplicate(), "label_text": _hud_label.text,
		"label_line_count": _hud_label.get_line_count(), "mobile": mobile, "touch_ui": _is_touch_ui(),
		"density_scale": density_scale, "safe_insets": insets.duplicate(true), "occupied_count": occupied.size(),
		"physical_scale": [get_window().size.x / vp.x, get_window().size.y / vp.y] if vp.x > 0.0 and vp.y > 0.0 else [0.0, 0.0],
		"screen_dpi": DisplayServer.screen_get_dpi(), "touch_toggle_rect": [_hud_toggle_rect.position.x, _hud_toggle_rect.position.y, _hud_toggle_rect.size.x, _hud_toggle_rect.size.y],
	}

# ============================ Settings UI ============================
func _free_settings_ui() -> void:
	for n in _settings_nodes:
		if n != null and is_instance_valid(n):
			n.queue_free()
	_settings_nodes.clear()
	_ui.clear()

func _label(text: String, size: int = 17, color: Color = Color(1, 1, 1, 1)) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l

func _touch_target_height() -> float:
	return 46.0 if _is_touch_ui() else 36.0

func _touch_slider_height() -> float:
	return 46.0 if _is_touch_ui() else 34.0

func _platform_control_hint() -> String:
	if _is_touch_ui():
		return "对局中可点屏幕左侧悬浮的「解说 开/关」按钮一键开关字幕；设置改动即时保存。Android/移动端自动适配触控按钮、安全区与宽屏比例。"
	return "对局中可按 F8 一键开关字幕；设置改动即时保存。Windows 与 Android 共用同一套解说引擎，移动端自动适配触控按钮与安全区。"

func _make_block(parent: Node, label_text: String, font_size: int = 17) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 2)
	parent.add_child(box)
	_settings_nodes.append(box)
	var lab := _label(label_text, font_size)
	lab.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(lab)
	return box

func _make_option_block(page: Node, label_text: String, ctrl_name: String, labels: Array, cfg_key: String, ids: Array, default_idx: int) -> OptionButton:
	var box := _make_block(page, label_text, 17)
	var opt := OptionButton.new()
	opt.name = ctrl_name
	opt.focus_mode = Control.FOCUS_NONE
	opt.add_theme_font_size_override("font_size", 17)
	opt.custom_minimum_size = Vector2(0, _touch_target_height())
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for s in labels:
		opt.add_item(str(s))
	opt.select(default_idx)
	opt.item_selected.connect(func(idx: int) -> void: _ui_set(cfg_key, ids[clampi(idx, 0, ids.size() - 1)]))
	box.add_child(opt)
	_ui[cfg_key] = opt
	return opt

func _make_slider_block(page: Node, label_text: String, ctrl_name: String, minv: float, maxv: float, step: float, cfg_key: String) -> HSlider:
	var box := _make_block(page, label_text, 17)
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 10)
	box.add_child(row)
	var sl := HSlider.new()
	sl.name = ctrl_name
	sl.min_value = minv
	sl.max_value = maxv
	sl.step = step
	sl.focus_mode = Control.FOCUS_NONE
	sl.custom_minimum_size = Vector2(180, _touch_slider_height())
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sl.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sl.value_changed.connect(func(v: float) -> void: _ui_set(cfg_key, v))
	row.add_child(sl)
	var val := _label("", 15, Color(1, 1, 1, 0.82))
	val.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(val)
	_ui[cfg_key] = sl
	_ui[cfg_key + "_label"] = val
	return sl

func _make_check(page: Node, ctrl_name: String, text: String, font_size: int = 17) -> CheckBox:
	var cb := CheckBox.new()
	cb.name = ctrl_name
	cb.text = text
	cb.focus_mode = Control.FOCUS_NONE
	cb.add_theme_font_size_override("font_size", font_size)
	cb.custom_minimum_size = Vector2(0, _touch_target_height())
	cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(cb)
	_settings_nodes.append(cb)
	return cb

func _ensure_settings_ui() -> void:
	if not _booted:
		return
	if _ui.size() > 0:
		var all_ok := true
		for k in _ui:
			var n = _ui[k]
			if n == null or not is_instance_valid(n) or not n.is_inside_tree():
				all_ok = false
				break
		if all_ok and _settings_nodes.size() > 0:
			return
		_free_settings_ui()
	var st = GameCanvs.get("setting")
	if st == null or not is_instance_valid(st):
		return
	var pages = st.get("setting_dic")
	if not (pages is Dictionary) or not pages.has(SETTINGS_PAGE):
		return
	var page = pages[SETTINGS_PAGE]
	if page == null or not is_instance_valid(page):
		return
	_ui_guard = true
	var title := _label("— 比赛解说（BetterAnalysis）—", 19, Color(0.62, 0.86, 1.0, 1.0))
	title.name = "BetterAnalysis_Title"
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(title)
	_settings_nodes.append(title)
	var hint_text := "本地纯模板实时字幕，不联网、无需 API key。默认混合（专业+轻松约3:1）、频率“多”；完美拦网失败、换人/入座、接起/防起、二传/组织四类默认关闭，过程句仅在“多”档且打开对应开关后生效。\n" + _platform_control_hint()
	var hint := _label(hint_text, 14, Color(1, 1, 1, 0.70))
	hint.name = "BetterAnalysis_Hint"
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.custom_minimum_size = Vector2(0, 0)
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(hint)
	_settings_nodes.append(hint)
	# Master switch
	var cb_enable := _make_check(page, "BetterAnalysis_Enabled", "开启实时解说字幕", 18)
	cb_enable.button_pressed = bool(_cfg.get("enabled", true))
	cb_enable.toggled.connect(func(v: bool) -> void: _ui_set("enabled", v))
	_ui["enabled"] = cb_enable
	# Tone
	_make_option_block(page, "解说口吻", "BetterAnalysis_Tone", TONE_LABELS, "tone_mode", TONE_IDS, maxi(0, TONE_IDS.find(str(_cfg.get("tone_mode", "mixed")))))
	# Mix concentration
	var sl_mix := _make_slider_block(page, "混合轻松浓度（仅“混合”口吻生效）", "BetterAnalysis_MixRatio", 0.0, 0.5, 0.05, "mix_light_ratio")
	sl_mix.value = float(_cfg.get("mix_light_ratio", 0.25))
	# Frequency tier
	_make_option_block(page, "实时频率档", "BetterAnalysis_Frequency", FREQ_LABELS, "frequency_tier", FREQ_IDS, maxi(0, FREQ_IDS.find(str(_cfg.get("frequency_tier", "many")))))
	# Four default-off event switches
	var cb_fail := _make_check(page, "BetterAnalysis_ShowPerfectBlockFail", "播放「完美拦网失败」句（E12，默认关）")
	cb_fail.button_pressed = bool(_cfg.get("show_perfect_block_fail", false))
	cb_fail.toggled.connect(func(v: bool) -> void: _ui_set("show_perfect_block_fail", v))
	_ui["show_perfect_block_fail"] = cb_fail
	var cb_roster := _make_check(page, "BetterAnalysis_ShowRosterChange", "播放「换人/入座」句（E20，默认关）")
	cb_roster.button_pressed = bool(_cfg.get("show_roster_change", false))
	cb_roster.toggled.connect(func(v: bool) -> void: _ui_set("show_roster_change", v))
	_ui["show_roster_change"] = cb_roster
	var cb_recv := _make_check(page, "BetterAnalysis_ShowReceptionProcess", "播放「接起/防起」过程句（E04，默认关）")
	cb_recv.button_pressed = bool(_cfg.get("show_reception_process", false))
	cb_recv.toggled.connect(func(v: bool) -> void: _ui_set("show_reception_process", v))
	_ui["show_reception_process"] = cb_recv
	var cb_set := _make_check(page, "BetterAnalysis_ShowSetProcess", "播放「二传/组织」过程句（E06，默认关）")
	cb_set.button_pressed = bool(_cfg.get("show_set_process", false))
	cb_set.toggled.connect(func(v: bool) -> void: _ui_set("show_set_process", v))
	_ui["show_set_process"] = cb_set
	# Subtitle look & position
	var sl_fs := _make_slider_block(page, "字幕字号（对数自适应；移动端自动放大）", "BetterAnalysis_FontSize", 14.0, 28.0, 1.0, "font_size")
	sl_fs.value = float(_cfg.get("font_size", 20.0))
	var sl_op := _make_slider_block(page, "字幕底色不透明度（越低越透）", "BetterAnalysis_Opacity", 0.10, 0.70, 0.05, "opacity")
	sl_op.value = float(_cfg.get("opacity", 0.30))
	var sl_off := _make_slider_block(page, "字幕位置微调（负=上移，仍不越过地面线）", "BetterAnalysis_OffsetY", -24.0, 24.0, 2.0, "offset_y")
	sl_off.value = float(_cfg.get("offset_y", 0.0))
	# Duration
	_make_option_block(page, "字幕停留时长（任何句 ≤4.5 秒）", "BetterAnalysis_Duration", DUR_LABELS, "duration_scale", DUR_IDS, 1)
	# TTS placeholder (reserved, disabled)
	var cb_tts := _make_check(page, "BetterAnalysis_TtsReserved", "系统 TTS 语音（架构预留，后续版本开放；当前关闭）", 16)
	cb_tts.button_pressed = false
	cb_tts.disabled = true
	cb_tts.modulate = Color(1, 1, 1, 0.55)
	_ui["tts"] = cb_tts
	# Reset button
	var btn_reset := Button.new()
	btn_reset.name = "BetterAnalysis_ResetDefaults"
	btn_reset.text = "恢复默认解说设置"
	btn_reset.focus_mode = Control.FOCUS_NONE
	btn_reset.add_theme_font_size_override("font_size", 17)
	btn_reset.custom_minimum_size = Vector2(0, _touch_target_height())
	btn_reset.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_reset.pressed.connect(_reset_defaults)
	page.add_child(btn_reset)
	_settings_nodes.append(btn_reset)
	_ui["reset_btn"] = btn_reset
	_ui_guard = false
	_refresh_settings_ui()

func _refresh_settings_ui() -> void:
	if _ui.is_empty():
		return
	_ui_guard = true
	if _ui.has("enabled") and is_instance_valid(_ui["enabled"]):
		_ui["enabled"].set_pressed_no_signal(bool(_cfg.get("enabled", true)))
	if _ui.has("tone_mode") and is_instance_valid(_ui["tone_mode"]):
		_ui["tone_mode"].select(maxi(0, TONE_IDS.find(str(_cfg.get("tone_mode", "mixed")))))
	if _ui.has("frequency_tier") and is_instance_valid(_ui["frequency_tier"]):
		_ui["frequency_tier"].select(maxi(0, FREQ_IDS.find(str(_cfg.get("frequency_tier", "many")))))
	if _ui.has("mix_light_ratio") and is_instance_valid(_ui["mix_light_ratio"]):
		_ui["mix_light_ratio"].set_value_no_signal(float(_cfg.get("mix_light_ratio", 0.25)))
	if _ui.has("font_size") and is_instance_valid(_ui["font_size"]):
		_ui["font_size"].set_value_no_signal(float(_cfg.get("font_size", 20.0)))
	if _ui.has("opacity") and is_instance_valid(_ui["opacity"]):
		_ui["opacity"].set_value_no_signal(float(_cfg.get("opacity", 0.30)))
	if _ui.has("offset_y") and is_instance_valid(_ui["offset_y"]):
		_ui["offset_y"].set_value_no_signal(float(_cfg.get("offset_y", 0.0)))
	for key in ["show_perfect_block_fail", "show_roster_change", "show_reception_process", "show_set_process"]:
		if _ui.has(key) and is_instance_valid(_ui[key]):
			_ui[key].set_pressed_no_signal(bool(_cfg.get(key, false)))
	if _ui.has("duration_scale") and is_instance_valid(_ui["duration_scale"]):
		var idx := 0
		var dv := float(_cfg.get("duration_scale", 1.0))
		var best := 9.0
		for i in range(DUR_IDS.size()):
			if absf(float(DUR_IDS[i]) - dv) < best:
				best = absf(float(DUR_IDS[i]) - dv)
				idx = i
		_ui["duration_scale"].select(idx)
	_update_settings_labels()
	_ui_guard = false

func _update_settings_labels() -> void:
	var r := float(_cfg.get("mix_light_ratio", 0.25))
	if _ui.has("mix_light_ratio_label") and is_instance_valid(_ui["mix_light_ratio_label"]):
		if r <= 0.001:
			_ui["mix_light_ratio_label"].text = "纯专业（不穿插轻松）"
		else:
			var every := int(round(1.0 / r))
			_ui["mix_light_ratio_label"].text = "%d%%（约每 %d 句 1 句轻松）" % [int(round(r * 100.0)), every]
	if _ui.has("font_size_label") and is_instance_valid(_ui["font_size_label"]):
		_ui["font_size_label"].text = "%d" % int(round(float(_cfg.get("font_size", 20.0))))
	if _ui.has("opacity_label") and is_instance_valid(_ui["opacity_label"]):
		_ui["opacity_label"].text = "%d%%（越低越透）" % int(round(float(_cfg.get("opacity", 0.30)) * 100.0))
	if _ui.has("offset_y_label") and is_instance_valid(_ui["offset_y_label"]):
		var ov := float(_cfg.get("offset_y", 0.0))
		_ui["offset_y_label"].text = ("%+d" % int(round(ov))) if absf(ov) > 0.01 else "0"

func _ui_set(key: String, value: Variant) -> void:
	if _ui_guard:
		return
	_set_cfg_value(key, value)
	_update_settings_labels()

func _reset_defaults() -> void:
	_cfg = DEFAULT_CONFIG.duplicate(true)
	_sanitize_config()
	_apply_cfg_to_engine()
	_save_config()
	_refresh_settings_ui()
	_last_layout_key = ""
	if _engine != null:
		_engine.reset()
	_apply_caption({})

# ============================ Test hooks ============================
func test_begin(force_visible: bool = true) -> void:
	_test_mode = true
	_test_force_visible = force_visible
	_test_now_ms = Time.get_ticks_msec()
	if _engine != null:
		_engine.reset()
		_engine.clear_history()
	_hud_layer = _hud_layer
	_ensure_hud()
	_apply_caption({})
	print(TAG, " TEST_BEGIN game=", Game.version, " hud=", is_instance_valid(_hud_panel))

func test_end() -> void:
	_test_mode = false
	_safe_override = {}
	_apply_caption({})
	if _engine != null:
		_engine.reset()

func test_set_safe_override(d: Dictionary) -> void:
	_safe_override = d.duplicate(true)
	_last_layout_key = ""
	_apply_caption({})

func test_clear_safe_override() -> void:
	_safe_override = {}
	_last_layout_key = ""

func test_reset(now_ms: int) -> void:
	if _engine != null:
		_engine.reset()
		_engine.clear_history()
	_test_now_ms = now_ms
	_apply_caption({})

func test_set_cfg(key: String, value: Variant) -> void:
	_set_cfg_value(key, value)
	_refresh_settings_ui()

func test_observe(snap: Dictionary, now_ms: int = -1) -> Dictionary:
	if now_ms < 0:
		_test_now_ms += 16
		now_ms = _test_now_ms
	else:
		_test_now_ms = now_ms
	if _engine == null:
		return {}
	_engine.set_config(_engine_cfg())
	var cap: Dictionary = _engine.observe(snap, now_ms, _test_force_visible)
	_apply_caption(cap)
	_update_touch_toggle()
	return cap

func test_tick(now_ms: int) -> Dictionary:
	_test_now_ms = now_ms
	if _engine == null:
		return {}
	var cap: Dictionary = _engine.tick(now_ms, _test_force_visible)
	_apply_caption(cap)
	_update_touch_toggle()
	return cap

func test_fire_perfect_block(team: int, slot: int, success: bool, now_ms: int) -> Dictionary:
	_test_now_ms = now_ms
	if _engine == null:
		return {}
	_engine.set_config(_engine_cfg())
	var cap: Dictionary = _engine.perfect_block_event(team, slot, success, now_ms, _test_force_visible)
	_apply_caption(cap)
	_update_touch_toggle()
	return cap

func get_debug_state() -> Dictionary:
	var now := _test_now_ms if _test_mode else Time.get_ticks_msec()
	var cur: Dictionary = _engine.peek(now) if _engine != null else {}
	var hist: Array = _engine.get_history() if _engine != null else []
	return {
		"version": VERSION, "game_version": str(Game.get("version")), "test_mode": _test_mode,
		"enabled": bool(_cfg.get("enabled", true)), "cfg": _cfg.duplicate(true),
		"current": cur, "history_count": hist.size(), "history": hist,
		"hud_metrics": _last_layout_metrics.duplicate(true),
		"hud_panel_visible": is_instance_valid(_hud_panel) and _hud_panel.visible,
		"hud_panel_mouse_filter": int(_hud_panel.mouse_filter) if is_instance_valid(_hud_panel) else -1,
		"hud_label_mouse_filter": int(_hud_label.mouse_filter) if is_instance_valid(_hud_label) else -1,
		"hud_root_mouse_filter": int(_hud_root.mouse_filter) if is_instance_valid(_hud_root) else -1,
		"hud_panel_is_modal": is_instance_valid(_hud_panel) and _hud_panel.is_in_group(&"cv_modal_overlay"),
		"mobile": _is_mobile_device(), "touch_ui": _is_touch_ui(),
		"is_touchscreen_available": bool(DisplayServer.call("is_touchscreen_available")) if DisplayServer.has_method("is_touchscreen_available") else false,
		"os_name": OS.get_name(), "screen_dpi": DisplayServer.screen_get_dpi(),
		"touch_toggle_visible": is_instance_valid(_hud_toggle) and _hud_toggle.visible,
		"touch_toggle_rect": [_hud_toggle_rect.position.x, _hud_toggle_rect.position.y, _hud_toggle_rect.size.x, _hud_toggle_rect.size.y],
		"touch_toggle_mouse_filter": int(_hud_toggle.mouse_filter) if is_instance_valid(_hud_toggle) else -1,
		"touch_toggle_text": str(_hud_toggle.text) if is_instance_valid(_hud_toggle) else "",
		"safe_insets": _get_safe_insets(get_viewport().get_visible_rect().size),
		"mobile_input_mode": _mobile_input_mode(),
	}

func _mobile_input_mode() -> Dictionary:
	var mc = GameCanvs.get("mobile_control")
	if mc == null or not is_instance_valid(mc):
		return {"available": false, "mode": "none"}
	var is_btn := bool(mc.get("IsButtonControl"))
	return {"available": true, "mode": "buttons" if is_btn else "drag", "is_button_control": is_btn, "support_atk": bool(mc.get("SupportAtk"))}

func get_hud_metrics() -> Dictionary:
	return _last_layout_metrics.duplicate(true)

func get_last_live_now() -> int:
	return _last_live_now
