extends Node
## BetterAnalysis — 比赛解说与赛后分析（实时纯模板字幕，本地离线，无需 API key）
## v0.2.0 P1：回放自动解说（读 .bin，与 ReplayPlayer 播放/暂停/seek/倍速同步，复用事件引擎/模板）+ 赛后报告。
## v0.1.0 P0：实时局面解说字幕 HUD + 设置保持。P2 BYOK/TTS 仅预留、默认关闭。

const TAG := "[BetterAnalysis]"
const VERSION := "0.3.1"
const CONFIG_PATH := "user://BetterAnalysis.json"
const REPORT_DIR := "user://BetterAnalysis/reports"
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
	"replay_commentary_enabled": true,
	"replay_rhythm": "ball",
}

const TONE_IDS := ["mixed", "pro", "hype", "data", "light"]
const TONE_LABELS := ["混合（专业+轻松，默认）", "专业", "激情", "数据（手动切换）", "轻松"]
const FREQ_IDS := ["low", "standard", "many"]
const FREQ_LABELS := ["少（只关键分/局末）", "标准（每分一句+少量球中插播）", "多（默认）"]
const DUR_IDS := [0.8, 1.0, 1.15]
const DUR_LABELS := ["短（×0.8）", "标准（×1.0，默认）", "长（×1.15）"]
const REPLAY_RHYTHM_IDS := ["ball", "key"]
const REPLAY_RHYTHM_LABELS := ["逐球（每回合主句 + 长回合/完美拦网插播；≥3×只保留关键句）", "关键时刻（仅 P0/P1、长回合与完美拦网）"]
const REPORT_PANEL_LAYER := 118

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

# ---- v0.3.0 realtime hot-path caches (event-driven HUD; no per-frame layout/scan) ----
var _perf_on := false
var _perf: Dictionary = {}
var _ctx_refs: Dictionary = {}
var _ctx_refs_token := -1
var _allow_token := -1
var _allow_cached := false
var _context_token := -1
var _context_cached := false
var _applied_sig := ""
var _applied_vp := Vector2.ZERO
var _next_touch_toggle_ms := 0
var _next_bind_ms := 0
var _safe_cache_vp := Vector2.ZERO
var _safe_cache_until := 0
var _safe_cache: Dictionary = {}
var _occ_cache_vp := Vector2.ZERO
var _occ_cache_until := 0
var _occ_cache_rects: Array = []
var _wrap_cache: Dictionary = {}
var _width_cache: Dictionary = {}
var _touch_ui_val := false
var _touch_ui_valid := false
var _gamecanvs_signals_connected := false
var _idle_timer: Timer = null
var _game_has_typing_left := false
var _typing_windows: Array = []
var _typing_windows_ms := -100000

# ---- v0.2.0 replay/report state ----
var _engine_script: GDScript = null
var _replay_script: GDScript = null
var _report_script: GDScript = null
var _tpl_data: Dictionary = {}
var _style_snapshot: Dictionary = {}
var _replay_hook_connected := false

# Background analysis (pure GDScript thread; never touches Game/scene nodes in worker).
var _bg_thread: Thread = null
var _bg_task: Dictionary = {}
var _bg_pending: Array = []
var _bg_generation := 0

# Live replay commentary
var _replay_active_path := ""
var _replay_analysis: Dictionary = {}
var _replay_analysis_path := ""
var _replay_cues: Array = []
var _replay_cues_dirty := true
var _replay_hud_was_active := false
var _replay_hud_mode := false
var _replay_last_caption_key := ""
var _replay_live_report: Dictionary = {}
var _replay_report_saved := false
var _replay_ended_seen_path := ""
var _replay_speed_current := 1.0
var _replay_active_cue_debug: Dictionary = {}

# Report panel + files
var _panel_open := false
var _panel_layer: CanvasLayer = null
var _panel_root: Control = null
var _panel_dim: ColorRect = null
var _panel_panel: PanelContainer = null
var _panel_body: RichTextLabel = null
var _panel_title: Label = null
var _panel_status: Label = null
var _panel_actions: HFlowContainer = null
var _panel_source: HFlowContainer = null
var _panel_replay_opt: OptionButton = null
var _panel_history_opt: OptionButton = null
var _panel_replay_paths: Array = []
var _panel_history_paths: Array = []
var _panel_selected_path := ""
var _panel_buttons: Dictionary = {}
var _report_current: Dictionary = {}
var _report_current_analysis: Dictionary = {}
var _report_current_paths: Dictionary = {}
var _panel_history_text := ""
var _panel_mode := "report"  # report / history / hint
var _panel_message := ""
var _panel_file_dialog: FileDialog = null
var _panel_file_dialog_cb: Callable
var _panel_last_vp := Vector2.ZERO
var _panel_awaiting_live := false

# ============================ v0.3.0 hot-path helpers ============================
func _pa(k: String, t0: int) -> void:
	if not _perf_on:
		return
	var d := Time.get_ticks_usec() - t0
	var e = _perf.get(k)
	if e == null:
		_perf[k] = {"n": 1, "sum": d, "max": d}
	else:
		e["n"] = int(e["n"]) + 1
		e["sum"] = int(e["sum"]) + d
		if d > int(e["max"]): e["max"] = d

func get_perf_state() -> Dictionary:
	var out := {"on": _perf_on, "sections": _perf.duplicate(true)}
	if _engine != null and _engine.get("prof_on"):
		out["engine"] = _engine.get("prof").duplicate(true)
	return out

func _invalidate_hot_caches(clear_measure: bool = false) -> void:
	_allow_token = -1
	_context_token = -1
	_applied_sig = ""
	_last_layout_key = ""
	_safe_cache_until = 0
	_occ_cache_until = 0
	_next_touch_toggle_ms = 0
	if clear_measure:
		_wrap_cache.clear()
		_width_cache.clear()

func _refresh_ctx_refs(force: bool = true) -> void:
	# Cache persistent GameCanvs node references; rescan only at boot / child tree change / stale token.
	var tok := int(Engine.get_process_frames() / 60)
	if not force and not _ctx_refs.is_empty() and tok == _ctx_refs_token:
		return
	_ctx_refs_token = tok
	if not _booted or not is_inside_tree() or not is_instance_valid(GameCanvs):
		_ctx_refs = {}
		return
	_ctx_refs = {
		"setting": GameCanvs.get("setting"), "menu": GameCanvs.get("menu"),
		"player_message": GameCanvs.get("player_message"), "message_control": GameCanvs.get("message_control"),
		"message": GameCanvs.get("message"), "card_control": GameCanvs.get("card_control"),
		"mobile_control": GameCanvs.get("mobile_control"),
		"card_root": GameCanvs.get_node_or_null("FightControl/CardControl"),
		"replay_player": get_node_or_null("/root/ReplayPlayer"),
		"tutorial_nodes": [],
	}
	var tut: Array = []
	for ch in GameCanvs.get_children():
		var cn := str(ch.name)
		if cn == "TutorialKeyPanel":
			tut.append(ch)
		elif cn == "TutorialOverlay":
			tut.append(ch)
	_ctx_refs["tutorial_nodes"] = tut

func _on_gamecanvs_child_changed(_node: Node) -> void:
	if not _booted or not is_inside_tree():
		return
	_refresh_ctx_refs(true)
	_occ_cache_until = 0
	_touch_ui_val = false
	_touch_ui_valid = false

func _exit_tree() -> void:
	if _gamecanvs_signals_connected and is_instance_valid(GameCanvs):
		if GameCanvs.child_entered_tree.is_connected(_on_gamecanvs_child_changed):
			GameCanvs.child_entered_tree.disconnect(_on_gamecanvs_child_changed)
		if GameCanvs.child_exiting_tree.is_connected(_on_gamecanvs_child_changed):
			GameCanvs.child_exiting_tree.disconnect(_on_gamecanvs_child_changed)
	_gamecanvs_signals_connected = false
	if _idle_timer != null and is_instance_valid(_idle_timer):
		_idle_timer.stop()

func _connect_gamecanvs_signals() -> void:
	if _gamecanvs_signals_connected or not is_instance_valid(GameCanvs):
		return
	if not GameCanvs.child_entered_tree.is_connected(_on_gamecanvs_child_changed):
		GameCanvs.child_entered_tree.connect(_on_gamecanvs_child_changed)
	if not GameCanvs.child_exiting_tree.is_connected(_on_gamecanvs_child_changed):
		GameCanvs.child_exiting_tree.connect(_on_gamecanvs_child_changed)
	_gamecanvs_signals_connected = true

func _get_allow_cached() -> bool:
	var tok := Engine.get_process_frames()
	if tok == _allow_token:
		return _allow_cached
	_allow_token = tok
	_allow_cached = bool(_cfg.get("enabled", true)) and _get_context_cached()
	return _allow_cached

func _get_context_cached() -> bool:
	var tok := Engine.get_process_frames()
	if tok == _context_token:
		return _context_cached
	_context_token = tok
	_context_cached = _can_show_hud_context()
	return _context_cached

func _setting_visible() -> bool:
	if not is_instance_valid(GameCanvs):
		return false
	var st = GameCanvs.get("setting")
	return st != null and is_instance_valid(st) and bool(st.get("visible"))

func _replay_playing() -> bool:
	var rp = _ctx_refs.get("replay_player")
	if rp == null or not is_instance_valid(rp):
		rp = get_node_or_null("/root/ReplayPlayer")
	return rp != null and bool(rp.get("is_playing"))

func _idle_work_pending() -> bool:
	if _panel_open or _bg_thread != null or not _bg_pending.is_empty():
		return true
	if _setting_visible() or _replay_playing():
		return true
	if _replay_active_path != "" and not _replay_report_saved:
		return true
	return false

func _get_idle_timer() -> Timer:
	if _idle_timer != null and is_instance_valid(_idle_timer):
		return _idle_timer
	_idle_timer = Timer.new()
	_idle_timer.name = "BetterAnalysisIdleWatch"
	_idle_timer.wait_time = 1.0
	_idle_timer.one_shot = false
	_idle_timer.autostart = false
	_idle_timer.process_mode = Node.PROCESS_MODE_ALWAYS
	_idle_timer.timeout.connect(_on_idle_timer_timeout)
	add_child(_idle_timer)
	return _idle_timer

func _ensure_runtime_processing() -> void:
	if not _booted:
		return
	if _idle_timer != null and is_instance_valid(_idle_timer) and not _idle_timer.is_stopped():
		_idle_timer.stop()
	if not is_processing():
		set_process(true)
	if not is_physics_processing():
		set_physics_process(true)

func _maybe_stop_idle_processing() -> void:
	# v0.3.1: when realtime commentary is OFF and there is nothing to service (no settings page/panel/replay/background work),
	# stop _process and _physics_process entirely. Only a 1 Hz watchdog Timer remains to wake us for settings/replay.
	if not _booted or _test_mode:
		return
	if bool(_cfg.get("enabled", true)):
		return
	if _idle_work_pending():
		return
	_ensure_hud()
	if is_processing():
		set_process(false)
	if is_physics_processing():
		set_physics_process(false)
	var tm := _get_idle_timer()
	if tm.is_stopped():
		tm.start(1.0)

func _on_idle_timer_timeout() -> void:
	var _ti := Time.get_ticks_usec()
	if not _booted or _test_mode or bool(_cfg.get("enabled", true)):
		if _idle_timer != null and is_instance_valid(_idle_timer):
			_idle_timer.stop()
		_pa("idle.watchdog", _ti)
		return
	if _idle_work_pending():
		_ensure_runtime_processing()
		_pa("idle.watchdog", _ti)
		return
	# Still idle: just keep the small touch re-enable button current at 1 Hz (no HUD panel / no engine / no layout).
	_ensure_hud()
	if _hud_toggle != null and is_instance_valid(_hud_toggle):
		_update_touch_toggle(true)
	_pa("idle.watchdog", _ti)

