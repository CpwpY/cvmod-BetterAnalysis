# BetterAnalysis 0.4.0 — 比赛解说与赛后分析（兼容《赛博排球》0.73.1 / 0.73.2）

> **0.4.0 主题：分析与解说全面补齐“弹反 / 完美拦网 / 救起完美拦网”，并重写实时与回放文案。**
> 用户 0.4.0 更新后：**删除专业/数据口吻，不提供口吻自选，只保留激情+轻松固定 7:3**；报告口吻同步固定为“激情+轻松（7:3）”。本版不包含空摘专题（仍延后）。纯本地模板/数据：不联网、无需 API key、不写回放/`player_db`/游戏状态，只读游戏与 `player_db` 快照。

## 0.4.0 新功能与变更

### A. 赛后分析新增 4.5 专项因素（报告四端）

- `ba_replay.gd`（`ANALYZER_VERSION 0.4.0`）顶层新增 `special_factors`（schema `ba_special_factors/1`），含 `parry` / `perfect_block` / `perfect_block_saves` 三块，各含 `global`、`teams["1","2"]`、`by_segment`、`by_team_human`、`by_human`、`gaps` / `definitions`；`points`/`records` 等既有字段保持兼容。
- **弹反**：按版本化口径统计（0.73.2+ 对方击球者且速度>2000、禁区处理；0.73.0/0.73.1 >1500；旧版保留 legacy 2000 口径，0.73.1/0.73.2 口径与 0.3.2 一致）；单位为人、队伍、全局；字段 `parry_n`、`first_total`、`first_attack_total`、`parry_share`、`parry_share_of_first_attacks`、`rally_won/lost/unlinked`。只统计 `atk_first` 的一触攻球，不含 `second_atk`/`attack`。
- **完美拦网触球**：按 `perfectBlock` 原始字段统计 `success(+1)`、`failed(-1)`、`attempts`、`success_rate`、`block_points_after_pb`、`pb_success_direct_block_point`、`pb_success_saved_by_opponent`、`pb_success_own_side_continued`、`pb_saved_then_pb_team_won`、`pb_saved_then_saver_team_won`、`saved_rate` 等；**+1 是时机命中，不等同拦网得分**。成功事件与同队同人 `block` 触球按 `frame ∈ [pb.frame−24, pb.frame+2]` 最近匹配；直接拦网得分仅当该触球是回合最后一触且 `point.kind=block`、得分方=同队同人。匹配不到记 `unlinked`，不硬配、不补 0。旧于 0.72.10 的回放未观察到该字段 → 全部 `null`，报告显示“—”，缺口写明不可评。
- **救起完美拦网**：PB 成功触球后同一 rally **紧邻下一次触球**若属于对方队，记该触球者为“救起完美拦网”1 次（`save_touch_kinds` 区分 dig/atk_first 等；`save_outcomes` 区分救方最终得分 / PB 方最终得分 / 未对应）；同一队下一触则记 PB 方 `own_side_continued`；无下一触进入直接拦网得分/其他/无对应分类。被救起占比 `saved_rate`、队伍口径 `save_share`、`saves_unattributed` 均单列。**是 `touches + perfectBlock` 的序列推断，非官方字段；不区分 0.15s dig 锁后补防与主动/被动起球，救起≠得分**。
- **报告四端**（Markdown / HTML / BBCode / 纯文本）新增 `4.5 专项因素：弹反 · 完美拦网 · 救起完美拦网`：全场合计、分队、真人/相关非真人段表格或紧凑行、口径/分母/缺口说明；MD 与 HTML 为表格（HTML 自包含内联样式，无外链/脚本）。报告关键分/标签里旧“完美拦网成功(E11)”改为“完美拦网触球(E11，时机命中≠拦网得分)”。

**真实 0.73.1 回放 `replay_20270102_041614.bin`（38MB/94 回合/1273 触球）分析实测**：
- 弹反全队 69/340 可判一触 = 20.3%，占一触攻球 69/106 = 65.1%（红 31、蓝 38）；CPY 22/156=14.1%（胜19/负3），xinyi 32/148=21.6%（胜6/负26）。
- 完美拦网触球：+1 82 / −1 74 / 尝试 156 / 成功率 52.6%；全队直接拦网得分 38、被对方救起 33（40.2%）、本方续防 11。CPY 70/51/121=57.9%（直接 37、被救 23=32.9%、本方续防 10）；xinyi 12/23/35=34.3%（直接 1、被救 10=83.3%、本方续防 1）。
- 救起完美拦网：33 次（33/82=40.2%）；救起后救方最终得分 13、PB 方 20、未对应 0；触球类型 dig 20 / atk_first 13；CPY 作为被拦方救起 5（最终 5 分），xinyi 救起 9（atk_first 8/dig 1，最终 2 分）；红队救起 10/对方 PB 成功 12=83.3%，蓝队 23/70=32.9%。
- 旧回放回归：0.72.10 `replay_20261222_144633.bin` legacy 弹反 18，`first_handling/first_total/first_fast/first_parry_fast` 与 0.2.0 基线逐项一致；0.69.4 `replay_20261215_235055.bin` PB/救起全部 `null`（“—”），弹反 legacy 可评。

