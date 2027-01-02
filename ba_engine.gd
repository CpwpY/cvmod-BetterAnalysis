extends RefCounted
## BetterAnalysis pure event/template engine (no Game dependencies; fed by live tap or tests).
## Implements v0.4 naming rules + review v0.3 templates/priorities.

const TONES := ["hype", "light"]
const PB_BLOCK_MARK_TTL_MS := 350  # +1 timing tolerance for matching a block touch snapshot (same window as live PB dedup)
const POINT_EVENTS := {"E02": true, "E03": true, "E05": true, "E07": true, "E09": true, "E10": true, "E13": true, "E14": true, "E15": true, "E16": true, "E17": true, "E18": true, "E21": true, "E23": true}
const PERSON_KEYS := ["球员名", "发球人名", "接球人名", "二传名", "攻手名", "拦网人名", "对方攻手名", "上场球员名"]
const STAT_KEYS := ["本场扣球得分", "本场拦网得分", "本场得分"]
const EV_META := {
	"E01": {"prio": 3, "dur": 2.6},
	"E02": {"prio": 1, "dur": 3.2},
	"E03": {"prio": 2, "dur": 3.0},
	"E04": {"prio": 3, "dur": 2.6, "process": true},
	"E05": {"prio": 1, "dur": 3.0},
	"E06": {"prio": 3, "dur": 2.8, "process": true},
	"E07": {"prio": 2, "dur": 3.0},
	"E08": {"prio": 2, "dur": 3.0},
	"E09": {"prio": 2, "dur": 2.8},
	"E10": {"prio": 1, "dur": 3.2},
	"E11": {"prio": 0, "dur": 3.0},
	"E12": {"prio": 3, "dur": 2.4},
	"E13": {"prio": 1, "dur": 3.2},
	"E14": {"prio": 1, "dur": 3.2},
	"E15": {"prio": 1, "dur": 3.4},
	"E16": {"prio": 0, "dur": 3.6},
	"E17": {"prio": 2, "dur": 3.0},
	"E18": {"prio": 0, "dur": 4.0},
	"E20": {"prio": 3, "dur": 3.0},
	"E21": {"prio": 1, "dur": 3.2},
	"E22": {"prio": 2, "dur": 3.0},
	"E23": {"prio": 1, "dur": 3.2},
}

var T: Dictionary = {}
var SAFE: Dictionary = {}
var GENERIC: Dictionary = {}
var cfg: Dictionary = {}
var _rx_ph: RegEx
var _rx_opt: RegEx

var _current: Dictionary = {}
var _pending: Dictionary = {}
var _seq: int = 0
var _history: Array = []
var _max_history: int = 240
var _variant_idx: Dictionary = {}
var _tone_step: int = 0
var _now: int = 0
var _last_snap: Dictionary = {}

var _primed: bool = false
var _registry: Dictionary = {}
var _teams_with_base: Dictionary = {}
var _prev_teams: Dictionary = {}
var _prev_counters: Dictionary = {}
var _prev_roster: Dictionary = {}
var _prev_atker_key: String = ""
var _prev_falled: bool = false
var _prev_ball_found: bool = false

var _touches: Array = []
var _poss_touches: Dictionary = {1: [], 2: []}
var _rally_fresh: bool = false
var _serve_emitted: bool = false
var _set_index: int = 0
var _streak_team: int = 0
var _streak_count: int = 0
var _last_non_tied_leader: int = 0
var _point_counter: int = 0
var _e17_last_point: int = -99
var _process_used: bool = false
var _pending_block: Dictionary = {}
var _block_event_fired: bool = false
var _pb_block_marks: Dictionary = {}

var _pending_inc: Dictionary = {1: {"ace": 0, "shoot": 0, "block": 0}, 2: {"ace": 0, "shoot": 0, "block": 0}}
var _pending_attr: Dictionary = {1: {"ace": [], "shoot": [], "block": []}, 2: {"ace": [], "shoot": [], "block": []}}
var _pending_landing: String = ""
var _pending_fall_in: bool = true

# ---- Offline capture (replay/report) extension; inert during normal realtime play.
var offline_capture: bool = false
var prof_on := false
var prof: Dictionary = {}
var offline_frame: int = 0
var offline_pkt_idx: int = 0
var offline_rally_id: int = 0
var offline_records: Array = []
var offline_touch_events: Array = []
var offline_points: Array = []
var offline_set_ends: Array = []
var offline_rally_touch_start: int = 0
var _offline_last_main_record: Dictionary = {}
var _offline_last_rally_id: int = 0
var offline_prev_shooter_key: String = ""

func _pa(k: String, t0: int) -> void:
	if not prof_on:
		return
	var d := Time.get_ticks_usec() - t0
	var e = prof.get(k)
	if e == null:
		prof[k] = {"n": 1, "sum": d, "max": d}
	else:
		e["n"] = int(e["n"]) + 1
		e["sum"] = int(e["sum"]) + d
		if d > int(e["max"]): e["max"] = d

func _init(t: Dictionary, s: Dictionary, g: Dictionary) -> void:
	prof_on = OS.get_environment("BA_PROFILE") == "1"
	T = t
	SAFE = s
	GENERIC = g
	_rx_ph = RegEx.new()
	_rx_ph.compile("\\{([^{}]+)\\}")
	_rx_opt = RegEx.new()
	_rx_opt.compile("\\[([^\\]]*)\\]")

func set_config(c: Dictionary) -> void:
	cfg = c.duplicate(true)

func get_cfg_bool(key: String, def: bool = false) -> bool:
	return bool(cfg.get(key, def))

func get_cfg_float(key: String, def: float) -> float:
	return float(cfg.get(key, def))

func get_cfg_str(key: String, def: String) -> String:
	return str(cfg.get(key, def))

func get_history() -> Array:
	return _history.duplicate(true)

func clear_history() -> void:
	_history.clear()

func peek(now_ms: int = -1) -> Dictionary:
	var t := _now if now_ms < 0 else now_ms
	if _current.is_empty():
		return {}
	if t >= int(_current.get("until", 0)):
		return {}
	return _current.duplicate(true)

func reset() -> void:
	_current = {}
	_pending = {}
	_primed = false
	_registry = {}
	_teams_with_base = {}
	_prev_teams = {}
	_prev_counters = {}
	_prev_roster = {}
	_prev_atker_key = ""
	_prev_falled = false
	_prev_ball_found = false
	_clear_rally(false)
	_serve_emitted = false
	_set_index = 0
	_streak_team = 0
	_streak_count = 0
	_last_non_tied_leader = 0
	_point_counter = 0
	_e17_last_point = -99
	_tone_step = 0
	_pending_inc = {1: {"ace": 0, "shoot": 0, "block": 0}, 2: {"ace": 0, "shoot": 0, "block": 0}}
	_pending_attr = {1: {"ace": [], "shoot": [], "block": []}, 2: {"ace": [], "shoot": [], "block": []}}
	_pending_landing = ""
	_pending_fall_in = true
	_last_snap = {}
	offline_frame = 0
	offline_pkt_idx = 0
	offline_rally_id = 0
	offline_records = []
	offline_touch_events = []
	offline_points = []
	offline_set_ends = []
	offline_rally_touch_start = 0
	_offline_last_main_record = {}
	_offline_last_rally_id = 0
	offline_prev_shooter_key = ""

func _clear_rally(clear_touches: bool = true) -> void:
	if clear_touches:
		_touches = []
		_poss_touches = {1: [], 2: []}
	_rally_fresh = false
	_process_used = false
	_pending_block = {}
	_block_event_fired = false
	_pb_block_marks = {}
	for tid in [1, 2]:
		for cat in ["ace", "shoot", "block"]:
			_pending_inc[tid][cat] = 0
			_pending_attr[tid][cat] = []
	_pending_landing = ""
	_pending_fall_in = true

func _key(team: int, slot: int) -> String:
	return "%d:%d" % [team, slot]

func _role_for(slot: int, hero: String) -> String:
	match slot:
		1: return "二传"
		2: return "副攻"
		3: return "主攻"
	match hero:
		"SecondAtker": return "二传"
		"SubAtker": return "副攻"
		"MainAtker": return "主攻"
	return "队员"

func _make_actor(team: int, slot: int, info: Dictionary) -> Dictionary:
	var st := int(info.get("state", 0))
	var raw := str(info.get("name", ""))
	var hero := str(info.get("hero", ""))
	var role := _role_for(slot, hero)
	var a := {
		"team": team, "slot": slot, "role": role, "hero": hero,
		"shoot": int(info.get("shoot", 0)), "block": int(info.get("block", 0)), "ace": int(info.get("ace", 0)),
	}
	if st == 1 and raw.strip_edges() != "":
		a["kind"] = "human"
		a["name"] = raw
	elif st == 1:
		a["kind"] = "unknown"
		a["name"] = ""
	else:
		a["kind"] = "ai"
		a["name"] = ""
	return a