# ============================ Lifecycle ============================
func apply(mod_root: String) -> void:
	_booted = true
	_root = mod_root
	_perf_on = OS.get_environment("BA_PROFILE") == "1"
	# Run late in the frame so captions follow ReplayPlayer/BetterReplay's manual stepping on the same frame.
	process_priority = 100
	_load_config()
	_load_engine()
	_game_has_typing_left = Game.has_method("message_typing_left")
	_connect_gamecanvs_signals()
	_refresh_ctx_refs(true)
	_invalidate_hot_caches(true)
	_bind_player_signals()
	_connect_replay_hook()
	set_process(true)
	set_physics_process(true)
	print(TAG, " loaded version=", VERSION, " game=", Game.version, " config=", CONFIG_PATH, " templates=", _templates_ok, " replay_assets=", (_replay_script != null and _report_script != null), " style_players=", _style_snapshot.get("players", {}).size())

func reset() -> void:
	_shutdown_replay_worker()
	_booted = false
	set_process(false)
	set_physics_process(false)
	_unbind_player_signals()
	_disconnect_replay_hook()
	if _gamecanvs_signals_connected and is_instance_valid(GameCanvs):
		if GameCanvs.child_entered_tree.is_connected(_on_gamecanvs_child_changed):
			GameCanvs.child_entered_tree.disconnect(_on_gamecanvs_child_changed)
		if GameCanvs.child_exiting_tree.is_connected(_on_gamecanvs_child_changed):
			GameCanvs.child_exiting_tree.disconnect(_on_gamecanvs_child_changed)
	_gamecanvs_signals_connected = false
	if _idle_timer != null and is_instance_valid(_idle_timer):
		_idle_timer.stop()
		_idle_timer.queue_free()
	_idle_timer = null
	_free_hud()
	_free_settings_ui()
	_free_report_panel()
	_was_active = false
	_last_seq = -1
	_last_layout_key = ""
	_last_layout_metrics = {}
	_test_mode = false
	_perf.clear()
	_ctx_refs.clear()
	_typing_windows.clear()
	_typing_windows_ms = -100000
	_invalidate_hot_caches(true)
	if _engine != null:
		_engine.reset()
	_replay_active_path = ""
	_replay_analysis = {}
	_replay_analysis_path = ""
	_replay_cues = []
	_replay_cues_dirty = true
	_replay_hud_was_active = false
	_replay_hud_mode = false
	_replay_last_caption_key = ""
	_replay_live_report = {}
	_replay_report_saved = false
	_replay_ended_seen_path = ""
	_replay_active_cue_debug = {}
	_report_current = {}
	_report_current_analysis = {}
	_report_current_paths = {}
	_panel_open = false
	_panel_mode = "report"
	_panel_message = ""
	_panel_history_text = ""

func uninstall(_mod_root: String) -> void:
	if FileAccess.file_exists(CONFIG_PATH):
		DirAccess.remove_absolute(CONFIG_PATH)
	# Remove only our own generated reports directory.
	var d := DirAccess.open(REPORT_DIR)
	if d != null:
		for fn in d.get_files():
			if fn.ends_with(".md") or fn.ends_with(".html"):
				d.remove(fn)
	DirAccess.remove_absolute(REPORT_DIR)
	DirAccess.remove_absolute("user://BetterAnalysis")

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
	_engine_script = eng_script
	_tpl_data = {"T": t, "SAFE": s, "GENERIC": g}
	_load_replay_assets()

func _load_replay_assets() -> void:
	_replay_script = load(_root.path_join("ba_replay.gd"))
	_report_script = load(_root.path_join("ba_report.gd"))
	if _replay_script == null or _report_script == null:
		push_warning(TAG + " 回放/报告脚本加载失败")
	_style_snapshot = {}
	var snap_path := _root.path_join("style_snapshot.json")
	if FileAccess.file_exists(snap_path):
		var f := FileAccess.open(snap_path, FileAccess.READ)
		if f != null:
			var data = JSON.parse_string(f.get_as_text())
			f.close()
			if data is Dictionary:
				_style_snapshot = data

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
		"replay_rhythm": str(_cfg.get("replay_rhythm", "ball")),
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
	_cfg["replay_commentary_enabled"] = bool(_cfg.get("replay_commentary_enabled", true))
	if not (str(_cfg.get("replay_rhythm", "ball")) in REPLAY_RHYTHM_IDS):
		_cfg["replay_rhythm"] = "ball"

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
	_replay_cues_dirty = true
	_save_config()
	_refresh_touch_toggle_text()
	if key == "show_roster_change" and _engine != null:
		_engine.call("_on_roster_cfg_changed")
	_invalidate_hot_caches(key in ["font_size", "opacity", "offset_y", "duration_scale"])
	if key == "enabled":
		if bool(_cfg.get("enabled", true)):
			_ensure_runtime_processing()
			_bind_player_signals()
			_refresh_touch_toggle_text()
			_invalidate_hot_caches(true)
		else:
			if _engine != null:
				_engine.reset()
			_was_active = false
			_unbind_player_signals()
			_apply_caption({})
			_update_touch_toggle(true)
			_maybe_stop_idle_processing()
	elif not bool(_cfg.get("enabled", true)):
		_apply_caption({})
		_maybe_stop_idle_processing()
	if _panel_open and _report_current.is_empty() == false:
		_refresh_panel_report_text()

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

func _is_typing_fast() -> bool:
	# Equivalent to Game.is_typing() for input focus, without its per-call full-scene find_children("*","Window") scan.
	# 0.2.0 profiling: Game.is_typing() cost ~0.77 ms PER CALL on 0.72.10 because it walks the whole tree for Windows.
	var tree := get_tree()
	if tree == null:
		return false
	var fo := tree.root.gui_get_focus_owner()
	if fo is LineEdit or fo is TextEdit:
		return true
	var now := Time.get_ticks_msec()
	if now >= _typing_windows_ms:
		_typing_windows_ms = now + 1000
		_typing_windows = tree.root.find_children("*", "Window", true, false)
	for w in _typing_windows:
		if w == null or not is_instance_valid(w) or not w is Window:
			continue
		if not (w as Window).visible:
			continue
		var wf = (w as Window).gui_get_focus_owner()
		if wf is LineEdit or wf is TextEdit:
			return true
	return false

func _can_show_hud_context() -> bool:
	if not _is_game_active():
		return false
	if bool(Game.get("is_stop")):
		return false
	if _is_typing_fast():
		return false
	if bool(Game.get("is_in_setting")):
		return false
	if _ctx_refs.is_empty() or _ctx_refs_token != int(Engine.get_process_frames() / 60):
		_refresh_ctx_refs(false)
	var st = _ctx_refs.get("setting")
	if st != null and is_instance_valid(st) and bool(st.get("visible")):
		return false
	var menu = _ctx_refs.get("menu")
	if menu != null and is_instance_valid(menu) and bool(menu.get("visible")):
		return false
	var pm = _ctx_refs.get("player_message")
	if pm != null and is_instance_valid(pm) and bool(pm.get("visible")):
		return false
	var msgs = Game.get("messages")
	if msgs is Array and (msgs as Array).size() > 0:
		return false
	var mc = _ctx_refs.get("message_control")
	if mc != null and is_instance_valid(mc) and mc is Control and (mc as Control).mouse_filter == Control.MOUSE_FILTER_STOP:
		return false
	var native_msg = _ctx_refs.get("message")
	if native_msg is RichTextLabel and (native_msg as RichTextLabel).visible:
		var nmtxt: String = (native_msg as RichTextLabel).text
		if nmtxt.length() > 0 and nmtxt.strip_edges().length() > 0:
			return false
	if _game_has_typing_left and float(Game.call("message_typing_left")) > 0.0:
		return false
	var cc = _ctx_refs.get("card_control")
	if cc != null and is_instance_valid(cc):
		if bool(cc.get("vis")):
			return false
		var cmain = cc.get("main_control")
		if cmain is CanvasItem and (cmain as CanvasItem).visible and (cmain as CanvasItem).is_visible_in_tree():
			return false
		var cinfo = cc.get("info_panel")
		if cinfo is CanvasItem and (cinfo as CanvasItem).visible and (cinfo as CanvasItem).is_visible_in_tree():
			return false
	for ch in _ctx_refs.get("tutorial_nodes", []):
		if ch != null and is_instance_valid(ch) and ch is CanvasItem and (ch as CanvasItem).visible and (ch as CanvasItem).is_visible_in_tree():
			if str(ch.name) == "TutorialKeyPanel":
				return false
			if str(ch.name) == "TutorialOverlay":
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
	var _t_all := Time.get_ticks_usec()
	if _engine == null:
		return
	# v0.3.0: when commentary is off, do not read snapshots or run the event engine at all.
	if not bool(_cfg.get("enabled", true)) or not _is_game_active():
		if _was_active:
			_engine.reset()
			_was_active = false
		_pa("phys.total", _t_all)
		return
	var now := Time.get_ticks_msec()
	if now >= _next_bind_ms:
		_next_bind_ms = now + 250
		var _tb := Time.get_ticks_usec(); _bind_player_signals(); _pa("phys.bind_signals", _tb)
	_was_active = true
	var _t := Time.get_ticks_usec(); var snap := _read_live_snapshot(); _pa("phys.read_snapshot", _t)
	if not bool(snap.get("active", false)):
		_pa("phys.total", _t_all)
		return
	_last_live_now = now
	_t = Time.get_ticks_usec(); var allow := _get_allow_cached(); _pa("phys.can_show_ctx", _t)
	_t = Time.get_ticks_usec(); _engine.observe(snap, now, allow); _pa("phys.engine_observe", _t)
	_pa("phys.total", _t_all)

func _process(_delta: float) -> void:
	if not _booted:
		return
	var _t_all := Time.get_ticks_usec()
	_ensure_hud()
	var now := Time.get_ticks_msec()
	if now >= _next_settings_poll_ms:
		_next_settings_poll_ms = now + 400
		_refresh_ctx_refs(false)
		var _ts := Time.get_ticks_usec(); _ensure_settings_ui(); _pa("proc.ensure_settings", _ts)
		if not _ui.is_empty():
			var _tsv = _ctx_refs.get("setting")
			if _tsv != null and is_instance_valid(_tsv) and bool(_tsv.get("visible")):
				_ts = Time.get_ticks_usec(); _update_settings_labels(); _pa("proc.update_settings_labels", _ts)
	if _panel_open:
		var _tp := Time.get_ticks_usec(); _layout_report_panel(); _pa("proc.layout_report_panel", _tp)
	var _t := Time.get_ticks_usec(); _poll_bg_worker(); _pa("proc.poll_bg", _t)
	if _test_mode:
		_t = Time.get_ticks_usec(); _update_touch_toggle(); _pa("proc.touch_toggle", _t)
		_pa("proc.total", _t_all)
		return
	if _engine == null:
		_pa("proc.total", _t_all)
		return
	_t = Time.get_ticks_usec(); var _r := _update_replay_mode(); _pa("proc.update_replay_mode", _t)
	if _r:
		_t = Time.get_ticks_usec(); _update_touch_toggle(); _pa("proc.touch_toggle", _t)
		_pa("proc.total", _t_all)
		return
	# ---- realtime path ----
	_replay_hud_mode = false
	if not bool(_cfg.get("enabled", true)):
		# v0.3.1 disabled fast path: _process is only transiently awake (settings page/panel/replay/bg/first frame).
		# Keep the re-enable button current, then stop _process/_physics_process entirely unless real work remains.
		if _hud_toggle != null and is_instance_valid(_hud_toggle) and (_hud_toggle.visible or _is_touch_ui_cached()):
			_t = Time.get_ticks_usec(); _update_touch_toggle(); _pa("proc.touch_toggle", _t)
		_maybe_stop_idle_processing()
		_pa("proc.total", _t_all)
		return
	if now >= _next_bind_ms:
		_next_bind_ms = now + 250
		_t = Time.get_ticks_usec(); _bind_player_signals(); _pa("proc.bind_signals", _t)
	_t = Time.get_ticks_usec(); var allow := _get_allow_cached(); _pa("proc.can_show_ctx", _t)
	var cap: Dictionary = {}
	if (_hud_panel != null and _hud_panel.visible) or _engine.has_live_caption():
		_t = Time.get_ticks_usec(); cap = _engine.tick(now, allow); _pa("proc.engine_tick", _t)
	if not cap.is_empty() or (_hud_panel != null and _hud_panel.visible):
		_t = Time.get_ticks_usec(); _apply_caption(cap); _pa("proc.apply_caption", _t)
	if _is_touch_ui_cached() or (_hud_toggle != null and _hud_toggle.visible):
		_t = Time.get_ticks_usec(); _update_touch_toggle(); _pa("proc.touch_toggle", _t)
	_pa("proc.total", _t_all)