### B/C. 实时与回放解说：固定 7:3、新事件、文案扩至 792 条

- **只留 hype（激情）/ light（轻松）两音色，固定 7:3，不可自选**：引擎 `_tone_for()` 固定 `_tone_step=(_tone_step+3)%10` → `H,H,H,L,H,H,L,H,H,L`（每 10 句 7 激情 / 3 轻松，重置后归零，不随机漂移）；回放 `_build_replay_cues()` 独立按实际收录句序走同一 7:3。设置页删除口吻下拉与轻松浓度滑杆，只留只读“解说口吻：激情+轻松（7:3）”；`DEFAULT_CONFIG` 删除 `tone_mode`、`mix_light_ratio`、`long_rally_touches`；旧配置这些键被忽略，其余兼容项保留；旧 `pro/data/mixed/空` 输入在报告与渲染中一律归一为“激情+轻松（7:3）”。
- **新增/调整事件**（`ba_engine.gd`）：
  - **E21 打手出界**：`_handle_point` 中拦网触球为最后一触、无下一触、球出界且得分方=攻方。priority 1、rank 6.5、dur 3.2s、`force_ai_prefix=true`、加入 `POINT_EVENTS`；ctx 提供 `攻手名`、`球员名`=攻手、`拦网人名`、`队名`=得分攻方、`对方`=拦网方、比分/局分/分差。每条模板明确“打手出界”。
  - **E22 拦网触球但没拦住、队友保护继续**：拦网触球后下一触归拦网方（队友保护/调整）。priority 2、rank 同 E08=2、dur 3.0s、`force_ai_prefix=false`、**不进 `POINT_EVENTS`**；ctx 提供 `拦网人名`、`接球人名`、`球员名`=接球人、`队名`=拦网方、`对方`=攻方、比分；每条模板明确“没拦住 + 球留本方半场 + 保护/顶上 + 回合继续”。回放逐球节奏也纳入 E22。
  - **E23 拦网触球没拦住、界内落本方半场、攻方得分**：同 E21 但 `_pending_fall_in==true`、球界内落在拦网方半场且攻方得分。priority 1、rank 6.5、dur 3.2s、`force_ai_prefix=true`、加入 `POINT_EVENTS`；ctx 同 E21；每条模板明确“没拦住 + 界内落本方半场 + 攻方得分”。
  - **E08 收窄**：只在拦网触球后下一触归攻方时出现；球留拦网方半场由 E22 接管；死球且拦网最后一触由 E21/E23 接管；E10 仍负责拦网方直接得分。
  - **E11 语义中性化**：由“完美拦网成功”改为“完美拦网触球/时机命中”，模板禁用“成功/拦死/得分/拿分/封了回去/拿下/稳了/掌握回合主动权”等结果断言；E11 仍即时 P0，不改比分/计数；E12 开关文案改为“完美拦网未触发（E12，默认关）”。
  - **E19 彻底删除**：事件、`EV_META`、`_long_rally_fired`、配置/回放节奏标签、报告关键分筛选与“长回合/8 拍”文案全部清理。
  - 判定优先级：E21/E23 排在 E10(`block_n>0` 拦网得分) 之后、E07/E09/GEN 之前；同 prio1 下 rank 6.5 高于 E13 的 rank 6。若同一回合先前已有一次 E08/E22，后续再次出现拦网触球并成为最后一触仍可进入 E21/E23；E08/E22 每回合最多一条。
- **模板 `ba_templates.gd`（109,397 B）**：`TONES=["hype","light"]`、`TONES_CN` 为激情/轻松、`FIXED_MIX_LABEL="激情+轻松（7:3）"`；**22 事件（E01–E18、E20、E21、E22、E23，无 E19）× 每口吻 18 条 × 2 口吻 = 792 条主模板**（全部去重）+ SAFE 44 条 + GENERIC 2 条。每事件每口吻 6 条核心句 × 3 开场白（hype：来，看这一球！/好球来了！/镜头跟上！；light：哎哟喂，/场边看球——/来，慢慢看——）。占位符按 lead 0.4.0 清单逐事件白名单校验；E09/E15 不含 `{球员名}`；无 `{长回合拍数}`。详见 `D:/dsh-data/bot-workspace/mod_projects/BetterAnalysis_实时解说模板_审核稿_v0.4.md` 与 `BetterAnalysis_0.4.0_evidence/templates_audit.json`。
- **设置/回放/报告**：设置 hint、节奏标签同步（逐球 / 关键时刻，均含“完美拦网触球”且无“长回合”）；报告 `REPORT_VERSION 0.4.0` 四端固定口吻；面板状态与自动保存文件名使用 `激情轻松7比3`；`_make_report` opts 只传节奏/生成时间；旧配置自动迁移忽略旧口吻键。

### 实测与证据（真实 Steam 0.73.1 + 恢复源 0.73.2 兼容口径）