func _build_registry(snap: Dictionary) -> void:
	_registry = {}
	_teams_with_base = {}
	var players: Dictionary = snap.get("players", {})
	for tid in [1, 2]:
		_registry[tid] = {}
		var tp = players.get(tid, players.get(str(tid), {}))
		if not (tp is Dictionary):
			continue
		for slot in tp:
			var s := int(slot)
			var info = tp[slot]
			if not (info is Dictionary):
				continue
			var a := _make_actor(tid, s, info)
			_registry[tid][s] = a
			var base := ""
			if str(a["kind"]) == "human":
				base = str(a["name"])
			elif str(a["kind"]) == "ai":
				base = "人机" + str(a["role"])
			if base == "":
				continue
			if not _teams_with_base.has(base):
				_teams_with_base[base] = {}
			_teams_with_base[base][tid] = int(_teams_with_base[base].get(tid, 0)) + 1

func _actor_from_key(snap: Dictionary, key: String) -> Dictionary:
	if key == "":
		return {}
	var parts := key.split(":")
	if parts.size() != 2:
		return {}
	return _actor_at(snap, int(parts[0]), int(parts[1]))

func _actor_at(snap: Dictionary, team: int, slot: int) -> Dictionary:
	if _registry.has(team) and _registry[team].has(slot):
		return _registry[team][slot]
	var players: Dictionary = snap.get("players", {})
	var tp = players.get(team, players.get(str(team), {}))
	if tp is Dictionary:
		var info = tp.get(slot, tp.get(str(slot), {}))
		if info is Dictionary and not info.is_empty():
			return _make_actor(team, slot, info)
	return {}

func _team_words(snap: Dictionary) -> Dictionary:
	var local := int(snap.get("local_team", -1))
	if local == 1:
		return {1: "我方", 2: "对方"}
	if local == 2:
		return {1: "对方", 2: "我方"}
	return {1: "红方", 2: "蓝方"}

func _score_text(snap: Dictionary, team1_score: int, team2_score: int) -> String:
	# Always match the game scoreboard order: 红方(队伍1):蓝方(队伍2); local view uses 我方:对方.
	if int(snap.get("local_team", -1)) == 2:
		return "%d:%d" % [team2_score, team1_score]
	return "%d:%d" % [team1_score, team2_score]

func _base_ctx(snap: Dictionary, main_team: int, actors: Dictionary) -> Dictionary:
	var other := 3 - main_team
	var words := _team_words(snap)
	var teams: Dictionary = snap.get("teams", {})
	var tm = teams.get(main_team, teams.get(str(main_team), {}))
	var om = teams.get(other, teams.get(str(other), {}))
	var sm := int(tm.get("score", 0)) if tm is Dictionary else 0
	var so := int(om.get("score", 0)) if om is Dictionary else 0
	var ttm := int(tm.get("total", 0)) if tm is Dictionary else 0
	var tto := int(om.get("total", 0)) if om is Dictionary else 0
	var t1 = teams.get(1, teams.get("1", {}))
	var t2 = teams.get(2, teams.get("2", {}))
	var s1 := int(t1.get("score", 0)) if t1 is Dictionary else 0
	var s2 := int(t2.get("score", 0)) if t2 is Dictionary else 0
	var tot1 := int(t1.get("total", 0)) if t1 is Dictionary else 0
	var tot2 := int(t2.get("total", 0)) if t2 is Dictionary else 0
	var target := int(snap.get("target", 25))
	var ctx := {
		"main_team": main_team, "other_team": other,
		"team_main": str(words.get(main_team, "红方")), "team_other": str(words.get(other, "蓝方")),
		"labels": {main_team: str(words.get(main_team, "红方")), other: str(words.get(other, "蓝方"))},
		"actors": actors,
		"score_main": sm, "score_other": so, "total_main": ttm, "total_other": tto,
		"team_score": {"score": sm, "total": ttm}, "other_score": {"score": so, "total": tto},
		"比分": _score_text(snap, s1, s2), "局分": _score_text(snap, tot1, tot2),
		"分差": str(absi(sm - so)), "本局目标分": str(target),
		"连续得分": str(_streak_count),
		"落点": _pending_landing if _pending_landing != "" else "对方半场",
		"target": target, "snap": snap, "force_ai_prefix": false,
	}
	return ctx

func _ctx_scores(snap: Dictionary, ctx: Dictionary, main_team: int) -> void:
	var other := 3 - main_team
	var teams: Dictionary = snap.get("teams", {})
	var tm = teams.get(main_team, teams.get(str(main_team), {}))
	var om = teams.get(other, teams.get(str(other), {}))
	ctx["main_team"] = main_team
	ctx["other_team"] = other
	ctx["score_main"] = int(tm.get("score", 0)) if tm is Dictionary else 0
	ctx["score_other"] = int(om.get("score", 0)) if om is Dictionary else 0
	var s1 := int(ctx["score_main"]) if main_team == 1 else int(ctx["score_other"])
	var s2 := int(ctx["score_other"]) if main_team == 1 else int(ctx["score_main"])
	ctx["比分"] = _score_text(snap, s1, s2)
	ctx["分差"] = str(absi(int(ctx["score_main"]) - int(ctx["score_other"])))

func _team_label(team: int, ctx: Dictionary) -> String:
	var labels: Dictionary = ctx.get("labels", {})
	if labels.has(team):
		return str(labels[team])
	return "红方" if team == 1 else ("蓝方" if team == 2 else "队伍")

func _resolve_actor(actor: Dictionary, ctx: Dictionary) -> Dictionary:
	if actor.is_empty():
		return {"ok": false}
	var kind := str(actor.get("kind", ""))
	var team := int(actor.get("team", 0))
	var label := _team_label(team, ctx)
	if kind == "unknown":
		return {"ok": true, "text": label + "队员"}
	var base := ""
	if kind == "human":
		base = str(actor.get("name", ""))
	else:
		base = "人机" + str(actor.get("role", "队员"))
	if base.strip_edges() == "":
		return {"ok": true, "text": label + "队员"}
	var teams: Dictionary = _teams_with_base.get(base, {})
	if int(teams.get(team, 0)) > 1:
		return {"ok": false, "ambiguous": true}
	var cross := teams.size() > 1
	if cross or (kind == "ai" and bool(ctx.get("force_ai_prefix", false))):
		if kind == "ai":
			return {"ok": true, "text": label + base}
		return {"ok": true, "text": label + "·" + base}
	return {"ok": true, "text": base}

func _slot_value(name: String, ctx: Dictionary, actors: Dictionary, stats: Dictionary, slots: Dictionary) -> bool:
	if slots.has(name):
		return true
	match name:
		"队名":
			slots[name] = str(ctx.get("team_main", "红方"))
			return true
		"对方":
			slots[name] = str(ctx.get("team_other", "蓝方"))
			return true
		"比分":
			slots[name] = str(ctx.get("比分", "0:0"))
			return true
		"局分":
			slots[name] = str(ctx.get("局分", "0:0"))
			return true
		"分差":
			slots[name] = str(ctx.get("分差", "0"))
			return true
		"连续得分":
			slots[name] = str(ctx.get("连续得分", "2"))
			return true
		"本局目标分":
			slots[name] = str(ctx.get("本局目标分", "25"))
			return true
		"落点":
			slots[name] = str(ctx.get("落点", "对方半场"))
			return true
	for k in PERSON_KEYS:
		if name == k:
			var resolved_map = ctx.get("resolved_actors", {})
			if resolved_map is Dictionary and resolved_map.has(k):
				if str(resolved_map[k]) == "":
					return false
				slots[name] = str(resolved_map[k])
				return true
			if not actors.has(k):
				return false
			var res := _resolve_actor(actors[k], ctx)
			if not bool(res.get("ok", false)):
				return false
			slots[name] = str(res.get("text", ""))
			return true
	for k in STAT_KEYS:
		if name == k:
			if not stats.has(k):
				return false
			slots[name] = str(stats[k])
			return true
	return false

func _render_template(tmpl: String, ctx: Dictionary) -> String:
	var actors: Dictionary = ctx.get("actors", {})
	var stats: Dictionary = ctx.get("stats", {})
	var slots: Dictionary = {}
	# First resolve optional bracket segments: drop them if any inner placeholder is unavailable.
	var out := ""
	var pos := 0
	var opt_matches := _rx_opt.search_all(tmpl)
	for om in opt_matches:
		out += tmpl.substr(pos, om.get_start() - pos)
		var inner := om.get_string(1)
		var inner_ok := true
		for pm in _rx_ph.search_all(inner):
			if not _slot_value(pm.get_string(1), ctx, actors, stats, slots):
				inner_ok = false
				break
		if inner_ok:
			out += inner
		pos = om.get_end()
	out += tmpl.substr(pos)
	# All remaining placeholders must resolve.
	for pm in _rx_ph.search_all(out):
		if not _slot_value(pm.get_string(1), ctx, actors, stats, slots):
			return ""
	var result := ""
	var last := 0
	for pm in _rx_ph.search_all(out):
		result += out.substr(last, pm.get_start() - last)
		result += str(slots.get(pm.get_string(1), ""))
		last = pm.get_end()
	result += out.substr(last)
	result = result.strip_edges()
	if result == "" or result.find("{") >= 0 or result.find("}") >= 0:
		return ""
	return result