func _unhandled_input(event: InputEvent) -> void:
	if not _booted or not (event is InputEventKey):
		return
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return
	if Game.is_typing():
		return
	if ke.physical_keycode == KEY_ESCAPE and _panel_open:
		_close_report_panel()
		get_viewport().set_input_as_handled()
		return
	if ke.physical_keycode == KEY_F10:
		if _panel_open:
			_close_report_panel()
		else:
			_open_report_panel()
		get_viewport().set_input_as_handled()
		return
	if ke.physical_keycode != KEY_F8:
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

# ============================ Replay hook / offline worker (v0.2.0) ============================
func _connect_replay_hook() -> void:
	if _replay_hook_connected:
		return
	var rp = get_node_or_null("/root/ReplayPlayer")
	if rp == null:
		return
	if rp.has_signal("replay_started") and not rp.is_connected("replay_started", _on_replay_started):
		rp.connect("replay_started", _on_replay_started)
	if rp.has_signal("replay_finished") and not rp.is_connected("replay_finished", _on_replay_finished):
		rp.connect("replay_finished", _on_replay_finished)
	_replay_hook_connected = true

func _disconnect_replay_hook() -> void:
	var rp = get_node_or_null("/root/ReplayPlayer")
	if rp != null:
		if rp.has_signal("replay_started") and rp.is_connected("replay_started", _on_replay_started):
			rp.disconnect("replay_started", _on_replay_started)
		if rp.has_signal("replay_finished") and rp.is_connected("replay_finished", _on_replay_finished):
			rp.disconnect("replay_finished", _on_replay_finished)
	_replay_hook_connected = false

func _on_replay_started(path: String) -> void:
	if not _booted or _test_mode:
		return
	_ensure_runtime_processing()
	_start_live_replay_analysis(path)

func _on_replay_finished(_path: String) -> void:
	# Actual HUD clearing and auto-save happen in _process (wake it even if realtime commentary is off / idle-stopped).
	_ensure_runtime_processing()

func _is_live_task_pending(path: String) -> bool:
	if not _bg_task.is_empty() and str(_bg_task.get("kind", "")) == "live" and str(_bg_task.get("path", "")) == path:
		return true
	for t in _bg_pending:
		if str(t.get("kind", "")) == "live" and str(t.get("path", "")) == path:
			return true
	return false

func _start_live_replay_analysis(path: String) -> void:
	if path == "":
		return
	if path == _replay_active_path and (not _replay_analysis.is_empty() or _is_live_task_pending(path)):
		return
	if _replay_active_path != "" and _replay_active_path != path and not _replay_report_saved and not _replay_analysis.is_empty():
		# A previous replay was left before its report was saved: save it before switching.
		_maybe_autosave_report()
	_replay_active_path = path
	_replay_analysis = {}
	_replay_analysis_path = ""
	_replay_cues = []
	_replay_cues_dirty = true
	_replay_live_report = {}
	_replay_report_saved = false
	_replay_last_caption_key = ""
	_replay_active_cue_debug = {}
	_queue_bg_task({"kind": "live", "path": path, "opts": {}})

func _queue_bg_task(task: Dictionary) -> void:
	if _replay_script == null or _engine_script == null:
		_on_bg_done(task, {"ok": false, "code": "assets_missing", "message": "回放分析组件未加载（ba_replay.gd/ba_engine.gd 缺失）"})
		return
	if _bg_thread != null:
		# Keep at most one queued file-report request plus a live request.
		if str(task.get("kind", "")) == "report":
			for i in range(_bg_pending.size() - 1, -1, -1):
				if str(_bg_pending[i].get("kind", "")) == "report":
					_bg_pending.remove_at(i)
		_bg_pending.append(task)
		return
	_start_bg_task(task)

func _start_bg_task(task: Dictionary) -> void:
	_bg_generation += 1
	task["gen"] = _bg_generation
	task["started_ms"] = Time.get_ticks_msec()
	_bg_task = task
	var cfg := _engine_cfg()
	var th := Thread.new()
	var err := th.start(Callable(self, "_bg_analyze_entry").bind(_replay_script, _engine_script, _tpl_data.get("T", {}), _tpl_data.get("SAFE", {}), _tpl_data.get("GENERIC", {}), str(task.get("path", "")), cfg))
	if err != OK:
		_bg_task = {}
		_on_bg_done(task, {"ok": false, "code": "thread_start_failed", "message": "后台分析线程启动失败（错误码 %d）" % err})
		return
	_bg_thread = th
	print(TAG, " bg analyze start kind=", str(task.get("kind", "")), " file=", str(task.get("path", "")).get_file(), " gen=", _bg_generation)

func _bg_analyze_entry(rep_script: GDScript, eng_script: GDScript, t: Dictionary, s: Dictionary, g: Dictionary, path: String, cfg: Dictionary) -> Dictionary:
	# Runs in worker thread: pure analysis only; must not access Game/GameCanvs/HUD/settings or autoloads.
	var analyzer = rep_script.new(eng_script, t, s, g)
	var res = analyzer.analyze_file(path, cfg, {})
	if res is Dictionary:
		return res
	return {"ok": false, "code": "bad_result", "message": "后台分析未返回有效结果"}

func _poll_bg_worker() -> void:
	if _bg_thread == null:
		return
	if _bg_thread.is_alive():
		return
	var res = _bg_thread.wait_to_finish()
	_bg_thread = null
	var task := _bg_task
	_bg_task = {}
	_on_bg_done(task, res)
	if not _bg_pending.is_empty():
		var nxt: Dictionary = _bg_pending.pop_front()
		_start_bg_task(nxt)

func _shutdown_replay_worker() -> void:
	if _bg_thread != null:
		if _bg_thread.is_alive():
			_bg_thread.wait_to_finish()
		else:
			_bg_thread.wait_to_finish()
		_bg_thread = null
	_bg_task = {}
	_bg_pending.clear()
	_bg_generation += 1

func _on_bg_done(task: Dictionary, res) -> void:
	if not (res is Dictionary):
		res = {"ok": false, "code": "bad_result", "message": "后台分析未返回有效结果"}
	var kind := str(task.get("kind", ""))
	var path := str(task.get("path", ""))
	if kind == "live":
		if path != _replay_active_path:
			return
		_replay_analysis = res
		_replay_analysis_path = path
		_replay_cues_dirty = true
		_replay_live_report = {}
		_replay_report_saved = false
		_replay_ended_seen_path = ""
		if bool(res.get("ok", false)):
			print(TAG, " replay analysis ok v=", str(res.get("summary", {}).get("version", "?")), " points=", int(res.get("summary", {}).get("points_total", 0)), " touches=", int(res.get("summary", {}).get("touches_total", 0)), " ms=", int(res.get("timing", {}).get("total_ms", 0)), " thread_ms=", Time.get_ticks_msec() - int(task.get("started_ms", Time.get_ticks_msec())))
			_ensure_live_cues()
			_ensure_live_report()
		else:
			print(TAG, " replay analysis failed code=", str(res.get("code", "")), " msg=", str(res.get("message", "")))
			_replay_report_saved = true
		if _panel_open:
			_panel_on_live_ready()
		_maybe_autosave_report()
	elif kind == "report":
		_on_report_analysis_done(task, res)

func _ensure_live_cues() -> void:
	if _engine == null or _replay_analysis.is_empty() or not bool(_replay_analysis.get("ok", false)):
		return
	if not _replay_cues_dirty and not _replay_cues.is_empty():
		return
	_replay_cues = _build_replay_cues(_replay_analysis)
	_replay_cues_dirty = false
	print(TAG, " replay cues built rhythm=", str(_cfg.get("replay_rhythm", "ball")), " count=", _replay_cues.size(), " analysis=", _replay_analysis_path.get_file())

func _build_replay_cues(analysis: Dictionary) -> Array:
	var cues: Array = []
	if _engine == null:
		return cues
	var cfg := _engine_cfg()
	var tone_mode := str(cfg.get("tone_mode", "mixed"))
	var rhythm := str(cfg.get("replay_rhythm", "ball"))
	var ratio := clampf(float(cfg.get("mix_light_ratio", 0.25)), 0.0, 0.5)
	var key_events := {"E02": true, "E11": true, "E15": true, "E16": true, "E17": true, "E18": true}
	var light_acc := 0.0
	var order := 0
	for rec in analysis.get("records", []):
		if not (rec is Dictionary):
			continue
		var ev := str(rec.get("event_id", ""))
		var kind := str(rec.get("kind", ""))
		var prio := int(rec.get("priority", 3))
		var include := false
		if kind == "main":
			include = (prio <= 1) if rhythm == "key" else true
		elif ev == "E19" or ev == "E11":
			include = true
		elif rhythm == "ball" and (ev == "E01" or ev == "E04" or ev == "E06" or ev == "E12" or ev == "E20"):
			include = true
		if not include:
			continue
		var tone := "pro"
		if tone_mode in ["pro", "hype", "data", "light"]:
			tone = tone_mode
		else:
			if key_events.has(ev):
				tone = "hype"
			elif ratio <= 0.0001:
				tone = "pro"
			else:
				light_acc += ratio
				if light_acc >= 1.0 - 0.000001:
					light_acc -= 1.0
					tone = "light"
				else:
					tone = "pro"
		var ctx = rec.get("ctx", {})
		if not (ctx is Dictionary):
			ctx = {}
		var text := str(_engine.call("render_event_offline", ev, ctx, tone, int(rec.get("seq", 0))))
		if text == "":
			text = str(rec.get("text", ""))
		if text == "":
			continue
		var dur := int(_engine.call("duration_ms_for", ev))
		if dur <= 0:
			dur = int(rec.get("duration_ms", 3000))
		cues.append({
			"start_idx": int(rec.get("pkt_idx", 1)), "frame": int(rec.get("frame", 0)),
			"event_id": ev, "priority": prio, "duration_ms": dur, "role": kind,
			"rally_id": int(rec.get("rally_id", 0)), "team": int(rec.get("team", 0)),
			"tone": tone, "text": text, "seq": int(rec.get("seq", 0)), "order": order,
			"is_key": prio <= 1, "score": str(rec.get("score", "")), "sets": str(rec.get("sets", "")),
		})
		order += 1
	cues.sort_custom(func(a, b): return int(a["start_idx"]) < int(b["start_idx"]) if int(a["start_idx"]) != int(b["start_idx"]) else int(a["order"]) < int(b["order"]))
	return cues