| 探针/回归 | 结果 | 说明 |
|---|---|---|
| `_ba_special_factors_probe.gd`（真实 041614/144633/235055） | **105 / 0** | special_factors 数值、分母、null 不可评、四端 4.5、固定口吻、旧基线一致 |
| `_ba_parry_0732_probe.gd`（0.73.1/0.73.2 合成回归） | **51 / 0** | 0.3.2 弹反/禁区/报告回归保持 |
| `_ba_engine_040_probe.gd`（新事件/口吻/离线） | **26 / 0** | E22/E08/E21/E23/E10/E11/E12、7:3 精确轮换、旧配置忽略、offline block_outcome、无 E19 |
| `_ba_engine_test_probe.gd`（旧回归适配 0.4.0 期望） | **57 / 0** | 原 50/7 的 7 个失败均为旧文案/旧口吻/E19 旧预期，已更新 |
| `_ba_hud_probe.gd`（windowed，1920×1080 等） | **68 / 0** | 新模板长句、超长昵称、E11 长文案、F8 开关全部通过 |
| `_ba_settings_040_probe.gd`（windowed） | **39 / 0** | 无口吻/浓度控件、固定说明、无旧词残留、真实鼠标开关/恢复默认/旧配置迁移、无横向溢出 |
| `_ba_replay_040_probe.gd`（真实 041614 窗口实播） | **36 / 0** | 183 cues 仅 hype/light 且精确 7:3；E22 逐球、E23 关键句；1×/3× 暂停 seek、HUD 对齐、播完自动保存 MD+HTML、四端 4.5/固定口吻、面板/复制 |
| 真实 041614 新引擎离线记录 | 218 条 | E11 82、E10 43、E08 35、E13 19、E07 20、E22 4、E09 3、E16 3、E18 3、E23 1、E02 1、GEN 1；E23=rally 83 `block_fail_own`；E21 本场 0（合成探针覆盖） |

- 证据目录：`D:/dsh-data/bot-workspace/mod_projects/BetterAnalysis_0.4.0_evidence/`（`analysis/`、`engine/`、`realtime/`、`templates_audit.json`、模板生成脚本副本、发布日志与上架回执）。HTML 4.5 专节已用 Edge headless 截图人工复核（`analysis/html_041614_45_top.png`）。
- 旧 0.3.2 源/zip 仍保留于 `_archive/BetterAnalysis_0.3.2_20261231/`；本版不改动用户存档、`player_db`、真实回放源或其它 mod。

### 0.4.0 限制与口径提醒

- **Steam 当前为 0.73.1**：0.73.2 兼容沿用 0.3.2 的恢复源口径/合成探针，不是 0.73.2 实机新录回放；**Android 真机未测**。
- E21/E22/E23 均为触球链 + 弹道/死球事件推断，不是游戏官方逐球字段；`fall_in`/发球方等由快照推断，`打手出界`特指“拦网触球后出界且攻方得分”，不含未触手出界（E09）或拦网方直接得分（E10）。
- 完美拦网触球 +1 不等于拦网得分；救起完美拦网为下一触序列推断，无法区分 0.15s dig 锁后补防与主动/被动，救起不等于得分；PB 未匹配到触球/回合的样本单列 unlinked，不硬配。
- 真实 041614 中 E21=0、E22=4、E23=1 只是该场样本；E21/E23 死球归因依赖 `_pending_fall_in`，旧回放或异常录制若缺 fall/is_in 字段可能无法判定，报告缺口与探针覆盖为准。
- 模板数量多但开场白在各事件间复用（3 个开场白 × 6 条核心句）；轻松口吻只调侃球/网/比分/场面，不针对真人；若后续要更大句式差异可继续扩核心句，不改变本版契约。

---


> **0.3.2 适配《赛博排球》0.73.2 的弹反/严禁弹反区域规则，兼容 0.73.1 与旧回放**；实时 HUD、回放解说、赛后报告与 0.3.1 关闭态性能修复全部保留。保留 0.1.0 实时局面解说与 0.2.0 回放自动解说/赛后报告；**空摘/完美拦网专题使用分析仍延后，本版未包含**。
> 纯本地模板/数据：不联网、无需 API key、不写回放/`player_db`/游戏状态；真人原始显示名，无真人槽位按实际角色叫“人机主攻/副攻/二传”。

## 0.3.2 弹反规则适配（0.73.2 原生口径 + 0.73.1 兼容）

