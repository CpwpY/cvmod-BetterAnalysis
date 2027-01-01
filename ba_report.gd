extends RefCounted
## BetterAnalysis report builder (pure): Markdown, self-contained HTML (inline CSS/SVG), in-game BBCode.
## All numbers come from ba_replay.gd analysis; style tags come read-only from style_snapshot.json (player_db snapshot).

const REPORT_VERSION := "0.4.0"
const DIM_LABEL := {"first_touch": "一触处理", "attack_type": "攻球类型", "landing": "落点倾向", "tempo": "节奏", "hit_position": "击球点", "second_touch": "二传/第二触", "speed": "球速"}
const DIM_ORDER := ["first_touch", "attack_type", "landing", "tempo", "hit_position", "second_touch", "speed"]
const TONE_LABEL_FIXED := "激情+轻松（7:3）"
const HANDLING_CN := {"block": "拦网触球", "parry": "弹反", "atk_first_slow": "慢一触攻", "atk_first_no_parry": "禁区内一触攻（非弹反）", "active_air": "主动空中摘球", "active_ground": "主动地面摘球", "passive": "被动接球", "unknown": "未知（dig 不可信）", "defend": "站定防守", "body": "身体挡球"}
const ZONE_CN := {"front": "前场（网底）", "mid": "中场", "back": "后场"}
const ATK_CLASS_CN := {"Normal": "平扣(Normal)", "Kill": "钉地板(Kill)", "HighPass": "高过(HighPass)", "HighUnPass": "高过未过(HighUnPass)", "CustomAngle": "派生角度(CustomAngle)", "Unknown": "未知(Unknown)"}

var A: Dictionary
var S: Dictionary
var OPT: Dictionary
var HUMANS: Array = []
var HUMAN_BY: Dictionary = {}
var TEAM_NAME := {1: "红方", 2: "蓝方"}

func _init(analysis: Dictionary, snapshot: Dictionary) -> void:
	A = analysis
	S = snapshot
	HUMANS = _aggregate_humans()
	HUMAN_BY = {}
	for h in HUMANS:
		HUMAN_BY[str(h["name"])] = h

func _team(tid: int) -> Dictionary:
	var t = A.get("teams", {})
	if t is Dictionary:
		if t.has(tid): return t[tid]
		if t.has(str(tid)): return t[str(tid)]
	return {}

func _q(key: String, def = null):
	return A.get("quality", {}).get(key, def)

func _esc(s) -> String:
	return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")

func _md_cell(s) -> String:
	return str(s).replace("|", "\\|").replace("\n", " ").replace("\r", " ")

func _bb(s) -> String:
	return str(s).replace("[", "[lb]")

func _pct(n, d) -> String:
	var dn := int(d)
	if dn <= 0:
		return "--"
	return "%.1f%%" % (float(n) * 100.0 / float(dn))

func _num(v, digits: int = 1) -> String:
	var f := float(v)
	if absf(f - round(f)) < 0.0005:
		return str(int(round(f)))
	return ("%." + str(digits) + "f") % f

func _mmss(ms_or_s: float, is_ms: bool = true) -> String:
	var sec := float(ms_or_s) / 1000.0 if is_ms else float(ms_or_s)
	if sec < 0.0: sec = 0.0
	var total := int(floor(sec))
	return "%d:%02d" % [total / 60, total % 60]

func _frames_sec(frames: int) -> String:
	return "%.1fs" % (float(frames) / 60.0)

func _tone_label(_tone: String) -> String:
	# 0.4.0: commentary has only hype+light at fixed 7:3; normalize any legacy/analysis/config tone label.
	return TONE_LABEL_FIXED

func _now_iso() -> String:
	var d := Time.get_datetime_dict_from_system()
	return "%04d-%02d-%02d %02d:%02d:%02d" % [d["year"], d["month"], d["day"], d["hour"], d["minute"], d["second"]]

func _replay_base() -> String:
	var fn := str(A.get("file_name", "replay"))
	if fn == "":
		return "replay"
	return fn.get_basename()

func _match_id_guess() -> String:
	var b := _replay_base()
	if b.begins_with("replay_"):
		return b.substr(7)
	return b

func _team_prefix(tid: int) -> String:
	return str(TEAM_NAME.get(tid, "队伍%d" % tid))

func _actor_label(actor: Dictionary) -> String:
	if actor.is_empty():
		return "队员"
	var nm := str(actor.get("name", "")).strip_edges()
	var role := str(actor.get("role", "队员"))
	var tid := int(actor.get("team", 0))
	if nm != "" and int(actor.get("state", 0)) == 1:
		return nm
	return "%s·人机%s" % [_team_prefix(tid), role] if tid == 1 or tid == 2 else ("人机" + role)

func _player_entry(segment_id: String) -> Dictionary:
	for p in A.get("players", []):
		if str(p.get("segment_id", "")) == segment_id:
			return p
	return {}

func _display_for_segment(segment_id: String) -> String:
	var p := _player_entry(segment_id)
	if p.is_empty(): return "队员"
	if bool(p.get("is_human", false)): return str(p["name"])
	return "%s·人机%s" % [_team_prefix(int(p["team"])), str(p["role"])]

func _aggregate_humans() -> Array:
	var out := {}
	var order: Array = []
	for p in A.get("players", []):
		if not bool(p.get("is_human", false)):
			continue
		var nm := str(p.get("name", "")).strip_edges()
		if nm == "": continue
		if not out.has(nm):
			out[nm] = {
				"name": nm, "teams": [], "slots": [], "segments": 0, "ace": 0, "shoot": 0, "block": 0, "points": 0,
				"touches_total": 0, "touches": {}, "attack_touches": 0, "attacks": {}, "atk_origin": {"front": 0, "mid": 0, "back": 0},
				"tempo": {"fast": 0, "slow": 0}, "speed_n": 0, "_speed_sum": 0.0, "second": {"set": 0, "second_atk": 0}, "second_types": {},
				"block_touches": 0, "first_handling": {}, "first_total": 0, "first_fast": 0, "first_parry_fast": 0,
				"landing": {"front": 0, "mid": 0, "back": 0}, "swing_attempts": 0, "dig_actions": 0, "dig_actions_unverified": 0,
				"trusted": false,
			}
			order.append(nm)
		var h: Dictionary = out[nm]
		if not (int(p["team"]) in h["teams"]): h["teams"].append(int(p["team"]))
		if not (int(p["slot"]) in h["slots"]): h["slots"].append(int(p["slot"]))
		h["segments"] += 1
		for k in ["ace", "shoot", "block", "points", "touches_total", "attack_touches", "block_touches", "first_total", "first_fast", "first_parry_fast", "swing_attempts", "dig_actions", "dig_actions_unverified"]:
			h[k] += int(p.get(k, 0))
		for k in ["touches", "attacks", "atk_origin", "tempo", "second", "second_types", "first_handling", "landing"]:
			for kk in p.get(k, {}):
				h[k][kk] = int(h[k].get(kk, 0)) + int(p[k][kk])
		h["speed_n"] += int(p.get("speed_n", 0))
		h["_speed_sum"] += float(p.get("speed_mean", 0.0)) * float(p.get("speed_n", 0))
		h["trusted"] = bool(h["trusted"]) or bool(p.get("trusted", false))
	var arr: Array = []
	for nm in order:
		var h2: Dictionary = out[nm]
		h2["speed_mean"] = snappedf(float(h2["_speed_sum"]) / float(h2["speed_n"]), 0.1) if int(h2["speed_n"]) > 0 else 0.0
		h2.erase("_speed_sum")
		arr.append(h2)
	return arr

# ---------------------------------------------------------------- style matches & suggestions
func _resolve_style(raw: String) -> Dictionary:
	var P: Dictionary = S.get("players", {})
	if P.has(raw):
		return {"found": true, "canonical": raw, "entry": P[raw], "relation": "同名精确匹配"}
	for canon in P:
		var e: Dictionary = P[canon]
		var al = e.get("aliases", [])
		if al is Array and raw in al:
			return {"found": true, "canonical": canon, "entry": e, "relation": "已确认别名：%s → %s" % [raw, canon]}
		var srcs = e.get("source_names", [])
		if srcs is Array and raw in srcs:
			return {"found": true, "canonical": canon, "entry": e, "relation": "来源名匹配：%s → %s" % [raw, canon]}
	var AL: Dictionary = S.get("aliases", {})
	for canon2 in AL:
		var al2 = AL[canon2]
		if al2 is Array and raw in al2 and P.has(canon2):
			return {"found": true, "canonical": canon2, "entry": P[canon2], "relation": "已确认别名：%s → %s" % [raw, canon2]}
	return {"found": false, "canonical": "", "entry": {}, "relation": "未收录于 player_db 快照"}

func _support_text(votes: Dictionary) -> String:
	if votes.is_empty(): return "—"
	var parts: Array = []
	var counts = votes.get("counts", {})
	if counts is Dictionary and not counts.is_empty():
		for k in counts:
			parts.append("%s %d 票" % [k, int(counts[k])])
	var en := int(votes.get("eligible_n", 0))
	var suffix := "可评 %d 场" % en
	if votes.has("tie_break") and votes["tie_break"] != null:
		suffix += "；同票打破：%s" % str(votes["tie_break"])
	return ("、".join(PackedStringArray(parts)) + "（" + suffix + "）") if not parts.is_empty() else ("—（" + suffix + "）")

func _career_tag_brief(entry: Dictionary) -> String:
	var tags: Dictionary = entry.get("tags", {})
	var parts: Array = []
	for d in DIM_ORDER:
		var arr = tags.get(d, [])
		if arr is Array and not arr.is_empty():
			parts.append("%s：%s" % [str(DIM_LABEL[d]), "、".join(PackedStringArray(arr))])
	return "；".join(PackedStringArray(parts)) if not parts.is_empty() else "暂无稳定标签（样本不足或证据分散）"

func _dim_rule(dim: String) -> String:
	var R: Dictionary = S.get("rules", {})
	match dim:
		"first_touch":
			var r: Dictionary = R.get("first_touch", {})
			return "一触有效样本≥%d 且可信 dig 动作≥%d；只对可信样本贴标签" % [int(r.get("min_first_touches", 8)), int(r.get("min_dig_actions_trusted", 1))]
		"attack_type":
			var r2: Dictionary = R.get("attack_type", {})
			return "已知出手类型攻球≥%d；Kill 占比>%s 为钉地板，否则平扣；Unknown 不入类型方向" % [int(r2.get("min_known_attacks", 8)), _num(r2.get("kill_majority_threshold", 0.5))]
		"landing":
			var r3: Dictionary = R.get("landing", {})
			return "扣球得分落点≥%d 次；按网底/中场/后场分区" % int(r3.get("min_points", 5))
		"tempo":
			var r4: Dictionary = R.get("tempo", {})
			return "可用节奏攻球触球≥%d；与同队上一触间隔<%d 帧为快" % [int(r4.get("min_attacks", 8)), int(r4.get("fast_frames", 60))]
		"hit_position":
			var r5: Dictionary = R.get("hit_position", {})
			return "真实攻球触球≥%d；按击球点 |x|<150 前场、150–450 中场、≥450 后场" % int(r5.get("min_attacks", 8))
		"second_touch":
			var r6: Dictionary = R.get("second_touch", {})
			return "第二触（set/second_atk）≥%d 次" % int(r6.get("min_second", 5))
		"speed":
			return "攻球触球≥8 且同角色有可比较的 peer；标签由 player_db 以同角色均值计算"
	return ""

func _derive_current(h: Dictionary) -> Dictionary:
	var d := {}
	# first touch
	d["first_n"] = int(h["first_total"])
	d["first_trusted"] = bool(h["trusted"])
	var first_map := {}
	for k in h["first_handling"]:
		var v := int(h["first_handling"][k])
		if k == "active_air" or k == "active_ground":
			first_map["摘球手"] = int(first_map.get("摘球手", 0)) + v
		elif k == "block": first_map["帝国之壁"] = int(first_map.get("帝国之壁", 0)) + v
		elif k == "parry": first_map["弹反爱好者"] = int(first_map.get("弹反爱好者", 0)) + v
		elif k == "atk_first_slow": first_map["慢一触攻"] = int(first_map.get("慢一触攻", 0)) + v
		elif k == "atk_first_no_parry": first_map["禁区内一触攻"] = int(first_map.get("禁区内一触攻", 0)) + v
		elif k == "passive": first_map["被动接球"] = int(first_map.get("被动接球", 0)) + v
		elif k == "unknown": first_map["未知"] = int(first_map.get("未知", 0)) + v
		else: first_map[k] = v
	var first_top := ""
	var first_top_n := -1
	var first_list: Array = []
	for k in first_map:
		first_list.append([k, int(first_map[k])])
	first_list.sort_custom(func(x, y): return int(x[1]) > int(y[1]) if int(x[1]) != int(y[1]) else str(x[0]) < str(y[0]))
	if not first_list.is_empty():
		first_top = str(first_list[0][0]); first_top_n = int(first_list[0][1])
	d["first_derived_tag"] = first_top
	d["first_top_share"] = _pct(first_top_n, int(h["first_total"]))
	# attack types
	var known := 0
	for cls in ["Normal", "Kill", "CustomAngle"]:
		known += int(h["attacks"].get(cls, 0))
	d["atk_known"] = known
	d["atk_unknown"] = int(h["attacks"].get("Unknown", 0))
	d["atk_all"] = int(h["attack_touches"])
	d["atk_kill_share"] = float(int(h["attacks"].get("Kill", 0))) / float(known) if known > 0 else 0.0
	d["atk_dir"] = ("钉地板爱好者" if d["atk_kill_share"] > 0.5 else "平扣爱好者") if known > 0 else ""
	# landing
	var land_n := 0
	var land_top := ""
	var land_top_n := -1
	for z in ["front", "mid", "back"]:
		var lv := int(h["landing"].get(z, 0))
		land_n += lv
		if lv > land_top_n or (lv == land_top_n and z == "back"):
			land_top_n = lv; land_top = z
	d["landing_n"] = land_n
	d["landing_top"] = land_top
	d["landing_top_n"] = land_top_n
	d["landing_share"] = float(land_top_n) / float(land_n) if land_n > 0 else 0.0
	d["landing_dir"] = {"front": "网底大师", "mid": "中场爆破", "back": "后场神偷"}.get(land_top, "") if land_n > 0 else ""
	# tempo
	var tf := int(h["tempo"].get("fast", 0)); var ts := int(h["tempo"].get("slow", 0)); var tn := tf + ts
	d["tempo_n"] = tn; d["tempo_fast_share"] = float(tf) / float(tn) if tn > 0 else 0.0
	if tn > 0:
		if absf(float(tf) / float(tn) - 0.5) < 0.1:
			d["tempo_dir"] = "均衡"
		else:
			d["tempo_dir"] = "快攻手" if float(tf) > float(ts) else "我在等球，你在等什么？"
	else:
		d["tempo_dir"] = ""
	# hit position
	var hn := 0; var hit_top := ""; var hit_top_n := -1
	for z in ["front", "mid", "back"]:
		var hv := int(h["atk_origin"].get(z, 0)); hn += hv
		if hv > hit_top_n:
			hit_top_n = hv; hit_top = z
	d["hit_n"] = hn; d["hit_top"] = hit_top; d["hit_share"] = float(hit_top_n) / float(hn) if hn > 0 else 0.0
	d["hit_dir"] = {"front": "前场轰炸手", "mid": "中场", "back": "后攻"}.get(hit_top, "")
	# second touch
	var ss := int(h["second"].get("set", 0)); var sa := int(h["second"].get("second_atk", 0)); var sn := ss + sa
	d["second_n"] = sn; d["second_set"] = ss; d["second_atk"] = sa; d["second_set_share"] = float(ss) / float(sn) if sn > 0 else 0.0
	d["second_dir"] = ("团队的大脑" if ss > sa else "出其不意") if sn > 0 and ss != sa else ("均衡" if sn > 0 else "")
	# speed
	d["speed_n"] = int(h["speed_n"]); d["speed_mean"] = float(h["speed_mean"])
	return d