func _find_br_node() -> Node:
	if not is_instance_valid(GameCanvs):
		return null
	for c in GameCanvs.get_children():
		if c == null or not is_instance_valid(c):
			continue
		var scr = c.get_script()
		if scr != null and str(scr.resource_path).ends_with("BetterReplay.gd"):
			return c
	return null

func _current_br_speed() -> float:
	var br := _find_br_node()
	if br != null:
		var v = br.get("_speed")
		if v != null:
			return clampf(float(v), 0.1, 5.0)
	return 1.0

func _replay_ui_blocked() -> bool:
	if not is_instance_valid(Game) or not is_instance_valid(GameCanvs):
		return true
	if Game.is_typing() or bool(Game.get("is_in_setting")):
		return true
	var st = GameCanvs.get("setting")
	if st != null and is_instance_valid(st) and bool(st.get("visible")):
		return true
	var menu = GameCanvs.get("menu")
	if menu != null and is_instance_valid(menu) and bool(menu.get("visible")):
		return true
	var pm = GameCanvs.get("player_message")
	if pm != null and is_instance_valid(pm) and bool(pm.get("visible")):
		return true
	var msgs = Game.get("messages")
	if msgs is Array and (msgs as Array).size() > 0:
		return true
	var mc = GameCanvs.get("message_control")
	if mc != null and is_instance_valid(mc) and mc is Control and (mc as Control).mouse_filter == Control.MOUSE_FILTER_STOP:
		return true
	var native_msg = GameCanvs.get("message")
	if native_msg is RichTextLabel and (native_msg as RichTextLabel).visible and (native_msg as RichTextLabel).text.strip_edges() != "":
		return true
	if Game.has_method("message_typing_left") and float(Game.call("message_typing_left")) > 0.0:
		return true
	var cc = GameCanvs.get("card_control")
	if cc != null and is_instance_valid(cc):
		if bool(cc.get("vis")):
			return true
		var cmain = cc.get("main_control")
		if cmain is CanvasItem and (cmain as CanvasItem).is_visible_in_tree():
			return true
		var cinfo = cc.get("info_panel")
		if cinfo is CanvasItem and (cinfo as CanvasItem).is_visible_in_tree():
			return true
	for ch in GameCanvs.get_children():
		if ch is CanvasItem and (ch as CanvasItem).is_visible_in_tree():
			var cn := str(ch.name)
			if cn == "TutorialKeyPanel":
				return true
			if cn == "TutorialOverlay":
				var spot = ch.get_node_or_null("Spot")
				if spot is CanvasItem and (spot as CanvasItem).is_visible_in_tree():
					return true
	return false

func _can_show_replay_hud_context() -> bool:
	if _panel_open:
		return false
	if not is_instance_valid(Game) or not is_instance_valid(GameCanvs):
		return false
	var rp = get_node_or_null("/root/ReplayPlayer")
	if rp == null or not bool(rp.get("is_playing")):
		return false
	if _replay_ui_blocked():
		return false
	return true

func _clear_replay_hud() -> void:
	if _replay_last_caption_key != "" or _hud_panel != null and is_instance_valid(_hud_panel) and _hud_panel.visible:
		_apply_caption({})
	_replay_last_caption_key = ""
	_replay_hud_mode = false

func _apply_replay_cue(cue: Dictionary) -> void:
	if cue.is_empty():
		_clear_replay_hud()
		return
	var key := "%d|%s|%s|%s" % [int(cue.get("start_idx", 0)), str(cue.get("event_id", "")), str(cue.get("tone", "")), str(cue.get("text", ""))]
	if key == _replay_last_caption_key and _hud_panel != null and is_instance_valid(_hud_panel) and _hud_panel.visible:
		return
	_replay_last_caption_key = key
	_replay_hud_mode = true
	_apply_caption({"text": str(cue.get("text", "")), "seq": 1000000 + int(cue.get("order", 0)), "tone": str(cue.get("tone", "")), "event_id": str(cue.get("event_id", ""))})

func _pick_active_replay_cue(rp: Node) -> Dictionary:
	var pkts = rp.get("_packets")
	if not (pkts is Array) or (pkts as Array).is_empty() or _replay_cues.is_empty():
		return {}
	var arr: Array = pkts
	var n := arr.size()
	var played := int(rp.get("played_count"))
	if played <= 0:
		return {}
	var p0 = arr[0]
	if not (p0 is Dictionary):
		return {}
	var first_f := int(p0.get("f", 0))
	var pcur = arr[clampi(played - 1, 0, n - 1)]
	var cur_f := int(pcur.get("f", first_f)) if pcur is Dictionary else first_f
	var cur_sec := float(cur_f - first_f) / 60.0
	var key_only := _replay_speed_current >= 2.99
	var best: Dictionary = {}
	var best_start := -1
	var best_prio := 999
	var best_order := -1
	for c in _replay_cues:
		var si := int(c.get("start_idx", 0))
		if si > played:
			break
		if key_only and not bool(c.get("is_key", false)):
			continue
		var p = arr[clampi(si - 1, 0, n - 1)]
		if not (p is Dictionary):
			continue
		var st := float(int(p.get("f", first_f)) - first_f) / 60.0
		var dur := float(int(c.get("duration_ms", 3000))) / 1000.0
		if cur_sec + 0.00001 < st:
			continue
		if cur_sec >= st + dur:
			continue
		var prio := int(c.get("priority", 3))
		var ord := int(c.get("order", 0))
		if si > best_start or (si == best_start and (prio < best_prio or (prio == best_prio and ord > best_order))):
			best = c
			best_start = si
			best_prio = prio
			best_order = ord
	return best

func _update_replay_mode() -> bool:
	# Returns true while the replay pipeline owns the HUD / tick for this frame.
	if _test_mode:
		return false
	var rp = get_node_or_null("/root/ReplayPlayer")
	if rp == null:
		return false
	var playing := bool(rp.get("is_playing"))
	var rpath := str(rp.get("path"))
	if playing and rpath != "":
		if rpath != _replay_active_path or (_replay_analysis.is_empty() and not _is_live_task_pending(rpath)):
			_start_live_replay_analysis(rpath)
		if _replay_analysis.is_empty() or _replay_analysis_path != rpath:
			var allow_hint := bool(_cfg.get("enabled", true)) and bool(_cfg.get("replay_commentary_enabled", true)) and _can_show_replay_hud_context()
			if allow_hint:
				# Subtle local status while the background analyzer rebuilds a large replay; never blocks playback.
				if _replay_last_caption_key != "__loading__":
					_replay_hud_was_active = true
					_replay_last_caption_key = "__loading__"
					_replay_hud_mode = true
					_apply_caption({"text": "回放解说分析中…（后台读取回放，不阻塞播放）", "seq": 999990, "tone": "", "event_id": "LOADING"})
			else:
				_clear_replay_hud()
				_replay_hud_was_active = false
			return true
		if not bool(_replay_analysis.get("ok", false)):
			_clear_replay_hud()
			_replay_hud_was_active = false
			return true
		_replay_hud_was_active = true
		_ensure_live_cues()
		_replay_speed_current = _current_br_speed()
		var allow := bool(_cfg.get("enabled", true)) and bool(_cfg.get("replay_commentary_enabled", true)) and _can_show_replay_hud_context()
		if not allow:
			_clear_replay_hud()
			_replay_active_cue_debug = {}
			return true
		var cue := _pick_active_replay_cue(rp)
		_replay_active_cue_debug = cue
		_apply_replay_cue(cue)
		return true
	# Not playing: clear any replay caption and auto-save the report once when analysis is ready.
	var need_save := _replay_active_path != "" and not _replay_analysis.is_empty() and not _replay_report_saved
	if _replay_hud_was_active or need_save:
		if _replay_hud_was_active:
			_clear_replay_hud()
			_replay_hud_was_active = false
		if need_save:
			_maybe_autosave_report()
		if _replay_hud_was_active or (_replay_active_path != "" and not _replay_analysis.is_empty() and not _replay_report_saved):
			return true
	return false

func _now_stamp() -> String:
	var d := Time.get_datetime_dict_from_system()
	return "%04d-%02d-%02d %02d:%02d:%02d" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]]

func _timestamp_compact() -> String:
	var d := Time.get_datetime_dict_from_system()
	return "%04d%02d%02d_%02d%02d%02d" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]]

func _make_report(analysis: Dictionary, source: String) -> Dictionary:
	if _report_script == null:
		return {}
	var rb = _report_script.new(analysis, _style_snapshot)
	var opts := {"tone_mode": str(_cfg.get("tone_mode", "mixed")), "rhythm": str(_cfg.get("replay_rhythm", "ball")), "generated_at": _now_stamp()}
	var rep: Dictionary = rb.build(opts)
	if rep is Dictionary:
		rep["_source"] = source
	return rep

func _ensure_live_report() -> void:
	if not _replay_live_report.is_empty():
		return
	if _replay_analysis.is_empty() or not bool(_replay_analysis.get("ok", false)):
		return
	var rep := _make_report(_replay_analysis, "live")
	if rep.is_empty():
		return
	_replay_live_report = rep
	# Keep the panel's current report on the live replay unless the user explicitly opened a file report/history.
	var take_over := false
	if not _panel_open:
		take_over = true
	elif _panel_awaiting_live:
		take_over = true
	elif _report_current.is_empty():
		take_over = not (_panel_mode == "hint" and not _panel_awaiting_live)
	elif str(_report_current.get("_source", "")) == "live":
		take_over = true
	if take_over:
		_report_current = rep
		_report_current_analysis = _replay_analysis
		_report_current_paths = {}
		_panel_history_text = ""

func _safe_file_part(s: String) -> String:
	var out := ""
	for ch in s:
		if ch in ["\\", "/", ":", "*", "?", "\"", "<", ">", "|"] or ord(ch) < 32:
			out += "_"
		else:
			out += ch
	return out.strip_edges()

func _save_report_files(rep: Dictionary) -> Dictionary:
	if rep.is_empty():
		return {}
	DirAccess.make_dir_recursive_absolute(REPORT_DIR)
	var ts := _timestamp_compact()
	var base := "BetterAnalysis_%s_%s_%s" % [_safe_file_part(str(rep.get("replay", "replay"))), _safe_file_part(str(rep.get("tone_label", "混合"))), ts]
	var md_path := REPORT_DIR.path_join(base + ".md")
	var html_path := REPORT_DIR.path_join(base + ".html")
	var n := 2
	while FileAccess.file_exists(md_path) or FileAccess.file_exists(html_path):
		base = "BetterAnalysis_%s_%s_%s_%d" % [_safe_file_part(str(rep.get("replay", "replay"))), _safe_file_part(str(rep.get("tone_label", "混合"))), ts, n]
		md_path = REPORT_DIR.path_join(base + ".md")
		html_path = REPORT_DIR.path_join(base + ".html")
		n += 1
	var ok_md := false
	var ok_html := false
	var f := FileAccess.open(md_path, FileAccess.WRITE)
	if f != null:
		f.store_string(str(rep.get("markdown", "")))
		f.close()
		ok_md = true
	var f2 := FileAccess.open(html_path, FileAccess.WRITE)
	if f2 != null:
		f2.store_string(str(rep.get("html", "")))
		f2.close()
		ok_html = true
	return {"md": md_path if ok_md else "", "html": html_path if ok_html else "", "ok": ok_md and ok_html, "base": base}