- **原生 0.73.2**（源码对照）：`is_parry_ball()` = 来球 `shooter` 存在且 `shooter.team != 自己队伍` 且 `ball.speed > 2000`；`is_parry_forbidden()` = `is_parry_ball` 且 `team.is_in_no_parry_zone(player)`。禁区来自 `Game.match_settings.no_parry_zone_percent`（-100..100；正数从网前 `web_dis < ground_size*pct/100`，负数从底线 `web_dis > ground_size*(1-|pct|/100)`，边界严格不等号；`on_atk_enter`/`atk_add_force` 在禁区内提前 return，不产生弹反/攻球触球）。**0.73.0/0.73.1 旧规则**：`ball.shooter` 存在、`shooter.team != team`、`ball.speed > 1500`，无禁区。
- **分析器版本分流**：`meta.version >= 0.73.2` → 对方击球者 + `in_speed > 2000`；`0.73.0/0.73.1` → 对方击球者 + `in_speed > 1500`（不再漏 1500–2000 弹反）；`<0.73.0` 保留旧 BA/player_db 2000 口径（旧回放 `144633` 一触统计与 0.2.0 基线逐项一致）。来球击球者取上一帧 `ball.shooter` 归属，缺失时用同回合上一触队伍兜底；旧版不启用 shooter 条件。
- **0.73.2 禁区处理**：`ba_replay`/`ba_report` 新增分类 **`atk_first_no_parry`（禁区内一触攻，非弹反）**。支持从 `meta.match_settings`、`meta.no_parry_zone_percent` 或 `match_settings`/`room_attributes` 数据包读取设置（若回放附带）；按触球帧球员 `|x|` 与 `ground_size=900×court_size_factor` 模型判定（每队 3 槽、地图未旋转的近似，详见数据缺口）。触发者为“速度达到弹反档位但在禁区内”的一触攻：不计入 `parry`/弹反爱好者，四端报告（Markdown/HTML/BBCode/纯文本）与缺口说明同步显示。**原生 ReplayRecorder 只录 unitInfo 球/球员/比分，不录 match_settings/no_parry_zone_percent；BetterReplay 0.5.2+ 会把录制时的 match_settings（含 no_parry_zone_percent、court_size_factor）写进 `meta.match_settings`，本分析自动读取并应用禁区**（合成 `meta.match_settings` 已测；未拿到 BR 0.5.2 实际回放文件实跑）。未附带设置的原始录制，报告明确写“无法从文件独立复核禁区”，仅按“对方击球者 + >2000”判定；实机禁区内弹反尝试被游戏拦截，不会产生 atk 触球，故不会被误计为弹反。若未来录制器/测试回放附带设置则自动应用严格禁区。
- **报告**：`快弹反` 统一为 `弹反`；派生标签/建议/手牌表加入禁区一触攻类别（标 `not_comparable`，不直接对比 player_db 弹反爱好者）；`ANALYZER_VERSION`/`REPORT_VERSION` 升 0.3.2。实时 HUD/回放解说默认/0.3.1 关闭态性能修复代码路径不变。
- **实测（真实当前 Steam v0.73.1 + 恢复源 0.73.2）**：
  - 真实 Steam **0.73.1**：`_ba_engine_test_probe` **57/0**、`_ba_hud_probe` **68/0**。
  - 恢复源 **0.73.2 PC 测试副本**（`_ba_0732_pc_test`，Godot 4.6 headless `res://tools/match_settings_probe.tscn`）：**282 PASS / 全部通过**，覆盖原生 `is_parry_ball`（对方高速 true；己方/低速/等于2000/无击球者 false）、`is_in_no_parry_zone` 正负 20% 网前/底线 10%/30% 两队、禁区内 `on_atk_enter` 不改球速/状态、离开禁区恢复攻球。
  - **BA 合成回放/快照探针 51/0**：0.73.2 速度 2500 正常弹反；2500 在禁区（20%：x=90/179.9；-20%：810/720.1；100%：899；court×1.2：180<216）→ 非弹反；边界 x=180/720/900、court×1.2 x=270 → 弹反；速度 2000 严格不算/2000.1 算；1500/1700/1500–2000 在 0.73.2 不算；同队击球者不算；设置可从 meta/packet 读取；0.73.1 1500 不算、1500.1/1700/1800/1999.9/2000/2500 算（并忽略 0.73.2 禁区设置）；0.72.10 legacy 1700 不算/2500 算；MD/HTML/BBCode/plain 同步含新分类或规则/禁区缺口。
  - 旧回放 `replay_20261222_144633.bin`（0.72.10）重跑：`first_handling/first_total/first_fast/first_parry_fast` 与 0.2.0 基线 **0 差异**。
- **限制**：Steam 当前 0.73.1，无 0.73.2 可运行完整游戏/无 0.73.1–0.73.2 实机录制回放；0.73.1/0.73.2 规则由恢复源原生探针 + 等价合成回放覆盖，不是真机/实机 `.bin` 实测；Android 真机未测；`.bin` 不携带 match_settings 时禁区只能依赖游戏拦截与报告缺口，不能从文件独立复核；`ground_size=900×court_size_factor`/3 槽/未旋转为模型近似；空摘/完美拦网专题统计仍延后。证据：`BetterAnalysis_0.3.2_evidence/`、`BetterAnalysis_0.3.2_热修复测试与发布日志.md`。

## 0.3.1 关闭态热修与真实 0.73.0 复核