func _compare_rows(h: Dictionary, profile: Dictionary) -> Array:
	var rows: Array = []
	if not bool(profile.get("found", false)):
		return rows
	var entry: Dictionary = profile.get("entry", {})
	var tags: Dictionary = entry.get("tags", {})
	var votes: Dictionary = entry.get("tag_votes", {})
	var cur := _derive_current(h)
	for d in ["first_touch", "attack_type", "landing", "tempo", "hit_position", "second_touch", "speed"]:
		var ct = tags.get(d, [])
		var career_tags: Array = ct if ct is Array else []
		var vv: Dictionary = votes.get(d, {}) if votes.get(d, {}) is Dictionary else {}
		var row := {"dim": d, "label": str(DIM_LABEL[d]), "career_tags": career_tags, "career_text": ("、".join(PackedStringArray(career_tags)) if not career_tags.is_empty() else "无稳定标签"), "support": _support_text(vv), "rule": _dim_rule(d), "current_n": 0, "threshold": 0, "current_dir": "", "note": "", "status": "insufficient"}
		match d:
			"first_touch":
				row["current_n"] = int(cur["first_n"]); row["threshold"] = 8
				row["current_dir"] = "%s（%s）" % [str(cur["first_derived_tag"]), str(cur["first_top_share"])]
				if not bool(cur["first_trusted"]):
					row["status"] = "insufficient"; row["note"] = "本场 dig 动作=0（或均不可信），一触不评价"
				elif int(cur["first_n"]) < 8:
					row["status"] = "insufficient"; row["note"] = "一触有效样本 %d < 8；不更新也不否定生涯标签" % int(cur["first_n"])
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场一触样本可参考，但生涯库暂无稳定一触标签"
				else:
					var ok := false; var unclear := false
					for t in career_tags:
						if t == "帝国之壁" and str(cur["first_derived_tag"]) == "帝国之壁": ok = true
						elif t == "弹反爱好者" and str(cur["first_derived_tag"]) == "弹反爱好者": ok = true
						elif t == "摘球手" and str(cur["first_derived_tag"]) == "摘球手": ok = true
						elif t == "好一！": unclear = true
					if ok: row["status"] = "consistent"; row["note"] = "本场首位一触类型与生涯主标签一致（BA 简化分类：passive 与 defend/body 不一概等同）"
					elif str(cur["first_derived_tag"]) == "被动接球" or str(cur["first_derived_tag"]) == "未知" or str(cur["first_derived_tag"]) == "慢一触攻" or str(cur["first_derived_tag"]) == "禁区内一触攻":
						row["status"] = "not_comparable"; row["note"] = "本场采用 BA 简化一触分类（无主动 dig 动作归 passive；defend/body/好一与摘球不完全等同；禁区一触攻为 0.73.2 规则专用分类），不能直接判与生涯标签相反"
					elif unclear and str(cur["first_derived_tag"]) != "未知": row["status"] = "not_comparable"; row["note"] = "本场采用 BA 简化一触分类，不与 player_db 的“好一！”逐项等同"
					else: row["status"] = "different"; row["note"] = "本场首位一触类型与生涯标签不同（单场样本，不构成改标签依据）"
			"attack_type":
				row["current_n"] = int(cur["atk_known"]); row["threshold"] = 8
				row["current_dir"] = "%s（Kill 占已知出手 %s，n=%d）" % [str(cur["atk_dir"]), _pct(int(h["attacks"].get("Kill", 0)), int(cur["atk_known"])), int(cur["atk_known"])]
				if int(cur["atk_known"]) < 8:
					row["status"] = "insufficient"; row["note"] = "已知出手类型攻球 %d < 8（Unknown %d 次不计入类型方向）" % [int(cur["atk_known"]), int(cur["atk_unknown"])]
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场攻球类型可评估，生涯库暂无稳定标签"
				elif str(cur["atk_dir"]) in career_tags:
					row["status"] = "consistent"; row["note"] = "本场多数方向与生涯主标签一致"
				else:
					row["status"] = "different"; row["note"] = "本场多数方向与生涯标签不同；单场不构成标签变化结论"
			"landing":
				row["current_n"] = int(cur["landing_n"]); row["threshold"] = 5
				row["current_dir"] = "%s（%d/%d 次扣球得分落点）" % [str(cur["landing_dir"]), int(cur["landing_top_n"]), int(cur["landing_n"])]
				if int(cur["landing_n"]) < 5:
					row["status"] = "insufficient"; row["note"] = "扣球得分落点 %d < 5；只展示不贴方向" % int(cur["landing_n"])
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场落点可参考，生涯库暂无稳定标签"
				elif str(cur["landing_dir"]) in career_tags:
					row["status"] = "consistent"; row["note"] = "本场扣球得分落点首位与生涯主标签一致"
				else:
					row["status"] = "different"; row["note"] = "本场落点首位与生涯标签不同；可能受对手防守/单场样本影响，不据此改标签"
			"tempo":
				row["current_n"] = int(cur["tempo_n"]); row["threshold"] = 8
				row["current_dir"] = "%s（快 %s，%d/%d 次有间隔样本）" % [str(cur["tempo_dir"]), _pct(int(h["tempo"].get("fast", 0)), int(cur["tempo_n"])), int(h["tempo"].get("fast", 0)), int(cur["tempo_n"])]
				if int(cur["tempo_n"]) < 8:
					row["status"] = "insufficient"; row["note"] = "节奏样本 %d < 8" % int(cur["tempo_n"])
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场节奏可参考，生涯库暂无稳定标签"
				elif str(cur["tempo_dir"]) == "均衡":
					row["status"] = "not_comparable"; row["note"] = "本场快慢接近均衡（快 %s），不足以作为与生涯快/慢标签相反的证据" % _pct(int(h["tempo"].get("fast", 0)), int(cur["tempo_n"]))
				elif str(cur["tempo_dir"]) in career_tags:
					row["status"] = "consistent"; row["note"] = "本场节奏多数方向与生涯主标签一致"
				else:
					row["status"] = "different"; row["note"] = "本场节奏方向与生涯标签不同；不据此改标签"
			"hit_position":
				row["current_n"] = int(cur["hit_n"]); row["threshold"] = 8
				row["current_dir"] = "%s（%s，%s）" % [{"front": "前场", "mid": "中场", "back": "后场"}.get(str(cur["hit_top"]), ""), str(cur["hit_dir"]), _pct(float(cur["hit_share"]) * 1000.0, 1000.0)]
				if int(cur["hit_n"]) < 8:
					row["status"] = "insufficient"; row["note"] = "击球点样本 %d < 8" % int(cur["hit_n"])
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场击球点可参考，生涯库暂无稳定标签"
				else:
					var exp := {"前场轰炸手": "front", "后攻": "back"}
					var ok2 := false
					for t in career_tags:
						if exp.get(t, "") == str(cur["hit_top"]): ok2 = true
					if ok2: row["status"] = "consistent"; row["note"] = "本场主要击球点与生涯标签方向一致"
					else: row["status"] = "different"; row["note"] = "本场主要击球点与生涯标签方向不同（若为“中场”则不属于该标签分区；单场不构成改标签依据）"
			"second_touch":
				row["current_n"] = int(cur["second_n"]); row["threshold"] = 5
				row["current_dir"] = "%s（传球 %d / 二触攻球 %d）" % [str(cur["second_dir"]), int(cur["second_set"]), int(cur["second_atk"])]
				if int(cur["second_n"]) < 5:
					row["status"] = "insufficient"; row["note"] = "第二触样本 %d < 5" % int(cur["second_n"])
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场第二触可参考，生涯库暂无稳定标签"
				elif str(cur["second_dir"]) in career_tags:
					row["status"] = "consistent"; row["note"] = "本场第二触多数方向与生涯主标签一致"
				else:
					row["status"] = "different"; row["note"] = "本场第二触方向与生涯标签不同；不据此改标签"
			"speed":
				row["current_n"] = int(cur["speed_n"]); row["threshold"] = 8
				var peer_mean := float(vv.get("role_peer_mean", 0.0))
				row["current_dir"] = "近似均值 %s（n=%d；BA 取触球后球速峰值）" % [_num(cur["speed_mean"], 0), int(cur["speed_n"])]
				if int(cur["speed_n"]) < 8:
					row["status"] = "insufficient"; row["note"] = "球速样本 %d < 8" % int(cur["speed_n"])
				elif career_tags.is_empty():
					row["status"] = "no_career_tag"; row["note"] = "本场球速可参考，生涯库暂无稳定标签"
				elif peer_mean > 0.0:
					var derived_spd := "谁开的炮？！" if float(cur["speed_mean"]) > peer_mean * 1.02 else ("清风拂山岗" if float(cur["speed_mean"]) < peer_mean * 0.98 else "")
					if derived_spd != "" and derived_spd in career_tags:
						row["status"] = "consistent"; row["note"] = "本场球速相对角色均值（%s）方向与生涯标签近似一致；口径为近似，仅作参考" % _num(peer_mean, 0)
					elif derived_spd == "":
						row["status"] = "not_comparable"; row["note"] = "本场球速接近角色均值附近，不足以比较"
					else:
						row["status"] = "different"; row["note"] = "本场球速方向与生涯标签不同（近似口径，单场不构成改标签依据）"
				else:
					row["status"] = "not_comparable"; row["note"] = "缺少同角色均值，不比较"
		rows.append(row)
	return rows

func _career_matches(raw: String, profile: Dictionary) -> Dictionary:
	var out := {"found": bool(profile.get("found", false)), "canonical": str(profile.get("canonical", "")), "relation": str(profile.get("relation", "")), "entry": profile.get("entry", {}), "per_match_tags": {}, "in_db_match": false, "match_id": _match_id_guess()}
	if out["found"]:
		var entry: Dictionary = out["entry"]
		var pm: Dictionary = entry.get("per_match_tags", {})
		if pm.has(out["match_id"]):
			out["in_db_match"] = true
			out["per_match_tags"] = pm[out["match_id"]]
	return out

func _event_evidence_texts(raw: String, kind: String = "", limit: int = 3) -> Array:
	var ev: Array = []
	# touches of this human with frame evidence
	var seg_names := {}
	for p in A.get("players", []):
		if bool(p.get("is_human", false)) and str(p.get("name", "")) == raw:
			seg_names[str(p["segment_id"])] = true
	for tc in A.get("touches", []):
		if seg_names.has(str(tc.get("segment_id", ""))):
			var tc_kind := str(tc.get("kind", ""))
			var kind_ok := kind == ""
			if kind == "attack":
				kind_ok = tc_kind == "attack" or tc_kind == "second_atk" or tc_kind == "atk_first"
			elif kind != "":
				kind_ok = tc_kind == kind
			if kind_ok:
				ev.append("f=%d（%s）" % [int(tc.get("frame", 0)), _frames_sec(int(tc.get("frame", 0)) - int(A["summary"]["first_frame"]))])
				if ev.size() >= limit: break
	if ev.is_empty():
		for km in A.get("key_moments", []):
			if str(km.get("text", "")).find(raw) >= 0:
				ev.append("f=%d %s" % [int(km.get("frame", 0)), str(km.get("event_id", ""))])
				if ev.size() >= limit: break
	return ev

func _points_for_human(raw: String) -> Array:
	var segs := {}
	for p in A.get("players", []):
		if bool(p.get("is_human", false)) and str(p.get("name", "")) == raw:
			segs[str(p["segment_id"])] = true
	var out: Array = []
	for pt in A.get("points", []):
		if segs.has(str(pt.get("scorer_segment_id", ""))):
			out.append(pt)
	return out

func _build_suggestions(rows_by_human: Dictionary) -> Array:
	var cards: Array = []
	var summary: Dictionary = A["summary"]
	var q: Dictionary = A["quality"]
	var tone := TONE_LABEL_FIXED  # fixed 0.4.0 commentary tone; not user-selectable
	if not bool(q.get("has_humans", false)):
		cards.append({
			"category": "复盘范围", "title": "先按 AI/训练录像复盘，不贴真人风格标签",
			"text": "本场未发现 seat=1 且有显示名的真人球员，共重建 %d 个回合。可直接看逐球时间轴、关键回合与 AI 直接得分构成（扣球 %d / 拦网 %d / ACE %d / 其他未细分 %d）；不要用本场给任何真人贴标签。" % [int(summary.get("points_total", 0)), _sum_kind(0), _sum_kind(1), _sum_kind(2), _sum_kind(3)],
			"evidence": ["总回合 %d；first_frame=%d" % [int(summary.get("points_total", 0)), int(summary.get("first_frame", 0))]], "sample_n": int(summary.get("points_total", 0)), "confidence": "高（事实）",
		})
	if bool(q.get("multiple_reset_suspected", false)):
		cards.append({
			"category": "数据质量", "title": "疑似混录两场：先拆段，再做跨段结论",
			"text": "比分/累计局分在录制中回退，同一文件很可能混入两场或重开对局。建议把重启前后分别剪成两段复盘；本报告的总分、局分与个人累计不要跨段相加后当成一场比赛。",
			"evidence": ["局分/比分多次回退，详见数据缺口"], "sample_n": int(summary.get("points_total", 0)), "confidence": "高",
		})
	elif bool(q.get("has_humans", false)) and not bool(q.get("valid_for_style", false)):
		cards.append({
			"category": "数据质量", "title": "本场先只作过程复盘，不用于风格/趋势结论",
			"text": "录制范围内没有完整局结束（共观察到 %d 个回合、%d 个完整局），属于残片/非有效对局。建议先补录至少一局完整对局，再比较风格或下趋势判断；当前可先看时间轴里的回合亮点。" % [int(summary.get("points_total", 0)), int(summary.get("sets_complete", 0))],
			"evidence": ["sets_complete=%d，points_total=%d" % [int(summary.get("sets_complete", 0)), int(summary.get("points_total", 0))]], "sample_n": int(summary.get("points_total", 0)), "confidence": "高",
		})
	# per human
	var by_human: Dictionary = {}
	for h in HUMANS:
		var raw := str(h["name"])
		var hc: Array = []
		var cur := _derive_current(h)
		var rows: Array = rows_by_human.get(raw, [])
		var row_by := {}
		for r in rows: row_by[str(r["dim"])] = r
		# 1) finishing / landing
		if int(cur["landing_n"]) >= 3:
			var top_zone := str(cur["landing_top"])
			var share := float(cur["landing_share"])
			var adv := ""
			if top_zone == "back":
				adv = "建议保留一记网底/前场轻吊或变线作为牵制，让对手不敢提前后撤；同时继续用后场深落点作为主要终结。"
			elif top_zone == "front":
				adv = "建议在前场压制之外增加一拍后场深区变化，防止对手前压封网；前场出手也要注意二传传球高度与自身击球点。"
			else:
				adv = "中场落点较集中，可搭配网底短球与后场深区，拉开对手防守站位。"
			var ev: Array = []
			var pt_zone_key := {"网底": "front", "中场": "mid", "后场": "back"}
			for pt in _points_for_human(raw):
				if str(pt.get("kind", "")) == "shoot" and str(pt_zone_key.get(str(pt.get("landing", "")), "")) == top_zone:
					ev.append("f=%d 第%d局 %s → %s" % [int(pt.get("frame", 0)), int(pt.get("set_no", 1)), str(pt.get("main_event", "E07")), _score_point_text(pt)])
					if ev.size() >= 3: break
			var small_n := int(cur["landing_n"]) < 5
			var land_title := ""
			var land_lead := ""
			if small_n:
				land_title = "%s：扣球得分落点样本仅 %d 次（%s %d 次），先积累不贴落点标签" % [raw, int(cur["landing_n"]), ZONE_CN.get(top_zone, top_zone), int(cur["landing_top_n"])]
				land_lead = "本场规则推断的扣球直接得分中，可归类落点只有 %d 次（%s 占 %s）；门槛为≥5 次，样本偏少，仅作方向参考，不据此断定“%s”。" % [int(cur["landing_n"]), ZONE_CN.get(top_zone, top_zone), _pct(int(cur["landing_top_n"]), int(cur["landing_n"])), str(cur["landing_dir"])]
			else:
				land_title = "%s：扣球得分落点集中在%s（%d/%d）" % [raw, ZONE_CN.get(top_zone, top_zone), int(cur["landing_top_n"]), int(cur["landing_n"])]
				land_lead = "本场规则推断的扣球直接得分中，%s 占 %s（门槛≥5 次，样本达标）。" % [ZONE_CN.get(top_zone, top_zone), _pct(int(cur["landing_top_n"]), int(cur["landing_n"]))]
			hc.append({
				"category": "终结落点", "title": land_title,
				"text": land_lead + adv,
				"evidence": ev if not ev.is_empty() else _event_evidence_texts(raw, "attack"), "sample_n": int(cur["landing_n"]), "confidence": "中（规则推断；命中=shootScore增量归属+落点分区）" if int(cur["landing_n"]) >= 5 else "低（样本<5）",
			})
		else:
			hc.append({
				"category": "终结落点", "title": "%s：扣球得分落点样本仅 %d 次，先积累不贴落点标签" % [raw, int(cur["landing_n"])],
				"text": "落点标签门槛为扣球得分≥5 次；本场只有 %d 次可归类落点。建议继续记录完整局，不要用少量回合判断“后场神偷/前场轰炸”等倾向。" % int(cur["landing_n"]),
				"evidence": _event_evidence_texts(raw, "attack"), "sample_n": int(cur["landing_n"]), "confidence": "低（样本不足）",
			})
		# 2) attack choice / unknown
		var atk_all := int(cur["atk_all"])
		if atk_all > 0:
			var unknown_n := int(cur["atk_unknown"])
			var known_n := int(cur["atk_known"])
			var conv := float(h["shoot"]) / float(atk_all)
			var txt := ""
			var tit := ""
			if unknown_n * 100 / atk_all >= 30:
				tit = "%s：攻球类型 Unknown 占比 %s，先别用出手类型评价打法" % [raw, _pct(unknown_n, atk_all)]
				txt = "本场 %d 次攻球触球中 %d 次未匹配到可用原始 atk 类型（%s 含 HighPass/HighUnPass）。Unknown 不计入平扣/钉地板方向；建议先核对是否有动作包/类型缺失或空挥干扰，再用已知类型的 %d 次样本看攻球选择。本场直接扣球得分 %d 次，占攻球触球 %s（按 shootScore 增量归属，不等同官方成功率）。" % [atk_all, unknown_n, _atk_class_summary(h["attacks"]), known_n, int(h["shoot"]), _pct(int(h["shoot"]), atk_all)]
			elif conv < 0.15 and atk_all >= 10:
				tit = "%s：攻球触球 %d 次但直接扣球得分仅 %d 次（%s）" % [raw, atk_all, int(h["shoot"]), _pct(int(h["shoot"]), atk_all)]
				txt = "按 shootScore 增量归属，攻球触球转化为直接得分的比例偏低。先复盘这些攻球触球之后的实际结果（被拦回/被防起/出界不在数据中细分，不能硬归因）；可尝试在被动调整攻时增加线路与轻重变化，减少在对手双人拦网成形后的硬打。原始 atk 动作 %d 次仅作起手参考，空挥不算触球。" % int(h["swing_attempts"])
			elif conv >= 0.25 and atk_all >= 10:
				tit = "%s：攻球直接得分/攻球触球 %s（%d/%d），终结效率是本场亮点" % [raw, _pct(int(h["shoot"]), atk_all), int(h["shoot"]), atk_all]
				txt = "本场攻球触球中直接转化扣球得分 %d 次，占 %s（规则推断：仅 shootScore 增量归属，不含对手失误/拦网/ACE）。可继续保持当前出手选择；同时留意击球点变化，避免对手下一场针对同一线路布防。" % [int(h["shoot"]), _pct(int(h["shoot"]), atk_all)]
			else:
				tit = "%s：攻球类型以 %s 为主（已知出手 %d 次）" % [raw, ("钉地板类(Kill)" if float(cur["atk_kill_share"]) > 0.5 else "平扣类(Normal/CustomAngle)"), known_n]
				txt = "已知出手类型 %d 次：%s；直接扣球得分 %d 次、攻球触球 %d 次。%s" % [known_n, _atk_class_summary(h["attacks"]), int(h["shoot"]), atk_all, ("钉地板类出手占比高：可搭配轻吊/打手变线避免被拦网适应。" if float(cur["atk_kill_share"]) > 0.5 else "平扣类出手占比高：可挑选一两位次尝试更快/更高的终结变化，让拦网难以固定节奏。")]
			hc.append({"category": "进攻选择", "title": tit, "text": txt, "evidence": _event_evidence_texts(raw, "attack"), "sample_n": known_n if unknown_n * 100 / maxi(atk_all, 1) >= 30 else atk_all, "confidence": "中（类型为原始 atk 动作配对；直接得分为计数增量）"})
		# 3) tempo
		if int(cur["tempo_n"]) >= 8:
			var fast_share := float(cur["tempo_fast_share"])
			var ttxt := ""
			var ttitle := ""
			if fast_share >= 0.65:
				ttitle = "%s：快节奏占比 %s（%d/%d 次有间隔攻球触球）" % [raw, _pct(int(h["tempo"].get("fast", 0)), int(cur["tempo_n"])), int(h["tempo"].get("fast", 0)), int(cur["tempo_n"])]
				ttxt = "快攻占比高说明你常在较早窗口出手。快节奏很吃一传质量：当一传被动或二传离网时，建议保留慢节奏高点过渡，不勉强抢快；一传到位时继续用快节奏抢拦网未成形。"
			elif 1.0 - fast_share >= 0.65:
				ttitle = "%s：慢节奏占比 %s（快 %d / 慢 %d）" % [raw, _pct(int(h["tempo"].get("slow", 0)), int(cur["tempo_n"])), int(h["tempo"].get("fast", 0)), int(h["tempo"].get("slow", 0))]
				ttxt = "多数攻球触球在较长间隔后出手。可在一传到位时加入提前起跳/快抹等节奏变化；被动球继续高点处理，避免为了求快牺牲击球点。"
			else:
				ttitle = "%s：快慢节奏比较均衡（快 %s / 慢 %s）" % [raw, _pct(int(h["tempo"].get("fast", 0)), int(cur["tempo_n"])), _pct(int(h["tempo"].get("slow", 0)), int(cur["tempo_n"]))]
				ttxt = "快慢分配较均衡，是好事：继续根据一传质量选择节奏，而不是固定一种速度；关键分可优先使用自己更稳的节奏。"
			hc.append({"category": "节奏", "title": ttitle, "text": ttxt, "evidence": _event_evidence_texts(raw, "attack"), "sample_n": int(cur["tempo_n"]), "confidence": "中（gap<60 帧=快；按触球前同队上一触间隔）"})
		# 4) first touch / defense
		if bool(h["trusted"]) and int(cur["first_n"]) >= 8:
			var fh: Dictionary = h["first_handling"]
			var block_n := int(fh.get("block", 0)); var parry_n := int(fh.get("parry", 0))
			var active_n := int(fh.get("active_air", 0)) + int(fh.get("active_ground", 0)); var passive_n := int(fh.get("passive", 0)); var unk_n := int(fh.get("unknown", 0))
			var ftxt := ""
			var ftitle := "%s：一触有效样本 %d 次，主要类型 %s（%s）" % [raw, int(cur["first_n"]), str(cur["first_derived_tag"]), str(cur["first_top_share"])]
			var top_tag := str(cur["first_derived_tag"])
			if top_tag == "帝国之壁":
				ftxt = "拦网触球最多（%d 次；占一触有效样本 %s）。继续保持网前预判与手型；同时注意拦网后的落地保护和后场补位（站位补位不在回放数据中，属于训练原则建议）。" % [block_n, _pct(block_n, int(cur["first_n"]))]
			elif top_tag == "弹反爱好者":
				ftxt = "弹反 %d 次为最多。对快球继续用弹反可以抢节奏；但弹反后二传/第二触质量需要同步训练，避免只把球挡起却把组织难度留给队友。" % parry_n
			elif top_tag == "禁区内一触攻":
				var cust_n := int(fh.get("atk_first_no_parry", 0))
				ftxt = "禁区内一触攻 %d 次（来球速度达到弹反档位，但触球位置在“严禁弹反区域”，按规则不算弹反）。这类球应按普通一触攻/其他处理来读，不纳入弹反爱好者判断；如要练弹反，先在禁区外练习。" % cust_n
			elif top_tag == "摘球手":
				ftxt = "主动空中/地面摘球共 %d 次（空中 %d / 地面 %d），一触主动性是亮点。保持主动迎球；若本场被动接球 %d 次偏多，可继续练习“先判断落点再移动”。" % [active_n, int(fh.get("active_air", 0)), int(fh.get("active_ground", 0)), passive_n]
			elif top_tag == "被动接球":
				ftxt = "本场多数一触为被动接球（%d 次，无匹配的主动 dig 动作），未匹配到 dig 的接球 %d 次。建议训练时先追求站稳/低位迎球，再练主动空中或地面摘球，让第一触更容易转化为二传可用球。" % [passive_n, int(fh.get("unknown", 0))]
			elif top_tag == "未知":
				ftxt = "本场一触样本虽够，但多数为未知分类，建议参考 player_db 的原始一触口径，而非仅看本报告简化分类。"
			else:
				ftxt = "一触类型以 %s 为主。建议继续巩固该处理，并把第二触（%d 次）与后续进攻质量一起复盘。" % [top_tag, int(cur["second_n"])]
			hc.append({"category": "一触/防守", "title": ftitle, "text": ftxt + ("（注：本报告一触为简化分类：block/parry/atk_first_slow/atk_first_no_parry/主动摘球/被动接球/未知；不等同 player_db 的 defend/body 细分；弹反阈值/禁区按回放版本口径，详见数据缺口。）"), "evidence": _event_evidence_texts(raw, "dig", 2) + _event_evidence_texts(raw, "block", 1), "sample_n": int(cur["first_n"]), "confidence": "中（可信 dig 动作=%d；BA 简化一触分类）" % int(h["dig_actions"])})
		elif int(h["touches"].get("dig", 0)) > 0 or int(cur["first_n"]) == 0:
			var dig_touches := int(h["touches"].get("dig", 0))
			hc.append({"category": "一触/防守", "title": "%s：本场 dig 动作不可信/为 0，一触先不下结论" % raw, "text": "本场该玩家 dig 动作为 %d 条（可信 dig=%d），但规则上有 %d 次接球/防守类触球；dig=0 不等于没防守，可能是旧版自录缺失或未记录。建议用包含可信 dig 的录制（0.72.10+ 权威主机/自录，或 BR 0.4+ 权威自录）复测一传；本报告不把缺少 dig 的接球硬判成张臂/站定。" % [int(h["dig_actions"]), int(h["dig_actions"]), dig_touches], "evidence": _event_evidence_texts(raw, "dig", 2), "sample_n": dig_touches, "confidence": "高（数据缺口）"})
		# 5) second touch
		if int(cur["second_n"]) >= 5:
			var ss := int(cur["second_set"]); var sa := int(cur["second_atk"]); var set_share := float(cur["second_set_share"])
			var stitle := ""
			var stxt := ""
			if ss > sa:
				stitle = "%s：第二触以传球组织为主（传球 %d / 二触攻球 %d）" % [raw, ss, sa]
				stxt = "本场第二触多数用于传球（%s）。可在对手开始预判固定传球线路时，保留少量二触攻球作为牵制；注意二触攻球会改变全队第三触分工，建议与队友约好保护。" % _pct(ss, int(cur["second_n"]))
			elif sa > ss:
				stitle = "%s：第二触主动攻球占多数（二触攻球 %d / 传球 %d）" % [raw, sa, ss]
				stxt = "二触攻球是明显个人特点（%s）。继续发挥突然性，同时保留足够传球比例防止对手提前站好拦网；可把“什么一传质量下二触攻”写成明确规则来稳定选择。" % _pct(sa, int(cur["second_n"]))
			else:
				stitle = "%s：第二触传球与二触攻球各半（%d / %d）" % [raw, ss, sa]
				stxt = "分配较均衡，继续根据一传与对手拦网选择；可在关键分固定一个最有把握的方案。"
			hc.append({"category": "第二触", "title": stitle, "text": stxt, "evidence": _event_evidence_texts(raw, "set", 2) + _event_evidence_texts(raw, "second_atk", 1), "sample_n": int(cur["second_n"]), "confidence": "中（按实际触球 kind 归属）"})
		# 6) career tag consistency summary for this human
		var prof := _resolve_style(raw)
		if bool(prof.get("found", false)):
			var ok_dims: Array = []
			var diff_dims: Array = []
			var low_dims: Array = []
			for r in rows:
				if str(r["status"]) == "consistent": ok_dims.append(str(r["label"]))
				elif str(r["status"]) == "different": diff_dims.append(str(r["label"]))
				elif str(r["status"]) == "insufficient": low_dims.append(str(r["label"]))
			var ctext := "player_db 关联：%s（%s，%d 场样本；只读，不修改）。生涯标签：%s。" % [str(prof["canonical"]), str(prof["relation"]), int(prof["entry"].get("matches_n", 0)), _career_tag_brief(prof["entry"])]
			if not ok_dims.is_empty(): ctext += " 本场与生涯一致的方向：%s。" % "、".join(PackedStringArray(ok_dims))
			if not diff_dims.is_empty(): ctext += " 本场与生涯方向不同的方向：%s —— 单场样本受对手与换位影响，不构成改标签依据。" % "、".join(PackedStringArray(diff_dims))
			if not low_dims.is_empty(): ctext += " 本场样本不足/不可评的方向：%s。" % "、".join(PackedStringArray(low_dims))
			ctext += " 建议以 player_db 的长期多场标签为主，本场报告只作一次对局切片；若要更新风格，需要累积足够可信样本后在其数据库流程中重建。"
			hc.append({"category": "风格标签", "title": "%s 的生涯标签与本场对照（只读）" % raw, "text": ctext, "evidence": ["style_snapshot: %s；player_db 关联 %s" % [str(S.get("generated_at", "")), str(prof["canonical"])]], "sample_n": int(prof["entry"].get("matches_n", 0)), "confidence": "player_db 标签为长期样本；本场对照为规则推断"})
		else:
			hc.append({"category": "风格标签", "title": "%s：未收录于 player_db 快照，不贴生涯标签" % raw, "text": "本场可看直接得分、触球类型与落点等本场派生数据；没有长期样本就不贴“后场神偷/快攻手”等风格标签。若这是新玩家，可先在本地积累多场完整可信回放，再由 player_db 流程评估入库（本 mod 不会自动写库）。", "evidence": ["style_snapshot players=%d，生成时间 %s" % [S.get("players", {}).size(), str(S.get("generated_at", ""))]], "sample_n": 0, "confidence": "高（未收录）"})
		for c in hc:
			c["prio"] = _suggestion_prio(c)
		hc.sort_custom(func(x, y): return int(x["prio"]) > int(y["prio"]))
		by_human[raw] = hc
	if cards.is_empty() and by_human.is_empty():
		cards.append({"category": "复盘", "title": "本场可先看逐球时间轴与关键回合", "text": "没有足够的单场样本触发技法建议；先按时间轴复盘关键回合，不用单场强行下结论。", "evidence": ["总回合 %d" % int(summary.get("points_total", 0))], "sample_n": int(summary.get("points_total", 0)), "confidence": "高"})
	if not by_human.is_empty():
		var r := 0
		while cards.size() < 12:
			var added := false
			for h in HUMANS:
				var arr: Array = by_human.get(str(h["name"]), [])
				if r < arr.size():
					cards.append(arr[r])
					added = true
					if cards.size() >= 12: break
			if not added: break
			r += 1
	return cards.slice(0, 12)