func _maybe_autosave_report() -> void:
	if _replay_report_saved or _replay_active_path == "" or _replay_analysis.is_empty():
		return
	var rp_chk = get_node_or_null("/root/ReplayPlayer")
	if rp_chk != null and bool(rp_chk.get("is_playing")) and str(rp_chk.get("path")) == _replay_active_path:
		return
	if not bool(_replay_analysis.get("ok", false)):
		_replay_report_saved = true
		return
	_ensure_live_report()
	if _replay_live_report.is_empty():
		return
	var paths := _save_report_files(_replay_live_report)
	_replay_report_saved = true
	if not paths.is_empty():
		_replay_live_report["_saved_paths"] = paths
		if not _report_current.is_empty() and str(_report_current.get("replay", "")) == str(_replay_live_report.get("replay", "")) and str(_report_current.get("_source", "")) == "live":
			_report_current = _replay_live_report
			_report_current_analysis = _replay_analysis
			_report_current_paths = paths
	if _panel_open:
		_refresh_panel_history_options()
		if _panel_mode == "report" and (str(_report_current.get("_source", "")) == "live" or _panel_awaiting_live):
			_panel_render_current()
	print(TAG, " auto report saved ok=", bool(paths.get("ok", false)), " md=", str(paths.get("md", "")), " html=", str(paths.get("html", "")))

func _replay_export_status_text() -> String:
	if _replay_live_report.is_empty():
		return ""
	var paths = _replay_live_report.get("_saved_paths", {})
	if paths is Dictionary and str(paths.get("md", "")) != "":
		return "已自动保存报告：%s（同名 .html）" % str(paths["md"])
	return "回放报告已生成，尚未保存到报告目录"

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

func _is_touch_ui_cached() -> bool:
	if not _touch_ui_valid:
		_touch_ui_val = _is_touch_ui()
		_touch_ui_valid = true
	return _touch_ui_val

func _is_touch_ui() -> bool:
	if _is_mobile_device():
		return true
	if DisplayServer.has_method("is_touchscreen_available"):
		return bool(DisplayServer.call("is_touchscreen_available"))
	return false

func _compute_safe_insets(vp: Vector2) -> Dictionary:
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

func _get_safe_insets(vp: Vector2) -> Dictionary:
	# v0.3.0: safe-area/cutout queries are cached (1s TTL or viewport change) outside test overrides.
	if _test_mode or not _safe_override.is_empty():
		return _compute_safe_insets(vp)
	var now := Time.get_ticks_msec()
	if now < _safe_cache_until and _safe_cache_vp == vp and not _safe_cache.is_empty():
		return _safe_cache
	var res := _compute_safe_insets(vp)
	_safe_cache = res
	_safe_cache_vp = vp
	_safe_cache_until = now + 1000
	return res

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

func _get_occupied_cached(vp: Vector2, force: bool = false) -> Array:
	if not force and not _test_mode and _occ_cache_until > Time.get_ticks_msec() and _occ_cache_vp == vp and not _occ_cache_rects.is_empty():
		return _occ_cache_rects
	var rects := _collect_occupied(vp)
	_occ_cache_rects = rects
	_occ_cache_vp = vp
	_occ_cache_until = Time.get_ticks_msec() + 1000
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

func _update_touch_toggle(force: bool = false) -> void:
	if not is_instance_valid(_hud_toggle) or not is_instance_valid(_hud_root):
		return
	if not _is_touch_ui_cached():
		if _hud_toggle.visible:
			_hud_toggle.visible = false
		_hud_toggle_rect = Rect2()
		return
	var now := Time.get_ticks_msec()
	if not force and not _test_mode and now < _next_touch_toggle_ms:
		return
	_next_touch_toggle_ms = now + 250
	var ctx_ok := true if _test_mode else ((not _panel_open) and (_get_context_cached() or _can_show_replay_hud_context()))
	if not ctx_ok or not _booted:
		if _hud_toggle.visible:
			_hud_toggle.visible = false
		return
	var vp := get_viewport().get_visible_rect().size
	var insets := _get_safe_insets(vp)
	var occupied := _get_occupied_cached(vp)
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

func _replay_bar_top_y() -> float:
	if not is_instance_valid(GameCanvs):
		return -1.0
	var rb = GameCanvs.get_node_or_null("ReplayBar")
	if rb == null or not is_instance_valid(rb):
		return -1.0
	if rb is CanvasItem and not (rb as CanvasItem).is_visible_in_tree():
		return -1.0
	if rb is Control:
		var bd = rb.get_node_or_null("Backdrop")
		if bd is Control and (bd as Control).is_visible_in_tree():
			var br: Rect2 = (bd as Control).get_global_rect()
			if br.size.y >= 8.0 and br.size.x >= 80.0:
				return br.position.y
		var rr: Rect2 = (rb as Control).get_global_rect()
		if rr.size.y >= 8.0 and rr.size.x >= 80.0:
			return rr.position.y
	return -1.0

func _apply_caption(cap: Dictionary) -> void:
	if not is_instance_valid(_hud_root) or not is_instance_valid(_hud_panel) or not is_instance_valid(_hud_label):
		return
	if cap.is_empty():
		_applied_sig = ""
		_applied_vp = Vector2.ZERO
		if _hud_panel.visible:
			_hud_panel.visible = false
			_update_touch_toggle(true)
		_last_seq = -1
		_last_layout_key = ""
		return
	var text := str(cap.get("text", ""))
	var seq := int(cap.get("seq", 0))
	var tone := str(cap.get("tone", ""))
	var event_id := str(cap.get("event_id", ""))
	var sig := "%s|%d|%s|%s|%s" % [("R" if _replay_hud_mode else "L"), seq, text, tone, event_id]
	var vp := get_viewport().get_visible_rect().size
	# Event-driven: same visible caption + same viewport = no key build, no ground/safe/wrap work at all.
	if sig == _applied_sig and vp == _applied_vp and _hud_panel.visible:
		return
	var _ta := Time.get_ticks_usec()
	_applied_sig = sig
	_applied_vp = vp
	var insets_key := _get_safe_insets(vp)
	var safe_key := "%s|%.1f|%.1f|%.1f|%.1f" % [str(insets_key.get("source", "")), float(insets_key.get("left", 0.0)), float(insets_key.get("right", 0.0)), float(insets_key.get("top", 0.0)), float(insets_key.get("bottom", 0.0))]
	# Ground/camera movement is intentionally NOT in the layout key: captions are laid out once when they appear
	# (or when text/style/viewport/safe-area/replay-mode changes), never re-wrapped/re-measured every frame.
	var key := "%s|%d|%s|%s|%.1f|%.1f|%.2f|%.1f|%.1f|%.1f|%s|%s|%s" % [("R" if _replay_hud_mode else "L"), seq, text, tone, vp.x, vp.y, float(_cfg.get("font_size", 20.0)), float(_cfg.get("opacity", 0.30)), float(_cfg.get("offset_y", 0.0)), float(_cfg.get("duration_scale", 1.0)), event_id, str(_is_mobile_device()), safe_key]
	if key == _last_layout_key and _hud_panel.visible:
		_pa("caption.key_build", _ta)
		return
	_last_layout_key = key
	_pa("caption.key_build", _ta)
	var _tl := Time.get_ticks_usec()
	var gy := _ground_canvas_y()
	_layout_caption(text, seq, tone, vp, gy)
	_pa("caption.layout", _tl)
	_update_touch_toggle(true)

func _is_ascii_word_char(c: int) -> bool:
	return (c >= 48 and c <= 57) or (c >= 65 and c <= 90) or (c >= 97 and c <= 122) or c == 95 or c == 58 or c == 46 or c == 47 or c == 37 or c == 43 or c == 45 or c == 35 or c == 64

func _is_forbidden_line_start(ch: String) -> bool:
	return ch in ["，", "。", "！", "？", "；", "：", "、", "）", "》", "」", "』", "】", "”", "’", "…", ",", ".", "!", "?", ":", ";", ")", "]", "}"]

func _is_forbidden_line_end(ch: String) -> bool:
	return ch in ["（", "《", "「", "『", "【", "“", "‘", "(", "[", "{"]

func _text_width(fnt: Font, s: String, fs: int) -> float:
	var key := "%d|%d|%s" % [fnt.get_instance_id(), fs, s]
	var hit = _width_cache.get(key)
	if hit != null:
		return float(hit)
	var w := fnt.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	if _width_cache.size() >= 2048:
		_width_cache.clear()
	_width_cache[key] = w
	return w

func _wrap_measure_cached(text: String, fnt: Font, fs: int, wrap_w: float) -> Array:
	var key := "%d|%d|%.2f|%s" % [fnt.get_instance_id(), fs, wrap_w, text]
	var hit = _wrap_cache.get(key)
	if hit != null:
		return hit
	var ls := _wrap_caption_lines(text, fnt, fs, wrap_w)
	var mz := _measure_wrapped_lines(fnt, ls, fs)
	var res: Array = [ls, mz]
	if _wrap_cache.size() >= 192:
		_wrap_cache.clear()
	_wrap_cache[key] = res
	return res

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
	var _toc := Time.get_ticks_usec(); var occupied := _get_occupied_cached(vp, true); _pa("layout.collect_occupied", _toc)
	var _tgap := Time.get_ticks_usec(); var gap := _bottom_center_gap(vp, occupied, insets); _pa("layout.center_gap", _tgap)
	var x_left: float = float(gap.get("left", 0.0))
	var x_right: float = float(gap.get("right", 0.0))
	var center_x: float = float(gap.get("center_x", vp.x * 0.5))
	var default_bottom := vp.y - maxf(26.0, vp.y * 0.045) - float(insets.get("bottom", 0.0))
	var off := clampf(float(_cfg.get("offset_y", 0.0)), -24.0, 24.0)
	var bottom := default_bottom + off
	bottom = clampf(bottom, top_base + 26.0, vp.y - maxf(10.0, float(insets.get("bottom", 0.0)) + 6.0))
	var replay_bar_top := -1.0
	if _replay_hud_mode:
		replay_bar_top = _replay_bar_top_y()
		if replay_bar_top > 0.0:
			# Replay captions sit above the ReplayBar; never cover its buttons/progress.
			bottom = minf(bottom, replay_bar_top - 8.0)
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
	var _tlw := Time.get_ticks_usec()
	for fs in range(base_fs, min_fs - 1, -1):
		var _wm := _wrap_measure_cached(text, fnt, fs, wrap_w)
		var ls: Array = _wm[0]
		var mz: Vector2 = _wm[1]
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
				var _wm2 := _wrap_measure_cached(t_to_try, fnt, fs, wrap_w)
				var ls2: Array = _wm2[0]
				var mz2: Vector2 = _wm2[1]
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
	_pa("layout.wrap_measure", _tlw)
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
		"replay_mode": _replay_hud_mode, "replay_bar_top": replay_bar_top,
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
	# ---- v0.2.0 replay commentary + report ----
	var rtitle := _label("— 回放自动解说与赛后报告（v0.2.0）—", 18, Color(0.62, 0.86, 1.0, 1.0))
	rtitle.name = "BetterAnalysis_ReplayTitle"
	rtitle.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rtitle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(rtitle)
	_settings_nodes.append(rtitle)
	var rhint := _label("回放（含 0.72.10 新录与旧版回放）开始时自动在后台读 .bin/packets 重建事件，与游戏 ReplayPlayer 的播放/暂停/拖动/0.1×–5× 倍速同步；不修改游戏/回放、不依赖 BetterReplay（只读其倍速状态）。≥3×只保留关键句；暂停字幕停留；seek 清字幕并从新位置重建、不剧透。回放结束后自动生成赛后报告并保存到应用报告目录；也可在面板里选回放/看历史。纯本地、无需 API key、不写 player_db。", 14, Color(1, 1, 1, 0.70))
	rhint.name = "BetterAnalysis_ReplayHint"
	rhint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rhint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(rhint)
	_settings_nodes.append(rhint)
	var cb_rc := _make_check(page, "BetterAnalysis_ReplayEnabled", "开启回放自动解说（沿用当前口吻/时长设置）", 18)
	cb_rc.button_pressed = bool(_cfg.get("replay_commentary_enabled", true))
	cb_rc.toggled.connect(func(v: bool) -> void: _ui_set("replay_commentary_enabled", v))
	_ui["replay_commentary_enabled"] = cb_rc
	_make_option_block(page, "回放解说节奏", "BetterAnalysis_ReplayRhythm", REPLAY_RHYTHM_LABELS, "replay_rhythm", REPLAY_RHYTHM_IDS, maxi(0, REPLAY_RHYTHM_IDS.find(str(_cfg.get("replay_rhythm", "ball")))))
	var btn_report := Button.new()
	btn_report.name = "BetterAnalysis_OpenReportPanel"
	btn_report.text = "打开回放／赛后报告／历史报告（F10）"
	btn_report.focus_mode = Control.FOCUS_NONE
	btn_report.add_theme_font_size_override("font_size", 17)
	btn_report.custom_minimum_size = Vector2(0, _touch_target_height())
	btn_report.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_report.pressed.connect(_open_report_panel)
	page.add_child(btn_report)
	_settings_nodes.append(btn_report)
	_ui["open_report_btn"] = btn_report
	var rstatus := _label("", 14, Color(0.80, 0.90, 1.0, 0.90))
	rstatus.name = "BetterAnalysis_ReplayStatus"
	rstatus.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rstatus.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	page.add_child(rstatus)
	_settings_nodes.append(rstatus)
	_ui["replay_status_label"] = rstatus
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
	if _ui.has("replay_commentary_enabled") and is_instance_valid(_ui["replay_commentary_enabled"]):
		_ui["replay_commentary_enabled"].set_pressed_no_signal(bool(_cfg.get("replay_commentary_enabled", true)))
	if _ui.has("replay_rhythm") and is_instance_valid(_ui["replay_rhythm"]):
		_ui["replay_rhythm"].select(maxi(0, REPLAY_RHYTHM_IDS.find(str(_cfg.get("replay_rhythm", "ball")))))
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
	if _ui.has("replay_status_label") and is_instance_valid(_ui["replay_status_label"]):
		var st := "回放分析：空闲。回放开始会自动后台分析；F10 打开报告面板。"
		if not _bg_task.is_empty():
			if str(_bg_task.get("kind", "")) == "live":
				st = "回放分析：正在后台重建当前回放的回合与事件…（不阻塞回放；完成后字幕开始同步）"
			else:
				st = "回放分析：正在后台分析所选回放并生成报告…"
		elif _panel_message != "":
			st = _panel_message
		elif not _replay_analysis.is_empty() and bool(_replay_analysis.get("ok", false)):
			var rp = get_node_or_null("/root/ReplayPlayer")
			if rp != null and bool(rp.get("is_playing")):
				st = "回放分析：已就绪，%d 条解说候选；当前 %s；≥3×只保留关键句。" % [_replay_cues.size(), "播放中"]
			elif _replay_report_saved and not _replay_live_report.is_empty():
				st = "回放分析：已结束并自动保存报告（%s）。F10 查看/复制/再导出。" % _replay_report_saved_text()
			else:
				st = "回放分析：已就绪，等待回放结束自动保存报告或打开面板导出。"
		_ui["replay_status_label"].text = st