- **用户反馈**：Android 0.73 真机托管房“关掉实时解说后仍严重卡顿”，且该局无回放。0.3.0 的 disabled 快速路径虽已去掉引擎/字幕重排，但节点仍保持 `_process`+`_physics_process` 每帧回调；Android 触屏下仍 4 Hz 调上下文（含可能扫全树的 Window 缓存）与占用区扫描（CardControl/移动控件）并刷新按钮；`on_perfect_block_result` 仍绑定（0.73 Apocalypse AI 会增加触发）；GameCanvs 子树信号仍挂着。
- **0.3.1 修复**：关闭后立即 `set_process(false)` + `set_physics_process(false)`、解绑全部 perfectBlock 信号、隐藏字幕面板、清空引擎/计时缓存；不再有每帧回调/字幕/换行/安全区/占用区/引擎/context 工作；只保留 **1 Hz Timer 看门狗**（实测约 **0.031 ms/次**）等待设置页/回放/报告并更新“解说 关”小按钮。F8、触屏按钮、设置页任意入口都能重新唤醒并恢复全部功能；设置页/报告面板/回放/后台分析存在时自动短暂唤醒，结束后再次停用；`_exit_tree` 断开 GameCanvs 信号（真实 0.73 关闭/退出无 BA 堆栈错误）。Enabled 路径保留 0.3.0 全部优化，并进一步把 Window 列表扫描 250ms→1s、占用区缓存 180ms→1s。
- **真实 Steam 0.73.0 实测（本机 game.exe 已更新 v0.73.0；自动化窗口实际 1920×1200/逻辑 1000×625；自然 Stage 对局 15s+3s warmup）**：

| 场景 | 0.3.0 归档 | 0.3.1 最终 |
|---|---|---|
| 0.73 开解说 | avg 33.32 ms / 30.0 FPS；p95 36.21；CPU 22.06%；脚本 0.340+0.042 = **0.382 ms/帧**；字幕正常 | avg 33.34 ms / 30.0 FPS；p95 36.57；CPU 24.42%；脚本 0.293+0.036 = **0.329 ms/帧**；字幕正常 |
| 0.73 关解说 | avg 33.35 ms / 30.0 FPS；p95 40.29；CPU 21.07%；仍每帧 proc+phys **0.029 ms/帧** | avg 33.35 ms / 30.0 FPS；p95 39.68；CPU 27.29%；**无 `_process`/`_physics_process` 回调、无字幕/布局/context 样本；15s 仅 watchdog 14 次共 0.44 ms（≈0.031 ms/次）** |
| 0.73 开 vs 关帧时间 | 33.32 vs 33.35 ms（相同） | 33.34 vs 33.35 ms（相同） |

> 关键：本机真实 0.73.0 在自动化窗口即使 BA 关闭/零回调也固定约 **33.3 ms（30 FPS）**，不是 0.72.10 的 60 FPS；0.3.1 开/关帧时间完全一致（33.34 vs 33.35 ms），CPU 差异在 15s 自然对局波动内。因此该 30 FPS 属游戏/测试环境侧，不能证明或解释用户真机“严重卡顿”；但可确认 **0.73 下关闭 BA 后自身没有逐帧工作**。**Android 真机/APK 仍未测**，用户真机卡顿需 A/B 定位：请确认实际安装版本（0.3.0/0.3.1）、关闭方式与触屏按钮是否显示“解说 关”、同局启用的其他 mod（BetterReplay 0.4.0 的 Glow 兜底/AutoCounter/BetterControls/BetterSkin 等）、是否只在托管房/主机/某张图/某网络、并提供 `[BetterAnalysis] loaded version=...` / `enabled=...` 与 SCRIPT ERROR 的 logcat 或 `user://logs`。可选对照：同一房内 (a) 仅 BA 且开关关 (b) 卸载 BA (c) 仅其他 mod，比较帧率；若 (a)≈(b) 而仍卡，则主因在游戏/网络/其他 mod。
- **真实 0.73 回归（最终 0.3.1）**：引擎 **57/0**、PC HUD **68/0**、设置 **45/0**、布局+真实鼠标 **17/0**、覆盖层 **14/0**、完美拦网信号 **5/0**、**关闭态/唤醒探针 19/0**；强制移动端 **0.73 还原工程副本**（Godot 4.6，仅测试副本环境开关强制 mobile，非 Android 真机）**HUD 219/0 + 关闭态/唤醒 19/0**（按钮“解说 关”可见并可点击重开、设置页唤醒并注入 22 个控件）。真实 0.73 下本地化/Glow/新设置未引发 BA 每帧错误。0.73 回放控制 52 项本轮未重跑（0.3.0 在 0.72.10 上通过；回放器未变）。

## 1. 0.3.0 修复了什么（实测根因与前后量化）

## 1. 0.3.0 修复了什么（实测根因与前后量化）

玩家反馈“开启实时解说后游戏好卡”。在真实窗口逐帧采样并用分段计时（`BA_PROFILE=1` 可选开关，默认关闭；不依赖日志猜测）定位到 0.2.0 实时路径的真实热点：

