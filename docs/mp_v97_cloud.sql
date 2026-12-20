-- V97：航程事件战「并队 + 分账」（在 V85 的 bs_skirmish / bs_vevent 基础上原地升级，配合 V96 bs_team_merge / bs_fight 并队规则）。
--   * bs_skirmish：bs_vevent 在 sailing 船队且 >=2 船时把 bs_team_merge 结果放进事件对象 p_ev.__tm；
--     bs_skirmish 读到后改用合并名册 / 有效兵力(总兵力×(1−0.08×(n−1))) / 加权船体·士气·机动 打 bs_resolve_battle；
--     敌人仍按队长单船锚定（p_n / p_shipf / p_foe / 威胁档不变），不因组队把敌人拉强。
--   * bs_vevent：声明 v_tmerge/v_team/v_reward；建 v_pa 后调 bs_team_merge(a.name, v_snap)；7 处 bs_skirmish 调用按 v_team
--     传入 __tm；7 处胜利奖励（海盗小艇 / 商队 / NPC 海军·劫掠 / 悬赏猎人×2 / 缉盗舰）记 v_reward；在入狱分支前插入并队结算块：
--     给每个队友 bs_sync_crew 写回伤亡（还原 tn|成员名| 前缀）→ 更新各自 bs_accounts；胜利时按各船综合战力份额分事件战利品
--     （floor，余数归队长），加金、写日志、发 bs_events(kind='team_fight', payload 含 src='event')；队长扣回队友份额并在结算消息
--     末尾注明「并队 N 船分账：队友按战力份额共分 X 金，余 Y 金归你」；战败/敌方撤离只同步伤亡不分账；声望/通缉/货物/入狱仍归队长。
-- 线上执行方式：.tmp_ref/v97_patch.sql（DO 块：pg_get_functiondef → 断言锚点 → replace → EXECUTE，失败自动回滚）。
-- 本文件为升级后的完整定义（与线上一致，便于对照/重建）。