func _tone_for(_event_id: String) -> String:
	# 0.4.0 fixed 70% hype / 30% light, independent of event/config. Sequence per 10 calls:
	# H,H,H,L,H,H,L,H,H,L (any 10 consecutive calls contain exactly 7 hype + 3 light).
	_tone_step = (_tone_step + 3) % 10
	return "light" if _tone_step < 3 else "hype"

func _event_allowed(event_id: String, prio: int) -> bool:
	var tier := get_cfg_str("frequency_tier", "many")
	if event_id == "E04":
		if not get_cfg_bool("show_reception_process", false) or tier != "many":
			return false
	elif event_id == "E06":
		if not get_cfg_bool("show_set_process", false) or tier != "many":
			return false
	elif event_id == "E12":
		if not get_cfg_bool("show_perfect_block_fail", false):
			return false
	elif event_id == "E20":
		if not get_cfg_bool("show_roster_change", false):
			return false
	if tier == "low":
		return prio <= 1 or event_id == "E17"
	return true

func _render_event(event_id: String, ctx: Dictionary, tone: String) -> String:
	var arr: Array = T.get(tone, {}).get(event_id, [])
	var key := tone + "|" + event_id
	var start := int(_variant_idx.get(key, 0)) % arr.size() if arr.size() > 0 else 0
	if arr.size() > 0:
		for i in range(arr.size()):
			var idx := (start + i) % arr.size()
			var v := str(arr[idx])
			if event_id == "E09" and not bool(ctx.get("out_confirmed", false)):
				if v.find("出界") >= 0 or v.find("界外") >= 0:
					continue
			var text := _render_template(v, ctx)
			if text != "":
				_variant_idx[key] = (idx + 1) % arr.size()
				return text
	var safe_text := ""
	if SAFE.has(tone) and SAFE[tone].has(event_id):
		safe_text = _render_template(str(SAFE[tone][event_id]), ctx)
		if safe_text != "":
			return safe_text
	if POINT_EVENTS.has(event_id):
		var g := _render_template(str(GENERIC.get(tone, "")), ctx)
		if g != "":
			return g
	return ""

func render_event_offline(event_id: String, ctx: Dictionary, tone: String, variant_index: int = 0) -> String:
	# Pure deterministic renderer for replay cues: no rotation/accumulator state; ctx may carry resolved_actors.
	if event_id == "GEN":
		return _render_template(str(GENERIC.get(tone, "")), ctx)
	var arr: Array = T.get(tone, {}).get(event_id, [])
	var n := arr.size()
	if n > 0:
		var start := posmod(variant_index, n)
		for i in range(n):
			var idx := (start + i) % n
			var v := str(arr[idx])
			if event_id == "E09" and not bool(ctx.get("out_confirmed", false)):
				if v.find("出界") >= 0 or v.find("界外") >= 0:
					continue
			var text := _render_template(v, ctx)
			if text != "":
				return text
	if SAFE.has(tone) and SAFE[tone].has(event_id):
		var safe_text := _render_template(str(SAFE[tone][event_id]), ctx)
		if safe_text != "":
			return safe_text
	if POINT_EVENTS.has(event_id):
		return _render_template(str(GENERIC.get(tone, "")), ctx)
	return ""

func duration_ms_for(event_id: String) -> int:
	return _dur_for(event_id)

func _compact_ctx(ctx: Dictionary) -> Dictionary:
	var c: Dictionary = ctx.duplicate(false)
	c.erase("snap")
	var actors = ctx.get("actors", {})
	var resolved := {}
	if actors is Dictionary:
		for k in actors:
			var res := _resolve_actor(actors[k], ctx)
			resolved[str(k)] = str(res.get("text", "")) if bool(res.get("ok", false)) else ""
	c["resolved_actors"] = resolved
	c.erase("actors")
	return c

func _record_offline(kind: String, event_id: String, ctx: Dictionary, prio: int, tone: String, text: String, now: int, duration_ms: int) -> Dictionary:
	var rec := {
		"kind": kind, "event_id": event_id, "priority": prio, "tone": tone, "text": text,
		"duration_ms": duration_ms, "frame": offline_frame, "rally_id": offline_rally_id,
		"pkt_idx": offline_pkt_idx,
		"seq": offline_records.size(), "team": int(ctx.get("main_team", 0)),
		"score": str(ctx.get("比分", "")), "sets": str(ctx.get("局分", "")),
		"ctx": _compact_ctx(ctx),
	}
	offline_records.append(rec)
	if kind == "main":
		_offline_last_main_record = rec
	return rec

func _deliver_event(kind: String, event_id: String, ctx: Dictionary, prio: int, tone: String, text: String, now: int) -> void:
	if offline_capture:
		_record_offline(kind, event_id, ctx, prio, tone, text, now, _dur_for(event_id))
		return
	_try_show(_make_caption(event_id, ctx, prio, tone, text), now, false)

func _dur_for(event_id: String) -> int:
	var base := float(EV_META.get(event_id, {"dur": 3.0}).get("dur", 3.0))
	var scale := clampf(get_cfg_float("duration_scale", 1.0), 0.75, 1.25)
	var dur := base * scale
	if event_id == "E18":
		dur = minf(dur, 4.5)
	dur = clampf(dur, 1.8, 4.5)
	return int(round(dur * 1000.0))

func _make_caption(event_id: String, ctx: Dictionary, prio: int, tone: String, text: String) -> Dictionary:
	return {
		"text": text, "priority": prio, "event_id": event_id, "tone": tone,
		"duration_ms": _dur_for(event_id),
	}

func _show_now(cap: Dictionary, now: int) -> void:
	_seq += 1
	var c := cap.duplicate(true)
	c["seq"] = _seq
	c["shown_at"] = now
	c["until"] = now + int(c.get("duration_ms", 3000))
	_current = c
	_history.append({"seq": _seq, "event_id": c["event_id"], "tone": c["tone"], "priority": c["priority"], "duration_ms": c["duration_ms"], "text": c["text"], "shown_at": now})
	while _history.size() > _max_history:
		_history.pop_front()
	print("[BetterAnalysis] caption event=%s tone=%s priority=%d duration=%dms text=%s" % [c["event_id"], c["tone"], int(c["priority"]), int(c["duration_ms"]), c["text"]])

func _try_show(cap: Dictionary, now: int, is_main: bool) -> bool:
	var prio := int(cap.get("priority", 2))
	if not _current.is_empty() and now >= int(_current.get("until", 0)):
		_current = {}
	if _current.is_empty():
		_show_now(cap, now)
		_pending = {}
		return true
	var cur_prio := int(_current.get("priority", 2))
	var elapsed := now - int(_current.get("shown_at", now))
	if prio == 0:
		_show_now(cap, now)
		_pending = {}
		return true
	if cur_prio == 0:
		if elapsed < 2000:
			if is_main and prio <= 1:
				var due0 := now + (2000 - elapsed)
				_pending = {"caption": cap, "due": due0, "expire": maxi(now + 1500, due0 + 500)}
				return true
			return false
		_show_now(cap, now)
		_pending = {}
		return true
	if prio == 1:
		_show_now(cap, now)
		_pending = {}
		return true
	if prio == 2:
		if cur_prio >= 2:
			if elapsed >= 1200:
				_show_now(cap, now)
				_pending = {}
				return true
			if is_main:
				var due2 := now + (1200 - elapsed)
				_pending = {"caption": cap, "due": due2, "expire": maxi(now + 1500, due2 + 500)}
				return true
		return false
	# P3 only when screen is empty (handled above)
	return false

func has_live_caption() -> bool:
	return not _current.is_empty() or not _pending.is_empty()

func _on_roster_cfg_changed() -> void:
	# E20 baseline is kept current every frame in _update_prev, so toggling E20 on mid-match detects the next change.
	pass

func tick(now_ms: int, allow_display: bool) -> Dictionary:
	var _tt := Time.get_ticks_usec()
	_now = now_ms
	if not allow_display:
		_current = {}
		_pending = {}
		return {}
	if not _current.is_empty() and now_ms >= int(_current.get("until", 0)):
		_current = {}
	if not _pending.is_empty():
		if now_ms > int(_pending.get("expire", 0)):
			_pending = {}
		elif now_ms >= int(_pending.get("due", 0)):
			var cap: Dictionary = _pending.get("caption", {})
			_pending = {}
			if not cap.is_empty():
				_try_show(cap, now_ms, false)
	if not _pending.is_empty() and _current.is_empty() and now_ms >= int(_pending.get("due", 0)):
		var cap2: Dictionary = _pending.get("caption", {})
		_pending = {}
		if not cap2.is_empty():
			_show_now(cap2, now_ms)
	if _current.is_empty() or now_ms >= int(_current.get("until", 0)):
		_pa("tick", _tt)
		return {}
	_pa("tick", _tt)
	return _current