| 根因（0.2.0 实测） | 修复（0.3.0） |
|---|---|
| **`Game.is_typing()` 每次调用扫描整棵场景树找 `Window` 节点**：真实 0.72.10 实测 **0.64–0.77 ms/次**；旧版每帧在 `_physics_process`、`_process`、`_update_touch_toggle`、字幕布局后调用 3–4 次 → 约 2–3 ms/帧。 | `_is_typing_fast()` 直接看 `root.gui_get_focus_owner()` 与缓存的可见 Window 列表（250 ms 节流刷新，语义等价）；上下文检查节点引用缓存，每帧只算一次。`_can_show_hud_context` 微基准 **678.7 µs → 25.3 µs/次**。 |
| **字幕可见期间每帧重新算 key、查安全区、换行/字体测量/重排**：旧版把每帧移动的地面线 `gy` 放进布局 key，导致字幕显示期间每帧 `_layout_caption`；强制移动端 **5.59 ms/次 × 299 次/15s**（其中换行测量 4.20 ms/次），PC 0.83 ms × 404 次/15s。 | `_apply_caption` 事件驱动：同字幕（seq/text/tone/event/模式）且视口不变时直接返回；只有新字幕、配置/字体/透明度/偏移/回放模式/视口/安全区变化才布局；地面线不入 key。缓存安全区/占用区、CJK 换行与字宽测量结果（按字体/字号/宽度/文本）。 |
| **`_update_touch_toggle` 每帧运行且先算上下文**：PC 上虽无触屏仍每帧跑（0.86 ms/帧）；强制移动端每帧重扫控件并定位（2.13–2.33 ms/帧）；字幕布局后还额外再跑一次。 | 仅触屏 UI 启用；节流 250 ms（4 Hz），新字幕布局后强制刷新一次；非触屏直接隐藏并返回；占用区 180 ms 缓存；PC 不执行触控定位。 |
| **关闭解说后仍在做无用功**：关闭 `enabled=false` 后 `_physics_process` 仍读快照、跑事件引擎，`_process` 仍查上下文、跑 tick/触控按钮。 | 关闭后跳过快照/引擎/上下文/字幕布局（重置一次引擎状态）；PC 仅保留约 4 Hz 设置页轮询与回放挂载检查；强制移动端仅 4 Hz 低价更新触控开关以保留“解说 开”按钮。 |
| **引擎/每帧分配**：`tick()` 每次 `duplicate(true)`；`_update_prev`/`_accumulate_counters` 每帧新建 6 个球员 dict；无 E20 时仍构建名册事件；完美拦网信号绑定每帧查一次。 | `tick()` 返回当前只读 caption（无新字幕时主路径根本不调用 tick）；计数器/队伍状态原地更新；E20 默认关闭时跳过名册事件构建（保留基线，开启后照常检测）；信号绑定 250 ms 节流；无缓冲对象泄漏/无 Tween 增多。 |

**未用降功能换性能**：240 句模板/默认混合口吻/频率“多”/四类默认关/E01–E20/打断与时长/称谓规则/覆盖层避让/双端安全区全部保持；回归全过（见 §4）。HUD 本身只是单个小 PanelContainer + Label + 小按钮，无全屏 `_draw`/无每帧 `queue_redraw`/无大阴影；实测 draw calls 增量约 +1.6 次/帧、VRAM 基本不变，瓶颈是 GDScript 主线程而非 GPU overdraw。

### 1.1 前后实测对比（真实 `game.exe` 0.72.10 窗口化，隔离 `APPDATA`；强制移动端为 D 盘 0.72.10 还原工程副本 + Godot 4.6，非 Android 真机）

CPU 为外部 psutil 采样 `game.exe` 进程 CPU 时间/窗口墙钟（单核百分比）；帧时间来自探针 `_process` 逐帧墙钟；分段耗时为 `BA_PROFILE=1` 探针计时（旧版为同位置插桩的 0.2.0 副本，新版为最终代码）。

