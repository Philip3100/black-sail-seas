-- V85：航程事件里的战斗（海盗小艇 / 落单商队 / NPC 接舷与袭杀 / 缉盗舰 / 悬赏猎人）全部迁到服务端。
-- 客户端只做展示与继续本地推图；战果（金币/货物/通缉/声望/经验/伤亡/入狱/遭遇生成）由云库 RPC bs_vevent 原子结算。
-- 依赖：V82 账号/联机 RPC（mp_v82_cloud.sql）、V83 驻守收益（mp_v83_cloud.sql）、V84 行情/遭遇/战斗（mp_v84_cloud.sql）。

CREATE OR REPLACE FUNCTION public.bs_retreat_chance(p_pa double precision, p_pb double precision, p_bonus double precision, p_spd double precision)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE r double precision := coalesce(p_pa, 0) / GREATEST(1, coalesce(p_pb, 0));
 b double precision := coalesce(p_bonus, 0);
 se double precision := GREATEST(0, coalesce(p_spd, 0)) * 0.06;
BEGIN
 IF r <= 0.5 THEN RETURN LEAST(0.15, se); END IF;
 IF r < 1 THEN RETURN LEAST(0.9, 0.1 + 0.4 * (r - 0.5) / 0.5 + b + se); END IF;
 RETURN LEAST(0.9, 0.5 + 0.4 * (r - 1) + b + se);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_add_cargo(p_cargo jsonb, p_hold double precision, p_good text, p_n integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE c jsonb := CASE WHEN jsonb_typeof(p_cargo) = 'object' THEN p_cargo ELSE '{}'::jsonb END;
 r double precision; k int := 0; used double precision := 0; kv record; have numeric;
BEGIN
 FOR kv IN SELECT key, value FROM jsonb_each(c) LOOP
  IF jsonb_typeof(kv.value) = 'number' THEN used := used + (kv.value #>> '{}')::double precision; END IF;
 END LOOP;
 r := coalesce(p_hold, 0) - used;
 WHILE k < coalesce(p_n, 0) AND r > 0 LOOP
  have := CASE WHEN jsonb_typeof(c -> p_good) = 'number' THEN (c ->> p_good)::numeric ELSE 0 END;
  c := jsonb_set(c, ARRAY[p_good], to_jsonb((have + 1)::bigint), true);
  k := k + 1; r := r - 1;
 END LOOP;
 RETURN jsonb_build_object('cargo', c, 'added', k);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_sync_crew(p_snap jsonb, p_rep jsonb, p_now bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE m jsonb; out_crew jsonb := '[]'::jsonb; u jsonb; r jsonb; dead int := 0; wounded int := 0;
 was_hurt boolean; alive_r boolean; hurt_r boolean; snap jsonb;
BEGIN
 SELECT coalesce(jsonb_object_agg(x ->> 'id', x), '{}'::jsonb) INTO m
   FROM jsonb_array_elements(coalesce(p_rep -> 'S' -> 'A' -> 'roster', '[]'::jsonb)) x;
 FOR u IN SELECT x FROM jsonb_array_elements(coalesce(p_snap -> 'crew', '[]'::jsonb)) x LOOP
  r := m -> coalesce(u ->> 'id', '');
  IF r IS NULL OR jsonb_typeof(r) <> 'object' THEN out_crew := out_crew || jsonb_build_array(u); CONTINUE; END IF;
  alive_r := coalesce((r ->> 'alive')::boolean, true);
  hurt_r := coalesce((r ->> 'hurt')::boolean, false);
  was_hurt := coalesce((u ->> 'hurt')::boolean, false);
  IF (coalesce((u ->> 'hero')::boolean, false) OR coalesce((u ->> 'captain')::boolean, false)) AND NOT alive_r THEN
   IF NOT was_hurt THEN wounded := wounded + 1; END IF;
   u := jsonb_set(u, '{hurt}', 'true'::jsonb, true);
   IF coalesce(u ->> 'hurtAt', '') = '' THEN
    u := jsonb_set(u, '{hurtAt}', to_jsonb(coalesce((r ->> 'hurtAt')::bigint, p_now)), true);
   END IF;
   out_crew := out_crew || jsonb_build_array(u);
   CONTINUE;
  END IF;
  IF NOT alive_r THEN
   IF coalesce((u ->> 'alive')::boolean, true) THEN dead := dead + 1; CONTINUE; END IF;
   u := jsonb_set(u, '{alive}', 'false'::jsonb, true);
   IF hurt_r THEN
    IF NOT was_hurt THEN wounded := wounded + 1; END IF;
    u := jsonb_set(u, '{hurt}', 'true'::jsonb, true);
    IF coalesce(u ->> 'hurtAt', '') = '' THEN
     u := jsonb_set(u, '{hurtAt}', to_jsonb(coalesce((r ->> 'hurtAt')::bigint, p_now)), true);
    END IF;
   END IF;
   out_crew := out_crew || jsonb_build_array(u);
   CONTINUE;
  END IF;
  u := jsonb_set(u, '{alive}', 'true'::jsonb, true);
  IF hurt_r THEN
   IF NOT was_hurt THEN wounded := wounded + 1; END IF;
   u := jsonb_set(u, '{hurt}', 'true'::jsonb, true);
   IF coalesce(u ->> 'hurtAt', '') = '' THEN
    u := jsonb_set(u, '{hurtAt}', to_jsonb(coalesce((r ->> 'hurtAt')::bigint, p_now)), true);
   END IF;
  ELSIF was_hurt THEN
   u := jsonb_set(u, '{hurt}', 'false'::jsonb, true) - 'hurtAt';
  END IF;
  out_crew := out_crew || jsonb_build_array(u);
 END LOOP;
 snap := jsonb_set(p_snap, '{crew}', out_crew, true);
 IF dead > 0 THEN
  snap := bs_logadd(snap, '战斗伤亡：' || dead || ' 名水手阵亡，已移出名册（去月光酒馆招新兵补员）', 'b');
 END IF;
 IF wounded > 0 THEN
  snap := bs_logadd(snap, '战斗重伤：' || wounded || ' 名船员（含船长/英雄）退出战斗、战力已扣（仍占编制）· 等 3 分钟自然复役，或去酒馆歇脚一次全治好（按伤员数收费）', 'b');
 END IF;
 RETURN snap;
END $function$;

CREATE OR REPLACE FUNCTION public.bs_skirmish(p_snap jsonb, p_ev jsonb, p_n integer, p_shipf double precision, p_foe jsonb, p_now bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE bf jsonb; roster jsonb; fit int; sf double precision; mor double precision; man double precision;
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
 rep := bs_resolve_battle(roster, fit::double precision, sf, mor, man,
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

CREATE OR REPLACE FUNCTION public.bs_hunter_foe(p_snap jsonb, p_seed text)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE bounty numeric := GREATEST(0, coalesce(bs_num(p_snap ->> 'bounty'), 0));
 wt int := GREATEST(0, LEAST(6, floor(GREATEST(0, coalesce(bs_num(p_snap ->> 'bounty'), 0) - 150) / 75.0)::int));
 bf jsonb := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap -> 'heroes') = 'array' THEN p_snap -> 'heroes' ELSE '[]'::jsonb END);
 fit int := 0; sumt numeric := 0; cnt int := 0; x jsonb; tval numeric;
 n int; avg double precision; a bigint; r double precision; j int; tier int; crew jsonb := '[]'::jsonb;
 shipf double precision; man double precision; tpl int[] := ARRAY[3,0,3,2,1,3,0];
BEGIN
 FOR x IN SELECT y FROM jsonb_array_elements(coalesce(p_snap -> 'crew', '[]'::jsonb)) y LOOP
  IF coalesce(x ->> 'alive', 'true') <> 'false' AND NOT coalesce((x ->> 'hurt')::boolean, false) THEN
   tval := CASE WHEN (x ->> 'tier') ~ '^[0-9]+$' THEN (x ->> 'tier')::numeric ELSE 1 END;
   cnt := cnt + 1; sumt := sumt + tval;
  END IF;
 END LOOP;
 fit := cnt;
 n := GREATEST(1, ceil(GREATEST(1, fit)::double precision * (0.80 + 0.06 * wt))::int);
 avg := GREATEST(1, LEAST(5, bs_jsround((CASE WHEN cnt > 0 THEN sumt / cnt ELSE 1 END)::double precision) + 1));
 a := bs_seed_for('hunterfoe|' || coalesce(p_seed, '0') || '|' || coalesce(p_snap ->> 'salt', '0'));
 FOR j IN 0..(n - 1) LOOP
  a := bs_rng_next(a); r := bs_rng_val(a);
  tier := GREATEST(1, LEAST(5, bs_jsround(avg + (r - 0.5) * 1.6)::int));
  crew := crew || jsonb_build_array(jsonb_build_object('id', 'h-' || j, 'shipId', 'enemy',
    'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(tpl[(j % 7) + 1] % 4) + 1], 'tier', tier,
    'alive', true, 'hurt', false, 'xp', 0));
 END LOOP;
 shipf := 1.10 + 0.04 * wt;
 man := ((p_snap -> 'ship' ->> 'speed')::double precision * 0.6 + coalesce((bf ->> 'maneuver')::double precision, 0)) * 1.10;
 RETURN jsonb_build_object('roster', crew, 'eff', n, 'shipF', shipf, 'morale', 85, 'maneuver', man);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_navycard_foe(p_snap jsonb, p_seed text, p_ti jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE bounty numeric := GREATEST(0, coalesce(bs_num(p_snap ->> 'bounty'), 0));
 wt int := GREATEST(0, LEAST(6, floor(GREATEST(0, coalesce(bs_num(p_snap ->> 'bounty'), 0) - 150) / 75.0)::int));
 bf jsonb := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap -> 'heroes') = 'array' THEN p_snap -> 'heroes' ELSE '[]'::jsonb END);
 base int; mult double precision; n int; ct int; avgt double precision; a bigint; r double precision; j int; tier int;
 crew jsonb := '[]'::jsonb; shipf double precision; man double precision; tpl int[] := ARRAY[0,2,0,3,0,2,1]; key text;
BEGIN
 key := coalesce(p_ti ->> 'key', 'even');
 base := GREATEST(5, LEAST(40, 6 + floor(bounty / 25.0)::int));
 mult := CASE WHEN key = 'strong' THEN 1.25 WHEN key = 'weak' THEN 0.8 ELSE 1 END;
 n := GREATEST(5, bs_jsround(base * mult)::int);
 ct := GREATEST(0, LEAST(6, floor(bounty / 60.0)::int));
 avgt := GREATEST(1, LEAST(5, 0.7 + 0.75 * ct));
 a := bs_seed_for('navycardfoe|' || coalesce(p_seed, '0') || '|' || coalesce(p_snap ->> 'salt', '0'));
 FOR j IN 0..(n - 1) LOOP
  a := bs_rng_next(a); r := bs_rng_val(a);
  tier := GREATEST(1, LEAST(5, bs_jsround(avgt + (r - 0.5) * 1.6)::int));
  crew := crew || jsonb_build_array(jsonb_build_object('id', 'nc-' || j, 'shipId', 'enemy',
    'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(tpl[(j % 7) + 1] % 4) + 1], 'tier', tier,
    'alive', true, 'hurt', false, 'xp', 0));
 END LOOP;
 shipf := LEAST(1.35, 1 + 0.05 * wt) * coalesce((p_ti ->> 'mult')::double precision, 1);
 man := ((p_snap -> 'ship' ->> 'speed')::double precision * 0.6 + coalesce((bf ->> 'maneuver')::double precision, 0)) * 0.8;
 RETURN jsonb_build_object('roster', crew, 'eff', n, 'shipF', shipf, 'morale', 80, 'maneuver', man);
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
 v_loss := coalesce((v_snap ->> 'lossStreak')::int, 0);
 v_rt := floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 40.0)::int;
 v_wtcard := GREATEST(0, LEAST(6, floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0) - 150) / 75.0)::int));

 IF v_type = 'pirate' THEN
  IF p_k <> 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算'); END IF;
  v_repb := bs_skirmish(v_snap, v_ev, 4, 0.7, NULL, v_now);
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
   v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
   v_ck := bs_add_cargo(v_snap -> 'cargo', v_hold, '粮食', 1);
   v_snap := jsonb_set(v_snap, '{cargo}', v_ck -> 'cargo', true); v_fg := (v_ck ->> 'added')::int;
   v_msg := '打赢海盗小艇：+' || v_g || ' 金 / 粮食 +' || v_fg || ' / 木材 +' || v_w || ' / 杂货 +' || v_c;
  ELSE
   v_msg := '小艇虽小，这回没打赢';
  END IF;

 ELSIF v_type = 'merchant' THEN
  IF p_k <> 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '该事件选项无需服务端结算'); END IF;
  v_repb := bs_skirmish(v_snap, v_ev, 8, 0.9, NULL, v_now);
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
   v_repb := bs_skirmish(v_snap, v_ev, 0, 0, v_foe, v_now);
   v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');
   IF v_kind = '战败' THEN
    v_msg := '没打过 ' || v_name || '（' || v_label || '）：耐久 −8 / 士气 −6';
   ELSIF v_no THEN
    v_msg := v_name || '（' || v_label || '）抢先脱离，没接上舷';
   ELSE
    v_rngstate := bs_rng_next(bs_seed_for('evres|' || v_seed || '|2'));
    v_g := bs_jsround((30 + bs_jsround(bs_rng_val(v_rngstate) * 50)) * coalesce((v_ti ->> 'mult')::double precision, 1))::bigint;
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
    v_repb := bs_skirmish(v_snap, v_ev, 0, 0, v_foe, v_now);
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
     v_repb := bs_skirmish(v_snap, v_ev, 0, 0, v_foe, v_now);
     v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind';
     IF v_kind = '战败' THEN
      v_msg := '逃跑没赌中（士气 −4），没打过' || v_hn || '，被押去官府领赏';
      v_snap := jsonb_set(v_snap, ARRAY['voyage','events',p_i::text,'done'], 'true'::jsonb, true);
      v_snap := bs_logadd(v_snap, '航程事件：navy → 悬赏猎人战败被押', 'b');
      v_imprison := true;
     ELSE
      v_g := (120 + 50 * v_wtcard)::bigint;
      v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(coalesce(bs_num(v_snap ->> 'gold'), 0) + v_g), true);
      v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(coalesce(bs_num(v_snap ->> 'rep'), 0) + 4), true);
      v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(coalesce(bs_num(v_snap ->> 'bounty'), 0) + 8), true);
      v_msg := '逃跑没赌中，回头打赢' || v_hn || '：夺回赏金袋 ' || v_g || ' 金 / 声望 +4 / 通缉 +8';
     END IF;
    END IF;
   ELSE
    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_repb := bs_skirmish(v_snap, v_ev, 0, 0, v_foe, v_now);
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
    v_repb := bs_skirmish(v_snap, v_ev, 0, 0, v_foe, v_now);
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

-- 辅助函数仅限服务端内部/业务 RPC 调用，不直接对客户端开放
REVOKE ALL ON FUNCTION public.bs_retreat_chance(p_pa double precision, p_pb double precision, p_bonus double precision, p_spd double precision), public.bs_add_cargo(p_cargo jsonb, p_hold double precision, p_good text, p_n integer), public.bs_sync_crew(p_snap jsonb, p_rep jsonb, p_now bigint), public.bs_skirmish(p_snap jsonb, p_ev jsonb, p_n integer, p_shipf double precision, p_foe jsonb, p_now bigint), public.bs_hunter_foe(p_snap jsonb, p_seed text), public.bs_navycard_foe(p_snap jsonb, p_seed text, p_ti jsonb) FROM PUBLIC, anon, authenticated;

-- 业务 RPC 对客户端开放
GRANT EXECUTE ON FUNCTION public.bs_vevent(p_token text, p_rev bigint, p_snap jsonb, p_i integer, p_k integer) TO anon, authenticated;