func _prime_from(snap: Dictionary) -> void:
	_primed = true
	_build_registry(snap)
	_prev_teams = {}
	_prev_counters = {}
	_prev_roster = {}
	var teams: Dictionary = snap.get("teams", {})
	for tid in [1, 2]:
		var tm = teams.get(tid, teams.get(str(tid), {}))
		_prev_teams[tid] = {"score": int(tm.get("score", 0)) if tm is Dictionary else 0, "total": int(tm.get("total", 0)) if tm is Dictionary else 0}
		var tp = snap.get("players", {}).get(tid, snap.get("players", {}).get(str(tid), {}))
		if tp is Dictionary:
			for slot in tp:
				var info = tp[slot]
				if not (info is Dictionary):
					continue
				_prev_counters[_key(tid, int(slot))] = {"ace": int(info.get("ace", 0)), "shoot": int(info.get("shoot", 0)), "block": int(info.get("block", 0))}
				_prev_roster[_key(tid, int(slot))] = "%d|%s|%s" % [int(info.get("state", 0)), str(info.get("name", "")), str(info.get("hero", ""))]
	var b: Dictionary = snap.get("ball", {})
	_prev_atker_key = _ball_key(b.get("atker", []))
	_prev_falled = bool(b.get("is_falled", false))
	_prev_ball_found = not b.is_empty()
	offline_prev_shooter_key = _ball_key(b.get("shooter", []))
	_set_index = 0
	_streak_team = 0
	_streak_count = 0
	_last_non_tied_leader = 0
	_point_counter = 0
	_e17_last_point = -99
	var sm1 := int(_prev_teams[1]["score"])
	var sm2 := int(_prev_teams[2]["score"])
	var stot1 := int(_prev_teams[1]["total"])
	var stot2 := int(_prev_teams[2]["total"])
	# Mid-match/reconnect attach: never announce E01 or replay the current rally. E01 only when we saw the set from 0:0 pre-serve.
	_serve_emitted = (_prev_atker_key != "" or bool(b.get("is_falled", false)) or sm1 + sm2 > 0 or stot1 + stot2 > 0)
	if sm1 > sm2:
		_last_non_tied_leader = 1
	elif sm2 > sm1:
		_last_non_tied_leader = 2
	_clear_rally(true)
	_tone_step = 0

func _ball_key(v: Variant) -> String:
	if v is Array and v.size() >= 2:
		return _key(int(v[0]), int(v[1]))
	return ""

func _prev_teams_copy() -> Dictionary:
	return {1: {"score": int(_prev_teams.get(1, {}).get("score", 0)), "total": int(_prev_teams.get(1, {}).get("total", 0))}, 2: {"score": int(_prev_teams.get(2, {}).get("score", 0)), "total": int(_prev_teams.get(2, {}).get("total", 0))}}

func _update_prev(snap: Dictionary) -> void:
	var teams: Dictionary = snap.get("teams", {})
	var roster_on := true
	var pl: Dictionary = snap.get("players", {})
	for tid in [1, 2]:
		var tm = teams.get(tid, teams.get(str(tid), {}))
		var dst = _prev_teams.get(tid)
		if dst == null:
			dst = {"score": 0, "total": 0}
			_prev_teams[tid] = dst
		dst["score"] = int(tm.get("score", 0)) if tm is Dictionary else 0
		dst["total"] = int(tm.get("total", 0)) if tm is Dictionary else 0
		# Roster signatures are only needed when E20 (roster-change commentary) is enabled (default off).
		if roster_on:
			var tp = pl.get(tid, pl.get(str(tid), {}))
			if tp is Dictionary:
				for slot in tp:
					var info = tp[slot]
					if info is Dictionary:
						_prev_roster[_key(tid, int(slot))] = "%d|%s|%s" % [int(info.get("state", 0)), str(info.get("name", "")), str(info.get("hero", ""))]
	var b: Dictionary = snap.get("ball", {})
	_prev_falled = bool(b.get("is_falled", false))
	_prev_atker_key = _ball_key(b.get("atker", []))
	if offline_capture:
		offline_prev_shooter_key = _ball_key(b.get("shooter", []))

func _accumulate_counters(snap: Dictionary) -> void:
	# Hot path: update counter baselines in place (no per-slot per-frame Dictionary allocations).
	var players: Dictionary = snap.get("players", {})
	for tid in [1, 2]:
		var tp = players.get(tid, players.get(str(tid), {}))
		if not (tp is Dictionary):
			continue
		for slot in tp:
			var s := int(slot)
			var info = tp[slot]
			if not (info is Dictionary):
				continue
			var k := _key(tid, s)
			var ca := int(info.get("ace", 0)); var cs := int(info.get("shoot", 0)); var cb := int(info.get("block", 0))
			var old = _prev_counters.get(k)
			if old == null:
				_prev_counters[k] = {"ace": ca, "shoot": cs, "block": cb}
				continue
			var actor: Dictionary = {}
			var da := ca - int(old["ace"])
			if da > 0:
				actor = _make_actor(tid, s, info)
				_pending_inc[tid]["ace"] = int(_pending_inc[tid]["ace"]) + da
				for _i in range(da):
					_pending_attr[tid]["ace"].append(actor.duplicate(true))
			var ds := cs - int(old["shoot"])
			if ds > 0:
				if actor.is_empty():
					actor = _make_actor(tid, s, info)
				_pending_inc[tid]["shoot"] = int(_pending_inc[tid]["shoot"]) + ds
				for _i in range(ds):
					_pending_attr[tid]["shoot"].append(actor.duplicate(true))
			var db := cb - int(old["block"])
			if db > 0:
				if actor.is_empty():
					actor = _make_actor(tid, s, info)
				_pending_inc[tid]["block"] = int(_pending_inc[tid]["block"]) + db
				for _i in range(db):
					_pending_attr[tid]["block"].append(actor.duplicate(true))
			old["ace"] = ca; old["shoot"] = cs; old["block"] = cb

func _zone_from_x(x: float) -> String:
	var ax := absf(x)
	if ax < 150.0:
		return "网底"
	if ax < 450.0:
		return "中场"
	return "后场"

func _offline_add_touch(rec: Dictionary, b: Dictionary, snap: Dictionary) -> void:
	if not offline_capture:
		return
	var actor: Dictionary = rec.get("actor", {})
	var team := int(rec.get("team", 0))
	var ctx := _base_ctx(snap, team, {})
	var res := _resolve_actor(actor, ctx)
	var ht := int(b.get("hit_times", 0))
	var bstate := int(b.get("state", -1))
	var pos = b.get("pos", [0.0, 0.0])
	var vel = b.get("vel", [0.0, 0.0])
	# Incoming-context for version-aware parry classification (0.73.x) and optional no-parry-zone check.
	# offline_prev_shooter_key is the previous frame's ball.shooter (the current frame may already be the new atk actor).
	var in_team := 0
	if offline_prev_shooter_key != "":
		var pcs := offline_prev_shooter_key.split(":")
		if pcs.size() >= 2:
			in_team = int(pcs[0])
	var ax := 0.0
	var ax_known := false
	var pls = snap.get("players", {})
	if pls is Dictionary:
		var plteam = pls.get(team, {})
		if plteam is Dictionary:
			var pinfo = plteam.get(int(rec.get("slot", 0)), {})
			if pinfo is Dictionary:
				var pa = pinfo.get("pos", null)
				if pa is Array and pa.size() > 0:
					ax = float(pa[0])
					ax_known = true
	var trec := {
		"actor": actor.duplicate(true), "display_name": str(res.get("text", "")) if bool(res.get("ok", false)) else "",
		"team": team, "slot": int(rec.get("slot", 0)), "key": str(rec.get("key", "")),
		"frame": offline_frame, "ms": _now, "is_attack": bool(rec.get("is_attack", false)),
		"is_serve": bool(rec.get("is_serve", false)), "hit_times": ht,
		"block": bool(rec.get("block", false)) or bstate == 1 or ht == 0, "ball_state": bstate,
		"pos_x": float(pos[0]) if pos is Array and pos.size() > 0 else 0.0,
		"pos_y": float(pos[1]) if pos is Array and pos.size() > 1 else 0.0,
		"vel_x": float(vel[0]) if vel is Array and vel.size() > 0 else 0.0,
		"vel_y": float(vel[1]) if vel is Array and vel.size() > 1 else 0.0,
		"rally_id": offline_rally_id, "touch_index": offline_touch_events.size() - offline_rally_touch_start,
		"pkt_idx": offline_pkt_idx,
		"in_shooter_key": offline_prev_shooter_key, "in_shooter_team": in_team,
		"actor_x": ax, "actor_x_known": ax_known,
	}
	rec["_offline_ref"] = trec
	offline_touch_events.append(trec)

func _mark_touch_attack(rec: Dictionary) -> void:
	rec["is_attack"] = true
	if offline_capture and rec.has("_offline_ref"):
		var trec = rec["_offline_ref"]
		if trec is Dictionary:
			trec["is_attack"] = true