func _suggestion_prio(c: Dictionary) -> int:
	var n := int(c.get("sample_n", 0))
	match str(c.get("category", "")):
		"进攻选择": return 120 + mini(n, 80)
		"一触/防守": return 96 + mini(n, 80)
		"终结落点": return 90 + mini(n * 3, 60)
		"第二触": return 78 + mini(n, 50)
		"节奏": return 66 + mini(n, 50)
		"风格标签": return 45 + mini(n, 20)
	return 40

func _atk_class_summary(attacks: Dictionary) -> String:
	var parts: Array = []
	for cls in ["Normal", "Kill", "CustomAngle", "HighPass", "HighUnPass", "Unknown"]:
		if int(attacks.get(cls, 0)) > 0:
			parts.append("%s %d" % [str(ATK_CLASS_CN.get(cls, cls)), int(attacks[cls])])
	return "、".join(PackedStringArray(parts)) if not parts.is_empty() else "无"

func _sum_kind(which: int) -> int:
	var n := 0
	for t in [1, 2]:
		var tt := _team(t)
		match which:
			0: n += int(tt.get("shoot", 0))
			1: n += int(tt.get("block", 0))
			2: n += int(tt.get("ace", 0))
			3: n += int(tt.get("other", 0))
	return n

func _score_point_text(pt: Dictionary) -> String:
	var sa = pt.get("score_after", {})
	var a := 0; var b := 0
	if sa is Dictionary:
		a = int(sa.get(1, sa.get("1", 0))); b = int(sa.get(2, sa.get("2", 0)))
	return "%d:%d" % [a, b]

func _point_score_before(pt: Dictionary) -> Array:
	var sb = pt.get("score_before", {})
	var a := 0; var b := 0
	if sb is Dictionary:
		a = int(sb.get(1, sb.get("1", 0))); b = int(sb.get(2, sb.get("2", 0)))
	return [a, b]

func _set_starter(a_idx: int, b_idx: int, seta: Dictionary, points: Array) -> Array:
	# estimate starting score for partial/start-mid sets from final observed score and recorded point wins
	var a0 := 0; var b0 := 0
	for pt in points:
		if int(pt.get("set_no", 1)) == int(seta.get("set_no", 1)):
			if int(pt.get("win_team", 0)) == 1: a0 += 1
			else: b0 += 1
	return [maxi(0, int(seta.get("a", a_idx)) - a0), maxi(0, int(seta.get("b", b_idx)) - b0)]

func _set_points(set_no: int) -> Array:
	var out: Array = []
	for pt in A.get("points", []):
		if int(pt.get("set_no", 1)) == set_no:
			out.append(pt)
	return out

func _score_svg(seta: Dictionary) -> String:
	var pts := _set_points(int(seta.get("set_no", 1)))
	var w := 720.0; var h := 150.0; var pl := 34.0; var pr := 42.0; var ptp := 14.0; var pb := 22.0
	var plot_w := w - pl - pr; var plot_h := h - ptp - pb
	var starter := _set_starter(0, 0, seta, pts)
	var a := int(starter[0]); var b := int(starter[1])
	var series_a: Array = [Vector2(0, a)]; var series_b: Array = [Vector2(0, b)]
	for i in range(pts.size()):
		var p: Dictionary = pts[i]
		if int(p.get("win_team", 0)) == 1: a += 1
		else: b += 1
		series_a.append(Vector2(i + 1, a)); series_b.append(Vector2(i + 1, b))
	var max_n := maxi(1, pts.size())
	var max_score := maxi(maxi(a, b), int(seta.get("a", 0)))
	max_score = maxi(max_score, int(seta.get("b", 0)))
	max_score = maxi(max_score, 1)
	var svg := "<svg viewBox=\"0 0 %.0f %.0f\" class=\"chart\" role=\"img\" aria-label=\"第%d局比分走势\">" % [w, h, int(seta.get("set_no", 1))]
	# grid + labels
	for g in range(0, 5):
		var gy: float = ptp + plot_h * (float(g) / 4.0)
		var val: int = int(round(float(max_score) * (1.0 - float(g) / 4.0)))
		svg += "<line x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"#d9e2ec\" stroke-width=\"1\"/><text x=\"%.1f\" y=\"%.1f\" font-size=\"10\" fill=\"#52606d\" text-anchor=\"end\">%d</text>" % [pl, gy, w - pr, gy, pl - 6.0, gy + 3.5, val]
	var x0 := pl
	var x1 := w - pr
	var y0 := ptp + plot_h
	svg += "<line x1=\"%.1f\" y1=\"%.1f\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"#9aa5b1\" stroke-width=\"1\"/>" % [x0, y0, x1, y0]
	svg += "<text x=\"%.1f\" y=\"%.1f\" font-size=\"10\" fill=\"#52606d\">回合 → 第%d局 开始 %d:%d → 结束 %d:%d</text>" % [pl, h - 5.0, int(seta.get("set_no", 1)), int(starter[0]), int(starter[1]), int(seta.get("a", 0)), int(seta.get("b", 0))]
	for arr in [[series_a, "#e4483c", "红方"], [series_b, "#2f6fed", "蓝方"]]:
		var ser: Array = arr[0]
		var cmd := ""
		for i in range(ser.size()):
			var v: Vector2 = ser[i]
			var px: float = x0 + plot_w * (float(v.x) / float(max_n))
			var py: float = y0 - plot_h * (float(v.y) / float(max_score))
			cmd += ("M" if i == 0 else "L") + "%.1f %.1f " % [px, py]
		svg += "<path d=\"%s\" fill=\"none\" stroke=\"%s\" stroke-width=\"3\" stroke-linejoin=\"round\" stroke-linecap=\"round\"/>" % [cmd, arr[1]]
		# end dot
		if not ser.is_empty():
			var ve: Vector2 = ser[ser.size() - 1]
			svg += "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"4\" fill=\"%s\"/>" % [x0 + plot_w * (float(ve.x) / float(max_n)), y0 - plot_h * (float(ve.y) / float(max_score)), arr[1]]
	svg += "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"4\" fill=\"#e4483c\"/><text x=\"%.1f\" y=\"%.1f\" font-size=\"11\" fill=\"#a22a22\">红方</text>" % [w - 66.0, 16.0, w - 58.0, 20.0]
	svg += "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"4\" fill=\"#2f6fed\"/><text x=\"%.1f\" y=\"%.1f\" font-size=\"11\" fill=\"#1d4ec4\">蓝方</text>" % [w - 66.0, 32.0, w - 58.0, 36.0]
	svg += "</svg>"
	return svg

func _set_stats(seta: Dictionary) -> Dictionary:
	var pts := _set_points(int(seta.get("set_no", 1)))
	var starter := _set_starter(0, 0, seta, pts)
	var a := int(starter[0]); var b := int(starter[1])
	var max_lead_a := 0; var max_lead_b := 0; var ties := 0; var lead_changes := 0; var prev_leader := 0
	if a > b: prev_leader = 1
	elif b > a: prev_leader = 2
	var run_team := 0; var run_n := 0; var max_run_team := 0; var max_run := 0
	for p in pts:
		if int(p.get("win_team", 0)) == 1: a += 1
		else: b += 1
		max_lead_a = maxi(max_lead_a, a - b); max_lead_b = maxi(max_lead_b, b - a)
		if a == b: ties += 1
		var leader := 0
		if a > b: leader = 1
		elif b > a: leader = 2
		if leader != 0 and prev_leader != 0 and leader != prev_leader: lead_changes += 1
		if leader != 0: prev_leader = leader
		var wt := int(p.get("win_team", 0))
		if wt == run_team: run_n += 1
		else: run_team = wt; run_n = 1
		if run_n > max_run: max_run = run_n; max_run_team = wt
	return {"max_lead_a": max_lead_a, "max_lead_b": max_lead_b, "ties": ties, "lead_changes": lead_changes, "max_run": max_run, "max_run_team": max_run_team, "recorded_points": pts.size(), "starter": starter}

func _key_moments() -> Array:
	var km: Array = []
	for pt in A.get("points", []):
		var tags: Array = []
		var imp := 0
		var win_t := int(pt.get("win_team", 0)); var lose_t := 3 - win_t
		var sb := _point_score_before(pt); var sa = pt.get("score_after", {})
		var before_w := int(sb[win_t - 1]); var before_l := int(sb[lose_t - 1])
		var after_w := int(sa.get(win_t, sa.get(str(win_t), 0))); var after_l := int(sa.get(lose_t, sa.get(str(lose_t), 0)))
		if bool(pt.get("is_set_ending", false)) or str(pt.get("main_event", "")) == "E18":
			tags.append("局末"); imp = maxi(imp, 100)
		if before_w < before_l and after_w > after_l:
			tags.append("反超"); imp = maxi(imp, 80)
		elif before_w == before_l and after_w > after_l:
			tags.append("取得领先"); imp = maxi(imp, 55)
		var tgt := int(pt.get("target", 25))
		if after_w >= tgt - 1 and after_l >= tgt - 1:
			tags.append("延长分区间"); imp = maxi(imp, 85)
		var tcount := int(pt.get("touch_end", 0)) - int(pt.get("touch_start", 0))
		var streak := int(pt.get("streak", 0))
		if streak >= 3:
			tags.append("连续得分×%d" % streak); imp = maxi(imp, 50 + mini(streak, 5) * 2)
		var kind := str(pt.get("kind", "other"))
		if kind == "ace": tags.append("发球直接得分/ACE类"); imp = maxi(imp, 70)
		elif kind == "block": tags.append("拦网得分"); imp = maxi(imp, 65)
		elif kind == "shoot": tags.append("扣球得分"); imp = maxi(imp, 40)
		else: tags.append("其他/未细分"); imp = maxi(imp, 30)
		if not tags.is_empty():
			var who := ""
			if str(pt.get("scorer_segment_id", "")) != "": who = _display_for_segment(str(pt["scorer_segment_id"]))
			km.append({"frame": int(pt.get("frame", 0)), "ms": int(pt.get("ms", 0)), "set_no": int(pt.get("set_no", 1)), "score": _score_point_text(pt), "win_team": win_t, "tags": tags, "importance": imp, "who": who, "kind": kind, "text": str(pt.get("main_text", "")), "touches": tcount})
	# perfect block successes as additional rally moments
	for r in A.get("key_moments", []):
		if str(r.get("event_id", "")) == "E11":
			km.append({"frame": int(r.get("frame", 0)), "ms": int(r.get("ms", 0)), "set_no": int(r.get("rally_id", 0)), "score": str(r.get("score", "")), "win_team": int(r.get("team", 0)), "tags": ["完美拦网触球(E11)"], "importance": 68, "who": "", "kind": "E11", "text": str(r.get("text", "")), "touches": 0})
	km.sort_custom(func(x, y): return int(x["importance"]) > int(y["importance"]) if int(x["importance"]) != int(y["importance"]) else int(x["frame"]) < int(y["frame"]))
	# keep all set-ending + top up to 16
	var out: Array = []
	for k in km:
		if out.size() < 16 or bool(k["tags"].has("局末")):
			out.append(k)
	out.sort_custom(func(x, y): return int(x["frame"]) < int(y["frame"]))
	return out

func _status_cn(status: String) -> String:
	match status:
		"consistent": return "方向一致"
		"different": return "方向不同"
		"insufficient": return "本场样本不足"
		"not_comparable": return "口径不可直接比较"
		"no_career_tag": return "生涯暂无标签"
	return status

# ---------------------------------------------------------------- build entry
func build(opts: Dictionary = {}) -> Dictionary:
	OPT = {"tone_mode": "hype_light_7_3", "rhythm": "ball", "generated_at": _now_iso(), "style": TONE_LABEL_FIXED}
	for k in opts:
		OPT[k] = opts[k]
	var profile_rows := {}
	var career_info: Array = []
	for h in HUMANS:
		var raw := str(h["name"])
		var prof := _resolve_style(raw)
		profile_rows[raw] = _compare_rows(h, prof)
		var ci := _career_matches(raw, prof)
		ci["raw_name"] = raw
		ci["rows"] = profile_rows[raw]
		ci["derived"] = _derive_current(h)
		career_info.append(ci)
	var suggestions := _build_suggestions(profile_rows)
	var kms := _key_moments()
	var title := "BetterAnalysis 赛后分析 · %s" % _replay_base()
	var report := {
		"ok": true, "schema": "ba_report/1", "report_version": REPORT_VERSION, "generated_at": str(OPT["generated_at"]),
		"title": title, "replay": _replay_base(), "tone_mode": "hype_light_7_3", "tone_label": TONE_LABEL_FIXED,
		"rhythm": str(OPT["rhythm"]), "style": str(OPT["style"]),
		"career": career_info, "profile_rows": profile_rows, "suggestions": suggestions, "key_moments": kms,
		"set_stats": _set_stats_all(), "quality_banner": _quality_banner(),
		"snapshot_generated_at": str(S.get("generated_at", "")), "snapshot_players": S.get("players", {}).size(), "snapshot_matches": int(S.get("valid_matches_n", 0)),
	}
	report["markdown"] = _render_md(report)
	report["html"] = _render_html(report)
	report["bbcode"] = _render_bbcode(report)
	report["plain"] = _render_plain(report)
	return report