CREATE OR REPLACE FUNCTION public.bs_skirmish(p_snap jsonb, p_ev jsonb, p_n integer, p_shipf double precision, p_foe jsonb, p_now bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE bf jsonb; roster jsonb; fit int; sf double precision; mor double precision; man double precision;
 v_team boolean := false; v_eff double precision;
 foe jsonb; crew jsonb; a bigint; r double precision; j int; lid text;
 rep jsonb; kind text; no_b boolean; ticks int; snap jsonb; stats jsonb;
 xpn int; c int := 0; ready int := 0; newcrew jsonb; vm jsonb; e_tier int; e_max int; xpneed numeric;
 g numeric; repv numeric; dur numeric; morv numeric;
BEGIN
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap -> 'heroes') = 'array' THEN p_snap -> 'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(z || jsonb_build_object('buff', coalesce((bf ->> 'power')::double precision, 0))), '[]'::jsonb) INTO roster
   FROM jsonb_array_elements(coalesce(p_snap -> 'crew', '[]'::jsonb)) z;
 fit := bs_fit_count(roster);
 sf := bs_ship_factor((p_snap -> 'ship' ->> 'dur')::double precision, (p_snap -> 'ship' ->> 'maxdur')::double precision,
   (p_snap -> 'ship' ->> 'cannon')::double precision, (p_snap -> 'ship' ->> 'armor')::double precision);
 mor := coalesce(bs_num(p_snap ->> 'morale'), 50) + coalesce((bf ->> 'morale')::double precision, 0);
 man := (p_snap -> 'ship' ->> 'speed')::double precision * 0.6 + coalesce((bf ->> 'maneuver')::double precision, 0);
 /* V97 并队事件战：bs_vevent 在 sailing 船队且 >=2 船时把 bs_team_merge 结果放进 p_ev.__tm 传进来；
    用合并后的名册 / 有效兵力(总兵力×(1−0.08×(n−1))) / 加权船体/士气/机动 打同一场战斗（与 bs_fight V96 同源），
    敌人仍按队长单船锚定（p_n / p_shipf / p_foe 不变），不因组队拉强；rep.S.A.roster 带 tn|成员名| 前缀供 bs_vevent 写回队友。 */
 IF jsonb_typeof(p_ev -> '__tm') = 'object' AND coalesce((p_ev -> '__tm' ->> 'team')::boolean, false) THEN
  v_team := true;
  roster := p_ev -> '__tm' -> 'roster';
  v_eff := (p_ev -> '__tm' ->> 'eff')::double precision;
  sf := (p_ev -> '__tm' ->> 'shipf')::double precision;
  mor := (p_ev -> '__tm' ->> 'morale')::double precision;
  man := (p_ev -> '__tm' ->> 'man')::double precision;
 END IF;
 IF p_foe IS NULL OR jsonb_typeof(p_foe) <> 'object' THEN
  lid := 'ev' || coalesce(p_ev ->> 'i', '0');
  a := bs_seed_for('crew|' || lid);
  crew := '[]'::jsonb;
  FOR j IN 0..(GREATEST(0, coalesce(p_n, 0)) - 1) LOOP
   a := bs_rng_next(a); r := bs_rng_val(a);
   crew := crew || jsonb_build_array(jsonb_build_object('id', lid || '-' || j, 'shipId', lid,
     'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(j % 4) + 1], 'tier', 1 + floor(r * 3)::int,
     'alive', true, 'hurt', false, 'xp', 0));
  END LOOP;
  foe := jsonb_build_object('roster', crew, 'eff', coalesce(p_n, 0), 'shipF', coalesce(p_shipf, 1), 'morale', 50, 'maneuver', 3);
 ELSE
  foe := p_foe;
 END IF;
 rep := bs_resolve_battle(roster, CASE WHEN v_team THEN v_eff ELSE fit::double precision END, sf, mor, man,
   coalesce(foe -> 'roster', '[]'::jsonb), coalesce((foe ->> 'eff')::double precision, coalesce(p_n, 0)),
   coalesce((foe ->> 'shipF')::double precision, 1), coalesce((foe ->> 'morale')::double precision, 50),
   coalesce((foe ->> 'maneuver')::double precision, 3),
   0, bs_seed_for('sim|' || coalesce(p_ev ->> 'seed', p_snap ->> 'salt')), p_now);
 kind := rep ->> 'kind'; no_b := (kind = '敌方撤离'); ticks := coalesce((rep ->> 'ticks')::int, 0);
 snap := bs_sync_crew(p_snap, rep, p_now);
 stats := CASE WHEN jsonb_typeof(snap -> 'stats') = 'object' THEN snap -> 'stats' ELSE '{}'::jsonb END;
 IF NOT no_b THEN
  stats := jsonb_set(stats, '{battles}', to_jsonb(coalesce((stats ->> 'battles')::int, 0) + 1), true);
 END IF;
 IF kind <> '战败' AND NOT no_b THEN
  xpn := GREATEST(0, bs_jsround(3 * (1 + coalesce((bf ->> 'xp')::double precision, 0)))::int);
  newcrew := '[]'::jsonb;
  FOR vm IN SELECT y FROM jsonb_array_elements(snap -> 'crew') y LOOP
   e_max := CASE WHEN coalesce((vm ->> 'hero')::boolean, false) OR coalesce((vm ->> 'captain')::boolean, false) THEN 6 ELSE 5 END;
   e_tier := CASE WHEN (vm ->> 'tier') ~ '^[0-9]+$' THEN (vm ->> 'tier')::int ELSE 1 END;
   IF coalesce((vm ->> 'alive')::boolean, true) AND e_tier < e_max THEN
    vm := jsonb_set(vm, '{xp}', to_jsonb(coalesce(bs_num(vm ->> 'xp'), 0) + xpn), true);
    c := c + 1;
    xpneed := (ARRAY[48,80,128,192,280])[GREATEST(1, LEAST(5, e_tier))];
    IF coalesce(bs_num(vm ->> 'xp'), 0) >= xpneed THEN ready := ready + 1; END IF;
   END IF;
   newcrew := newcrew || jsonb_build_array(vm);
  END LOOP;
  snap := jsonb_set(snap, '{crew}', newcrew, true);
  snap := bs_logadd(snap, '海上冲突：' || c || ' 名船员各 +' || xpn || ' 经验' ||
    CASE WHEN ready > 0 THEN '，' || ready || ' 名可晋升（兵力名册里点晋升）' ELSE '' END, 'g');
 END IF;
 IF kind = '战败' THEN
  dur := GREATEST(10, coalesce((snap -> 'ship' ->> 'dur')::double precision, 100) - 8);
  snap := jsonb_set(snap, '{ship,dur}', to_jsonb(dur), true);
  morv := GREATEST(20, coalesce(bs_num(snap ->> 'morale'), 50) - 6);
  snap := jsonb_set(snap, '{morale}', to_jsonb(morv), true);
  snap := bs_logadd(snap, '海上冲突战败，耐久 −8、士气 −6', 'b');
 ELSIF no_b THEN
  snap := bs_logadd(snap, '海上冲突：对方抢先脱离，未接战', 'g');
 ELSE
  stats := jsonb_set(stats, '{wins}', to_jsonb(coalesce((stats ->> 'wins')::int, 0) + 1), true);
  g := GREATEST(2, bs_jsround(2::double precision));
  repv := coalesce(bs_num(snap ->> 'rep'), 0) + g;
  snap := jsonb_set(snap, '{rep}', to_jsonb(repv), true);
  snap := bs_logadd(snap, '海上冲突 ' || kind || ' · ' || ticks || ' tick · 声望 +' || g::bigint, 'g');
 END IF;
 snap := jsonb_set(snap, '{stats}', stats, true);
 RETURN jsonb_build_object('snap', snap, 'rep', rep);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_vevent(p_token text, p_rev bigint, p_snap jsonb, p_i integer, p_k integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE;
 v_day text; v_today date; v_mkt jsonb; v_snap jsonb; v_newrev bigint; v_cols jsonb;
 v_voy jsonb; v_ev jsonb; v_type text; v_seed text; v_salt text; v_now bigint; v_port text; v_from text;
 v_bf jsonb; v_roster jsonb; v_fit int; v_sf double precision; v_morv double precision; v_man double precision; v_pa double precision;
 v_tmerge jsonb; v_team boolean := false; v_reward numeric := 0;
 v_ti jsonb; v_label text; v_key text; v_Tn int; v_t0 int; v_rt int; v_wtcard int; v_loss int;
 v_p jsonb; v_name text; v_kind_npc text; v_pirate boolean; v_aggro boolean;
 v_rngstate bigint; v_r double precision; v_g bigint; v_gold numeric; v_bounty numeric; v_good text;
 v_ck jsonb; v_w int; v_c int; v_fg int; v_mul double precision; v_mg int; v_bw int; v_rb int;
 v_repb jsonb; v_kind text; v_no boolean; v_msg text; v_lead text;
 v_foe jsonb; v_hunter boolean; v_nm text; v_hn text; v_pc double precision; v_cname text;
 v_enc_gen jsonb; v_enc jsonb; v_enc_new boolean := false; v_early boolean := false; v_imprison boolean := false;
 v_wanted int; v_sen int; v_clear int; v_st jsonb; v_wx int; v_hold double precision; v_hasenc boolean;
 v_nm_arr text[] := ARRAY['血鲨·霍克','铁钩·莫甘','白寡妇·伊莲','断头台·杜兰','独眼狼·罗克','血手·贾戈'];
 v_goods text[] := ARRAY['木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器'];
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
 IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
 v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today);
 IF p_rev IS DISTINCT FROM a.rev THEN
  RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END);
 END IF;
 v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day);
 v_voy := v_snap -> 'voyage';
 IF coalesce(jsonb_typeof(v_voy), 'null') <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '当前不在航程中'); END IF;
 IF p_i IS NULL OR p_i < 0 OR jsonb_typeof(v_voy -> 'events') <> 'array' OR p_i >= jsonb_array_length(v_voy -> 'events') THEN
  RETURN jsonb_build_object('ok', false, 'msg', '航程事件无效');
 END IF;
 v_ev := v_voy -> 'events' -> p_i;
 IF coalesce(jsonb_typeof(v_ev), 'null') <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '航程事件无效'); END IF;
 IF coalesce((v_ev ->> 'done')::boolean, false) THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件已经处理过了'); END IF;
 IF coalesce(jsonb_typeof(v_voy -> 'reveal'), 'null') <> 'null' THEN RETURN jsonb_build_object('ok', false, 'msg', '上一事件尚未确认'); END IF;
 IF p_k IS NULL OR p_k < 0 OR p_k > 3 THEN RETURN jsonb_build_object('ok', false, 'msg', '事件选项无效'); END IF;

 v_salt := coalesce(v_snap ->> 'salt', '0');
 v_type := coalesce(v_ev ->> 'type', '');
 v_seed := coalesce(v_ev ->> 'seed', '');
 v_now := (extract(epoch FROM now()) * 1000)::bigint;
 v_port := CASE WHEN v_snap ->> 'port' IN ('黑帆港','渔村港','皇家港','东方商港') THEN v_snap ->> 'port' ELSE '黑帆港' END;
 v_from := CASE WHEN coalesce(v_voy ->> 'from', '') IN ('黑帆港','渔村港','皇家港','东方商港') THEN v_voy ->> 'from' ELSE v_port END;
 v_wx := CASE WHEN (v_voy ->> 'wx') ~ '^[0-9]+$' THEN (v_voy ->> 'wx')::int ELSE 0 END;
 v_hold := coalesce((v_snap -> 'ship' ->> 'hold')::double precision, 24);
 v_bf := bs_hero_buffs(CASE WHEN jsonb_typeof(v_snap -> 'heroes') = 'array' THEN v_snap -> 'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((v_bf ->> 'power')::double precision, 0))), '[]'::jsonb) INTO v_roster
   FROM jsonb_array_elements(coalesce(v_snap -> 'crew', '[]'::jsonb)) u;
 v_fit := bs_fit_count(v_roster);
 v_sf := bs_ship_factor((v_snap -> 'ship' ->> 'dur')::double precision, (v_snap -> 'ship' ->> 'maxdur')::double precision,
   (v_snap -> 'ship' ->> 'cannon')::double precision, (v_snap -> 'ship' ->> 'armor')::double precision);
 v_morv := coalesce(bs_num(v_snap ->> 'morale'), 50) + coalesce((v_bf ->> 'morale')::double precision, 0);
 v_man := (v_snap -> 'ship' ->> 'speed')::double precision * 0.6 + coalesce((v_bf ->> 'maneuver')::double precision, 0);
 v_pa := bs_combat_power(v_roster, v_fit::double precision, v_sf, v_morv, v_man, 0, 'A');
 /* V97：队长在 sailing 船队且 >=2 船时合并全队（与 bs_fight V96 / 客户端 fleetShips 同源）；
    敌人仍按队长单船 v_pa / 威胁档生成（bs_foe_tier / bs_make_enemy 参数不变） */
 v_tmerge := bs_team_merge(a.name, v_snap);
 v_team := coalesce((v_tmerge ->> 'team')::boolean, false);
 v_loss := coalesce((v_snap ->> 'lossStreak')::int, 0);
 v_rt := floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 40.0)::int;
 v_wtcard := GREATEST(0, LEAST(6, floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0) - 150) / 75.0)::int));

 IF v_type = 'pirate' THEN
  IF p_k <> 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算'); END IF;
  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 4, 0.7, NULL, v_now);
  v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
  IF v_no THEN
   v_msg := '小艇抢先脱离，没接上舷';
  ELSIF v_kind <> '战败' THEN
   v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|0'));
   v_g := (40 + bs_jsround(bs_rng_val(v_rngstate) * 50))::bigint;
   v_rngstate := bs_rng_next(v_rngstate);
   v_good := v_goods[floor(bs_rng_val(v_rngstate) * 13)::int + 1];
   v_ck := bs_add_cargo(v_snap -> 'cargo', v_hold, '木材', 2);
   v_snap := jsonb_set(v_snap, '{cargo}', v_ck -> 'cargo', true); v_w := (v_ck ->> 'added')::int;
   v_ck := bs_add_cargo(v_snap -> 'cargo', v_hold, v_good, 1);
   v_snap := jsonb_set(v_snap, '{cargo}', v_ck -> 'cargo', true); v_c := (v_ck ->> 'added')::int;
   v_reward := v_g;
   v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
   v_ck := bs_add_cargo(v_snap -> 'cargo', v_hold, '粮食', 1);
   v_snap := jsonb_set(v_snap, '{cargo}', v_ck -> 'cargo', true); v_fg := (v_ck ->> 'added')::int;
   v_msg := '打赢海盗小艇：+' || v_g || ' 金 / 粮食 +' || v_fg || ' / 木材 +' || v_w || ' / 杂货 +' || v_c;
  ELSE
   v_msg := '小艇虽小，这回没打赢';
  END IF;

 ELSIF v_type = 'merchant' THEN
  IF p_k <> 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算'); END IF;
  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 8, 0.9, NULL, v_now);
  v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
  IF v_no THEN
   v_msg := '商队抢先脱离，没接上舷';
  ELSIF v_kind <> '战败' THEN
   v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|0'));
   v_g := (120 + bs_jsround(bs_rng_val(v_rngstate) * 100))::bigint;
   IF coalesce(bs_num(v_snap ->> 'bounty'), 0) >= 157 THEN v_g := bs_jsround(v_g * 0.5)::bigint; END IF;
   v_rngstate := bs_rng_next(v_rngstate);
   v_good := v_goods[floor(bs_rng_val(v_rngstate) * 13)::int + 1];
   v_ck := bs_add_cargo(v_snap -> 'cargo', v_hold, v_good, 3);
   v_snap := jsonb_set(v_snap, '{cargo}', v_ck -> 'cargo', true); v_c := (v_ck ->> 'added')::int;
   v_mg := 3;
   v_reward := v_g;
   v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
   v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(coalesce(bs_num(v_snap ->> 'bounty'), 0) + 6), true);
   v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(coalesce(bs_num(v_snap ->> 'rep'), 0) + v_mg), true);
   v_msg := '抢下商队：+' || v_g || ' 金 / 货物 +' || v_c || ' / 通缉 +6 / 声望 +' || v_mg;
  ELSE
   v_msg := '商队护住了货，你吃了败仗';
  END IF;

 ELSIF v_type = 'npc' THEN
  v_p := v_voy -> 'npcs' -> coalesce((v_ev ->> 'npc')::int, 0);
  IF coalesce(jsonb_typeof(v_p), 'null') <> 'object' THEN v_p := '{"name":"海上的船","tag":"NPC","kind":"trader"}'::jsonb; END IF;
  v_name := coalesce(v_p ->> 'name', '海上的船');
  v_t0 := GREATEST(0, LEAST(6, (v_rt + floor(floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0)) / 25.0) * 0.4)::int) - CASE WHEN v_loss >= 2 THEN 1 ELSE 0 END));
  v_pirate := coalesce(v_p ->> 'kind', '') IN ('raider','pirate');
  IF v_pirate THEN
   v_Tn := GREATEST(0, LEAST(6, v_t0 + floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 120.0)::int));
  ELSE
   v_Tn := v_t0;
  END IF;
  v_kind_npc := CASE WHEN coalesce(v_p ->> 'kind', '') = 'navy' THEN '海军巡逻' ELSE coalesce(NULLIF(v_p ->> 'kind', ''), 'npc') END;
  v_ti := bs_foe_tier(v_fit, v_loss, v_kind_npc, v_Tn, bs_seed_for('npctier|' || v_seed || '|' || v_salt));
  v_label := v_ti ->> 'label';
  IF coalesce(v_p ->> 'kind', '') = 'navy' THEN
   IF p_k <> 2 THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算'); END IF;
   v_foe := (bs_make_enemy(v_snap, bs_seed_for('npcfoe|' || v_seed || '|' || v_salt), true, v_t0, v_pa, (v_ti ->> 'mult')::double precision,
     jsonb_build_object('shipF', coalesce(NULLIF((v_p ->> 'shipF')::double precision, 0), 0.9),
       'morale', coalesce(NULLIF((v_p ->> 'morale')::double precision, 0), 50),
       'man', coalesce(NULLIF((v_p ->> 'maneuver')::double precision, 0), 4.2)))) -> 'enemy';
   v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
   v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
   IF v_kind = '战败' THEN
    v_msg := '没打过 ' || v_name || '（' || v_label || '）：耐久 −8 / 士气 −6';
   ELSIF v_no THEN
    v_msg := v_name || '（' || v_label || '）抢先脱离，没接上舷';
   ELSE
    v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|2'));
    v_g := bs_jsround((30 + bs_jsround(bs_rng_val(v_rngstate) * 50)) * coalesce((v_ti ->> 'mult')::double precision, 1))::bigint;
    v_reward := v_g;
    v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
    v_msg := '打赢 ' || v_name || '（' || v_label || '）：+' || v_g || ' 金（声望已由海上冲突结算）';
   END IF;
  ELSE
   v_aggro := false;
   IF v_pirate AND (v_ti ->> 'key') IS NOT NULL AND (v_ti ->> 'key') <> 'weak' THEN
    v_rngstate := bs_rng_next(bs_seed_for('npcaggro|' || v_seed || '|' || coalesce(v_p ->> 'id', '')));
    v_aggro := bs_rng_val(v_rngstate) < CASE WHEN (v_ti ->> 'key') = 'strong' THEN 0.65 ELSE 0.35 END;
   END IF;
   IF p_k = 2 OR (v_aggro AND p_k <> 2) THEN
    v_foe := (bs_make_enemy(v_snap, bs_seed_for('npcfoe|' || v_seed || '|' || v_salt), false, v_t0, v_pa, (v_ti ->> 'mult')::double precision,
      jsonb_build_object('shipF', coalesce(NULLIF((v_p ->> 'shipF')::double precision, 0), 0.9),
        'morale', coalesce(NULLIF((v_p ->> 'morale')::double precision, 0), 50),
        'man', coalesce(NULLIF((v_p ->> 'maneuver')::double precision, 0), 4.2)))) -> 'enemy';
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
    IF p_k <> 2 THEN
     v_lead := (CASE WHEN p_k = 1 THEN '你刚开口打招呼，' ELSE '你没搭理他们，' END) || v_name || '（' || v_label || '）却不讲武德，率先扑了上来：';
    ELSE
     v_lead := NULL;
    END IF;
    IF v_kind = '战败' THEN
     IF p_k <> 2 THEN v_msg := v_lead || '没打过（' || v_label || '）：耐久 −8 / 士气 −6';
     ELSE v_msg := '没打过 ' || v_name || '（' || v_label || '）：耐久 −8 / 士气 −6'; END IF;
    ELSIF v_no THEN
     IF p_k <> 2 THEN v_msg := v_lead || '对方抢先脱离，没接上舷';
     ELSE v_msg := v_name || '（' || v_label || '）抢先脱离，没接上舷'; END IF;
    ELSE
     v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|' || p_k::text));
     v_g := bs_jsround((30 + bs_jsround(bs_rng_val(v_rngstate) * 50)) * coalesce((v_ti ->> 'mult')::double precision, 1))::bigint;
     v_reward := v_g;
     v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
     IF p_k <> 2 THEN v_msg := v_lead || '打赢（' || v_label || '）：+' || v_g || ' 金（声望已由海上冲突结算）';
     ELSE v_msg := '打赢 ' || v_name || '（' || v_label || '）：+' || v_g || ' 金（声望已由海上冲突结算）'; END IF;
    END IF;
   ELSE
    RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算');
   END IF;
  END IF;

 ELSIF v_type = 'navy' THEN
  IF p_k NOT IN (0, 2) THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算'); END IF;
  v_ti := bs_foe_tier(v_fit, v_loss, 'navyCard', v_wtcard, bs_seed_for('navycardtier|' || v_seed || '|' || v_salt));
  v_key := v_ti ->> 'key'; v_label := v_ti ->> 'label';
  v_rngstate := bs_rng_next(bs_seed_for('hunterroll|' || v_seed || '|' || v_salt));
  v_hunter := (v_wtcard >= 1 AND v_key <> 'strong' AND bs_rng_val(v_rngstate) < (0.20 + 0.03 * v_wtcard));
  IF v_hunter THEN
   v_rngstate := bs_rng_next(bs_seed_for('huntername|' || v_seed || '|' || v_salt));
   v_nm := v_nm_arr[(floor(bs_rng_val(v_rngstate) * 6)::int % 6) + 1];
   v_hn := '悬赏猎人·' || v_nm;
   IF p_k = 2 THEN
    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_pc := bs_retreat_chance(v_pa,
      bs_combat_power(v_foe -> 'roster', (v_foe ->> 'eff')::double precision, (v_foe ->> 'shipF')::double precision, (v_foe ->> 'morale')::double precision, (v_foe ->> 'maneuver')::double precision, 0, 'B'),
      coalesce((v_bf ->> 'retreat')::double precision, 0),
      (v_snap -> 'ship' ->> 'speed')::double precision - (v_snap -> 'ship' ->> 'speed')::double precision * 1.1);
    v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|2'));
    v_r := bs_rng_val(v_rngstate);
    IF v_pc > 0 AND v_r < v_pc THEN
     v_msg := '全速撤离成功，甩开了' || v_hn || '（无伤亡、无缴获）';
    ELSE
     v_snap := jsonb_set(v_snap, '{morale}', to_jsonb(GREATEST(20, coalesce(bs_num(v_snap ->> 'morale'), 50) - 4)), true);
     v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
     v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind';
     IF v_kind = '战败' THEN
      v_msg := '逃跑没赌中（士气 −4），没打过' || v_hn || '，被押去官府领赏';
      v_snap := jsonb_set(v_snap, ARRAY['voyage','events',p_i::text,'done'], 'true'::jsonb, true);
      v_snap := bs_logadd(v_snap, '航程事件：navy → 悬赏猎人战败被押', 'b');
      v_imprison := true;
     ELSE
      v_g := (120 + 50 * v_wtcard)::bigint;
      v_reward := v_g;
      v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
      v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(coalesce(bs_num(v_snap ->> 'rep'), 0) + 4), true);
      v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(coalesce(bs_num(v_snap ->> 'bounty'), 0) + 8), true);
      v_msg := '逃跑没赌中，回头打赢' || v_hn || '：夺回赏金袋 ' || v_g || ' 金 / 声望 +4 / 通缉 +8';
     END IF;
    END IF;
   ELSE
    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
    IF v_kind = '战败' THEN
     v_msg := '没打过' || v_hn || '，被押去官府领赏';
     v_snap := jsonb_set(v_snap, ARRAY['voyage','events',p_i::text,'done'], 'true'::jsonb, true);
     v_snap := bs_logadd(v_snap, '航程事件：navy → 悬赏猎人战败被押', 'b');
     v_imprison := true;
    ELSIF v_no THEN
     v_msg := v_hn || '抢先脱离，没接上舷';
    ELSE
     v_g := (120 + 50 * v_wtcard)::bigint;
     v_reward := v_g;
     v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
     v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(coalesce(bs_num(v_snap ->> 'rep'), 0) + 4), true);
     v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(coalesce(bs_num(v_snap ->> 'bounty'), 0) + 8), true);
     v_msg := '打赢' || v_hn || '：夺回赏金袋 ' || v_g || ' 金 / 声望 +4 / 通缉 +8';
    END IF;
   END IF;
  ELSE
   v_cname := '缉盗舰（' || v_label || '）';
   IF p_k = 0 THEN
    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
    IF v_kind = '战败' THEN
     v_msg := '没打过' || v_cname || '，被押回出发港';
     v_snap := jsonb_set(v_snap, ARRAY['voyage','events',p_i::text,'done'], 'true'::jsonb, true);
     v_snap := bs_logadd(v_snap, '航程事件：navy → 战败被押', 'b');
     v_imprison := true;
    ELSIF v_no THEN
     v_msg := v_cname || '抢先脱离，没接上舷';
    ELSE
     v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|0'));
     v_mul := CASE WHEN v_key = 'strong' THEN 1.5 WHEN v_key = 'weak' THEN 0.8 ELSE 1 END;
     v_g := bs_jsround((120 + bs_jsround(bs_rng_val(v_rngstate) * 80)) * v_mul)::bigint;
     IF coalesce(bs_num(v_snap ->> 'bounty'), 0) >= 157 THEN v_g := bs_jsround(v_g * 0.5)::bigint; END IF;
     v_bw := CASE WHEN v_key = 'strong' THEN 12 WHEN v_key = 'even' THEN 5 ELSE 2 END;
     v_rb := CASE WHEN v_key = 'strong' THEN 3 WHEN v_key = 'even' THEN 1 ELSE 0 END;
     v_reward := v_g;
     v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
     v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(coalesce(bs_num(v_snap ->> 'bounty'), 0) + v_bw), true);
     v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(coalesce(bs_num(v_snap ->> 'rep'), 0) + v_rb), true);
     v_msg := '打赢' || v_cname || '：缴获 ' || v_g || ' 金 / 通缉 +' || v_bw ||
       CASE WHEN v_rb > 0 THEN ' / 声望 +' || v_rb ELSE '' END || '（声望已由海上冲突结算）';
    END IF;
   ELSE
    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_pc := bs_retreat_chance(v_pa,
      bs_combat_power(v_foe -> 'roster', (v_foe ->> 'eff')::double precision, (v_foe ->> 'shipF')::double precision, (v_foe ->> 'morale')::double precision, (v_foe ->> 'maneuver')::double precision, 0, 'B'),
      coalesce((v_bf ->> 'retreat')::double precision, 0),
      (v_snap -> 'ship' ->> 'speed')::double precision - 6.0);
    v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|2'));
    v_r := bs_rng_val(v_rngstate);
    IF v_pc > 0 AND v_r < v_pc THEN
     v_msg := '全速撤离成功，甩开了' || v_cname || '（无伤亡、无缴获）';
    ELSE
     v_snap := jsonb_set(v_snap, ARRAY['voyage','events',p_i::text,'done'], 'true'::jsonb, true);
     v_snap := jsonb_set(v_snap, '{morale}', to_jsonb(GREATEST(20, coalesce(bs_num(v_snap ->> 'morale'), 50) - 4)), true);
     v_enc_gen := bs_gen_encounter(v_snap, 'navyfoe', v_wx, true);
     v_enc := v_enc_gen -> 'enc';
     IF v_enc IS NOT NULL AND jsonb_typeof(v_enc) = 'object' THEN
      v_enc := jsonb_set(v_enc, '{easyOut}', 'false'::jsonb, true);
      v_enc := jsonb_set(v_enc, '{at}', to_jsonb(v_now), true);
      v_snap := jsonb_set(v_snap, '{encounter}', v_enc, true);
      v_snap := jsonb_set(v_snap, '{encounterKind}', to_jsonb(coalesce(v_enc ->> 'kind', '海军巡逻')), true);
      v_snap := jsonb_set(v_snap, '{lastReport}', 'null'::jsonb, true);
      v_snap := jsonb_set(v_snap, '{page}', to_jsonb('battle'::text), true);
      v_snap := bs_logadd(v_snap, '遭遇：' || (v_enc ->> 'kind') || ' · 旗号 ' || coalesce(v_enc ->> 'tierLabel', '本队'), 'b');
      v_enc_new := true;
     END IF;
     v_snap := bs_logadd(v_snap, '逃跑没赌中，被' || v_cname || '咬住 · 士气 −4，只能迎击或投降', 'b');
     v_early := true;
    END IF;
   END IF;
  END IF;
 ELSE
  RETURN jsonb_build_object('ok', false, 'msg', '该事件无需服务端结算');
 END IF;

 /* V97 并队事件战分账：队友伤亡按各自船员 id 写回（bs_sync_crew，还原 tn|成员名| 前缀）；胜利时把事件战利品
    按各船综合战力份额分给队友（floor，余数归旗舰），队长扣回队友份额并在结算消息注明；声望/通缉/货物/入狱仍归队长。
    战败 / 敌方撤离只同步伤亡、不分账。 */
 DECLARE
  v_ships2 jsonb; v_ship2 jsonb; v_powtot2 double precision := 1; v_win2 boolean := false;
  v_mn2 text; v_ma2 bs_accounts%ROWTYPE; v_ms2 jsonb; v_rm2 jsonb; v_gv2 numeric; v_gd2 numeric := 0;
  v_gt2 numeric; v_tc2 jsonb; v_loot2 numeric;
 BEGIN
  IF jsonb_typeof(v_tmerge) = 'object' AND coalesce((v_tmerge ->> 'team')::boolean, false)
     AND v_repb IS NOT NULL AND jsonb_typeof(v_repb -> 'rep') = 'object' THEN
   v_loot2 := GREATEST(0, coalesce(v_reward, 0));
   v_win2 := coalesce(v_kind, '') NOT IN ('', '战败', '敌方撤离');
   v_ships2 := CASE WHEN jsonb_typeof(v_tmerge -> 'ships') = 'array' THEN v_tmerge -> 'ships' ELSE '[]'::jsonb END;
   v_powtot2 := GREATEST(1, coalesce((v_tmerge ->> 'powtot')::double precision, 1));
   FOR v_ship2 IN SELECT x FROM jsonb_array_elements(v_ships2) x LOOP
    IF coalesce((v_ship2 ->> 'cast')::boolean, false) THEN CONTINUE; END IF;
    v_mn2 := v_ship2 ->> 'name';
    IF v_mn2 IS NULL OR v_mn2 = a.name THEN CONTINUE; END IF;
    SELECT * INTO v_ma2 FROM bs_accounts WHERE name = v_mn2 FOR UPDATE;
    IF NOT FOUND THEN CONTINUE; END IF;
    v_ms2 := v_ma2.snap;
    IF v_ms2 IS NULL OR jsonb_typeof(v_ms2) <> 'object' THEN CONTINUE; END IF;
    v_rm2 := jsonb_set(v_repb -> 'rep', '{S,A,roster}', coalesce((SELECT jsonb_agg(
       CASE WHEN left(coalesce(y ->> 'id', ''), 4 + length(v_mn2)) = 'tn|' || v_mn2 || '|'
         THEN jsonb_set(y, '{id}', to_jsonb(substr(y ->> 'id', 4 + length(v_mn2))), true) ELSE y END)
      FROM jsonb_array_elements(coalesce(v_repb -> 'rep' -> 'S' -> 'A' -> 'roster', '[]'::jsonb)) y), '[]'::jsonb), true);
    v_ms2 := bs_sync_crew(v_ms2, v_rm2, v_now);
    v_gv2 := 0;
    IF v_win2 THEN
     v_gv2 := GREATEST(0, floor(v_loot2 * ((v_ship2 ->> 'power')::double precision / v_powtot2)))::numeric;
    END IF;
    IF v_gv2 > 0 THEN
     v_gt2 := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_ms2 ->> 'gold') + v_gv2)));
     v_ms2 := jsonb_set(v_ms2, '{gold}', to_jsonb(v_gt2::bigint), true);
     v_ms2 := bs_logadd(v_ms2, '船队事件战分账（队长 ' || a.name || '）：' || coalesce(NULLIF(v_kind, ''), '海上冲突') || ' · 战利品 ' || v_loot2::bigint || ' 金，按战力份额入账 +' || v_gv2::bigint || ' 金', 'g');
     v_gd2 := v_gd2 + v_gv2;
    END IF;
    v_tc2 := bs_cols(v_ms2);
    UPDATE bs_accounts SET snap = v_ms2, rev = v_ma2.rev + 1,
     gold = (v_tc2 ->> 'gold')::bigint, rep = (v_tc2 ->> 'rep')::int, bounty = (v_tc2 ->> 'bounty')::int,
     crew = (v_tc2 ->> 'crew')::int, port = v_tc2 ->> 'port', state_code = coalesce(v_tc2 ->> 'sc', 'port'),
     power = (v_tc2 ->> 'power')::int, captain_tier = (v_tc2 ->> 'tier')::int, garrison_port = v_tc2 ->> 'gp',
     hurt_until = CASE WHEN v_tc2 ->> 'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_tc2 ->> 'hurt_ms')::bigint / 1000.0) END,
     updated_at = now(), last_seen_at = now()
    WHERE name = v_mn2;
    IF v_gv2 > 0 THEN
     INSERT INTO bs_events (to_name, kind, from_name, payload)
     VALUES (v_mn2, 'team_fight', a.name, jsonb_build_object('gold', v_gv2::bigint, 'loot', v_loot2::bigint,
       'kind', coalesce(NULLIF(v_kind, ''), '海上冲突'), 'src', 'event'));
    END IF;
   END LOOP;
   IF v_gd2 > 0 THEN
    v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(GREATEST(0, bs_jsround(bs_num(v_snap ->> 'gold')) - v_gd2)), true);
    v_msg := coalesce(v_msg, '') || '（并队 ' || (v_tmerge ->> 'n') || ' 船分账：队友按战力份额共分 ' || v_gd2::bigint || ' 金，余 ' || GREATEST(0, v_reward - v_gd2)::bigint || ' 金归你）';
   END IF;
  END IF;
 END;

 IF v_imprison THEN
  v_snap := jsonb_set(v_snap, '{port}', to_jsonb(v_from), true);
  v_snap := jsonb_set(v_snap, '{voyage}', 'null'::jsonb, true);
  v_snap := jsonb_set(v_snap, '{encounter}', 'null'::jsonb, true);
  v_snap := jsonb_set(v_snap, '{encounterKind}', 'null'::jsonb, true);
  v_snap := jsonb_set(v_snap, '{lastReport}', 'null'::jsonb, true);
  v_snap := jsonb_set(v_snap, '{sailBack}', 'false'::jsonb, true);
  v_snap := jsonb_set(v_snap, '{gate}', 'null'::jsonb, true);
  v_snap := jsonb_set(v_snap, '{garrison}', 'null'::jsonb, true);
  v_wanted := GREATEST(0, bs_jsround(bs_num(v_snap ->> 'bounty')))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted)))::int);
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)::int));
  v_snap := jsonb_set(v_snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(GREATEST(0, v_wanted - v_clear)), true);
  v_snap := jsonb_set(v_snap, '{lossStreak}', to_jsonb(coalesce((v_snap ->> 'lossStreak')::int, 0) + 1), true);
  v_st := CASE WHEN jsonb_typeof(v_snap -> 'stats') = 'object' THEN v_snap -> 'stats' ELSE '{}'::jsonb END;
  v_st := jsonb_set(v_st, '{jails}', to_jsonb(coalesce((v_st ->> 'jails')::int, 0) + 1), true);
  v_snap := jsonb_set(v_snap, '{stats}', v_st, true);
  v_snap := jsonb_set(v_snap, '{page}', to_jsonb('jail'::text), true);
  v_snap := bs_logadd(v_snap, '被海军击败，按通缉 ' || v_wanted || ' 判 ' || v_sen || ' 秒；服刑后通缉 −' || v_clear, 'b');
 END IF;

 IF NOT v_early AND NOT v_imprison THEN
  v_snap := jsonb_set(v_snap, ARRAY['voyage','events',p_i::text,'done'], 'true'::jsonb, true);
  IF jsonb_typeof(v_snap -> 'voyage' -> 'fight') = 'object' AND coalesce((v_snap -> 'voyage' -> 'fight' ->> 'i')::int, -1) = p_i THEN
   v_snap := jsonb_set(v_snap, '{voyage,fight}', 'null'::jsonb, true);
  END IF;
  IF jsonb_typeof(v_snap -> 'work') <> 'object' THEN v_snap := jsonb_set(v_snap, '{work}', jsonb_build_object('n', 0), true); END IF;
  v_snap := jsonb_set(v_snap, '{voyage,reveal}', to_jsonb(v_msg), true);
  v_snap := bs_logadd(v_snap, '航程事件：' || v_type || ' → ' || v_msg, 'g');
 END IF;

 v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap ->> 'gold')))::bigint)), true);
 v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap ->> 'rep')))::int)), true);
 v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap ->> 'bounty')))::int)), true);
 v_snap := jsonb_set(v_snap, '{friends}', '[]'::jsonb, true);
 v_snap := jsonb_set(v_snap, '{demoMode}', 'false'::jsonb, true);
 v_snap := jsonb_set(v_snap, '{market}', v_mkt, true);
 v_snap := jsonb_set(v_snap, '{mktDay}', to_jsonb(v_day), true);
 v_snap := v_snap - '__gc';
 v_hasenc := (jsonb_typeof(v_snap -> 'encounter') = 'object');
 v_cols := bs_cols(v_snap);
 UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1,
  gold = (v_cols ->> 'gold')::bigint, rep = (v_cols ->> 'rep')::int, bounty = (v_cols ->> 'bounty')::int,
  crew = (v_cols ->> 'crew')::int, port = v_cols ->> 'port', state_code = v_cols ->> 'sc',
  power = (v_cols ->> 'power')::int, captain_tier = (v_cols ->> 'tier')::int, garrison_port = v_cols ->> 'gp',
  hurt_until = CASE WHEN v_cols ->> 'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols ->> 'hurt_ms')::bigint / 1000.0) END,
  mkt = v_mkt, mkt_day = v_today,
  enc = CASE WHEN v_hasenc THEN v_snap -> 'encounter' ELSE NULL END,
  enc_id = CASE WHEN v_enc_new THEN 'e' || (a.enc_seq + 1)::text WHEN v_hasenc THEN a.enc_id ELSE NULL END,
  enc_at = CASE WHEN v_enc_new THEN now() WHEN v_hasenc THEN a.enc_at ELSE NULL END,
  enc_seq = CASE WHEN v_enc_new THEN a.enc_seq + 1 ELSE a.enc_seq END,
  updated_at = now(), last_seen_at = now()
 WHERE name = a.name RETURNING rev INTO v_newrev;
 RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'snap', v_snap, 'day', v_day, 'mkt', v_mkt,
  'msg', coalesce(v_msg, ''), 'kind', coalesce(v_kind, ''), 'jail', v_imprison, 'enc', v_enc_new);
END $function$;

-- bs_skirmish 仍仅限服务端内部调用（V85 已 REVOKE FROM PUBLIC, anon, authenticated）；bs_vevent 对客户端开放（ACL 保持不变）。
GRANT EXECUTE ON FUNCTION public.bs_vevent(text, bigint, jsonb, integer, integer) TO anon, authenticated;