func _start_rally(snap: Dictionary, now: int, emit: bool, actor: Dictionary, serve: bool) -> void:
	if offline_capture:
		offline_rally_id += 1
		offline_rally_touch_start = offline_touch_events.size()
		_offline_last_main_record = {}
	_touches = []
	_poss_touches = {1: [], 2: []}
	_process_used = false
	_pending_block = {}
	_block_event_fired = false
	_pb_block_marks = {}
	_rally_fresh = true
	if serve and not actor.is_empty():
		var rec := {"actor": actor, "team": int(actor["team"]), "slot": int(actor["slot"]), "key": _key(int(actor["team"]), int(actor["slot"])), "is_attack": false, "is_serve": true, "frame": now}
		_touches.append(rec)
		_offline_add_touch(rec, snap.get("ball", {}), snap)
		_poss_touches[int(actor["team"])] = [rec]
		if not _serve_emitted:
			_serve_emitted = true
			if emit:
				var ctx := _base_ctx(snap, int(actor["team"]), {"发球人名": actor})
				ctx["force_ai_prefix"] = false
				_emit_single("E01", ctx, now, emit)

func _pb_purge_block_marks(now_ms: int) -> void:
	for k in _pb_block_marks.keys():
		var arr: Array = _pb_block_marks[k]
		var keep: Array = []
		for m in arr:
			var dt := now_ms - int(m.get("ms", 0))
			if dt >= 0 and dt <= PB_BLOCK_MARK_TTL_MS:
				keep.append(m)
		if keep.is_empty():
			_pb_block_marks.erase(k)
		else:
			_pb_block_marks[k] = keep

func _consume_pb_block_mark(key: String, now_ms: int) -> bool:
	_pb_purge_block_marks(now_ms)
	if not _pb_block_marks.has(key):
		return false
	var arr: Array = _pb_block_marks[key]
	if arr.is_empty():
		_pb_block_marks.erase(key)
		return false
	arr.pop_back()  # one mark -> one touch only; never carry over to a later touch/rally
	if arr.is_empty():
		_pb_block_marks.erase(key)
	return true

func _mark_touch_block(rec: Dictionary) -> void:
	rec["block"] = true
	var tref = rec.get("_offline_ref")
	if tref is Dictionary:
		tref["block"] = true

func _register_pb_block_success(team: int, slot: int, now_ms: int) -> void:
	# A perfect-block +1 is authoritative evidence of a block touch even when ball.state/hit_times lag (0.73.2 mobile).
	var key := _key(team, slot)
	_pb_purge_block_marks(now_ms)
	# Timing A: touch already appended, +1 arrives after it (clip: observe then perfect_block_event in same frame).
	if not _touches.is_empty():
		var idx := -1
		for i in range(_touches.size() - 1, -1, -1):
			var tr: Dictionary = _touches[i]
			if str(tr.get("key", "")) == key:
				idx = i
				break
		if idx >= 0:
			var tc: Dictionary = _touches[idx]
			var dt := now_ms - int(tc.get("frame", 0))
			if dt >= 0 and dt <= PB_BLOCK_MARK_TTL_MS and not bool(tc.get("is_serve", false)):
				_mark_touch_block(tc)
				if idx == _touches.size() - 1 and _pending_block.is_empty() and idx >= 1:
					var prev: Dictionary = _touches[idx - 1]
					if bool(prev.get("is_attack", false)) and int(prev.get("team", 0)) != team:
						_pending_block = {"attack": prev, "block": tc}
				return
	# Timing B: +1 arrives before the touch snapshot; queue a one-shot mark for _append_touch to consume.
	if not _pb_block_marks.has(key):
		_pb_block_marks[key] = []
	_pb_block_marks[key].append({"ms": now_ms, "frame": offline_frame})

func _append_touch(snap: Dictionary, now: int, emit: bool, actor: Dictionary, b: Dictionary) -> void:
	if actor.is_empty():
		return
	var team := int(actor["team"])
	var key := _key(team, int(actor["slot"]))
	var shooter_key := _ball_key(b.get("shooter", []))
	var is_serve := bool(b.get("is_service", false)) and key == _ball_key(b.get("servicer", []))
	var is_attack := (not is_serve) and shooter_key == key
	var pb_marked := _consume_pb_block_mark(key, now)
	var rec := {"actor": actor, "team": team, "slot": int(actor["slot"]), "key": key, "is_attack": is_attack, "is_serve": is_serve, "frame": now, "block": pb_marked or (int(b.get("state", -1)) == 1) or int(b.get("hit_times", -1)) == 0}
	# previous touch marking
	if _touches.size() > 0:
		var prev: Dictionary = _touches[_touches.size() - 1]
		if not bool(prev.get("is_serve", false)) and shooter_key == str(prev.get("key", "")):
			_mark_touch_attack(prev)
	# Block-touch detection: opponent touches after an attack and the touch is a block touch (state==1 or hit_times==0).
	# Only establish a pending block if none is pending; a block touch classified as attack must not overwrite it.
	if _touches.size() > 0 and _pending_block.is_empty():
		var prev2: Dictionary = _touches[_touches.size() - 1]
		if bool(prev2.get("is_attack", false)) and int(prev2.get("team", 0)) != team:
			if bool(rec.get("block", false)):
				_pending_block = {"attack": prev2, "block": rec}
	_touches.append(rec)
	_offline_add_touch(rec, b, snap)
	var poss: Array = _poss_touches.get(team, [])
	if poss.is_empty():
		poss = []
	if int(_poss_touches.get(team, []).size()) > 0 and _touches.size() > 1 and int(_touches[_touches.size() - 2].get("team", 0)) != team:
		poss = []
	poss.append(rec)
	_poss_touches[team] = poss
	# E04: team's second touch in possession after a first reception/defend
	if not _process_used and poss.size() == 2 and emit:
		var first: Dictionary = poss[0]
		if not bool(first.get("is_serve", false)) and not bool(first.get("is_attack", false)):
			var ctx4 := _base_ctx(snap, team, {"接球人名": first["actor"]})
			if _event_allowed("E04", 3):
				var tone4 := _tone_for("E04")
				var text4 := _render_event("E04", ctx4, tone4)
				if text4 != "":
					_process_used = true
					_deliver_event("rally", "E04", ctx4, 3, tone4, text4, now)
	# First touch after a block touch (if any): blocker's own team -> E22 (protected/continued on blocker side);
	# attacking team -> E08 (ball came back to attacker side). Each rally emits at most one of these.
	if not _pending_block.is_empty():
		var blk: Dictionary = _pending_block.get("block", {})
		if _touches.size() >= 2 and is_same(_touches[_touches.size() - 2], blk):
			var block_followup_done := _block_event_fired
			_block_event_fired = true
			var atk_rec: Dictionary = _pending_block.get("attack", {})
			_pending_block = {}
			if block_followup_done:
				pass
			elif team == int(blk.get("team", 0)):
				if emit and _event_allowed("E22", 2):
					var ctx22 := _base_ctx(snap, team, {"拦网人名": blk["actor"], "接球人名": actor, "球员名": actor})
					_ctx_scores(snap, ctx22, team)
					ctx22["force_ai_prefix"] = false
					var tone22 := _tone_for("E22")
					var text22 := _render_event("E22", ctx22, tone22)
					if text22 != "":
						_deliver_event("rally", "E22", ctx22, 2, tone22, text22, now)
			else:
				if emit and _event_allowed("E08", 2):
					var ctx8 := _base_ctx(snap, int(atk_rec.get("team", team)), {"攻手名": atk_rec["actor"], "拦网人名": blk["actor"]})
					ctx8["force_ai_prefix"] = true
					var tone8 := _tone_for("E08")
					var text8 := _render_event("E08", ctx8, tone8)
					if text8 != "":
						_deliver_event("rally", "E08", ctx8, 2, tone8, text8, now)
	# E06 check after marking attack
	_check_e06(snap, now, emit)

func _check_e06(snap: Dictionary, now: int, emit: bool) -> void:
	if _process_used or not emit or _touches.is_empty():
		return
	var last: Dictionary = _touches[_touches.size() - 1]
	if not bool(last.get("is_attack", false)):
		return
	var team := int(last.get("team", 0))
	var poss: Array = _poss_touches.get(team, [])
	if poss.size() < 3:
		return
	var third: Dictionary = poss[poss.size() - 1]
	if str(third.get("key", "")) != str(last.get("key", "")):
		return
	var second: Dictionary = poss[1]
	if _event_allowed("E06", 3):
		var ctx6 := _base_ctx(snap, team, {"二传名": second["actor"], "攻手名": third["actor"]})
		var tone6 := _tone_for("E06")
		var text6 := _render_event("E06", ctx6, tone6)
		if text6 != "":
			_process_used = true
			_deliver_event("rally", "E06", ctx6, 3, tone6, text6, now)