func _set_stats_all() -> Array:
	var out: Array = []
	for s in A.get("sets", []):
		var st := _set_stats(s)
		var rec: Dictionary = (s as Dictionary).duplicate(true)
		for k in st: rec[k] = st[k]
		out.append(rec)
	return out

func _quality_banner() -> Dictionary:
	var q: Dictionary = A.get("quality", {})
	var s: Dictionary = A.get("summary", {})
	if not bool(q.get("has_humans", false)):
		return {"level": "warn", "text": "AI／训练性质：未发现真人座位，不做真人 player_db 标签对比", "detail": "本场仍可复盘 AI 的回合、得分构成与时间轴。"}
	if bool(q.get("multiple_reset_suspected", false)):
		return {"level": "bad", "text": "疑似混录/重开：局分或累计已赢局数在录制中回退，不用于跨段合计与风格结论", "detail": "建议拆成两段分别复盘；本报告保留过程时间轴并显式标注。"}
	if not bool(q.get("valid_for_style", false)):
		return {"level": "bad", "text": "残片/非有效对局：录制范围内无完整局结束，只作过程复盘", "detail": "请勿用本场下风格、趋势或选手对比结论。"}
	if bool(q.get("initial_score_nonzero", false)):
		return {"level": "info", "text": "局中开录/含录制前累计：首局与累计已赢局数并非从 0:0 开始", "detail": "报告只统计录制范围内可重建的回合；首局起始分、累计局分与个人累计需结合此前提阅读。"}
	if bool(q.get("truncated", false)):
		return {"level": "warn", "text": "回放标记为截断：末尾残局不计为完整局", "detail": "只统计录制到的得分，不推断最终胜负。"}
	return {"level": "ok", "text": "有效真人回放：已完成局与逐球事件均可对账", "detail": "仍请注意旧版录制没有 perfectBlock/部分 dig 字段的固有缺口。"}

# ---------------------------------------------------------------- renderers
func _render_md(R: Dictionary) -> String:
	var L: Array = []
	var s: Dictionary = A["summary"]; var q: Dictionary = A["quality"]; var m: Dictionary = A["meta"]
	L.append("# %s" % R["title"])
	L.append("")
	L.append("> 生成时间：%s ｜ 回放版本：%s ｜ 分析口径：BetterAnalysis %s（纯本地模板/数据，不联网）" % [R["generated_at"], str(s.get("version", "?")), REPORT_VERSION])
	L.append("> 回放文件：`%s`（%s，%s 包，%s → %s）" % [str(A.get("file_name", "")), _human_bytes(int(A.get("size_bytes", 0))), str(s.get("packets", 0)), _sec_text(float(s.get("duration_s", 0.0))), "SHA256 " + str(A.get("sha256", "")).substr(0, 16) + "…"])
	L.append("")
	L.append("## 0. 结论速览与数据可信度")
	L.append("")
	var banner: Dictionary = R["quality_banner"]
	L.append("**%s**" % ("⚠️ " + str(banner["text"]) if str(banner["level"]) != "ok" else "✅ " + str(banner["text"])))
	L.append("")
	L.append(str(banner["detail"]))
	L.append("")
	L.append("- 局分（录制内完整局）：%s；完整局 %d，观察到残局/分段 %d。" % [_observed_record_text(), int(s.get("sets_complete", 0)), int(s.get("sets_observed", 0))])
	L.append("- 录制范围内重建回合：**%d** 个；触球事件 %d 次；原始 atk/dig 动作 %d 条；完美拦网原始字段：成功 %d / 失败 %d。" % [int(s.get("points_total", 0)), int(s.get("touches_total", 0)), int(s.get("actions_total", 0)), int(s.get("pb_success", 0)), int(s.get("pb_failed", 0))])
	L.append("- 本报告所有回合/比分/得分增量来自 `.bin` 的 meta/packets 重建；风格标签只读 player_db 快照（%d 名玩家 / %d 场有效对局，快照生成 %s）。" % [int(R["snapshot_players"]), int(R["snapshot_matches"]), str(R["snapshot_generated_at"])])
	L.append("- 口吻：%s（固定；只影响解说文案，不影响任何统计）；回放节奏：%s。" % [TONE_LABEL_FIXED, ("逐球" if str(R["rhythm"]) == "ball" else "关键时刻")])
	L.append("")
	# quick verdict per human / AI
	L.append("### 双方一览")
	L.append("")
	L.append("| 队伍 | 录制内得分 | 扣球直接得分 | 拦网得分 | ACE/发球类 | 其他/未细分 | 触球合计 | 发球触球 | 二传触球 |")
	L.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
	for t in [1, 2]:
		var tt := _team(t)
		L.append("| %s | %d | %d | %d | %d | %d | %d | %d | %d |" % [_team_prefix(t), int(tt.get("points", 0)), int(tt.get("shoot", 0)), int(tt.get("block", 0)), int(tt.get("ace", 0)), int(tt.get("other", 0)), int(tt.get("touches", 0)), int(tt.get("serves", 0)), int(tt.get("sets", 0))])
	L.append("")
	if not HUMANS.is_empty():
		L.append("**双方真人（显示名保留回放当帧原文，player_db 别名只作关联说明）：**")
		L.append("")
		for h in HUMANS:
			var teams_txt: Array = []
			for t2 in h["teams"]: teams_txt.append(_team_prefix(int(t2)))
			var prof := _resolve_style(str(h["name"]))
			var rel := ("player_db 关联 **%s**（%s）" % [str(prof["canonical"]), str(prof["relation"])]) if bool(prof.get("found", false)) else "未收录于 player_db 快照"
			L.append("- **%s**（%s，槽位 %s）：直接得分 %d（扣球 %d + 拦网 %d + ACE/发球类 %d），触球 %d 次；%s。" % [str(h["name"]), "、".join(PackedStringArray(teams_txt)), "、".join(PackedStringArray(h["slots"].map(func(x): return str(x)))), int(h["points"]), int(h["shoot"]), int(h["block"]), int(h["ace"]), int(h["touches_total"]), rel])
		L.append("")
	else:
		L.append("本场无 seat=1 且有显示名的真人球员，全部按 AI/人机处理（不贴生涯标签）。")
		L.append("")
	L.append("### 本场可执行建议（先看这里）")
	L.append("")
	for i in range(R["suggestions"].size()):
		var sg: Dictionary = R["suggestions"][i]
		L.append("**建议 %d｜%s — %s**" % [i + 1, str(sg["category"]), str(sg["title"])])
		L.append("")
		L.append(str(sg["text"]))
		L.append("")
		L.append("- 样本：n=%s ｜ 可信度：%s ｜ 证据：%s" % [str(sg["sample_n"]), str(sg["confidence"]), "；".join(PackedStringArray(sg["evidence"]))])
		L.append("")
	# 1 score/sets
	L.append("## 1. 局分与比分走势")
	L.append("")
	if A["sets"].is_empty():
		L.append("未重建到任何局分/回合。")
	else:
		L.append("| 观察局序 | 红方 | 蓝方 | 胜方 | 是否完整 | 说明 | 结束帧 | 累计已赢局数（红:蓝） |")
		L.append("|---|---:|---:|---|---|---|---:|---|")
		for st in R["set_stats"]:
			var note := ""
			if bool(st.get("partial_start", false)): note += "局中/带累计开录；"
			if not bool(st.get("complete", false)): note += "残局，不推断最终胜负；"
			if bool(st.get("complete", false)) and str(st.get("source", "")) == "engine_total_increment": note += "由累计已赢局数增加推断/确认"
			var ta = st.get("totals_after", {})
			var t1 := int(ta.get("1", ta.get(1, 0))); var t2 := int(ta.get("2", ta.get(2, 0)))
			L.append("| 第%d局 | %d | %d | %s | %s | %s | f=%d | %d:%d |" % [int(st.get("set_no", 0)), int(st.get("a", 0)), int(st.get("b", 0)), (("红方" if int(st.get("winner", 0)) == 1 else "蓝方") if int(st.get("winner", 0)) != 0 else "—"), ("完整" if bool(st.get("complete", false)) else "残局"), (note.strip_edges() if note.strip_edges() != "" else "—"), int(st.get("end_frame", 0)), t1, t2])
		L.append("")
		L.append("**说明：** “累计已赢局数”直接取回放 `Game.score` 的累计值；若局中开录可能包含录制前已赢局。不对赛点、整场结束或冠军做判断。")
		L.append("")
		L.append("### 每局比分走势要点")
		L.append("")
		L.append("| 局 | 回合数（录制内） | 红方最大领先 | 蓝方最大领先 | 平分次数 | 领先易手 | 最长连续得分 | 开局→结束 |")
		L.append("|---|---:|---:|---:|---:|---:|---|---|")
		for st2 in R["set_stats"]:
			L.append("| 第%d局 | %d | %d | %d | %d | %d | %s×%d | %d:%d → %d:%d |" % [int(st2.get("set_no", 0)), int(st2.get("recorded_points", 0)), int(st2.get("max_lead_a", 0)), int(st2.get("max_lead_b", 0)), int(st2.get("ties", 0)), int(st2.get("lead_changes", 0)), ("红方" if int(st2.get("max_run_team", 0)) == 1 else "蓝方"), int(st2.get("max_run", 0)), int(st2["starter"][0]), int(st2["starter"][1]), int(st2.get("a", 0)), int(st2.get("b", 0))])
		L.append("")
		L.append("> 平分/领先易手基于录制范围内逐分重建；局中开录时不含开录前已发生的走势。HTML 报告附带每局双线走势图（SVG，自包含）。")
		L.append("")
	# 2 rally timeline
	L.append("## 2. 逐球 / Rally 时间轴（录制范围内全部回合）")
	L.append("")
	L.append("| # | 局 | 时间 | 帧 | 比分（红:蓝） | 获分方 | 方式 | 触球 | 得分归属 / 解说主句 |")
	L.append("|---:|---:|---:|---:|---|---|---|---:|---|")
	var idx := 0
	for pt in A.get("points", []):
		idx += 1
		var kind := str(pt.get("kind", "other"))
		var kind_cn: String = str({"ace": "发球直接得分/ACE类", "block": "拦网得分", "shoot": "扣球直接得分", "other": "其他/未细分"}.get(kind, kind))
		if bool(pt.get("is_set_ending", false)): kind_cn += "（局末）"
		var tcnt := int(pt.get("touch_end", 0)) - int(pt.get("touch_start", 0))
		var who := _display_for_segment(str(pt.get("scorer_segment_id", ""))) if str(pt.get("scorer_segment_id", "")) != "" else "—"
		var main_txt := str(pt.get("main_text", ""))
		if bool(pt.get("is_set_ending", false)) and main_txt == "":
			main_txt = "局末，累计局分更新"
		L.append("| %d | %d | %s | %d | %s | %s | %s | %d | %s：%s |" % [idx, int(pt.get("set_no", 1)), _mmss(float(pt.get("ms", 0))), int(pt.get("frame", 0)), _score_point_text(pt), _team_prefix(int(pt.get("win_team", 0))), kind_cn, tcnt, _md_cell(who), _md_cell(main_txt)])
	L.append("")
	L.append("> 时间从回放首帧起算（回放物理帧/60）；方式由 `aceScore/shootScore/blockScore` 增量与触球链推断；其他/未细分为计数增量未能归入 ACE/扣球/拦网的得分（可能是对方失误等，不细分、不归因）。完整事件/证据帧见 JSON/HTML 数据说明。")
	L.append("")
	# 3 key moments
	L.append("## 3. 关键分与关键时刻")
	L.append("")
	L.append("| 帧 | 局 | 比分 | 标签 | 归属 | 解说 |")
	L.append("|---:|---:|---|---|---|---|")
	for km in R["key_moments"]:
		L.append("| %d | %s | %s | %s | %s | %s |" % [int(km["frame"]), ("第%d局" % int(km["set_no"])) if str(km["kind"]) != "E11" else "—", str(km["score"]) if str(km["score"]) != "" else "—", _md_cell("、".join(PackedStringArray(km["tags"]))), _md_cell(str(km["who"]) if str(km["who"]) != "" else "—"), _md_cell(km["text"])])
	if R["key_moments"].is_empty(): L.append("| — | — | — | — | — | 未重建到关键分 |")
	L.append("")
	L.append("> 关键分筛选：局末/延长分区间/反超或取得领先/连续得分≥3/ACE/拦网得分/完美拦网触球（E11，时机命中≠拦网得分）；表中最多展示最重要的 16 条（局末必列），完整逐分见时间轴。不推断赛点/冠军点。")
	L.append("")
	# 4 players
	L.append("## 4. 双方玩家与数据")
	L.append("")
	for t in [1, 2]:
		L.append("### %s（队伍%d）" % [_team_prefix(t), t])
		L.append("")
		L.append("| 槽位 | 玩家（回放当帧显示名/人机） | 身份 | 直接得分（扣/拦/ACE） | 触球合计 | 攻球触球 | 发球触球 | 二传/第二触 | 拦网触球 | 一触有效 | 落点（前/中/后） | 原始 atk 动作 | 可信 dig |")
		L.append("|---|---|---|---:|---:|---:|---:|---:|---:|---:|---|---:|---:|")
		for p in A.get("players", []):
			if not (bool(p.get("is_human", false)) and int(p["team"]) == t):
				continue
			var lp := int(p["landing"].get("front", 0)); var lm := int(p["landing"].get("mid", 0)); var lb := int(p["landing"].get("back", 0))
			L.append("| %d | %s | 真人 | %s | %d | %d | %d | %d | %d | %d | %d/%d/%d | %d | %d |" % [int(p["slot"]), _md_cell(str(p["name"])), "%d（%d/%d/%d）" % [int(p["points"]), int(p["shoot"]), int(p["block"]), int(p["ace"])], int(p["touches_total"]), int(p["attack_touches"]), int(p["touches"].get("serve", 0)), int(p["second"].get("set", 0)) + int(p["second"].get("second_atk", 0)), int(p["block_touches"]), int(p["first_total"]), lp, lm, lb, int(p["swing_attempts"]), int(p["dig_actions"])])
		for p in A.get("players", []):
			if bool(p.get("is_human", false)) or int(p["team"]) != t:
				continue
			var lp2 := int(p["landing"].get("front", 0)); var lm2 := int(p["landing"].get("mid", 0)); var lb2 := int(p["landing"].get("back", 0))
			var is_ai := int(p.get("seat", 0)) == 0 or str(p.get("role", "")) != ""
			var label := ("人机" + str(p["role"])) if int(p.get("seat", 0)) != 1 else "空位/未激活"
			if int(p["touches_total"]) == 0 and int(p["points"]) == 0 and int(p["dig_actions"]) == 0:
				continue
			L.append("| %d | %s | 人机 | %s | %d | %d | %d | %d | %d | — | %d/%d/%d | %d | — |" % [int(p["slot"]), label, "%d（%d/%d/%d）" % [int(p["points"]), int(p["shoot"]), int(p["block"]), int(p["ace"])], int(p["touches_total"]), int(p["attack_touches"]), int(p["touches"].get("serve", 0)), int(p["second"].get("set", 0)) + int(p["second"].get("second_atk", 0)), int(p["block_touches"]), lp2, lm2, lb2, int(p["swing_attempts"])])
		L.append("")
	L.append("> 统计口径：直接得分=回放计数器 ACE/扣球/拦网的正增量按当帧动作人归属；触球=实际改变触球人（`ball.atker`）的触球链快照，不把 atk 按钮动作当触球；槽位换人/换位按事件当帧 `(team, slot)` 与姓名/座位快照切成时间段，表格按槽位展示各段（同槽多段会分行），跨槽同一显示名在建议/风格对照中合并。")
	L.append("")
	# 4.5 special factors
	for _sfl in _sf_md_lines():
		L.append(_sfl)
	L.append("")
	# 5 style comparison
	L.append("## 5. 选手对比与风格标签（只读 player_db 快照）")
	L.append("")
	if A["roster"]["changes"]:
		L.append("**阵容/槽位变化（%d 次；按事件当帧记录，不改写回放）：** " % A["roster"]["changes"].size())
		var ch_parts: Array = []
		for ch in A["roster"]["changes"].slice(0, 24):
			ch_parts.append("f=%d %s槽%d → %s（%s）" % [int(ch["frame"]), _team_prefix(int(ch["team"])), int(ch["slot"]), (str(ch["name"]) if bool(ch["is_human"]) else "人机/空位"), ("真人" if bool(ch["is_human"]) else "非真人")])
		L.append("；".join(PackedStringArray(ch_parts)) + ("；…（共 %d 条）" % A["roster"]["changes"].size() if A["roster"]["changes"].size() > 24 else ""))
		L.append("")
	if R["career"].is_empty():
		L.append("本场无真人球员：所有槽位按人机/空位处理，不参与玩家风格标签对比。AI 的得分/触球数据见上一节。")
		L.append("")
	else:
		for ci in R["career"]:
			L.append("### %s" % str(ci["raw_name"]))
			L.append("")
			var h2: Dictionary = HUMAN_BY.get(str(ci["raw_name"]), {})
			if bool(ci["found"]):
				var entry: Dictionary = ci["entry"]
				L.append("- **player_db 关联**：%s（%s）；生涯样本场次：%d（可信 dig 场 %d / 不可信 %d）；角色：%s（角色分布 %s）。" % [str(ci["canonical"]), str(ci["relation"]), int(entry.get("matches_n", 0)), int(entry.get("trusted_matches_n", 0)), int(entry.get("untrusted_matches_n", 0)), str(entry.get("role_cn", "")), _kv_text(entry.get("role_mix", {}))])
				L.append("- **生涯标签（只读）**：%s。" % _career_tag_brief(entry))
				L.append("- **本报告显示名**：`%s`（回放原文；未用别名替换）。" % str(ci["raw_name"]))
				if bool(ci["in_db_match"]):
					L.append("- **该场在 player_db 的单场标签（只读）**：%s。" % _tags_one_line(ci["per_match_tags"]))
				else:
					L.append("- 本场（`%s`）未作为独立单场出现在快照的 per_match_tags 中：使用长期标签对照，不把本场当作已入库样本。" % str(ci["match_id"]))
			else:
				L.append("- **player_db 关联**：未收录于快照（无长期样本）；不贴任何生涯风格标签。本场派生数据仍列在下方。")
			L.append("")
			L.append("**本场派生数据（BA 规则推断口径）**")
			L.append("")
			if not h2.is_empty():
				L.append("- 触球：%d 次（%s）。" % [int(h2["touches_total"]), _touches_brief(h2["touches"])])
				L.append("- 攻球触球：%d 次；类型：%s；击球点：前场 %d / 中场 %d / 后场 %d；节奏：快 %d / 慢 %d。" % [int(h2["attack_touches"]), _atk_class_summary(h2["attacks"]), int(h2["atk_origin"].get("front", 0)), int(h2["atk_origin"].get("mid", 0)), int(h2["atk_origin"].get("back", 0)), int(h2["tempo"].get("fast", 0)), int(h2["tempo"].get("slow", 0))])
				L.append("- 一触/防守：dig 动作（可信/未验证）%d/%d；一触有效 %d；简化分类：%s。" % [int(h2["dig_actions"]), int(h2["dig_actions_unverified"]), int(h2["first_total"]), _handling_brief(h2["first_handling"])])
				L.append("- 第二触：传球 %d / 二触攻球 %d；扣球得分落点：前场 %d / 中场 %d / 后场 %d；球速近似均值 %s（n=%d）。" % [int(h2["second"].get("set", 0)), int(h2["second"].get("second_atk", 0)), int(h2["landing"].get("front", 0)), int(h2["landing"].get("mid", 0)), int(h2["landing"].get("back", 0)), _num(h2["speed_mean"], 0), int(h2["speed_n"])])
			if bool(ci["found"]):
				L.append("")
				L.append("**本场 vs 生涯标签对照**")
				L.append("")
				L.append("| 维度 | 生涯标签（player_db，只读） | 生涯支持样本 | 本场派生（BA 规则） | 本场样本 / 门槛 | 对照结论 |")
				L.append("|---|---|---|---|---:|---|")
				for row in ci["rows"]:
					L.append("| %s | %s | %s | %s | %d / %d | **%s**：%s |" % [str(row["label"]), _md_cell(row["career_text"]), _md_cell(row["support"]), _md_cell(row["current_dir"]), int(row["current_n"]), int(row["threshold"]), _status_cn(str(row["status"])), _md_cell(row["note"])])
				L.append("")
				L.append("> 门槛来源：player_db `tag_rules.json`（随快照固定）；本场方向只是 BA 按同一思路做的规则近似，细节口径可能不同（尤其一触、球速、落点），不替代 player_db 的正式重建/入库，也不会修改 player_db。")
				L.append("")
		L.append("### 真人选手横向对比（本场派生）")
		L.append("")
		L.append("| 选手（原文） | 所属 | 直接得分 | 扣球直接得分/攻球触球 | 落点首位 | 节奏快占比 | 一触有效 | 可信 dig |")
		L.append("|---|---|---:|---:|---|---:|---:|---:|")
		for h3 in HUMANS:
			var cur3 := _derive_current(h3)
			var tm: Array = []
			for t3 in h3["teams"]: tm.append(_team_prefix(int(t3)))
			L.append("| %s | %s | %d | %d/%d（%s） | %s | %s | %s | %d |" % [_md_cell(str(h3["name"])), "、".join(PackedStringArray(tm)), int(h3["points"]), int(h3["shoot"]), int(h3["attack_touches"]), _pct(int(h3["shoot"]), int(h3["attack_touches"])), (ZONE_CN.get(str(cur3["landing_top"]), "—") + "（" + str(int(cur3["landing_top_n"])) + "/" + str(int(cur3["landing_n"])) + "）") if int(cur3["landing_n"]) > 0 else "—", _pct(int(h3["tempo"].get("fast", 0)), int(cur3["tempo_n"])), ("%d（%s）" % [int(cur3["first_n"]), str(cur3["first_derived_tag"])]) if bool(cur3["first_trusted"]) and int(cur3["first_n"]) > 0 else ("—（dig不可信）" if int(h3["touches"].get("dig", 0)) > 0 else "—"), int(h3["dig_actions"])])
		L.append("")
		L.append("> 横向对比只列本场事实；不同对手、不同录制缺口、不同样本量下不直接给选手排强弱名次。")
		L.append("")
	# 6 data gaps
	L.append("## 6. 数据缺口与口径说明")
	L.append("")
	for g in A.get("gaps", []):
		L.append("- %s" % str(g))
	L.append("- 回放：%s ｜ recorded_at=%s ｜ format=%s ｜ map=%s ｜ packets=%d ｜ 录制时长=%s ｜ 本局目标分=%d ｜ 累计结束目标分字段=%d（仅记录原值，不作为赛制/赛点判断依据）。" % [str(A["meta"].get("version", "?")), str(A["meta"].get("recorded_at", "")), str(A["meta"].get("format", "")), str(A["meta"].get("map", "")), int(A["meta"].get("packets", 0)), _sec_text(float(s.get("duration_s", 0.0))), int(A["meta"].get("target", 25)), int(A["meta"].get("total_target_score", 0))])
	L.append("- 分析性能：本报告在后台线程生成，耗时约 %d ms（含文件读取/校验/重建/统计；不计主线程 UI 渲染）。" % int(A.get("timing", {}).get("total_ms", A.get("timing", {}).get("analysis_ms", 0))))
	L.append("- 原始 SHA256：`%s`。" % str(A.get("sha256", "")))
	L.append("")
	L.append("---")
	L.append("*BetterAnalysis %s · 纯本地模板解说与赛后分析；不联网、不需要 API key；不修改游戏状态、不修改 player_db；帧号/时间以回放物理帧为准。*" % REPORT_VERSION)
	L.append("")
	return "\n".join(PackedStringArray(L))

