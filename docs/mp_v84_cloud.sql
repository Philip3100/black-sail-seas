-- V84：跑商行情/买卖（bs_market / bs_trade）、遭遇生成（bs_encounter）、遭遇战结算（bs_fight）全部迁到服务端。
-- 客户端只做展示；行情、货舱、金币、经验、声望、通缉、入狱、战利品、缴获均由云库 RPC 原子结算。
-- 依赖：V82 账号/联机 RPC（mp_v82_cloud.sql）、V83 驻守收益（mp_v83_cloud.sql）。
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS mkt jsonb;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS mkt_day date;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS enc_id text;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS enc jsonb;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS enc_at timestamptz;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS enc_seq integer NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.bs_rng_next(p_a bigint)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT (COALESCE(p_a, 0) + 1831565813) & 4294967295 $function$;

CREATE OR REPLACE FUNCTION public.bs_rng_val(p_a bigint)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT (((v.t # (v.t >> 14)) & 4294967295))::double precision / 4294967296.0 FROM (SELECT ((u.t # ((u.t + public.bs_mul32((u.t # (u.t >> 7)) & 4294967295, (u.t | 61))) & 4294967295)) & 4294967295) AS t FROM (SELECT (public.bs_mul32((((p_a & 4294967295)) # (((p_a & 4294967295)) >> 15)) & 4294967295, ((p_a & 4294967295) | 1)) & 4294967295) AS t) u) v $function$;

CREATE OR REPLACE FUNCTION public.bs_seed_for(p_salt text)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT bs_fnv1a('blacksail|v5|' || coalesce(p_salt, '')) $function$;

CREATE OR REPLACE FUNCTION public.bs_jsround(p double precision)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT floor(p + 0.5) $function$;

CREATE OR REPLACE FUNCTION public.bs_day_cn(p_ts timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$ SELECT to_char(p_ts AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD') $function$;

CREATE OR REPLACE FUNCTION public.bs_tp(p double precision)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE c double precision := GREATEST(1, LEAST(6, p)); i int := floor(c)::int; f double precision := c - i; x double precision := (ARRAY[1,1.5,2.1,2.9,3.9,4.5])[i]; y double precision := (ARRAY[1,1.5,2.1,2.9,3.9,4.5])[LEAST(6, i + 1)]; BEGIN RETURN x + (y - x) * f; END $function$;

CREATE OR REPLACE FUNCTION public.bs_price_base(p_good text, p_port text)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT COALESCE((('{"木材":{"黑帆港":12,"皇家港":20,"渔村港":12,"东方商港":32},"粮食":{"黑帆港":15,"皇家港":9,"渔村港":9,"东方商港":24},"香料":{"黑帆港":95,"皇家港":65,"渔村港":115,"东方商港":45},"丝绸":{"黑帆港":175,"皇家港":120,"渔村港":175,"东方商港":70},"朗姆酒":{"黑帆港":24,"皇家港":40,"渔村港":64,"东方商港":80},"弹药":{"黑帆港":30,"皇家港":18,"渔村港":48,"东方商港":30},"珠宝":{"黑帆港":145,"皇家港":200,"渔村港":215,"东方商港":105},"咸鱼干":{"黑帆港":20,"皇家港":22,"渔村港":8,"东方商港":18},"蔗糖":{"黑帆港":34,"皇家港":14,"渔村港":26,"东方商港":30},"布匹":{"黑帆港":44,"皇家港":26,"渔村港":40,"东方商港":48},"火枪":{"黑帆港":100,"皇家港":150,"渔村港":140,"东方商港":110},"染料":{"黑帆港":110,"皇家港":150,"渔村港":130,"东方商港":70},"瓷器":{"黑帆港":300,"皇家港":310,"渔村港":320,"东方商港":195}}'::jsonb) -> p_good ->> p_port)::double precision, 0) $function$;

CREATE OR REPLACE FUNCTION public.bs_price_at(p_good text, p_port text, p_day text)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_base double precision; v_r double precision; BEGIN v_base := bs_price_base(p_good, p_port); IF v_base <= 0 THEN RETURN 1; END IF; v_r := bs_rng_val(bs_rng_next(bs_fnv1a('blacksail|v5|price|' || p_port || '|' || p_day || '|' || p_good))); RETURN GREATEST(1, bs_jsround(v_base * (0.9 + 0.2 * v_r))); END $function$;

CREATE OR REPLACE FUNCTION public.bs_mkt_lvl(p_mkt jsonb, p_port text, p_good text)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT CASE WHEN p_mkt IS NULL OR jsonb_typeof(p_mkt) <> 'object' THEN 0 WHEN jsonb_typeof(p_mkt -> p_port) <> 'object' THEN 0 WHEN jsonb_typeof(p_mkt -> p_port -> p_good) = 'number' THEN GREATEST(-50, LEAST(50, floor((p_mkt -> p_port ->> p_good)::numeric + 0.5)::int)) ELSE 0 END $function$;

CREATE OR REPLACE FUNCTION public.bs_mkt_mult(p_q integer, p_good text, p_port text)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT GREATEST(0.82, LEAST(1.22, 1 + CASE WHEN coalesce(p_q,0) >= 0 THEN 1 ELSE -1 END * bs_mkt_impact(p_good, p_port) * (abs(coalesce(p_q,0)) + 0.05 * abs(coalesce(p_q,0)) * (abs(coalesce(p_q,0)) - 1) / 2.0))) $function$;

CREATE OR REPLACE FUNCTION public.bs_mkt_impact(p_good text, p_port text)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT GREATEST(0.02, LEAST(0.07, 0.02 * (1 + bs_price_base(p_good, p_port) * 0.003))) $function$;

CREATE OR REPLACE FUNCTION public.bs_mkt_roll(p_mkt jsonb, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_days int := 0; v_out jsonb := '{}'::jsonb; v_port jsonb; v_p text; v_g text; v_q double precision; v_i int; BEGIN IF p_from IS NOT NULL AND p_to IS NOT NULL THEN v_days := LEAST(7, GREATEST(0, (p_to - p_from))); END IF; FOREACH v_p IN ARRAY ARRAY['黑帆港','渔村港','皇家港','东方商港'] LOOP v_port := '{}'::jsonb; FOREACH v_g IN ARRAY ARRAY['木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器'] LOOP v_q := CASE WHEN p_mkt IS NOT NULL AND jsonb_typeof(p_mkt -> v_p) = 'object' AND jsonb_typeof(p_mkt -> v_p -> v_g) = 'number' THEN (p_mkt -> v_p ->> v_g)::double precision ELSE 0 END; IF v_days > 0 THEN FOR v_i IN 1..v_days LOOP v_q := CASE WHEN v_q <> 0 THEN bs_jsround(v_q * 0.4) ELSE 0 END; END LOOP; END IF; v_port := v_port || jsonb_build_object(v_g, v_q::bigint); END LOOP; v_out := v_out || jsonb_build_object(v_p, v_port); END LOOP; RETURN v_out; END $function$;

CREATE OR REPLACE FUNCTION public.bs_quotes(p_mkt jsonb, p_port text, p_day text, p_heroes jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_bf jsonb := bs_hero_buffs(p_heroes); v_pb double precision := COALESCE((v_bf->>'price')::double precision, 0); v_lb double precision := COALESCE((v_bf->>'loot')::double precision, 0); v_g text; v_q int; v_mult double precision; v_q0 double precision; v_out jsonb := '{}'::jsonb; BEGIN FOREACH v_g IN ARRAY ARRAY['木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器'] LOOP v_q := bs_mkt_lvl(p_mkt, p_port, v_g); v_mult := bs_mkt_mult(v_q, v_g, p_port); v_q0 := GREATEST(1, bs_jsround(bs_price_at(v_g, p_port, p_day) * v_mult)); v_out := v_out || jsonb_build_object(v_g, jsonb_build_object('q', v_q, 'base', v_q0, 'buy', GREATEST(1, ceil(v_q0 * 1.10 * (1 - v_pb))), 'sell', GREATEST(1, floor(v_q0 * 0.90 * (1 + v_lb))), 'pct', bs_jsround((v_mult - 1) * 100))); END LOOP; RETURN v_out; END $function$;

CREATE OR REPLACE FUNCTION public.bs_tier_strong_mult(p_t integer)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT LEAST(1.45, 1.35 + GREATEST(0, COALESCE(p_t, 0) - 3) * 0.03) $function$;

CREATE OR REPLACE FUNCTION public.bs_tier_label(p_key text, p_kind text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT CASE WHEN p_kind = 'navyCard' THEN (CASE p_key WHEN 'weak' THEN '巡缉艇' WHEN 'even' THEN '缉盗舰' ELSE '提督旗舰' END) WHEN p_kind IN ('海军巡逻','navy') THEN (CASE p_key WHEN 'weak' THEN '巡逻艇' WHEN 'even' THEN '巡逻舰' ELSE '旗舰' END) ELSE (CASE p_key WHEN 'weak' THEN '斥候小队' WHEN 'even' THEN '本队' ELSE '倾巢主力' END) END $function$;

CREATE OR REPLACE FUNCTION public.bs_hero_buffs(p_heroes jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE arr jsonb := CASE WHEN jsonb_typeof(p_heroes) = 'array' THEN p_heroes ELSE '[]'::jsonb END; b jsonb := '{}'::jsonb; h jsonb; addk text; BEGIN FOR h IN SELECT x FROM jsonb_array_elements('[{"id":"gunner","add":"power","val":0.12},{"id":"coach","add":"xp","val":0.25},{"id":"navigator","add":"maneuver","val":1.5},{"id":"marine","add":"morale","val":6},{"id":"quartermaster","add":"supply","val":0.25},{"id":"sailmaster","add":"sta","val":0.2},{"id":"lookout","add":"retreat","val":0.12},{"id":"trader","add":"loot","val":0.1},{"id":"broker","add":"price","val":0.08},{"id":"scribe","add":"daily","val":0.5}]'::jsonb) x LOOP IF arr @> jsonb_build_array(h->>'id') THEN addk := h->>'add'; b := b || jsonb_build_object(addk, COALESCE((b->>addk)::double precision, 0) + (h->>'val')::double precision); END IF; END LOOP; RETURN b; END $function$;

CREATE OR REPLACE FUNCTION public.bs_unit_power(p_tier integer, p_branch text, p_buff double precision, p_sea integer, p_tag text)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE bi int := bs_branch_idx(p_branch); v_bf double precision[] := ARRAY[1.15,1.0,1.1,0.95]; v_sea double precision[] := ARRAY[1.10,.92,.96,1.04,1.00,1.00,1.06,.95, 1.02,.98,1.12,.90,.94,1.06,1.00,1.00, .94,1.06,1.00,1.00,1.10,.92,1.04,.96, 1.00,1.00,.92,1.10,1.06,.94,1.12,.90]; BEGIN RETURN 0.62 * bs_tp(coalesce(p_tier,1)) * v_bf[bi+1] * v_sea[(((p_sea % 4) * 4 + bi) * 2) + CASE WHEN p_tag = 'A' THEN 1 ELSE 2 END] * (1 + coalesce(p_buff, 0)); END $function$;

CREATE OR REPLACE FUNCTION public.bs_ship_factor(p_dur double precision, p_maxdur double precision, p_cannon double precision, p_armor double precision)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT GREATEST(0.35, (1 + coalesce(p_cannon,0)/100.0 + coalesce(p_armor,0)/200.0) * (coalesce(p_dur,0) / GREATEST(1e-9, coalesce(p_maxdur,1)))) $function$;

CREATE OR REPLACE FUNCTION public.bs_combat_power(p_roster jsonb, p_eff double precision, p_shipf double precision, p_morale double precision, p_man double precision, p_sea integer, p_tag text)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE u jsonb; v_sum double precision := 0; v_n int := 0; v_up double precision; v_eff double precision; v_shipf double precision; v_morale double precision; v_man double precision; BEGIN FOR u IN SELECT x FROM jsonb_array_elements(coalesce(p_roster,'[]'::jsonb)) x LOOP CONTINUE WHEN coalesce(u->>'alive','true') = 'false' OR coalesce((u->>'hurt')::boolean, false); v_sum := v_sum + bs_unit_power(CASE WHEN (u->>'tier') ~ '^[0-9]+$' THEN (u->>'tier')::int ELSE 1 END, coalesce(u->>'branch',''), CASE WHEN jsonb_typeof(u->'buff') = 'number' THEN (u->'buff')::double precision ELSE 0 END, p_sea, p_tag); v_n := v_n + 1; END LOOP; v_up := CASE WHEN v_n > 0 THEN v_sum / v_n ELSE 0 END; v_eff := LEAST(CASE WHEN p_eff IS NULL THEN v_n ELSE p_eff END, COALESCE(NULLIF(v_n,0), p_eff, 1)); v_shipf := COALESCE(NULLIF(p_shipf, 0), 1); v_morale := COALESCE(p_morale, 50); v_man := COALESCE(p_man, 4); RETURN GREATEST(1, v_eff * v_up * v_shipf * (1 + (v_morale - 50) * 0.004) * (1 + v_man * 0.02)); END $function$;

CREATE OR REPLACE FUNCTION public.bs_fit_count(p_roster jsonb)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT count(*)::int FROM jsonb_array_elements(coalesce(p_roster,'[]'::jsonb)) u WHERE coalesce(u->>'alive','true') <> 'false' AND NOT coalesce((u->>'hurt')::boolean, false) $function$;

CREATE OR REPLACE FUNCTION public.bs_fit_pick(p_roster jsonb, p_a bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_idx int[] := ARRAY[]::int[]; i int := 0; u jsonb; v_a bigint; v_pick int; BEGIN FOR u IN SELECT x FROM jsonb_array_elements(coalesce(p_roster,'[]'::jsonb)) x LOOP IF coalesce(u->>'alive','true') <> 'false' AND NOT coalesce((u->>'hurt')::boolean,false) THEN v_idx := array_append(v_idx, i); END IF; i := i + 1; END LOOP; IF array_length(v_idx,1) IS NULL THEN RETURN jsonb_build_object('idx', NULL, 'a', p_a); END IF; v_a := bs_rng_next(p_a); v_pick := v_idx[floor(bs_rng_val(v_a) * array_length(v_idx,1))::int + 1]; RETURN jsonb_build_object('idx', v_pick, 'a', v_a); END $function$;

CREATE OR REPLACE FUNCTION public.bs_avg_tier(p_roster jsonb)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_sum double precision := 0; v_n int := 0; u jsonb; BEGIN FOR u IN SELECT x FROM jsonb_array_elements(coalesce(p_roster,'[]'::jsonb)) x LOOP IF coalesce(u->>'alive','true') <> 'false' AND NOT coalesce((u->>'hurt')::boolean,false) THEN v_sum := v_sum + coalesce(NULLIF((u->>'tier')::double precision,0),1); v_n := v_n + 1; END IF; END LOOP; RETURN CASE WHEN v_n > 0 THEN v_sum / v_n ELSE 1 END; END $function$;

CREATE OR REPLACE FUNCTION public.bs_foe_tier(p_fit integer, p_loss integer, p_kind text, p_t integer, p_a bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE t int := GREATEST(0, LEAST(6, coalesce(p_t,0))); k text := coalesce(p_kind,''); w double precision := 50 - 5*t; s double precision := 15 + 3.5*t; v_a bigint; r double precision; mercy boolean; key text; mult double precision; label text; BEGIN IF k IN ('劫掠','pirate','raider') THEN w := w - 6; s := s + 6; ELSIF k IN ('商队','merchant','trader','smuggler') THEN w := w + 8; s := s - 6; ELSIF k = 'navyCard' THEN w := 44 - 8*t; s := 21 + 4.5*t; ELSIF k IN ('海军巡逻','navy') THEN w := w - 6; s := s + 6; END IF; IF k = 'navyCard' THEN w := GREATEST(3, LEAST(60, w)); s := GREATEST(10, LEAST(48, s)); ELSE w := GREATEST(10, LEAST(60, w)); s := GREATEST(10, LEAST(50, s)); END IF; mercy := coalesce(p_loss,0) >= 2 OR coalesce(p_fit,99) <= 3; v_a := bs_rng_next(p_a); r := bs_rng_val(v_a) * 100.0; key := CASE WHEN mercy THEN (CASE WHEN r < w THEN 'weak' ELSE 'even' END) ELSE (CASE WHEN r < w THEN 'weak' WHEN r < 100 - s THEN 'even' ELSE 'strong' END) END; mult := CASE WHEN key = 'weak' THEN 0.70 WHEN key = 'even' THEN 1.0 ELSE bs_tier_strong_mult(t) END; label := bs_tier_label(key, k); RETURN jsonb_build_object('key', key, 'label', label, 'mult', mult, 'a', v_a); END $function$;

CREATE OR REPLACE FUNCTION public.bs_enemy_tiers(p_crew jsonb, p_mt integer, p_tt integer, p_k integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_out jsonb := '[]'::jsonb; v_cnt int := 0; u jsonb; v_tier int; BEGIN FOR u IN SELECT x FROM jsonb_array_elements(p_crew) x LOOP IF coalesce((u->>'hero')::boolean, false) THEN v_out := v_out || jsonb_build_array(u); ELSE v_tier := CASE WHEN v_cnt < p_k THEN LEAST(p_mt, p_tt + 1) ELSE p_tt END; v_out := v_out || jsonb_build_array(jsonb_set(u, '{tier}', to_jsonb(v_tier), true)); v_cnt := v_cnt + 1; END IF; END LOOP; RETURN v_out; END $function$;

CREATE OR REPLACE FUNCTION public.bs_make_enemy(p_snap jsonb, p_a bigint, p_navy boolean, p_t integer, p_pa double precision, p_mult double precision, p_opt jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE opt jsonb := coalesce(p_opt, '{}'::jsonb); navy boolean := coalesce(p_navy, false); t int := GREATEST(0, LEAST(6, coalesce(p_t, 0))); maxTier int; anchor double precision := GREATEST(0, coalesce(p_pa, 0)); avg double precision; shipF double precision; morale double precision; man double precision; a bigint := p_a; r double precision; n int; n0 int; crew jsonb := '[]'::jsonb; crew_try jsonb; crew_new jsonb; i int; k int; tt int; md double precision; lo double precision; hi double precision; u jsonb; fp_count int; a0 double precision; bf jsonb; sf0 double precision; man0 double precision; mor0 double precision; tp0 double precision; need double precision; q double precision; cap double precision; m double precision; tgt double precision; mt int; rest_len int; best_tt int; best_k int; best_diff double precision; p double precision; p0 double precision; kk double precision; found boolean; v_tier int; BEGIN IF opt ? 'maxTier' THEN maxTier := (opt->>'maxTier')::int; ELSE maxTier := CASE WHEN navy AND t >= 5 THEN 6 ELSE 5 END; END IF; IF opt ? 'avgT' THEN avg := (opt->>'avgT')::double precision; ELSE avg := 1 + 0.6*t + CASE WHEN navy THEN 0.4 ELSE 0 END; END IF; avg := GREATEST(1, LEAST(maxTier, avg)); IF opt ? 'shipF' THEN shipF := (opt->>'shipF')::double precision; ELSE a := bs_rng_next(a); shipF := 1.0 + bs_rng_val(a)*0.6 + t*0.04; END IF; IF opt ? 'morale' THEN morale := (opt->>'morale')::double precision; ELSE a := bs_rng_next(a); morale := LEAST(100, 55 + floor(bs_rng_val(a)*25) + t*2); END IF; IF opt ? 'man' THEN man := (opt->>'man')::double precision; ELSE a := bs_rng_next(a); man := 4 + bs_rng_val(a)*4 + t*0.15; END IF; a := bs_rng_next(a); r := bs_rng_val(a); n := 10 + floor(r * CASE WHEN navy THEN 20 ELSE 10 END)::int; FOR i IN 0..n-1 LOOP a := bs_rng_next(a); v_tier := GREATEST(1, LEAST(maxTier, floor(avg + (bs_rng_val(a) - 0.5)*2 + 0.5)::int)); crew := crew || jsonb_build_array(jsonb_build_object('id', 'enemy-'||i, 'shipId', coalesce(opt->>'shipId','enemy'), 'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(i % 4)+1], 'tier', v_tier, 'alive', true, 'hurt', false, 'xp', 0)); END LOOP; IF anchor > 0 THEN m := GREATEST(0.1, coalesce(p_mult, 1)); fp_count := 0; a0 := 0; FOR u IN SELECT x FROM jsonb_array_elements(coalesce(p_snap->'crew','[]'::jsonb)) x LOOP CONTINUE WHEN coalesce(u->>'alive','true') = 'false' OR coalesce((u->>'hurt')::boolean, false); fp_count := fp_count + 1; a0 := a0 + coalesce(NULLIF((u->>'tier')::double precision, 0), 1); END LOOP; IF fp_count > 0 THEN a0 := a0 / fp_count; ELSE a0 := avg; END IF; n0 := GREATEST(1, fp_count); bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes')='array' THEN p_snap->'heroes' ELSE '[]'::jsonb END); sf0 := bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision, (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision); man0 := (p_snap->'ship'->>'speed')::double precision * 0.6 + coalesce((bf->>'maneuver')::double precision, 0); mor0 := GREATEST(30, LEAST(100, coalesce((p_snap->>'morale')::double precision, 60) + coalesce((bf->>'morale')::double precision, 0))); IF NOT (opt ? 'shipF') THEN shipF := sf0; END IF; IF NOT (opt ? 'morale') THEN morale := mor0; END IF; IF NOT (opt ? 'man') THEN man := man0; END IF; tp0 := bs_tp(GREATEST(1, LEAST(maxTier, a0))); need := tp0 * sf0 / GREATEST(0.05, shipF); IF need <= bs_tp(maxTier) * 1.001 THEN lo := 1; hi := maxTier; FOR k IN 1..18 LOOP md := (lo + hi) / 2; IF bs_tp(md) < need THEN lo := md; ELSE hi := md; END IF; END LOOP; IF opt ? 'avgT' THEN avg := (opt->>'avgT')::double precision; ELSE avg := (lo + hi) / 2; END IF; avg := GREATEST(1, LEAST(maxTier, avg)); ELSE avg := maxTier; END IF; q := LEAST(1, bs_tp(avg) * shipF / GREATEST(0.01, tp0 * sf0)); IF opt ? 'cap' THEN cap := (opt->>'cap')::double precision; ELSE cap := GREATEST(ceil(n0 * 1.45) + 2, ceil(n0 * m / GREATEST(0.25, q)) + 2); END IF; n := GREATEST(2, LEAST(cap, bs_jsround(n0 * m / GREATEST(0.25, q))))::int; crew := '[]'::jsonb; FOR i IN 0..n-1 LOOP a := bs_rng_next(a); v_tier := GREATEST(1, LEAST(maxTier, floor(avg + (bs_rng_val(a) - 0.5)*2 + 0.5)::int)); crew := crew || jsonb_build_array(jsonb_build_object('id', 'enemy-'||i, 'shipId', coalesce(opt->>'shipId','enemy'), 'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(i % 4)+1], 'tier', v_tier, 'alive', true, 'hurt', false, 'xp', 0)); END LOOP; END IF; IF navy AND t >= 5 AND NOT (opt ? 'noLegend') THEN crew := jsonb_set(crew, ARRAY['0','tier'], to_jsonb(6)); crew := jsonb_set(crew, ARRAY['0','hero'], 'true'::jsonb); crew := jsonb_set(crew, ARRAY['0','name'], to_jsonb('传奇舰长'::text)); END IF; IF anchor > 0 THEN tgt := anchor * GREATEST(0.1, coalesce(p_mult, 1)); mt := LEAST(maxTier, 5); rest_len := 0; FOR u IN SELECT x FROM jsonb_array_elements(crew) x LOOP IF NOT coalesce((u->>'hero')::boolean, false) THEN rest_len := rest_len + 1; END IF; END LOOP; IF rest_len > 0 THEN found := false; best_tt := NULL; best_k := NULL; best_diff := NULL; FOR tt IN 1..mt LOOP FOR k IN 0..rest_len LOOP EXIT WHEN tt >= mt AND k > 0; crew_try := bs_enemy_tiers(crew, mt, tt, k); p := bs_combat_power(crew_try, n, shipF, morale, man, 0, 'B'); IF NOT found OR abs(p - tgt) < best_diff THEN found := true; best_tt := tt; best_k := k; best_diff := abs(p - tgt); END IF; EXIT WHEN p > tgt * 1.06; END LOOP; END LOOP; IF found THEN crew := bs_enemy_tiers(crew, mt, best_tt, best_k); END IF; END IF; IF tgt > 0 THEN p0 := bs_combat_power(crew, n, shipF, morale, man, 0, 'B'); IF p0 > 0 THEN kk := tgt / p0; IF abs(kk - 1) > 1e-6 THEN crew_new := '[]'::jsonb; FOR u IN SELECT x FROM jsonb_array_elements(crew) x LOOP IF jsonb_typeof(u->'buff') = 'number' THEN crew_new := crew_new || jsonb_build_array(jsonb_set(u, '{buff}', to_jsonb(GREATEST(-0.9, kk * (1 + (u->>'buff')::double precision) - 1)), true)); ELSE crew_new := crew_new || jsonb_build_array(jsonb_set(u, '{buff}', to_jsonb(GREATEST(-0.9, kk - 1)), true)); END IF; END LOOP; crew := crew_new; END IF; END IF; END IF; END IF; RETURN jsonb_build_object('enemy', jsonb_build_object('roster', crew, 'eff', n, 'shipF', shipF, 'morale', morale, 'maneuver', man), 'a', a); END $function$;

CREATE OR REPLACE FUNCTION public.bs_mb_pass(p_roster jsonb, p_fit0 integer, p_a bigint, p_lo double precision, p_hi double precision, p_now bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE ro jsonb := coalesce(p_roster, '[]'::jsonb); a bigint := p_a; cur int; raw double precision; tgt int; extra int; dead int := 0; hurt int := 0; avail int[] := ARRAY[]::int[]; w double precision[]; i int; k int; sumw double precision; roll double precision; u jsonb; wx double precision; sel int; idx int; n int; BEGIN IF coalesce(p_fit0,0) = 0 THEN RETURN jsonb_build_object('roster', ro, 'dead', 0, 'hurt', 0, 'target', 0, 'a', a); END IF; cur := bs_fit_count(ro); IF cur = 0 THEN RETURN jsonb_build_object('roster', ro, 'dead', 0, 'hurt', 0, 'target', 0, 'a', a); END IF; a := bs_rng_next(a); raw := p_fit0 * (p_lo + bs_rng_val(a) * (p_hi - p_lo)); tgt := floor(raw)::int; a := bs_rng_next(a); IF bs_rng_val(a) < raw - floor(raw) THEN tgt := tgt + 1; END IF; extra := LEAST(cur, GREATEST(0, tgt - (p_fit0 - cur))); i := 0; FOR u IN SELECT x FROM jsonb_array_elements(ro) x LOOP IF coalesce(u->>'alive','true') <> 'false' AND NOT coalesce((u->>'hurt')::boolean, false) THEN avail := array_append(avail, i); END IF; i := i + 1; END LOOP; k := 0; WHILE k < extra AND coalesce(array_length(avail,1),0) > 0 LOOP sumw := 0; w := ARRAY[]::double precision[]; FOREACH idx IN ARRAY avail LOOP u := ro -> idx; wx := 1.0 / sqrt(GREATEST(0.1, coalesce(NULLIF((u->>'power')::double precision, 0), 1))); w := array_append(w, wx); sumw := sumw + wx; END LOOP; a := bs_rng_next(a); roll := bs_rng_val(a) * sumw; n := array_length(avail,1); i := 1; WHILE i < n AND roll > w[i] LOOP roll := roll - w[i]; i := i + 1; END LOOP; sel := avail[i]; avail := array_remove(avail, sel); u := ro -> sel; IF coalesce((u->>'captain')::boolean, false) OR coalesce((u->>'hero')::boolean, false) THEN u := jsonb_set(u, '{hurt}', 'true'::jsonb, true); u := jsonb_set(u, '{hurtAt}', to_jsonb(p_now), true); hurt := hurt + 1; ELSE a := bs_rng_next(a); IF bs_rng_val(a) < 0.45 THEN u := jsonb_set(u, '{hurt}', 'true'::jsonb, true); u := jsonb_set(u, '{hurtAt}', to_jsonb(p_now), true); hurt := hurt + 1; ELSE u := jsonb_set(u, '{alive}', 'false'::jsonb, true); dead := dead + 1; END IF; END IF; ro := jsonb_set(ro, ARRAY[sel::text], u, true); k := k + 1; END LOOP; RETURN jsonb_build_object('roster', ro, 'dead', dead, 'hurt', hurt, 'target', tgt, 'a', a); END $function$;

CREATE OR REPLACE FUNCTION public.bs_resolve_battle(p_a jsonb, p_a_eff double precision, p_a_shipf double precision, p_a_morale double precision, p_a_man double precision, p_b jsonb, p_b_eff double precision, p_b_shipf double precision, p_b_morale double precision, p_b_man double precision, p_sea integer, p_seed bigint, p_now bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE a bigint := p_seed & 4294967295; ro jsonb[]; shipf double precision[]; morale double precision[]; man double precision[]; eff double precision[]; i int; len int; u jsonb; r double precision; fitA0 int; fitB0 int; rpre double precision; ta int; tb int; pool int[] := ARRAY[]::int[]; ticks int := 0; side int; other int; idx int; first_side int := NULL; rout_side int := NULL; mb_side int := NULL; mb_tick int := NULL; pick jsonb; att_i int; dfd_i int; att jsonb; dfd jsonb; ratio double precision; dmg double precision; adv double precision; hp double precision; pwr double precision; actsA jsonb := '{}'::jsonb; actsB jsonb := '{}'::jsonb; sid text; ra0 double precision; rb0 double precision; gap double precision; kind text; loot double precision := 0; bounty int := 0; fitA int; fitB int; ra double precision; rb double precision; mbA jsonb; mbB jsonb; lo double precision; hi double precision; won boolean; band text; n1 int; n2 int; len1 int; len2 int; m1 double precision; m2 double precision; BEGIN ro := ARRAY[p_a, p_b]; shipf := ARRAY[p_a_shipf, p_b_shipf]; morale := ARRAY[p_a_morale, p_b_morale]; man := ARRAY[p_a_man, p_b_man]; eff := ARRAY[p_a_eff, p_b_eff]; IF man[2] > man[1] * 1.35 THEN a := bs_rng_next(a); r := bs_rng_val(a); IF r < 0.5 THEN RETURN jsonb_build_object('kind','敌方撤离','ticks',0,'seed',p_seed,'loot',0,'bounty',0,'first',NULL,'rout',NULL,'acts', jsonb_build_object('A','{}'::jsonb,'B','{}'::jsonb),'summary', jsonb_build_array('你已下令开战，敌方却凭机动优势抢先脱离，没能接舷。','战前判定：对方撤离 · 模拟 0 回合（无战利品、无伤亡、无通缉）'),'ra', 1, 'rb', 1,'S', jsonb_build_object('A', jsonb_build_object('roster', ro[1], 'eff', eff[1], 'shipF', shipf[1], 'morale', morale[1], 'maneuver', man[1]), 'B', jsonb_build_object('roster', ro[2], 'eff', eff[2], 'shipF', shipf[2], 'morale', morale[2], 'maneuver', man[2]))); END IF; END IF; fitA0 := bs_fit_count(ro[1]); fitB0 := bs_fit_count(ro[2]); rpre := bs_combat_power(ro[2], eff[2], shipf[2], morale[2], man[2], p_sea, 'B') / GREATEST(1, bs_combat_power(ro[1], eff[1], shipf[1], morale[1], man[1], p_sea, 'A')); FOR side IN 1..2 LOOP len := jsonb_array_length(ro[side]); FOR i IN 0..(len-1) LOOP u := ro[side] -> i; pwr := bs_unit_power(CASE WHEN (u->>'tier') ~ '^[0-9]+$' THEN (u->>'tier')::int ELSE 1 END, coalesce(u->>'branch',''), CASE WHEN jsonb_typeof(u->'buff') = 'number' THEN (u->'buff')::double precision ELSE 0 END, p_sea, CASE WHEN side = 1 THEN 'A' ELSE 'B' END) * shipf[side]; hp := CASE WHEN coalesce((u->>'hurt')::boolean, false) THEN 0 ELSE pwr * 0.9 END; u := jsonb_set(u, '{power}', to_jsonb(pwr), true); u := jsonb_set(u, '{hp}', to_jsonb(hp), true); u := jsonb_set(u, '{side}', to_jsonb(CASE WHEN side = 1 THEN 'A' ELSE 'B' END), true); ro[side] := jsonb_set(ro[side], ARRAY[i::text], u, true); END LOOP; END LOOP; ta := bs_jsround(eff[1] * 1.0)::int; tb := bs_jsround(eff[2] * 1.0)::int; FOR i IN 1..GREATEST(0, ta) LOOP pool := array_append(pool, 1); END LOOP; FOR i IN 1..GREATEST(0, tb) LOOP pool := array_append(pool, 2); END LOOP; WHILE coalesce(array_length(pool,1),0) > 0 AND bs_fit_count(ro[1]) > 0 AND bs_fit_count(ro[2]) > 0 AND morale[1] > 0 AND morale[2] > 0 AND ticks < 400 LOOP a := bs_rng_next(a); r := bs_rng_val(a); len := array_length(pool,1); idx := floor(r * len)::int; side := pool[idx + 1]; pool := pool[1:idx] || pool[idx+2:len]; other := 3 - side; IF first_side IS NULL THEN first_side := side; END IF; pick := bs_fit_pick(ro[side], a); a := (pick->>'a')::bigint; att_i := CASE WHEN pick->'idx' = 'null'::jsonb OR pick->>'idx' IS NULL THEN NULL ELSE (pick->>'idx')::int END; pick := bs_fit_pick(ro[other], a); a := (pick->>'a')::bigint; dfd_i := CASE WHEN pick->'idx' = 'null'::jsonb OR pick->>'idx' IS NULL THEN NULL ELSE (pick->>'idx')::int END; EXIT WHEN att_i IS NULL OR dfd_i IS NULL; att := ro[side] -> att_i; dfd := ro[other] -> dfd_i; ratio := (att->>'power')::double precision / GREATEST((dfd->>'power')::double precision, 1e-4); adv := 1 + (shipf[side] - shipf[other]) * 0.25; a := bs_rng_next(a); r := bs_rng_val(a); dmg := (0.5 + 0.5 * r) * 1.7 * power(ratio, 1.1) * ((att->>'power')::double precision / 4.5) * adv * (1 + (LEAST(morale[side] - 50, 0) - GREATEST(morale[other] - 50, 0)) * 0.005); hp := (dfd->>'hp')::double precision - dmg; dfd := jsonb_set(dfd, '{hp}', to_jsonb(hp), true); sid := att->>'shipId'; IF sid IS NOT NULL AND sid <> '' THEN IF side = 1 THEN actsA := jsonb_set(actsA, ARRAY[sid], to_jsonb(coalesce((actsA->>sid)::int, 0) + 1), true); ELSE actsB := jsonb_set(actsB, ARRAY[sid], to_jsonb(coalesce((actsB->>sid)::int, 0) + 1), true); END IF; END IF; IF hp <= 0 THEN a := bs_rng_next(a); r := bs_rng_val(a); IF r < 0.45 THEN dfd := jsonb_set(dfd, '{hurt}', 'true'::jsonb, true); dfd := jsonb_set(dfd, '{hp}', to_jsonb(0.0), true); dfd := jsonb_set(dfd, '{hurtAt}', to_jsonb(p_now), true); ELSE dfd := jsonb_set(dfd, '{alive}', 'false'::jsonb, true); END IF; ro[other] := jsonb_set(ro[other], ARRAY[dfd_i::text], dfd, true); morale[other] := morale[other] - 2; IF morale[other] <= 0 AND mb_side IS NULL THEN mb_side := other; mb_tick := ticks + 1; END IF; ELSE ro[other] := jsonb_set(ro[other], ARRAY[dfd_i::text], dfd, true); END IF; IF shipf[other] <> 0 AND (ticks % 5) = 4 THEN shipf[other] := GREATEST(0.35, shipf[other] + 0.01); END IF; ticks := ticks + 1; END LOOP; IF morale[1] <= 0 OR morale[2] <= 0 THEN rout_side := CASE WHEN morale[1] <= 0 THEN 1 ELSE 2 END; END IF; IF rout_side IS NOT NULL THEN len := jsonb_array_length(ro[rout_side]); FOR i IN 0..(len-1) LOOP u := ro[rout_side] -> i; IF coalesce(u->>'alive','true') <> 'false' THEN a := bs_rng_next(a); r := bs_rng_val(a); IF r < 0.7 THEN u := jsonb_set(u, '{alive}', 'false'::jsonb, true); ro[rout_side] := jsonb_set(ro[rout_side], ARRAY[i::text], u, true); END IF; END IF; END LOOP; END IF; len1 := jsonb_array_length(ro[1]); len2 := jsonb_array_length(ro[2]); ra0 := bs_fit_count(ro[1])::double precision / GREATEST(1, len1); rb0 := bs_fit_count(ro[2])::double precision / GREATEST(1, len2); gap := ra0 - rb0; IF rout_side = 2 OR gap >= 0.15 THEN kind := '大胜'; a := bs_rng_next(a); loot := LEAST(900, bs_jsround(180 + bs_rng_val(a) * 220)); a := bs_rng_next(a); bounty := 8 + floor(bs_rng_val(a) * 8)::int; ELSIF gap >= 0.05 THEN kind := '险胜'; a := bs_rng_next(a); loot := LEAST(900, bs_jsround(90 + bs_rng_val(a) * 130)); a := bs_rng_next(a); bounty := 5 + floor(bs_rng_val(a) * 6)::int; ELSIF gap > 0 OR (gap = 0 AND first_side = 1) THEN kind := '惨胜'; a := bs_rng_next(a); loot := bs_jsround(40 + bs_rng_val(a) * 60); a := bs_rng_next(a); bounty := 3 + floor(bs_rng_val(a) * 4)::int; ELSE kind := '战败'; loot := 0; bounty := 0; END IF; won := kind <> '战败'; band := CASE WHEN rpre <= 0.85 THEN 'adv' WHEN rpre <= 1.18 THEN 'even' ELSE 'under' END; IF won THEN lo := CASE band WHEN 'adv' THEN 0.005 WHEN 'even' THEN 0.08 ELSE 0.12 END; hi := CASE band WHEN 'adv' THEN 0.02 WHEN 'even' THEN 0.12 ELSE 0.18 END; ELSE lo := CASE band WHEN 'adv' THEN 0.18 WHEN 'even' THEN 0.25 ELSE 0.30 END; hi := CASE band WHEN 'adv' THEN 0.25 WHEN 'even' THEN 0.35 ELSE 0.40 END; END IF; mbA := bs_mb_pass(ro[1], fitA0, a, lo, hi, p_now); a := (mbA->>'a')::bigint; ro[1] := mbA->'roster'; IF kind = '战败' THEN lo := 0.04; hi := 0.10; ELSIF kind = '大胜' THEN lo := 0.45; hi := 0.60; ELSIF kind = '险胜' THEN lo := 0.50; hi := 0.65; ELSE lo := 0.60; hi := 0.75; END IF; mbB := bs_mb_pass(ro[2], fitB0, a, lo, hi, p_now); a := (mbB->>'a')::bigint; ro[2] := mbB->'roster'; len1 := jsonb_array_length(ro[1]); len2 := jsonb_array_length(ro[2]); fitA := bs_fit_count(ro[1]); fitB := bs_fit_count(ro[2]); ra := fitA::double precision / GREATEST(1, len1); rb := fitB::double precision / GREATEST(1, len2); SELECT count(*) INTO n1 FROM jsonb_array_elements(ro[1]) AS t(v) WHERE coalesce(v->>'alive','true') <> 'false' AND coalesce((v->>'hurt')::boolean,false); SELECT count(*) INTO n2 FROM jsonb_array_elements(ro[2]) AS t(v) WHERE coalesce(v->>'alive','true') <> 'false' AND coalesce((v->>'hurt')::boolean,false); m1 := bs_avg_tier(ro[1]); m2 := bs_avg_tier(ro[2]); RETURN jsonb_build_object('kind', kind, 'ticks', ticks, 'seed', p_seed, 'loot', loot, 'bounty', bounty, 'first', CASE WHEN first_side = 1 THEN 'A' WHEN first_side = 2 THEN 'B' ELSE NULL END, 'rout', CASE WHEN rout_side = 1 THEN 'A' WHEN rout_side = 2 THEN 'B' ELSE NULL END, 'acts', jsonb_build_object('A', actsA, 'B', actsB), 'summary', jsonb_build_array('先手：' || CASE WHEN first_side = 1 THEN '我方' ELSE '敌方' END || '（机动 ' || to_char(bs_jsround(man[1] * 10) / 10.0, 'FM990.0') || ' vs ' || to_char(bs_jsround(man[2] * 10) / 10.0, 'FM990.0') || '）', '分队伤亡：我方 ' || bs_jsround((1 - ra) * 100)::int || '% / 敌方 ' || bs_jsround((1 - rb) * 100)::int || '%', '坐镇收尾：我方额外阵亡 ' || (mbA->>'dead') || ' / 重伤 ' || (mbA->>'hurt') || '；敌方额外阵亡 ' || (mbB->>'dead') || ' / 重伤 ' || (mbB->>'hurt'), '重伤减员：我方 ' || n1 || ' 名 / 敌方 ' || n2 || ' 名（重伤者不参战、不计战力，仍占编制）', CASE WHEN mb_side IS NOT NULL THEN '士气崩盘：第 ' || mb_tick || ' tick，' || CASE WHEN mb_side = 1 THEN '我方' ELSE '敌方' END || '先归零' ELSE '士气：双方未崩盘' END, CASE WHEN rout_side IS NOT NULL THEN '溃逃方：' || CASE WHEN rout_side = 1 THEN '我方' ELSE '敌方' END || '，剩余水手全损 + 逃兵' ELSE '溃逃：未触发' END, '平均阶位：我方 ' || to_char(bs_jsround(m1 * 100) / 100.0, 'FM990.00') || ' vs 敌方 ' || to_char(bs_jsround(m2 * 100) / 100.0, 'FM990.00') || ' · 阶位压制 ' || to_char(bs_jsround((m1 / GREATEST(1, m2)) * 100) / 100.0, 'FM990.00') || '×', '结果：' || kind || ' · 剩余兵力比 ' || to_char(bs_jsround(ra * 100) / 100.0, 'FM990.00') || ' · ' || ticks || ' tick · seed ' || p_seed), 'ra', ra, 'rb', rb, 'S', jsonb_build_object('A', jsonb_build_object('roster', ro[1], 'eff', eff[1], 'shipF', shipf[1], 'morale', morale[1], 'maneuver', man[1]), 'B', jsonb_build_object('roster', ro[2], 'eff', eff[2], 'shipF', shipf[2], 'morale', morale[2], 'maneuver', man[2])), 'mb', jsonb_build_object('A', jsonb_build_object('dead', (mbA->>'dead')::int, 'hurt', (mbA->>'hurt')::int, 'target', (mbA->>'target')::int), 'B', jsonb_build_object('dead', (mbB->>'dead')::int, 'hurt', (mbB->>'hurt')::int, 'target', (mbB->>'target')::int))); END $function$;

CREATE OR REPLACE FUNCTION public.bs_plunder(p_kind text, p_seed text, p_outcome text, p_port text, p_day text, p_mkt jsonb, p_heroes jsonb, p_cargo jsonb, p_hold double precision)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_good_list text[] := ARRAY['木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器']; v_src_g text[] := ARRAY[]::text[]; v_src_n int[] := ARRAY[]::int[]; v_r bigint; v_rng double precision; v_fr double precision; v_lo double precision; v_hi double precision; v_pool text[] := NULL; v_sp_lo int; v_sp_hi int; v_i int; v_j int; v_n int; v_g text; v_cnt int; v_found int; v_cargo jsonb := coalesce(p_cargo, '{}'::jsonb); v_taken jsonb := '{}'::jsonb; v_total int := 0; v_cash bigint := 0; v_bf jsonb; v_used double precision := 0; v_hold double precision := coalesce(p_hold, 0); v_q0 double precision; v_sell double precision; v_price double precision; v_q double precision; v_bf_loot double precision; BEGIN IF p_outcome IS NULL OR p_outcome NOT IN ('大胜','险胜','惨胜') THEN RETURN jsonb_build_object('cargo', v_cargo, 'taken', '{}'::jsonb, 'total', 0, 'gold', 0); END IF; v_bf := bs_hero_buffs(p_heroes); v_bf_loot := coalesce((v_bf->>'loot')::double precision, 0); FOREACH v_g IN ARRAY v_good_list LOOP v_q := CASE WHEN jsonb_typeof(v_cargo -> v_g) = 'number' THEN GREATEST(0, floor((v_cargo ->> v_g)::double precision)) ELSE 0 END; v_cargo := jsonb_set(v_cargo, ARRAY[v_g], to_jsonb(v_q::bigint), true); v_used := v_used + v_q; END LOOP; IF p_kind IN ('商队','merchant','trader','smuggler') THEN v_sp_lo := 3; v_sp_hi := 8; v_pool := NULL; ELSIF p_kind IN ('劫掠','pirate','raider') THEN v_sp_lo := 1; v_sp_hi := 4; v_pool := NULL; ELSIF p_kind IN ('海军巡逻','navy') THEN v_sp_lo := 1; v_sp_hi := 3; v_pool := ARRAY['粮食','木材','朗姆酒']; ELSE v_sp_lo := 1; v_sp_hi := 3; v_pool := NULL; END IF; v_r := bs_seed_for('foecargo|' || coalesce(p_seed, '')); v_r := bs_rng_next(v_r); v_n := v_sp_lo + floor(bs_rng_val(v_r) * (v_sp_hi - v_sp_lo + 1))::int; FOR v_i IN 1..v_n LOOP v_r := bs_rng_next(v_r); v_rng := bs_rng_val(v_r); IF v_pool IS NOT NULL THEN v_g := v_pool[floor(v_rng * 3)::int + 1]; ELSE v_g := v_good_list[floor(v_rng * 13)::int + 1]; END IF; v_found := 0; FOR v_j IN 1..coalesce(array_length(v_src_g,1),0) LOOP IF v_src_g[v_j] = v_g THEN v_src_n[v_j] := v_src_n[v_j] + 1; v_found := 1; END IF; END LOOP; IF v_found = 0 THEN v_src_g := array_append(v_src_g, v_g); v_src_n := array_append(v_src_n, 1); END IF; END LOOP; v_r := bs_seed_for('plunder|' || coalesce(p_seed, '')); v_r := bs_rng_next(v_r); v_rng := bs_rng_val(v_r); IF p_outcome = '大胜' THEN v_lo := 0.7; v_hi := 1.0; ELSIF p_outcome = '险胜' THEN v_lo := 0.5; v_hi := 0.7; ELSE v_lo := 0.3; v_hi := 0.5; END IF; v_fr := v_lo + v_rng * (v_hi - v_lo); FOR v_i IN 1..coalesce(array_length(v_src_g,1),0) LOOP v_g := v_src_g[v_i]; v_cnt := 0; FOR v_j IN 1..v_src_n[v_i] LOOP v_r := bs_rng_next(v_r); IF bs_rng_val(v_r) < v_fr THEN v_cnt := v_cnt + 1; END IF; END LOOP; FOR v_j IN 1..v_cnt LOOP IF v_hold - v_used > 0 THEN v_cargo := jsonb_set(v_cargo, ARRAY[v_g], to_jsonb((v_cargo->>v_g)::bigint + 1), true); v_taken := jsonb_set(v_taken, ARRAY[v_g], to_jsonb(coalesce((v_taken->>v_g)::int, 0) + 1), true); v_total := v_total + 1; v_used := v_used + 1; ELSE v_q0 := GREATEST(1, bs_jsround(bs_price_at(v_g, p_port, p_day) * bs_mkt_mult(bs_mkt_lvl(p_mkt, p_port, v_g), v_g, p_port))); v_sell := GREATEST(1, floor(v_q0 * 0.90 * (1 + v_bf_loot))); v_price := bs_jsround(v_sell * 0.6); v_cash := v_cash + GREATEST(1, v_price)::bigint; END IF; END LOOP; END LOOP; RETURN jsonb_build_object('cargo', v_cargo, 'taken', v_taken, 'total', v_total, 'gold', v_cash); END $function$;

CREATE OR REPLACE FUNCTION public.bs_cols(p_snap jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_bf jsonb; v_roster jsonb; v_sc text; v_power int; v_hurt bigint; v_port text; v_gp text; v_eff double precision; v_sf double precision; v_morale double precision; v_man double precision; BEGIN v_bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes')='array' THEN p_snap->'heroes' ELSE '[]'::jsonb END); SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((v_bf->>'power')::double precision, 0))), '[]'::jsonb) INTO v_roster FROM jsonb_array_elements(coalesce(p_snap->'crew','[]'::jsonb)) u; v_eff := bs_fit_count(v_roster); v_sf := CASE WHEN jsonb_typeof(p_snap->'ship')='object' THEN bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision, (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision) ELSE 1 END; v_morale := coalesce(bs_num(p_snap->>'morale'), 50) + coalesce((v_bf->>'morale')::double precision, 0); v_man := coalesce((p_snap->'ship'->>'speed')::double precision * 0.6, 4) + coalesce((v_bf->>'maneuver')::double precision, 0); v_power := GREATEST(0, LEAST(99999999, bs_jsround(bs_combat_power(v_roster, v_eff, v_sf, v_morale, v_man, 0, 'A'))))::int; v_sc := CASE WHEN coalesce(jsonb_typeof(p_snap->'jail'),'null') <> 'null' THEN 'jail' WHEN coalesce(jsonb_typeof(p_snap->'voyage'),'null') <> 'null' OR coalesce(jsonb_typeof(p_snap->'gate'),'null') <> 'null' THEN 'voyage' ELSE 'port' END; v_port := CASE WHEN p_snap->>'port' IN ('黑帆港','渔村港','皇家港','东方商港') THEN p_snap->>'port' ELSE NULL END; v_gp := CASE WHEN v_sc = 'port' AND p_snap->'garrison'->>'port' IN ('黑帆港','渔村港','皇家港','东方商港') THEN p_snap->'garrison'->>'port' ELSE NULL END; v_hurt := NULL; IF bs_caphurt(p_snap) THEN SELECT (bs_num(u->>'hurtAt')::bigint + 180000) INTO v_hurt FROM jsonb_array_elements(p_snap->'crew') u WHERE coalesce(u->>'captain','') = 'true' LIMIT 1; END IF; RETURN jsonb_build_object('gold', GREATEST(0, LEAST(999999999, bs_jsround(bs_num(p_snap->>'gold'))))::bigint, 'rep', GREATEST(0, LEAST(999999999, bs_jsround(bs_num(p_snap->>'rep'))))::int, 'bounty', GREATEST(0, LEAST(999999999, bs_jsround(bs_num(p_snap->>'bounty'))))::int, 'crew', CASE WHEN jsonb_typeof(p_snap->'crew') = 'array' THEN GREATEST(1, LEAST(9999, jsonb_array_length(p_snap->'crew'))) ELSE 1 END, 'port', v_port, 'sc', v_sc, 'power', v_power, 'tier', bs_captier(p_snap), 'gp', v_gp, 'hurt_ms', v_hurt); END $function$;

CREATE OR REPLACE FUNCTION public.bs_logadd(p_snap jsonb, p_msg text, p_cls text)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
 SELECT jsonb_set(p_snap, '{log}', (
   SELECT coalesce(jsonb_agg(t.e ORDER BY t.o), '[]'::jsonb)
   FROM (
     SELECT a.e, a.o
     FROM jsonb_array_elements(jsonb_build_array(jsonb_build_object('t', p_msg, 'c', coalesce(p_cls,'n'))) || coalesce(CASE WHEN jsonb_typeof(p_snap->'log')='array' THEN p_snap->'log' ELSE '[]'::jsonb END, '[]'::jsonb)) WITH ORDINALITY AS a(e, o)
     ORDER BY a.o
     LIMIT 40
   ) t
 ), true)
$function$;

CREATE OR REPLACE FUNCTION public.bs_gen_encounter(p_snap jsonb, p_src text, p_wx integer, p_pinned boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$ DECLARE v_salt text := coalesce(p_snap->>'salt', '0'); v_bf jsonb := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes')='array' THEN p_snap->'heroes' ELSE '[]'::jsonb END); v_a bigint; v_r double precision; v_kind text := NULL; v_ev text; v_wx int := GREATEST(0, LEAST(3, coalesce(p_wx, 0))); v_n int := 1; v_detect double precision; v_bounty double precision; v_boost int; v_navyrisk double precision; v_fit int; v_loss int; v_rep double precision; v_T int; v_rt int; v_wt int; v_raw int; v_pa double precision; v_roster jsonb; v_shipf double precision; v_morale double precision; v_man double precision; v_ti jsonb; v_mk jsonb; v_wpool text[]; BEGIN IF p_src = 'navyfoe' THEN v_kind := '海军巡逻'; v_a := bs_seed_for('navyfoe|' || v_salt); ELSE v_a := bs_rng_next(bs_seed_for('voyage|' || v_salt)); v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a); v_wpool := CASE v_wx WHEN 0 THEN ARRAY['商队','漂流物'] WHEN 1 THEN ARRAY['迷航','漂流物'] WHEN 2 THEN ARRAY['海军','劫掠'] ELSE ARRAY['船损','迷航'] END; v_ev := v_wpool[floor(v_r * 2)::int + 1]; IF v_ev = '商队' THEN v_a := bs_rng_next(v_a); END IF; v_n := CASE WHEN jsonb_typeof(p_snap->'lobby') = 'object' AND jsonb_typeof(p_snap->'lobby'->'members') = 'array' THEN GREATEST(1, jsonb_array_length(p_snap->'lobby'->'members')) ELSE 1 END; v_detect := 0.35 + 0.08 * (v_n - 1); v_bounty := GREATEST(0, coalesce(bs_num(p_snap->>'bounty'), 0)); v_boost := CASE WHEN v_bounty >= 120 THEN 3 WHEN v_bounty >= 80 THEN 2 ELSE 1 END; v_navyrisk := LEAST(0.85, (0.35 * (1 - 0.12 * (v_n - 1))) * (1 + 0.006 * v_bounty)); v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a); IF v_r < LEAST(0.95, v_navyrisk * v_boost) THEN v_kind := '海军巡逻'; ELSE v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a); IF v_r < v_detect THEN v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a); v_kind := (ARRAY['敌船','商队','劫掠'])[floor(v_r * 3)::int + 1]; ELSE RETURN jsonb_build_object('enc', NULL); END IF; END IF; END IF; v_rep := GREATEST(0, coalesce(bs_num(p_snap->>'rep'), 0)); v_bounty := GREATEST(0, coalesce(bs_num(p_snap->>'bounty'), 0)); v_loss := coalesce((p_snap->>'lossStreak')::int, 0); v_rt := floor(v_rep / 40.0)::int; v_wt := floor(v_bounty / 25.0)::int; v_raw := CASE WHEN v_kind = '海军巡逻' THEN floor(v_rt * 0.4)::int + v_wt ELSE v_rt + floor(v_wt * 0.4)::int END; v_T := GREATEST(0, LEAST(6, v_raw - CASE WHEN v_loss >= 2 THEN 1 ELSE 0 END)); SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((v_bf->>'power')::double precision, 0))), '[]'::jsonb) INTO v_roster FROM jsonb_array_elements(coalesce(p_snap->'crew','[]'::jsonb)) u; v_fit := bs_fit_count(v_roster); v_shipf := bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision, (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision); v_morale := coalesce(bs_num(p_snap->>'morale'), 50) + coalesce((v_bf->>'morale')::double precision, 0); v_man := (p_snap->'ship'->>'speed')::double precision * 0.6 + coalesce((v_bf->>'maneuver')::double precision, 0); v_pa := bs_combat_power(v_roster, v_fit, v_shipf, v_morale, v_man, 0, 'A'); v_ti := bs_foe_tier(v_fit, v_loss, v_kind, v_T, v_a); v_a := (v_ti->>'a')::bigint; v_mk := bs_make_enemy(p_snap, v_a, v_kind = '海军巡逻', v_T, v_pa, (v_ti->>'mult')::double precision, '{}'::jsonb); RETURN jsonb_build_object('enc', jsonb_build_object('kind', v_kind, 'T', v_T, 'tier', v_ti->>'key', 'tierMult', (v_ti->>'mult')::double precision, 'tierLabel', v_ti->>'label', 'easyOut', v_loss >= 3, 'espeed', CASE WHEN v_kind = '海军巡逻' THEN 6.0 WHEN v_kind = '劫掠' THEN 5.8 ELSE 4.5 END, 'left', 30000, 'at', (extract(epoch FROM now()) * 1000)::bigint, 'pinned', coalesce(p_pinned, false), 'enemy', v_mk->'enemy')); END $function$;

CREATE OR REPLACE FUNCTION public.bs_encounter(p_token text, p_rev bigint, p_snap jsonb, p_src text, p_wx integer, p_pinned boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE a bs_accounts%ROWTYPE; v_day text; v_today date; v_mkt jsonb; v_snap jsonb; v_gen jsonb; v_enc jsonb; v_cols jsonb; v_newrev bigint; v_hasenc boolean; v_kind text; BEGIN SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token,''),'UTF8')),'hex') AND token_until > now() FOR UPDATE; IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF; IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF; IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF; v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); IF p_rev IS DISTINCT FROM a.rev THEN RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END); END IF; v_snap := (p_snap - '__gc') || jsonb_build_object('friends','[]'::jsonb,'demoMode',false,'market',v_mkt,'mktDay',v_day,'lastReport','null'::jsonb); v_gen := bs_gen_encounter(v_snap, coalesce(p_src,'arrive'), coalesce(p_wx, 0), coalesce(p_pinned, false)); v_enc := v_gen->'enc'; v_hasenc := v_enc IS NOT NULL AND jsonb_typeof(v_enc) = 'object'; IF v_hasenc THEN v_kind := v_enc->>'kind'; v_snap := jsonb_set(v_snap, '{encounter}', v_enc, true); v_snap := jsonb_set(v_snap, '{encounterKind}', to_jsonb(v_kind), true); v_snap := jsonb_set(v_snap, '{page}', to_jsonb('battle'::text), true); END IF; v_cols := bs_cols(v_snap); UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1, gold = (v_cols->>'gold')::bigint, rep = (v_cols->>'rep')::int, bounty = (v_cols->>'bounty')::int, crew = (v_cols->>'crew')::int, port = v_cols->>'port', state_code = v_cols->>'sc', power = (v_cols->>'power')::int, captain_tier = (v_cols->>'tier')::int, garrison_port = v_cols->>'gp', hurt_until = CASE WHEN v_cols->>'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols->>'hurt_ms')::bigint / 1000.0) END, mkt = v_mkt, mkt_day = v_today, enc = CASE WHEN v_hasenc THEN v_enc ELSE NULL END, enc_id = CASE WHEN v_hasenc THEN ('e' || (a.enc_seq + 1)::text) ELSE NULL END, enc_at = CASE WHEN v_hasenc THEN now() ELSE NULL END, enc_seq = a.enc_seq + 1, updated_at = now(), last_seen_at = now() WHERE name = a.name RETURNING rev INTO v_newrev; RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'enc', v_enc, 'day', v_day, 'mkt', v_mkt); END $function$;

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

 /* 我方：单船（云端船队只有本船）；buff = 英雄战力加成 */
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((bf->>'power')::double precision, 0))), '[]'::jsonb)
   INTO v_roster FROM jsonb_array_elements(coalesce(snap->'crew', '[]'::jsonb)) u;
 v_fit := bs_fit_count(v_roster);
 v_shipf := bs_ship_factor((snap->'ship'->>'dur')::double precision, (snap->'ship'->>'maxdur')::double precision,
   (snap->'ship'->>'cannon')::double precision, (snap->'ship'->>'armor')::double precision);
 v_morale := coalesce(bs_num(snap->>'morale'), 50) + coalesce((bf->>'morale')::double precision, 0);
 v_man := (snap->'ship'->>'speed')::double precision * 0.6 + coalesce((bf->>'maneuver')::double precision, 0);
 v_morale2 := CASE WHEN v_pinned THEN LEAST(100, coalesce((enemy->>'morale')::double precision, 50) + 6)
                   ELSE coalesce((enemy->>'morale')::double precision, 50) END;
 v_seed := bs_seed_for('sim|' || v_salt);
 v_rep := bs_resolve_battle(v_roster, v_fit::double precision, v_shipf, v_morale, v_man,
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
 v_stats := jsonb_set(v_stats, '{loot}', to_jsonb(coalesce(bs_num(v_stats->>'loot'), 0) + v_loot), true);
 v_stats := jsonb_set(v_stats, '{maxLoot}', to_jsonb(GREATEST(coalesce(bs_num(v_stats->>'maxLoot'), 0), v_loot)), true);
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
  snap := bs_logadd(snap, '战斗 ' || v_kind_r || ' · ' || v_ticks || ' tick · 战利品 ' || (v_rep->>'loot') || ' 金', 'g');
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

CREATE OR REPLACE FUNCTION public.bs_market(p_token text, p_port text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE a bs_accounts%ROWTYPE; v_day text; v_today date; v_mkt jsonb; v_port text; v_snap jsonb; v_heroes jsonb; BEGIN SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token,''),'UTF8')),'hex') AND token_until > now(); IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF; v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); v_port := CASE WHEN p_port IN ('黑帆港','渔村港','皇家港','东方商港') THEN p_port WHEN a.snap->>'port' IN ('黑帆港','渔村港','皇家港','东方商港') THEN a.snap->>'port' ELSE '黑帆港' END; v_heroes := CASE WHEN jsonb_typeof(a.snap->'heroes') = 'array' THEN a.snap->'heroes' ELSE '[]'::jsonb END; v_snap := CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END; IF a.mkt IS DISTINCT FROM v_mkt OR a.mkt_day IS DISTINCT FROM v_today THEN UPDATE bs_accounts SET mkt = v_mkt, mkt_day = v_today, snap = coalesce(v_snap, snap), last_seen_at = now() WHERE name = a.name; END IF; RETURN jsonb_build_object('ok', true, 'rev', a.rev, 'day', v_day, 'port', v_port, 'mkt', v_mkt, 'quotes', bs_quotes(v_mkt, v_port, v_day, v_heroes)); END $function$;

CREATE OR REPLACE FUNCTION public.bs_trade(p_token text, p_good text, p_side text, p_rev bigint, p_snap jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE a bs_accounts%ROWTYPE; v_day text; v_today date; v_snap jsonb; v_mkt jsonb; v_port text; v_heroes jsonb; v_bf jsonb; v_q int; v_mult double precision; v_quote double precision; v_price double precision; v_gold bigint; v_hold double precision := 0; v_cap double precision; v_have double precision; v_qnew int; v_sell double precision; v_buy double precision; v_newrev bigint; v_log text; v_pct double precision; v_g text; v_cargo jsonb; v_tmp jsonb; v_rep int; v_bounty int; v_sc text; BEGIN SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token,''),'UTF8')),'hex') AND token_until > now() FOR UPDATE; IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF; IF p_side NOT IN ('buy','sell') THEN RETURN jsonb_build_object('ok', false, 'msg', '交易方式无效'); END IF; IF p_good IS NULL OR p_good NOT IN ('木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器') THEN RETURN jsonb_build_object('ok', false, 'msg', '没有这种货物'); END IF; v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF; IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF; IF p_rev IS DISTINCT FROM a.rev THEN RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END); END IF; v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day); IF COALESCE(jsonb_typeof(v_snap->'jail'),'null') <> 'null' OR COALESCE(jsonb_typeof(v_snap->'voyage'),'null') <> 'null' OR COALESCE(jsonb_typeof(v_snap->'encounter'),'null') <> 'null' THEN RETURN jsonb_build_object('ok', false, 'msg', '只有在港时才能进行此操作'); END IF; v_port := CASE WHEN v_snap->>'port' IN ('黑帆港','渔村港','皇家港','东方商港') THEN v_snap->>'port' ELSE '黑帆港' END; v_heroes := CASE WHEN jsonb_typeof(v_snap->'heroes') = 'array' THEN v_snap->'heroes' ELSE '[]'::jsonb END; v_bf := bs_hero_buffs(v_heroes); v_q := bs_mkt_lvl(v_mkt, v_port, p_good); v_mult := bs_mkt_mult(v_q, p_good, v_port); v_quote := GREATEST(1, bs_jsround(bs_price_at(p_good, v_port, v_day) * v_mult)); v_buy := GREATEST(1, ceil(v_quote * 1.10 * (1 - COALESCE((v_bf->>'price')::double precision, 0)))); v_sell := GREATEST(1, floor(v_quote * 0.90 * (1 + COALESCE((v_bf->>'loot')::double precision, 0)))); v_gold := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap->>'gold'))))::bigint; v_cargo := CASE WHEN jsonb_typeof(v_snap->'cargo') = 'object' THEN v_snap->'cargo' ELSE '{}'::jsonb END; v_cap := CASE WHEN jsonb_typeof(v_snap->'ship') = 'object' THEN bs_num(v_snap->'ship'->>'hold') ELSE 0 END; IF p_side = 'buy' THEN FOR v_g, v_tmp IN SELECT key, value FROM jsonb_each(v_cargo) LOOP IF jsonb_typeof(v_tmp) = 'number' THEN v_hold := v_hold + (v_tmp #>> '{}')::double precision; END IF; END LOOP; IF v_hold >= v_cap THEN RETURN jsonb_build_object('ok', false, 'msg', '货舱已满'); END IF; IF v_gold < v_buy THEN RETURN jsonb_build_object('ok', false, 'msg', '金币不足'); END IF; v_price := v_buy; v_gold := v_gold - v_buy::bigint; v_have := COALESCE(CASE WHEN jsonb_typeof(v_cargo->p_good) = 'number' THEN (v_cargo->>p_good)::double precision ELSE 0 END, 0); v_cargo := jsonb_set(v_cargo, ARRAY[p_good], to_jsonb((v_have + 1)::bigint), true); v_qnew := GREATEST(-50, LEAST(50, v_q + 1)); ELSE v_have := COALESCE(CASE WHEN jsonb_typeof(v_cargo->p_good) = 'number' THEN (v_cargo->>p_good)::double precision ELSE 0 END, 0); IF v_have < 1 THEN RETURN jsonb_build_object('ok', false, 'msg', '没有存货'); END IF; v_price := bs_jsround(v_sell * 1.0); v_gold := LEAST(999999999, v_gold + v_price::bigint); v_cargo := jsonb_set(v_cargo, ARRAY[p_good], to_jsonb((v_have - 1)::bigint), true); v_qnew := GREATEST(-50, LEAST(50, v_q - 1)); END IF; v_mkt := jsonb_set(v_mkt, ARRAY[v_port, p_good], to_jsonb(v_qnew), true); v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(v_gold)); v_snap := jsonb_set(v_snap, '{cargo}', v_cargo); v_pct := bs_jsround((bs_mkt_mult(v_qnew, p_good, v_port) - 1) * 100); v_log := (CASE WHEN p_side = 'buy' THEN '买入 ' ELSE '卖出 ' END) || p_good || (CASE WHEN p_side = 'buy' THEN ' −' ELSE ' +' END) || v_price::bigint || ' 金 · ' || v_port || ' 行情 ' || v_pct::int || '%'; v_rep := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap->>'rep'))))::int; v_bounty := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap->>'bounty'))))::int; v_sc := CASE WHEN COALESCE(jsonb_typeof(v_snap->'jail'),'null') <> 'null' THEN 'jail' WHEN COALESCE(jsonb_typeof(v_snap->'voyage'),'null') <> 'null' OR COALESCE(jsonb_typeof(v_snap->'gate'),'null') <> 'null' THEN 'voyage' ELSE 'port' END; UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1, gold = v_gold, rep = v_rep, bounty = v_bounty, crew = CASE WHEN jsonb_typeof(v_snap->'crew') = 'array' THEN GREATEST(1, LEAST(9999, jsonb_array_length(v_snap->'crew'))) ELSE 1 END, port = CASE WHEN v_snap->>'port' IN ('黑帆港','渔村港','皇家港','东方商港') THEN v_snap->>'port' ELSE NULL END, state_code = v_sc, mkt = v_mkt, mkt_day = v_today, updated_at = now(), last_seen_at = now() WHERE name = a.name RETURNING rev INTO v_newrev; RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'gold', v_gold, 'price', v_price::bigint, 'q', v_qnew, 'pct', v_pct::int, 'day', v_day, 'port', v_port, 'mkt', v_mkt, 'side', p_side, 'good', p_good, 'log', v_log, 'quotes', bs_quotes(v_mkt, v_port, v_day, v_heroes)); END $function$;

CREATE OR REPLACE FUNCTION public.bs_save(p_token text, p_snap jsonb, p_rev bigint, p_pub jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE a bs_accounts%ROWTYPE; v_snap jsonb; v_gold bigint; v_rep int; v_bounty int; v_crew int; v_port text; v_sc text; v_power int; v_tier int; v_gp text; v_hurt timestamptz; v_newrev bigint; v_req_k text; v_req_c int; v_ck text; v_hasg boolean; v_newk text; v_newfrom timestamptz; v_newdone int; v_newcred timestamptz; v_cred int := 0; v_cg bigint := 0; v_cw int := 0; v_allowed int; v_gap double precision; v_maxinc int; v_claim int; v_kk text; v_kg text; i int; cj jsonb; v_day text; v_today date; v_mkt jsonb; v_conf jsonb; v_hasenc boolean; BEGIN SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE; IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF; v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF; IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF; IF p_rev IS DISTINCT FROM a.rev THEN v_conf := CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END; RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', v_conf); END IF; v_req_k := NULLIF(p_snap->'__gc'->>'k', ''); v_req_c := CASE WHEN coalesce(p_snap->'__gc'->>'c', '') ~ '^[0-9]{1,9}$' THEN LEAST(100000000, (p_snap->'__gc'->>'c')::int) ELSE 0 END; v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day); v_gold := GREATEST(0, LEAST(999999999, round(bs_num(v_snap->>'gold'))::bigint)); v_rep := GREATEST(0, LEAST(999999999, round(bs_num(v_snap->>'rep'))::bigint))::int; v_bounty := GREATEST(0, LEAST(999999999, round(bs_num(v_snap->>'bounty'))::bigint))::int; v_crew := CASE WHEN jsonb_typeof(v_snap->'crew') = 'array' THEN GREATEST(1, LEAST(9999, jsonb_array_length(v_snap->'crew'))) ELSE 1 END; v_port := CASE WHEN v_snap->>'port' IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_snap->>'port' ELSE NULL END; v_sc := CASE WHEN coalesce(p_pub->>'state', '') IN ('port', 'sail', 'jail', 'battle', 'voyage') THEN p_pub->>'state' ELSE 'port' END; v_power := GREATEST(0, LEAST(99999999, round(bs_num(coalesce(p_pub->>'power', '0')))::bigint))::int; v_tier := bs_captier(v_snap); v_gp := CASE WHEN v_sc = 'port' AND v_snap->'garrison'->>'port' IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_snap->'garrison'->>'port' ELSE NULL END; v_hurt := NULL; IF bs_caphurt(v_snap) THEN SELECT to_timestamp((bs_num(u->>'hurtAt')::bigint + 180000) / 1000.0) INTO v_hurt FROM jsonb_array_elements(v_snap->'crew') u WHERE coalesce(u->>'captain', '') = 'true' LIMIT 1; END IF; v_hasg := v_gp IS NOT NULL; IF v_hasg THEN v_ck := v_gp || '#' || coalesce(NULLIF(regexp_replace(coalesce(v_snap->'garrison'->>'gid', '0'), '[^0-9]', '', 'g'), ''), '0'); IF p_snap->'__gc' IS NULL THEN v_req_c := CASE WHEN coalesce(v_snap->'garrison'->>'cycles', '') ~ '^[0-9]{1,9}$' THEN (v_snap->'garrison'->>'cycles')::int ELSE 0 END; END IF; END IF; v_newk := NULL; v_newfrom := NULL; v_newdone := 0; v_newcred := NULL; IF v_hasg THEN IF a.g_key IS NOT NULL AND a.g_key = v_ck AND a.g_from IS NOT NULL THEN v_allowed := floor(extract(epoch FROM (now() - a.g_from)) / 300.0)::int; v_gap := extract(epoch FROM (now() - coalesce(a.g_cred_at, a.g_from))); v_maxinc := CASE WHEN v_gap > 1200 THEN 12 ELSE floor(v_gap / 300.0)::int + 1 END; v_claim := LEAST(v_req_c, v_allowed, a.g_done + v_maxinc); v_cred := GREATEST(0, v_claim - a.g_done); v_newk := a.g_key; v_newfrom := a.g_from; v_newdone := a.g_done + v_cred; v_newcred := now(); ELSE v_newk := v_ck; v_newfrom := now(); v_newdone := 0; v_newcred := now(); END IF; ELSE IF a.g_key IS NOT NULL AND v_req_k IS NOT NULL AND a.g_key = v_req_k AND a.g_from IS NOT NULL THEN v_allowed := floor(extract(epoch FROM (now() - a.g_from)) / 300.0)::int; v_gap := extract(epoch FROM (now() - coalesce(a.g_cred_at, a.g_from))); v_maxinc := CASE WHEN v_gap > 1200 THEN 12 ELSE floor(v_gap / 300.0)::int + 1 END; v_claim := LEAST(v_req_c, v_allowed, a.g_done + v_maxinc); v_cred := GREATEST(0, v_claim - a.g_done); v_newdone := 0; END IF; END IF; IF v_cred > 0 THEN v_kk := split_part(a.g_key, '#', 1); v_kg := split_part(a.g_key, '#', 2); FOR i IN 0..(v_cred - 1) LOOP cj := bs_garr_cycle(v_kk, v_kg, a.g_done + i); v_cg := v_cg + coalesce((cj->>'toll')::bigint, 0); v_cw := v_cw + coalesce((cj->>'wanted')::int, 0); END LOOP; v_gold := LEAST(999999999, v_gold + v_cg); v_bounty := LEAST(999999999, v_bounty + v_cw); v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(v_gold)); v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(v_bounty)); IF v_hasg AND jsonb_typeof(v_snap->'garrison') = 'object' THEN v_snap := jsonb_set(v_snap, '{garrison,tolls}', to_jsonb(coalesce((v_snap->'garrison'->>'tolls')::int, 0) + v_cred)); v_snap := jsonb_set(v_snap, '{garrison,tollGold}', to_jsonb(coalesce((v_snap->'garrison'->>'tollGold')::int, 0) + v_cg::int)); v_snap := jsonb_set(v_snap, '{garrison,wanted}', to_jsonb(coalesce((v_snap->'garrison'->>'wanted')::int, 0) + v_cw)); END IF; END IF; v_hasenc := NOT (v_snap->'encounter' IS NULL OR jsonb_typeof(v_snap->'encounter') = 'null'); UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1, rep = v_rep, bounty = v_bounty, gold = v_gold, crew = v_crew, port = v_port, state_code = v_sc, power = v_power, captain_tier = v_tier, garrison_port = v_gp, hurt_until = v_hurt, g_key = v_newk, g_from = v_newfrom, g_done = v_newdone, g_cred_at = v_newcred, mkt = v_mkt, mkt_day = v_today, enc = CASE WHEN v_hasenc THEN a.enc ELSE NULL END, enc_id = CASE WHEN v_hasenc THEN a.enc_id ELSE NULL END, updated_at = now(), last_seen_at = now() WHERE name = a.name RETURNING rev INTO v_newrev; RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'gc', jsonb_build_object('cycles', v_cred, 'gold', v_cg, 'wanted', v_cw), 'gd', v_newdone, 'gk', v_newk, 'mkt', v_mkt, 'day', v_day); END $function$;

CREATE OR REPLACE FUNCTION public.bs_pull(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE a bs_accounts%ROWTYPE; v_day text; v_today date; v_mkt jsonb; v_snap jsonb; BEGIN SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now(); IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF; v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); v_snap := CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END; IF a.mkt IS DISTINCT FROM v_mkt OR a.mkt_day IS DISTINCT FROM v_today THEN UPDATE bs_accounts SET mkt = v_mkt, mkt_day = v_today, snap = coalesce(v_snap, snap), last_seen_at = now() WHERE name = a.name; ELSE UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name; END IF; RETURN jsonb_build_object('ok', true, 'name', a.name, 'rev', a.rev, 'snap', v_snap, 'day', v_day, 'mkt', v_mkt); END $function$;

CREATE OR REPLACE FUNCTION public.bs_login(p_name text, p_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE v_name text := btrim(coalesce(p_name, '')); a bs_accounts%ROWTYPE; v_tok text; v_day text; v_today date; v_mkt jsonb; v_snap jsonb; BEGIN IF p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' THEN RETURN jsonb_build_object('ok', false, 'msg', '船长名或口令不符'); END IF; SELECT * INTO a FROM bs_accounts WHERE name = v_name FOR UPDATE; IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '船长名或口令不符'); END IF; IF a.fail_n >= 8 AND a.fail_at IS NOT NULL AND a.fail_at > now() - interval '10 minutes' THEN RETURN jsonb_build_object('ok', false, 'msg', '尝试过于频繁，请 10 分钟后再试'); END IF; IF bs_hash(p_hash, a.s_salt) <> a.pass_hash THEN UPDATE bs_accounts SET fail_n = CASE WHEN fail_at IS NOT NULL AND fail_at > now() - interval '10 minutes' THEN fail_n + 1 ELSE 1 END, fail_at = now() WHERE name = v_name; RETURN jsonb_build_object('ok', false, 'msg', '船长名或口令不符'); END IF; v_tok := bs_newtoken(); v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); v_snap := CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END; UPDATE bs_accounts SET token_hash = encode(sha256(convert_to(v_tok, 'UTF8')), 'hex'), token_until = now() + interval '14 days', fail_n = 0, fail_at = NULL, last_seen_at = now(), mkt = v_mkt, mkt_day = v_today, snap = coalesce(v_snap, snap) WHERE name = v_name; RETURN jsonb_build_object('ok', true, 'name', a.name, 'token', v_tok, 'rev', a.rev, 'snap', v_snap, 'day', v_day, 'mkt', v_mkt); END $function$;

CREATE OR REPLACE FUNCTION public.bs_resume(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ DECLARE a bs_accounts%ROWTYPE; v_day text; v_today date; v_mkt jsonb; v_snap jsonb; BEGIN SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE; IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF; v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today); v_snap := CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END; UPDATE bs_accounts SET last_seen_at = now(), token_until = now() + interval '14 days', mkt = v_mkt, mkt_day = v_today, snap = coalesce(v_snap, snap) WHERE name = a.name; RETURN jsonb_build_object('ok', true, 'name', a.name, 'rev', a.rev, 'snap', v_snap, 'day', v_day, 'mkt', v_mkt); END $function$;

-- 辅助函数仅限服务端内部/业务 RPC 调用，不直接对客户端开放
REVOKE ALL ON FUNCTION public.bs_rng_next(p_a bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_rng_val(p_a bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_seed_for(p_salt text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_jsround(p double precision) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_day_cn(p_ts timestamp with time zone) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_tp(p double precision) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_price_base(p_good text, p_port text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_price_at(p_good text, p_port text, p_day text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_mkt_lvl(p_mkt jsonb, p_port text, p_good text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_mkt_mult(p_q integer, p_good text, p_port text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_mkt_impact(p_good text, p_port text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_mkt_roll(p_mkt jsonb, p_from date, p_to date) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_quotes(p_mkt jsonb, p_port text, p_day text, p_heroes jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_tier_strong_mult(p_t integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_tier_label(p_key text, p_kind text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_hero_buffs(p_heroes jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_unit_power(p_tier integer, p_branch text, p_buff double precision, p_sea integer, p_tag text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_ship_factor(p_dur double precision, p_maxdur double precision, p_cannon double precision, p_armor double precision) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_combat_power(p_roster jsonb, p_eff double precision, p_shipf double precision, p_morale double precision, p_man double precision, p_sea integer, p_tag text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_fit_count(p_roster jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_fit_pick(p_roster jsonb, p_a bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_avg_tier(p_roster jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_foe_tier(p_fit integer, p_loss integer, p_kind text, p_t integer, p_a bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_enemy_tiers(p_crew jsonb, p_mt integer, p_tt integer, p_k integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_make_enemy(p_snap jsonb, p_a bigint, p_navy boolean, p_t integer, p_pa double precision, p_mult double precision, p_opt jsonb DEFAULT '{}'::jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_mb_pass(p_roster jsonb, p_fit0 integer, p_a bigint, p_lo double precision, p_hi double precision, p_now bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_resolve_battle(p_a jsonb, p_a_eff double precision, p_a_shipf double precision, p_a_morale double precision, p_a_man double precision, p_b jsonb, p_b_eff double precision, p_b_shipf double precision, p_b_morale double precision, p_b_man double precision, p_sea integer, p_seed bigint, p_now bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_plunder(p_kind text, p_seed text, p_outcome text, p_port text, p_day text, p_mkt jsonb, p_heroes jsonb, p_cargo jsonb, p_hold double precision) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_cols(p_snap jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_logadd(p_snap jsonb, p_msg text, p_cls text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_gen_encounter(p_snap jsonb, p_src text, p_wx integer, p_pinned boolean) FROM PUBLIC, anon, authenticated;

-- 业务 RPC 对客户端开放
GRANT EXECUTE ON FUNCTION public.bs_market(p_token text, p_port text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_trade(p_token text, p_good text, p_side text, p_rev bigint, p_snap jsonb) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_encounter(p_token text, p_rev bigint, p_snap jsonb, p_src text, p_wx integer, p_pinned boolean) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_fight(p_token text, p_rev bigint) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_save(p_token text, p_snap jsonb, p_rev bigint, p_pub jsonb) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_pull(p_token text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_login(p_name text, p_hash text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_resume(p_token text) TO anon, authenticated;