func _ui_set(key: String, value: Variant) -> void:
	if _ui_guard:
		return
	_set_cfg_value(key, value)
	_update_settings_labels()

func _reset_defaults() -> void:
	_cfg = DEFAULT_CONFIG.duplicate(true)
	_sanitize_config()
	_apply_cfg_to_engine()
	_replay_cues_dirty = true
	_save_config()
	_refresh_settings_ui()
	_ensure_runtime_processing()
	_bind_player_signals()
	_invalidate_hot_caches(true)
	if _engine != null:
		_engine.reset()
	_was_active = false
	_apply_caption({})
	if _panel_open:
		_refresh_panel_report_text()

func _replay_report_saved_text() -> String:
	if _replay_live_report.is_empty():
		return ""
	var p = _replay_live_report.get("_saved_paths", {})
	if p is Dictionary:
		return str(p.get("md", "")).get_file()
	return ""

# ============================ Report panel UI (v0.2.0) ============================
func _panel_dark_style(bg: Color, border: Color, radius: int = 10) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = 12.0
	sb.content_margin_right = 12.0
	sb.content_margin_top = 6.0
	sb.content_margin_bottom = 6.0
	return sb

func _style_panel_button(btn: Button, min_h: float = 38.0) -> void:
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 15)
	btn.add_theme_color_override("font_color", Color(0.93, 0.97, 1.0, 0.98))
	btn.add_theme_color_override("font_hover_color", Color(1, 1, 1, 1))
	btn.add_theme_color_override("font_pressed_color", Color(1, 1, 1, 1))
	btn.add_theme_color_override("font_focus_color", Color(1, 1, 1, 1))
	btn.add_theme_color_override("font_disabled_color", Color(0.62, 0.68, 0.75, 0.6))
	btn.add_theme_stylebox_override("normal", _panel_dark_style(Color(0.10, 0.15, 0.22, 0.96), Color(0.35, 0.50, 0.68, 0.65)))
	btn.add_theme_stylebox_override("hover", _panel_dark_style(Color(0.15, 0.23, 0.34, 0.98), Color(0.52, 0.72, 0.95, 0.85)))
	btn.add_theme_stylebox_override("pressed", _panel_dark_style(Color(0.20, 0.32, 0.48, 1.0), Color(0.62, 0.82, 1.0, 0.95)))
	btn.add_theme_stylebox_override("focus", _panel_dark_style(Color(0, 0, 0, 0), Color(0.62, 0.82, 1.0, 0.7)))
	btn.add_theme_stylebox_override("disabled", _panel_dark_style(Color(0.08, 0.11, 0.16, 0.75), Color(0.25, 0.32, 0.42, 0.5)))
	btn.custom_minimum_size = Vector2(0, min_h)

func _panel_button(parent: Node, text: String, key: String, cb: Callable) -> Button:
	var b := Button.new()
	b.name = "BA_ReportBtn_" + key
	b.text = text
	_style_panel_button(b)
	b.pressed.connect(cb)
	parent.add_child(b)
	_panel_buttons[key] = b
	return b

func _ensure_report_panel() -> void:
	if is_instance_valid(_panel_layer) and is_instance_valid(_panel_panel) and is_instance_valid(_panel_body):
		return
	_free_report_panel()
	if not _booted:
		return
	var tree := get_tree()
	if tree == null or tree.root == null:
		return
	var layer := CanvasLayer.new()
	layer.name = "BetterAnalysisReportLayer"
	layer.layer = REPORT_PANEL_LAYER
	tree.root.add_child(layer)
	var root := Control.new()
	root.name = "BA_ReportRoot"
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	layer.add_child(root)
	var dim := ColorRect.new()
	dim.name = "BA_ReportDim"
	dim.color = Color(0.01, 0.02, 0.035, 0.74)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(dim)
	var panel := PanelContainer.new()
	panel.name = "BA_ReportPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	var psb := _panel_dark_style(Color(0.045, 0.065, 0.10, 0.985), Color(0.38, 0.55, 0.74, 0.8), 16)
	psb.content_margin_left = 14.0
	psb.content_margin_right = 14.0
	psb.content_margin_top = 10.0
	psb.content_margin_bottom = 12.0
	panel.add_theme_stylebox_override("panel", psb)
	root.add_child(panel)
	var vbox := VBoxContainer.new()
	vbox.name = "BA_ReportVBox"
	vbox.add_theme_constant_override("separation", 7)
	panel.add_child(vbox)
	# Title row
	var title_row := HBoxContainer.new()
	title_row.add_theme_constant_override("separation", 8)
	vbox.add_child(title_row)
	var title := _label("回放与赛后报告", 22, Color(0.94, 0.97, 1.0, 1.0))
	title.name = "BA_ReportTitle"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	title_row.add_child(title)
	var btn_close := _panel_button(title_row, "关闭（Esc）", "close", _close_report_panel)
	btn_close.custom_minimum_size = Vector2(104, 36)
	# Source row
	var src_flow := HFlowContainer.new()
	src_flow.name = "BA_ReportSourceRow"
	src_flow.add_theme_constant_override("h_separation", 8)
	src_flow.add_theme_constant_override("v_separation", 5)
	vbox.add_child(src_flow)
	var lsrc := _label("回放文件：", 15, Color(0.78, 0.88, 1.0, 0.95))
	lsrc.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	src_flow.add_child(lsrc)
	var opt := OptionButton.new()
	opt.name = "BA_ReportReplayOption"
	_style_panel_button(opt, 36.0)
	opt.custom_minimum_size = Vector2(300, 36)
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.fit_to_longest_item = false
	opt.clip_text = true
	opt.item_selected.connect(func(_idx: int) -> void: _on_panel_replay_selected())
	src_flow.add_child(opt)
	_panel_replay_opt = opt
	_panel_button(src_flow, "分析所选并生成报告", "analyze_file", _on_panel_analyze_selected)
	_panel_button(src_flow, "当前回放报告", "live_report", _on_panel_show_live)
	var btn_pick := _panel_button(src_flow, "选择 .bin 文件…", "pick_file", _on_panel_pick_file)
	btn_pick.visible = not _is_mobile_device()
	# Action row
	var act_flow := HFlowContainer.new()
	act_flow.name = "BA_ReportActionRow"
	act_flow.add_theme_constant_override("h_separation", 8)
	act_flow.add_theme_constant_override("v_separation", 5)
	vbox.add_child(act_flow)
	_panel_button(act_flow, "复制文本", "copy", _on_panel_copy)
	_panel_button(act_flow, "导出 Markdown", "export_md", _on_panel_export_md)
	_panel_button(act_flow, "导出 HTML", "export_html", _on_panel_export_html)
	var lbl_dir := _label("报告目录：user://BetterAnalysis/reports", 13, Color(0.68, 0.78, 0.90, 0.85))
	lbl_dir.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	lbl_dir.tooltip_text = ProjectSettings.globalize_path(REPORT_DIR)
	act_flow.add_child(lbl_dir)
	# History row
	var hist_flow := HFlowContainer.new()
	hist_flow.name = "BA_ReportHistoryRow"
	hist_flow.add_theme_constant_override("h_separation", 8)
	hist_flow.add_theme_constant_override("v_separation", 5)
	vbox.add_child(hist_flow)
	var lhist := _label("历史报告：", 15, Color(0.78, 0.88, 1.0, 0.95))
	lhist.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	hist_flow.add_child(lhist)
	var hopt := OptionButton.new()
	hopt.name = "BA_ReportHistoryOption"
	_style_panel_button(hopt, 36.0)
	hopt.custom_minimum_size = Vector2(300, 36)
	hopt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hopt.fit_to_longest_item = false
	hopt.clip_text = true
	hist_flow.add_child(hopt)
	_panel_history_opt = hopt
	_panel_button(hist_flow, "查看所选历史", "history_view", _on_panel_history_view)
	# Status
	var status := _label("", 13, Color(0.82, 0.90, 1.0, 0.92))
	status.name = "BA_ReportStatus"
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_child(status)
	_panel_status = status
	# Body
	var body := RichTextLabel.new()
	body.name = "BA_ReportBody"
	body.bbcode_enabled = true
	body.scroll_active = true
	body.selection_enabled = true
	body.fit_content = false
	body.custom_minimum_size = Vector2(0, 140)
	body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_color_override("default_color", Color(0.90, 0.94, 0.98, 1.0))
	body.add_theme_font_size_override("normal_font_size", 15)
	body.add_theme_font_size_override("bold_font_size", 16)
	body.add_theme_constant_override("line_separation", 3)
	var bsb := _panel_dark_style(Color(0.025, 0.04, 0.065, 0.92), Color(0.24, 0.35, 0.48, 0.6), 10)
	bsb.content_margin_left = 12.0
	bsb.content_margin_right = 12.0
	bsb.content_margin_top = 10.0
	bsb.content_margin_bottom = 10.0
	body.add_theme_stylebox_override("normal", bsb)
	body.meta_clicked.connect(_on_panel_body_meta)
	vbox.add_child(body)
	_panel_layer = layer
	_panel_root = root
	_panel_dim = dim
	_panel_panel = panel
	_panel_title = title
	_panel_body = body
	_panel_source = src_flow
	_panel_actions = act_flow
	_panel_last_vp = Vector2.ZERO
	layer.visible = false