func _human_bytes(n: int) -> String:
	if n >= 1073741824: return "%.2f GiB" % (float(n) / 1073741824.0)
	if n >= 1048576: return "%.1f MiB" % (float(n) / 1048576.0)
	if n >= 1024: return "%.1f KiB" % (float(n) / 1024.0)
	return "%d B" % n

func _sec_text(sec: float) -> String:
	var s := int(round(sec))
	return "%d分%02d秒" % [s / 60, s % 60]

func _kv_text(d: Dictionary) -> String:
	var parts: Array = []
	for k in d:
		parts.append("%s %s" % [str(k), str(d[k])])
	return "、".join(PackedStringArray(parts))

func _touches_brief(t: Dictionary) -> String:
	var parts: Array = []
	for k in ["serve", "dig", "atk_first", "set", "attack", "second_atk", "block", "third_other", "other"]:
		var v := int(t.get(k, 0))
		if v > 0:
			parts.append("%s %d" % [{"serve": "发球", "dig": "接球/防守", "atk_first": "一触攻球", "set": "二传", "attack": "三触攻球", "second_atk": "二触攻球", "block": "拦网触球", "third_other": "第三触其他", "other": "其他"}.get(k, k), v])
	return "、".join(PackedStringArray(parts)) if not parts.is_empty() else "无触球"

func _handling_brief(fh: Dictionary) -> String:
	var parts: Array = []
	for k in ["block", "parry", "atk_first_slow", "atk_first_no_parry", "active_air", "active_ground", "passive", "unknown", "defend", "body"]:
		var v := int(fh.get(k, 0))
		if v > 0: parts.append("%s %d" % [str(HANDLING_CN.get(k, k)), v])
	return "、".join(PackedStringArray(parts)) if not parts.is_empty() else "无"

func _tags_one_line(t: Dictionary) -> String:
	var parts: Array = []
	for d in DIM_ORDER:
		var arr = t.get(d, [])
		if arr is Array and not arr.is_empty():
			parts.append("%s：%s" % [str(DIM_LABEL[d]), "、".join(PackedStringArray(arr))])
		else:
			parts.append("%s：—" % str(DIM_LABEL[d]))
	return "；".join(PackedStringArray(parts))

func _observed_record_text() -> String:
	var parts: Array = []
	for st in A.get("sets", []):
		var w := int(st.get("winner", 0))
		var mark := ""
		if bool(st.get("partial_start", false)): mark += "（首局含录制前进展）"
		if not bool(st.get("complete", false)): mark += "（残局）"
		parts.append("%d:%d%s" % [int(st.get("a", 0)), int(st.get("b", 0)), mark])
	if parts.is_empty(): return "未重建到局分"
	return "；".join(PackedStringArray(parts))

