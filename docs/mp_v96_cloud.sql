CREATE OR REPLACE FUNCTION public.bs_team_merge(p_leader text, p_snap jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
 t bs_teams%ROWTYPE; v_acc bs_accounts%ROWTYPE;
 v_bf jsonb; v_roster jsonb; v_fit int; v_sf double precision; v_mor double precision; v_man double precision;
 v_mem jsonb; v_mname text; v_ms jsonb; v_mbf jsonb; v_mcrew jsonb; v_mfit int;
 v_msf double precision; v_mmo double precision; v_mman double precision;
 v_ships jsonb := '[]'::jsonb; v_proll jsonb := '[]'::jsonb;
 v_w double precision := 0; v_sfsum double precision := 0; v_mosum double precision := 0; v_mansum double precision := 0;
 v_pow double precision; v_powtot double precision := 0; v_n int; v_eff double precision;
BEGIN
 IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('team', false); END IF;
 SELECT * INTO t FROM bs_teams WHERE leader = p_leader AND status = 'sailing' AND jsonb_array_length(members) >= 2 LIMIT 1;
 IF t.id IS NULL THEN RETURN jsonb_build_object('team', false); END IF;
 v_bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes')='array' THEN p_snap->'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((v_bf->>'power')::double precision, 0))), '[]'::jsonb)
 INTO v_roster FROM jsonb_array_elements(coalesce(p_snap->'crew','[]'::jsonb)) u;
 v_fit := bs_fit_count(v_roster);
 v_sf := bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision,
 (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision);
 v_mor := coalesce(bs_num(p_snap->>'morale'), 50) + coalesce((v_bf->>'morale')::double precision, 0);
 v_man := coalesce((p_snap->'ship'->>'speed')::double precision, 4) * 0.6 + coalesce((v_bf->>'maneuver')::double precision, 0);
 v_pow := bs_combat_power(v_roster, v_fit::double precision, v_sf, v_mor, v_man, 0, 'A');
 v_ships := jsonb_build_array(jsonb_build_object('name', p_leader, 'cast', true, 'power', v_pow));
 v_proll := v_roster;
 v_w := v_fit; v_sfsum := v_sf * v_fit; v_mosum := v_mor * v_fit; v_mansum := v_man * v_fit; v_powtot := v_pow;
 FOR v_mem IN SELECT x FROM jsonb_array_elements(t.members) x LOOP
 v_mname := v_mem ->> 'name';
 IF v_mname IS NULL OR v_mname = p_leader THEN CONTINUE; END IF;
 SELECT * INTO v_acc FROM bs_accounts WHERE name = v_mname;
 IF NOT FOUND THEN CONTINUE; END IF;
 v_ms := v_acc.snap;
 IF v_ms IS NULL OR jsonb_typeof(v_ms) <> 'object' THEN CONTINUE; END IF;
 v_mbf := bs_hero_buffs(CASE WHEN jsonb_typeof(v_ms->'heroes')='array' THEN v_ms->'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(jsonb_set(u, '{id}', to_jsonb('tn|' || v_mname || '|' || coalesce(u->>'id','')), true)), '[]'::jsonb)
 INTO v_mcrew FROM jsonb_array_elements(coalesce(v_ms->'crew','[]'::jsonb)) u;
 v_mfit := bs_fit_count(v_mcrew);
 v_msf := bs_ship_factor((v_ms->'ship'->>'dur')::double precision, (v_ms->'ship'->>'maxdur')::double precision,
 (v_ms->'ship'->>'cannon')::double precision, (v_ms->'ship'->>'armor')::double precision);
 v_mmo := LEAST(100, GREATEST(1, coalesce(bs_num(v_ms->>'morale'), 50) + coalesce((v_mbf->>'morale')::double precision, 0)));
 v_mman := coalesce((v_ms->'ship'->>'speed')::double precision, 4) * 0.6;
 v_pow := bs_combat_power(v_mcrew, v_mfit::double precision, v_msf, v_mmo, v_mman, 0, 'A');
 v_ships := v_ships || jsonb_build_array(jsonb_build_object('name', v_mname, 'cast', false, 'power', v_pow));
 v_proll := v_proll || v_mcrew;
 v_w := v_w + v_mfit; v_sfsum := v_sfsum + v_msf * v_mfit; v_mosum := v_mosum + v_mmo * v_mfit; v_mansum := v_mansum + v_mman * v_mfit;
 v_powtot := v_powtot + v_pow;
 END LOOP;
 v_n := jsonb_array_length(v_ships);
 IF v_n < 2 THEN RETURN jsonb_build_object('team', false); END IF;
 IF v_w > 0 THEN v_sf := v_sfsum / v_w; v_mor := v_mosum / v_w; v_man := v_mansum / v_w; END IF;
 v_eff := GREATEST(0, v_w * (1 - 0.08 * (v_n - 1)));
 RETURN jsonb_build_object('team', true, 'n', v_n, 'tot', v_w, 'eff', v_eff, 'shipf', v_sf, 'morale', v_mor, 'man', v_man,
 'roster', v_proll, 'ships', v_ships, 'powtot', GREATEST(1, v_powtot));
END $function$;
REVOKE ALL ON FUNCTION public.bs_team_merge(text, jsonb) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_fight(p_token text, p_rev bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
<<bk>>
DECLARE
 a bs_accounts%ROWTYPE;
 snap jsonb; e jsonb; enemy jsonb; bf jsonb;
 v_now bigint; v_salt text; v_kind text; v_T int; v_tm double precision; v_pinned boolean; v_tlabel text;
 v_roster jsonb; v_fit int; v_shipf double precision; v_morale double precision; v_man double precision;
 v_morale2 double precision; v_seed bigint; v_rep jsonb; v_kind_r text; v_no boolean; v_ticks int;
 v_loot_r double precision; v_bounty_r int;
 v_stats jsonb; v_gold numeric; v_rep_g numeric; v_bounty_g numeric;
 v_loot numeric; v_gain numeric; v_rg numeric; v_rrep numeric; v_xpg numeric; v_xpb numeric; v_c int; v_ready int; v_xpneed int;
 v_rmap jsonb; v_crew jsonb; v_u jsonb; v_r jsonb; v_dead int := 0; v_wound int := 0; v_enc_kind text;
 v_pl jsonb; v_seize jsonb; v_out jsonb; v_lost int := 0; v_q numeric; v_take numeric; v_cargo jsonb;
 v_g text; v_txt text; v_gold_pl numeric; v_hold numeric; v_used numeric; v_hurt boolean;
 v_dur numeric; v_sen int; v_clear int; v_wanted int; v_jail jsonb; v_port text; v_page text;
 v_day text; v_today date; v_mkt jsonb; v_cols jsonb; v_newrev bigint; v_voy jsonb; v_tmpl jsonb;
 v_goods text[] := ARRAY['粮食','木材','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器'];
 v_xp_step int[] := ARRAY[48,80,128,192,280];
 v_tmerge jsonb; v_team boolean := false; v_eff double precision; v_ships jsonb := '[]'::jsonb; v_powtot double precision := 1;
 v_ship jsonb; v_mname text; v_ma bs_accounts%ROWTYPE; v_msnap2 jsonb; v_repm jsonb; v_give numeric; v_given numeric := 0;
 v_loot_tot numeric; v_gold_t numeric; v_tcols2 jsonb;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token,''),'UTF8')),'hex') AND token_until > now() FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF p_rev IS DISTINCT FROM a.rev THEN
 RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', a.snap);
 END IF;
 snap := a.snap;
 IF snap IS NULL OR jsonb_typeof(snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
 e := snap->'encounter';
 IF coalesce(jsonb_typeof(e),'null') <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '当前没有遭遇战'); END IF;
 IF a.enc_id IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '遭遇未在服务端登记，请重新进入遭遇'); END IF;
 IF coalesce(jsonb_typeof(snap->'lastReport'),'null') <> 'null' THEN RETURN jsonb_build_object('ok', false, 'msg', '这场遭遇已经结算过了'); END IF;

 v_now := (extract(epoch FROM now()) * 1000)::bigint;
 v_salt := coalesce(snap->>'salt', '1');
 v_kind := coalesce(e->>'kind', '劫掠');
 v_T := GREATEST(0, LEAST(6, coalesce((e->>'T')::int, 0)));
 v_tm := coalesce((e->>'tierMult')::double precision, 1);
 v_pinned := coalesce((e->>'pinned')::boolean, false);
 v_tlabel := coalesce(e->>'tierLabel', '本队');
 enemy := coalesce(e->'enemy', '{}'::jsonb);
 v_enc_kind := coalesce(snap->>'encounterKind', v_kind);
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(snap->'heroes')='array' THEN snap->'heroes' ELSE '[]'::jsonb END);

 /* 我方：单船 buff = 英雄战力加成；V96：队长在 sailing 船队且 >=2 船时合并全队（与客户端 fleetShips/aggregateFleet 同公式），
 敌人仍按队长单船存档 / 威胁档生成（bs_encounter 未改），避免组队反而把敌人拉强 */
 v_tmerge := bs_team_merge(a.name, snap);
 IF coalesce((v_tmerge->>'team')::boolean, false) THEN
 v_team := true;
 v_roster := v_tmerge->'roster';
 v_fit := coalesce((v_tmerge->>'tot')::int, 0);
 v_eff := (v_tmerge->>'eff')::double precision;
 v_shipf := (v_tmerge->>'shipf')::double precision;
 v_morale := (v_tmerge->>'morale')::double precision;
 v_man := (v_tmerge->>'man')::double precision;
 v_ships := v_tmerge->'ships';
 v_powtot := GREATEST(1, (v_tmerge->>'powtot')::double precision);
 ELSE
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((bf->>'power')::double precision, 0))), '[]'::jsonb)
 INTO v_roster FROM jsonb_array_elements(coalesce(snap->'crew', '[]'::jsonb)) u;
 v_fit := bs_fit_count(v_roster);
 v_shipf := bs_ship_factor((snap->'ship'->>'dur')::double precision, (snap->'ship'->>'maxdur')::double precision,
 (snap->'ship'->>'cannon')::double precision, (snap->'ship'->>'armor')::double precision);
 v_morale := coalesce(bs_num(snap->>'morale'), 50) + coalesce((bf->>'morale')::double precision, 0);
 v_man := (snap->'ship'->>'speed')::double precision * 0.6 + coalesce((bf->>'maneuver')::double precision, 0);
 END IF;
 v_morale2 := CASE WHEN v_pinned THEN LEAST(100, coalesce((enemy->>'morale')::double precision, 50) + 6)
 ELSE coalesce((enemy->>'morale')::double precision, 50) END;
 v_seed := bs_seed_for('sim|' || v_salt);
 v_rep := bs_resolve_battle(v_roster, CASE WHEN v_team THEN v_eff ELSE v_fit::double precision END, v_shipf, v_morale, v_man,
 coalesce(enemy->'roster', '[]'::jsonb), coalesce((enemy->>'eff')::double precision, 1), coalesce((enemy->>'shipF')::double precision, 1),
 v_morale2, coalesce((enemy->>'maneuver')::double precision, 4), 0, v_seed, v_now);
 v_kind_r := v_rep->>'kind';
 v_no := (v_kind_r = '敌方撤离');
 v_ticks := coalesce((v_rep->>'ticks')::int, 0);
 v_loot_r := coalesce((v_rep->>'loot')::double precision, 0);
 v_bounty_r := coalesce((v_rep->>'bounty')::int, 0);

 v_stats := CASE WHEN jsonb_typeof(snap->'stats')='object' THEN snap->'stats' ELSE '{}'::jsonb END;
 v_gold := bs_num(snap->>'gold');
 v_rep_g := bs_num(snap->>'rep');
 v_bounty_g := bs_num(snap->>'bounty');

 /* syncCrew：按 id 回写伤亡；船长/英雄只重伤；阵亡水手移出名册 */
 SELECT coalesce(jsonb_object_agg(x->>'id', x), '{}'::jsonb) INTO v_rmap
 FROM jsonb_array_elements(coalesce(v_rep->'S'->'A'->'roster', '[]'::jsonb)) x;
 v_crew := '[]'::jsonb;
 FOR v_u IN SELECT x FROM jsonb_array_elements(coalesce(snap->'crew', '[]'::jsonb)) x LOOP
 v_r := v_rmap -> coalesce(v_u->>'id', '');
 IF v_r IS NULL OR jsonb_typeof(v_r) <> 'object' THEN v_crew := v_crew || jsonb_build_array(v_u); CONTINUE; END IF;
 v_hurt := coalesce((v_u->>'hurt')::boolean, false);
 IF (coalesce((v_u->>'hero')::boolean, false) OR coalesce((v_u->>'captain')::boolean, false)) AND coalesce((v_r->>'alive')::boolean, true) = false THEN
 IF NOT v_hurt THEN v_wound := v_wound + 1; END IF;
 v_u := jsonb_set(v_u, '{hurt}', 'true'::jsonb, true);
 IF coalesce(v_u->>'hurtAt', '') = '' THEN
 v_u := jsonb_set(v_u, '{hurtAt}', to_jsonb(coalesce((v_r->>'hurtAt')::bigint, v_now)), true);
 END IF;
 v_crew := v_crew || jsonb_build_array(v_u);
 CONTINUE;
 END IF;
 IF coalesce((v_r->>'alive')::boolean, true) = false THEN
 IF coalesce((v_u->>'alive')::boolean, true) = false THEN
 v_crew := v_crew || jsonb_build_array(v_u);
 ELSE
 v_dead := v_dead + 1;
 END IF;
 CONTINUE;
 END IF;
 v_u := jsonb_set(v_u, '{alive}', 'true'::jsonb, true);
 IF coalesce((v_r->>'hurt')::boolean, false) THEN
 IF NOT v_hurt THEN v_wound := v_wound + 1; END IF;
 v_u := jsonb_set(v_u, '{hurt}', 'true'::jsonb, true);
 IF v_r ? 'hurtAt' THEN v_u := jsonb_set(v_u, '{hurtAt}', to_jsonb((v_r->>'hurtAt')::bigint), true); END IF;
 ELSE
 IF v_hurt THEN
 v_u := jsonb_set(v_u, '{hurt}', 'false'::jsonb, true);
 v_u := v_u - 'hurtAt';
 END IF;
 END IF;
 v_crew := v_crew || jsonb_build_array(v_u);
 END LOOP;
 snap := jsonb_set(snap, '{crew}', v_crew, true);
 IF v_dead > 0 THEN
 snap := bs_logadd(snap, '战斗伤亡：' || v_dead || ' 名水手阵亡，已移出名册（去月光酒馆招新兵补员）', 'b');
 END IF;
 IF v_wound > 0 THEN
 snap := bs_logadd(snap, '战斗重伤：' || v_wound || ' 名船员（含船长/英雄）退出战斗、战力已扣（仍占编制）· 等 3 分钟自然复役，或去酒馆歇脚一次全治好（按伤员数收费）', 'b');
 END IF;

 IF NOT v_no THEN
 v_stats := jsonb_set(v_stats, '{battles}', to_jsonb(coalesce((v_stats->>'battles')::int, 0) + 1), true);
 END IF;
 IF v_kind_r <> '战败' AND NOT v_no THEN
 v_stats := jsonb_set(v_stats, '{wins}', to_jsonb(coalesce((v_stats->>'wins')::int, 0) + 1), true);
 END IF;

 /* 战利品：rep.loot × 英雄收益 × 威胁档 × 档位倍率，封顶 900 */
 v_loot := LEAST(900, bs_jsround(v_loot_r * (1 + coalesce((bf->>'loot')::double precision, 0)) * (1 + 0.12 * v_T) * v_tm));
 v_loot := CASE WHEN v_loot < 0 THEN 0 ELSE v_loot END;
 v_loot_tot := v_loot;
 IF v_team THEN
 /* V96 并队分账：各队友按综合战力份额分战利品（floor，余数归队长），伤亡按各自船员 id 写回；声望/通缉/缴获/入狱仍归队长 */
 FOR v_ship IN SELECT x FROM jsonb_array_elements(v_ships) x LOOP
 IF coalesce((v_ship->>'cast')::boolean, false) THEN CONTINUE; END IF;
 v_mname := v_ship->>'name';
 SELECT * INTO v_ma FROM bs_accounts WHERE name = v_mname FOR UPDATE;
 IF NOT FOUND THEN CONTINUE; END IF;
 v_msnap2 := v_ma.snap;
 IF v_msnap2 IS NULL OR jsonb_typeof(v_msnap2) <> 'object' THEN CONTINUE; END IF;
 v_repm := jsonb_set(v_rep, '{S,A,roster}', coalesce((SELECT jsonb_agg(CASE WHEN left(coalesce(y->>'id',''), 4 + length(v_mname)) = 'tn|' || v_mname || '|'
 THEN jsonb_set(y, '{id}', to_jsonb(substr(y->>'id', 4 + length(v_mname))), true) ELSE y END)
 FROM jsonb_array_elements(v_rep->'S'->'A'->'roster') y), '[]'::jsonb), true);
 v_msnap2 := bs_sync_crew(v_msnap2, v_repm, v_now);
 v_give := 0;
 IF NOT v_no AND v_kind_r <> '战败' THEN
 v_give := GREATEST(0, floor(v_loot_tot * ((v_ship->>'power')::double precision / v_powtot)))::numeric;
 END IF;
 IF v_give > 0 THEN
 v_gold_t := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_msnap2->>'gold') + v_give)));
 v_msnap2 := jsonb_set(v_msnap2, '{gold}', to_jsonb(v_gold_t::bigint), true);
 v_msnap2 := bs_logadd(v_msnap2, '船队并战分账（队长 ' || a.name || '）：' || v_kind_r || ' · 战利品 ' || v_loot_tot::bigint || ' 金，按战力份额入账 +' || v_give::bigint || ' 金', 'g');
 v_given := v_given + v_give;
 END IF;
 v_tcols2 := bs_cols(v_msnap2);
 UPDATE bs_accounts SET snap = v_msnap2, rev = v_ma.rev + 1,
 gold = (v_tcols2->>'gold')::bigint, rep = (v_tcols2->>'rep')::int, bounty = (v_tcols2->>'bounty')::int,
 crew = (v_tcols2->>'crew')::int, port = v_tcols2->>'port', state_code = coalesce(v_tcols2->>'sc', 'port'),
 power = (v_tcols2->>'power')::int, captain_tier = (v_tcols2->>'tier')::int, garrison_port = v_tcols2->>'gp',
 hurt_until = CASE WHEN v_tcols2->>'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_tcols2->>'hurt_ms')::bigint / 1000.0) END,
 updated_at = now(), last_seen_at = now()
 WHERE name = v_mname;
 INSERT INTO bs_events (to_name, kind, from_name, payload)
 VALUES (v_mname, 'team_fight', a.name, jsonb_build_object('gold', v_give::bigint, 'loot', v_loot_tot::bigint, 'kind', v_kind_r));
 END LOOP;
 v_loot := GREATEST(0, v_loot_tot - v_given);
 END IF;
 v_stats := jsonb_set(v_stats, '{loot}', to_jsonb(coalesce(bs_num(v_stats->>'loot'), 0) + v_loot_tot), true);
 v_stats := jsonb_set(v_stats, '{maxLoot}', to_jsonb(GREATEST(coalesce(bs_num(v_stats->>'maxLoot'), 0), v_loot_tot)), true);
 v_gold := v_gold + v_loot;
 v_bounty_g := v_bounty_g + v_bounty_r;

 IF v_kind_r <> '战败' AND NOT v_no THEN
 v_rg := CASE v_kind_r WHEN '大胜' THEN 8 WHEN '险胜' THEN 5 ELSE 3 END;
 v_rrep := GREATEST(2, bs_jsround(v_rg * (1 + 0.15 * v_T)));
 v_gain := GREATEST(1, bs_jsround(v_rrep * v_tm));
 v_rep_g := v_rep_g + v_gain;
 snap := bs_logadd(snap, '胜仗声望 +' || v_gain || '（' || v_kind_r || ' · T' || v_T || ' · ' || v_tlabel || '）', 'g');
 END IF;
 IF v_no THEN
 snap := bs_logadd(snap, '敌方撤离，未接战 · 继续航程', 'g');
 ELSE
 snap := bs_logadd(snap, '战斗 ' || v_kind_r || ' · ' || v_ticks || ' 回合 · 战利品 ' || (v_rep->>'loot') || ' 金', 'g');
 END IF;

 /* 经验：战斗 10 / 险胜及惨胜 7 / 战败 2，×(1+0.1T)，再×英雄经验加成 */
 IF NOT v_no THEN
 v_xpg := CASE WHEN v_kind_r = '战败' THEN 2 WHEN v_kind_r = '大胜' THEN 10 ELSE 7 END;
 v_xpg := bs_jsround(v_xpg * (1 + 0.1 * v_T));
 v_xpb := bs_jsround(v_xpg * (1 + coalesce((bf->>'xp')::double precision, 0)));
 v_crew := '[]'::jsonb; v_c := 0; v_ready := 0;
 FOR v_u IN SELECT x FROM jsonb_array_elements(snap->'crew') x LOOP
 IF coalesce((v_u->>'alive')::boolean, true) AND coalesce((v_u->>'tier')::int, 1) < (CASE WHEN coalesce((v_u->>'hero')::boolean, false) OR coalesce((v_u->>'captain')::boolean, false) THEN 6 ELSE 5 END) THEN
 v_u := jsonb_set(v_u, '{xp}', to_jsonb(coalesce(bs_num(v_u->>'xp'), 0) + v_xpb), true);
 v_c := v_c + 1;
 v_xpneed := v_xp_step[GREATEST(1, LEAST(5, coalesce((v_u->>'tier')::int, 1)))];
 IF coalesce(bs_num(v_u->>'xp'), 0) >= v_xpneed THEN v_ready := v_ready + 1; END IF;
 END IF;
 v_crew := v_crew || jsonb_build_array(v_u);
 END LOOP;
 snap := jsonb_set(snap, '{crew}', v_crew, true);
 snap := bs_logadd(snap, '战斗 ' || v_kind_r || '：' || v_c || ' 名船员各 +' || v_xpb || ' 经验' ||
 CASE WHEN v_ready > 0 THEN '，' || v_ready || ' 名可晋升（兵力名册里点晋升）' ELSE '' END, 'g');
 END IF;

 /* 胜者缴获敌货 / 败者被夺货 25% */
 IF NOT v_no AND v_kind_r = '战败' THEN
 v_cargo := CASE WHEN jsonb_typeof(snap->'cargo')='object' THEN snap->'cargo' ELSE '{}'::jsonb END;
 v_out := '{}'::jsonb; v_lost := 0;
 FOREACH v_g IN ARRAY v_goods LOOP
 v_q := CASE WHEN jsonb_typeof(v_cargo->v_g) = 'number' THEN GREATEST(0, floor(bs_num(v_cargo->>v_g))) ELSE 0 END;
 v_take := CASE WHEN v_q > 0 THEN LEAST(v_q, GREATEST(1, bs_jsround(v_q * 0.25))) ELSE 0 END;
 v_cargo := jsonb_set(v_cargo, ARRAY[v_g], to_jsonb((v_q - v_take)::bigint), true);
 IF v_take > 0 THEN
 v_out := jsonb_set(v_out, ARRAY[v_g], to_jsonb(v_take::bigint), true);
 v_lost := v_lost + v_take;
 END IF;
 END LOOP;
 snap := jsonb_set(snap, '{cargo}', v_cargo, true);
 v_rep := jsonb_set(v_rep, '{seize}', jsonb_build_object('lost', v_lost, 'out', v_out), true);
 IF v_lost > 0 THEN
 SELECT string_agg(k || '×' || (v_out->>k), ' / ') INTO v_txt FROM jsonb_object_keys(v_out) k;
 snap := bs_logadd(snap, '战败被夺货：' || v_txt || '（共 ' || v_lost || ' 件）', 'b');
 END IF;
 ELSIF NOT v_no THEN
 v_pl := bs_plunder(v_kind, v_salt || '|' || v_kind || '|' || coalesce((v_stats->>'battles')::int, 0) || '|' || (v_rep->>'seed'),
 v_kind_r, coalesce(snap->>'port', '黑帆港'), coalesce(snap->>'day', bs_day_cn(now())),
 CASE WHEN jsonb_typeof(snap->'market')='object' THEN snap->'market' ELSE '{}'::jsonb END,
 CASE WHEN jsonb_typeof(snap->'heroes')='array' THEN snap->'heroes' ELSE '[]'::jsonb END,
 CASE WHEN jsonb_typeof(snap->'cargo')='object' THEN snap->'cargo' ELSE '{}'::jsonb END,
 coalesce((snap->'ship'->>'hold')::double precision, 24));
 snap := jsonb_set(snap, '{cargo}', v_pl->'cargo', true);
 v_gold_pl := coalesce((v_pl->>'gold')::numeric, 0);
 v_gold := v_gold + v_gold_pl;
 v_rep := jsonb_set(v_rep, '{plunder}', v_pl, true);
 IF coalesce((v_pl->>'total')::int, 0) > 0 OR v_gold_pl > 0 THEN
 v_txt := '';
 IF jsonb_typeof(v_pl->'taken') = 'object' THEN
 SELECT string_agg(k || '×' || (v_pl->'taken'->>k), ' / ') INTO v_txt FROM jsonb_object_keys(v_pl->'taken') k;
 END IF;
 IF v_gold_pl > 0 THEN
 v_txt := CASE WHEN coalesce(v_txt,'') = '' THEN '' ELSE v_txt || ' / ' END || '折现 ' || v_gold_pl || ' 金';
 END IF;
 v_hold := coalesce((snap->'ship'->>'hold')::numeric, 24);
 SELECT coalesce(sum((snap->'cargo'->>k)::numeric), 0) INTO v_used FROM jsonb_object_keys(snap->'cargo') k;
 snap := bs_logadd(snap, '缴获敌货（' || v_kind_r || '）：' || coalesce(v_txt, '') ||
 CASE WHEN v_gold_pl > 0 THEN '（装不下按卖价 60% 折现）' ELSE '' END ||
 ' · 货舱 ' || LEAST(v_hold, v_used)::bigint || '/' || v_hold::bigint, 'g');
 END IF;
 END IF;

 IF v_kind_r = '战败' THEN
 v_dur := GREATEST(10, coalesce((snap->'ship'->>'dur')::double precision, 100) - 15);
 snap := jsonb_set(snap, '{ship,dur}', to_jsonb(v_dur), true);
 snap := jsonb_set(snap, '{lossStreak}', to_jsonb(coalesce((snap->>'lossStreak')::int, 0) + 1), true);
 snap := jsonb_set(snap, '{sailBack}', 'true'::jsonb, true);
 snap := bs_logadd(snap, '寡不敌众：船员重伤、可战人数下降，耐久 −15，漂流回出发港；回港歇脚一次治好全部重伤 → 换大船 → 结伴出海', 'b');
 ELSIF NOT v_no THEN
 snap := jsonb_set(snap, '{lossStreak}', to_jsonb(0), true);
 END IF;

 snap := jsonb_set(snap, '{lastReport}', v_rep, true);

 /* 海军战败 → 被押入狱 */
 IF v_enc_kind = '海军巡逻' AND v_kind_r = '战败' THEN
 v_voy := snap->'voyage';
 IF coalesce(jsonb_typeof(v_voy), 'null') = 'object' THEN
 v_port := coalesce(v_voy->>'from', snap->>'port');
 snap := jsonb_set(snap, '{port}', to_jsonb(v_port), true);
 snap := jsonb_set(snap, '{voyage}', 'null'::jsonb, true);
 END IF;
 snap := jsonb_set(snap, '{encounter}', 'null'::jsonb, true);
 snap := jsonb_set(snap, '{encounterKind}', 'null'::jsonb, true);
 snap := jsonb_set(snap, '{lastReport}', 'null'::jsonb, true);
 snap := jsonb_set(snap, '{sailBack}', 'false'::jsonb, true);
 snap := jsonb_set(snap, '{gate}', 'null'::jsonb, true);
 snap := jsonb_set(snap, '{garrison}', 'null'::jsonb, true);
 v_wanted := GREATEST(0, bs_jsround(v_bounty_g))::int;
 v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted))))::int;
 v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)))::int;
 snap := jsonb_set(snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
 'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
 v_bounty_g := GREATEST(0, v_wanted - v_clear);
 snap := jsonb_set(snap, '{lossStreak}', to_jsonb(coalesce((snap->>'lossStreak')::int, 0) + 1), true);
 v_stats := jsonb_set(v_stats, '{jails}', to_jsonb(coalesce((v_stats->>'jails')::int, 0) + 1), true);
 v_page := 'jail';
 snap := jsonb_set(snap, '{page}', to_jsonb(v_page), true);
 snap := bs_logadd(snap, '被海军击败，按通缉 ' || v_wanted || ' 判 ' || v_sen || ' 秒；服刑后通缉 −' || v_clear, 'b');
 ELSE
 v_page := 'battle';
 snap := jsonb_set(snap, '{page}', to_jsonb(v_page), true);
 END IF;

 v_day := bs_day_cn(now());
 v_today := v_day::date;
 v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today);
 snap := jsonb_set(snap, '{gold}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(v_gold)))::bigint), true);
 snap := jsonb_set(snap, '{rep}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(v_rep_g)))::int), true);
 snap := jsonb_set(snap, '{bounty}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(v_bounty_g)))::int), true);
 snap := jsonb_set(snap, '{stats}', v_stats, true);
 snap := jsonb_set(snap, '{friends}', '[]'::jsonb, true);
 snap := jsonb_set(snap, '{demoMode}', 'false'::jsonb, true);
 snap := jsonb_set(snap, '{market}', v_mkt, true);
 snap := jsonb_set(snap, '{mktDay}', to_jsonb(v_day), true);
 snap := snap - '__gc';
 v_cols := bs_cols(snap);
 UPDATE bs_accounts SET snap = bk.snap, rev = a.rev + 1,
 gold = (v_cols->>'gold')::bigint, rep = (v_cols->>'rep')::int, bounty = (v_cols->>'bounty')::int,
 crew = (v_cols->>'crew')::int, port = v_cols->>'port', state_code = v_cols->>'sc', power = (v_cols->>'power')::int,
 captain_tier = (v_cols->>'tier')::int, garrison_port = v_cols->>'gp',
 hurt_until = CASE WHEN v_cols->>'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols->>'hurt_ms')::bigint / 1000.0) END,
 mkt = v_mkt, mkt_day = v_today,
 enc = CASE WHEN jsonb_typeof(bk.snap->'encounter') = 'object' THEN bk.snap->'encounter' ELSE NULL END,
 enc_id = CASE WHEN jsonb_typeof(bk.snap->'encounter') = 'object' THEN a.enc_id ELSE NULL END,
 enc_at = CASE WHEN jsonb_typeof(bk.snap->'encounter') = 'object' THEN a.enc_at ELSE NULL END,
 enc_seq = a.enc_seq, updated_at = now(), last_seen_at = now()
 WHERE name = a.name RETURNING rev INTO v_newrev;
 RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'snap', snap, 'rep', v_rep, 'day', v_day, 'mkt', v_mkt);
END $function$;

REVOKE ALL ON FUNCTION public.bs_fight(text, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.bs_fight(text, bigint) TO anon, authenticated;

-- ============================================================
-- V96 文案统一（服务端战报/日志也从「tick」改成玩家看得懂的「回合」）
-- 已在线执行；不改签名、不改逻辑，只替换 bs_resolve_battle 与 bs_skirmish 里的两处/一处日志字面量。
-- ============================================================
DO $w$
DECLARE d text;
BEGIN
 SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='bs_resolve_battle';
 IF position('tick，' in d)=0 OR position('tick · seed' in d)=0 THEN RAISE EXCEPTION 'resolve anchors missing'; END IF;
 d := replace(d, 'tick，', '回合，');
 d := replace(d, 'tick · seed', '回合 · seed');
 EXECUTE d;
 SELECT pg_get_functiondef(p.oid) INTO d FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='bs_skirmish';
 IF position('tick · 声望' in d)=0 THEN RAISE EXCEPTION 'skirm anchor missing'; END IF;
 d := replace(d, 'tick · 声望', '回合 · 声望');
 EXECUTE d;
END $w$;
