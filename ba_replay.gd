extends RefCounted
## BetterAnalysis offline replay analyzer (pure, thread-safe).
## Reuses ba_engine.gd offline capture (events/naming/tone templates) and computes report facts.
## Reads a .bin meta/packets directly or accepts pre-loaded ones; never touches Game state.

const SCHEMA := "ba_replay_analysis/1"
const ANALYZER_VERSION := "0.4.0"
const ROLE_CN := {1: "二传", 2: "副攻", 3: "主攻"}
const ROLE_MIX_KEY := {1: "SecondAtker", 2: "SubAtker", 3: "MainAtker"}
const ATK_TYPES := {1: "Normal", 2: "Kill", 3: "HighPass", 4: "HighUnPass"}
const BALL_KEYS := ["pos", "vel", "hitTimes", "isFalled", "isService", "isServing", "atker", "servicer", "shooter", "disable"]
const PLAYER_KEYS := ["pos", "vel", "isHit", "isDefend", "stValue", "aceScore", "shootScore", "blockScore", "name", "seat"]
const ATK_REAL := {"Normal": true, "Kill": true, "CustomAngle": true, "Unknown": true}

var engine_script: GDScript
var T: Dictionary
var SAFE: Dictionary
var GENERIC: Dictionary

func _init(es: GDScript, t: Dictionary, s: Dictionary, g: Dictionary) -> void:
	engine_script = es
	T = t
	SAFE = s
	GENERIC = g

func _now_ms(frame: int, first_frame: int) -> int:
	return int(round(float(frame - first_frame) * 1000.0 / 60.0))

func _version_ge(a: String, b: String) -> bool:
	var pa := a.split(".")
	var pb := b.split(".")
	for i in range(maxi(pa.size(), pb.size())):
		var va := int(pa[i]) if i < pa.size() and (pa[i] as String).is_valid_int() else 0
		var vb := int(pb[i]) if i < pb.size() and (pb[i] as String).is_valid_int() else 0
		if va > vb: return true
		if va < vb: return false
	return true