| 场景（自然 Stage 对局） | 0.2.0 基线 | 0.3.0 优化后 | 变化 |
|---|---|---|---|
| **PC 真实游戏 · 开启解说** | CPU **80.36%**；平均 16.67 ms / 60.0 FPS；p95 18.59 ms；p99 19.87 ms；max 21.02 ms（15 s，HUD 可见 46.6%） | CPU **56.52%**；平均 16.67 ms / 60.0 FPS；p95 **17.83 ms**；p99 19.16 ms；max 26.93 ms（20 s，HUD 可见 29.0%） | CPU **−23.8 个百分点（−29.6%）**；p95 −0.76 ms；PC 60Hz 上限下平均帧持平，CPU 余量明显更大 |
| **PC 真实游戏 · 关闭解说** | CPU 55.44%；平均 16.68 ms；p95 17.69 ms | CPU 56.64%；平均 16.67 ms；p95 17.70 ms | 开启相对关闭的 CPU 增量：基线 **+24.9 pp** → 优化后 **≈0（−0.1 pp，运行噪声内）** |
| **PC 实时路径脚本耗时（每帧平均）** | `phys` 1.756 ms + `proc` 2.640 ms = **4.396 ms/帧**；可见字幕时 `proc` 最高 6.62 ms | `phys` 0.542 ms + `proc` 0.046 ms = **0.588 ms/帧** | **−86.6%（约 7.5× 更低）** |
| **PC 关闭解说后脚本耗时** | `phys` 0.463 + `proc` 1.337 = **1.800 ms/帧** | 0.011 + 0.033 = **0.044 ms/帧** | **−97.6%** |
| **强制移动端 · 开启解说** | 平均 **17.92 ms / 55.8 FPS**；p95 **25.17 ms**；max 40.66 ms；CPU **81.94%**；`phys+proc` **9.307 ms/帧**（HUD 可见 36.6%，4 次字幕切换） | 平均 **16.75 ms / 59.7 FPS**；p95 **19.52 ms**；max 50.78 ms（1 次离群）；CPU **37.50%**；`phys+proc` **0.790 ms/帧**（HUD 可见 20.1%，2 次字幕切换） | **+3.9 FPS**；平均 −1.17 ms；p95 **−5.65 ms**；CPU **−44.4 pp（−54.2%）**；脚本耗时 **−91.5%**；≥16.7 ms 的帧：旧 490/838 → 新 425/896 |
| **强制移动端 · 关闭解说** | 平均 16.71 ms / 59.8 FPS；p95 19.79 ms；CPU 53.48%；脚本 `phys+proc` **2.965 ms/帧** | 平均 16.66 ms / 60.0 FPS；p95 18.59 ms；CPU 32.96%；脚本 `phys+proc` **0.181 ms/帧**；`touch_toggle` 仅 4 Hz（0.13 ms/帧摊薄，PC/旧版 2.33 ms/帧） | 关闭解说后脚本 **−93.9%**；移动端开启相对关闭的 CPU 增量：基线 **+28.5 pp** → 优化后 **+4.5 pp（−84%）** |
| **字幕布局次数（每 15–20 s 自然对局）** | 移动端 15 s 内 **299 次**（字幕可见期间每帧一次）；PC 404 次 | 移动端 **1 次** / PC **2 次**（仅字幕切换时；重复文本命中缓存） | 移动端从 299 次/15s 降到 1 次（自然对局可见字幕减少也影响计数；按“每帧不再重排”由代码路径与计数共同验证） |

> 说明：自然对局每场事件/字幕数、HUD 可见比例不同（尤其移动端两轮为 4 次 vs 2 次字幕切换），因此帧时间均值/FPS 受对局内容影响；分段每帧耗时与“关闭 vs 开启 CPU 差值”更直接反映 mod 开销。优化后强制移动端 max 50.78 ms（1 次 >50 ms）为采样期间游戏/环境偶发尖峰，旧版 max 40.66 ms，未宣称消除所有引擎侧卡顿。原始日志见 `mod_projects/BetterAnalysis_0.3.0_evidence/performance/`。

## 2. 功能（0.3.0 保留 0.1.0 + 0.2.0，未新增赛后技巧统计）

- **实时局面解说**：真实 Steam 对局/观战自动 HUD；240 句审核模板（20 类×4 口吻×3）；默认混合口吻（专业为主+轻松约 3:1，关键分更燃）、频率“多”；E12/E20/E04/E06 默认关闭（E04/E06 仅“多”档+开关）；真人原文名、人机按槽位角色；场地下方、低透明底+白描边、实时地面线/PC 选手卡/移动控件/安全区避让、自研 CJK 折行；原生 Message/选手卡/商店/教程/聊天/暂停/设置自动隐藏。PC `F8`，触屏左侧“解说 开/关”悬浮按钮（4 Hz 低频避让）；设置→显示。
- **回放自动解说（0.2.0）**：回放开始自动后台读 `.bin`（在 0.73.0 中回放器/序列化未变，沿用 0.2.0 读取；旧版字段缺失不推断）；与 `ReplayPlayer` 及 BetterReplay 0.4.0 只读 `_speed` 同步；逐球/关键时刻、≥3× 仅关键句、暂停停留、seek 不剧透、结束清字幕并自动存报告；加载提示；回放字幕在 ReplayBar 上方安全区。
- **赛后分析报告（0.2.0）**：局分/走势、全部 Rally 时间轴、关键分、双方真人与 AI 数据、7 维生涯标签只读对照（`style_snapshot.json`）、规则化建议与缺口；Markdown + 自包含 HTML（内联 CSS/SVG）+ 游戏内 BBCode/纯文本；自动保存 `user://BetterAnalysis/reports/`；F10/设置入口面板（看当前/历史、复制、导出、离线分析所选回放、PC 可选 `.bin`）；不写 `player_db`。
- **设置**：`user://BetterAnalysis.json`，新增（0.2.0）`replay_commentary_enabled`、`replay_rhythm`；其余同 0.1.0；即时保存，卸载清理本 Mod 配置与报告。
- **本版新增**：仅上述实时性能修复；`BA_PROFILE=1` 可选分段计时开关（默认关，不影响正常性能；不写日志文件，只通过 `get_perf_state()`/探针读取）。

## 3. 适配 0.73.0 的范围与边界（如实）