func _ingest_ball(snap: Dictionary, now: int, emit: bool) -> void:
	var b: Dictionary = snap.get("ball", {})
	if b.is_empty():
		return
	var cur_key := _ball_key(b.get("atker", []))
	if cur_key != "" and cur_key != _prev_atker_key:
		var actor := _actor_from_key(snap, cur_key)
		var is_serve := bool(b.get("is_service", false)) and cur_key == _ball_key(b.get("servicer", []))
		if is_serve or _prev_atker_key == "" or not _rally_fresh:
			if is_serve:
				_start_rally(snap, now, emit, actor, true)
				_prev_atker_key = cur_key
				return
		if _rally_fresh:
			_append_touch(snap, now, emit, actor, b)
		_prev_atker_key = cur_key
	# Mark last touch as attack if shooter matches it (may be set after atker change).
	if _rally_fresh and not _touches.is_empty():
		var lk := _ball_key(b.get("shooter", []))
		if lk != "" and lk == str(_touches[_touches.size() - 1].get("key", "")) and not bool(_touches[_touches.size() - 1].get("is_serve", false)):
			_mark_touch_attack(_touches[_touches.size() - 1])
			_check_e06(snap, now, emit)

func _roster_events(snap: Dictionary) -> Array:
	var events: Array = []
	if not get_cfg_bool("show_roster_change", false):
		return events
	var players: Dictionary = snap.get("players", {})
	for tid in [1, 2]:
		var tp = players.get(tid, players.get(str(tid), {}))
		if not (tp is Dictionary):
			continue
		for slot in tp:
			var s := int(slot)
			var info = tp[slot]
			if not (info is Dictionary):
				continue
			var k := _key(tid, s)
			var sig := "%d|%s|%s" % [int(info.get("state", 0)), str(info.get("name", "")), str(info.get("hero", ""))]
			if _prev_roster.has(k) and str(_prev_roster[k]) != sig:
				var a := _make_actor(tid, s, info)
				var ctx := _base_ctx(snap, tid, {"上场球员名": a})
				events.append({"event": "E20", "ctx": ctx})
			_prev_roster[k] = sig
	return events

func _emit_single(event_id: String, ctx: Dictionary, now: int, emit: bool) -> void:
	if not emit:
		return
	var meta: Dictionary = EV_META.get(event_id, {"prio": 3, "dur": 3.0})
	var prio := int(meta.get("prio", 3))
	if not _event_allowed(event_id, prio):
		return
	var tone := _tone_for(event_id)
	var text := _render_event(event_id, ctx, tone)
	if text == "":
		return
	_deliver_event("rally", event_id, ctx, prio, tone, text, now)

func _block_outcome_type(win_team: int) -> String:
	# Dead ball with no touch after a block touch, won by the attacking side:
	# ball out of bounds -> block_out (E21); in-bounds on the blocker's own court -> block_fail_own (E23).
	if _pending_block.is_empty() or _touches.is_empty():
		return ""
	var blk: Dictionary = _pending_block.get("block", {})
	if blk.is_empty() or not is_same(_touches[_touches.size() - 1], blk):
		return ""
	var blk_team := int(blk.get("team", 0))
	if blk_team == 0 or win_team == blk_team:
		return ""
	if int(_pending_block.get("attack", {}).get("team", 0)) != win_team:
		return ""
	return "block_fail_own" if _pending_fall_in else "block_out"

func _block_winner_candidate(win_team: int, snap: Dictionary) -> Dictionary:
	var outcome := _block_outcome_type(win_team)
	if outcome == "":
		return {}
	var blk: Dictionary = _pending_block.get("block", {})
	var blk_actor = blk.get("actor", {})
	if not (blk_actor is Dictionary) or blk_actor.is_empty():
		return {}
	# Last attack of the scoring side in this rally (only this one; if it has no actor, give up instead of falling back).
	var atk_actor: Dictionary = {}
	for i in range(_touches.size() - 1, -1, -1):
		var t: Dictionary = _touches[i]
		if int(t.get("team", 0)) == win_team and bool(t.get("is_attack", false)):
			var a = t.get("actor", {})
			if a is Dictionary and not a.is_empty():
				atk_actor = a
			break
	if atk_actor.is_empty():
		return {}
	var ctx := _base_ctx(snap, win_team, {"攻手名": atk_actor, "球员名": atk_actor, "拦网人名": blk_actor})
	_ctx_scores(snap, ctx, win_team)
	ctx["force_ai_prefix"] = true
	return {"event": ("E21" if outcome == "block_out" else "E23"), "ctx": ctx, "priority": 1, "rank": 6.5}