func _render_html(R: Dictionary) -> String:
	var s: Dictionary = A["summary"]
	var q: Dictionary = A["quality"]
	var banner: Dictionary = R["quality_banner"]
	var H: Array = []
	H.append("<!DOCTYPE html>")
	H.append("<html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">")
	H.append("<title>%s</title>" % _esc(R["title"]))
	H.append("<style>")
	H.append(":root{--ink:#17212b;--muted:#5b6775;--line:#dde5ee;--bg:#f3f6fa;--card:#ffffff;--red:#d93a32;--blue:#2f6fed;--navy:#101b2d;--acc:#e85d3f;--ok:#147d64;--warn:#9a6400;--bad:#a52a2a}")
	H.append("*{box-sizing:border-box}html{scroll-behavior:smooth}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.72 -apple-system,BlinkMacSystemFont,'Segoe UI','Microsoft YaHei','PingFang SC','Noto Sans CJK SC',sans-serif}")
	H.append(".wrap{max-width:1120px;margin:0 auto;padding:22px 16px 48px}.hero{background:linear-gradient(135deg,#0e1726 0%,#18263a 55%,#2a1a1d 100%);color:#fff;border-radius:20px;padding:28px 28px 22px;box-shadow:0 12px 32px rgba(16,27,45,.22);position:relative;overflow:hidden}")
	H.append(".hero:after{content:'';position:absolute;right:-70px;top:-80px;width:280px;height:280px;border-radius:50%;background:radial-gradient(circle,rgba(232,93,63,.42),transparent 68%)}")
	H.append(".eyebrow{letter-spacing:.16em;text-transform:uppercase;font-size:12px;color:#ffb9a7;font-weight:700}.hero h1{margin:6px 0 10px;font-size:28px;line-height:1.28}.hero .meta{color:#c8d4e3;font-size:13px;word-break:break-all;position:relative;z-index:1}")
	H.append(".badges{display:flex;flex-wrap:wrap;gap:8px;margin-top:14px;position:relative;z-index:1}.badge{display:inline-block;padding:4px 11px;border-radius:999px;font-size:12px;font-weight:700;background:rgba(255,255,255,.12);border:1px solid rgba(255,255,255,.2);color:#fff}")
	H.append(".banner{margin:16px 0 0;border-radius:14px;padding:13px 16px;display:flex;gap:10px;align-items:flex-start;font-weight:600}.banner small{display:block;font-weight:400;color:var(--muted);margin-top:2px}")
	H.append(".banner.ok{background:#e9f7f1;border:1px solid #b9e5d6;color:#0d5e4a}.banner.info{background:#eaf2ff;border:1px solid #c5d8ff;color:#1949a8}.banner.warn{background:#fff7e6;border:1px solid #f4d9a4;color:#7a5100}.banner.bad{background:#fdecec;border:1px solid #f3b8b8;color:#8d2020}")
	H.append(".grid{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:12px;margin:16px 0 0}.stat{background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.14);border-radius:14px;padding:10px 12px}.stat b{display:block;font-size:21px;line-height:1.25}.stat span{font-size:12px;color:#c8d4e3}")
	H.append("section{background:var(--card);border:1px solid var(--line);border-radius:18px;padding:20px 22px;margin-top:18px;box-shadow:0 6px 18px rgba(23,33,43,.045)}h2{font-size:20px;margin:0 0 12px;line-height:1.35;display:flex;align-items:center;gap:9px}h2 .num{display:inline-flex;align-items:center;justify-content:center;width:28px;height:28px;border-radius:9px;background:var(--navy);color:#fff;font-size:13px;flex:none}h3{font-size:16px;margin:18px 0 8px}p{margin:8px 0}.muted{color:var(--muted)}.small{font-size:12.5px}")
	H.append(".tablewrap{overflow-x:auto;border:1px solid var(--line);border-radius:12px}table{border-collapse:collapse;width:100%;font-size:13.5px;min-width:620px}th,td{padding:8px 10px;border-bottom:1px solid #edf1f6;text-align:left;vertical-align:top}th{background:#f1f5fa;color:#344255;font-weight:700;white-space:nowrap}tr:last-child td{border-bottom:none}tbody tr:hover{background:#fafcff}td.num,th.num{text-align:right;font-variant-numeric:tabular-nums}")
	H.append(".scroll{max-height:560px;overflow:auto;border:1px solid var(--line);border-radius:12px}.scroll table{min-width:760px}.scroll thead th{position:sticky;top:0;z-index:1;box-shadow:inset 0 -1px 0 var(--line)}")
	H.append(".pill{display:inline-block;padding:2px 8px;border-radius:999px;font-size:12px;font-weight:600;margin:1px 3px 1px 0;background:#eef3fa;color:#31445e;border:1px solid #dbe5f1}.pill.red{background:#fff0ee;border-color:#f6c9c4;color:#9e2a23}.pill.blue{background:#edf3ff;border-color:#c6d8fa;color:#1f4eb2}.pill.green{background:#eaf8f1;border-color:#b9e4cf;color:#126149}.pill.warn{background:#fff6e2;border-color:#f1d49a;color:#805400}.pill.bad{background:#fdecec;border-color:#f2b9b9;color:#8e2020}")
	H.append(".teams{display:grid;grid-template-columns:1fr 1fr;gap:14px}.teamcard{border:1px solid var(--line);border-radius:14px;padding:12px 14px;background:#fbfcfe}.teamcard.red{border-top:4px solid var(--red)}.teamcard.blue{border-top:4px solid var(--blue)}.teamcard h4{margin:0 0 6px;font-size:15px}.teamscore{font-size:28px;font-weight:800;line-height:1.2}.teamscore small{font-size:12px;color:var(--muted);font-weight:500}")
	H.append(".sug{border:1px solid var(--line);border-left:4px solid var(--acc);border-radius:12px;padding:12px 14px;margin:10px 0;background:#fffdfb}.sug .cat{font-size:11.5px;font-weight:800;letter-spacing:.06em;color:#a5402a;text-transform:uppercase}.sug h4{margin:3px 0 6px;font-size:15px;line-height:1.5}.sug p{margin:4px 0;font-size:14px}.sug .ev{font-size:12.5px;color:var(--muted);margin-top:6px;word-break:break-word}")
	H.append(".chart{width:100%;height:auto;display:block;background:#fff;border:1px solid var(--line);border-radius:12px;margin:8px 0 12px}.chartrow{display:grid;grid-template-columns:1fr 1fr;gap:12px}.chartbox{border:1px solid var(--line);border-radius:12px;padding:8px 10px;background:#fbfcfe}.chartbox h4{margin:2px 0 4px;font-size:13px}")
	H.append(".career{border:1px solid var(--line);border-radius:14px;padding:14px 16px;margin:12px 0;background:#fbfcfe}.career h3{margin:0 0 6px}.tagline{margin:6px 0}.status{font-size:12px;font-weight:700;white-space:nowrap}.status.consistent{color:var(--ok)}.status.different{color:var(--warn)}.status.insufficient,.status.not_comparable,.status.no_career_tag{color:var(--muted)}")
	H.append("ul.gaps{margin:8px 0;padding-left:20px}ul.gaps li{margin:5px 0}footer{text-align:center;color:var(--muted);font-size:12px;margin-top:22px;line-height:1.8}code{background:#eef2f7;border-radius:5px;padding:1px 5px;font-size:.92em;word-break:break-all}")
	H.append(".hero code{background:rgba(255,255,255,.13);color:#e6eef8}")
	H.append("@media(max-width:820px){.grid{grid-template-columns:repeat(2,1fr)}.teams,.chartrow{grid-template-columns:1fr}.hero{padding:22px 18px 18px}.hero h1{font-size:22px}section{padding:16px 14px}.wrap{padding:12px 9px 32px}}")
	H.append("@media print{body{background:#fff}.wrap{max-width:none;padding:0}.hero{box-shadow:none;border-radius:0}section{box-shadow:none;break-inside:avoid}.scroll{max-height:none;overflow:visible}.sug,.career{break-inside:avoid}}")
	H.append("</style></head><body><div class=\"wrap\">")
	H.append("<header class=\"hero\"><div class=\"eyebrow\">BetterAnalysis · 赛后分析报告</div><h1>%s</h1>" % _esc(R["title"]))
	H.append("<div class=\"meta\">回放 <b>%s</b> ｜ 录制版本 %s ｜ 录制时间 %s ｜ 分析 %d 包 / %s ｜ SHA256 <code>%s…</code></div>" % [_esc(str(A.get("file_name", ""))), _esc(str(s.get("version", "?"))), _esc(str(s.get("recorded_at", ""))), int(s.get("packets", 0)), _esc(_sec_text(float(s.get("duration_s", 0.0)))), _esc(str(A.get("sha256", "")).substr(0, 20))])
	H.append("<div class=\"badges\"><span class=\"badge\">生成 %s</span><span class=\"badge\">口吻：%s</span><span class=\"badge\">节奏：%s</span><span class=\"badge\">纯本地 · 无联网 · 只读 player_db</span></div>" % [_esc(str(R["generated_at"])), _esc(str(R["tone_label"])), ("逐球" if str(R["rhythm"]) == "ball" else "关键时刻")])
	H.append("<div class=\"grid\"><div class=\"stat\"><b>%d</b><span>重建回合（录制内）</span></div><div class=\"stat\"><b>%d</b><span>触球事件</span></div><div class=\"stat\"><b>%d / %d</b><span>完整局 / 观察局段</span></div><div class=\"stat\"><b>%d</b><span>完美拦网触球（原始字段）</span></div></div></header>" % [int(s.get("points_total", 0)), int(s.get("touches_total", 0)), int(s.get("sets_complete", 0)), int(s.get("sets_observed", 0)), int(s.get("pb_success", 0))])
	var lvl := str(banner["level"])
	H.append("<div class=\"banner %s\"><div><div>%s %s</div><small>%s</small></div></div>" % [_esc(lvl), ("✅" if lvl == "ok" else ("ℹ️" if lvl == "info" else "⚠️")), _esc(str(banner["text"])), _esc(str(banner["detail"]))])
	# 0 suggestions + snapshot
	H.append("<section><h2><span class=\"num\">0</span>结论速览与可执行建议</h2>")
	H.append("<div class=\"teams\">")
	for t in [1, 2]:
		var tt := _team(t)
		H.append("<div class=\"teamcard %s\"><h4>%s ｜ 录制内得分</h4><div class=\"teamscore\">%d <small>分（扣球 %d · 拦网 %d · ACE/发球类 %d · 其他/未细分 %d）</small></div><div class=\"small muted\">触球 %d 次；发球触球 %d；二传触球 %d。</div></div>" % [("red" if t == 1 else "blue"), _esc(_team_prefix(t)), int(tt.get("points", 0)), int(tt.get("shoot", 0)), int(tt.get("block", 0)), int(tt.get("ace", 0)), int(tt.get("other", 0)), int(tt.get("touches", 0)), int(tt.get("serves", 0)), int(tt.get("sets", 0))])
	H.append("</div>")
	H.append("<p class=\"small muted\">风格标签只读 player_db 快照：%d 名玩家 / %d 场有效对局（快照生成 %s）。本报告不写入数据库、不联网、不修改游戏状态。</p>" % [int(R["snapshot_players"]), int(R["snapshot_matches"]), _esc(str(R["snapshot_generated_at"]))])
	for i in range(R["suggestions"].size()):
		var sg: Dictionary = R["suggestions"][i]
		H.append("<div class=\"sug\"><div class=\"cat\">建议 %d · %s</div><h4>%s</h4><p>%s</p><div class=\"ev\">样本 n=%s ｜ 可信度：%s ｜ 证据：%s</div></div>" % [i + 1, _esc(str(sg["category"])), _esc(str(sg["title"])), _esc(str(sg["text"])), _esc(str(sg["sample_n"])), _esc(str(sg["confidence"])), _esc("；".join(PackedStringArray(sg["evidence"])))])
	H.append("</section>")
	# 1 sets + charts
	H.append("<section><h2><span class=\"num\">1</span>局分与比分走势</h2>")
	H.append("<p>%s</p>" % _esc("局分（录制内）：" + _observed_record_text()))
	H.append("<div class=\"tablewrap\"><table><thead><tr><th>观察局序</th><th class=\"num\">红方</th><th class=\"num\">蓝方</th><th>胜方</th><th>状态</th><th>说明</th><th class=\"num\">结束帧</th><th>累计已赢局数</th><th class=\"num\">最大领先（红/蓝）</th><th class=\"num\">平分</th><th class=\"num\">领先易手</th><th>最长连续得分</th></tr></thead><tbody>")
	for st in R["set_stats"]:
		var note := ""
		if bool(st.get("partial_start", false)): note += "局中/带累计开录；"
		if not bool(st.get("complete", false)): note += "残局，不推断最终胜负；"
		if bool(st.get("complete", false)): note += "累计已赢局数增加触发/确认"
		var ta = st.get("totals_after", {})
		H.append("<tr><td>第%d局</td><td class=\"num\"><b>%d</b></td><td class=\"num\"><b>%d</b></td><td>%s</td><td>%s</td><td class=\"small\">%s</td><td class=\"num\">%d</td><td>%d : %d</td><td class=\"num\">%d / %d</td><td class=\"num\">%d</td><td class=\"num\">%d</td><td>%s × %d</td></tr>" % [int(st.get("set_no", 0)), int(st.get("a", 0)), int(st.get("b", 0)), (("红方" if int(st.get("winner", 0)) == 1 else "蓝方") if int(st.get("winner", 0)) != 0 else "—"), ("完整" if bool(st.get("complete", false)) else "残局"), _esc(note.strip_edges()), int(st.get("end_frame", 0)), int(ta.get("1", ta.get(1, 0))), int(ta.get("2", ta.get(2, 0))), int(st.get("max_lead_a", 0)), int(st.get("max_lead_b", 0)), int(st.get("ties", 0)), int(st.get("lead_changes", 0)), ("红方" if int(st.get("max_run_team", 0)) == 1 else "蓝方"), int(st.get("max_run", 0))])
	H.append("</tbody></table></div>")
	H.append("<p class=\"small muted\">“累计已赢局数”取回放 <code>Game.score</code> 原始累计值，可能包含录制前已赢局；不判赛点/整场结束/冠军。走势图只画录制内可重建的逐分序列；局中开录时起点为估算的开局分。</p>")
	H.append("<div class=\"chartrow\">")
	for st2 in R["set_stats"]:
		if int(st2.get("recorded_points", 0)) <= 0: continue
		H.append("<div class=\"chartbox\"><h4>第%d局：%d:%d（%s）</h4>%s</div>" % [int(st2.get("set_no", 0)), int(st2.get("a", 0)), int(st2.get("b", 0)), ("红方胜" if int(st2.get("winner", 0)) == 1 else ("蓝方胜" if int(st2.get("winner", 0)) == 2 else "残局/未完成")), _score_svg(st2)])
	H.append("</div></section>")
	# 2 rally timeline
	H.append("<section><h2><span class=\"num\">2</span>逐球 / Rally 时间轴</h2>")
	H.append("<p class=\"small muted\">录制范围内全部 %d 个回合；时间为回放首帧起算的物理帧换算秒。“方式”为计数器增量/触球链规则推断；“其他/未细分”可能是对方失误但回放无细分事件，不硬归因。</p>" % int(s.get("points_total", 0)))
	H.append("<div class=\"scroll\"><table><thead><tr><th class=\"num\">#</th><th>局</th><th>时间</th><th class=\"num\">帧</th><th>比分（红:蓝）</th><th>获分方</th><th>方式</th><th class=\"num\">触球</th><th>得分归属</th><th>解说主句</th></tr></thead><tbody>")
	var idx := 0
	for pt in A.get("points", []):
		idx += 1
		var kind := str(pt.get("kind", "other"))
		var kind_cn: String = str({"ace": "发球直接得分/ACE类", "block": "拦网得分", "shoot": "扣球直接得分", "other": "其他/未细分"}.get(kind, kind))
		if bool(pt.get("is_set_ending", false)): kind_cn += "（局末）"
		var who := _display_for_segment(str(pt.get("scorer_segment_id", ""))) if str(pt.get("scorer_segment_id", "")) != "" else "—"
		var tcnt := int(pt.get("touch_end", 0)) - int(pt.get("touch_start", 0))
		H.append("<tr><td class=\"num\">%d</td><td>第%d局</td><td>%s</td><td class=\"num\">%d</td><td><span class=\"pill %s\">%s</span></td><td>%s</td><td>%s</td><td class=\"num\">%d</td><td>%s</td><td>%s</td></tr>" % [idx, int(pt.get("set_no", 1)), _mmss(float(pt.get("ms", 0))), int(pt.get("frame", 0)), ("red" if int(pt.get("win_team", 0)) == 1 else "blue"), _score_point_text(pt), _team_prefix(int(pt.get("win_team", 0))), _esc(kind_cn), tcnt, _esc(who), _esc(str(pt.get("main_text", "")))])
	H.append("</tbody></table></div></section>")
	# 3 key moments
	H.append("<section><h2><span class=\"num\">3</span>关键分与关键时刻</h2><div class=\"tablewrap\"><table><thead><tr><th class=\"num\">帧</th><th>局</th><th>比分</th><th>标签</th><th>归属</th><th>解说</th></tr></thead><tbody>")
	for km in R["key_moments"]:
		var tags_html := ""
		for tg in km["tags"]:
			tags_html += "<span class=\"pill %s\">%s</span>" % [("red" if str(tg).find("反超") >= 0 or str(tg).find("局末") >= 0 else ("blue" if str(tg).find("领先") >= 0 else "warn")), _esc(str(tg))]
		H.append("<tr><td class=\"num\">%d</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>" % [int(km["frame"]), ("第%d局" % int(km["set_no"])) if str(km["kind"]) != "E11" else "—", _esc(str(km["score"]) if str(km["score"]) != "" else "—"), tags_html, _esc(str(km["who"]) if str(km["who"]) != "" else "—"), _esc(str(km["text"]))])
	if R["key_moments"].is_empty(): H.append("<tr><td colspan=\"6\">未重建到关键分</td></tr>")
	H.append("</tbody></table></div><p class=\"small muted\">筛选：局末/延长分区间/反超或取得领先/连续得分≥3/ACE或拦网得分/完美拦网触球(E11，时机命中≠拦网得分)；最多展示 16 条（局末必列），完整逐分见时间轴。不推断赛点/冠军点。</p></section>")
	# 4 players
	H.append("<section><h2><span class=\"num\">4</span>双方玩家与数据</h2>")
	for t in [1, 2]:
		H.append("<h3>%s（队伍%d）</h3><div class=\"tablewrap\"><table><thead><tr><th>槽位</th><th>玩家（当帧显示名／人机）</th><th>身份</th><th>直接得分（扣/拦/ACE）</th><th class=\"num\">触球</th><th class=\"num\">攻球触球</th><th class=\"num\">发球</th><th class=\"num\">二传/第二触</th><th class=\"num\">拦网触球</th><th class=\"num\">一触有效</th><th>落点 前/中/后</th><th class=\"num\">原始atk动作</th><th class=\"num\">可信dig</th></tr></thead><tbody>" % [_esc(_team_prefix(t)), t])
		var any_row := false
		for p in A.get("players", []):
			if int(p["team"]) != t: continue
			var is_h := bool(p.get("is_human", false))
			if not is_h and int(p["touches_total"]) == 0 and int(p["points"]) == 0 and int(p["dig_actions"]) == 0: continue
			any_row = true
			var lp := int(p["landing"].get("front", 0)); var lm := int(p["landing"].get("mid", 0)); var lb := int(p["landing"].get("back", 0))
			var identity := "真人" if is_h else ("人机" if int(p.get("seat", 0)) != 1 else "空位/未激活")
			var label := str(p["name"]) if is_h else (("人机" + str(p["role"])) if int(p.get("seat", 0)) != 1 else "空位")
			H.append("<tr><td>%d</td><td><b>%s</b></td><td>%s</td><td>%d（%d/%d/%d）</td><td class=\"num\">%d</td><td class=\"num\">%d</td><td class=\"num\">%d</td><td class=\"num\">%d</td><td class=\"num\">%d</td><td class=\"num\">%s</td><td>%d/%d/%d</td><td class=\"num\">%d</td><td class=\"num\">%s</td></tr>" % [int(p["slot"]), _esc(label), identity, int(p["points"]), int(p["shoot"]), int(p["block"]), int(p["ace"]), int(p["touches_total"]), int(p["attack_touches"]), int(p["touches"].get("serve", 0)), int(p["second"].get("set", 0)) + int(p["second"].get("second_atk", 0)), int(p["block_touches"]), (str(int(p["first_total"])) if is_h else "—"), lp, lm, lb, int(p["swing_attempts"]), (str(int(p["dig_actions"])) if is_h else "—")])
		if not any_row: H.append("<tr><td colspan=\"13\">本场该队无可重建的出场数据</td></tr>")
		H.append("</tbody></table></div>")
	H.append("<p class=\"small muted\">口径：直接得分=回放计数器 ACE/扣球/拦网的正增量按当帧动作人归属；触球=实际改变触球人（<code>ball.atker</code>）的事件，不把 atk 按钮动作当触球；槽位换人/换位按事件当帧 <code>(team, slot)</code> 与姓名/座位快照切成时间段，同槽多段分行；跨槽同一显示名在建议/风格对照中合并。AI 不做风格标签对比。</p></section>")
	# 4.5 special factors
	H.append(_sf_html_block())
	# 5 style
	H.append("<section><h2><span class=\"num\">5</span>选手对比与风格标签（只读 player_db 快照）</h2>")
	if A["roster"]["changes"]:
		H.append("<p class=\"small muted\"><b>阵容/槽位变化 %d 次：</b> " % A["roster"]["changes"].size())
		var chp: Array = []
		for ch in A["roster"]["changes"].slice(0, 24):
			chp.append("f=%d %s槽%d→%s（%s）" % [int(ch["frame"]), _team_prefix(int(ch["team"])), int(ch["slot"]), (str(ch["name"]) if bool(ch["is_human"]) else "人机/空位"), ("真人" if bool(ch["is_human"]) else "非真人")])
		H.append(_esc("；".join(PackedStringArray(chp)) + ("；…共 %d 条" % A["roster"]["changes"].size() if A["roster"]["changes"].size() > 24 else "")) + "</p>")
	if R["career"].is_empty():
		H.append("<p>本场无真人球员：所有槽位按人机/空位处理，不参与玩家风格标签对比。AI 的得分/触球见上一节。</p>")
	else:
		for ci in R["career"]:
			H.append("<div class=\"career\"><h3>%s</h3>" % _esc(str(ci["raw_name"])))
			var h2: Dictionary = HUMAN_BY.get(str(ci["raw_name"]), {})
			if bool(ci["found"]):
				var entry: Dictionary = ci["entry"]
				H.append("<p class=\"small\">player_db 关联：<b>%s</b>（%s）；生涯 %d 场（可信 dig %d / 不可信 %d）；角色 %s（%s）。<br>显示名保持回放原文 <code>%s</code>，未用别名替换。</p>" % [_esc(str(ci["canonical"])), _esc(str(ci["relation"])), int(entry.get("matches_n", 0)), int(entry.get("trusted_matches_n", 0)), int(entry.get("untrusted_matches_n", 0)), _esc(str(entry.get("role_cn", ""))), _esc(_kv_text(entry.get("role_mix", {}))), _esc(str(ci["raw_name"]))])
				H.append("<div class=\"tagline\"><b>生涯标签（只读）：</b>%s</div>" % _esc(_career_tag_brief(entry)))
				if bool(ci["in_db_match"]):
					H.append("<p class=\"small muted\">该场在 player_db 的单场标签（只读）：%s</p>" % _esc(_tags_one_line(ci["per_match_tags"])))
				else:
					H.append("<p class=\"small muted\">本场（%s）未作为独立单场出现在快照 per_match_tags 中：使用长期标签对照，不把本场当作已入库样本。</p>" % _esc(str(ci["match_id"])))
			else:
				H.append("<p class=\"small\">未收录于 player_db 快照（无长期样本）；不贴生涯风格标签。</p>")
			if not h2.is_empty():
				H.append("<p class=\"small\"><b>本场派生：</b>触球 %d 次（%s）；攻球触球 %d 次；类型 %s；击球点 前/中/后 %d/%d/%d；节奏 快 %d / 慢 %d；一触有效 %d（%s）；dig 动作 %d（未验证 %d）；第二触 传球 %d / 二触攻球 %d；扣球得分落点 前/中/后 %d/%d/%d；球速近似均值 %s（n=%d）。</p>" % [int(h2["touches_total"]), _esc(_touches_brief(h2["touches"])), int(h2["attack_touches"]), _esc(_atk_class_summary(h2["attacks"])), int(h2["atk_origin"].get("front", 0)), int(h2["atk_origin"].get("mid", 0)), int(h2["atk_origin"].get("back", 0)), int(h2["tempo"].get("fast", 0)), int(h2["tempo"].get("slow", 0)), int(h2["first_total"]), _esc(_handling_brief(h2["first_handling"])), int(h2["dig_actions"]), int(h2["dig_actions_unverified"]), int(h2["second"].get("set", 0)), int(h2["second"].get("second_atk", 0)), int(h2["landing"].get("front", 0)), int(h2["landing"].get("mid", 0)), int(h2["landing"].get("back", 0)), _num(h2["speed_mean"], 0), int(h2["speed_n"])])
			if bool(ci["found"]):
				H.append("<div class=\"tablewrap\"><table><thead><tr><th>维度</th><th>生涯标签（player_db，只读）</th><th>生涯支持样本</th><th>本场派生（BA 规则）</th><th class=\"num\">本场样本/门槛</th><th>对照结论</th></tr></thead><tbody>")
				for row in ci["rows"]:
					H.append("<tr><td><b>%s</b></td><td>%s</td><td class=\"small\">%s</td><td class=\"small\">%s</td><td class=\"num\">%d / %d</td><td class=\"small\"><span class=\"status %s\">%s</span>：%s</td></tr>" % [_esc(str(row["label"])), _esc(str(row["career_text"])), _esc(str(row["support"])), _esc(str(row["current_dir"])), int(row["current_n"]), int(row["threshold"]), _esc(str(row["status"])), _esc(_status_cn(str(row["status"]))), _esc(str(row["note"]))])
				H.append("</tbody></table></div><p class=\"small muted\">门槛来自随快照固定的 player_db <code>tag_rules.json</code>；本场是 BA 近似口径（尤其一触、球速、落点），不替代 player_db 的正式重建/入库，也不会修改它。</p>")
			H.append("</div>")
		H.append("<h3>真人选手横向对比（本场派生）</h3><div class=\"tablewrap\"><table><thead><tr><th>选手（原文）</th><th>所属</th><th class=\"num\">直接得分</th><th>扣球直接得分/攻球触球</th><th>落点首位</th><th class=\"num\">节奏快占比</th><th>一触有效 / dig动作</th></tr></thead><tbody>")
		for h3 in HUMANS:
			var cur3 := _derive_current(h3)
			var tm: Array = []
			for t3 in h3["teams"]: tm.append(_team_prefix(int(t3)))
			H.append("<tr><td><b>%s</b></td><td>%s</td><td class=\"num\">%d</td><td>%d/%d（%s）</td><td>%s</td><td class=\"num\">%s</td><td>%s</td></tr>" % [_esc(str(h3["name"])), _esc("、".join(PackedStringArray(tm))), int(h3["points"]), int(h3["shoot"]), int(h3["attack_touches"]), _pct(int(h3["shoot"]), int(h3["attack_touches"])), (_esc(ZONE_CN.get(str(cur3["landing_top"]), "—")) + "（%d/%d）" % [int(cur3["landing_top_n"]), int(cur3["landing_n"])]) if int(cur3["landing_n"]) > 0 else "—", _pct(int(h3["tempo"].get("fast", 0)), int(cur3["tempo_n"])), (("%d（%s）" % [int(cur3["first_n"]), _esc(str(cur3["first_derived_tag"]))]) if bool(cur3["first_trusted"]) and int(cur3["first_n"]) > 0 else ("—（dig不可信）" if int(h3["touches"].get("dig", 0)) > 0 else "—")) + " / " + str(int(h3["dig_actions"]))])
		H.append("</tbody></table></div><p class=\"small muted\">横向对比只列本场事实；不同对手、录制缺口与样本量下不直接给选手排强弱名次。</p>")
	H.append("</section>")
	# 6 gaps
	H.append("<section><h2><span class=\"num\">6</span>数据缺口与口径说明</h2><ul class=\"gaps\">")
	for g in A.get("gaps", []):
		H.append("<li>%s</li>" % _esc(str(g)))
	H.append("<li>回放：%s ｜ recorded_at %s ｜ format %s ｜ map %s ｜ packets %d ｜ 录制时长 %s ｜ 本局目标分 %d ｜ 累计结束目标分原值 %d（仅记录，不作为赛制/赛点判断）。</li>" % [_esc(str(A["meta"].get("version", "?"))), _esc(str(A["meta"].get("recorded_at", ""))), _esc(str(A["meta"].get("format", ""))), _esc(str(A["meta"].get("map", ""))), int(A["meta"].get("packets", 0)), _esc(_sec_text(float(s.get("duration_s", 0.0)))), int(A["meta"].get("target", 25)), int(A["meta"].get("total_target_score", 0))])
	H.append("<li>分析耗时约 %d ms（后台线程解析/重建/统计；含文件读取与 SHA256，不含 UI 渲染）。SHA256：<code>%s</code>。</li>" % [int(A.get("timing", {}).get("total_ms", A.get("timing", {}).get("analysis_ms", 0))), _esc(str(A.get("sha256", "")))])
	H.append("</ul></section>")
	H.append("<footer>BetterAnalysis %s · 纯本地模板解说与赛后分析；不联网、无需 API key；不修改游戏状态、不修改 player_db；帧号/时间以回放物理帧为准。<br>报告生成 %s ｜ HTML 自包含（内联 CSS/SVG，无外部字体与 CDN）。</footer>" % [REPORT_VERSION, _esc(str(R["generated_at"]))])
	H.append("</div></body></html>")
	return "\n".join(PackedStringArray(H))

func _render_bbcode(R: Dictionary) -> String:
	var s: Dictionary = A["summary"]
	var B: Array = []
	B.append("[font_size=22][b]%s[/b][/font_size]" % _bb(R["title"]))
	B.append("[color=#a9b8ca]%s ｜ 回放版本 %s ｜ %s 包 / %s ｜ 口吻：%s ｜ 纯本地，不联网；风格标签只读 player_db 快照[/color]" % [str(R["generated_at"]), str(s.get("version", "?")), str(s.get("packets", 0)), _sec_text(float(s.get("duration_s", 0.0))), TONE_LABEL_FIXED])
	B.append("")
	var banner: Dictionary = R["quality_banner"]
	var bcol := "#6fe0b5" if str(banner["level"]) == "ok" else ("#7fb6ff" if str(banner["level"]) == "info" else "#ff9a9a")
	B.append("[color=%s][b]%s[/b][/color]" % [bcol, _bb(str(banner["text"]))])
	B.append("[color=#a9b8ca]%s[/color]" % _bb(str(banner["detail"])))
	B.append("")
	B.append("[b]① 局分与走势[/b]")
	B.append("录制内局分：%s" % _bb(_observed_record_text()))
	for st in R["set_stats"]:
		B.append("• 第%d局 %d:%d %s｜回合 %d｜最大领先 红%d/蓝%d｜平分 %d｜领先易手 %d｜最长连续得分 %s×%d｜累计已赢局数 %d:%d%s" % [int(st.get("set_no", 0)), int(st.get("a", 0)), int(st.get("b", 0)), ("（完整·胜方%s）" % ("红方" if int(st.get("winner", 0)) == 1 else "蓝方")) if bool(st.get("complete", false)) else "（残局，不推断胜负）", int(st.get("recorded_points", 0)), int(st.get("max_lead_a", 0)), int(st.get("max_lead_b", 0)), int(st.get("ties", 0)), int(st.get("lead_changes", 0)), ("红方" if int(st.get("max_run_team", 0)) == 1 else "蓝方"), int(st.get("max_run", 0)), int(st.get("totals_after", {}).get("1", st.get("totals_after", {}).get(1, 0))), int(st.get("totals_after", {}).get("2", st.get("totals_after", {}).get(2, 0))), ("；" + "局中开录" if bool(st.get("partial_start", false)) else "")])
	B.append("")
	B.append("[b]② 双方一览[/b]")
	for t in [1, 2]:
		var tt := _team(t)
		B.append("[color=%s][b]%s[/b][/color]：%d 分（扣球 %d / 拦网 %d / ACE或发球类 %d / 其他未细分 %d）；触球 %d，发球 %d，二传 %d。" % [("#ff8178" if t == 1 else "#7fb0ff"), _team_prefix(t), int(tt.get("points", 0)), int(tt.get("shoot", 0)), int(tt.get("block", 0)), int(tt.get("ace", 0)), int(tt.get("other", 0)), int(tt.get("touches", 0)), int(tt.get("serves", 0)), int(tt.get("sets", 0))])
	for h in HUMANS:
		var prof := _resolve_style(str(h["name"]))
		var rel := ("player_db 关联 %s（%s）" % [str(prof["canonical"]), str(prof["relation"])]) if bool(prof.get("found", false)) else "未收录于 player_db 快照"
		B.append("• [b]%s[/b]（真人）：直接得分 %d（扣 %d / 拦 %d / ACE或发球类 %d），触球 %d；%s" % [_bb(str(h["name"])), int(h["points"]), int(h["shoot"]), int(h["block"]), int(h["ace"]), int(h["touches_total"]), _bb(rel)])
	for _sfl in _sf_compact_lines(true):
		B.append(_sfl)
	B.append("")
	B.append("[b]③ 可执行建议（附样本/证据）[/b]")
	for i in range(R["suggestions"].size()):
		var sg: Dictionary = R["suggestions"][i]
		B.append("[color=#ffab8f][b]%d｜%s[/b][/color] [b]%s[/b]" % [i + 1, _bb(str(sg["category"])), _bb(str(sg["title"]))])
		B.append(_bb(str(sg["text"])))
		B.append("[color=#a9b8ca]样本 n=%s ｜ 可信度：%s ｜ 证据：%s[/color]" % [_bb(str(sg["sample_n"])), _bb(str(sg["confidence"])), _bb("；".join(PackedStringArray(sg["evidence"])))])
		B.append("")
	B.append("[b]④ 关键分与关键时刻[/b]")
	for km in R["key_moments"]:
		B.append("• f=%d %s %s [%s] %s：%s" % [int(km["frame"]), (("第%d局" % int(km["set_no"])) if str(km["kind"]) != "E11" else ""), _bb(str(km["score"])), _bb("、".join(PackedStringArray(km["tags"]))), _bb(str(km["who"])), _bb(str(km["text"]))])
	if R["key_moments"].is_empty(): B.append("• 未重建到关键分")
	B.append("")
	B.append("[b]⑤ 逐球 / Rally 时间轴（%d 个回合，全部）[/b]" % int(s.get("points_total", 0)))
	var idx := 0
	for pt in A.get("points", []):
		idx += 1
		var kind := str(pt.get("kind", "other"))
		var kcn: String = str({"ace": "ACE/发球直接得分", "block": "拦网得分", "shoot": "扣球直接得分", "other": "其他/未细分"}.get(kind, kind))
		var who := _display_for_segment(str(pt.get("scorer_segment_id", ""))) if str(pt.get("scorer_segment_id", "")) != "" else "—"
		var tcnt := int(pt.get("touch_end", 0)) - int(pt.get("touch_start", 0))
		B.append("%d. 第%d局 %s ｜ %s ｜ %s ｜ %s ｜ %d触球 ｜ %s ｜ %s%s" % [idx, int(pt.get("set_no", 1)), _mmss(float(pt.get("ms", 0))), _score_point_text(pt), _team_prefix(int(pt.get("win_team", 0))), _bb(kcn), tcnt, _bb(who), _bb(str(pt.get("main_text", ""))), ("［局末］" if bool(pt.get("is_set_ending", false)) else "")])
	B.append("")
	B.append("[b]⑥ 风格标签对照（只读 player_db 快照）[/b]")
	if R["career"].is_empty():
		B.append("本场无真人球员：不参与玩家风格标签对比（AI 不做生涯标签）。")
	for ci in R["career"]:
		B.append("[b]%s[/b]" % _bb(str(ci["raw_name"])))
		if not bool(ci["found"]):
			B.append("未收录于 player_db 快照（无长期样本）；不贴生涯标签。")
			continue
		var entry: Dictionary = ci["entry"]
		B.append("player_db 关联：%s（%s）；%d 场；标签：%s" % [_bb(str(ci["canonical"])), _bb(str(ci["relation"])), int(entry.get("matches_n", 0)), _bb(_career_tag_brief(entry))])
		for row in ci["rows"]:
			B.append("• %s｜生涯：%s（%s）｜本场：%s（n=%d/%d）｜%s" % [_bb(str(row["label"])), _bb(str(row["career_text"])), _bb(str(row["support"])), _bb(str(row["current_dir"])), int(row["current_n"]), int(row["threshold"]), _bb(_status_cn(str(row["status"])))])
	B.append("")
	B.append("[b]⑦ 数据缺口与口径[/b]")
	for g in A.get("gaps", []):
		B.append("• " + _bb(str(g)))
	B.append("[color=#a9b8ca]分析 %d ms ｜ SHA256 %s ｜ 不推断赛点/冠军/战术名/心态/伤病；不修改游戏与 player_db。[/color]" % [int(A.get("timing", {}).get("total_ms", A.get("timing", {}).get("analysis_ms", 0))), _bb(str(A.get("sha256", "")))])
	return "\n".join(PackedStringArray(B))

func _render_plain(R: Dictionary) -> String:
	var s: Dictionary = A["summary"]
	var P: Array = []
	P.append(str(R["title"]))
	P.append("生成 %s ｜ 回放版本 %s ｜ %s 包 ｜ 录制 %s ｜ 口吻：%s ｜ 节奏：%s" % [str(R["generated_at"]), str(s.get("version", "?")), str(s.get("packets", 0)), _sec_text(float(s.get("duration_s", 0.0))), TONE_LABEL_FIXED, ("逐球" if str(R["rhythm"]) == "ball" else "关键时刻")])
	var banner: Dictionary = R["quality_banner"]
	P.append("[数据可信度] " + str(banner["text"]) + "——" + str(banner["detail"]))
	P.append("")
	P.append("【局分与走势】")
	P.append("录制内局分：" + _observed_record_text())
	for st in R["set_stats"]:
		P.append("第%d局 %d:%d %s；回合 %d；最大领先 红%d/蓝%d；平分 %d；领先易手 %d；最长连续得分 %s×%d；累计已赢局数 %d:%d%s" % [int(st.get("set_no", 0)), int(st.get("a", 0)), int(st.get("b", 0)), ("完整·胜方" + ("红方" if int(st.get("winner", 0)) == 1 else "蓝方")) if bool(st.get("complete", false)) else "残局（不推断胜负）", int(st.get("recorded_points", 0)), int(st.get("max_lead_a", 0)), int(st.get("max_lead_b", 0)), int(st.get("ties", 0)), int(st.get("lead_changes", 0)), ("红方" if int(st.get("max_run_team", 0)) == 1 else "蓝方"), int(st.get("max_run", 0)), int(st.get("totals_after", {}).get("1", st.get("totals_after", {}).get(1, 0))), int(st.get("totals_after", {}).get("2", st.get("totals_after", {}).get(2, 0))), ("；局中开录/含录制前累计" if bool(st.get("partial_start", false)) else "")])
	P.append("")
	P.append("【双方玩家与数据】")
	for t in [1, 2]:
		var tt := _team(t)
		P.append("%s：%d 分（扣球 %d / 拦网 %d / ACE或发球类 %d / 其他未细分 %d）；触球 %d" % [_team_prefix(t), int(tt.get("points", 0)), int(tt.get("shoot", 0)), int(tt.get("block", 0)), int(tt.get("ace", 0)), int(tt.get("other", 0)), int(tt.get("touches", 0))])
	for h in HUMANS:
		var prof := _resolve_style(str(h["name"]))
		var rel := ("player_db 关联 %s（%s）" % [str(prof["canonical"]), str(prof["relation"])]) if bool(prof.get("found", false)) else "未收录于 player_db 快照"
		P.append("真人 %s：直接得分 %d（扣 %d / 拦 %d / ACE或发球类 %d），触球 %d；%s" % [str(h["name"]), int(h["points"]), int(h["shoot"]), int(h["block"]), int(h["ace"]), int(h["touches_total"]), rel])
	for _sfl in _sf_compact_lines(false):
		P.append(_sfl)
	P.append("")
	P.append("【可执行建议】")
	for i in range(R["suggestions"].size()):
		var sg: Dictionary = R["suggestions"][i]
		P.append("%d. [%s] %s" % [i + 1, str(sg["category"]), str(sg["title"])])
		P.append("   " + str(sg["text"]))
		P.append("   样本 n=%s ｜ 可信度：%s ｜ 证据：%s" % [str(sg["sample_n"]), str(sg["confidence"]), "；".join(PackedStringArray(sg["evidence"]))])
	P.append("")
	P.append("【关键分与关键时刻】")
	for km in R["key_moments"]:
		P.append("f=%d %s %s [%s] %s：%s" % [int(km["frame"]), (("第%d局" % int(km["set_no"])) if str(km["kind"]) != "E11" else ""), str(km["score"]), "、".join(PackedStringArray(km["tags"])), str(km["who"]), str(km["text"])])
	P.append("")
	P.append("【逐球时间轴（录制内全部 %d 回合）】" % int(s.get("points_total", 0)))
	var idx := 0
	for pt in A.get("points", []):
		idx += 1
		var kind := str(pt.get("kind", "other"))
		var kcn: String = str({"ace": "ACE/发球直接得分", "block": "拦网得分", "shoot": "扣球直接得分", "other": "其他/未细分"}.get(kind, kind))
		var who := _display_for_segment(str(pt.get("scorer_segment_id", ""))) if str(pt.get("scorer_segment_id", "")) != "" else "—"
		P.append("%d. 第%d局 %s ｜ %s ｜ %s ｜ %s ｜ %d触球 ｜ %s ｜ %s%s" % [idx, int(pt.get("set_no", 1)), _mmss(float(pt.get("ms", 0))), _score_point_text(pt), _team_prefix(int(pt.get("win_team", 0))), kcn, int(pt.get("touch_end", 0)) - int(pt.get("touch_start", 0)), who, str(pt.get("main_text", "")), ("［局末］" if bool(pt.get("is_set_ending", false)) else "")])
	P.append("")
	P.append("【风格标签对照（只读 player_db 快照，快照生成 %s）】" % str(R["snapshot_generated_at"]))
	if R["career"].is_empty():
		P.append("本场无真人球员：不参与玩家风格标签对比。")
	for ci in R["career"]:
		P.append("[%s]" % str(ci["raw_name"]))
		if not bool(ci["found"]):
			P.append("未收录于 player_db 快照（无长期样本）；不贴生涯标签。")
			continue
		var entry: Dictionary = ci["entry"]
		P.append("player_db 关联 %s（%s）；%d 场；生涯标签：%s" % [str(ci["canonical"]), str(ci["relation"]), int(entry.get("matches_n", 0)), _career_tag_brief(entry)])
		for row in ci["rows"]:
			P.append("  %s｜生涯：%s（%s）｜本场：%s（n=%d/门槛%d）｜%s：%s" % [str(row["label"]), str(row["career_text"]), str(row["support"]), str(row["current_dir"]), int(row["current_n"]), int(row["threshold"]), _status_cn(str(row["status"])), str(row["note"])])
	P.append("")
	P.append("【数据缺口与口径】")
	for g in A.get("gaps", []):
		P.append("- " + str(g))
	P.append("分析 %d ms ｜ SHA256 %s" % [int(A.get("timing", {}).get("total_ms", A.get("timing", {}).get("analysis_ms", 0))), str(A.get("sha256", ""))])
	P.append("BetterAnalysis %s · 纯本地；不联网、无需 API key；不修改游戏状态、不修改 player_db。" % REPORT_VERSION)
	return "\n".join(PackedStringArray(P))


# ============================ v0.4.0 special factors report section (4.5) ============================
func _sf_rows() -> Dictionary:
	var sf = A.get("special_factors", {})
	var out := {"ok": false, "teams": [], "humans": {"1": [], "2": []}, "ai": {"1": [], "2": []}, "sf": sf}
	if not (sf is Dictionary) or (sf as Dictionary).is_empty():
		return out
	out["ok"] = true
	var sfd: Dictionary = sf
	var parry: Dictionary = sfd.get("parry", {})
	var pb: Dictionary = sfd.get("perfect_block", {})
	var pbs: Dictionary = sfd.get("perfect_block_saves", {})
	for t in [1, 2]:
		var ts := str(t)
		var tp: Dictionary = parry.get("teams", {}).get(ts, {}) if parry.get("teams", {}) is Dictionary else {}
		var tb: Dictionary = pb.get("teams", {}).get(ts, {}) if pb.get("teams", {}) is Dictionary else {}
		var tsv: Dictionary = pbs.get("teams", {}).get(ts, {}) if pbs.get("teams", {}) is Dictionary else {}
		out["teams"].append({"team": t, "parry": tp, "pb": tb, "saves": tsv})
		var names: Array = []
		var pth: Dictionary = parry.get("by_team_human", {}).get(ts, {}) if parry.get("by_team_human", {}) is Dictionary else {}
		var pbh: Dictionary = pb.get("by_team_human", {}).get(ts, {}) if pb.get("by_team_human", {}) is Dictionary else {}
		var psh: Dictionary = pbs.get("by_team_human", {}).get(ts, {}) if pbs.get("by_team_human", {}) is Dictionary else {}
		for nm in pth:
			if not (str(nm) in names): names.append(str(nm))
		for nm2 in pbh:
			if not (str(nm2) in names): names.append(str(nm2))
		for nm3 in psh:
			if not (str(nm3) in names): names.append(str(nm3))
		for nm4 in names:
			out["humans"][ts].append({"name": str(nm4), "parry": pth.get(nm4, {}), "pb": pbh.get(nm4, {}), "saves": psh.get(nm4, {})})
		var psd: Dictionary = parry.get("by_segment", {}) if parry.get("by_segment", {}) is Dictionary else {}
		var pbd_seg: Dictionary = pb.get("by_segment", {}) if pb.get("by_segment", {}) is Dictionary else {}
		var pbsd_seg: Dictionary = pbs.get("by_segment", {}) if pbs.get("by_segment", {}) is Dictionary else {}
		for sid in psd:
			var rp = psd[sid]
			if not (rp is Dictionary) or bool(rp.get("is_human", false)) or int(rp.get("team", 0)) != t:
				continue
			var rb: Dictionary = pbd_seg.get(sid, {}) if pbd_seg.get(sid, {}) is Dictionary else {}
			var rs: Dictionary = pbsd_seg.get(sid, {}) if pbsd_seg.get(sid, {}) is Dictionary else {}
			var any := false
			if int(rp.get("parry_n", 0)) > 0: any = true
			if bool(rb.get("observed", false)): any = true
			if rs.get("saves") != null and int(rs.get("saves", 0)) > 0: any = true
			if not any: continue
			out["ai"][ts].append({"name": "非真人（槽位%d·%s）" % [int(rp.get("slot", 0)), str(rp.get("role", ""))], "parry": rp, "pb": rb, "saves": rs})
	return out

func _sf_n(v) -> String:
	return "—" if v == null else str(int(v))

func _sf_pctv(v) -> String:
	return "—" if v == null else ("%.1f%%" % (float(v) * 100.0))

func _sf_kinds(k) -> String:
	if not (k is Dictionary) or (k as Dictionary).is_empty():
		return "—"
	var parts: Array = []
	for kk in k:
		parts.append("%s %d" % [str(kk), int(k[kk])])
	return "、".join(PackedStringArray(parts))

func _sf_outcome(s: Dictionary, key: String) -> String:
	var o = s.get("save_outcomes")
	if not (o is Dictionary):
		return "—"
	return _sf_n((o as Dictionary).get(key, 0))

func _sf_parry_cells(r: Dictionary) -> Array:
	return [_sf_n(r.get("parry_n")), _sf_n(r.get("first_total")), _sf_pctv(r.get("parry_share")), _sf_n(r.get("first_attack_total")), _sf_pctv(r.get("parry_share_of_first_attacks")), _sf_n(r.get("rally_won")), _sf_n(r.get("rally_lost")), _sf_n(r.get("outcome_unlinked"))]

func _sf_pb_cells(r: Dictionary) -> Array:
	return [_sf_n(r.get("success")), _sf_n(r.get("failed")), _sf_n(r.get("attempts")), _sf_pctv(r.get("success_rate")), _sf_n(r.get("block_points_after_pb")), _sf_n(r.get("pb_success_saved_by_opponent")), _sf_pctv(r.get("saved_rate")), _sf_n(r.get("pb_success_own_side_continued")), _sf_n(r.get("pb_success_other_point")), _sf_n(r.get("pb_success_unlinked"))]

func _sf_saves_cells(r: Dictionary) -> Array:
	return [_sf_n(r.get("saves")), _sf_kinds(r.get("save_touch_kinds")), _sf_outcome(r, "saver_team_won"), _sf_outcome(r, "pb_team_won"), _sf_outcome(r, "unlinked")]

func _sf_intro_lines() -> Array:
	return [
		"- **弹反**：第一触用攻球动作(atk_first)且满足回放版本规则（0.73.2+：对方击球者+来球>2000+不在严禁弹反区域；0.73.0/0.73.1：对方击球者+>1500；旧版沿用兼容口径）；不含二触攻/三触攻/补扣/探头。占比：占可判一触=弹反/`first_total`（拦网触球+一触攻球+可信 dig 处理；unknown 不计）；占一触攻球=弹反/(弹反+慢一触攻+禁区一触攻)。回合胜负只在弹反所在 rally 能对应到 points 时统计，否则计入未对应。",
		"- **完美拦网触球**：仅指原生 `perfectBlock=+1`（完美时机/起跳窗口命中），**不是拦网得分、也不等于拦死/球已过网/本队得分**；`-1` 为窗口尝试失败。成功率只在观察到 ±1 的球员上计算：success/(success+failed)；未观察到字段/旧版无字段/该球员无 ±1 记录时不给 0，显示“—”，分母为 0 时 success_rate=null。`直接拦网得分`单列：point.kind=block 且得分归因到同队同人的该次完美拦网触球、且它是该回合最后一次触球（事件序列推断，非官方联动字段）。",
		"- **救起完美拦网**：对方某次完美拦网触球(+1)后，同一 rally 内被拦方（PB 队的对方）的下一名触球者把球触起 → 该触球者记 1 次救起（`touches+pb_events` 序列推断，非官方字段）。不能区分 0.15s 完美拦网 dig 锁后的补防与主动/被动 dig；**救起≠该方得分**。救起后回合归属按 points 对应取最终得分方，无对应记未对应；若下一触仍是拦网方→“本方续防”（不是被对方救起）；若没有下一触→按 point.kind/归属判直接拦网得分、其他得分或未对应。",
	]

func _sf_global_lines() -> Array:
	var m := _sf_rows()
	if not bool(m["ok"]):
		return ["- 本报告未包含 `special_factors`（分析器版本过旧或分析失败），本节不可用。"]
	var sf: Dictionary = m["sf"]
	var pg: Dictionary = sf.get("parry", {}).get("global", {})
	var bg: Dictionary = sf.get("perfect_block", {}).get("global", {})
	var sg: Dictionary = sf.get("perfect_block_saves", {}).get("global", {})
	var L: Array = []
	L.append("- **全场合计 · 弹反**：%s 次；占可判一触 %s（%s/%s）；占一触攻球 %s（%s/%s）；回合胜 %s / 负 %s / 未对应 %s。" % [_sf_n(pg.get("parry_n")), _sf_pctv(pg.get("parry_share")), _sf_n(pg.get("parry_n")), _sf_n(pg.get("first_total")), _sf_pctv(pg.get("parry_share_of_first_attacks")), _sf_n(pg.get("parry_n")), _sf_n(pg.get("first_attack_total")), _sf_n(pg.get("rally_won")), _sf_n(pg.get("rally_lost")), _sf_n(pg.get("outcome_unlinked"))])
	L.append("- **全场合计 · 完美拦网触球**：成功(+1) %s / 失败(-1) %s / 观察到尝试 %s；成功率 %s；直接拦网得分 %s；被对方救起 %s（%s）；本方续防 %s；其他得分 %s / 无对应 %s。" % [_sf_n(bg.get("success")), _sf_n(bg.get("failed")), _sf_n(bg.get("attempts")), _sf_pctv(bg.get("success_rate")), _sf_n(bg.get("block_points_after_pb")), _sf_n(bg.get("pb_success_saved_by_opponent")), _sf_pctv(bg.get("saved_rate")), _sf_n(bg.get("pb_success_own_side_continued")), _sf_n(bg.get("pb_success_other_point")), _sf_n(bg.get("pb_success_unlinked"))])
	L.append("- **全场合计 · 救起完美拦网**：救起 %s 次（占全部 PB 成功触球 %s）；救起后救方最终得分 %s / PB 方最终得分 %s / 未对应 %s；救起触球类型：%s。" % [_sf_n(sg.get("saves")), _sf_pctv(sg.get("save_share")), _sf_outcome(sg, "saver_team_won"), _sf_outcome(sg, "pb_team_won"), _sf_outcome(sg, "unlinked"), _sf_kinds(sg.get("save_touch_kinds"))])
	return L

func _sf_md_lines() -> Array:
	var m := _sf_rows()
	if not bool(m["ok"]):
		return ["## 4.5 专项因素：弹反 · 完美拦网 · 救起完美拦网", "", "- 本报告未包含 `special_factors`（分析器版本过旧或分析失败），本节不可用。"]
	var L: Array = ["## 4.5 专项因素：弹反 · 完美拦网 · 救起完美拦网", ""]
	L.append("> 专节读法：弹反/完美拦网/救起完美拦网均为回放事件链规则推断；完美拦网触球不等于拦网得分；救起完美拦网不等于得分。未观察/无分母显示“—”，不补 0。")
	L.append("")
	for ln in _sf_global_lines(): L.append(ln)
	L.append("")
	for tr in m["teams"]:
		var t := int(tr["team"]); var ts := str(t)
		L.append("### %s（队伍%d）" % [_team_prefix(t), t])
		L.append("")
		L.append("**弹反（第一触攻球）**")
		L.append("")
		L.append("| 对象 | 弹反次数 | 可判第一触 first_total | 占可判一触 | 一触攻球数 | 占一触攻球 | 回合胜 | 回合负 | 未对应 |")
		L.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
		var pr: Dictionary = tr["parry"]
		L.append("| **全队（含人机）** | %s | %s | %s | %s | %s | %s | %s | %s |" % _sf_parry_cells(pr))
		for hr in m["humans"][ts]:
			L.append("| %s（真人） | %s |" % [_md_cell(str(hr["name"])), " | ".join(PackedStringArray(_sf_parry_cells(hr["parry"])))])
		for ar in m["ai"][ts]:
			L.append("| %s | %s |" % [_md_cell(str(ar["name"])), " | ".join(PackedStringArray(_sf_parry_cells(ar["parry"])))])
		L.append("")
		L.append("**完美拦网触球（perfectBlock；+1 时机命中≠拦网得分）**")
		L.append("")
		L.append("| 对象 | 成功(+1) | 失败(-1) | 观察尝试 | 成功率 | 直接拦网得分 | 被对方救起 | 被救起率 | 本方续防 | 其他得分 | 无对应 |")
		L.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
		var pb_t: Dictionary = tr["pb"]
		L.append("| **全队（含人机）** | %s |" % " | ".join(PackedStringArray(_sf_pb_cells(pb_t))))
		for hr2 in m["humans"][ts]:
			L.append("| %s（真人） | %s |" % [_md_cell(str(hr2["name"])), " | ".join(PackedStringArray(_sf_pb_cells(hr2["pb"])))])
		for ar2 in m["ai"][ts]:
			L.append("| %s | %s |" % [_md_cell(str(ar2["name"])), " | ".join(PackedStringArray(_sf_pb_cells(ar2["pb"])))])
		L.append("")
		L.append("**救起完美拦网（被拦方下一触把球续起；序列推断）**")
		L.append("")
		L.append("| 对象 | 救起次数 | 救起触球类型 | 救起后本队最终得分 | 救起后 PB 方最终得分 | 未对应 | 救起/对方 PB 成功（仅队伍） |")
		L.append("|---|---:|---|---:|---:|---:|---|")
		var sv: Dictionary = tr["saves"]
		var sv_note := "—"
		if sv.get("save_share") != null:
			sv_note = "%s/%s（%s）" % [_sf_n(sv.get("saves")), _sf_n(sv.get("opp_pb_success_total")), _sf_pctv(sv.get("save_share"))]
		L.append("| **全队（含人机）** | %s | %s |" % [" | ".join(PackedStringArray(_sf_saves_cells(sv))), sv_note])
		for hr3 in m["humans"][ts]:
			L.append("| %s（真人） | %s | — |" % [_md_cell(str(hr3["name"])), " | ".join(PackedStringArray(_sf_saves_cells(hr3["saves"])))])
		for ar3 in m["ai"][ts]:
			L.append("| %s | %s | — |" % [_md_cell(str(ar3["name"])), " | ".join(PackedStringArray(_sf_saves_cells(ar3["saves"])))])
		L.append("")
	L.append("**定义、分母与数据缺口**")
	L.append("")
	for ln2 in _sf_intro_lines(): L.append(ln2)
	for sec in ["parry", "perfect_block", "perfect_block_saves"]:
		var gl = m["sf"].get(sec, {}).get("gaps", [])
		if gl is Array:
			for g in gl:
				L.append("- " + str(g))
	L.append("")
	return L

func _sf_html_block() -> String:
	var m := _sf_rows()
	var H: Array = ["<section><h2>4.5 专项因素：弹反 · 完美拦网 · 救起完美拦网</h2>"]
	if not bool(m["ok"]):
		H.append("<p class=\"small muted\">本报告未包含 <code>special_factors</code>（分析器版本过旧或分析失败），本节不可用。</p></section>")
		return "\n".join(PackedStringArray(H))
	H.append("<p class=\"small muted\">专节读法：弹反/完美拦网/救起完美拦网均为回放事件链规则推断；完美拦网触球不等于拦网得分；救起完美拦网不等于得分。未观察/无分母显示“—”，不补 0。</p>")
	H.append("<ul class=\"gaps\">")
	for ln in _sf_global_lines():
		H.append("<li>%s</li>" % _esc(str(ln).replace("**", "").trim_prefix("- ")))
	H.append("</ul>")
	for tr in m["teams"]:
		var t := int(tr["team"]); var ts := str(t)
		H.append("<h3>%s（队伍%d）</h3>" % [_esc(_team_prefix(t)), t])
		# parry table
		H.append("<div class=\"tablewrap\"><table><thead><tr><th>弹反 · 对象</th><th class=\"num\">弹反次数</th><th class=\"num\">可判第一触 first_total</th><th class=\"num\">占可判一触</th><th class=\"num\">一触攻球数</th><th class=\"num\">占一触攻球</th><th class=\"num\">回合胜</th><th class=\"num\">回合负</th><th class=\"num\">未对应</th></tr></thead><tbody>")
		var pr: Dictionary = tr["parry"]
		var prow := ["<b>全队（含人机）</b>"]
		for c in _sf_parry_cells(pr): prow.append(_esc(str(c)))
		H.append("<tr>" + "".join(PackedStringArray(prow.map(func(x): return "<td class=\"num\">%s</td>" % x if x != prow[0] else "<td>%s</td>" % x))) + "</tr>")
		for hr in m["humans"][ts]:
			var row := [_esc(str(hr["name"])) + "（真人）"]
			for c2 in _sf_parry_cells(hr["parry"]): row.append(_esc(str(c2)))
			H.append("<tr>" + "".join(PackedStringArray(row.map(func(x): return "<td class=\"num\">%s</td>" % x if x != row[0] else "<td>%s</td>" % x))) + "</tr>")
		for ar in m["ai"][ts]:
			var row2 := [_esc(str(ar["name"]))]
			for c3 in _sf_parry_cells(ar["parry"]): row2.append(_esc(str(c3)))
			H.append("<tr>" + "".join(PackedStringArray(row2.map(func(x): return "<td class=\"num\">%s</td>" % x if x != row2[0] else "<td>%s</td>" % x))) + "</tr>")
		H.append("</tbody></table></div>")
		H.append("<p class=\"small muted\"><b>完美拦网触球（perfectBlock；+1 时机命中≠拦网得分）</b></p>")
		H.append("<div class=\"tablewrap\"><table><thead><tr><th>完美拦网 · 对象</th><th class=\"num\">成功(+1)</th><th class=\"num\">失败(-1)</th><th class=\"num\">观察尝试</th><th class=\"num\">成功率</th><th class=\"num\">直接拦网得分</th><th class=\"num\">被对方救起</th><th class=\"num\">被救起率</th><th class=\"num\">本方续防</th><th class=\"num\">其他得分</th><th class=\"num\">无对应</th></tr></thead><tbody>")
		var pbt: Dictionary = tr["pb"]
		var brow := ["<b>全队（含人机）</b>"]
		for c4 in _sf_pb_cells(pbt): brow.append(_esc(str(c4)))
		H.append("<tr>" + "".join(PackedStringArray(brow.map(func(x): return "<td class=\"num\">%s</td>" % x if x != brow[0] else "<td>%s</td>" % x))) + "</tr>")
		for hr2 in m["humans"][ts]:
			var row3 := [_esc(str(hr2["name"])) + "（真人）"]
			for c5 in _sf_pb_cells(hr2["pb"]): row3.append(_esc(str(c5)))
			H.append("<tr>" + "".join(PackedStringArray(row3.map(func(x): return "<td class=\"num\">%s</td>" % x if x != row3[0] else "<td>%s</td>" % x))) + "</tr>")
		for ar2 in m["ai"][ts]:
			var row4 := [_esc(str(ar2["name"]))]
			for c6 in _sf_pb_cells(ar2["pb"]): row4.append(_esc(str(c6)))
			H.append("<tr>" + "".join(PackedStringArray(row4.map(func(x): return "<td class=\"num\">%s</td>" % x if x != row4[0] else "<td>%s</td>" % x))) + "</tr>")
		H.append("</tbody></table></div>")
		H.append("<p class=\"small muted\"><b>救起完美拦网（被拦方下一触把球续起；序列推断）</b></p>")
		H.append("<div class=\"tablewrap\"><table><thead><tr><th>救起 · 对象</th><th class=\"num\">救起次数</th><th>救起触球类型</th><th class=\"num\">救起后本队最终得分</th><th class=\"num\">救起后 PB 方最终得分</th><th class=\"num\">未对应</th><th>救起/对方 PB 成功（仅队伍）</th></tr></thead><tbody>")
		var sv: Dictionary = tr["saves"]
		var sv_note := "—"
		if sv.get("save_share") != null:
			sv_note = "%s/%s（%s）" % [_sf_n(sv.get("saves")), _sf_n(sv.get("opp_pb_success_total")), _sf_pctv(sv.get("save_share"))]
		var srow := ["<b>全队（含人机）</b>"]
		for c7 in _sf_saves_cells(sv): srow.append(_esc(str(c7)))
		srow.append(_esc(sv_note))
		H.append("<tr>" + "".join(PackedStringArray(srow.map(func(x): return "<td>%s</td>" % x if x == srow[0] or x == srow[srow.size() - 1] else "<td class=\"num\">%s</td>" % x))) + "</tr>")
		for hr3 in m["humans"][ts]:
			var row5 := [_esc(str(hr3["name"])) + "（真人）"]
			for c8 in _sf_saves_cells(hr3["saves"]): row5.append(_esc(str(c8)))
			row5.append("—")
			H.append("<tr>" + "".join(PackedStringArray(row5.map(func(x): return "<td>%s</td>" % x if x == row5[0] or x == row5[row5.size() - 1] else "<td class=\"num\">%s</td>" % x))) + "</tr>")
		for ar3 in m["ai"][ts]:
			var row6 := [_esc(str(ar3["name"]))]
			for c9 in _sf_saves_cells(ar3["saves"]): row6.append(_esc(str(c9)))
			row6.append("—")
			H.append("<tr>" + "".join(PackedStringArray(row6.map(func(x): return "<td>%s</td>" % x if x == row6[0] or x == row6[row6.size() - 1] else "<td class=\"num\">%s</td>" % x))) + "</tr>")
		H.append("</tbody></table></div>")
	H.append("<h3>定义、分母与数据缺口</h3><ul class=\"gaps\">")
	for ln2 in _sf_intro_lines():
		H.append("<li>%s</li>" % _esc(str(ln2).replace("**", "").trim_prefix("- ")))
	for sec in ["parry", "perfect_block", "perfect_block_saves"]:
		var gl = m["sf"].get(sec, {}).get("gaps", [])
		if gl is Array:
			for g in gl:
				H.append("<li>%s</li>" % _esc(str(g)))
	H.append("</ul></section>")
	return "\n".join(PackedStringArray(H))

func _sf_compact_lines(bb: bool) -> Array:
	var m := _sf_rows()
	var esc := Callable(self, "_bb") if bb else Callable(self, "_sf_plain")
	var L: Array = []
	L.append("[b]专项因素（4.5）：弹反 · 完美拦网 · 救起完美拦网[/b]" if bb else "【专项因素（4.5）：弹反 · 完美拦网 · 救起完美拦网】")
	if not bool(m["ok"]):
		L.append("本报告未包含 special_factors（分析器版本过旧或分析失败），本节不可用。")
		return L
	for gl in _sf_global_lines():
		var s1 := str(gl).trim_prefix("- ").replace("**", "")
		L.append(s1 if not bb else esc.call(s1))
	for tr in m["teams"]:
		var t := int(tr["team"]); var ts := str(t)
		L.append("[b]%s（队伍%d）[/b]" % [esc.call(_team_prefix(t)), t] if bb else "%s（队伍%d）" % [_team_prefix(t), t])
		var pr: Dictionary = tr["parry"]
		L.append("弹反｜全队：%d 次，占可判一触 %s（first_total=%s），占一触攻球 %s；回合胜/负/未对应 %s/%s/%s" % [int(pr.get("parry_n", 0)), _sf_pctv(pr.get("parry_share")), _sf_n(pr.get("first_total")), _sf_pctv(pr.get("parry_share_of_first_attacks")), _sf_n(pr.get("rally_won")), _sf_n(pr.get("rally_lost")), _sf_n(pr.get("outcome_unlinked"))])
		for hr in m["humans"][ts]:
			var hp: Dictionary = hr["parry"]
			L.append("  · %s：弹反 %s 次，占可判一触 %s，占一触攻球 %s；回合胜/负/未对应 %s/%s/%s" % [str(hr["name"]), _sf_n(hp.get("parry_n")), _sf_pctv(hp.get("parry_share")), _sf_pctv(hp.get("parry_share_of_first_attacks")), _sf_n(hp.get("rally_won")), _sf_n(hp.get("rally_lost")), _sf_n(hp.get("outcome_unlinked"))])
		for ar in m["ai"][ts]:
			if int(ar["parry"].get("parry_n", 0)) > 0:
				L.append("  · %s：弹反 %s 次，占可判一触 %s，占一触攻球 %s；回合胜/负/未对应 %s/%s/%s" % [str(ar["name"]), _sf_n(ar["parry"].get("parry_n")), _sf_pctv(ar["parry"].get("parry_share")), _sf_pctv(ar["parry"].get("parry_share_of_first_attacks")), _sf_n(ar["parry"].get("rally_won")), _sf_n(ar["parry"].get("rally_lost")), _sf_n(ar["parry"].get("outcome_unlinked"))])
		var pb: Dictionary = tr["pb"]
		L.append("完美拦网触球｜全队：+1 %s / -1 %s / 观察尝试 %s，成功率 %s；直接拦网得分 %s；被对方救起 %s（%s）；本方续防 %s；其他得分 %s / 无对应 %s" % [_sf_n(pb.get("success")), _sf_n(pb.get("failed")), _sf_n(pb.get("attempts")), _sf_pctv(pb.get("success_rate")), _sf_n(pb.get("block_points_after_pb")), _sf_n(pb.get("pb_success_saved_by_opponent")), _sf_pctv(pb.get("saved_rate")), _sf_n(pb.get("pb_success_own_side_continued")), _sf_n(pb.get("pb_success_other_point")), _sf_n(pb.get("pb_success_unlinked"))])
		for hr2 in m["humans"][ts]:
			var hb: Dictionary = hr2["pb"]
			if bool(hb.get("observed", false)):
				L.append("  · %s：+1 %s / -1 %s / 尝试 %s，成功率 %s；直接拦网得分 %s；被对方救起 %s（%s）；本方续防 %s；其他得分 %s / 无对应 %s" % [str(hr2["name"]), _sf_n(hb.get("success")), _sf_n(hb.get("failed")), _sf_n(hb.get("attempts")), _sf_pctv(hb.get("success_rate")), _sf_n(hb.get("block_points_after_pb")), _sf_n(hb.get("pb_success_saved_by_opponent")), _sf_pctv(hb.get("saved_rate")), _sf_n(hb.get("pb_success_own_side_continued")), _sf_n(hb.get("pb_success_other_point")), _sf_n(hb.get("pb_success_unlinked"))])
			else:
				L.append("  · %s：完美拦网触球未观察（—，不当作0次/0%%）" % str(hr2["name"]))
		for ar2 in m["ai"][ts]:
			if bool(ar2["pb"].get("observed", false)):
				var ab: Dictionary = ar2["pb"]
				L.append("  · %s：+1 %s / -1 %s / 尝试 %s，成功率 %s；直接拦网得分 %s；被对方救起 %s；本方续防 %s；其他/无对应 %s/%s" % [str(ar2["name"]), _sf_n(ab.get("success")), _sf_n(ab.get("failed")), _sf_n(ab.get("attempts")), _sf_pctv(ab.get("success_rate")), _sf_n(ab.get("block_points_after_pb")), _sf_n(ab.get("pb_success_saved_by_opponent")), _sf_n(ab.get("pb_success_own_side_continued")), _sf_n(ab.get("pb_success_other_point")), _sf_n(ab.get("pb_success_unlinked"))])
		var sv: Dictionary = tr["saves"]
		var svnote := "—"
		if sv.get("save_share") != null:
			svnote = "%s/%s（%s）" % [_sf_n(sv.get("saves")), _sf_n(sv.get("opp_pb_success_total")), _sf_pctv(sv.get("save_share"))]
		L.append("救起完美拦网｜全队：救起 %s 次（触球类型：%s）；救起后救方最终得分 %s / PB方最终得分 %s / 未对应 %s；救起/对方PB成功 %s" % [_sf_n(sv.get("saves")), _sf_kinds(sv.get("save_touch_kinds")), _sf_outcome(sv, "saver_team_won"), _sf_outcome(sv, "pb_team_won"), _sf_outcome(sv, "unlinked"), svnote])
		for hr3 in m["humans"][ts]:
			var hs: Dictionary = hr3["saves"]
			L.append("  · %s：救起 %s 次（%s）；救起后救方得分 %s / PB方得分 %s / 未对应 %s" % [str(hr3["name"]), _sf_n(hs.get("saves")), _sf_kinds(hs.get("save_touch_kinds")), _sf_outcome(hs, "saver_team_won"), _sf_outcome(hs, "pb_team_won"), _sf_outcome(hs, "unlinked")])
		for ar3 in m["ai"][ts]:
			if ar3["saves"].get("saves") != null and int(ar3["saves"].get("saves", 0)) > 0:
				var asv: Dictionary = ar3["saves"]
				L.append("  · %s：救起 %s 次（%s）；救起后救方得分 %s / PB方得分 %s / 未对应 %s" % [str(ar3["name"]), _sf_n(asv.get("saves")), _sf_kinds(asv.get("save_touch_kinds")), _sf_outcome(asv, "saver_team_won"), _sf_outcome(asv, "pb_team_won"), _sf_outcome(asv, "unlinked")])
	L.append("口径与缺口：")
	for ln2 in _sf_intro_lines():
		var s2 := str(ln2).trim_prefix("- ").replace("**", "")
		L.append(s2 if not bb else esc.call(s2))
	for sec in ["parry", "perfect_block", "perfect_block_saves"]:
		var gl2 = m["sf"].get(sec, {}).get("gaps", [])
		if gl2 is Array:
			for g in gl2:
				var s3 := str(g)
				L.append("· " + (s3 if not bb else esc.call(s3)))
	return L

func _sf_plain(s: String) -> String:
	return s

func _sf_dash(v: Variant) -> String:
	return "—" if v == null else str(v)