- **0.73.0 only**：目标为 0.73.0；本版不承诺/不维护 0.72.10 双兼容。0.73.0 对 BA 的影响（来自 `mod_projects/release_0.73.0_recon.md`）：`ReplayRecorder/ReplayPlayer/replay_bar/ServerProcessor` 未变；新增 Glow 描边、完美拦网 0.15 s 锁、Apocalypse AI 完美拦网、自定义 match settings、大量本地化 `tr()`。BA 不读取/不修改 Glow 或锁；实时 HUD 仍只读 `Game.players/teams/ball/messages`、`GameCanvs` 状态与玩家 `on_perfect_block_result` 信号；回放读取 `.bin` 字段，旧字段缺失按缺失处理。AI 完美拦网走同一玩家信号/字段，按实际槽位角色（人机主攻/副攻/二传）称谓；不硬判为真人技巧。
- **静态依赖审计**：对恢复的 0.73.0 源码检查 BA 依赖的 34 个符号/字段/信号（`Game.version=0.73.0`、`is_typing`、`on_perfect_block_result`、`ReplayPlayer` 信号/字段、`ServerProcessor.is_replay` 等）**34/34 存在**（`0.3.0_evidence/073_static_audit.json`）。
- **未能在 0.73.0 上运行时实测**：本机只有 Windows 0.72.10 `game.exe`（0.73.0 仅官方 Android APK 恢复源码，无 Windows 0.73 运行环境/无 Android 真机）。因此本日志所有真实窗口性能/回归数字来自 **0.72.10 现有可运行游戏 + D 盘强制移动端副本**；**Android 0.73.0 真机未测**，0.73.0 的 Glow/0.15s/AI 完美拦网/本地化/自定义设置的运行时表现未逐一实测；上线后需真机/新版 PC 复核。
- 0.73 本地化：BA 自己的文案为本地模板中文，不受游戏 `tr()` 键影响；原生中心提示避让仍按 `Message` 可见/文本非空，不依赖英文内容；如 0.73 本地化后 UI 节点路径/状态名变化，需实机复核（recon 未见 BA 依赖字段被删）。

## 4. 回归与实测结果（最小充分集；最终代码）

| 项目 | 结果 |
|---|---|
| 环境 | 真实 Windows `D:/Steam/steamapps/common/Cyber Volleyball/game.exe` **v0.72.10**（本机无 Windows 0.73.0）；D 盘隔离 `APPDATA/LOCALAPPDATA`；强制移动端为 `cybervolley07210` 还原工程副本 + Godot 4.6 测试副本（仅此副本强制 mobile，不随包发布） |
| 实时引擎单测（E01–E20/称谓/打断/半途接入等） | **57 / 0** |
| PC HUD 探针（窗口 1920×1080 实际 1920×1200/逻辑 1000×625；避让/换行/长名/穿透） | **68 / 0** |
| 设置功能（持久化/重载/默认值） | **45 / 0** |
| 设置布局 + 真实鼠标 | **17 / 0** |
| 原生覆盖层避让（Message/选手卡/教程/聊天/暂停/设置） | **14 / 0** |
| 真实 Player 完美拦网信号 | **5 / 0** |
| 强制移动端 HUD 全套（多比例/触控/安全区/设置/悬浮按钮） | **219 / 0** |
| 真实回放控制/报告回归（144633，BR 0.4.0，原生暂停/seek/倍速/结束/面板/剪贴板/导出/历史/离线234118/坏包221721） | **52 / 0**（`0.3.0_evidence/replay_regression/`） |
| 性能（真实 PC 开/关，强制移动端开/关，分段计时 + 外部 CPU/RSS） | 见 §1.1 与 `0.3.0_evidence/performance/` |
| 0.73 静态依赖审计 | 34/34 符号存在（非运行时测试） |
| **未做/未验证** | **Android 0.73.0 真机/模拟器/APK 实装未测**；Windows 0.73.0 运行时未测（无可用 0.73 Windows 版）；Glow/0.15s/AI 完美拦网/本地化/新 match settings 的实机交互未逐一回归；0.2.0 全量旧探针本轮未全部重跑（数据审计/大回放/动态配置/221643 加载等沿用 0.2.0 已通过记录；本轮跑了引擎、全部实时 PC、移动端 HUD、真实回放控制 52 项）；强制移动端 1920×1200 且非低端 Android 实机，低端 CPU/GPU 的真实帧率仍需真机验证 |

## 5. 安装与文件结构

`BetterAnalysis.zip` 根目录 10 文件：`config.json`、`BetterAnalysis.gd`、`ba_engine.gd`、`ba_replay.gd`、`ba_report.gd`、`ba_templates.gd`、`style_snapshot.json`、`README.md`、`CHANGELOG.md`、`cover.png`。设置→显示 或 F10 打开报告面板；PC F8 / 触屏左侧悬浮按钮开关实时解说。配置与报告只写 `user://BetterAnalysis*`；不改游戏包、回放、其他 Mod 或 `player_db`。

## 6. 详细记录

- 策划稿：`mod_projects/BetterAnalysis_策划稿.md`（v0.7 0.3.0 记录）
- 项目档案：`mod_projects/betteranalysis.md`
- 0.3.0 性能修复测试与发布日志：`mod_projects/BetterAnalysis_0.3.0_性能修复测试与发布日志.md`
- 证据：`mod_projects/BetterAnalysis_0.3.0_evidence/`（performance 原始日志+外部 CPU/RSS、073 静态审计、回归日志、证据清单）；0.2.0 完整文档与证据保留在原位置。