func _handle_point(win_team: int, snap: Dictionary, now: int, emit: bool) -> void:
	_point_counter += 1
	var loser := 3 - win_team
	var teams: Dictionary = snap.get("teams", {})
	var wm = teams.get(win_team, teams.get(str(win_team), {}))
	var lm = teams.get(loser, teams.get(str(loser), {}))
	var after_w := int(wm.get("score", 0)) if wm is Dictionary else 0
	var after_l := int(lm.get("score", 0)) if lm is Dictionary else 0
	var before_w := int(_prev_teams.get(win_team, {}).get("score", 0))
	var before_l := int(_prev_teams.get(loser, {}).get("score", 0))
	# streak
	if _streak_team == win_team:
		_streak_count += 1
	else:
		_streak_team = win_team
		_streak_count = 1
	var was_trailing := before_w < before_l
	var took_lead := after_w > after_l
	var is_tie_after := after_w == after_l
	var last_leader := _last_non_tied_leader
	# update last non-tied leader for future points
	var next_last_leader := last_leader
	if not is_tie_after:
		next_last_leader = win_team if after_w > after_l else loser
	# pending counters (attributes)
	var inc: Dictionary = _pending_inc.get(win_team, {})
	var ace_n := int(inc.get("ace", 0))
	var block_n := int(inc.get("block", 0))
	var shoot_n := int(inc.get("shoot", 0))
	var ace_attr: Array = _pending_attr[win_team]["ace"]
	var block_attr: Array = _pending_attr[win_team]["block"]
	var shoot_attr: Array = _pending_attr[win_team]["shoot"]
	var cands: Array = []
	var block_outcome := ""
	# E21/E23 first: dead ball won by attacking side with the last touch being the losing side's block touch.
	# This is decided before E07/E09/GEN so shootScore/bookkeeping (0.73.2 mobile "block-out" recorded as shoot) cannot hide it.
	var cand_blk: Dictionary = {}
	if block_n == 0:
		cand_blk = _block_winner_candidate(win_team, snap)
		if not cand_blk.is_empty():
			block_outcome = "block_out" if str(cand_blk.get("event", "")) == "E21" else "block_fail_own"
	# --- score event candidate ---
	if ace_n > 0:
		var srv_actor: Dictionary = ace_attr[ace_attr.size() - 1] if ace_attr.size() > 0 else {}
		# E05: receiving side had a single non-attack first touch and failed to make a second touch
		var e05_done := false
		if _rally_fresh and srv_actor.size() > 0:
			var serve_rec: Dictionary = _touches[0] if _touches.size() > 0 else {}
			var rec_touches: Array = []
			for t in _touches:
				if int(t.get("team", 0)) == loser and not bool(t.get("is_serve", false)):
					rec_touches.append(t)
			if bool(serve_rec.get("is_serve", false)) and int(serve_rec.get("team", 0)) == win_team and rec_touches.size() == 1 and not bool(rec_touches[0].get("is_attack", false)):
				e05_done = true
				var ctx5 := _base_ctx(snap, loser, {"接球人名": rec_touches[0]["actor"]})
				_ctx_scores(snap, ctx5, loser)
				cands.append({"event": "E05", "ctx": ctx5, "priority": 1, "rank": 8})
		if not e05_done:
			var ctx2 := _base_ctx(snap, win_team, {"发球人名": srv_actor})
			_ctx_scores(snap, ctx2, win_team)
			cands.append({"event": "E02", "ctx": ctx2, "priority": 1, "rank": 8})
	elif block_n > 0:
		var blk_actor: Dictionary = block_attr[block_attr.size() - 1] if block_attr.size() > 0 else {}
		var actors10 := {}
		if blk_actor.size() > 0:
			actors10["拦网人名"] = blk_actor
		# find last attack by loser in rally for "对方攻手名"
		for i in range(_touches.size() - 1, -1, -1):
			var t: Dictionary = _touches[i]
			if int(t.get("team", 0)) == loser and bool(t.get("is_attack", false)):
				actors10["对方攻手名"] = t["actor"]
				break
		if actors10.is_empty():
			# no blocker attr? nothing safe; skip
			pass
		else:
			var ctx10 := _base_ctx(snap, win_team, actors10)
			_ctx_scores(snap, ctx10, win_team)
			ctx10["force_ai_prefix"] = true
			ctx10["stats"] = {"本场拦网得分": int(blk_actor.get("block", 0)), "本场得分": int(blk_actor.get("block", 0)) + int(blk_actor.get("shoot", 0)) + int(blk_actor.get("ace", 0))}
			cands.append({"event": "E10", "ctx": ctx10, "priority": 1, "rank": 7})
	elif shoot_n > 0 and cand_blk.is_empty():
		var sh_actor: Dictionary = shoot_attr[shoot_attr.size() - 1] if shoot_attr.size() > 0 else {}
		if sh_actor.size() > 0:
			var ctx7 := _base_ctx(snap, win_team, {"球员名": sh_actor})
			_ctx_scores(snap, ctx7, win_team)
			ctx7["stats"] = {"本场扣球得分": int(sh_actor.get("shoot", 0)), "本场得分": int(sh_actor.get("shoot", 0)) + int(sh_actor.get("block", 0)) + int(sh_actor.get("ace", 0))}
			ctx7["landing"] = _pending_landing if _pending_landing != "" else "对方半场"
			cands.append({"event": "E07", "ctx": ctx7, "priority": 2, "rank": 5})
	elif cand_blk.is_empty():
		# no scoring counter recorded for winner: classify serve error / attack error / generic
		var ctx_err := _base_ctx(snap, loser, {})
		var classified := false
		if _rally_fresh and _touches.size() == 1 and bool(_touches[0].get("is_serve", false)) and int(_touches[0].get("team", 0)) == loser:
			var ctx3 := _base_ctx(snap, loser, {"发球人名": _touches[0]["actor"]})
			_ctx_scores(snap, ctx3, loser)
			cands.append({"event": "E03", "ctx": ctx3, "priority": 2, "rank": 5})
			classified = true
		elif _rally_fresh and _touches.size() > 0:
			var last_t: Dictionary = _touches[_touches.size() - 1]
			if int(last_t.get("team", 0)) == loser and bool(last_t.get("is_attack", false)):
				var ctx9 := _base_ctx(snap, loser, {"球员名": last_t["actor"]})
				_ctx_scores(snap, ctx9, loser)
				ctx9["out_confirmed"] = not bool(_pending_fall_in)
				cands.append({"event": "E09", "ctx": ctx9, "priority": 2, "rank": 5})
				classified = true
		if not classified:
			cands.append({"event": "GEN", "ctx": _base_ctx(snap, win_team, {}), "priority": 2, "rank": 3})
	# Block touch was the last touch (no next touch) and attacking side won: E21 (out) / E23 (in-bounds on blocker court).
	# E10 already covers the case where the winning side is the blocking side; here only the attacking winner can match.
	if not cand_blk.is_empty():
		cands.append(cand_blk)
	# --- streak / tie / lead / set point / late key candidates ---
	if _streak_count >= 2:
		var ctx13 := _base_ctx(snap, win_team, {})
		_ctx_scores(snap, ctx13, win_team)
		ctx13["连续得分"] = str(_streak_count)
		cands.append({"event": "E13", "ctx": ctx13, "priority": (1 if _streak_count >= 3 else 2), "rank": 6})
	if is_tie_after and was_trailing:
		var actors14 := {}
		var sc_actor := _best_scoring_actor(win_team, ace_attr, block_attr, shoot_attr)
		if sc_actor.size() > 0:
			actors14["球员名"] = sc_actor
		var ctx14 := _base_ctx(snap, win_team, actors14)
		_ctx_scores(snap, ctx14, win_team)
		cands.append({"event": "E14", "ctx": ctx14, "priority": 1, "rank": 9})
	if took_lead and last_leader == loser and last_leader != 0:
		var ctx15 := _base_ctx(snap, win_team, {})
		_ctx_scores(snap, ctx15, win_team)
		cands.append({"event": "E15", "ctx": ctx15, "priority": 1, "rank": 10})
	var target := int(snap.get("target", 25))
	var set_point_team := 0
	if not (after_w >= target and after_w - after_l >= 2) and not (after_l >= target and after_l - after_w >= 2):
		if after_w >= target - 1 and after_w - after_l >= 1:
			set_point_team = win_team
		elif after_l >= target - 1 and after_l - after_w >= 1:
			set_point_team = loser
	if set_point_team != 0:
		var ctx16 := _base_ctx(snap, set_point_team, {})
		_ctx_scores(snap, ctx16, set_point_team)
		cands.append({"event": "E16", "ctx": ctx16, "priority": 0, "rank": 20})
	var max_score := maxi(after_w, after_l)
	var diff_after := absi(after_w - after_l)
	var has_high := false
	for cc in cands:
		if int(cc.get("priority", 9)) <= 1:
			has_high = true
			break
	if max_score >= target - 5 and diff_after <= 2 and not has_high and (_point_counter - _e17_last_point) >= 2:
		var ctx17 := _base_ctx(snap, win_team, {})
		_ctx_scores(snap, ctx17, win_team)
		cands.append({"event": "E17", "ctx": ctx17, "priority": 2, "rank": 8})
	# Update persistent trackers
	_streak_team = win_team
	_last_non_tied_leader = next_last_leader
	var offline_point_rec := {}
	if offline_capture:
		var kind := "other"
		if ace_n > 0:
			kind = "ace"
		elif block_n > 0:
			kind = "block"
		elif shoot_n > 0:
			kind = "shoot"
		var scorer := _best_scoring_actor(win_team, ace_attr, block_attr, shoot_attr)
		var t_start := clampi(offline_rally_touch_start, 0, offline_touch_events.size())
		var t_end := offline_touch_events.size()
		offline_point_rec = {
			"frame": offline_frame, "ms": now, "rally_id": offline_rally_id, "set_no": _set_index + 1,
			"win_team": win_team, "loser": loser,
			"score_before": {1: before_w if win_team == 1 else before_l, 2: before_l if win_team == 1 else before_w},
			"score_after": {1: after_w if win_team == 1 else after_l, 2: after_l if win_team == 1 else after_w},
			"totals_after": {1: int(_prev_teams.get(1, {}).get("total", 0)), 2: int(_prev_teams.get(2, {}).get("total", 0))},
			"kind": kind, "ace_n": ace_n, "block_n": block_n, "shoot_n": shoot_n,
			"scorer": scorer.duplicate(true), "touch_start": t_start, "touch_end": t_end,
			"streak": _streak_count, "target": target, "landing": _pending_landing,
			"fall_in": _pending_fall_in, "is_set_ending": false, "block_outcome": block_outcome,
		}
	# Clear pending counters/rally after building candidates
	for tid in [1, 2]:
		for cat in ["ace", "shoot", "block"]:
			_pending_inc[tid][cat] = 0
			_pending_attr[tid][cat] = []
	_clear_rally(true)
	# Show best main caption
	if emit and not cands.is_empty():
		_show_best_main(cands, snap, now, emit)
	if offline_capture:
		if not _offline_last_main_record.is_empty():
			offline_point_rec["main_event"] = str(_offline_last_main_record.get("event_id", ""))
			offline_point_rec["main_priority"] = int(_offline_last_main_record.get("priority", 2))
			offline_point_rec["main_text"] = str(_offline_last_main_record.get("text", ""))
			offline_point_rec["main_record_seq"] = int(_offline_last_main_record.get("seq", -1))
		offline_points.append(offline_point_rec)

func _best_scoring_actor(win_team: int, ace_attr: Array, block_attr: Array, shoot_attr: Array) -> Dictionary:
	if shoot_attr.size() > 0:
		return shoot_attr[shoot_attr.size() - 1]
	if block_attr.size() > 0:
		return block_attr[block_attr.size() - 1]
	if ace_attr.size() > 0:
		return ace_attr[ace_attr.size() - 1]
	return {}

func _show_best_main(cands: Array, snap: Dictionary, now: int, emit: bool) -> void:
	if not emit:
		return
	for _ci in range(cands.size()):
		cands[_ci]["_ord"] = _ci
	var sorted := cands.duplicate(true)
	sorted.sort_custom(func(a, b):
		if int(a.get("priority", 9)) != int(b.get("priority", 9)):
			return int(a.get("priority", 9)) < int(b.get("priority", 9))
		var ra := float(a.get("rank", 0.0)); var rb := float(b.get("rank", 0.0))
		if ra != rb:
			return ra > rb
		return int(a.get("_ord", 0)) < int(b.get("_ord", 0))
	)
	for c in sorted:
		var ev := str(c.get("event", ""))
		var prio := int(c.get("priority", 2))
		if not _event_allowed(ev, prio):
			continue
		var tone := _tone_for(ev)
		var ctx: Dictionary = c.get("ctx", {})
		var text := ""
		if ev == "GEN":
			text = _render_template(str(GENERIC.get(tone, "")), ctx)
		else:
			text = _render_event(ev, ctx, tone)
		if text == "":
			continue
		var cap := _make_caption(ev, ctx, prio, tone, text)
		if ev == "E17":
			_e17_last_point = _point_counter
		if offline_capture:
			var rec := _record_offline("main", ev, ctx, prio, tone, text, now, int(cap.get("duration_ms", 3000)))
			rec["is_main"] = true
			rec["landing"] = str(ctx.get("落点", ""))
			rec["out_confirmed"] = bool(ctx.get("out_confirmed", false))
			return
		_try_show(cap, now, true)
		return