func _free_report_panel() -> void:
	if is_instance_valid(_panel_layer):
		_panel_layer.queue_free()
	_panel_layer = null
	_panel_root = null
	_panel_dim = null
	_panel_panel = null
	_panel_body = null
	_panel_title = null
	_panel_status = null
	_panel_actions = null
	_panel_source = null
	_panel_replay_opt = null
	_panel_history_opt = null
	_panel_file_dialog = null
	_panel_file_dialog_cb = Callable()
	_panel_buttons.clear()
	_panel_open = false
	_panel_awaiting_live = false

func _layout_report_panel() -> void:
	if not is_instance_valid(_panel_panel):
		return
	var vp := get_viewport().get_visible_rect().size
	if vp == _panel_last_vp:
		return
	_panel_last_vp = vp
	var margin := 10.0 if (_is_mobile_device() or vp.x < 760.0) else 28.0
	var w := minf(maxf(280.0, vp.x - margin * 2.0), 1180.0)
	var h := maxf(240.0, vp.y - margin * 2.0)
	_panel_panel.position = Vector2((vp.x - w) * 0.5, margin)
	_panel_panel.size = Vector2(w, h)
	_panel_panel.custom_minimum_size = Vector2(0, 0)
	if is_instance_valid(_panel_dim):
		_panel_dim.position = Vector2.ZERO
		_panel_dim.size = vp

func _open_report_panel() -> void:
	if not _booted:
		return
	_ensure_runtime_processing()
	_ensure_report_panel()
	if _panel_layer == null:
		return
	_panel_open = true
	_panel_layer.visible = true
	_panel_last_vp = Vector2.ZERO
	_layout_report_panel()
	_panel_buttons["pick_file"].visible = not _is_mobile_device()
	_populate_panel_sources()
	_refresh_panel_history_options()
	_panel_awaiting_live = false
	_panel_mode = "report"
	_panel_history_text = ""
	_panel_message = ""
	var rp = get_node_or_null("/root/ReplayPlayer")
	var playing := rp != null and bool(rp.get("is_playing"))
	if not _report_current.is_empty():
		_panel_render_current()
	elif playing and _replay_active_path != "" and (_replay_analysis.is_empty() or not _replay_analysis.get("ok", false)):
		_panel_awaiting_live = true
		_panel_render_hint("当前回放正在后台分析，完成后自动显示赛后报告…\n回放本身不会被阻塞；回放结束后报告会自动保存到报告目录。")
	elif playing and not _replay_live_report.is_empty():
		_panel_render_current()
	else:
		_panel_render_hint("尚未生成报告。\n• 开始任意回放后会自动后台分析；回放结束后自动生成并保存 Markdown/HTML。\n• 在「回放文件」选择一条 .bin，点「分析所选并生成报告」。\n• 历史报告保存在：%s" % ProjectSettings.globalize_path(REPORT_DIR))
	_layout_report_panel()
	print(TAG, " report panel open mode=", _panel_mode)

func _close_report_panel() -> void:
	_panel_open = false
	if is_instance_valid(_panel_layer):
		_panel_layer.visible = false
	_panel_mode = "report"
	_panel_history_text = ""
	_panel_awaiting_live = false
	_panel_selected_path = ""
	if not bool(_cfg.get("enabled", true)) and not _test_mode:
		_maybe_stop_idle_processing()
	print(TAG, " report panel closed")

func _populate_panel_sources() -> void:
	if not is_instance_valid(_panel_replay_opt):
		return
	var prev_sel := _panel_selected_path
	if prev_sel == "" and _panel_replay_paths.size() > 0 and _panel_replay_opt.selected >= 0 and _panel_replay_opt.selected < _panel_replay_paths.size():
		prev_sel = str(_panel_replay_paths[_panel_replay_opt.selected])
	var paths: Array = []
	var rp = get_node_or_null("/root/ReplayPlayer")
	var active_path := str(rp.get("path")) if rp != null else ""
	if _replay_active_path != "" and _replay_active_path != active_path:
		active_path = _replay_active_path
	if active_path != "" and FileAccess.file_exists(active_path):
		paths.append(active_path)
	var seen := {}
	for p in paths: seen[p] = true
	if _panel_selected_path != "" and FileAccess.file_exists(_panel_selected_path) and not seen.has(_panel_selected_path):
		paths.append(_panel_selected_path); seen[_panel_selected_path] = true
	var dirs: Array = []
	var rr = get_node_or_null("/root/ReplayRecorder")
	if rr != null:
		var dp := str(rr.get("dir_path"))
		if dp != "": dirs.append(dp)
	dirs.append("user://replays")
	var found: Array = []
	for dpath in dirs:
		var dpath_s: String = str(dpath)
		var d := DirAccess.open(dpath_s)
		if d == null:
			continue
		for fn in d.get_files():
			if not fn.to_lower().ends_with(".bin"):
				continue
			var full: String = dpath_s.path_join(str(fn))
			if not seen.has(full) and FileAccess.file_exists(full):
				seen[full] = true
				found.append({"path": full, "name": fn, "mtime": FileAccess.get_modified_time(full)})
	found.sort_custom(func(a, b): return int(a["mtime"]) > int(b["mtime"]) if int(a["mtime"]) != int(b["mtime"]) else str(a["name"]) < str(b["name"]))
	for f in found:
		paths.append(str(f["path"]))
	_panel_replay_paths = paths
	_panel_replay_opt.clear()
	if paths.is_empty():
		_panel_replay_opt.add_item("（回放目录暂无 .bin；PC 可点「选择 .bin 文件…」）")
		_panel_replay_opt.disabled = true
		return
	_panel_replay_opt.disabled = false
	var sel_idx := 0
	for i in range(paths.size()):
		var pth := str(paths[i])
		var label := pth.get_file()
		if pth == active_path:
			label = "【当前回放】" + label
		elif pth == _panel_selected_path:
			label = "【已选择】" + label
		_panel_replay_opt.add_item(label)
		if pth == prev_sel:
			sel_idx = i
	_panel_replay_opt.select(sel_idx)

func _refresh_panel_history_options() -> void:
	if not is_instance_valid(_panel_history_opt):
		return
	var prev_sel := -1
	if _panel_history_opt.selected >= 0 and _panel_history_opt.item_count > 0:
		prev_sel = _panel_history_opt.selected
	var arr: Array = []
	var d := DirAccess.open(REPORT_DIR)
	if d != null:
		for fn in d.get_files():
			if fn.to_lower().ends_with(".md"):
				var full := REPORT_DIR.path_join(fn)
				arr.append({"path": full, "name": fn, "mtime": FileAccess.get_modified_time(full)})
	arr.sort_custom(func(a, b): return int(a["mtime"]) > int(b["mtime"]) if int(a["mtime"]) != int(b["mtime"]) else str(a["name"]) > str(b["name"]))
	_panel_history_paths = []
	_panel_history_opt.clear()
	for f in arr:
		_panel_history_paths.append(str(f["path"]))
		_panel_history_opt.add_item(str(f["name"]).trim_prefix("BetterAnalysis_").trim_suffix(".md"))
	if _panel_history_paths.is_empty():
		_panel_history_opt.add_item("（暂无历史报告）")
		_panel_history_opt.disabled = true
	else:
		_panel_history_opt.disabled = false
		_panel_history_opt.select(clampi(prev_sel, 0, _panel_history_paths.size() - 1))

func _update_panel_buttons() -> void:
	var has_report := _panel_mode == "report" and not _report_current.is_empty()
	var has_history := _panel_mode == "history" and _panel_history_text != ""
	for k in ["copy", "export_md", "export_html"]:
		if _panel_buttons.has(k) and is_instance_valid(_panel_buttons[k]):
			_panel_buttons[k].disabled = not (has_report or (k == "copy" and has_history))
	for k in ["history_view"]:
		if _panel_buttons.has(k) and is_instance_valid(_panel_buttons[k]):
			_panel_buttons[k].disabled = _panel_history_paths.is_empty()
	if _panel_buttons.has("pick_file") and is_instance_valid(_panel_buttons["pick_file"]):
		_panel_buttons["pick_file"].visible = not _is_mobile_device()

func _panel_render_current() -> void:
	if _report_current.is_empty() or not is_instance_valid(_panel_body):
		_panel_render_hint("尚未生成报告。")
		return
	_panel_mode = "report"
	_panel_history_text = ""
	var rep: Dictionary = _report_current
	if is_instance_valid(_panel_title):
		_panel_title.text = str(rep.get("title", "BetterAnalysis 赛后分析"))
	if is_instance_valid(_panel_body):
		_panel_body.bbcode_enabled = true
		_panel_body.text = str(rep.get("bbcode", rep.get("plain", "")))
		var sb = _panel_body.get_v_scroll_bar()
		if sb != null:
			sb.value = 0
	var src_txt := "当前回放" if str(rep.get("_source", "live")) == "live" else "所选回放文件"
	var saved_txt := ""
	var paths = _report_current_paths
	if paths is Dictionary and str(paths.get("md", "")) != "":
		saved_txt = " ｜ 已保存：%s（同名 .html）" % str(paths["md"])
	if is_instance_valid(_panel_status):
		_panel_status.text = "报告：%s ｜ 口吻：%s（仅解说文案） ｜ 节奏：%s%s" % [src_txt, str(rep.get("tone_label", "混合")), ("逐球" if str(rep.get("rhythm", "ball")) == "ball" else "关键时刻"), saved_txt]
	_update_panel_buttons()

func _escape_bb_text(s: String) -> String:
	return s.replace("[", "[lb]")

func _panel_render_hint(text: String) -> void:
	_panel_mode = "hint"
	if is_instance_valid(_panel_title):
		_panel_title.text = "回放与赛后报告"
	if is_instance_valid(_panel_body):
		_panel_body.bbcode_enabled = true
		_panel_body.text = _escape_bb_text(text)
		var sb = _panel_body.get_v_scroll_bar()
		if sb != null:
			sb.value = 0
	if is_instance_valid(_panel_status):
		_panel_status.text = _panel_message
	_update_panel_buttons()

func _panel_render_history(path: String) -> void:
	if path == "" or not FileAccess.file_exists(path):
		_panel_message = "历史报告不存在"
		_panel_render_hint(_panel_message)
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_panel_message = "读取历史报告失败"
		_panel_render_hint(_panel_message)
		return
	_panel_history_text = f.get_as_text()
	f.close()
	_panel_mode = "history"
	if is_instance_valid(_panel_title):
		_panel_title.text = "历史报告 · " + path.get_file()
	if is_instance_valid(_panel_body):
		_panel_body.bbcode_enabled = false
		_panel_body.text = _panel_history_text
		var sb = _panel_body.get_v_scroll_bar()
		if sb != null:
			sb.value = 0
	if is_instance_valid(_panel_status):
		_panel_status.text = "历史报告（Markdown 原文）：%s ｜ 如需重新生成带逐球对照的新报告，请分析对应回放。" % path
	_update_panel_buttons()