func _sha256_file(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var hc := HashingContext.new()
	hc.start(HashingContext.HASH_SHA256)
	while not f.eof_reached():
		var buf := f.get_buffer(1048576)
		if buf.size() > 0:
			hc.update(buf)
	f.close()
	return hc.finish().hex_encode()

func analyze_file(path: String, engine_cfg: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var t0 := Time.get_ticks_msec()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {"ok": false, "code": "open_failed", "message": "无法打开回放文件（错误码 %d）" % FileAccess.get_open_error(), "file": path, "file_name": path.get_file()}
	var meta = f.get_var()
	var t1 := Time.get_ticks_msec()
	var packets = f.get_var()
	var t2 := Time.get_ticks_msec()
	f.close()
	var info := FileAccess.open(path, FileAccess.READ)
	var file_size := 0
	if info != null:
		file_size = info.get_length()
		info.close()
	var sha := _sha256_file(path)
	var res := analyze_data(meta, packets, engine_cfg, opts)
	res["file"] = path
	res["file_name"] = path.get_file()
	res["size_bytes"] = file_size
	res["sha256"] = sha
	res["timing"] = {"load_meta_ms": t1 - t0, "load_packets_ms": t2 - t1, "total_ms": Time.get_ticks_msec() - t0}
	return res

func analyze_data(meta, packets, engine_cfg: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var t0 := Time.get_ticks_msec()
	if not (meta is Dictionary) or not (packets is Array) or packets.is_empty():
		return {"ok": false, "code": "bad_container", "message": "回放格式不正确或为空（需要 meta 字典 + packets 数组）"}
	if not (meta.get("heroes", null) is Dictionary) or (meta.get("heroes", {}) as Dictionary).is_empty():
		return {"ok": false, "code": "no_heroes", "message": "回放缺少球员信息（heroes 为空），无法重建双方阵容"}
	var warnings: Array = []
	# ---- validate & prepare meta ----
	var heroes_meta := {1: {}, 2: {}}
	var hero_team_state := {1: {}, 2: {}}  # optional fallback initial state/name from meta
	var heroes_raw: Dictionary = meta.get("heroes", {})
	for hk in heroes_raw:
		var h = heroes_raw[hk]
		if not (h is Dictionary):
			continue
		var tid := int(h.get("team", -1))
		var idx := int(h.get("index", -1))
		var hki := 0
		if hk is int or hk is float:
			hki = int(hk)
		elif hk is String and (hk as String).is_valid_int():
			hki = int(hk)
		if hki > 0:
			if tid <= 0:
				tid = hki / 1000
			if idx <= 0:
				idx = hki % 1000
		if (tid != 1 and tid != 2) or idx < 1 or idx > 3:
			continue
		heroes_meta[tid][idx] = str(h.get("id", ""))
		var st_str := str(h.get("state", "ai")).to_lower()
		var seat0 := 0
		if st_str == "player":
			seat0 = 1
		elif st_str == "empty":
			seat0 = 2
		var nm0 := str(h.get("display_name", "")) if seat0 == 1 else ""
		if nm0 == "AI":
			nm0 = ""
		hero_team_state[tid][idx] = {"seat": seat0, "name": nm0}
	var first_frame := 2147483647
	var last_frame := -1
	var total_packets: int = packets.size()
	for pk0 in packets:
		if pk0 is Dictionary:
			var pf := int(pk0.get("f", 0))
			if pf < first_frame: first_frame = pf
			if pf > last_frame: last_frame = pf
	if last_frame < 0:
		return {"ok": false, "code": "no_packets", "message": "回放没有有效数据包"}
	var target := int(meta.get("singal_target_score", 25))
	if target <= 0 or target > 99:
		target = 25
	var version := str(meta.get("version", ""))
	# Optional replay-attached match settings (not written by stock ReplayRecorder 0.73.x; accepted if a future
	# recorder or a test fixture attaches them to meta or emits a match_settings packet). Never read live Game state.
	var replay_match_settings := {}
	_merge_match_settings(replay_match_settings, meta.get("match_settings", null), "meta.match_settings")
	if meta.has("no_parry_zone_percent"):
		_merge_match_settings(replay_match_settings, {"no_parry_zone_percent": meta.get("no_parry_zone_percent"), "court_size_factor": meta.get("court_size_factor", replay_match_settings.get("court_size_factor", 1.0))}, "meta.no_parry_zone_percent")
	# ---- state ----
	var pstate := {1: {}, 2: {}}
	for tid in [1, 2]:
		for idx in [1, 2, 3]:
			var init0: Dictionary = hero_team_state.get(tid, {}).get(idx, {})
			pstate[tid][idx] = {
				"name": str(init0.get("name", "")), "seat": int(init0.get("seat", 0)),
				"shootScore": 0, "blockScore": 0, "aceScore": 0,
			}
	var bstate := {"pos": [0.0, 0.0], "vel": [0.0, 0.0], "hitTimes": 0, "isFalled": 0, "isService": false, "isServing": false, "atker": null, "servicer": null, "shooter": null}
	var scores := {1: [0, 0], 2: [0, 0]}
	var score_known := false
	var score_events: Array = []
	var set_ended_raw: Array = []
	var actions: Array = []
	var pb_events: Array = []
	var pb_seen := {}
	var speed_samples: Array = []
	# ---- engine ----
	var eng = engine_script.new(T, SAFE, GENERIC)
	var ecfg: Dictionary = engine_cfg.duplicate(true)
	ecfg["frequency_tier"] = "many"
	eng.set_config(ecfg)
	eng.offline_capture = true
	eng.offline_frame = first_frame
	eng.offline_pkt_idx = 0
	var primed := false
	var feed_frames := 0
	var ball_packets := 0
	var game_packets := 0
	var team_packets := 0
	var frame_pb_last := {}
	var i := 0
	while i < total_packets:
		var pk = packets[i]
		if not (pk is Dictionary):
			i += 1
			continue
		var fr := int(pk.get("f", 0))
		var score_changed_this_frame := false
		var set_ended_this_frame := false
		var frame_relevant := false
		frame_pb_last = {}
		while i < total_packets and packets[i] is Dictionary and int((packets[i] as Dictionary).get("f", 0)) == fr:
			var pk2: Dictionary = packets[i]
			var d = pk2.get("d", {})
			if d is Dictionary:
				var dtype := str(d.get("type", ""))
				if dtype == "match_settings" or d.has("no_parry_zone_percent"):
					_merge_match_settings(replay_match_settings, d.get("settings", d), "packet.match_settings")
				elif d.get("room_attributes") is Dictionary and (d.get("room_attributes") as Dictionary).has("match_settings"):
					_merge_match_settings(replay_match_settings, d["room_attributes"]["match_settings"], "packet.room_attributes")
			var data = d.get("data", {}) if d is Dictionary else {}
			if data is Dictionary:
				if data.get("match_settings") is Dictionary:
					_merge_match_settings(replay_match_settings, data["match_settings"], "packet.data.match_settings")
				if data.has("ball") and data["ball"] is Dictionary:
					ball_packets += 1
					var bd: Dictionary = data["ball"]
					for k in BALL_KEYS:
						if bd.has(k):
							if k != "pos" and k != "vel":
								var oldv = bstate.get(k)
								var newv = bd[k]
								if typeof(oldv) != typeof(newv):
									frame_relevant = true
								elif oldv is Array or oldv is Dictionary or newv is Array or newv is Dictionary:
									if str(oldv) != str(newv):
										frame_relevant = true
								elif oldv != newv:
									frame_relevant = true
							bstate[k] = bd[k]
					var bspeed := Vector2(float(bstate["vel"][0]) if bstate.get("vel") is Array and bstate["vel"].size() > 0 else 0.0, float(bstate["vel"][1]) if bstate.get("vel") is Array and bstate["vel"].size() > 1 else 0.0).length()
					speed_samples.append([fr, snappedf(bspeed, 0.1)])
				if data.has("team") and data["team"] is Dictionary:
					team_packets += 1
					var tm: Dictionary = data["team"]
					for tidk in tm:
						var tid := int(tidk)
						if not pstate.has(tid) or not (tm[tidk] is Dictionary):
							continue
						for idxk in tm[tidk]:
							var idx := int(idxk)
							if not pstate[tid].has(idx):
								continue
							var info = tm[tidk][idxk]
							if not (info is Dictionary):
								continue
							var ps: Dictionary = pstate[tid][idx]
							for k in PLAYER_KEYS:
								if info.has(k) and k != "atk" and k != "dig":
									if k == "name" or k == "seat":
										if ps.get(k) != info[k]:
											frame_relevant = true
									elif k == "shootScore" or k == "blockScore" or k == "aceScore":
										if int(ps.get(k, 0)) != int(info[k]):
											frame_relevant = true
									ps[k] = info[k]
							if info.has("atk"):
								actions.append(_parse_action(fr, i + 1, tid, idx, ps, "atk", info["atk"]))
							if info.has("dig"):
								actions.append(_parse_action(fr, i + 1, tid, idx, ps, "dig", info["dig"]))
							if info.has("perfectBlock"):
								var pv := int(info["perfectBlock"])
								if pv != 0:
									frame_pb_last["%d:%d" % [tid, idx]] = {"frame": fr, "pkt_idx": i + 1, "team": tid, "slot": idx, "value": pv}
									pb_events.append({"frame": fr, "pkt_idx": i + 1, "team": tid, "slot": idx, "value": pv})
				if data.has("Game") and data["Game"] is Dictionary:
					game_packets += 1
					var gd: Dictionary = data["Game"]
					if gd.has("score") and gd["score"] is Dictionary:
						var sc: Dictionary = gd["score"]
						for tidk in sc:
							var tid := int(tidk)
							var arr = sc[tidk]
							if scores.has(tid) and arr is Array and arr.size() >= 2:
								var nv := [int(arr[0]), int(arr[1])]
								if not score_known or scores[tid][0] != nv[0] or scores[tid][1] != nv[1]:
									score_changed_this_frame = true
									frame_relevant = true
								scores[tid] = nv
						score_known = true
					if gd.has("setEnded"):
						set_ended_this_frame = true
						frame_relevant = true
			i += 1
		# frame end
		if score_changed_this_frame and score_known:
			score_events.append({"frame": fr, "ms": _now_ms(fr, first_frame), "pkt_idx": i, "s1": int(scores[1][0]), "s1b": int(scores[1][1]), "s2": int(scores[2][0]), "s2b": int(scores[2][1])})
		if set_ended_this_frame:
			set_ended_raw.append({"frame": fr, "ms": _now_ms(fr, first_frame), "pkt_idx": i, "s1": int(scores[1][0]), "s1b": int(scores[1][1]), "s2": int(scores[2][0]), "s2b": int(scores[2][1])})
		if not score_known:
			continue
		var ms := _now_ms(fr, first_frame)
		var bspeed2 := Vector2(float(bstate["vel"][0]) if bstate.get("vel") is Array and bstate["vel"].size() > 0 else 0.0, float(bstate["vel"][1]) if bstate.get("vel") is Array and bstate["vel"].size() > 1 else 0.0).length()
		if frame_relevant or not primed:
			if not primed:
				var pre := _make_snapshot(pstate, bstate, scores, heroes_meta, target, true)
				eng.offline_frame = fr
				eng.offline_pkt_idx = i
				eng.observe(pre, ms, true)
				primed = true
			var snap := _make_snapshot(pstate, bstate, scores, heroes_meta, target, false)
			eng.offline_frame = fr
			eng.offline_pkt_idx = i
			eng.observe(snap, ms, true)
			feed_frames += 1
		if primed and not frame_pb_last.is_empty():
			for k2 in frame_pb_last:
				var pe: Dictionary = frame_pb_last[k2]
				eng.offline_frame = fr
				eng.offline_pkt_idx = i
				eng.perfect_block_event(int(pe["team"]), int(pe["slot"]), int(pe["value"]) > 0, ms, true)
	# ---- basic health checks ----
	var has_human := false
	for tid in [1, 2]:
		for idx in [1, 2, 3]:
			if int(pstate[tid][idx].get("seat", 0)) == 1 and str(pstate[tid][idx].get("name", "")).strip_edges() != "":
				has_human = true
	var no_score_data := score_events.is_empty()
	var no_ball_data := ball_packets == 0 and game_packets > 0
	if no_score_data or (game_packets == 0 and ball_packets == 0):
		return {
			"ok": false, "code": "no_match_data", "message": "回放里没有可用的球/比分数据（可能为托管房非权威房主只录到 team 包的坏文件，或空壳残片）",
			"file_name": str(meta.get("recorded_at", "")), "meta": _summarize_meta(meta, first_frame, last_frame, total_packets, target),
			"warnings": ["无 Game.score / 无有效球数据，无法重建比赛"], "packets": total_packets,
		}
	# ---- roster segments from meta fallback + packet updates ----
	var roster := _build_roster(meta, heroes_meta, hero_team_state, packets, first_frame, last_frame, pstate, target)
	var segments: Array = roster["segments"]
	var humans: Array = roster["humans"]
	var parry_rule := _build_parry_rule(version, replay_match_settings)
	# ---- post-process touches ----
	var touches_raw: Array = eng.offline_touch_events
	var touches: Array = []
	for tr in touches_raw:
		touches.append(tr)
	# build per-touch annotations
	var seg_idx := {}
	for sg in segments:
		seg_idx[str(sg["segment_id"])] = sg
	for t in range(touches.size()):
		var tc: Dictionary = touches[t]
		var tid := int(tc.get("team", 0))
		var sl := int(tc.get("slot", 0))
		var tf := int(tc.get("frame", 0))
		var sg := _seg_for(segments, tid, sl, tf)
		tc["segment_id"] = str(sg.get("segment_id", "")) if not sg.is_empty() else ""
		tc["player_name"] = str(sg.get("name", "")) if not sg.is_empty() else ""
		tc["is_human"] = bool(sg.get("is_human", false)) if not sg.is_empty() else false
		tc["role"] = str(sg.get("role", ROLE_CN.get(sl, "队员"))) if not sg.is_empty() else str(ROLE_CN.get(sl, "队员"))
	# PB success correction for block touches
	var pb_ok_by_slot := {}
	for pe in pb_events:
		if int(pe["value"]) > 0:
			var pk := "%d:%d" % [int(pe["team"]), int(pe["slot"])]
			if not pb_ok_by_slot.has(pk): pb_ok_by_slot[pk] = []
			pb_ok_by_slot[pk].append(int(pe["frame"]))
	# speed samples pointer setup
	var speed_ptr := 0
	var last_speed := 0.0
	for t in range(touches.size()):
		var tc: Dictionary = touches[t]
		var tf := int(tc.get("frame", 0))
		while speed_ptr < speed_samples.size() and int(speed_samples[speed_ptr][0]) < tf:
			last_speed = float(speed_samples[speed_ptr][1])
			speed_ptr += 1
		tc["in_speed"] = snappedf(last_speed, 0.1)
		var next_tf := int(touches[t + 1].get("frame", last_frame + 1)) if t + 1 < touches.size() else last_frame + 1
		var maxsp := 0.0
		for k3 in range(speed_ptr, speed_samples.size()):
			var sf := int(speed_samples[k3][0])
			if sf >= next_tf and next_tf > tf:
				break
			if sf > tf + 120:
				break
			maxsp = maxf(maxsp, float(speed_samples[k3][1]))
		tc["out_speed"] = snappedf(maxsp, 0.1)
	# classify touches + attack action pairing
	var atk_actions_by_slot := {}
	for ac in actions:
		if str(ac.get("kind", "")) == "atk":
			var ak := "%d:%d" % [int(ac["team"]), int(ac["slot"])]
			if not atk_actions_by_slot.has(ak): atk_actions_by_slot[ak] = []
			atk_actions_by_slot[ak].append(ac)
	var dig_actions_by_slot := {}
	for ac in actions:
		if str(ac.get("kind", "")) == "dig":
			var dk := "%d:%d" % [int(ac["team"]), int(ac["slot"])]
			if not dig_actions_by_slot.has(dk): dig_actions_by_slot[dk] = []
			dig_actions_by_slot[dk].append(ac)
	for t in range(touches.size()):
		var tc: Dictionary = touches[t]
		var tid := int(tc.get("team", 0))
		var sl := int(tc.get("slot", 0))
		var tf := int(tc.get("frame", 0))
		var key := "%d:%d" % [tid, sl]
		if int(tc.get("in_shooter_team", 0)) == 0 and t > 0:
			var pt_prev: Dictionary = touches[t - 1]
			if int(pt_prev.get("rally_id", -1)) == int(tc.get("rally_id", -2)) and int(pt_prev.get("team", 0)) != 0:
				tc["in_shooter_team_fallback"] = int(pt_prev.get("team", 0))
		var block_touch: bool = bool(tc.get("block", false))
		if pb_ok_by_slot.has(key):
			for pbf in pb_ok_by_slot[key]:
				if int(pbf) >= tf - 2 and int(pbf) <= tf + 24:
					block_touch = true
					break
		tc["block_corrected"] = block_touch
		var kind := "other"
		var ht := int(tc.get("hit_times", 0))
		var is_atk: bool = bool(tc.get("is_attack", false))
		var is_srv: bool = bool(tc.get("is_serve", false))
		if block_touch:
			kind = "block"
		elif is_srv:
			kind = "serve"
		elif ht == 1:
			kind = "atk_first" if is_atk else "dig"
		elif ht == 2:
			kind = "second_atk" if is_atk else "set"
		elif ht == 3:
			kind = "attack" if is_atk else "third_other"
		tc["kind"] = kind
		# previous same-team touch in same rally for tempo gap
		var gap := 0
		for r2 in range(t - 1, -1, -1):
			var pt: Dictionary = touches[r2]
			if int(pt.get("rally_id", 0)) != int(tc.get("rally_id", 0)):
				break
			if int(pt.get("team", 0)) == tid:
				gap = tf - int(pt.get("frame", tf))
				break
		tc["gap_frames"] = gap
		var atk_class := ""
		if kind == "attack" or kind == "second_atk" or kind == "atk_first":
			var best_ac = null
			var best_d := 99999
			if atk_actions_by_slot.has(key):
				for ac in atk_actions_by_slot[key]:
					var d := int(ac["frame"]) - tf
					if d >= -30 and d <= 5 and absi(d) < best_d:
						best_d = absi(d)
						best_ac = ac
			atk_class = _attack_label(best_ac)
		tc["atk_class"] = atk_class
	# ---- player stats ----
	var players := {}
	for sg in segments:
		var pid := str(sg["segment_id"])
		players[pid] = {
			"segment_id": pid, "team": int(sg["team"]), "slot": int(sg["slot"]), "name": str(sg["name"]),
			"seat": int(sg["seat"]), "is_human": bool(sg["is_human"]), "role": str(sg["role"]),
			"hero_id": str(sg.get("hero_id", "")), "start_frame": int(sg["start_frame"]), "end_frame": int(sg["end_frame"]),
			"touches_total": 0, "touches": {"serve": 0, "dig": 0, "atk_first": 0, "set": 0, "attack": 0, "second_atk": 0, "block": 0, "third_other": 0, "other": 0},
			"attack_touches": 0, "attacks": {}, "atk_origin": {"front": 0, "mid": 0, "back": 0},
			"tempo": {"fast": 0, "slow": 0}, "speed_n": 0, "speed_mean": 0.0, "_speed_sum": 0.0,
			"second": {"set": 0, "second_atk": 0}, "second_types": {},
			"block_touches": 0, "first_handling": {}, "first_total": 0, "first_fast": 0, "first_parry_fast": 0,
			"ace": 0, "shoot": 0, "block": 0, "points": 0, "landing": {"front": 0, "mid": 0, "back": 0},
			"swing_attempts": 0, "dig_actions": 0, "dig_actions_unverified": 0, "dig_actions_total": 0,
			"has_dig_action_first": 0, "passive_first": 0, "trusted": false,
		}
	# actions -> per segment
	for ac in actions:
		var sg2 := _seg_for(segments, int(ac["team"]), int(ac["slot"]), int(ac["frame"]))
		if sg2.is_empty():
			continue
		var p2: Dictionary = players[str(sg2["segment_id"])]
		if str(ac["kind"]) == "atk":
			p2["swing_attempts"] += 1
		elif str(ac["kind"]) == "dig":
			if bool(ac.get("unverified", false)):
				p2["dig_actions_unverified"] += 1
			else:
				p2["dig_actions"] += 1
			p2["dig_actions_total"] += 1
	# trusted dig per segment: verified dig >= 1
	for pid in players:
		var p3: Dictionary = players[pid]
		p3["trusted"] = int(p3["dig_actions"]) >= 1
	# touches -> per segment
	for tc in touches:
		var pid2 := str(tc.get("segment_id", ""))
		if not players.has(pid2):
			continue
		var p4: Dictionary = players[pid2]
		var k2 := str(tc.get("kind", "other"))
		p4["touches_total"] += 1
		if p4["touches"].has(k2):
			p4["touches"][k2] += 1
		if k2 == "block":
			p4["block_touches"] += 1
		if k2 == "attack" or k2 == "second_atk" or k2 == "atk_first":
			var cls := str(tc.get("atk_class", "Unknown"))
			p4["attacks"][cls] = int(p4["attacks"].get(cls, 0)) + 1
			p4["attack_touches"] += 1
			if not p4["second_types"].has("__"): pass
			if cls in ATK_REAL:
				var ax := absf(float(tc.get("pos_x", 0.0)))
				var zone := "front" if ax < 150.0 else ("mid" if ax < 450.0 else "back")
				p4["atk_origin"][zone] += 1
				if int(tc.get("gap_frames", 0)) > 0:
					if int(tc.get("gap_frames", 0)) < 60:
						p4["tempo"]["fast"] += 1
					else:
						p4["tempo"]["slow"] += 1
				var osp := float(tc.get("out_speed", 0.0))
				if osp > 0.0:
					p4["speed_n"] += 1
					p4["_speed_sum"] += osp
			if k2 == "second_atk":
				p4["second"]["second_atk"] += 1
				p4["second_types"][cls] = int(p4["second_types"].get(cls, 0)) + 1
		elif k2 == "set":
			p4["second"]["set"] += 1
			p4["second_types"]["Set"] = int(p4["second_types"].get("Set", 0)) + 1
		# first handling (simplified but evidence-based)
		var was_parry := false
		if k2 == "block":
			p4["first_handling"]["block"] = int(p4["first_handling"].get("block", 0)) + 1
			p4["first_total"] += 1
		elif k2 == "atk_first":
			var h := _classify_atk_first(tc, int(tc.get("team", 0)), parry_rule)
			tc["handling_class"] = h
			was_parry = h == "parry"
			p4["first_handling"][h] = int(p4["first_handling"].get(h, 0)) + 1
			p4["first_total"] += 1
		elif k2 == "dig":
			var h2 := "unknown"
			if bool(p4["trusted"]):
				var keyd := "%d:%d" % [int(tc["team"]), int(tc["slot"])]
				var near_dig := false
				if dig_actions_by_slot.has(keyd):
					for da in dig_actions_by_slot[keyd]:
						if bool(da.get("unverified", false)):
							continue
						var ddf := int(da["frame"]) - int(tc["frame"])
						if ddf >= -10 and ddf <= 2:
							near_dig = true
							break
				if near_dig:
					h2 = "active_air" if float(tc.get("pos_y", 0.0)) < -40.0 else "active_ground"
					p4["has_dig_action_first"] += 1
				else:
					h2 = "passive"
					p4["passive_first"] += 1
			p4["first_handling"][h2] = int(p4["first_handling"].get(h2, 0)) + 1
			if h2 != "unknown":
				p4["first_total"] += 1
		if float(tc.get("in_speed", 0.0)) > 2000.0 and (k2 == "dig" or k2 == "atk_first" or k2 == "block"):
			p4["first_fast"] += 1
			if was_parry:
				p4["first_parry_fast"] += 1
	# points -> direct scores / landing, annotate
	var points: Array = eng.offline_points
	for pt in points:
		var win_t := int(pt.get("win_team", 0))
		var sc_actor: Dictionary = pt.get("scorer", {})
		if not sc_actor.is_empty():
			var sg3 := _seg_for(segments, int(sc_actor.get("team", win_t)), int(sc_actor.get("slot", 1)), int(pt.get("frame", 0)))
			pt["scorer_segment_id"] = str(sg3.get("segment_id", "")) if not sg3.is_empty() else ""
			if not sg3.is_empty() and players.has(str(sg3["segment_id"])):
				var p5: Dictionary = players[str(sg3["segment_id"])]
				var kk := str(pt.get("kind", "other"))
				if kk == "ace":
					p5["ace"] += 1
				elif kk == "block":
					p5["block"] += 1
				elif kk == "shoot":
					p5["shoot"] += 1
					var lz := str(pt.get("landing", ""))
					if lz == "网底": p5["landing"]["front"] += 1
					elif lz == "中场": p5["landing"]["mid"] += 1
					elif lz == "后场": p5["landing"]["back"] += 1
				p5["points"] = int(p5["ace"]) + int(p5["shoot"]) + int(p5["block"])
		else:
			pt["scorer_segment_id"] = ""
	# finalize speed means & convert players to array
	var players_arr: Array = []
	for sg4 in segments:
		var pid3 := str(sg4["segment_id"])
		var p6: Dictionary = players[pid3]
		if int(p6["speed_n"]) > 0:
			p6["speed_mean"] = snappedf(float(p6["_speed_sum"]) / float(p6["speed_n"]), 0.1)
		p6.erase("_speed_sum")
		players_arr.append(p6)
	# ---- team stats ----
	var teams := {
		1: {"name": "红方", "points": 0, "ace": 0, "block": 0, "shoot": 0, "other": 0, "touches": 0, "attacks": 0, "blocks": 0, "serves": 0, "sets": 0},
		2: {"name": "蓝方", "points": 0, "ace": 0, "block": 0, "shoot": 0, "other": 0, "touches": 0, "attacks": 0, "blocks": 0, "serves": 0, "sets": 0},
	}
	for pt in points:
		var wt := int(pt.get("win_team", 0))
		if teams.has(wt):
			teams[wt]["points"] += 1
			var kt := str(pt.get("kind", "other"))
			if kt == "ace": teams[wt]["ace"] += 1
			elif kt == "block": teams[wt]["block"] += 1
			elif kt == "shoot": teams[wt]["shoot"] += 1
			else: teams[wt]["other"] += 1
	for tc in touches:
		var ttm := int(tc.get("team", 0))
		if not teams.has(ttm): continue
		teams[ttm]["touches"] += 1
		var kt2 := str(tc.get("kind", ""))
		if kt2 == "attack" or kt2 == "second_atk" or kt2 == "atk_first": teams[ttm]["attacks"] += 1
		elif kt2 == "block": teams[ttm]["blocks"] += 1
		elif kt2 == "serve": teams[ttm]["serves"] += 1
		elif kt2 == "set": teams[ttm]["sets"] += 1
	# ---- sets ----
	var sets: Array = []
	var set_ends: Array = eng.offline_set_ends
	var initial_score_nonzero := false
	if not score_events.is_empty():
		var sc0: Dictionary = score_events[0]
		if int(sc0["s1"]) > 0 or int(sc0["s2"]) > 0:
			initial_score_nonzero = true
		if int(sc0["s1b"]) > 0 or int(sc0["s2b"]) > 0:
			initial_score_nonzero = true
	var first_set_start := first_frame
	var prev_end_frame := -1
	var cumulative_totals := {1: 0, 2: 0}
	for si in range(set_ends.size()):
		var se: Dictionary = set_ends[si]
		var w := int(se.get("winner", 0))
		var st: Dictionary = se.get("totals_after", {})
		cumulative_totals = {1: int(st.get(1, 0)), 2: int(st.get(2, 0))}
		sets.append({
			"set_no": si + 1, "a": int(se.get("final_s1", 0)), "b": int(se.get("final_s2", 0)),
			"winner": w, "complete": true, "partial_start": (si == 0 and initial_score_nonzero),
			"start_frame": first_set_start, "end_frame": int(se.get("frame", last_frame)),
			"totals_after": {"1": int(cumulative_totals[1]), "2": int(cumulative_totals[2])},
			"source": "engine_total_increment",
		})
		prev_end_frame = int(se.get("frame", last_frame))
		first_set_start = prev_end_frame
	# trailing incomplete set: current scores nonzero after last set end
	var trailing_score := {1: 0, 2: 0}
	if not score_events.is_empty():
		var last_sc: Dictionary = score_events[score_events.size() - 1]
		trailing_score = {1: int(last_sc["s1"]), 2: int(last_sc["s2"])}
	if int(trailing_score[1]) > 0 or int(trailing_score[2]) > 0:
		sets.append({
			"set_no": sets.size() + 1, "a": int(trailing_score[1]), "b": int(trailing_score[2]), "winner": 0,
			"complete": false, "partial_start": (sets.is_empty() and initial_score_nonzero),
			"start_frame": (prev_end_frame + 1 if prev_end_frame >= 0 else first_frame), "end_frame": last_frame,
			"totals_after": {"1": int(cumulative_totals[1]), "2": int(cumulative_totals[2])}, "source": "trailing_incomplete",
		})
	if sets.is_empty() and not points.is_empty():
		# no set end detected: show observed score segment as incomplete
		var last_sc2: Dictionary = score_events[score_events.size() - 1]
		sets.append({"set_no": 1, "a": int(last_sc2["s1"]), "b": int(last_sc2["s2"]), "winner": 0, "complete": false, "partial_start": initial_score_nonzero, "start_frame": first_frame, "end_frame": last_frame, "totals_after": {"1": cumulative_totals[1], "2": cumulative_totals[2]}, "source": "no_set_end_detected"})
	# final cumulative totals from last snapshot state
	var final_totals := {1: int(scores[1][1]), 2: int(scores[2][1])}
	# multiple match reset detection (totals decreased during replay)
	var multiple_reset := false
	for se2 in set_ends:
		pass
	for k in range(1, score_events.size()):
		var a: Dictionary = score_events[k - 1]
		var b: Dictionary = score_events[k]
		if (int(b["s1b"]) < int(a["s1b"])) or (int(b["s2b"]) < int(a["s2b"])):
			multiple_reset = true
	# ---- key moments (from engine records) ----
	var records: Array = eng.offline_records
	var key_moments: Array = []
	for rec in records:
		var ev := str(rec.get("event_id", ""))
		var pr := int(rec.get("priority", 3))
		if pr <= 1 or ev == "E16" or ev == "E17" or ev == "E18":
			key_moments.append({
				"frame": int(rec.get("frame", 0)), "ms": int(rec.get("ms", 0)), "event_id": ev,
				"priority": pr, "kind": str(rec.get("kind", "")), "text": str(rec.get("text", "")),
				"score": str(rec.get("score", "")), "sets": str(rec.get("sets", "")),
				"team": int(rec.get("team", 0)), "rally_id": int(rec.get("rally_id", 0)),
				"tone": str(rec.get("tone", "")), "duration_ms": int(rec.get("duration_ms", 3000)),
			})
	# ---- quality / gaps ----
	var total_sets_complete := 0
	for st2 in sets:
		if bool(st2["complete"]): total_sets_complete += 1
	var has_setended_field := not set_ended_raw.is_empty()
	var truncated := bool(meta.get("truncated", false))
	var is_training_like := (not has_human) or (version != "" and version.begins_with("0.71") and not has_human)
	var version_ok_pb := _version_ge(version, "0.72.10")
	var pb_observed := not pb_events.is_empty()
	var gaps: Array = []
	if truncated:
		gaps.append("回放 meta.truncated=true：录制在末尾被截断，末尾残局不计为完整局。")
	if initial_score_nonzero:
		gaps.append("录制从局中开始或已带累计局分：首局非 0:0 开录；局分/累计已赢局数包含录制前状态，不能当整场完整数据。")
	if not sets.is_empty() and not bool(sets[sets.size() - 1]["complete"]):
		gaps.append("末尾残局未完成：只统计录制到的分数，不推断最终胜负。")
	if not has_setended_field and version != "" and not version.begins_with("0.72.10"):
		gaps.append("本场无 setEnded 事件（旧版录制），全局结束由比分重置+已赢局数增加推断。")
	if multiple_reset:
		gaps.append("检测到局分/累计已赢局数回退：同一文件可能混入多场/重开对局，跨段统计需谨慎。")
	if not has_human:
		gaps.append("未发现 seat=1 且有显示名的真人球员：可能是 AI 对局/训练录像/纯托管房；不做真人 player_db 标签对比。")
	if not pb_observed:
		gaps.append("未观察到 perfectBlock 非零结果字段：" + ("0.72.10+ 可能本场未发生完美拦网，或字段未到达。" if version_ok_pb else "旧版（<%s）无此字段，不推断完美拦网。" % "0.72.10"))
	var dig_missing_names: Array = []
	var dig_by_name := {}
	for p7 in players_arr:
		if bool(p7["is_human"]):
			var dn := str(p7["name"])
			dig_by_name[dn] = int(dig_by_name.get(dn, 0)) + int(p7["dig_actions"]) + int(p7["dig_actions_unverified"])
	for dn2 in dig_by_name:
		if int(dig_by_name[dn2]) == 0 and not (str(dn2) in dig_missing_names):
			dig_missing_names.append(str(dn2))
	if not dig_missing_names.is_empty():
		gaps.append("以下真人本场 dig 动作为 0（旧版自录缺失/未记录；BR 0.4+ 权威自录才可信）：%s；一触细分对这些玩家标为 unknown，不能把 dig=0 当作没防守。" % "、".join(PackedStringArray(dig_missing_names)))
	var unknown_atk_total := 0
	var all_atk_total := 0
	for tc in touches:
		var kk2 := str(tc.get("kind", ""))
		if kk2 == "attack" or kk2 == "second_atk" or kk2 == "atk_first":
			all_atk_total += 1
			if str(tc.get("atk_class", "Unknown")) == "Unknown":
				unknown_atk_total += 1
	if unknown_atk_total > 0:
		gaps.append("攻球动作类型 Unknown：%d/%d 次攻球触球（可能是空挥/自定义/高度/低手等未归类/动作包缺失）；Unknown 不当作风格类型。" % [unknown_atk_total, all_atk_total])
	for pgap in _parry_rule_gaps(parry_rule):
		gaps.append(pgap)
	gaps.append("本报告只读 .bin 回放原始数据：不使用聊天/表情/语音，不读取 BetterReplay 私有侧车，不写入/不修改 player_db。")
	gaps.append("赛点/整场结束/暂停/战术名/心态/体力/伤病/精确下网/具体触手部位/ACE 是否零触球等不推断；落点与触球类型为规则推断（非官方事件）；打手出界/拦网触球后未拦住等结果由触球链与弹道事件（E21/E22/E23）按序列推断，非官方逐球字段。")
	if not has_human:
		gaps.append("无真人样本：本场仅可作 AI/训练复盘，不提供玩家生涯风格标签。")
	elif total_sets_complete < 1 or multiple_reset:
		gaps.append("本场不满足“有效真人完整对局”条件（未观察到完整局结束，或疑似混入多场/重开重置）：只作本场过程复盘，不用于玩家生涯标签对比或趋势结论。")
	# ---- summary ----
	var humans_names: Array = []
	for p8 in players_arr:
		if bool(p8["is_human"]) and not (str(p8["name"]) in humans_names):
			humans_names.append(str(p8["name"]))
	var valid_for_style := has_human and not multiple_reset and total_sets_complete >= 1
	var special_factors := _build_special_factors(players, segments, touches, points, pb_events, parry_rule, version, version_ok_pb)
	var summary := {
		"version": version, "recorded_at": str(meta.get("recorded_at", "")), "truncated": truncated,
		"packets": total_packets, "first_frame": first_frame, "last_frame": last_frame,
		"duration_s": snappedf(float(last_frame - first_frame) / 60.0, 0.01),
		"points_total": points.size(), "touches_total": touches.size(), "actions_total": actions.size(),
		"pb_events_total": pb_events.size(), "pb_success": _count_pb(pb_events, true), "pb_failed": _count_pb(pb_events, false),
		"sets_complete": total_sets_complete, "sets_observed": sets.size(), "has_humans": has_human, "humans_names": humans_names,
		"initial_score": ({"s1": int(score_events[0]["s1"]), "s1b": int(score_events[0]["s1b"]), "s2": int(score_events[0]["s2"]), "s2b": int(score_events[0]["s2b"])} if not score_events.is_empty() else {}),
		"final_scores": {"1": [int(scores[1][0]), int(scores[1][1])], "2": [int(scores[2][0]), int(scores[2][1])]},
		"total_target_score": int(meta.get("total_target_score", 0)), "target": target,
		"multiple_reset_suspected": multiple_reset, "records": records.size(), "feed_frames": feed_frames,
		"valid_for_style": valid_for_style,
		"analysis_ms": Time.get_ticks_msec() - t0,
		"parry_rule": parry_rule.duplicate(true),
	}
	var result := {
		"ok": true, "code": "ok", "message": "", "schema": SCHEMA, "analyzer_version": ANALYZER_VERSION,
		"file": "", "file_name": "", "size_bytes": 0, "sha256": "", "timing": {"analysis_ms": Time.get_ticks_msec() - t0},
		"meta": _summarize_meta(meta, first_frame, last_frame, total_packets, target),
		"summary": summary, "quality": {"has_humans": has_human, "truncated": truncated, "initial_score_nonzero": initial_score_nonzero, "partial_start": initial_score_nonzero, "multiple_reset_suspected": multiple_reset, "has_setended_field": has_setended_field, "pb_observed": pb_observed, "pb_version_supported": version_ok_pb, "dig_missing_names": dig_missing_names, "unknown_atk_total": unknown_atk_total, "all_atk_total": all_atk_total, "valid_for_style": valid_for_style, "sets_complete": total_sets_complete},
		"warnings": warnings, "gaps": gaps, "parry_rule": parry_rule.duplicate(true),
		"roster": {"segments": _roster_public(segments), "humans": humans_names, "changes": roster["changes"], "meta_players": roster["meta_players"]},
		"teams": teams, "players": players_arr, "sets": sets, "score_events": score_events, "set_ended_raw": set_ended_raw,
		"points": points, "touches": touches, "actions": actions, "perfect_blocks": pb_events,
		"key_moments": key_moments, "records": records, "special_factors": special_factors,
	}
	return result

func player_matches_any_human(_players: Array) -> bool:
	return true

func _count_pb(events: Array, ok: bool) -> int:
	var n := 0
	for e in events:
		if (int(e.get("value", 0)) > 0) == ok:
			n += 1
	return n

func _summarize_meta(meta: Dictionary, first_frame: int, last_frame: int, total_packets: int, target: int) -> Dictionary:
	var heroes_raw = meta.get("heroes", {})
	var pn = meta.get("player_names", {})
	return {
		"version": str(meta.get("version", "")), "recorded_at": str(meta.get("recorded_at", "")),
		"format": int(meta.get("format", 0)), "map": str(meta.get("map", "")),
		"truncated": bool(meta.get("truncated", false)), "target": target,
		"total_target_score": int(meta.get("total_target_score", 0)),
		"packets": total_packets, "first_frame": first_frame, "last_frame": last_frame,
		"duration_s": snappedf(float(last_frame - first_frame) / 60.0, 0.01),
		"heroes_count": heroes_raw.size() if heroes_raw is Dictionary else 0,
		"player_names_count": pn.size() if pn is Dictionary else 0,
		"meta_duration": float(meta.get("duration", 0.0)),
	}

func _ref_arr(v) -> Array:
	if v is Dictionary:
		var t := int(v.get("team", 0))
		var idx := int(v.get("index", v.get("idx", 0)))
		if (t == 1 or t == 2) and idx >= 1 and idx <= 3:
			return [t, idx]
	return []

func _make_snapshot(pstate: Dictionary, bstate: Dictionary, scores: Dictionary, heroes_meta: Dictionary, target: int, clear_ball: bool) -> Dictionary:
	var players := {1: {}, 2: {}}
	for tid in [1, 2]:
		for idx in [1, 2, 3]:
			var ps: Dictionary = pstate[tid][idx]
			var sv = ps.get("seat", 0)
			var st := int(sv) if not (sv is bool) else (1 if sv else 0)
			players[tid][idx] = {
				"state": st, "name": str(ps.get("name", "")),
				"hero": str(heroes_meta.get(tid, {}).get(idx, "")),
				"shoot": int(ps.get("shootScore", 0)), "block": int(ps.get("blockScore", 0)), "ace": int(ps.get("aceScore", 0)),
				"pos": ps.get("pos", []),
			}
	var b := {}
	if clear_ball:
		b = {"atker": [], "shooter": [], "servicer": [], "hit_times": 0, "is_falled": false, "is_in": true, "is_service": false, "is_serving": false, "pos": [0.0, 0.0], "vel": [0.0, 0.0], "disable": true, "state": -1}
	else:
		var fell_raw = bstate.get("isFalled", 0)
		var fell := false
		var fin := true
		if fell_raw is bool:
			fell = bool(fell_raw)
		else:
			var fi := int(fell_raw)
			fell = fi != 0
			fin = fi == 1 if fell else true
		var pos = bstate.get("pos", [0.0, 0.0])
		var vel = bstate.get("vel", [0.0, 0.0])
		b = {
			"atker": _ref_arr(bstate.get("atker")), "shooter": _ref_arr(bstate.get("shooter", null)), "servicer": _ref_arr(bstate.get("servicer", null)),
			"hit_times": int(bstate.get("hitTimes", 0)), "is_falled": fell, "is_in": fin,
			"is_service": bool(bstate.get("isService", false)), "is_serving": bool(bstate.get("isServing", false)),
			"pos": [float(pos[0]) if pos is Array and pos.size() > 0 else 0.0, float(pos[1]) if pos is Array and pos.size() > 1 else 0.0],
			"vel": [float(vel[0]) if vel is Array and vel.size() > 0 else 0.0, float(vel[1]) if vel is Array and vel.size() > 1 else 0.0],
			"disable": bool(bstate.get("disable", false)), "state": -1,
		}
	return {
		"active": true, "teams": {1: {"score": int(scores[1][0]), "total": int(scores[1][1])}, 2: {"score": int(scores[2][0]), "total": int(scores[2][1])}},
		"players": players, "ball": b, "target": target, "local_team": -1,
	}

func _parse_action(fr: int, pkt_idx: int, team: int, slot: int, ps: Dictionary, kind: String, payload) -> Dictionary:
	var type_present := false
	var angle_present := false
	var ty := 0
	var angle_x := 0.0
	var angle_y := 0.0
	var is_cancel := false
	var unverified := false
	if payload is Dictionary:
		var pd: Dictionary = payload
		type_present = pd.has("type")
		angle_present = pd.has("angle")
		if type_present:
			ty = int(pd.get("type", 0))
		is_cancel = bool(pd.get("isCancel", false))
		if pd.has("brUnverified"):
			unverified = bool(pd["brUnverified"])
		if pd.has("unverified"):
			unverified = unverified or bool(pd["unverified"])
		if angle_present:
			var ag = pd["angle"]
			if ag is Array and ag.size() >= 2:
				angle_x = float(ag[0]); angle_y = float(ag[1])
			elif ag is Vector2:
				angle_x = ag.x; angle_y = ag.y
	return {"frame": fr, "pkt_idx": pkt_idx, "team": team, "slot": slot, "kind": kind, "type": ty, "type_present": type_present, "angle_present": angle_present, "angle_x": angle_x, "angle_y": angle_y, "is_cancel": is_cancel, "unverified": unverified, "name": str(ps.get("name", "")), "seat": int(ps.get("seat", 0))}

func _attack_label(ac) -> String:
	if ac == null:
		return "Unknown"
	var ty := int(ac.get("type", 0))
	var tp := bool(ac.get("type_present", false))
	var ap := bool(ac.get("angle_present", false))
	if tp and ty > 0:
		return str(ATK_TYPES.get(ty, "Unknown"))
	if (not tp) and ap:
		return "CustomAngle"
	if ty == 0 and ap:
		return "CustomAngle"
	return "Unknown"

func _build_roster(meta: Dictionary, heroes_meta: Dictionary, hero_team_state: Dictionary, packets: Array, first_frame: int, last_frame: int, pstate: Dictionary, target: int) -> Dictionary:
	# Re-scan team packets to build name/seat timeline; validates against final state.
	var timelines := {}
	for tid in [1, 2]:
		for idx in [1, 2, 3]:
			var init_s: Dictionary = hero_team_state.get(tid, {}).get(idx, {})
			var nm := str(init_s.get("name", ""))
			var st := int(init_s.get("seat", 0))
			if st != 1:
				nm = "" if nm == "AI" else nm
			timelines["%d:%d" % [tid, idx]] = {"team": tid, "slot": idx, "changes": [{"frame": first_frame, "name": nm, "seat": st, "source": "meta"}]}
	var last_pk := {}
	for pk in packets:
		if not (pk is Dictionary): continue
		var fr := int(pk.get("f", 0))
		var d = pk.get("d", {})
		var data = d.get("data", {}) if d is Dictionary else {}
		if not (data is Dictionary) or not (data.has("team") and data["team"] is Dictionary): continue
		var tm: Dictionary = data["team"]
		for tidk in tm:
			var tid := int(tidk)
			if tid != 1 and tid != 2: continue
			if not (tm[tidk] is Dictionary): continue
			for idxk in tm[tidk]:
				var idx := int(idxk)
				if idx < 1 or idx > 3: continue
				var info = tm[tidk][idxk]
				if not (info is Dictionary): continue
				if not (info.has("name") or info.has("seat")): continue
				var key := "%d:%d" % [tid, idx]
				var cur: Dictionary = timelines[key]
				var last: Dictionary = cur["changes"][cur["changes"].size() - 1]
				var new_name := str(info.get("name", last["name"])) if info.has("name") else str(last["name"])
				var new_seat := int(info.get("seat", last["seat"])) if info.has("seat") else int(last["seat"])
				if new_name != str(last["name"]) or new_seat != int(last["seat"]):
					cur["changes"].append({"frame": fr, "name": new_name, "seat": new_seat, "source": "packet"})
	var segments: Array = []
	var by_key := {}
	var changes_public: Array = []
	var meta_players: Array = []
	var pn = meta.get("player_names", {})
	if pn is Dictionary:
		for k in pn:
			var v = pn[k]
			if v is Dictionary:
				meta_players.append({"name": str(v.get("name", "")), "is_host": bool(v.get("is_host", false))})
	for tid in [1, 2]:
		for idx in [1, 2, 3]:
			var key2 := "%d:%d" % [tid, idx]
			var chs: Array = timelines[key2]["changes"]
			for ci in range(chs.size()):
				var ch: Dictionary = chs[ci]
				var start_f := int(ch["frame"])
				var end_f := (int(chs[ci + 1]["frame"]) - 1) if ci + 1 < chs.size() else last_frame
				if end_f < start_f: end_f = start_f
				var nm2 := str(ch["name"]).strip_edges() if str(ch["name"]).strip_edges() != "" else str(ch["name"])
				var seat2 := int(ch["seat"])
				var is_h := seat2 == 1 and nm2.strip_edges() != ""
				var role := str(ROLE_CN.get(idx, "队员"))
				var seg := {
					"segment_id": "%d:%d#%d" % [tid, idx, ci], "team": tid, "slot": idx, "name": nm2 if is_h else "",
					"raw_name": str(ch["name"]), "seat": seat2, "is_human": is_h, "role": role,
					"hero_id": str(heroes_meta.get(tid, {}).get(idx, "")), "start_frame": start_f, "end_frame": end_f,
					"initial_from_meta": str(ch["source"]) == "meta",
				}
				segments.append(seg)
				if ci > 0 or str(ch["source"]) == "packet":
					changes_public.append({"frame": start_f, "team": tid, "slot": idx, "name": str(ch["name"]), "seat": seat2, "is_human": is_h})
			by_key[key2] = timelines[key2]["changes"]
	var humans: Array = []
	for sg in segments:
		if bool(sg["is_human"]) and str(sg["name"]) != "" and not (str(sg["name"]) in humans):
			humans.append(str(sg["name"]))
	return {"segments": segments, "by_key": by_key, "changes": changes_public, "humans": humans, "meta_players": meta_players}

func _roster_public(segments: Array) -> Array:
	var out: Array = []
	for sg in segments:
		out.append({
			"segment_id": sg["segment_id"], "team": int(sg["team"]), "slot": int(sg["slot"]), "name": str(sg["name"]),
			"seat": int(sg["seat"]), "is_human": bool(sg["is_human"]), "role": str(sg["role"]),
			"start_frame": int(sg["start_frame"]), "end_frame": int(sg["end_frame"]),
		})
	return out

func _seg_for(segments: Array, team: int, slot: int, frame: int) -> Dictionary:
	var best := {}
	for sg in segments:
		if int(sg["team"]) == team and int(sg["slot"]) == slot and int(sg["start_frame"]) <= frame:
			if best.is_empty() or int(sg["start_frame"]) >= int(best["start_frame"]):
				best = sg
	return best

# ============================ v0.3.2 version-aware parry rule ============================
func _merge_match_settings(dst: Dictionary, src, source: String) -> void:
	if not (src is Dictionary):
		return
	var sd: Dictionary = src
	if sd.has("no_parry_zone_percent"):
		dst["no_parry_zone_percent"] = int(sd.get("no_parry_zone_percent", 0))
		dst["court_size_factor"] = maxf(0.1, float(sd.get("court_size_factor", dst.get("court_size_factor", 1.0))))
		dst["__source"] = source

func _build_parry_rule(version: String, ms: Dictionary) -> Dictionary:
	# Native truth (0.73.2): player.is_parry_ball = shooter exists && shooter.team != team && ball.speed > 2000.0;
	#   is_parry_forbidden = is_parry_ball && team.is_in_no_parry_zone(player) (0.73.2+ only).
	# Native truth (0.73.0/0.73.1): ball.shooter exists && shooter.team != team && ball.speed > 1500 (no zone).
	# Older replays keep the legacy BA/player_db 2000 rule so historical reports do not change meaning.
	var r := {
		"rule_id": "legacy_lt_073_ba2000", "version": version, "mode": "legacy",
		"threshold": 2000.0, "require_shooter": false, "zone_supported": false,
		"zone_known": false, "zone_percent": 0, "zone_source": "unavailable",
		"court_size_factor": 1.0, "ground_size_model": 900.0,
	}
	if _version_ge(version, "0.73.2"):
		r["rule_id"] = "0.73.2+"; r["mode"] = "0732"; r["threshold"] = 2000.0
		r["require_shooter"] = true; r["zone_supported"] = true
		if ms.has("no_parry_zone_percent"):
			r["zone_known"] = true
			r["zone_percent"] = clampi(int(ms.get("no_parry_zone_percent", 0)), -100, 100)
			r["zone_source"] = str(ms.get("__source", "replay_settings"))
			r["court_size_factor"] = maxf(0.1, float(ms.get("court_size_factor", 1.0)))
			r["ground_size_model"] = 900.0 * float(r["court_size_factor"])
	elif _version_ge(version, "0.73.0"):
		r["rule_id"] = "0.73.0-0.73.1"; r["mode"] = "0731"; r["threshold"] = 1500.0
		r["require_shooter"] = true
	return r

func _classify_atk_first(tc: Dictionary, team: int, rule: Dictionary) -> String:
	# Returns "parry", "atk_first_slow", or "atk_first_no_parry" (speed would be parry-level but location is forbidden).
	var ins := float(tc.get("in_speed", 0.0))
	var in_team := int(tc.get("in_shooter_team", 0))
	if in_team == 0:
		in_team = int(tc.get("in_shooter_team_fallback", 0))
	var shooter_ok := in_team != 0 and in_team != team
	var speed_ok := ins > float(rule["threshold"])
	var is_parry := speed_ok and (shooter_ok or not bool(rule["require_shooter"]))
	tc["parry_threshold_used"] = float(rule["threshold"])
	tc["in_shooter_team_effective"] = in_team
	tc["parry_shooter_ok"] = shooter_ok
	tc["parry_zone_forbidden"] = false
	if is_parry and bool(rule["zone_supported"]) and bool(rule["zone_known"]) and int(rule["zone_percent"]) != 0:
		if bool(tc.get("actor_x_known", false)):
			var pct := int(rule["zone_percent"])
			var x := absf(float(tc.get("actor_x", 0.0)))
			var ground := float(rule["ground_size_model"])
			var forbidden := false
			if pct > 0:
				forbidden = x < ground * float(pct) / 100.0
			else:
				forbidden = x > ground * (1.0 - float(-pct) / 100.0)
			tc["parry_zone_forbidden"] = forbidden
			if forbidden:
				return "atk_first_no_parry"
	return "parry" if is_parry else "atk_first_slow"

func _parry_rule_gaps(rule: Dictionary) -> Array:
	var out: Array = []
	var mode := str(rule.get("mode", "legacy"))
	if mode == "0732":
		out.append("弹反口径（0.73.2+）：第一触用攻球动作(atk_first)、来球有对方击球者(shooter.team != 自己队伍)、来球速度 >2000，且球员不在“严禁弹反区域”才计为弹反；来球 <=2000 的一触攻为普通一触攻（atk_first_slow）；禁区内高速一触尝试被游戏在 on_atk_enter/atk_add_force 拦截，不会产生 atk 触球，也不计为弹反。二触攻/三触攻/补扣/探头不计入弹反。")
		if bool(rule.get("zone_known", false)):
			out.append("严禁弹反区域：从回放附带设置读取 no_parry_zone_percent=%d（来源 %s），court_size_factor=%.2f；按触球帧球员 |x| 与该 ground_size=900×factor 模型近似判定（正数：|x| < ground×pct/100 严禁；负数：|x| > ground×(1-|pct|/100) 严禁；边界严格不等号，等于边界不算禁区）。" % [int(rule.get("zone_percent", 0)), str(rule.get("zone_source", "")), float(rule.get("court_size_factor", 1.0))])
		else:
			out.append("本回放未携带 match_settings/no_parry_zone_percent（0.73.x ReplayRecorder 只记录 unitInfo 球/球员/比分，设置同步不进 .bin；读取 live Game 设置会张冠李戴）：无法从文件独立复核禁区设置。弹反仅按“对方击球者 + >2000”阈值判定；游戏中禁区内弹反尝试不会产生 atk 触球，故不会被误计为弹反。若录制方未来附带 meta.match_settings.no_parry_zone_percent 或 match_settings 包，本分析会自动应用禁区排除。")
	elif mode == "0731":
		out.append("弹反口径（0.73.0/0.73.1）：第一触攻球(atk_first)且来球有对方击球者(shooter.team != 自己队伍)、来球速度 >1500 即弹反（原生旧规则，无严禁弹反区域）；1500–2000 的弹反已计入，<=1500 为普通一触攻；二触攻/三触攻不计入弹反。")
	else:
		out.append("弹反口径（旧版 <0.73.0，兼容历史回放/player_db 标签）：沿用 BA 旧规则 in_speed>2000，未核对原生 shooter 条件与 0.73.2 禁区；0.73.0 及以上回放不使用此旧口径。")
	return out


# ============================ v0.4.0 special factors: parry / perfect block / saving a perfect block ============================
func _sf_meta(sm: Dictionary, with_seg: bool = true) -> Dictionary:
	var d := {"team": int(sm.get("team", 0)), "slot": int(sm.get("slot", 0)), "name": str(sm.get("name", "")), "is_human": bool(sm.get("is_human", false)), "role": str(sm.get("role", ""))}
	if with_seg:
		d["segment_id"] = str(sm.get("segment_id", ""))
	return d

func _sf_add_ints(dst: Dictionary, keys: Array, src: Dictionary) -> void:
	for k in keys:
		if not src.has(k) or src[k] == null:
			continue
		if not dst.has(k) or dst[k] == null:
			dst[k] = int(src[k])
		else:
			dst[k] = int(dst[k]) + int(src[k])

func _sf_parry_blank() -> Dictionary:
	return {"parry_n": 0, "first_total": 0, "first_attack_total": 0, "rally_won": 0, "rally_lost": 0, "outcome_unlinked": 0, "parry_share": null, "parry_share_of_first_attacks": null}

func _sf_parry_finish(r: Dictionary) -> void:
	var pn := int(r.get("parry_n", 0))
	var ft := int(r.get("first_total", 0))
	var fa := int(r.get("first_attack_total", 0))
	r["parry_share"] = (float(pn) / float(ft)) if ft > 0 else null
	r["parry_share_of_first_attacks"] = (float(pn) / float(fa)) if fa > 0 else null

func _sf_parry_add(dst: Dictionary, src: Dictionary) -> void:
	for k in ["parry_n", "first_total", "first_attack_total", "rally_won", "rally_lost", "outcome_unlinked"]:
		dst[k] = int(dst.get(k, 0)) + int(src.get(k, 0))

func _sf_pb_final(raw: Dictionary, meta: Dictionary, field_ok: bool) -> Dictionary:
	var out := meta.duplicate(true)
	var observed := bool(raw.get("observed", false))
	out["observed"] = observed
	var int_keys := ["success", "failed", "attempts", "block_points_after_pb", "pb_success_saved_by_opponent", "pb_success_own_side_continued", "pb_success_direct_block_point", "pb_success_other_point", "pb_success_unlinked", "pb_success_unlinked_no_touch", "pb_saved_then_pb_team_won", "pb_saved_then_saver_team_won", "pb_saved_then_unlinked"]
	for k in int_keys:
		out[k] = null
	out["success_rate"] = null
	out["saved_rate"] = null
	if not observed:
		return out
	var succ := int(raw.get("success", 0)); var fail := int(raw.get("failed", 0))
	out["success"] = succ
	out["failed"] = fail
	out["attempts"] = succ + fail
	out["success_rate"] = (float(succ) / float(succ + fail)) if (succ + fail) > 0 else null
	for k in ["block_points_after_pb", "pb_success_saved_by_opponent", "pb_success_own_side_continued", "pb_success_direct_block_point", "pb_success_other_point", "pb_success_unlinked", "pb_success_unlinked_no_touch", "pb_saved_then_pb_team_won", "pb_saved_then_saver_team_won", "pb_saved_then_unlinked"]:
		out[k] = int(raw.get(k, 0))
	out["saved_rate"] = (float(int(raw.get("pb_success_saved_by_opponent", 0))) / float(succ)) if succ > 0 else null
	return out

func _sf_pb_agg(recs: Array, meta: Dictionary) -> Dictionary:
	var out := meta.duplicate(true)
	var any_obs := false
	for r in recs:
		if bool(r.get("observed", false)):
			any_obs = true
	out["observed"] = any_obs
	for k in ["success", "failed", "attempts", "block_points_after_pb", "pb_success_saved_by_opponent", "pb_success_own_side_continued", "pb_success_direct_block_point", "pb_success_other_point", "pb_success_unlinked", "pb_success_unlinked_no_touch", "pb_saved_then_pb_team_won", "pb_saved_then_saver_team_won", "pb_saved_then_unlinked"]:
		out[k] = null
	out["success_rate"] = null
	out["saved_rate"] = null
	if not any_obs:
		return out
	for k in ["success", "failed", "attempts", "block_points_after_pb", "pb_success_saved_by_opponent", "pb_success_own_side_continued", "pb_success_direct_block_point", "pb_success_other_point", "pb_success_unlinked", "pb_success_unlinked_no_touch", "pb_saved_then_pb_team_won", "pb_saved_then_saver_team_won", "pb_saved_then_unlinked"]:
		var total := 0
		for r in recs:
			if r.get(k) != null:
				total += int(r[k])
		out[k] = total
	var succ2 := int(out["success"])
	var fail2 := int(out["failed"])
	out["success_rate"] = (float(succ2) / float(succ2 + fail2)) if (succ2 + fail2) > 0 else null
	out["saved_rate"] = (float(int(out["pb_success_saved_by_opponent"])) / float(succ2)) if succ2 > 0 else null
	return out

func _sf_pbs_final(raw_saves: Dictionary, pb: Dictionary, meta: Dictionary, field_ok: bool) -> Dictionary:
	var out := meta.duplicate(true)
	out["field_observed"] = field_ok
	out["saves"] = null
	out["save_outcomes"] = null
	out["save_touch_kinds"] = null
	for k in ["pb_success_total", "pb_success_saved_by_opponent", "pb_success_not_saved", "pb_success_own_side_continued", "pb_success_direct_block_point", "pb_success_other_point", "pb_success_unlinked", "pb_saved_then_pb_team_won", "pb_saved_then_saver_team_won", "pb_saved_then_unlinked"]:
		out[k] = null
	out["saved_rate"] = null
	if bool(pb.get("observed", false)):
		var succ := int(pb.get("success", 0)); var saved := int(pb.get("pb_success_saved_by_opponent", 0))
		out["pb_success_total"] = succ
		out["pb_success_saved_by_opponent"] = saved
		out["pb_success_not_saved"] = succ - saved
		out["pb_success_own_side_continued"] = int(pb.get("pb_success_own_side_continued", 0))
		out["pb_success_direct_block_point"] = int(pb.get("pb_success_direct_block_point", 0))
		out["pb_success_other_point"] = int(pb.get("pb_success_other_point", 0))
		out["pb_success_unlinked"] = int(pb.get("pb_success_unlinked", 0))
		out["pb_saved_then_pb_team_won"] = int(pb.get("pb_saved_then_pb_team_won", 0))
		out["pb_saved_then_saver_team_won"] = int(pb.get("pb_saved_then_saver_team_won", 0))
		out["pb_saved_then_unlinked"] = int(pb.get("pb_saved_then_unlinked", 0))
		out["saved_rate"] = pb.get("saved_rate")
	if field_ok:
		out["saves"] = int(raw_saves.get("saves", 0))
		out["save_outcomes"] = {"saver_team_won": int(raw_saves.get("save_outcomes", {}).get("saver_team_won", 0)), "pb_team_won": int(raw_saves.get("save_outcomes", {}).get("pb_team_won", 0)), "unlinked": int(raw_saves.get("save_outcomes", {}).get("unlinked", 0))}
		out["save_touch_kinds"] = (raw_saves.get("save_touch_kinds", {}) as Dictionary).duplicate(true)
	return out

func _sf_pbs_agg(recs: Array, pb_recs: Array, meta: Dictionary, field_ok: bool, opp_success_override = null) -> Dictionary:
	var out := meta.duplicate(true)
	var pb_agg := _sf_pb_agg(pb_recs, {})
	out["field_observed"] = field_ok
	out["saves"] = null
	out["save_outcomes"] = null
	out["save_touch_kinds"] = null
	for k in ["pb_success_total", "pb_success_saved_by_opponent", "pb_success_not_saved", "pb_success_own_side_continued", "pb_success_direct_block_point", "pb_success_other_point", "pb_success_unlinked", "pb_saved_then_pb_team_won", "pb_saved_then_saver_team_won", "pb_saved_then_unlinked"]:
		out[k] = null
	out["saved_rate"] = null
	if bool(pb_agg.get("observed", false)):
		out["pb_success_total"] = pb_agg.get("success")
		out["pb_success_saved_by_opponent"] = pb_agg.get("pb_success_saved_by_opponent")
		out["pb_success_not_saved"] = int(pb_agg["success"]) - int(pb_agg["pb_success_saved_by_opponent"])
		out["pb_success_own_side_continued"] = pb_agg.get("pb_success_own_side_continued")
		out["pb_success_direct_block_point"] = pb_agg.get("pb_success_direct_block_point")
		out["pb_success_other_point"] = pb_agg.get("pb_success_other_point")
		out["pb_success_unlinked"] = pb_agg.get("pb_success_unlinked")
		out["pb_saved_then_pb_team_won"] = pb_agg.get("pb_saved_then_pb_team_won")
		out["pb_saved_then_saver_team_won"] = pb_agg.get("pb_saved_then_saver_team_won")
		out["pb_saved_then_unlinked"] = pb_agg.get("pb_saved_then_unlinked")
		out["saved_rate"] = pb_agg.get("saved_rate")
	if field_ok:
		var saves_n := 0
		var so := {"saver_team_won": 0, "pb_team_won": 0, "unlinked": 0}
		var tk := {}
		for r in recs:
			if r.get("saves") != null:
				saves_n += int(r["saves"])
			var rso = r.get("save_outcomes")
			if rso is Dictionary:
				for kk in so:
					so[kk] = int(so[kk]) + int((rso as Dictionary).get(kk, 0))
			var rtk = r.get("save_touch_kinds")
			if rtk is Dictionary:
				for kk2 in rtk:
					tk[str(kk2)] = int(tk.get(str(kk2), 0)) + int(rtk[kk2])
		out["saves"] = saves_n
		out["save_outcomes"] = so
		out["save_touch_kinds"] = tk
	if opp_success_override != null:
		out["opp_pb_success_total"] = opp_success_override
		var sv = out.get("saves")
		out["save_share"] = (float(int(sv)) / float(int(opp_success_override))) if (sv != null and opp_success_override != null and int(opp_success_override) > 0) else null
	return out

func _build_special_factors(players: Dictionary, segments: Array, touches: Array, points: Array, pb_events: Array, parry_rule: Dictionary, version: String, version_ok_pb: bool) -> Dictionary:
	var pts_by_rally := {}
	for pt0 in points:
		var rid0 := int(pt0.get("rally_id", 0))
		if not pts_by_rally.has(rid0):
			pts_by_rally[rid0] = pt0
	var seg_meta: Array = []
	for sg0 in segments:
		seg_meta.append({"segment_id": str(sg0["segment_id"]), "team": int(sg0["team"]), "slot": int(sg0["slot"]), "name": str(sg0["name"]), "is_human": bool(sg0["is_human"]), "role": str(sg0.get("role", ""))})
	# ---------------- 1) parry ----------------
	var parry_seg := {}
	for sm in seg_meta:
		var sid := str(sm["segment_id"])
		var p0: Dictionary = players.get(sid, {})
		var fh0: Dictionary = p0.get("first_handling", {})
		var pn := int(fh0.get("parry", 0))
		var ft := int(p0.get("first_total", 0))
		var fatk := pn + int(fh0.get("atk_first_slow", 0)) + int(fh0.get("atk_first_no_parry", 0))
		var pr0 := _sf_parry_blank()
		pr0["parry_n"] = pn; pr0["first_total"] = ft; pr0["first_attack_total"] = fatk
		for k in _sf_meta(sm).keys():
			pr0[k] = _sf_meta(sm)[k]
		parry_seg[sid] = pr0
	for tc in touches:
		if str(tc.get("kind", "")) != "atk_first" or str(tc.get("handling_class", "")) != "parry":
			continue
		var sid2 := str(tc.get("segment_id", ""))
		if not parry_seg.has(sid2):
			var sg1 := _seg_for(segments, int(tc.get("team", 0)), int(tc.get("slot", 0)), int(tc.get("frame", 0)))
			sid2 = str(sg1.get("segment_id", "")) if not sg1.is_empty() else ""
		if not parry_seg.has(sid2):
			continue
		var rec_p: Dictionary = parry_seg[sid2]
		var pt1 = pts_by_rally.get(int(tc.get("rally_id", 0)), {})
		if pt1 is Dictionary and not (pt1 as Dictionary).is_empty():
			if int((pt1 as Dictionary).get("win_team", 0)) == int(tc.get("team", 0)):
				rec_p["rally_won"] = int(rec_p["rally_won"]) + 1
			else:
				rec_p["rally_lost"] = int(rec_p["rally_lost"]) + 1
		else:
			rec_p["outcome_unlinked"] = int(rec_p["outcome_unlinked"]) + 1
	var parry_teams := {"1": _sf_parry_blank(), "2": _sf_parry_blank()}
	parry_teams["1"]["team"] = 1; parry_teams["2"]["team"] = 2
	var parry_by_team_human := {"1": {}, "2": {}}
	var parry_by_human := {}
	for sm in seg_meta:
		var sid3 := str(sm["segment_id"])
		var r1: Dictionary = parry_seg[sid3]
		_sf_parry_finish(r1)
		var tk0 := str(int(sm["team"]))
		_sf_parry_add(parry_teams[tk0], r1)
		if bool(sm["is_human"]) and str(sm["name"]) != "":
			var nm0 := str(sm["name"])
			if not parry_by_team_human[tk0].has(nm0):
				var b := _sf_parry_blank(); b["name"] = nm0; b["team"] = int(sm["team"]); parry_by_team_human[tk0][nm0] = b
			_sf_parry_add(parry_by_team_human[tk0][nm0], r1)
			if not parry_by_human.has(nm0):
				var b2 := _sf_parry_blank(); b2["name"] = nm0; b2["teams"] = []; parry_by_human[nm0] = b2
			if not (int(sm["team"]) in parry_by_human[nm0]["teams"]):
				parry_by_human[nm0]["teams"].append(int(sm["team"]))
			_sf_parry_add(parry_by_human[nm0], r1)
	var parry_global := _sf_parry_blank()
	for tk1 in ["1", "2"]:
		_sf_parry_finish(parry_teams[tk1]); _sf_parry_add(parry_global, parry_teams[tk1])
		for nm1 in parry_by_team_human[tk1]:
			_sf_parry_finish(parry_by_team_human[tk1][nm1])
	for nm2 in parry_by_human:
		_sf_parry_finish(parry_by_human[nm2])
	_sf_parry_finish(parry_global)
	var parry_gaps: Array = []
	var unlinked_total := int(parry_global.get("outcome_unlinked", 0))
	if unlinked_total > 0:
		parry_gaps.append("有 %d 次弹反所在回合没有可对应的 points 记录（残局/截断/未结束回合），已计入 outcome_unlinked，不计入胜负。" % unlinked_total)
	parry_gaps.append("回合胜负按 touch.rally_id 与 points.rally_id 对应后取 point.win_team；同一回合多次弹反各计 1 次并共享该回合胜负。first_total 为可判第一触处理数（包含拦网触球/一触攻球/可信 dig 处理；dig 不可信的 unknown 不计）；另给占一触攻球比例。")
	var parry_out := {
		"rule": parry_rule.duplicate(true),
		"definitions": "弹反=第一触使用攻球动作(atk_first)且满足本回放版本的原生弹反击球条件（0.73.2+：对方击球者+来球>2000+不在严禁弹反区域；0.73.0/0.73.1：对方击球者+来球>1500；<0.73.0 旧兼容口径 in_speed>2000）。不包含二触攻(second_atk)、三触攻(attack)、补扣/探头等非第一触处理。",
		"global": parry_global, "teams": parry_teams,
		"by_segment": parry_seg, "by_team_human": parry_by_team_human, "by_human": parry_by_human,
		"gaps": parry_gaps,
	}
	# ---------------- 2) perfect block touch ----------------
	var pb_field_ok := not pb_events.is_empty()
	var pb_seg_raw := {}
	var pbs_seg_raw := {}
	for sm in seg_meta:
		pb_seg_raw[str(sm["segment_id"])] = {"observed": false, "success": 0, "failed": 0, "block_points_after_pb": 0, "pb_success_saved_by_opponent": 0, "pb_success_own_side_continued": 0, "pb_success_direct_block_point": 0, "pb_success_other_point": 0, "pb_success_unlinked": 0, "pb_success_unlinked_no_touch": 0, "pb_saved_then_pb_team_won": 0, "pb_saved_then_saver_team_won": 0, "pb_saved_then_unlinked": 0}
		pbs_seg_raw[str(sm["segment_id"])] = {"saves": 0, "save_outcomes": {"saver_team_won": 0, "pb_team_won": 0, "unlinked": 0}, "save_touch_kinds": {}}
	var block_idx_by_key := {}
	for i0 in range(touches.size()):
		var t0: Dictionary = touches[i0]
		if str(t0.get("kind", "")) == "block":
			var kk0 := "%d:%d" % [int(t0.get("team", 0)), int(t0.get("slot", 0))]
			if not block_idx_by_key.has(kk0):
				block_idx_by_key[kk0] = []
			(block_idx_by_key[kk0] as Array).append(i0)
	var saves_unattributed := 0
	var pb_unattributed := 0
	for pe in pb_events:
		var val := int(pe.get("value", 0))
		var tid1 := int(pe.get("team", 0)); var sl1 := int(pe.get("slot", 0)); var fr1 := int(pe.get("frame", 0))
		var sgp := _seg_for(segments, tid1, sl1, fr1)
		var segp := str(sgp.get("segment_id", "")) if not sgp.is_empty() else ""
		pe["segment_id"] = segp
		if segp == "" or not pb_seg_raw.has(segp):
			pb_unattributed += 1
			if val > 0 and segp == "":
				# still a perfect block success for global counts? put into orphan counter below
				pass
		if val == 0:
			continue
		if segp != "" and pb_seg_raw.has(segp):
			var rr0: Dictionary = pb_seg_raw[segp]
			rr0["observed"] = true
			if val > 0:
				rr0["success"] = int(rr0["success"]) + 1
			else:
				rr0["failed"] = int(rr0["failed"]) + 1
		if val < 0:
			pe["outcome"] = "failed"
			continue
		# positive success: find matching block touch same team/slot; PB field update frames: touch in [pb-24, pb+2]
		var key_s := "%d:%d" % [tid1, sl1]
		var best_i := -1; var best_d := 9999
		if block_idx_by_key.has(key_s):
			for bi0 in block_idx_by_key[key_s]:
				var bt0: Dictionary = touches[int(bi0)]
				var df := int(bt0.get("frame", 0)) - fr1
				if df >= -24 and df <= 2:
					var ad := absi(df)
					if ad < best_d:
						best_d = ad; best_i = int(bi0)
		if best_i < 0:
			pe["outcome"] = "unlinked_no_touch"
			if segp != "" and pb_seg_raw.has(segp):
				pb_seg_raw[segp]["pb_success_unlinked"] = int(pb_seg_raw[segp]["pb_success_unlinked"]) + 1
				pb_seg_raw[segp]["pb_success_unlinked_no_touch"] = int(pb_seg_raw[segp]["pb_success_unlinked_no_touch"]) + 1
			continue
		var bt: Dictionary = touches[best_i]
		var rid1 := int(bt.get("rally_id", 0))
		pe["linked_touch_index"] = best_i; pe["rally_id"] = rid1
		var nt: Dictionary = {}
		if best_i + 1 < touches.size():
			var nx: Dictionary = touches[best_i + 1]
			if int(nx.get("rally_id", -1)) == rid1:
				nt = nx
		var pt2 = pts_by_rally.get(rid1, {})
		var pt_d: Dictionary = pt2 if pt2 is Dictionary else {}
		var rr: Dictionary = pb_seg_raw[segp] if (segp != "" and pb_seg_raw.has(segp)) else {}
		if not nt.is_empty():
			if int(nt.get("team", 0)) != tid1:
				pe["outcome"] = "saved_by_opponent"
				if not rr.is_empty():
					rr["pb_success_saved_by_opponent"] = int(rr["pb_success_saved_by_opponent"]) + 1
					if pt_d.is_empty(): rr["pb_saved_then_unlinked"] = int(rr["pb_saved_then_unlinked"]) + 1
					elif int(pt_d.get("win_team", 0)) == tid1: rr["pb_saved_then_pb_team_won"] = int(rr["pb_saved_then_pb_team_won"]) + 1
					else: rr["pb_saved_then_saver_team_won"] = int(rr["pb_saved_then_saver_team_won"]) + 1
				var nseg := str(nt.get("segment_id", ""))
				if not pbs_seg_raw.has(nseg):
					var nsg := _seg_for(segments, int(nt.get("team", 0)), int(nt.get("slot", 0)), int(nt.get("frame", 0)))
					nseg = str(nsg.get("segment_id", "")) if not nsg.is_empty() else ""
				if pbs_seg_raw.has(nseg):
					var sr: Dictionary = pbs_seg_raw[nseg]
					sr["saves"] = int(sr["saves"]) + 1
					var nk := str(nt.get("kind", "other"))
					sr["save_touch_kinds"][nk] = int(sr["save_touch_kinds"].get(nk, 0)) + 1
					if pt_d.is_empty(): sr["save_outcomes"]["unlinked"] = int(sr["save_outcomes"]["unlinked"]) + 1
					elif int(pt_d.get("win_team", 0)) == int(nt.get("team", 0)): sr["save_outcomes"]["saver_team_won"] = int(sr["save_outcomes"]["saver_team_won"]) + 1
					else: sr["save_outcomes"]["pb_team_won"] = int(sr["save_outcomes"]["pb_team_won"]) + 1
				else:
					saves_unattributed += 1
			else:
				pe["outcome"] = "own_side_continued"
				if not rr.is_empty():
					rr["pb_success_own_side_continued"] = int(rr["pb_success_own_side_continued"]) + 1
		else:
			var is_direct := false
			if not pt_d.is_empty() and str(pt_d.get("kind", "")) == "block":
				var sc: Dictionary = pt_d.get("scorer", {}) if pt_d.get("scorer", {}) is Dictionary else {}
				if int(pt_d.get("win_team", 0)) == tid1 and int(sc.get("team", -1)) == tid1 and int(sc.get("slot", -1)) == sl1:
					is_direct = true
			if is_direct:
				pe["outcome"] = "direct_block_point"
				if not rr.is_empty():
					rr["pb_success_direct_block_point"] = int(rr["pb_success_direct_block_point"]) + 1
					rr["block_points_after_pb"] = int(rr["block_points_after_pb"]) + 1
			elif not pt_d.is_empty():
				pe["outcome"] = "no_next_other_point"
				if not rr.is_empty(): rr["pb_success_other_point"] = int(rr["pb_success_other_point"]) + 1
			else:
				pe["outcome"] = "unlinked_no_point"
				if not rr.is_empty(): rr["pb_success_unlinked"] = int(rr["pb_success_unlinked"]) + 1
	# finalize PB records per segment & aggregate
	var pb_final_seg := {}
	var pbs_final_seg := {}
	for sm in seg_meta:
		var sid4 := str(sm["segment_id"])
		var meta4 := _sf_meta(sm)
		var pf := _sf_pb_final(pb_seg_raw[sid4], meta4, pb_field_ok)
		pb_final_seg[sid4] = pf
		pbs_final_seg[sid4] = _sf_pbs_final(pbs_seg_raw[sid4], pf, meta4, pb_field_ok)
	# generic containers
	var pb_teams := {"1": {"1": []}, "2": {"2": []}}
	var pb_team_models := {"1": {"team": 1}, "2": {"team": 2}}
	var pb_team_human_recs := {"1": {}, "2": {}}
	var pb_human_recs := {}
	var pbs_team_human_recs := {"1": {}, "2": {}}
	var pbs_human_recs := {}
	for sm in seg_meta:
		var sid5 := str(sm["segment_id"]); var tk5 := str(int(sm["team"]))
		(pb_teams[tk5][tk5] as Array).append(pb_final_seg[sid5])
		if bool(sm["is_human"]) and str(sm["name"]) != "":
			var nm5 := str(sm["name"])
			if not pb_team_human_recs[tk5].has(nm5):
				pb_team_human_recs[tk5][nm5] = {"meta": {"name": nm5, "team": int(sm["team"])}, "pb": []}
				pbs_team_human_recs[tk5][nm5] = {"meta": {"name": nm5, "team": int(sm["team"])}, "pb": [], "saves": []}
			(pb_team_human_recs[tk5][nm5]["pb"] as Array).append(pb_final_seg[sid5])
			(pbs_team_human_recs[tk5][nm5]["pb"] as Array).append(pb_final_seg[sid5])
			(pbs_team_human_recs[tk5][nm5]["saves"] as Array).append(pbs_final_seg[sid5])
			if not pb_human_recs.has(nm5):
				pb_human_recs[nm5] = {"meta": {"name": nm5, "teams": []}, "pb": []}
				pbs_human_recs[nm5] = {"meta": {"name": nm5, "teams": []}, "pb": [], "saves": []}
			if not (int(sm["team"]) in pb_human_recs[nm5]["meta"]["teams"]):
				pb_human_recs[nm5]["meta"]["teams"].append(int(sm["team"]))
				pbs_human_recs[nm5]["meta"]["teams"].append(int(sm["team"]))
			(pb_human_recs[nm5]["pb"] as Array).append(pb_final_seg[sid5])
			(pbs_human_recs[nm5]["pb"] as Array).append(pb_final_seg[sid5])
			(pbs_human_recs[nm5]["saves"] as Array).append(pbs_final_seg[sid5])
	var pb_teams_out := {}
	var pbs_teams_out := {}
	for tk6 in ["1", "2"]:
		pb_teams_out[tk6] = _sf_pb_agg(pb_teams[tk6][tk6], {"team": int(tk6)})
		var opp := "2" if tk6 == "1" else "1"
		# fill later after both computed (opp_pb success)
	for tk7 in ["1", "2"]:
		var opp7 := "2" if tk7 == "1" else "1"
		var all_saves_recs: Array = []
		for sm in seg_meta:
			if str(int(sm["team"])) == tk7:
				all_saves_recs.append(pbs_final_seg[str(sm["segment_id"])])
		pbs_teams_out[tk7] = _sf_pbs_agg(all_saves_recs, pb_teams[tk7][tk7], {"team": int(tk7)}, pb_field_ok, pb_teams_out[opp7].get("success"))
	var pb_by_team_human := {"1": {}, "2": {}}
	var pbs_by_team_human := {"1": {}, "2": {}}
	for tk8 in ["1", "2"]:
		for nm8 in pb_team_human_recs[tk8]:
			pb_by_team_human[tk8][nm8] = _sf_pb_agg(pb_team_human_recs[tk8][nm8]["pb"], {"name": nm8, "team": int(tk8)})
			pbs_by_team_human[tk8][nm8] = _sf_pbs_agg(pbs_team_human_recs[tk8][nm8]["saves"], pbs_team_human_recs[tk8][nm8]["pb"], {"name": nm8, "team": int(tk8)}, pb_field_ok)
	var pb_by_human := {}
	var pbs_by_human := {}
	for nm9 in pb_human_recs:
		pb_by_human[nm9] = _sf_pb_agg(pb_human_recs[nm9]["pb"], pb_human_recs[nm9]["meta"])
		pbs_by_human[nm9] = _sf_pbs_agg(pbs_human_recs[nm9]["saves"], pbs_human_recs[nm9]["pb"], pbs_human_recs[nm9]["meta"], pb_field_ok)
	var pb_global := _sf_pb_agg([pb_teams_out["1"], pb_teams_out["2"]], {})
	var pbs_global := _sf_pbs_agg([pbs_teams_out["1"], pbs_teams_out["2"]], [pb_teams_out["1"], pb_teams_out["2"]], {}, pb_field_ok)
	if pb_field_ok:
		pbs_global["opp_pb_success_total"] = pb_global.get("success")
		var gs = pbs_global.get("saves")
		pbs_global["save_share"] = (float(int(gs)) / float(int(pb_global["success"]))) if (gs != null and pb_global.get("success") != null and int(pb_global["success"]) > 0) else null
	pbs_global["saves_unattributed"] = saves_unattributed
	pb_global["field_observed"] = pb_field_ok
	pb_global["version"] = version
	pb_global["version_supports_field"] = bool(version_ok_pb)
	var pb_gaps: Array = []
	if not pb_field_ok:
		if bool(version_ok_pb):
			pb_gaps.append("本场未观察到 perfectBlock 非零字段（可能整场没有完美拦网结果，或字段未到达本回放）：各球员/队伍记为未观察，不补 0；不推断成功/失败/成功率或救起次数。")
		else:
			pb_gaps.append("该回放版本（%s）早于 0.72.10（或版本无法确认支持 perfectBlock）：无 perfectBlock 结果字段，完美拦网触球/拦网得分关联/救起完美拦网均不可评，不推断、不补 0。" % version)
	else:
		pb_gaps.append("perfectBlock 为原生稀疏结果字段：+1=完美拦网触球成功（时机/起跳窗口命中，≠拦网得分/≠拦死，也不保证球已经过网或本队得分）；-1=该次完美拦网窗口尝试失败（未形成完美拦网触球）。本场字段已观察到非零结果；只有观察到 ±1 的球员才给 success/failed/attempts/成功率，其余球员 success/failed/attempts/success_rate/block_points_after_pb 为 null（未观察，不当作 0 次或 0%）。")
		pb_gaps.append("成功率分母=观察到该球员的 success+failed（结果次数，不是请求次数；回放未使用/未统计 perfectBlockRequest）；无尝试则 success_rate=null。")
		pb_gaps.append("block_points_after_pb（完美拦网触球后直接形成的拦网得分）=point.kind=block 且得分归因到该次 perfectBlock 的同队同人、且该 PB 成功对应的拦网触球是该回合最后一次触球；属事件序列推断，不是官方联动字段。成功完美拦网也可能被对方下一触救起、弹回本方半场续防或未直接得分。")
		if pb_unattributed > 0:
			pb_gaps.append("有 %d 条 perfectBlock 原始事件未能归属到阵容时间段（未计入球员/队伍明细）。" % pb_unattributed)
		if pbs_global.get("pb_success_total") != null and int(pbs_global["pb_success_total"]) != int(pb_global["success"]):
			pb_gaps.append("警告：完美拦网触球汇总与事件级统计不一致（pb_success_events=%d，汇总 success=%s）。" % [pb_events.size(), str(pb_global["success"])])
	var pb_out := {
		"definitions": "完美拦网触球=回放原始 perfectBlock=+1（成功命中完美拦网时机/窗口）；-1=窗口尝试失败。它只是时机成功，不代表拦网得分、拦死或本队得分；真正的拦网得分仍以 points.kind=block 且归因到拦网人为准。",
		"field_observed": pb_field_ok, "version": version, "version_supports_field": bool(version_ok_pb),
		"global": pb_global, "teams": pb_teams_out,
		"by_segment": pb_final_seg, "by_team_human": pb_by_team_human, "by_human": pb_by_human,
		"gaps": pb_gaps,
	}
	# ---------------- 3) saving a perfect block ----------------
	var pbs_gaps: Array = []
	if not pb_field_ok:
		pbs_gaps.append("无 perfectBlock 结果字段/未观察到字段：无法判定任何“救起完美拦网”，所有 saves/占比/后续归属为 null（不可评），不硬猜、不补 0。")
	else:
		pbs_gaps.append("救起完美拦网为 touches+perfectBlock 的序列推断（非官方字段）：对方某次 perfectBlock=+1 对应到同队同人拦网触球后，同一 rally 的紧邻下一次触球由被拦方（perfect block 所属队的对方）完成 → 该触球者记 1 次救起。只说明该触球发生、回合未在该触球前结束；不能区分 0.15s 完美拦网 dig 锁后补防/主动 dig/被动起球，回放也不提供触球者的主观意图。救起≠该方得分。")
		pbs_gaps.append("“被拦方下一触”包括 dig、atk_first（一触攻球）等任何该方触球（记录在 save_touch_kinds）；若紧随的下一触仍为拦网方 → 记 pb_success_own_side_continued（球留在拦网方一侧续防，不是被对方救起）；若没有下一触 → 由该回合最后触球（拦网触球）与 point.kind/得分归属判定直接拦网得分或其他/无对应。")
		pbs_gaps.append("救起后的最终归属只在 points 能按 rally_id 对应时统计（saver_team_won/pb_team_won）；无对应 point 记 unlinked。被救起占比：对拦网方/个人=saved_rate=被对方救起的 PB 成功数/该方/个人 PB 成功数；对被拦方/队伍=save_share=本队救起次数/对方 PB 成功数；无分母时 null。")
		pbs_gaps.append("PB 成功事件与触球的对应：同队同人、kind=block、触球 frame ∈ [pb.frame−24, pb.frame+2] 取最近（与既有 PB 触球校正容差一致）；若找不到唯一/最近对应触球，记 pb_success_unlinked（不硬配）；本场未匹配触球的 PB 成功事件数见 global.pb_success_unlinked_no_touch。")
		if saves_unattributed > 0:
			pbs_gaps.append("有 %d 次救起未能归属到具体触球者时间段（仍计入全局 saved_total/saves 总数，队伍明细可能少计）。" % saves_unattributed)
	var pbs_out := {
		"definitions": "救起完美拦网=对方完美拦网触球(+1)后，同一 rally 内被拦方的下一名触球者把球触起/续上（序列推断，非官方字段；不区分 0.15s dig 锁后补防与主动/被动，救起≠得分）。",
		"field_observed": pb_field_ok,
		"global": pbs_global, "teams": pbs_teams_out,
		"by_segment": pbs_final_seg, "by_team_human": pbs_by_team_human, "by_human": pbs_by_human,
		"gaps": pbs_gaps,
	}
	return {"schema": "ba_special_factors/1", "version": version, "parry": parry_out, "perfect_block": pb_out, "perfect_block_saves": pbs_out}