func perfect_block_event(team: int, slot: int, success: bool, now_ms: int, allow_display: bool) -> Dictionary:
	# E11 = perfect-block TIMING touch (perfectBlock +1), NOT a block score/kill; E12 = failed timing attempt.
	_now = now_ms
	# A successful +1 is authoritative block-touch evidence even if ball.state/hit_times lag (0.73.2 mobile) or E11 is filtered.
	if success:
		_register_pb_block_success(team, slot, now_ms)
	if not allow_display or not _primed:
		return {}
	var snap: Dictionary = _last_snap
	if snap.is_empty():
		return {}
	_build_registry(snap)
	var actor := _actor_at(snap, team, slot)
	if actor.is_empty():
		return {}
	var ev := "E11" if success else "E12"
	var prio := 0 if success else 3
	if not _event_allowed(ev, prio):
		return {}
	var ctx := _base_ctx(snap, team, {"球员名": actor})
	_ctx_scores(snap, ctx, team)
	var tone := _tone_for(ev)
	var text := _render_event(ev, ctx, tone)
	if text == "":
		return {}
	var cap := _make_caption(ev, ctx, prio, tone, text)
	if offline_capture:
		var rec := _record_offline("perfect", ev, ctx, prio, tone, text, now_ms, int(cap.get("duration_ms", 3000)))
		rec["team"] = team
		rec["slot"] = slot
		rec["success"] = success
		return {}
	_try_show(cap, now_ms, false)
	return peek(now_ms)

func observe(snap: Dictionary, now_ms: int, allow_display: bool) -> Dictionary:
	if prof_on:
		var _tw := Time.get_ticks_usec()
		var _r := _observe_impl(snap, now_ms, allow_display)
		_pa("obs.total", _tw)
		return _r
	return _observe_impl(snap, now_ms, allow_display)

func _observe_impl(snap: Dictionary, now_ms: int, allow_display: bool) -> Dictionary:
	_now = now_ms
	if not bool(snap.get("active", false)):
		if _primed:
			reset()
		_current = {}
		_pending = {}
		return {}
	_last_snap = snap
	if not _primed:
		_prime_from(snap)
		return {}
	var _t1 := Time.get_ticks_usec(); _build_registry(snap); _pa("obs.build_registry", _t1)
	var teams: Dictionary = snap.get("teams", {})
	var cur_t1 = teams.get(1, teams.get("1", {}))
	var cur_t2 = teams.get(2, teams.get("2", {}))
	var s1 := int(cur_t1.get("score", 0)) if cur_t1 is Dictionary else 0
	var s2 := int(cur_t2.get("score", 0)) if cur_t2 is Dictionary else 0
	var tt1 := int(cur_t1.get("total", 0)) if cur_t1 is Dictionary else 0
	var tt2 := int(cur_t2.get("total", 0)) if cur_t2 is Dictionary else 0
	# fall position capture
	var b: Dictionary = snap.get("ball", {})
	if not b.is_empty():
		var falled := bool(b.get("is_falled", false))
		if falled and not _prev_falled:
			var pos: Array = b.get("pos", [0.0, 0.0])
			_pending_landing = _zone_from_x(float(pos[0]) if pos.size() > 0 else 0.0)
			_pending_fall_in = bool(b.get("is_in", true))
		_prev_falled = falled
	# counter diffs & roster diffs before updating prev
	_t1 = Time.get_ticks_usec(); _accumulate_counters(snap); _pa("obs.accumulate_counters", _t1)
	_t1 = Time.get_ticks_usec(); var roster_events: Array = _roster_events(snap) if get_cfg_bool("show_roster_change", false) else []; _pa("obs.roster_events", _t1)
	# ball / touches
	_t1 = Time.get_ticks_usec(); _ingest_ball(snap, now_ms, allow_display); _pa("obs.ingest_ball", _t1)
	# set end detection
	var prev_t1_total := int(_prev_teams.get(1, {}).get("total", 0))
	var prev_t2_total := int(_prev_teams.get(2, {}).get("total", 0))
	var set_end_team := 0
	if tt1 > prev_t1_total or tt2 > prev_t2_total:
		set_end_team = 1 if tt1 > prev_t1_total else 2
	if set_end_team != 0:
		var winner := set_end_team
		var loser := 3 - winner
		var prev_w := int(_prev_teams.get(winner, {}).get("score", 0))
		var prev_l := int(_prev_teams.get(loser, {}).get("score", 0))
		var final_w := prev_w + 1
		var final_l := prev_l
		var ctx18 := _base_ctx(snap, winner, {})
		ctx18["score_main"] = final_w
		ctx18["score_other"] = final_l
		var final_s1 := final_w if winner == 1 else final_l
		var final_s2 := final_l if winner == 1 else final_w
		ctx18["total_main"] = tt1 if winner == 1 else tt2
		ctx18["total_other"] = tt2 if winner == 1 else tt1
		ctx18["比分"] = _score_text(snap, final_s1, final_s2)
		ctx18["局分"] = _score_text(snap, tt1, tt2)
		ctx18["分差"] = str(absi(final_w - final_l))
		if offline_capture:
			var tone18o := _tone_for("E18")
			var text18o := _render_event("E18", ctx18, tone18o)
			if text18o != "":
				_record_offline("main", "E18", ctx18, 0, tone18o, text18o, now_ms, _dur_for("E18"))
			var inc18: Dictionary = _pending_inc.get(winner, {})
			var ace18 := int(inc18.get("ace", 0))
			var block18 := int(inc18.get("block", 0))
			var shoot18 := int(inc18.get("shoot", 0))
			var kind18 := "other"
			if ace18 > 0:
				kind18 = "ace"
			elif block18 > 0:
				kind18 = "block"
			elif shoot18 > 0:
				kind18 = "shoot"
			var scorer18 := _best_scoring_actor(winner, _pending_attr[winner]["ace"], _pending_attr[winner]["block"], _pending_attr[winner]["shoot"])
			var t_start18 := clampi(offline_rally_touch_start, 0, offline_touch_events.size())
			var t_end18 := offline_touch_events.size()
			var point18 := {
				"frame": offline_frame, "ms": now_ms, "rally_id": offline_rally_id, "set_no": _set_index + 1,
				"win_team": winner, "loser": loser,
				"score_before": {1: prev_w if winner == 1 else prev_l, 2: prev_l if winner == 1 else prev_w},
				"score_after": {1: final_s1, 2: final_s2},
				"totals_after": {1: tt1, 2: tt2},
				"kind": kind18, "ace_n": ace18, "block_n": block18, "shoot_n": shoot18,
				"scorer": scorer18.duplicate(true), "touch_start": t_start18, "touch_end": t_end18,
				"streak": _streak_count, "target": int(snap.get("target", 25)),
				"landing": _pending_landing, "fall_in": _pending_fall_in, "is_set_ending": true,
				"block_outcome": _block_outcome_type(winner),
				"main_event": "E18", "main_priority": 0, "main_text": text18o,
			}
			offline_points.append(point18)
			offline_set_ends.append({
				"frame": offline_frame, "ms": now_ms, "set_no": _set_index + 1, "winner": winner,
				"final_w": final_w, "final_l": final_l, "final_s1": final_s1, "final_s2": final_s2,
				"totals_after": {1: tt1, 2: tt2}, "source": "total_increment",
			})
		elif allow_display and _event_allowed("E18", 0):
			var tone18 := _tone_for("E18")
			var text18 := _render_event("E18", ctx18, tone18)
			if text18 != "":
				_try_show(_make_caption("E18", ctx18, 0, tone18, text18), now_ms, true)
		elif allow_display:
			# even if E18 filtered, try best point event? set end always E18 P0 allowed
			pass
		_after_set_end()
		var _tup := Time.get_ticks_usec(); _update_prev(snap); _pa("obs.update_prev", _tup)
		_prev_atker_key = _ball_key(b.get("atker", []))
		if offline_capture:
			return {}
		return tick(now_ms, allow_display)
	# normal score changes
	var prev_s1 := int(_prev_teams.get(1, {}).get("score", 0))
	var prev_s2 := int(_prev_teams.get(2, {}).get("score", 0))
	if s1 > prev_s1 or s2 > prev_s2:
		var win_team := 1 if s1 > prev_s1 else 2
		# process one point at a time; if multiple delta, just once (rare)
		_handle_point(win_team, snap, now_ms, allow_display)
		var _tup2 := Time.get_ticks_usec(); _update_prev(snap); _pa("obs.update_prev", _tup2)
		_prev_atker_key = _ball_key(b.get("atker", []))
		# roster events after point? emit now if enabled
		_emit_roster(roster_events, now_ms, allow_display)
		return tick(now_ms, allow_display)
	# roster events only frame
	_emit_roster(roster_events, now_ms, allow_display)
	var _tup3 := Time.get_ticks_usec(); _update_prev(snap); _pa("obs.update_prev", _tup3)
	_prev_atker_key = _ball_key(b.get("atker", []))
	return tick(now_ms, allow_display)

func _emit_roster(roster_events: Array, now: int, emit: bool) -> void:
	if not emit:
		return
	for re in roster_events:
		_emit_single(str(re.get("event", "E20")), re.get("ctx", {}), now, emit)

func _after_set_end() -> void:
	_set_index += 1
	_streak_team = 0
	_streak_count = 0
	_last_non_tied_leader = 0
	_e17_last_point = -99
	_serve_emitted = false
	_clear_rally(true)