func _refresh_panel_report_text() -> void:
	if not _panel_open or _panel_mode != "report" or _report_current.is_empty():
		return
	if _report_current_analysis.is_empty() or not bool(_report_current_analysis.get("ok", false)):
		return
	var src := str(_report_current.get("_source", "live"))
	var saved = _report_current.get("_saved_paths", {})
	var rep := _make_report(_report_current_analysis, src)
	if rep.is_empty():
		return
	if saved is Dictionary and not saved.is_empty():
		rep["_saved_paths"] = saved
	_report_current = rep
	if src == "live" and not _replay_live_report.is_empty():
		_replay_live_report = rep
		if _replay_report_saved and saved is Dictionary:
			_report_current_paths = saved
		else:
			_report_current_paths = {}
	else:
		_report_current_paths = saved if saved is Dictionary else {}
	_panel_render_current()

func _panel_on_live_ready() -> void:
	if not _panel_open:
		return
	_populate_panel_sources()
	_refresh_panel_history_options()
	if _panel_awaiting_live or (_panel_mode == "report" and str(_report_current.get("_source", "")) == "live"):
		_panel_awaiting_live = false
		_panel_render_current()
	elif _panel_mode == "hint" and not _panel_awaiting_live:
		# Waiting for a selected-file report: keep the hint/status until that task returns.
		pass

func _on_panel_replay_selected() -> void:
	if _panel_replay_opt == null:
		return
	var idx := _panel_replay_opt.selected
	if idx >= 0 and idx < _panel_replay_paths.size():
		var p := str(_panel_replay_paths[idx])
		_panel_selected_path = p if p != _replay_active_path else ""
		_panel_message = "已选择：%s（点「分析所选并生成报告」）" % p.get_file()
		if is_instance_valid(_panel_status) and _panel_mode != "history":
			_panel_status.text = _panel_message

func _on_panel_analyze_selected() -> void:
	var idx := _panel_replay_opt.selected if _panel_replay_opt != null else -1
	if idx < 0 or idx >= _panel_replay_paths.size():
		_panel_message = "没有可分析的回放文件；PC 可点「选择 .bin 文件…」，或先开始一条回放。"
		if is_instance_valid(_panel_status):
			_panel_status.text = _panel_message
		return
	var path := str(_panel_replay_paths[idx])
	if path == "" or not FileAccess.file_exists(path):
		_panel_message = "回放文件不存在或不可读：%s" % path
		if is_instance_valid(_panel_status):
			_panel_status.text = _panel_message
		return
	_request_report_for_path(path)

func _request_report_for_path(path: String) -> void:
	if path == "" or not FileAccess.file_exists(path):
		_panel_message = "回放文件不存在或不可读：%s" % path
		_panel_render_hint(_panel_message)
		return
	var rp = get_node_or_null("/root/ReplayPlayer")
	var playing := rp != null and bool(rp.get("is_playing"))
	if path == _replay_active_path and (playing or _is_live_task_pending(path)):
		if not _replay_live_report.is_empty():
			_report_current = _replay_live_report
			_report_current_analysis = _replay_analysis
			_report_current_paths = _replay_live_report.get("_saved_paths", {})
			_panel_awaiting_live = false
			_panel_render_current()
		else:
			_panel_awaiting_live = true
			_panel_message = "当前回放正在后台分析，完成后自动显示…"
			_panel_render_hint(_panel_message)
			if is_instance_valid(_panel_status):
				_panel_status.text = _panel_message
		return
	_panel_selected_path = path
	_panel_awaiting_live = false
	_panel_message = "正在后台分析所选回放并生成报告：%s …" % path.get_file()
	_panel_render_hint("正在后台分析：%s\n完成后自动显示报告，并把 Markdown/HTML 保存到报告目录；分析在后台线程进行，不阻塞回放/界面。" % path.get_file())
	if is_instance_valid(_panel_status):
		_panel_status.text = _panel_message
	_update_settings_labels()
	_queue_bg_task({"kind": "report", "path": path, "opts": {}})

func _on_report_analysis_done(task: Dictionary, res: Dictionary) -> void:
	var path := str(task.get("path", ""))
	if not bool(res.get("ok", false)):
		_panel_message = "无法生成报告：%s（%s）" % [str(res.get("message", "未知错误")), str(res.get("code", ""))]
		_panel_awaiting_live = false
		if _panel_open:
			_panel_render_hint(_panel_message)
		print(TAG, " report analysis failed file=", path.get_file(), " code=", str(res.get("code", "")), " msg=", str(res.get("message", "")))
		return
	var rep := _make_report(res, "file")
	var paths := _save_report_files(rep)
	if rep.is_empty():
		_panel_message = "报告生成失败（组件未加载）"
		if _panel_open: _panel_render_hint(_panel_message)
		return
	rep["_saved_paths"] = paths
	_report_current = rep
	_report_current_analysis = res
	_report_current_paths = paths
	_panel_awaiting_live = false
	_panel_history_text = ""
	_panel_mode = "report"
	_panel_message = "已生成报告并保存：%s（同名 .html）" % str(paths.get("md", ""))
	if _panel_open:
		_refresh_panel_history_options()
		_panel_render_current()
		if is_instance_valid(_panel_status):
			_panel_status.text = str(_panel_status.text) + " ｜ 已保存：" + str(paths.get("md", ""))
	print(TAG, " report generated file=", path.get_file(), " ok=", bool(paths.get("ok", false)), " md=", str(paths.get("md", "")), " html=", str(paths.get("html", "")), " md_bytes=", str(rep.get("markdown", "")).length(), " html_bytes=", str(rep.get("html", "")).length())
	_update_settings_labels()

func _on_panel_show_live() -> void:
	var rp = get_node_or_null("/root/ReplayPlayer")
	if _replay_active_path == "":
		_panel_message = "当前没有回放记录；请先开始一条回放，或在「回放文件」选择 .bin 分析。"
		if is_instance_valid(_panel_status):
			_panel_status.text = _panel_message
		return
	if not _replay_live_report.is_empty():
		_report_current = _replay_live_report
		_report_current_analysis = _replay_analysis
		var saved = _replay_live_report.get("_saved_paths", {})
		_report_current_paths = saved if saved is Dictionary else {}
		_panel_awaiting_live = false
		_panel_render_current()
	elif not _replay_analysis.is_empty() and bool(_replay_analysis.get("ok", false)):
		_ensure_live_report()
		if not _replay_live_report.is_empty():
			_report_current = _replay_live_report
			_report_current_analysis = _replay_analysis
			_report_current_paths = {}
			_panel_render_current()
	elif _is_live_task_pending(_replay_active_path) or (rp != null and bool(rp.get("is_playing"))):
		_panel_awaiting_live = true
		_panel_message = "当前回放正在后台分析，完成后自动显示…"
		_panel_render_hint(_panel_message)
		if is_instance_valid(_panel_status):
			_panel_status.text = _panel_message
	else:
		_panel_message = "当前回放还没有可用分析结果；可点「分析所选并生成报告」重新分析。"
		if is_instance_valid(_panel_status):
			_panel_status.text = _panel_message

func _on_panel_history_view() -> void:
	if _panel_history_opt == null or _panel_history_paths.is_empty():
		return
	var idx := _panel_history_opt.selected
	if idx < 0 or idx >= _panel_history_paths.size():
		return
	_panel_render_history(str(_panel_history_paths[idx]))

func _on_panel_copy() -> void:
	var text := ""
	if _panel_mode == "report" and not _report_current.is_empty():
		text = str(_report_current.get("plain", _report_current.get("markdown", "")))
	elif _panel_mode == "history" and _panel_history_text != "":
		text = _panel_history_text
	if text == "":
		return
	DisplayServer.clipboard_set(text)
	_panel_message = "已复制文本（%d 字）到剪贴板。" % text.length()
	if is_instance_valid(_panel_status):
		_panel_status.text = _panel_message
	print(TAG, " copied report text chars=", text.length())

func _panel_export_report() -> void:
	if _panel_mode != "report" or _report_current.is_empty():
		return
	var paths := _save_report_files(_report_current)
	_report_current_paths = paths
	_report_current["_saved_paths"] = paths
	if str(_report_current.get("_source", "")) == "live" and not _replay_live_report.is_empty():
		_replay_live_report = _report_current
	_refresh_panel_history_options()
	if bool(paths.get("ok", false)):
		_panel_message = "已导出 Markdown/HTML 到：%s（同名 .html）；应用报告目录：%s" % [str(paths.get("md", "")), ProjectSettings.globalize_path(REPORT_DIR)]
	else:
		_panel_message = "导出失败：无法写入报告目录 %s" % ProjectSettings.globalize_path(REPORT_DIR)
	if is_instance_valid(_panel_status):
		_panel_status.text = _panel_message
	_panel_render_current()
	if is_instance_valid(_panel_status):
		_panel_status.text = str(_panel_status.text) + " ｜ " + _panel_message
	_update_panel_buttons()
	print(TAG, " export report ok=", bool(paths.get("ok", false)), " md=", str(paths.get("md", "")), " html=", str(paths.get("html", "")))

func _on_panel_export_md() -> void:
	_panel_export_report()

func _on_panel_export_html() -> void:
	_panel_export_report()

func _on_panel_body_meta(meta: String) -> void:
	# Allow meta links like "copy:..." / "export:..." from the in-game report body.
	if meta == "copy":
		_on_panel_copy()
	elif meta == "export":
		_panel_export_report()

func _on_panel_pick_file() -> void:
	if _is_mobile_device():
		return
	if _panel_file_dialog == null or not is_instance_valid(_panel_file_dialog):
		var fd := FileDialog.new()
		fd.name = "BA_ReportFileDialog"
		fd.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		fd.access = FileDialog.ACCESS_FILESYSTEM
		fd.filters = PackedStringArray(["*.bin ; Cyber Volleyball 回放"])
		fd.title = "选择要分析的回放（.bin）"
		fd.file_selected.connect(_on_panel_file_picked)
		_panel_layer.add_child(fd)
		_panel_file_dialog = fd
	_panel_file_dialog.popup_centered_ratio(0.72)

func _on_panel_file_picked(path: String) -> void:
	if path == "":
		return
	_panel_selected_path = path
	_populate_panel_sources()
	_request_report_for_path(path)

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
		"replay_active_path": _replay_active_path, "replay_analysis_path": _replay_analysis_path,
		"replay_analysis_ok": (not _replay_analysis.is_empty() and bool(_replay_analysis.get("ok", false))),
		"replay_analysis_code": str(_replay_analysis.get("code", "")),
		"replay_summary": _replay_analysis.get("summary", {}) if not _replay_analysis.is_empty() else {},
		"replay_cues_count": _replay_cues.size(), "replay_cues_dirty": _replay_cues_dirty,
		"replay_cue": _replay_active_cue_debug.duplicate(true), "replay_speed": _replay_speed_current,
		"replay_report_saved": _replay_report_saved, "replay_live_report_title": str(_replay_live_report.get("title", "")),
		"replay_live_report_paths": _replay_live_report.get("_saved_paths", {}),
		"replay_hud_mode": _replay_hud_mode, "replay_hud_last_key": _replay_last_caption_key,
		"replay_hud_was_active": _replay_hud_was_active,
		"replay_bg_busy": _bg_thread != null, "replay_bg_task_kind": str(_bg_task.get("kind", "")), "replay_bg_pending": _bg_pending.size(),
		"panel_open": _panel_open, "panel_mode": _panel_mode, "panel_message": _panel_message,
		"report_current_title": str(_report_current.get("title", "")), "report_current_source": str(_report_current.get("_source", "")),
		"report_current_paths": _report_current_paths.duplicate(true),
		"report_has_markdown": str(_report_current.get("markdown", "")).length(), "report_has_html": str(_report_current.get("html", "")).length(),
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
