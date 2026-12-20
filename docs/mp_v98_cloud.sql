-- V98 云库升级脚本（做完不上线：不在生产库执行；需在事务/回滚验证通过后再另行上线）。
-- 规则：
--   1) 敌兵混编参考表 + 绝对档 0–36：E(t) = P_ref(t) × 1.06 × 成长 × 顶段(33–36 ×0.85^…→36档0.85)；三档倍率 0.935 / 1.00 / 1.05
--      bs_gen_encounter 改为 V98 流程（sanction 抢掠舰 / 海军巡逻 / 敌船商队劫掠），bs_make_enemy 改为「同档参考混编 + buff 缩放到 E(T)×倍率」。
--   2) 制裁舰镜像：复制己方当前出征编制（含并队 merged 编制，经 __tm 传入），按 0.90 / 1.05 / 1.12 缩放全队 buff；
--      名望超 36 档（声望 ≥1480）出现率 20%+10%×超档层数封顶 60%；悬赏 ≥570 缉盗舰换镜像制裁版。
--   3) 战败罚则全路径（bs_fight / bs_vevent / bs_skirmish / 组队并战共用）：名望 −10%（至少 5）、被抢 15% 金币封顶 300、
--      被夺 25% 货、坐牢再 −10% 名望；被海军 / 猎人 / 缉盗舰押走（__noGold）只走赎金不重复抢金。
--   4) 洗白：坐牢 / 投降 / 被玩家押走，按当前悬赏 20%–25% 随机（封 25–80 点）：bs_v98_wanted_clear。bs_fight / bs_vevent / bs_dispo 全部走它。
--   5) 押人给赏：bs_dispo 押去地牢时对方悬赏 ≥80 → 领 40+悬赏×4 封顶 500 金、名望 +5、本次不加通缉；<80 维持通缉 +8。
--   6) 通缉榜：bs_world 的 bounty 列表改 WHERE bounty ≥ 80 ORDER BY bounty DESC LIMIT 50（酒馆与风云榜共用）。
--   7) 黑吃黑不限次：bs_raid 取消「同一目标每日一次」（送大牢随之不限次；每次押走洗白 20%–25%，悬赏降到 80 以下即无赏金，自然收敛）。
-- 用法：先在事务里执行本文件（或在测试号克隆上验证）后 ROLLBACK；确认无误再正式上线。
-- 已包含 bs_encounter 新版（s20：先 bs_team_merge → __tm 传给 bs_gen_encounter）；正式上线只需整份执行本文件，无需再补补丁。
-- 校验（V98 修复轮）：bs_v98_wanted_clear + 本文件 patch 正文（补丁尾段，逐字一致）合成 30,525 B DO 块（原文 md5 85b7336b…；base64 40,700 字 md5 c209d0b9…），经暂存表 bs_v98_stage 分片（≤1200 字/块，逐块 md5 对齐）重组 → EXECUTE → 锚点 + post-check + wanted_clear 边界 + bs_v98_rep_loss 已删 + bs_dispo 守卫（无 raid / 败场 raid / 胜场 raid / 重复处置）+ lossStreak / pen / v_enc json 表达式全部通过，末尾 RAISE EXCEPTION 'V98FIX_COMPILE_AND_GUARD_OK' 回滚；复查线上函数未变（bs_fight 仍含 0.12 * v_T、bs_vevent 仍含 v_enc_gen ->、bs_dispo 无 v_raid_at、无 bs_v98_wanted_clear / bs_v98_rep_loss），24 账号 / 3 队 / 327 事件未变，暂存表已删。
-- 校验（2026-12-20 追加 · 押人赏金封顶 500 + 黑吃黑/送牢不限次）：内联本文件的新 bs_v98_wanted_clear / bs_v98_jail_reward / bs_dispo + 文件尾 bs_raid 补丁段（从线上 pg_get_functiondef 锚点删除「同一目标每日一次」）合成 13,788 B DO 块（base64 19,284 字 md5 85c7315b…），经暂存表 bs_v98_stage 分片（≤1200 字/块，逐块 md5 对齐）重组 → EXECUTE → 行为断言：赏金 79→0 / 80→360 / 114→496 / 115 起封 500；线上 bs_raid 去限次后同目标同日 2 胜 1 负再 1 胜全部成功（ledger 同对 4 条）；送牢 3 次赏金 500 / 500 / 0（悬赏降到 20 时无赏金且自己通缉 +8）；同场重复处置被拦截 → 末尾 RAISE EXCEPTION 'V98FIX2_OK_ROLLBACK' 回滚。复查线上 bs_raid 仍含每日守卫、bs_dispo 仍无 LEAST(500)/无 v_raid_at、无 zz98 测试号，24 账号 / 3 队 / 327 事件未变，暂存表已删。
-- 注：bs_fight / bs_vevent / bs_raid 为线上最新版本上的锚点替换（保持其余逻辑不变），其余函数为完整定义。


/* ===== V98 新辅助函数：绝对档模型 / 制裁镜像 / 战败罚则 ===== */
CREATE OR REPLACE FUNCTION public.bs_v98_recipe(p_t integer)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 t int := GREATEST(0, LEAST(36, coalesce(p_t,0)));
 ship text; cap0 int; heroes int; cannon double precision; armor double precision; speed double precision;
 dist jsonb; k int; cap int; n int; heads int; hT int; buff double precision; morale double precision; man double precision; shipF double precision;
BEGIN
 IF t <= 5 THEN ship := 'sloop'; cap0 := 12; heroes := 1; cannon := 18; armor := 12; speed := 7;
 ELSIF t <= 9 THEN ship := 'brig'; cap0 := 20; heroes := 2; cannon := 30; armor := 20; speed := 7.2;
 ELSIF t <= 15 THEN ship := 'frigate'; cap0 := 30; heroes := 3; cannon := 46; armor := 30; speed := 7.4;
 ELSE ship := 'galleon'; cap0 := 44; heroes := 4; cannon := 66; armor := 42; speed := 7.6;
 END IF;
 IF t <= 5 THEN dist := '{"1":1}'::jsonb; k := 1;
 ELSIF t <= 9 THEN dist := '{"1":0.5,"2":0.5}'::jsonb; k := 2;
 ELSIF t <= 12 THEN dist := '{"1":0.4,"2":0.25,"3":0.35}'::jsonb; k := 3;
 ELSIF t <= 16 THEN dist := '{"1":0.34,"2":0.2,"3":0.22,"4":0.24}'::jsonb; k := 4;
 ELSIF t <= 19 THEN dist := '{"1":0.3,"2":0.15,"3":0.16,"4":0.2,"5":0.19}'::jsonb; k := 5;
 ELSIF t <= 26 THEN dist := '{"1":0.24,"2":0.12,"3":0.16,"4":0.22,"5":0.26}'::jsonb; k := 5;
 ELSIF t <= 27 THEN dist := '{"1":0.15,"2":0.1,"3":0.15,"4":0.25,"5":0.35}'::jsonb; k := 5;
 ELSIF t <= 30 THEN dist := '{"1":0.1,"2":0.07,"3":0.13,"4":0.25,"5":0.45}'::jsonb; k := 5;
 ELSIF t <= 33 THEN dist := '{"1":0.06,"2":0.05,"3":0.09,"4":0.22,"5":0.58}'::jsonb; k := 5;
 ELSE dist := '{"1":0.04,"2":0.03,"3":0.06,"4":0.17,"5":0.7}'::jsonb; k := 5;
 END IF;
 cap := cap0 + LEAST(6, floor(t / 2.0)::int);
 n := GREATEST(2, LEAST(cap, round(cap * GREATEST(0.25, LEAST(0.92, 0.25 + 0.06 * t)))::int));
 heads := 1 + LEAST(heroes, floor(t / 3.0)::int);
 hT := GREATEST(1, LEAST(6, 1 + floor(t / 4.0)::int));
 buff := CASE WHEN t >= 3 THEN 0.12 ELSE 0 END;
 morale := LEAST(100, 76 + CASE WHEN t >= 9 THEN 6 ELSE 0 END + CASE WHEN t >= 20 THEN 2 ELSE 0 END);
 man := speed * 0.6 + CASE WHEN t >= 6 THEN 1.5 ELSE 0 END;
 shipF := CASE WHEN t < 3 THEN 1.15 ELSE 1 + cannon / 100.0 + armor / 200.0 END;
 RETURN jsonb_build_object('t', t, 'ship', ship, 'cap', cap, 'n', n, 'k', k, 'dist', dist, 'heads', heads,
  'hT', hT, 'buff', buff, 'morale', morale, 'man', man, 'shipF', shipF);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_crew(p_t integer)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 r jsonb := bs_v98_recipe(p_t); n int := (r->>'n')::int; k int := (r->>'k')::int; heads int := (r->>'heads')::int;
 hT int := (r->>'hT')::int; dist jsonb := r->'dist'; buff double precision := (r->>'buff')::double precision;
 out jsonb := '[]'::jsonb; hb text[] := ARRAY['炮击','瞭望','登船','帆缆']; br text[] := ARRAY['炮击','帆缆','登船','瞭望'];
 i int; he int; sailors int; tot int := 0; leftn int; q int; idx int := 0; tq int; j int;
 cnt int[] := ARRAY[0,0,0,0,0,0,0];
BEGIN
 he := LEAST(heads, n);
 FOR i IN 0..(he - 1) LOOP
  out := out || jsonb_build_array(jsonb_build_object('id', 'eh' || i, 'shipId', 'enemy', 'branch', hb[(i % 4) + 1],
   'tier', hT, 'alive', true, 'hurt', false, 'hero', true, 'name', '头目', 'buff', buff));
 END LOOP;
 sailors := n - he;
 FOR q IN 1..k LOOP
  cnt[q] := floor(sailors * coalesce((dist->>q::text)::double precision, 0))::int; tot := tot + cnt[q];
 END LOOP;
 leftn := sailors - tot; q := 1;
 WHILE leftn > 0 LOOP
  IF coalesce((dist->>q::text)::double precision, 0) > 0 THEN cnt[q] := cnt[q] + 1; leftn := leftn - 1; END IF;
  q := (q % k) + 1;
 END LOOP;
 FOR tq IN 1..k LOOP
  FOR j IN 1..cnt[tq] LOOP
   out := out || jsonb_build_array(jsonb_build_object('id', 'eu' || idx, 'shipId', 'enemy', 'branch', br[(idx % 4) + 1],
    'tier', tq, 'alive', true, 'hurt', false, 'buff', buff));
   idx := idx + 1;
  END LOOP;
 END LOOP;
 RETURN out;
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_e_at(p_t integer)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 t int := GREATEST(0, LEAST(36, coalesce(p_t, 0)));
 r jsonb := bs_v98_recipe(t); crew jsonb := bs_v98_crew(t); n int;
 pref double precision; g double precision; top double precision;
BEGIN
 n := jsonb_array_length(crew);
 pref := bs_combat_power(crew, n::double precision, (r->>'shipF')::double precision, (r->>'morale')::double precision, (r->>'man')::double precision, 0, 'A');
 g := CASE WHEN t <= 27 THEN 1::double precision ELSE power(2.108::double precision, ((t - 27) / 9.0)::double precision) END;
 top := CASE WHEN t <= 32 THEN 1::double precision ELSE power(0.85::double precision, LEAST(1.0, (t - 32) / 4.0)::double precision) END;
 RETURN pref * 1.06 * g * top;
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_e(p_t double precision)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE t double precision := GREATEST(0, LEAST(36, coalesce(p_t, 0))); a int := floor(t)::int; b int := ceil(t)::int;
BEGIN
 IF a = b THEN RETURN bs_v98_e_at(a); END IF;
 RETURN bs_v98_e_at(a) + (bs_v98_e_at(b) - bs_v98_e_at(a)) * (t - a);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_navy_power(p_b double precision)
RETURNS double precision LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $function$ SELECT 6::double precision * power(1.3::double precision, GREATEST(0::double precision, coalesce(p_b, 0::double precision)) / 25.0 - 1.0) $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_tier_of_power(p double precision)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE lo int := 0; hi int := 36; mid int; e0 double precision; e1 double precision;
BEGIN
 IF p <= bs_v98_e_at(0) THEN RETURN 0; END IF;
 IF p >= bs_v98_e_at(36) THEN RETURN 36; END IF;
 WHILE hi - lo > 1 LOOP
  mid := (lo + hi) / 2;
  IF bs_v98_e_at(mid) < p THEN lo := mid; ELSE hi := mid; END IF;
 END LOOP;
 e0 := bs_v98_e_at(lo); e1 := bs_v98_e_at(hi);
 IF e1 <= e0 THEN RETURN lo; END IF;
 RETURN lo + (p - e0) / (e1 - e0);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_fame_over(p_rep numeric)
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $function$ SELECT GREATEST(0, floor(GREATEST(0, coalesce(p_rep, 0)) / 40.0)::int - 36) $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_sanction_chance(p_rep numeric)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE d int := bs_v98_fame_over(p_rep);
BEGIN
 IF d <= 0 THEN RETURN 0; END IF;
 RETURN LEAST(0.6::double precision, 0.2::double precision + 0.1::double precision * d);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_foe(p_t double precision, p_mult double precision)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 t double precision := GREATEST(0, LEAST(36, coalesce(p_t, 0)));
 tr int := GREATEST(0, LEAST(36, round(t)))::int;
 r jsonb; crew jsonb; n int; pref double precision; target double precision; k double precision; bf double precision;
 out jsonb := '[]'::jsonb; u jsonb;
BEGIN
 r := bs_v98_recipe(tr);
 crew := bs_v98_crew(tr);
 n := jsonb_array_length(crew);
 pref := bs_combat_power(crew, n::double precision, (r->>'shipF')::double precision, (r->>'morale')::double precision, (r->>'man')::double precision, 0, 'A');
 target := bs_v98_e(t) * GREATEST(0.1::double precision, coalesce(p_mult, 1::double precision));
 k := target / GREATEST(1e-6::double precision, pref);
 bf := GREATEST(-0.9::double precision, (1::double precision + (r->>'buff')::double precision) * k - 1::double precision);
 FOR u IN SELECT x FROM jsonb_array_elements(crew) x LOOP
  out := out || jsonb_build_array(jsonb_set(u, '{buff}', to_jsonb(bf), true));
 END LOOP;
 RETURN jsonb_build_object('roster', out, 'eff', n, 'shipF', (r->>'shipF')::double precision,
  'morale', (r->>'morale')::double precision, 'maneuver', (r->>'man')::double precision);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_self_side(p_snap jsonb, p_tm jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE bf jsonb; roster jsonb; fit int; sf double precision; mor double precision; man double precision;
BEGIN
 IF p_tm IS NOT NULL AND jsonb_typeof(p_tm) = 'object' AND coalesce((p_tm->>'team')::boolean, false) THEN
  RETURN jsonb_build_object('roster', coalesce(p_tm->'roster', '[]'::jsonb), 'eff', (p_tm->>'eff')::double precision,
   'shipF', (p_tm->>'shipf')::double precision, 'morale', (p_tm->>'morale')::double precision, 'man', (p_tm->>'man')::double precision);
 END IF;
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes') = 'array' THEN p_snap->'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((bf->>'power')::double precision, 0))), '[]'::jsonb) INTO roster
   FROM jsonb_array_elements(coalesce(p_snap->'crew', '[]'::jsonb)) u;
 fit := bs_fit_count(roster);
 sf := bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision,
   (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision);
 mor := coalesce(bs_num(p_snap->>'morale'), 50) + coalesce((bf->>'morale')::double precision, 0);
 man := coalesce((p_snap->'ship'->>'speed')::double precision, 4) * 0.6 + coalesce((bf->>'maneuver')::double precision, 0);
 RETURN jsonb_build_object('roster', roster, 'eff', fit::double precision, 'shipF', sf, 'morale', mor, 'man', man);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_sanction_foe(p_snap jsonb, p_tm jsonb, p_key text)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE m double precision; side jsonb; roster jsonb := '[]'::jsonb; u jsonb; x jsonb; b double precision;
BEGIN
 m := CASE WHEN p_key = 'weak' THEN 0.90::double precision WHEN p_key = 'strong' THEN 1.12::double precision ELSE 1.05::double precision END;
 side := bs_v98_self_side(p_snap, p_tm);
 FOR u IN SELECT y FROM jsonb_array_elements(coalesce(side->'roster', '[]'::jsonb)) y LOOP
  x := jsonb_set(u, '{shipId}', to_jsonb('enemy'::text), true);
  b := GREATEST(-0.9::double precision, (1::double precision + coalesce((u->>'buff')::double precision, 0::double precision)) * m - 1::double precision);
  x := jsonb_set(x, '{buff}', to_jsonb(b), true);
  roster := roster || jsonb_build_array(x);
 END LOOP;
 RETURN jsonb_build_object('roster', roster, 'eff', (side->>'eff')::double precision, 'shipF', (side->>'shipF')::double precision,
  'morale', (side->>'morale')::double precision, 'maneuver', (side->>'man')::double precision);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_wanted_clear(p_b numeric)
RETURNS integer LANGUAGE plpgsql VOLATILE SET search_path TO 'public'
AS $function$
DECLARE b numeric := GREATEST(0, coalesce(p_b, 0)); rate double precision := 0.20::double precision + random() * 0.05::double precision;
BEGIN
 RETURN LEAST(floor(b)::int, GREATEST(25, LEAST(80, round(b * rate)::int)));
END $function$;

CREATE OR REPLACE FUNCTION public.bs_v98_jail_reward(p_b numeric)
RETURNS bigint LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $function$
 SELECT CASE WHEN GREATEST(0, coalesce(p_b, 0)) < 80 THEN 0 ELSE LEAST(500, 40 + GREATEST(0, coalesce(p_b, 0)) * 4)::bigint END
$function$;

CREATE OR REPLACE FUNCTION public.bs_v98_seize_cargo(p_snap jsonb, p_frac double precision)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 cargo jsonb; out jsonb := '{}'::jsonb; lost int := 0; g text; q numeric; take int;
 v_goods text[] := ARRAY['木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器'];
BEGIN
 cargo := CASE WHEN jsonb_typeof(p_snap->'cargo') = 'object' THEN p_snap->'cargo' ELSE '{}'::jsonb END;
 FOREACH g IN ARRAY v_goods LOOP
  q := CASE WHEN jsonb_typeof(cargo->g) = 'number' THEN GREATEST(0, floor(bs_num(cargo->>g))) ELSE 0 END;
  IF q > 0 THEN
   take := LEAST(q::int, GREATEST(1, round(q * p_frac)::int));
   IF take > 0 THEN
    cargo := jsonb_set(cargo, ARRAY[g], to_jsonb((q - take)::bigint), true);
    out := jsonb_set(out, ARRAY[g], to_jsonb(take), true);
    lost := lost + take;
   END IF;
  END IF;
 END LOOP;
 RETURN jsonb_build_object('snap', jsonb_set(p_snap, '{cargo}', cargo, true), 'lost', lost, 'out', out);
END $function$;


CREATE OR REPLACE FUNCTION public.bs_foe_tier(p_fit integer, p_loss integer, p_kind text, p_t integer, p_a bigint)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 k text := coalesce(p_kind, '');
 w double precision := 35; s double precision := 25;
 v_a bigint; r double precision; mercy boolean; key text; mult double precision; label text;
BEGIN
 /* V98：三档不再随档位浮动概率，按身份给固定权重（平档吃余量）；倍率固定 0.935 / 1.00 / 1.05 */
 IF k IN ('劫掠','pirate','raider','抢掠舰') THEN w := w - 6; s := s + 6;
 ELSIF k IN ('商队','merchant','trader','smuggler') THEN w := w + 8; s := s - 6;
 ELSIF k = 'navyCard' OR k = '缉盗舰' THEN w := w - 10; s := s + 5;
 ELSIF k IN ('海军巡逻','navy') THEN w := w - 6; s := s + 6;
 END IF;
 mercy := coalesce(p_loss, 0) >= 2 OR coalesce(p_fit, 99) <= 3;
 v_a := bs_rng_next(p_a); r := bs_rng_val(v_a) * 100.0;
 key := CASE WHEN mercy THEN (CASE WHEN r < w THEN 'weak' ELSE 'even' END)
             ELSE (CASE WHEN r < w THEN 'weak' WHEN r < 100.0 - s THEN 'even' ELSE 'strong' END) END;
 mult := CASE WHEN key = 'weak' THEN 0.935 WHEN key = 'even' THEN 1.0 ELSE 1.05 END;
 label := bs_tier_label(key, k);
 RETURN jsonb_build_object('key', key, 'label', label, 'mult', mult, 'a', v_a);
END $function$;


-- 旧签名 (p_t integer) 需删除以避免重载冲突
DROP FUNCTION IF EXISTS public.bs_make_enemy(jsonb, bigint, boolean, integer, double precision, double precision, jsonb);
CREATE OR REPLACE FUNCTION public.bs_make_enemy(p_snap jsonb, p_a bigint, p_navy boolean, p_t double precision, p_pa double precision, p_mult double precision, p_opt jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
BEGIN
 /* V98：敌人统一为「参考混编同档编制，只把全队 buff 缩放到目标战力 E(T)×档位倍率」；
    不再锚定玩家战力（同档五五开、弱/强 0.935/1.05×；28 档以上靠 E(T) 成长留给多船队伍）。
    p_snap / p_navy / p_pa / p_opt 保留签名兼容（V98 不读取）。 */
 RETURN jsonb_build_object('enemy', bs_v98_foe(p_t, p_mult), 'a', p_a);
END $function$;


CREATE OR REPLACE FUNCTION public.bs_navycard_foe(p_snap jsonb, p_seed text, p_ti jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 bounty double precision := GREATEST(0, coalesce(bs_num(p_snap->>'bounty'), 0));
 tv double precision; tm jsonb;
BEGIN
 tm := CASE WHEN jsonb_typeof(p_snap->'__tm') = 'object' THEN p_snap->'__tm' ELSE NULL END;
 tv := bs_v98_tier_of_power(bs_v98_navy_power(bounty));
 IF bounty >= 570 THEN
  RETURN bs_v98_sanction_foe(p_snap, tm, coalesce(p_ti->>'key', 'even'));
 END IF;
 RETURN bs_v98_foe(tv, coalesce((p_ti->>'mult')::double precision, 1));
END $function$;


CREATE OR REPLACE FUNCTION public.bs_gen_encounter(p_snap jsonb, p_src text, p_wx integer, p_pinned boolean)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO 'public'
AS $function$
DECLARE
 v_salt text := coalesce(p_snap->>'salt', '0');
 v_src text := coalesce(p_src, 'arrive');
 v_bf jsonb; v_roster jsonb; v_fit int; v_loss int; v_n int := 1;
 v_tm jsonb; v_team boolean := false;
 v_rep numeric; v_bounty numeric; v_T double precision := 0; v_a bigint; v_r double precision;
 v_kind text := NULL; v_sanction boolean := false; v_pinned boolean := coalesce(p_pinned, false);
 v_ti jsonb; v_key text; v_mult double precision; v_label text;
 v_enemy jsonb; v_pending jsonb; v_sc double precision; v_navyrisk double precision; v_nboost int; v_detect double precision;
BEGIN
 v_rep := GREATEST(0, coalesce(bs_num(p_snap->>'rep'), 0));
 v_bounty := GREATEST(0, coalesce(bs_num(p_snap->>'bounty'), 0));
 v_loss := coalesce((p_snap->>'lossStreak')::int, 0);
 v_tm := CASE WHEN jsonb_typeof(p_snap->'__tm') = 'object' THEN p_snap->'__tm' ELSE NULL END;
 v_team := coalesce((v_tm->>'team')::boolean, false);
 v_bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes') = 'array' THEN p_snap->'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((v_bf->>'power')::double precision, 0))), '[]'::jsonb) INTO v_roster
   FROM jsonb_array_elements(coalesce(p_snap->'crew', '[]'::jsonb)) u;
 v_fit := bs_fit_count(v_roster);
 v_n := CASE WHEN jsonb_typeof(p_snap->'lobby') = 'object' AND jsonb_typeof(p_snap->'lobby'->'members') = 'array'
   THEN GREATEST(1, jsonb_array_length(p_snap->'lobby'->'members')) ELSE 1 END;
 IF v_team THEN v_n := GREATEST(v_n, coalesce((v_tm->>'n')::int, v_n)); END IF;

 v_a := bs_seed_for('v98enc|' || v_src || '|' || v_salt);
 IF v_src = 'navyfoe' THEN
  v_kind := '海军巡逻'; v_pinned := true;
 ELSIF v_src = 'sanction' THEN
  v_kind := '劫掠'; v_sanction := true;
 ELSE
  v_pending := CASE WHEN jsonb_typeof(p_snap->'encounter') = 'object' THEN p_snap->'encounter' ELSE NULL END;
  IF v_pending IS NOT NULL AND coalesce(v_pending->>'kind', '') IN ('海军巡逻','敌船','商队','劫掠','抢掠舰') THEN
   /* 客户端已按 V98 概率进入遭遇：沿用其遭遇类型，但档位 / 战力由服务端重算 */
   v_kind := v_pending->>'kind';
   IF v_kind = '抢掠舰' THEN v_kind := '劫掠'; v_sanction := true; END IF;
  ELSE
   v_sc := bs_v98_sanction_chance(v_rep);
   v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a);
   IF v_sc > 0 AND v_r < v_sc THEN
    v_kind := '劫掠'; v_sanction := true;
   ELSE
    v_nboost := CASE WHEN v_bounty >= 120 THEN 3 WHEN v_bounty >= 80 THEN 2 ELSE 1 END;
    v_navyrisk := LEAST(0.85, (0.35 * (1 - 0.12 * (v_n - 1))) * (1 + 0.006 * v_bounty)) * v_nboost;
    v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a);
    IF v_r < LEAST(0.95, v_navyrisk) THEN
     v_kind := '海军巡逻';
    ELSE
     v_detect := 0.35 + 0.08 * (v_n - 1);
     v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a);
     IF v_r < v_detect THEN
      v_a := bs_rng_next(v_a);
      v_kind := (ARRAY['敌船','商队','劫掠'])[floor(bs_rng_val(v_a) * 3)::int + 1];
     ELSE
      RETURN jsonb_build_object('enc', NULL);
     END IF;
    END IF;
   END IF;
  END IF;
 END IF;

 IF v_kind = '海军巡逻' THEN
  v_T := bs_v98_tier_of_power(bs_v98_navy_power(v_bounty));
 ELSIF v_sanction THEN
  v_T := 36;
 ELSE
  v_T := GREATEST(0, LEAST(36, floor(v_rep / 40.0)::int));
 END IF;
 v_ti := bs_foe_tier(v_fit, v_loss, v_kind, ROUND(v_T)::int, v_a);
 v_key := v_ti->>'key'; v_mult := (v_ti->>'mult')::double precision; v_label := v_ti->>'label';
 IF v_sanction THEN
  v_enemy := bs_v98_sanction_foe(p_snap, v_tm, v_key);
 ELSE
  v_enemy := (bs_make_enemy(p_snap, v_a, v_kind = '海军巡逻', v_T, 0, v_mult, '{}'::jsonb))->'enemy';
 END IF;
 RETURN jsonb_build_object('enc', jsonb_build_object(
  'kind', v_kind, 'T', v_T, 'tier', v_key, 'tierMult', v_mult, 'tierLabel', v_label,
  'easyOut', (v_loss >= 3 AND NOT v_sanction),
  'espeed', CASE WHEN v_kind = '海军巡逻' THEN 6.0 WHEN v_kind = '劫掠' THEN 5.8 ELSE 4.5 END,
  'left', 30000, 'at', (extract(epoch FROM now()) * 1000)::bigint, 'pinned', v_pinned,
  'sanction', CASE WHEN v_sanction THEN true ELSE NULL END,
  'enemy', v_enemy));
END $function$;


CREATE OR REPLACE FUNCTION public.bs_encounter(p_token text, p_rev bigint, p_snap jsonb, p_src text, p_wx integer, p_pinned boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; v_day text; v_today date; v_mkt jsonb; v_snap jsonb; v_gen jsonb; v_enc jsonb; v_cols jsonb;
 v_newrev bigint; v_hasenc boolean; v_kind text; v_tm jsonb; v_genin jsonb;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
 IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
 v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today);
 IF p_rev IS DISTINCT FROM a.rev THEN
  RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END);
 END IF;
 v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day, 'lastReport', 'null'::jsonb);
 /* V98：生成遭遇时把船队合并结果（bs_team_merge）随 __tm 传入，供制裁舰镜像整支舰队 / 并队基准；不落库 */
 v_tm := bs_team_merge(a.name, v_snap);
 v_genin := v_snap || jsonb_build_object('__tm', v_tm);
 v_gen := bs_gen_encounter(v_genin, coalesce(p_src, 'arrive'), coalesce(p_wx, 0), coalesce(p_pinned, false));
 v_enc := v_gen -> 'enc';
 v_hasenc := v_enc IS NOT NULL AND jsonb_typeof(v_enc) = 'object';
 IF v_hasenc THEN
  v_kind := v_enc ->> 'kind';
  v_snap := jsonb_set(v_snap, '{encounter}', v_enc, true);
  v_snap := jsonb_set(v_snap, '{encounterKind}', to_jsonb(v_kind), true);
  v_snap := jsonb_set(v_snap, '{page}', to_jsonb('battle'::text), true);
 END IF;
 v_cols := bs_cols(v_snap);
 UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1, gold = (v_cols->>'gold')::bigint, rep = (v_cols->>'rep')::int,
  bounty = (v_cols->>'bounty')::int, crew = (v_cols->>'crew')::int, port = v_cols->>'port', state_code = v_cols->>'sc',
  power = (v_cols->>'power')::int, captain_tier = (v_cols->>'tier')::int, garrison_port = v_cols->>'gp',
  hurt_until = CASE WHEN v_cols->>'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols->>'hurt_ms')::bigint / 1000.0) END,
  mkt = v_mkt, mkt_day = v_today,
  enc = CASE WHEN v_hasenc THEN v_enc ELSE NULL END,
  enc_id = CASE WHEN v_hasenc THEN ('e' || (a.enc_seq + 1)::text) ELSE NULL END,
  enc_at = CASE WHEN v_hasenc THEN now() ELSE NULL END,
  enc_seq = a.enc_seq + 1, updated_at = now(), last_seen_at = now()
 WHERE name = a.name RETURNING rev INTO v_newrev;
 RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'enc', v_enc, 'day', v_day, 'mkt', v_mkt);
END $function$;


CREATE OR REPLACE FUNCTION public.bs_skirmish(p_snap jsonb, p_ev jsonb, p_n integer, p_shipf double precision, p_foe jsonb, p_now bigint)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE bf jsonb; roster jsonb; fit int; sf double precision; mor double precision; man double precision;
 v_team boolean := false; v_eff double precision; v_nogold boolean := coalesce((p_ev ->> '__noGold')::boolean, false);
 foe jsonb; crew jsonb; a bigint; r double precision; j int; lid text;
 rep jsonb; kind text; no_b boolean; ticks int; snap jsonb; stats jsonb;
 xpn int; c int := 0; ready int := 0; newcrew jsonb; vm jsonb; e_tier int; e_max int; xpneed numeric;
 g numeric; repv numeric; dur numeric; morv numeric;
 v_gold numeric; v_gl numeric := 0; v_cz jsonb; v_txt text; v_rep0 numeric; v_rl numeric;
BEGIN
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap -> 'heroes') = 'array' THEN p_snap -> 'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(z || jsonb_build_object('buff', coalesce((bf ->> 'power')::double precision, 0))), '[]'::jsonb) INTO roster
   FROM jsonb_array_elements(coalesce(p_snap -> 'crew', '[]'::jsonb)) z;
 fit := bs_fit_count(roster);
 sf := bs_ship_factor((p_snap -> 'ship' ->> 'dur')::double precision, (p_snap -> 'ship' ->> 'maxdur')::double precision,
   (p_snap -> 'ship' ->> 'cannon')::double precision, (p_snap -> 'ship' ->> 'armor')::double precision);
 mor := coalesce(bs_num(p_snap ->> 'morale'), 50) + coalesce((bf ->> 'morale')::double precision, 0);
 man := (p_snap -> 'ship' ->> 'speed')::double precision * 0.6 + coalesce((bf ->> 'maneuver')::double precision, 0);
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
 kind := rep -> 'kind'; no_b := (kind = '敌方撤离'); ticks := coalesce((rep ->> 'ticks')::int, 0);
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
  /* V98 战败统一罚则：被抢 15% 金币（封顶 300；被海军/猎人押走传 __noGold 跳过）、被夺 25% 货、名望 −10%（至少 5） */
  IF NOT v_nogold THEN
   v_gold := GREATEST(0, bs_num(snap ->> 'gold'));
   v_gl := LEAST(300, floor(v_gold * 0.15));
   IF v_gl > 0 THEN
    snap := jsonb_set(snap, '{gold}', to_jsonb(GREATEST(0, v_gold - v_gl)), true);
    snap := bs_logadd(snap, '战败被抢 ' || v_gl::bigint || ' 金', 'b');
   END IF;
  END IF;
  v_cz := bs_v98_seize_cargo(snap, 0.25);
  snap := v_cz -> 'snap';
  IF coalesce((v_cz ->> 'lost')::int, 0) > 0 THEN
   SELECT string_agg(k || '×' || (v_cz -> 'out' ->> k), ' / ') INTO v_txt FROM jsonb_object_keys(v_cz -> 'out') k;
   snap := bs_logadd(snap, '战败被夺货：' || v_txt || '（共 ' || (v_cz ->> 'lost') || ' 件）', 'b');
  END IF;
  v_rep0 := GREATEST(0, bs_num(snap ->> 'rep'));
  IF v_rep0 > 0 THEN
   v_rl := LEAST(v_rep0, GREATEST(5, round(v_rep0 * 0.10)));
   IF v_rl > 0 THEN
    snap := jsonb_set(snap, '{rep}', to_jsonb(v_rep0 - v_rl), true);
    snap := bs_logadd(snap, '战败折名望 −' || v_rl::bigint || '（声望 ' || (v_rep0 - v_rl)::bigint || '）', 'b');
   END IF;
  END IF;
  dur := GREATEST(10, coalesce((snap -> 'ship' ->> 'dur')::double precision, 100) - 8);
  snap := jsonb_set(snap, '{ship,dur}', to_jsonb(dur), true);
  morv := GREATEST(20, coalesce(bs_num(snap ->> 'morale'), 50) - 6);
  snap := jsonb_set(snap, '{morale}', to_jsonb(morv), true);
  snap := jsonb_set(snap, '{lossStreak}', to_jsonb(coalesce((snap ->> 'lossStreak')::int, 0) + 1), true);
  snap := bs_logadd(snap, '海上冲突战败，耐久 −8、士气 −6', 'b');
 ELSIF no_b THEN
  snap := bs_logadd(snap, '海上冲突：对方抢先脱离，未接战', 'g');
 ELSE
  stats := jsonb_set(stats, '{wins}', to_jsonb(coalesce((stats ->> 'wins')::int, 0) + 1), true);
  snap := jsonb_set(snap, '{lossStreak}', '0'::jsonb, true);
  g := GREATEST(2, bs_jsround(2::double precision));
  repv := coalesce(bs_num(snap ->> 'rep'), 0) + g;
  snap := jsonb_set(snap, '{rep}', to_jsonb(repv), true);
  snap := bs_logadd(snap, '海上冲突 ' || kind || ' · ' || ticks || ' 回合 · 声望 +' || g::bigint, 'g');
 END IF;
 snap := jsonb_set(snap, '{stats}', stats, true);
 RETURN jsonb_build_object('snap', snap, 'rep', rep);
END $function$;


CREATE OR REPLACE FUNCTION public.bs_dispo(p_token text, p_target text, p_mode text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE;
 v_tname text := btrim(coalesce(p_target, '')); v_mode text := CASE WHEN p_mode = 'jail' THEN 'jail' ELSE 'release' END;
 v_sen int; v_rep bigint; v_bounty bigint; v_myrev bigint; v_trev bigint; v_home text; v_tsnap jsonb; v_raid_at timestamptz;
 v_mygold bigint; v_myrep bigint; v_mybounty bigint; v_tb bigint; v_reward bigint := 0; v_rg int := 0; v_clear int := 0;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF v_tname = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
 IF a.name < v_tname THEN
  PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
 ELSE
  PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
  PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
 END IF;
 SELECT * INTO a FROM bs_accounts WHERE name = a.name;
 SELECT * INTO t FROM bs_accounts WHERE name = v_tname;
 IF t.name IS NULL OR t.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
 /* V98 安全：处置权必须来自今天真实打赢对方的一场 bs_raid（释放 / 押走共用一次，堵住直连 bs_dispo 反复领赏刷名望） */
 SELECT max(l.created_at) INTO v_raid_at FROM bs_ledger l
  WHERE l.kind = 'raid' AND l.from_name = a.name AND l.to_name = v_tname
    AND l.created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')
    AND coalesce(l.payload ->> 'won', 'true') <> 'false';
 IF v_raid_at IS NULL THEN
  RETURN jsonb_build_object('ok', false, 'msg', '没有可处置的战果：需先在海上打赢对方（黑吃黑）');
 END IF;
 IF EXISTS (SELECT 1 FROM bs_events e WHERE e.from_name = a.name AND e.to_name = v_tname
     AND e.kind IN ('dispo_release', 'dispo_jail') AND e.created_at >= v_raid_at) THEN
  RETURN jsonb_build_object('ok', false, 'msg', '这场战果已经处置过了');
 END IF;
 v_rep := GREATEST(0, round(bs_num(a.snap ->> 'rep'))::bigint);
 v_bounty := GREATEST(0, round(bs_num(a.snap ->> 'bounty'))::bigint);
 v_mygold := GREATEST(0, round(bs_num(a.snap ->> 'gold'))::bigint);
 IF v_mode = 'release' THEN
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{rep}', to_jsonb(v_rep + 2)), rep = LEAST(999999999, a.rep + 2),
   rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'dispo_release', a.name, '{}'::jsonb);
  RETURN jsonb_build_object('ok', true, 'mode', 'release', 'myRev', v_myrev, 'myRep', v_rep + 2, 'myGold', v_mygold, 'myBounty', v_bounty);
 END IF;
 IF jsonb_typeof(t.snap -> 'jail') = 'object' THEN
  RETURN jsonb_build_object('ok', true, 'mode', 'jail', 'already', true, 'myRev', a.rev, 'myGold', v_mygold, 'myRep', v_rep, 'myBounty', v_bounty);
 END IF;
 v_tb := GREATEST(0, round(bs_num(t.snap ->> 'bounty'))::bigint);
 v_sen := LEAST(240, GREATEST(30, 30 + round(bs_num(t.snap ->> 'bounty'))::int * 2));
 v_home := coalesce(nullif(t.snap ->> 'port', ''), '黑帆港');
 IF v_home NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_home := '黑帆港'; END IF;
 /* V98：押走重犯（悬赏 ≥80）→ 领赏 40+悬赏×4 封顶 500、名望 +5、本次不加通缉；<80 保持旧规（通缉 +8）。
    不论赏格，被押入地牢的真人悬赏都按 20%–25% 洗白（封 25–80 点）。 */
 IF v_tb >= 80 THEN
  v_reward := LEAST(500, 40 + v_tb * 4);
  v_rg := 5;
 END IF;
 v_clear := bs_v98_wanted_clear(v_tb);
 v_tsnap := jsonb_set(t.snap, '{jail}', jsonb_build_object('sentence', v_sen,
   'until', (extract(epoch FROM now()) * 1000)::bigint + v_sen * 1000, 'home', v_home,
   'wanted', v_tb, 'clear', v_clear), true);
 v_tsnap := jsonb_set(v_tsnap, '{bounty}', to_jsonb(GREATEST(0, v_tb - v_clear)), true);
 UPDATE bs_accounts SET snap = v_tsnap, state_code = 'jail', port = v_home, bounty = GREATEST(0, v_tb - v_clear)::int,
  rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
 IF v_reward > 0 THEN
  v_myrep := v_rep + v_rg;
  v_mygold := LEAST(999999999, v_mygold + v_reward);
  v_mybounty := v_bounty;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(a.snap, '{gold}', to_jsonb(v_mygold)), '{rep}', to_jsonb(v_myrep)),
   gold = v_mygold, rep = LEAST(999999999, v_myrep::int), rev = a.rev + 1, last_seen_at = now(), updated_at = now()
   WHERE name = a.name RETURNING rev INTO v_myrev;
 ELSE
  v_myrep := v_rep;
  v_mybounty := LEAST(999999999, v_bounty + 8);
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{bounty}', to_jsonb(v_mybounty)), bounty = LEAST(999999999, a.bounty + 8),
   rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
 END IF;
 INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'dispo_jail', a.name,
  jsonb_build_object('sentence', v_sen, 'cleared', v_clear, 'reward', v_reward));
 RETURN jsonb_build_object('ok', true, 'mode', 'jail', 'sentence', v_sen, 'myRev', v_myrev, 'myGold', v_mygold,
  'myRep', v_myrep, 'myBounty', v_mybounty, 'reward', v_reward, 'repGain', v_rg, 'cleared', v_clear,
  'targetBounty', GREATEST(0, v_tb - v_clear), 'targetRev', v_trev);
END $function$;


CREATE OR REPLACE FUNCTION public.bs_world(p_token text, p_port text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE a bs_accounts%ROWTYPE; v_port text; v_ev jsonb; v_top jsonb; v_bounty jsonb; v_here jsonb; v_sea jsonb; v_gar jsonb; v_jails jsonb; v_online int;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
 v_port := CASE WHEN p_port IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN p_port ELSE NULL END;
 SELECT coalesce(jsonb_agg(e), '[]'::jsonb) INTO v_ev FROM (
  SELECT jsonb_build_object('id', id, 'kind', kind, 'from', from_name, 'payload', payload, 'at', floor(extract(epoch from created_at) * 1000)::bigint) e
  FROM bs_events WHERE to_name = a.name AND NOT seen ORDER BY id DESC LIMIT 20) t;
 UPDATE bs_events SET seen = true WHERE to_name = a.name AND NOT seen AND id IN (SELECT (x ->> 'id')::bigint FROM jsonb_array_elements(v_ev) x);
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.rep DESC, t.created_at ASC), '[]'::jsonb) INTO v_top
  FROM (SELECT * FROM bs_accounts ORDER BY rep DESC, created_at ASC LIMIT 20) t;
 /* V98：通缉榜 = 悬赏 ≥80 的真人，按悬赏降序，封顶 50 条（酒馆与风云榜共用） */
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.bounty DESC, t.name ASC), '[]'::jsonb) INTO v_bounty
  FROM (SELECT * FROM bs_accounts WHERE bounty >= 80 ORDER BY bounty DESC, name ASC LIMIT 50) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_here
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND port = v_port AND state_code = 'port' AND last_seen_at > now() - interval '30 minutes' ORDER BY name ASC LIMIT 40) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_sea
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code IN ('sail', 'voyage') AND last_seen_at > now() - interval '10 minutes'
   AND jsonb_typeof(snap -> 'voyage') = 'object' AND snap -> 'voyage' ->> 'to' IS NOT NULL ORDER BY name ASC LIMIT 40) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_gar
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND garrison_port IS NOT NULL AND state_code = 'port' AND last_seen_at > now() - interval '3 days' ORDER BY name ASC LIMIT 20) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_jails
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code = 'jail' AND last_seen_at > now() - interval '3 days' ORDER BY name ASC LIMIT 40) t;
 SELECT count(*) INTO v_online FROM bs_accounts WHERE last_seen_at > now() - interval '5 minutes';
 RETURN jsonb_build_object('ok', true, 'rev', a.rev, 'name', a.name, 'top', v_top, 'bounty', v_bounty, 'here', v_here, 'sea', v_sea,
  'garrisons', v_gar, 'jails', v_jails, 'online', v_online, 'events', v_ev);
END $function$;

DO $v98patch$
DECLARE v_def text;
BEGIN
  EXECUTE $v98s0$/* ===== V98 新辅助函数：绝对档模型 / 制裁镜像 / 战败罚则 ===== */
CREATE OR REPLACE FUNCTION public.bs_v98_recipe(p_t integer)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 t int := GREATEST(0, LEAST(36, coalesce(p_t,0)));
 ship text; cap0 int; heroes int; cannon double precision; armor double precision; speed double precision;
 dist jsonb; k int; cap int; n int; heads int; hT int; buff double precision; morale double precision; man double precision; shipF double precision;
BEGIN
 IF t <= 5 THEN ship := 'sloop'; cap0 := 12; heroes := 1; cannon := 18; armor := 12; speed := 7;
 ELSIF t <= 9 THEN ship := 'brig'; cap0 := 20; heroes := 2; cannon := 30; armor := 20; speed := 7.2;
 ELSIF t <= 15 THEN ship := 'frigate'; cap0 := 30; heroes := 3; cannon := 46; armor := 30; speed := 7.4;
 ELSE ship := 'galleon'; cap0 := 44; heroes := 4; cannon := 66; armor := 42; speed := 7.6;
 END IF;
 IF t <= 5 THEN dist := '{"1":1}'::jsonb; k := 1;
 ELSIF t <= 9 THEN dist := '{"1":0.5,"2":0.5}'::jsonb; k := 2;
 ELSIF t <= 12 THEN dist := '{"1":0.4,"2":0.25,"3":0.35}'::jsonb; k := 3;
 ELSIF t <= 16 THEN dist := '{"1":0.34,"2":0.2,"3":0.22,"4":0.24}'::jsonb; k := 4;
 ELSIF t <= 19 THEN dist := '{"1":0.3,"2":0.15,"3":0.16,"4":0.2,"5":0.19}'::jsonb; k := 5;
 ELSIF t <= 26 THEN dist := '{"1":0.24,"2":0.12,"3":0.16,"4":0.22,"5":0.26}'::jsonb; k := 5;
 ELSIF t <= 27 THEN dist := '{"1":0.15,"2":0.1,"3":0.15,"4":0.25,"5":0.35}'::jsonb; k := 5;
 ELSIF t <= 30 THEN dist := '{"1":0.1,"2":0.07,"3":0.13,"4":0.25,"5":0.45}'::jsonb; k := 5;
 ELSIF t <= 33 THEN dist := '{"1":0.06,"2":0.05,"3":0.09,"4":0.22,"5":0.58}'::jsonb; k := 5;
 ELSE dist := '{"1":0.04,"2":0.03,"3":0.06,"4":0.17,"5":0.7}'::jsonb; k := 5;
 END IF;
 cap := cap0 + LEAST(6, floor(t / 2.0)::int);
 n := GREATEST(2, LEAST(cap, round(cap * GREATEST(0.25, LEAST(0.92, 0.25 + 0.06 * t)))::int));
 heads := 1 + LEAST(heroes, floor(t / 3.0)::int);
 hT := GREATEST(1, LEAST(6, 1 + floor(t / 4.0)::int));
 buff := CASE WHEN t >= 3 THEN 0.12 ELSE 0 END;
 morale := LEAST(100, 76 + CASE WHEN t >= 9 THEN 6 ELSE 0 END + CASE WHEN t >= 20 THEN 2 ELSE 0 END);
 man := speed * 0.6 + CASE WHEN t >= 6 THEN 1.5 ELSE 0 END;
 shipF := CASE WHEN t < 3 THEN 1.15 ELSE 1 + cannon / 100.0 + armor / 200.0 END;
 RETURN jsonb_build_object('t', t, 'ship', ship, 'cap', cap, 'n', n, 'k', k, 'dist', dist, 'heads', heads,
  'hT', hT, 'buff', buff, 'morale', morale, 'man', man, 'shipF', shipF);
END $function$;$v98s0$;
  EXECUTE $v98s1$CREATE OR REPLACE FUNCTION public.bs_v98_crew(p_t integer)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 r jsonb := bs_v98_recipe(p_t); n int := (r->>'n')::int; k int := (r->>'k')::int; heads int := (r->>'heads')::int;
 hT int := (r->>'hT')::int; dist jsonb := r->'dist'; buff double precision := (r->>'buff')::double precision;
 out jsonb := '[]'::jsonb; hb text[] := ARRAY['炮击','瞭望','登船','帆缆']; br text[] := ARRAY['炮击','帆缆','登船','瞭望'];
 i int; he int; sailors int; tot int := 0; leftn int; q int; idx int := 0; tq int; j int;
 cnt int[] := ARRAY[0,0,0,0,0,0,0];
BEGIN
 he := LEAST(heads, n);
 FOR i IN 0..(he - 1) LOOP
  out := out || jsonb_build_array(jsonb_build_object('id', 'eh' || i, 'shipId', 'enemy', 'branch', hb[(i % 4) + 1],
   'tier', hT, 'alive', true, 'hurt', false, 'hero', true, 'name', '头目', 'buff', buff));
 END LOOP;
 sailors := n - he;
 FOR q IN 1..k LOOP
  cnt[q] := floor(sailors * coalesce((dist->>q::text)::double precision, 0))::int; tot := tot + cnt[q];
 END LOOP;
 leftn := sailors - tot; q := 1;
 WHILE leftn > 0 LOOP
  IF coalesce((dist->>q::text)::double precision, 0) > 0 THEN cnt[q] := cnt[q] + 1; leftn := leftn - 1; END IF;
  q := (q % k) + 1;
 END LOOP;
 FOR tq IN 1..k LOOP
  FOR j IN 1..cnt[tq] LOOP
   out := out || jsonb_build_array(jsonb_build_object('id', 'eu' || idx, 'shipId', 'enemy', 'branch', br[(idx % 4) + 1],
    'tier', tq, 'alive', true, 'hurt', false, 'buff', buff));
   idx := idx + 1;
  END LOOP;
 END LOOP;
 RETURN out;
END $function$;$v98s1$;
  EXECUTE $v98s2$CREATE OR REPLACE FUNCTION public.bs_v98_e_at(p_t integer)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 t int := GREATEST(0, LEAST(36, coalesce(p_t, 0)));
 r jsonb := bs_v98_recipe(t); crew jsonb := bs_v98_crew(t); n int;
 pref double precision; g double precision; top double precision;
BEGIN
 n := jsonb_array_length(crew);
 pref := bs_combat_power(crew, n::double precision, (r->>'shipF')::double precision, (r->>'morale')::double precision, (r->>'man')::double precision, 0, 'A');
 g := CASE WHEN t <= 27 THEN 1::double precision ELSE power(2.108::double precision, ((t - 27) / 9.0)::double precision) END;
 top := CASE WHEN t <= 32 THEN 1::double precision ELSE power(0.85::double precision, LEAST(1.0, (t - 32) / 4.0)::double precision) END;
 RETURN pref * 1.06 * g * top;
END $function$;$v98s2$;
  EXECUTE $v98s3$CREATE OR REPLACE FUNCTION public.bs_v98_e(p_t double precision)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE t double precision := GREATEST(0, LEAST(36, coalesce(p_t, 0))); a int := floor(t)::int; b int := ceil(t)::int;
BEGIN
 IF a = b THEN RETURN bs_v98_e_at(a); END IF;
 RETURN bs_v98_e_at(a) + (bs_v98_e_at(b) - bs_v98_e_at(a)) * (t - a);
END $function$;$v98s3$;
  EXECUTE $v98s4$CREATE OR REPLACE FUNCTION public.bs_v98_navy_power(p_b double precision)
RETURNS double precision LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $function$ SELECT 6::double precision * power(1.3::double precision, GREATEST(0::double precision, coalesce(p_b, 0::double precision)) / 25.0 - 1.0) $function$;$v98s4$;
  EXECUTE $v98s5$CREATE OR REPLACE FUNCTION public.bs_v98_tier_of_power(p double precision)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE lo int := 0; hi int := 36; mid int; e0 double precision; e1 double precision;
BEGIN
 IF p <= bs_v98_e_at(0) THEN RETURN 0; END IF;
 IF p >= bs_v98_e_at(36) THEN RETURN 36; END IF;
 WHILE hi - lo > 1 LOOP
  mid := (lo + hi) / 2;
  IF bs_v98_e_at(mid) < p THEN lo := mid; ELSE hi := mid; END IF;
 END LOOP;
 e0 := bs_v98_e_at(lo); e1 := bs_v98_e_at(hi);
 IF e1 <= e0 THEN RETURN lo; END IF;
 RETURN lo + (p - e0) / (e1 - e0);
END $function$;$v98s5$;
  EXECUTE $v98s6$CREATE OR REPLACE FUNCTION public.bs_v98_fame_over(p_rep numeric)
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $function$ SELECT GREATEST(0, floor(GREATEST(0, coalesce(p_rep, 0)) / 40.0)::int - 36) $function$;$v98s6$;
  EXECUTE $v98s7$CREATE OR REPLACE FUNCTION public.bs_v98_sanction_chance(p_rep numeric)
RETURNS double precision LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE d int := bs_v98_fame_over(p_rep);
BEGIN
 IF d <= 0 THEN RETURN 0; END IF;
 RETURN LEAST(0.6::double precision, 0.2::double precision + 0.1::double precision * d);
END $function$;$v98s7$;
  EXECUTE $v98s8$CREATE OR REPLACE FUNCTION public.bs_v98_foe(p_t double precision, p_mult double precision)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 t double precision := GREATEST(0, LEAST(36, coalesce(p_t, 0)));
 tr int := GREATEST(0, LEAST(36, round(t)))::int;
 r jsonb; crew jsonb; n int; pref double precision; target double precision; k double precision; bf double precision;
 out jsonb := '[]'::jsonb; u jsonb;
BEGIN
 r := bs_v98_recipe(tr);
 crew := bs_v98_crew(tr);
 n := jsonb_array_length(crew);
 pref := bs_combat_power(crew, n::double precision, (r->>'shipF')::double precision, (r->>'morale')::double precision, (r->>'man')::double precision, 0, 'A');
 target := bs_v98_e(t) * GREATEST(0.1::double precision, coalesce(p_mult, 1::double precision));
 k := target / GREATEST(1e-6::double precision, pref);
 bf := GREATEST(-0.9::double precision, (1::double precision + (r->>'buff')::double precision) * k - 1::double precision);
 FOR u IN SELECT x FROM jsonb_array_elements(crew) x LOOP
  out := out || jsonb_build_array(jsonb_set(u, '{buff}', to_jsonb(bf), true));
 END LOOP;
 RETURN jsonb_build_object('roster', out, 'eff', n, 'shipF', (r->>'shipF')::double precision,
  'morale', (r->>'morale')::double precision, 'maneuver', (r->>'man')::double precision);
END $function$;$v98s8$;
  EXECUTE $v98s9$CREATE OR REPLACE FUNCTION public.bs_v98_self_side(p_snap jsonb, p_tm jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE bf jsonb; roster jsonb; fit int; sf double precision; mor double precision; man double precision;
BEGIN
 IF p_tm IS NOT NULL AND jsonb_typeof(p_tm) = 'object' AND coalesce((p_tm->>'team')::boolean, false) THEN
  RETURN jsonb_build_object('roster', coalesce(p_tm->'roster', '[]'::jsonb), 'eff', (p_tm->>'eff')::double precision,
   'shipF', (p_tm->>'shipf')::double precision, 'morale', (p_tm->>'morale')::double precision, 'man', (p_tm->>'man')::double precision);
 END IF;
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes') = 'array' THEN p_snap->'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((bf->>'power')::double precision, 0))), '[]'::jsonb) INTO roster
   FROM jsonb_array_elements(coalesce(p_snap->'crew', '[]'::jsonb)) u;
 fit := bs_fit_count(roster);
 sf := bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision,
   (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision);
 mor := coalesce(bs_num(p_snap->>'morale'), 50) + coalesce((bf->>'morale')::double precision, 0);
 man := coalesce((p_snap->'ship'->>'speed')::double precision, 4) * 0.6 + coalesce((bf->>'maneuver')::double precision, 0);
 RETURN jsonb_build_object('roster', roster, 'eff', fit::double precision, 'shipF', sf, 'morale', mor, 'man', man);
END $function$;$v98s9$;
  EXECUTE $v98s10$CREATE OR REPLACE FUNCTION public.bs_v98_sanction_foe(p_snap jsonb, p_tm jsonb, p_key text)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE m double precision; side jsonb; roster jsonb := '[]'::jsonb; u jsonb; x jsonb; b double precision;
BEGIN
 m := CASE WHEN p_key = 'weak' THEN 0.90::double precision WHEN p_key = 'strong' THEN 1.12::double precision ELSE 1.05::double precision END;
 side := bs_v98_self_side(p_snap, p_tm);
 FOR u IN SELECT y FROM jsonb_array_elements(coalesce(side->'roster', '[]'::jsonb)) y LOOP
  x := jsonb_set(u, '{shipId}', to_jsonb('enemy'::text), true);
  b := GREATEST(-0.9::double precision, (1::double precision + coalesce((u->>'buff')::double precision, 0::double precision)) * m - 1::double precision);
  x := jsonb_set(x, '{buff}', to_jsonb(b), true);
  roster := roster || jsonb_build_array(x);
 END LOOP;
 RETURN jsonb_build_object('roster', roster, 'eff', (side->>'eff')::double precision, 'shipF', (side->>'shipF')::double precision,
  'morale', (side->>'morale')::double precision, 'maneuver', (side->>'man')::double precision);
END $function$;$v98s10$;
  EXECUTE $v98s11$CREATE OR REPLACE FUNCTION public.bs_v98_wanted_clear(p_b numeric)
RETURNS integer LANGUAGE plpgsql VOLATILE SET search_path TO 'public'
AS $function$
DECLARE b numeric := GREATEST(0, coalesce(p_b, 0)); rate double precision := 0.20::double precision + random() * 0.05::double precision;
BEGIN
 RETURN LEAST(floor(b)::int, GREATEST(25, LEAST(80, round(b * rate)::int)));
END $function$;$v98s11$;
  EXECUTE $v98s12$CREATE OR REPLACE FUNCTION public.bs_v98_jail_reward(p_b numeric)
RETURNS bigint LANGUAGE sql IMMUTABLE SET search_path TO 'public'
AS $function$
 SELECT CASE WHEN GREATEST(0, coalesce(p_b, 0)) < 80 THEN 0 ELSE LEAST(500, 40 + GREATEST(0, coalesce(p_b, 0)) * 4)::bigint END
$function$;$v98s12$;
  EXECUTE $v98s14$CREATE OR REPLACE FUNCTION public.bs_v98_seize_cargo(p_snap jsonb, p_frac double precision)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 cargo jsonb; out jsonb := '{}'::jsonb; lost int := 0; g text; q numeric; take int;
 v_goods text[] := ARRAY['木材','粮食','香料','丝绸','朗姆酒','弹药','珠宝','咸鱼干','蔗糖','布匹','火枪','染料','瓷器'];
BEGIN
 cargo := CASE WHEN jsonb_typeof(p_snap->'cargo') = 'object' THEN p_snap->'cargo' ELSE '{}'::jsonb END;
 FOREACH g IN ARRAY v_goods LOOP
  q := CASE WHEN jsonb_typeof(cargo->g) = 'number' THEN GREATEST(0, floor(bs_num(cargo->>g))) ELSE 0 END;
  IF q > 0 THEN
   take := LEAST(q::int, GREATEST(1, round(q * p_frac)::int));
   IF take > 0 THEN
    cargo := jsonb_set(cargo, ARRAY[g], to_jsonb((q - take)::bigint), true);
    out := jsonb_set(out, ARRAY[g], to_jsonb(take), true);
    lost := lost + take;
   END IF;
  END IF;
 END LOOP;
 RETURN jsonb_build_object('snap', jsonb_set(p_snap, '{cargo}', cargo, true), 'lost', lost, 'out', out);
END $function$;$v98s14$;
  EXECUTE $v98s15$CREATE OR REPLACE FUNCTION public.bs_foe_tier(p_fit integer, p_loss integer, p_kind text, p_t integer, p_a bigint)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 k text := coalesce(p_kind, '');
 w double precision := 35; s double precision := 25;
 v_a bigint; r double precision; mercy boolean; key text; mult double precision; label text;
BEGIN
 /* V98：三档不再随档位浮动概率，按身份给固定权重（平档吃余量）；倍率固定 0.935 / 1.00 / 1.05 */
 IF k IN ('劫掠','pirate','raider','抢掠舰') THEN w := w - 6; s := s + 6;
 ELSIF k IN ('商队','merchant','trader','smuggler') THEN w := w + 8; s := s - 6;
 ELSIF k = 'navyCard' OR k = '缉盗舰' THEN w := w - 10; s := s + 5;
 ELSIF k IN ('海军巡逻','navy') THEN w := w - 6; s := s + 6;
 END IF;
 mercy := coalesce(p_loss, 0) >= 2 OR coalesce(p_fit, 99) <= 3;
 v_a := bs_rng_next(p_a); r := bs_rng_val(v_a) * 100.0;
 key := CASE WHEN mercy THEN (CASE WHEN r < w THEN 'weak' ELSE 'even' END)
             ELSE (CASE WHEN r < w THEN 'weak' WHEN r < 100.0 - s THEN 'even' ELSE 'strong' END) END;
 mult := CASE WHEN key = 'weak' THEN 0.935 WHEN key = 'even' THEN 1.0 ELSE 1.05 END;
 label := bs_tier_label(key, k);
 RETURN jsonb_build_object('key', key, 'label', label, 'mult', mult, 'a', v_a);
END $function$;$v98s15$;
  EXECUTE $v98s16$-- 旧签名 (p_t integer) 需删除以避免重载冲突
DROP FUNCTION IF EXISTS public.bs_make_enemy(jsonb, bigint, boolean, integer, double precision, double precision, jsonb);$v98s16$;
  EXECUTE $v98s17$CREATE OR REPLACE FUNCTION public.bs_make_enemy(p_snap jsonb, p_a bigint, p_navy boolean, p_t double precision, p_pa double precision, p_mult double precision, p_opt jsonb DEFAULT '{}'::jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
BEGIN
 /* V98：敌人统一为「参考混编同档编制，只把全队 buff 缩放到目标战力 E(T)×档位倍率」；
    不再锚定玩家战力（同档五五开、弱/强 0.935/1.05×；28 档以上靠 E(T) 成长留给多船队伍）。
    p_snap / p_navy / p_pa / p_opt 保留签名兼容（V98 不读取）。 */
 RETURN jsonb_build_object('enemy', bs_v98_foe(p_t, p_mult), 'a', p_a);
END $function$;$v98s17$;
  EXECUTE $v98s18$CREATE OR REPLACE FUNCTION public.bs_navycard_foe(p_snap jsonb, p_seed text, p_ti jsonb)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE
 bounty double precision := GREATEST(0, coalesce(bs_num(p_snap->>'bounty'), 0));
 tv double precision; tm jsonb;
BEGIN
 tm := CASE WHEN jsonb_typeof(p_snap->'__tm') = 'object' THEN p_snap->'__tm' ELSE NULL END;
 tv := bs_v98_tier_of_power(bs_v98_navy_power(bounty));
 IF bounty >= 570 THEN
  RETURN bs_v98_sanction_foe(p_snap, tm, coalesce(p_ti->>'key', 'even'));
 END IF;
 RETURN bs_v98_foe(tv, coalesce((p_ti->>'mult')::double precision, 1));
END $function$;$v98s18$;
  EXECUTE $v98s19$CREATE OR REPLACE FUNCTION public.bs_gen_encounter(p_snap jsonb, p_src text, p_wx integer, p_pinned boolean)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO 'public'
AS $function$
DECLARE
 v_salt text := coalesce(p_snap->>'salt', '0');
 v_src text := coalesce(p_src, 'arrive');
 v_bf jsonb; v_roster jsonb; v_fit int; v_loss int; v_n int := 1;
 v_tm jsonb; v_team boolean := false;
 v_rep numeric; v_bounty numeric; v_T double precision := 0; v_a bigint; v_r double precision;
 v_kind text := NULL; v_sanction boolean := false; v_pinned boolean := coalesce(p_pinned, false);
 v_ti jsonb; v_key text; v_mult double precision; v_label text;
 v_enemy jsonb; v_pending jsonb; v_sc double precision; v_navyrisk double precision; v_nboost int; v_detect double precision;
BEGIN
 v_rep := GREATEST(0, coalesce(bs_num(p_snap->>'rep'), 0));
 v_bounty := GREATEST(0, coalesce(bs_num(p_snap->>'bounty'), 0));
 v_loss := coalesce((p_snap->>'lossStreak')::int, 0);
 v_tm := CASE WHEN jsonb_typeof(p_snap->'__tm') = 'object' THEN p_snap->'__tm' ELSE NULL END;
 v_team := coalesce((v_tm->>'team')::boolean, false);
 v_bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes') = 'array' THEN p_snap->'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(u || jsonb_build_object('buff', coalesce((v_bf->>'power')::double precision, 0))), '[]'::jsonb) INTO v_roster
   FROM jsonb_array_elements(coalesce(p_snap->'crew', '[]'::jsonb)) u;
 v_fit := bs_fit_count(v_roster);
 v_n := CASE WHEN jsonb_typeof(p_snap->'lobby') = 'object' AND jsonb_typeof(p_snap->'lobby'->'members') = 'array'
   THEN GREATEST(1, jsonb_array_length(p_snap->'lobby'->'members')) ELSE 1 END;
 IF v_team THEN v_n := GREATEST(v_n, coalesce((v_tm->>'n')::int, v_n)); END IF;

 v_a := bs_seed_for('v98enc|' || v_src || '|' || v_salt);
 IF v_src = 'navyfoe' THEN
  v_kind := '海军巡逻'; v_pinned := true;
 ELSIF v_src = 'sanction' THEN
  v_kind := '劫掠'; v_sanction := true;
 ELSE
  v_pending := CASE WHEN jsonb_typeof(p_snap->'encounter') = 'object' THEN p_snap->'encounter' ELSE NULL END;
  IF v_pending IS NOT NULL AND coalesce(v_pending->>'kind', '') IN ('海军巡逻','敌船','商队','劫掠','抢掠舰') THEN
   /* 客户端已按 V98 概率进入遭遇：沿用其遭遇类型，但档位 / 战力由服务端重算 */
   v_kind := v_pending->>'kind';
   IF v_kind = '抢掠舰' THEN v_kind := '劫掠'; v_sanction := true; END IF;
  ELSE
   v_sc := bs_v98_sanction_chance(v_rep);
   v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a);
   IF v_sc > 0 AND v_r < v_sc THEN
    v_kind := '劫掠'; v_sanction := true;
   ELSE
    v_nboost := CASE WHEN v_bounty >= 120 THEN 3 WHEN v_bounty >= 80 THEN 2 ELSE 1 END;
    v_navyrisk := LEAST(0.85, (0.35 * (1 - 0.12 * (v_n - 1))) * (1 + 0.006 * v_bounty)) * v_nboost;
    v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a);
    IF v_r < LEAST(0.95, v_navyrisk) THEN
     v_kind := '海军巡逻';
    ELSE
     v_detect := 0.35 + 0.08 * (v_n - 1);
     v_a := bs_rng_next(v_a); v_r := bs_rng_val(v_a);
     IF v_r < v_detect THEN
      v_a := bs_rng_next(v_a);
      v_kind := (ARRAY['敌船','商队','劫掠'])[floor(bs_rng_val(v_a) * 3)::int + 1];
     ELSE
      RETURN jsonb_build_object('enc', NULL);
     END IF;
    END IF;
   END IF;
  END IF;
 END IF;

 IF v_kind = '海军巡逻' THEN
  v_T := bs_v98_tier_of_power(bs_v98_navy_power(v_bounty));
 ELSIF v_sanction THEN
  v_T := 36;
 ELSE
  v_T := GREATEST(0, LEAST(36, floor(v_rep / 40.0)::int));
 END IF;
 v_ti := bs_foe_tier(v_fit, v_loss, v_kind, ROUND(v_T)::int, v_a);
 v_key := v_ti->>'key'; v_mult := (v_ti->>'mult')::double precision; v_label := v_ti->>'label';
 IF v_sanction THEN
  v_enemy := bs_v98_sanction_foe(p_snap, v_tm, v_key);
 ELSE
  v_enemy := (bs_make_enemy(p_snap, v_a, v_kind = '海军巡逻', v_T, 0, v_mult, '{}'::jsonb))->'enemy';
 END IF;
 RETURN jsonb_build_object('enc', jsonb_build_object(
  'kind', v_kind, 'T', v_T, 'tier', v_key, 'tierMult', v_mult, 'tierLabel', v_label,
  'easyOut', (v_loss >= 3 AND NOT v_sanction),
  'espeed', CASE WHEN v_kind = '海军巡逻' THEN 6.0 WHEN v_kind = '劫掠' THEN 5.8 ELSE 4.5 END,
  'left', 30000, 'at', (extract(epoch FROM now()) * 1000)::bigint, 'pinned', v_pinned,
  'sanction', CASE WHEN v_sanction THEN true ELSE NULL END,
  'enemy', v_enemy));
END $function$;$v98s19$;
  EXECUTE $v98s20$CREATE OR REPLACE FUNCTION public.bs_encounter(p_token text, p_rev bigint, p_snap jsonb, p_src text, p_wx integer, p_pinned boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; v_day text; v_today date; v_mkt jsonb; v_snap jsonb; v_gen jsonb; v_enc jsonb; v_cols jsonb;
 v_newrev bigint; v_hasenc boolean; v_kind text; v_tm jsonb; v_genin jsonb;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
 IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
 v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today);
 IF p_rev IS DISTINCT FROM a.rev THEN
  RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END);
 END IF;
 v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day, 'lastReport', 'null'::jsonb);
 /* V98：生成遭遇时把船队合并结果（bs_team_merge）随 __tm 传入，供制裁舰镜像整支舰队 / 并队基准；不落库 */
 v_tm := bs_team_merge(a.name, v_snap);
 v_genin := v_snap || jsonb_build_object('__tm', v_tm);
 v_gen := bs_gen_encounter(v_genin, coalesce(p_src, 'arrive'), coalesce(p_wx, 0), coalesce(p_pinned, false));
 v_enc := v_gen -> 'enc';
 v_hasenc := v_enc IS NOT NULL AND jsonb_typeof(v_enc) = 'object';
 IF v_hasenc THEN
  v_kind := v_enc ->> 'kind';
  v_snap := jsonb_set(v_snap, '{encounter}', v_enc, true);
  v_snap := jsonb_set(v_snap, '{encounterKind}', to_jsonb(v_kind), true);
  v_snap := jsonb_set(v_snap, '{page}', to_jsonb('battle'::text), true);
 END IF;
 v_cols := bs_cols(v_snap);
 UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1, gold = (v_cols->>'gold')::bigint, rep = (v_cols->>'rep')::int,
  bounty = (v_cols->>'bounty')::int, crew = (v_cols->>'crew')::int, port = v_cols->>'port', state_code = v_cols->>'sc',
  power = (v_cols->>'power')::int, captain_tier = (v_cols->>'tier')::int, garrison_port = v_cols->>'gp',
  hurt_until = CASE WHEN v_cols->>'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols->>'hurt_ms')::bigint / 1000.0) END,
  mkt = v_mkt, mkt_day = v_today,
  enc = CASE WHEN v_hasenc THEN v_enc ELSE NULL END,
  enc_id = CASE WHEN v_hasenc THEN ('e' || (a.enc_seq + 1)::text) ELSE NULL END,
  enc_at = CASE WHEN v_hasenc THEN now() ELSE NULL END,
  enc_seq = a.enc_seq + 1, updated_at = now(), last_seen_at = now()
 WHERE name = a.name RETURNING rev INTO v_newrev;
 RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'enc', v_enc, 'day', v_day, 'mkt', v_mkt);
END $function$;$v98s20$;
  EXECUTE $v98s21$CREATE OR REPLACE FUNCTION public.bs_skirmish(p_snap jsonb, p_ev jsonb, p_n integer, p_shipf double precision, p_foe jsonb, p_now bigint)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public'
AS $function$
DECLARE bf jsonb; roster jsonb; fit int; sf double precision; mor double precision; man double precision;
 v_team boolean := false; v_eff double precision; v_nogold boolean := coalesce((p_ev ->> '__noGold')::boolean, false);
 foe jsonb; crew jsonb; a bigint; r double precision; j int; lid text;
 rep jsonb; kind text; no_b boolean; ticks int; snap jsonb; stats jsonb;
 xpn int; c int := 0; ready int := 0; newcrew jsonb; vm jsonb; e_tier int; e_max int; xpneed numeric;
 g numeric; repv numeric; dur numeric; morv numeric;
 v_gold numeric; v_gl numeric := 0; v_cz jsonb; v_txt text; v_rep0 numeric; v_rl numeric;
BEGIN
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap -> 'heroes') = 'array' THEN p_snap -> 'heroes' ELSE '[]'::jsonb END);
 SELECT coalesce(jsonb_agg(z || jsonb_build_object('buff', coalesce((bf ->> 'power')::double precision, 0))), '[]'::jsonb) INTO roster
   FROM jsonb_array_elements(coalesce(p_snap -> 'crew', '[]'::jsonb)) z;
 fit := bs_fit_count(roster);
 sf := bs_ship_factor((p_snap -> 'ship' ->> 'dur')::double precision, (p_snap -> 'ship' ->> 'maxdur')::double precision,
   (p_snap -> 'ship' ->> 'cannon')::double precision, (p_snap -> 'ship' ->> 'armor')::double precision);
 mor := coalesce(bs_num(p_snap ->> 'morale'), 50) + coalesce((bf ->> 'morale')::double precision, 0);
 man := (p_snap -> 'ship' ->> 'speed')::double precision * 0.6 + coalesce((bf ->> 'maneuver')::double precision, 0);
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
 kind := rep -> 'kind'; no_b := (kind = '敌方撤离'); ticks := coalesce((rep ->> 'ticks')::int, 0);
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
  /* V98 战败统一罚则：被抢 15% 金币（封顶 300；被海军/猎人押走传 __noGold 跳过）、被夺 25% 货、名望 −10%（至少 5） */
  IF NOT v_nogold THEN
   v_gold := GREATEST(0, bs_num(snap ->> 'gold'));
   v_gl := LEAST(300, floor(v_gold * 0.15));
   IF v_gl > 0 THEN
    snap := jsonb_set(snap, '{gold}', to_jsonb(GREATEST(0, v_gold - v_gl)), true);
    snap := bs_logadd(snap, '战败被抢 ' || v_gl::bigint || ' 金', 'b');
   END IF;
  END IF;
  v_cz := bs_v98_seize_cargo(snap, 0.25);
  snap := v_cz -> 'snap';
  IF coalesce((v_cz ->> 'lost')::int, 0) > 0 THEN
   SELECT string_agg(k || '×' || (v_cz -> 'out' ->> k), ' / ') INTO v_txt FROM jsonb_object_keys(v_cz -> 'out') k;
   snap := bs_logadd(snap, '战败被夺货：' || v_txt || '（共 ' || (v_cz ->> 'lost') || ' 件）', 'b');
  END IF;
  v_rep0 := GREATEST(0, bs_num(snap ->> 'rep'));
  IF v_rep0 > 0 THEN
   v_rl := LEAST(v_rep0, GREATEST(5, round(v_rep0 * 0.10)));
   IF v_rl > 0 THEN
    snap := jsonb_set(snap, '{rep}', to_jsonb(v_rep0 - v_rl), true);
    snap := bs_logadd(snap, '战败折名望 −' || v_rl::bigint || '（声望 ' || (v_rep0 - v_rl)::bigint || '）', 'b');
   END IF;
  END IF;
  dur := GREATEST(10, coalesce((snap -> 'ship' ->> 'dur')::double precision, 100) - 8);
  snap := jsonb_set(snap, '{ship,dur}', to_jsonb(dur), true);
  morv := GREATEST(20, coalesce(bs_num(snap ->> 'morale'), 50) - 6);
  snap := jsonb_set(snap, '{morale}', to_jsonb(morv), true);
  snap := jsonb_set(snap, '{lossStreak}', to_jsonb(coalesce((snap ->> 'lossStreak')::int, 0) + 1), true);
  snap := bs_logadd(snap, '海上冲突战败，耐久 −8、士气 −6', 'b');
 ELSIF no_b THEN
  snap := bs_logadd(snap, '海上冲突：对方抢先脱离，未接战', 'g');
 ELSE
  stats := jsonb_set(stats, '{wins}', to_jsonb(coalesce((stats ->> 'wins')::int, 0) + 1), true);
  snap := jsonb_set(snap, '{lossStreak}', '0'::jsonb, true);
  g := GREATEST(2, bs_jsround(2::double precision));
  repv := coalesce(bs_num(snap ->> 'rep'), 0) + g;
  snap := jsonb_set(snap, '{rep}', to_jsonb(repv), true);
  snap := bs_logadd(snap, '海上冲突 ' || kind || ' · ' || ticks || ' 回合 · 声望 +' || g::bigint, 'g');
 END IF;
 snap := jsonb_set(snap, '{stats}', stats, true);
 RETURN jsonb_build_object('snap', snap, 'rep', rep);
END $function$;$v98s21$;
  EXECUTE $v98s22$CREATE OR REPLACE FUNCTION public.bs_dispo(p_token text, p_target text, p_mode text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE;
 v_tname text := btrim(coalesce(p_target, '')); v_mode text := CASE WHEN p_mode = 'jail' THEN 'jail' ELSE 'release' END;
 v_sen int; v_rep bigint; v_bounty bigint; v_myrev bigint; v_trev bigint; v_home text; v_tsnap jsonb; v_raid_at timestamptz;
 v_mygold bigint; v_myrep bigint; v_mybounty bigint; v_tb bigint; v_reward bigint := 0; v_rg int := 0; v_clear int := 0;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF v_tname = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
 IF a.name < v_tname THEN
  PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
 ELSE
  PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
  PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
 END IF;
 SELECT * INTO a FROM bs_accounts WHERE name = a.name;
 SELECT * INTO t FROM bs_accounts WHERE name = v_tname;
 IF t.name IS NULL OR t.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
 /* V98 安全：处置权必须来自今天真实打赢对方的一场 bs_raid（释放 / 押走共用一次，堵住直连 bs_dispo 反复领赏刷名望） */
 SELECT max(l.created_at) INTO v_raid_at FROM bs_ledger l
  WHERE l.kind = 'raid' AND l.from_name = a.name AND l.to_name = v_tname
    AND l.created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')
    AND coalesce(l.payload ->> 'won', 'true') <> 'false';
 IF v_raid_at IS NULL THEN
  RETURN jsonb_build_object('ok', false, 'msg', '没有可处置的战果：需先在海上打赢对方（黑吃黑）');
 END IF;
 IF EXISTS (SELECT 1 FROM bs_events e WHERE e.from_name = a.name AND e.to_name = v_tname
     AND e.kind IN ('dispo_release', 'dispo_jail') AND e.created_at >= v_raid_at) THEN
  RETURN jsonb_build_object('ok', false, 'msg', '这场战果已经处置过了');
 END IF;
 v_rep := GREATEST(0, round(bs_num(a.snap ->> 'rep'))::bigint);
 v_bounty := GREATEST(0, round(bs_num(a.snap ->> 'bounty'))::bigint);
 v_mygold := GREATEST(0, round(bs_num(a.snap ->> 'gold'))::bigint);
 IF v_mode = 'release' THEN
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{rep}', to_jsonb(v_rep + 2)), rep = LEAST(999999999, a.rep + 2),
   rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'dispo_release', a.name, '{}'::jsonb);
  RETURN jsonb_build_object('ok', true, 'mode', 'release', 'myRev', v_myrev, 'myRep', v_rep + 2, 'myGold', v_mygold, 'myBounty', v_bounty);
 END IF;
 IF jsonb_typeof(t.snap -> 'jail') = 'object' THEN
  RETURN jsonb_build_object('ok', true, 'mode', 'jail', 'already', true, 'myRev', a.rev, 'myGold', v_mygold, 'myRep', v_rep, 'myBounty', v_bounty);
 END IF;
 v_tb := GREATEST(0, round(bs_num(t.snap ->> 'bounty'))::bigint);
 v_sen := LEAST(240, GREATEST(30, 30 + round(bs_num(t.snap ->> 'bounty'))::int * 2));
 v_home := coalesce(nullif(t.snap ->> 'port', ''), '黑帆港');
 IF v_home NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_home := '黑帆港'; END IF;
 /* V98：押走重犯（悬赏 ≥80）→ 领赏 40+悬赏×4 封顶 500、名望 +5、本次不加通缉；<80 保持旧规（通缉 +8）。
    不论赏格，被押入地牢的真人悬赏都按 20%–25% 洗白（封 25–80 点）。 */
 IF v_tb >= 80 THEN
  v_reward := LEAST(500, 40 + v_tb * 4);
  v_rg := 5;
 END IF;
 v_clear := bs_v98_wanted_clear(v_tb);
 v_tsnap := jsonb_set(t.snap, '{jail}', jsonb_build_object('sentence', v_sen,
   'until', (extract(epoch FROM now()) * 1000)::bigint + v_sen * 1000, 'home', v_home,
   'wanted', v_tb, 'clear', v_clear), true);
 v_tsnap := jsonb_set(v_tsnap, '{bounty}', to_jsonb(GREATEST(0, v_tb - v_clear)), true);
 UPDATE bs_accounts SET snap = v_tsnap, state_code = 'jail', port = v_home, bounty = GREATEST(0, v_tb - v_clear)::int,
  rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
 IF v_reward > 0 THEN
  v_myrep := v_rep + v_rg;
  v_mygold := LEAST(999999999, v_mygold + v_reward);
  v_mybounty := v_bounty;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(a.snap, '{gold}', to_jsonb(v_mygold)), '{rep}', to_jsonb(v_myrep)),
   gold = v_mygold, rep = LEAST(999999999, v_myrep::int), rev = a.rev + 1, last_seen_at = now(), updated_at = now()
   WHERE name = a.name RETURNING rev INTO v_myrev;
 ELSE
  v_myrep := v_rep;
  v_mybounty := LEAST(999999999, v_bounty + 8);
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{bounty}', to_jsonb(v_mybounty)), bounty = LEAST(999999999, a.bounty + 8),
   rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
 END IF;
 INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'dispo_jail', a.name,
  jsonb_build_object('sentence', v_sen, 'cleared', v_clear, 'reward', v_reward));
 RETURN jsonb_build_object('ok', true, 'mode', 'jail', 'sentence', v_sen, 'myRev', v_myrev, 'myGold', v_mygold,
  'myRep', v_myrep, 'myBounty', v_mybounty, 'reward', v_reward, 'repGain', v_rg, 'cleared', v_clear,
  'targetBounty', GREATEST(0, v_tb - v_clear), 'targetRev', v_trev);
END $function$;$v98s22$;
  EXECUTE $v98s23$CREATE OR REPLACE FUNCTION public.bs_world(p_token text, p_port text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE a bs_accounts%ROWTYPE; v_port text; v_ev jsonb; v_top jsonb; v_bounty jsonb; v_here jsonb; v_sea jsonb; v_gar jsonb; v_jails jsonb; v_online int;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
 v_port := CASE WHEN p_port IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN p_port ELSE NULL END;
 SELECT coalesce(jsonb_agg(e), '[]'::jsonb) INTO v_ev FROM (
  SELECT jsonb_build_object('id', id, 'kind', kind, 'from', from_name, 'payload', payload, 'at', floor(extract(epoch from created_at) * 1000)::bigint) e
  FROM bs_events WHERE to_name = a.name AND NOT seen ORDER BY id DESC LIMIT 20) t;
 UPDATE bs_events SET seen = true WHERE to_name = a.name AND NOT seen AND id IN (SELECT (x ->> 'id')::bigint FROM jsonb_array_elements(v_ev) x);
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.rep DESC, t.created_at ASC), '[]'::jsonb) INTO v_top
  FROM (SELECT * FROM bs_accounts ORDER BY rep DESC, created_at ASC LIMIT 20) t;
 /* V98：通缉榜 = 悬赏 ≥80 的真人，按悬赏降序，封顶 50 条（酒馆与风云榜共用） */
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.bounty DESC, t.name ASC), '[]'::jsonb) INTO v_bounty
  FROM (SELECT * FROM bs_accounts WHERE bounty >= 80 ORDER BY bounty DESC, name ASC LIMIT 50) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_here
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND port = v_port AND state_code = 'port' AND last_seen_at > now() - interval '30 minutes' ORDER BY name ASC LIMIT 40) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_sea
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code IN ('sail', 'voyage') AND last_seen_at > now() - interval '10 minutes'
   AND jsonb_typeof(snap -> 'voyage') = 'object' AND snap -> 'voyage' ->> 'to' IS NOT NULL ORDER BY name ASC LIMIT 40) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_gar
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND garrison_port IS NOT NULL AND state_code = 'port' AND last_seen_at > now() - interval '3 days' ORDER BY name ASC LIMIT 20) t;
 SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_jails
  FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code = 'jail' AND last_seen_at > now() - interval '3 days' ORDER BY name ASC LIMIT 40) t;
 SELECT count(*) INTO v_online FROM bs_accounts WHERE last_seen_at > now() - interval '5 minutes';
 RETURN jsonb_build_object('ok', true, 'rev', a.rev, 'name', a.name, 'top', v_top, 'bounty', v_bounty, 'here', v_here, 'sea', v_sea,
  'garrisons', v_gar, 'jails', v_jails, 'online', v_online, 'events', v_ev);
END $function$;$v98s23$;
  /* patch bs_fight */
  v_def := pg_get_functiondef('public.bs_fight'::regproc);
  IF (length(v_def) - length(replace(v_def, $vfo0$ v_dur numeric; v_sen int; v_clear int; v_wanted int; v_jail jsonb; v_port text; v_page text;$vfo0$, ''))) / length($vfo0$ v_dur numeric; v_sen int; v_clear int; v_wanted int; v_jail jsonb; v_port text; v_page text;$vfo0$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #0 count != 1'; END IF;
  v_def := replace(v_def, $vfo0$ v_dur numeric; v_sen int; v_clear int; v_wanted int; v_jail jsonb; v_port text; v_page text;$vfo0$, $vfn0$ v_dur numeric; v_sen int; v_clear int; v_wanted int; v_jail jsonb; v_port text; v_page text;
 v_rl numeric; v_rep0 numeric; v_v98ge numeric;$vfn0$);
  IF (length(v_def) - length(replace(v_def, $vfo1$ IF v_kind_r = '战败' THEN
  v_dur := GREATEST(10, coalesce((snap->'ship'->>'dur')::double precision, 100) - 15);$vfo1$, ''))) / length($vfo1$ IF v_kind_r = '战败' THEN
  v_dur := GREATEST(10, coalesce((snap->'ship'->>'dur')::double precision, 100) - 15);$vfo1$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #1 count != 1'; END IF;
  v_def := replace(v_def, $vfo1$ IF v_kind_r = '战败' THEN
  v_dur := GREATEST(10, coalesce((snap->'ship'->>'dur')::double precision, 100) - 15);$vfo1$, $vfn1$ IF v_kind_r = '战败' THEN
  /* V98 战败统一罚则：被抢 15% 金币封顶 300（被海军/缉盗舰押走只走赎金不重复抢金；货已在上方被夺 25%）、名望 −10%（至少 5） */
  IF v_enc_kind <> '海军巡逻' THEN
   v_v98ge := LEAST(300, floor(GREATEST(0, v_gold) * 0.15));
   IF v_v98ge > 0 THEN
    v_gold := GREATEST(0, v_gold - v_v98ge);
    snap := bs_logadd(snap, '战败被抢 ' || v_v98ge::bigint || ' 金', 'b');
   END IF;
  END IF;
  v_rep0 := GREATEST(0, bs_num(snap->>'rep'));
  IF v_rep0 > 0 THEN
   v_rl := LEAST(v_rep0, GREATEST(5, round(v_rep0 * 0.10)));
   IF v_rl > 0 THEN
    v_rep_g := GREATEST(0, v_rep_g - v_rl);
    snap := bs_logadd(snap, '战败折名望 −' || v_rl::bigint || '（声望 ' || bs_jsround(v_rep_g)::bigint || '）', 'b');
   END IF;
  END IF;
  v_rep := jsonb_set(v_rep, '{pen}', jsonb_build_object('gold', coalesce(v_v98ge, 0)::int, 'rep', coalesce(v_rl, 0)::int,
   'repBefore', GREATEST(0, bs_jsround(v_rep0))::int, 'repAfter', GREATEST(0, bs_jsround(v_rep0 - coalesce(v_rl, 0)))::int, 'cargo', v_lost), true);
  v_dur := GREATEST(10, coalesce((snap->'ship'->>'dur')::double precision, 100) - 15);$vfn1$);
  IF (length(v_def) - length(replace(v_def, $vfo2$  v_wanted := GREATEST(0, bs_jsround(v_bounty_g))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted))))::int;
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)))::int;
  snap := jsonb_set(snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_bounty_g := GREATEST(0, v_wanted - v_clear);$vfo2$, ''))) / length($vfo2$  v_wanted := GREATEST(0, bs_jsround(v_bounty_g))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted))))::int;
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)))::int;
  snap := jsonb_set(snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_bounty_g := GREATEST(0, v_wanted - v_clear);$vfo2$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #2 count != 1'; END IF;
  v_def := replace(v_def, $vfo2$  v_wanted := GREATEST(0, bs_jsround(v_bounty_g))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted))))::int;
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)))::int;
  snap := jsonb_set(snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_bounty_g := GREATEST(0, v_wanted - v_clear);$vfo2$, $vfn2$  /* V98：坐牢再折名望 10%（至少 5）；洗白 20%–25%（每次随机，封 25–80） */
  v_rep0 := GREATEST(0, v_rep_g);
  IF v_rep0 > 0 THEN
   v_rl := LEAST(v_rep0, GREATEST(5, round(v_rep0 * 0.10)));
   IF v_rl > 0 THEN
    v_rep_g := GREATEST(0, v_rep_g - v_rl);
    snap := bs_logadd(snap, '坐牢折名望 −' || v_rl::bigint, 'b');
   END IF;
  END IF;
  v_wanted := GREATEST(0, bs_jsround(v_bounty_g))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted)))::int);
  v_clear := bs_v98_wanted_clear(v_wanted);
  snap := jsonb_set(snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_bounty_g := GREATEST(0, v_wanted - v_clear);$vfn2$);
  IF (length(v_def) - length(replace(v_def, $vft0$ v_T := GREATEST(0, LEAST(6, coalesce((e->>'T')::int, 0)));$vft0$, ''))) / length($vft0$ v_T := GREATEST(0, LEAST(6, coalesce((e->>'T')::int, 0)));$vft0$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #T count != 1'; END IF;
  v_def := replace(v_def, $vft0$ v_T := GREATEST(0, LEAST(6, coalesce((e->>'T')::int, 0)));$vft0$, $vft1$ v_T := GREATEST(0, LEAST(36, coalesce((e->>'T')::int, 0)));$vft1$);
  /* V98：云端战利品 / 声望 / 经验随档系数与客户端一致（0.025 / 0.03 / 0.017；档位 0–36） */
  IF (length(v_def) - length(replace(v_def, $vfc0$ * (1 + 0.12 * v_T) * v_tm));$vfc0$, ''))) / length($vfc0$ * (1 + 0.12 * v_T) * v_tm));$vfc0$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #L count != 1'; END IF;
  v_def := replace(v_def, $vfc0$ * (1 + 0.12 * v_T) * v_tm));$vfc0$, $vfc1$ * (1 + 0.025 * v_T) * v_tm));$vfc1$);
  IF (length(v_def) - length(replace(v_def, $vfc2$ v_rrep := GREATEST(2, bs_jsround(v_rg * (1 + 0.15 * v_T)));$vfc2$, ''))) / length($vfc2$ v_rrep := GREATEST(2, bs_jsround(v_rg * (1 + 0.15 * v_T)));$vfc2$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #R count != 1'; END IF;
  v_def := replace(v_def, $vfc2$ v_rrep := GREATEST(2, bs_jsround(v_rg * (1 + 0.15 * v_T)));$vfc2$, $vfc3$ v_rrep := GREATEST(2, bs_jsround(v_rg * (1 + 0.03 * v_T)));$vfc3$);
  IF (length(v_def) - length(replace(v_def, $vfc4$ v_xpg := bs_jsround(v_xpg * (1 + 0.1 * v_T));$vfc4$, ''))) / length($vfc4$ v_xpg := bs_jsround(v_xpg * (1 + 0.1 * v_T));$vfc4$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_fight anchor #X count != 1'; END IF;
  v_def := replace(v_def, $vfc4$ v_xpg := bs_jsround(v_xpg * (1 + 0.1 * v_T));$vfc4$, $vfc5$ v_xpg := bs_jsround(v_xpg * (1 + 0.017 * v_T));$vfc5$);
  IF position('jsonb_set(v_rep, ''{pen}''' in v_def) = 0 OR position('0.025 * v_T' in v_def) = 0 OR position('0.03 * v_T' in v_def) = 0 OR position('0.017 * v_T' in v_def) = 0
     OR position('LEAST(36, coalesce((e->>''T'')::int, 0))' in v_def) = 0
     OR position('0.12 * v_T' in v_def) > 0 OR position('0.15 * v_T' in v_def) > 0 OR position('0.1 * v_T' in v_def) > 0
     OR position('LEAST(6, coalesce((e->>''T'')::int, 0))' in v_def) > 0
     THEN RAISE EXCEPTION 'V98PATCH bs_fight post-check failed'; END IF;
  EXECUTE v_def;
  /* patch bs_vevent */
  v_def := pg_get_functiondef('public.bs_vevent'::regproc);
  IF (length(v_def) - length(replace(v_def, $vvo0$ v_ti jsonb; v_label text; v_key text; v_Tn int; v_t0 int; v_rt int; v_wtcard int; v_loss int;$vvo0$, ''))) / length($vvo0$ v_ti jsonb; v_label text; v_key text; v_Tn int; v_t0 int; v_rt int; v_wtcard int; v_loss int;$vvo0$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #0 count != 1'; END IF;
  v_def := replace(v_def, $vvo0$ v_ti jsonb; v_label text; v_key text; v_Tn int; v_t0 int; v_rt int; v_wtcard int; v_loss int;$vvo0$, $vvn0$ v_ti jsonb; v_label text; v_key text; v_Tn int; v_t0 int; v_rt int; v_wtcard int; v_loss int;
 v_tv double precision; v_rl numeric; v_rep0 numeric;$vvn0$);
  IF (length(v_def) - length(replace(v_def, $vvo1$ v_rt := floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 40.0)::int;$vvo1$, ''))) / length($vvo1$ v_rt := floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 40.0)::int;$vvo1$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #1 count != 1'; END IF;
  v_def := replace(v_def, $vvo1$ v_rt := floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 40.0)::int;$vvo1$, $vvn1$ v_rt := GREATEST(0, LEAST(36, floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 40.0)::int));$vvn1$);
  IF (length(v_def) - length(replace(v_def, $vvo2$  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 4, 0.7, NULL, v_now);$vvo2$, ''))) / length($vvo2$  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 4, 0.7, NULL, v_now);$vvo2$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #2 count != 1'; END IF;
  v_def := replace(v_def, $vvo2$  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 4, 0.7, NULL, v_now);$vvo2$, $vvn2$  v_ti := bs_foe_tier(v_fit, v_loss, '劫掠', v_rt, bs_seed_for('evfoe|' || v_seed || '|' || v_salt));
  v_foe := bs_v98_foe(v_rt, (v_ti ->> 'mult')::double precision);
  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 4, 0.7, v_foe, v_now);$vvn2$);
  IF (length(v_def) - length(replace(v_def, $vvo3$  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 8, 0.9, NULL, v_now);$vvo3$, ''))) / length($vvo3$  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 8, 0.9, NULL, v_now);$vvo3$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #3 count != 1'; END IF;
  v_def := replace(v_def, $vvo3$  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 8, 0.9, NULL, v_now);$vvo3$, $vvn3$  v_ti := bs_foe_tier(v_fit, v_loss, '商队', v_rt, bs_seed_for('evfoe|' || v_seed || '|' || v_salt));
  v_foe := bs_v98_foe(v_rt, (v_ti ->> 'mult')::double precision);
  v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 8, 0.9, v_foe, v_now);$vvn3$);
  IF (length(v_def) - length(replace(v_def, $vvo4$  v_t0 := GREATEST(0, LEAST(6, (v_rt + floor(floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0)) / 25.0) * 0.4)::int) - CASE WHEN v_loss >= 2 THEN 1 ELSE 0 END));
  v_pirate := coalesce(v_p ->> 'kind', '') IN ('raider','pirate');
  IF v_pirate THEN
   v_Tn := GREATEST(0, LEAST(6, v_t0 + floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 120.0)::int));
  ELSE
   v_Tn := v_t0;
  END IF;$vvo4$, ''))) / length($vvo4$  v_t0 := GREATEST(0, LEAST(6, (v_rt + floor(floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0)) / 25.0) * 0.4)::int) - CASE WHEN v_loss >= 2 THEN 1 ELSE 0 END));
  v_pirate := coalesce(v_p ->> 'kind', '') IN ('raider','pirate');
  IF v_pirate THEN
   v_Tn := GREATEST(0, LEAST(6, v_t0 + floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 120.0)::int));
  ELSE
   v_Tn := v_t0;
  END IF;$vvo4$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #4 count != 1'; END IF;
  v_def := replace(v_def, $vvo4$  v_t0 := GREATEST(0, LEAST(6, (v_rt + floor(floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0)) / 25.0) * 0.4)::int) - CASE WHEN v_loss >= 2 THEN 1 ELSE 0 END));
  v_pirate := coalesce(v_p ->> 'kind', '') IN ('raider','pirate');
  IF v_pirate THEN
   v_Tn := GREATEST(0, LEAST(6, v_t0 + floor(GREATEST(0, coalesce(bs_num(v_snap ->> 'rep'), 0)) / 120.0)::int));
  ELSE
   v_Tn := v_t0;
  END IF;$vvo4$, $vvn4$  /* V98：事件敌兵一律按名望绝对档 T（0–36）生成；NPC 身份船系数/士气不再参与锚定 */
  v_t0 := GREATEST(0, LEAST(36, v_rt));
  v_pirate := coalesce(v_p ->> 'kind', '') IN ('raider','pirate');
  v_Tn := v_t0;$vvn4$);
  IF (length(v_def) - length(replace(v_def, $vvo5$   v_foe := (bs_make_enemy(v_snap, bs_seed_for('npcfoe|' || v_seed || '|' || v_salt), true, v_t0, v_pa, (v_ti ->> 'mult')::double precision,
     jsonb_build_object('shipF', coalesce(NULLIF((v_p ->> 'shipF')::double precision, 0), 0.9),
       'morale', coalesce(NULLIF((v_p ->> 'morale')::double precision, 0), 50),
       'man', coalesce(NULLIF((v_p ->> 'maneuver')::double precision, 0), 4.2)))) -> 'enemy';
   v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);$vvo5$, ''))) / length($vvo5$   v_foe := (bs_make_enemy(v_snap, bs_seed_for('npcfoe|' || v_seed || '|' || v_salt), true, v_t0, v_pa, (v_ti ->> 'mult')::double precision,
     jsonb_build_object('shipF', coalesce(NULLIF((v_p ->> 'shipF')::double precision, 0), 0.9),
       'morale', coalesce(NULLIF((v_p ->> 'morale')::double precision, 0), 50),
       'man', coalesce(NULLIF((v_p ->> 'maneuver')::double precision, 0), 4.2)))) -> 'enemy';
   v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);$vvo5$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #5 count != 1'; END IF;
  v_def := replace(v_def, $vvo5$   v_foe := (bs_make_enemy(v_snap, bs_seed_for('npcfoe|' || v_seed || '|' || v_salt), true, v_t0, v_pa, (v_ti ->> 'mult')::double precision,
     jsonb_build_object('shipF', coalesce(NULLIF((v_p ->> 'shipF')::double precision, 0), 0.9),
       'morale', coalesce(NULLIF((v_p ->> 'morale')::double precision, 0), 50),
       'man', coalesce(NULLIF((v_p ->> 'maneuver')::double precision, 0), 4.2)))) -> 'enemy';
   v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);$vvo5$, $vvn5$   v_foe := (bs_make_enemy(v_snap, bs_seed_for('npcfoe|' || v_seed || '|' || v_salt), true, v_t0, v_pa, (v_ti ->> 'mult')::double precision,
     jsonb_build_object('shipF', coalesce(NULLIF((v_p ->> 'shipF')::double precision, 0), 0.9),
       'morale', coalesce(NULLIF((v_p ->> 'morale')::double precision, 0), 50),
       'man', coalesce(NULLIF((v_p ->> 'maneuver')::double precision, 0), 4.2)))) -> 'enemy';
   v_repb := bs_skirmish(v_snap, (CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END) || jsonb_build_object('__noGold', true), 0, 0, v_foe, v_now);$vvn5$);
  IF (length(v_def) - length(replace(v_def, $vvo6$  v_ti := bs_foe_tier(v_fit, v_loss, 'navyCard', v_wtcard, bs_seed_for('navycardtier|' || v_seed || '|' || v_salt));$vvo6$, ''))) / length($vvo6$  v_ti := bs_foe_tier(v_fit, v_loss, 'navyCard', v_wtcard, bs_seed_for('navycardtier|' || v_seed || '|' || v_salt));$vvo6$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #6 count != 1'; END IF;
  v_def := replace(v_def, $vvo6$  v_ti := bs_foe_tier(v_fit, v_loss, 'navyCard', v_wtcard, bs_seed_for('navycardtier|' || v_seed || '|' || v_salt));$vvo6$, $vvn6$  v_tv := bs_v98_tier_of_power(bs_v98_navy_power(GREATEST(0, coalesce(bs_num(v_snap ->> 'bounty'), 0))));
  v_ti := bs_foe_tier(v_fit, v_loss, 'navyCard', ROUND(v_tv)::int, bs_seed_for('navycardtier|' || v_seed || '|' || v_salt));$vvn6$);
  IF (length(v_def) - length(replace(v_def, $vvo7$    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_pc := bs_retreat_chance(v_pa,$vvo7$, ''))) / length($vvo7$    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_pc := bs_retreat_chance(v_pa,$vvo7$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #7 count != 1'; END IF;
  v_def := replace(v_def, $vvo7$    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_pc := bs_retreat_chance(v_pa,$vvo7$, $vvn7$    v_foe := bs_navycard_foe(CASE WHEN v_team THEN v_snap || jsonb_build_object('__tm', v_tmerge) ELSE v_snap END, v_seed, v_ti);
    v_pc := bs_retreat_chance(v_pa,$vvn7$);
  IF (length(v_def) - length(replace(v_def, $vvo8$     v_enc_gen := bs_gen_encounter(v_snap, 'navyfoe', v_wx, true);
     v_enc := v_enc_gen -> 'enc';$vvo8$, ''))) / length($vvo8$     v_enc_gen := bs_gen_encounter(v_snap, 'navyfoe', v_wx, true);
     v_enc := v_enc_gen -> 'enc';$vvo8$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #8 count != 1'; END IF;
  /* V98FIX：被咬住 = 同一张缉盗舰卡（同档 / 同敌兵；悬赏 ≥570 仍是制裁镜像），不再另抽一张普通巡逻舰（连同下一行 v_enc := v_enc_gen->'enc' 一起替换，避免 v_enc 被空值覆盖） */
  v_def := replace(v_def, $vvo8$     v_enc_gen := bs_gen_encounter(v_snap, 'navyfoe', v_wx, true);
     v_enc := v_enc_gen -> 'enc';$vvo8$, $vvn8$     v_enc := jsonb_build_object('kind', '海军巡逻', 'T', ROUND(v_tv)::int, 'tier', v_key,
      'tierMult', coalesce((v_ti ->> 'mult')::double precision, 1), 'tierLabel', v_label,
      'easyOut', false, 'espeed', 6.0, 'left', 30000, 'at', v_now, 'pinned', true,
      'sanction', CASE WHEN coalesce(bs_num(v_snap ->> 'bounty'), 0) >= 570 THEN true ELSE NULL END,
      'enemy', v_foe);$vvn8$);
  IF (length(v_def) - length(replace(v_def, $vvo9$     v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
     v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind';
     IF v_kind = '战败' THEN
      v_msg := '逃跑没赌中（士气 −4），没打过' || v_hn || '，被押去官府领赏';$vvo9$, ''))) / length($vvo9$     v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
     v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind';
     IF v_kind = '战败' THEN
      v_msg := '逃跑没赌中（士气 −4），没打过' || v_hn || '，被押去官府领赏';$vvo9$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #9 count != 1'; END IF;
  v_def := replace(v_def, $vvo9$     v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
     v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind';
     IF v_kind = '战败' THEN
      v_msg := '逃跑没赌中（士气 −4），没打过' || v_hn || '，被押去官府领赏';$vvo9$, $vvn9$     v_repb := bs_skirmish(v_snap, (CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END) || jsonb_build_object('__noGold', true), 0, 0, v_foe, v_now);
     v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind';
     IF v_kind = '战败' THEN
      v_msg := '逃跑没赌中（士气 −4），没打过' || v_hn || '，被押去官府领赏';$vvn9$);
  IF (length(v_def) - length(replace(v_def, $vvo10$    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');$vvo10$, ''))) / length($vvo10$    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');$vvo10$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #10 count != 1'; END IF;
  v_def := replace(v_def, $vvo10$    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');$vvo10$, $vvn10$    v_foe := bs_hunter_foe(v_snap, v_seed);
    v_repb := bs_skirmish(v_snap, (CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END) || jsonb_build_object('__noGold', true), 0, 0, v_foe, v_now);
    v_snap := v_repb -> 'snap'; v_kind := v_repb -> 'rep' ->> 'kind'; v_no := (v_kind = '敌方撤离');$vvn10$);
  IF (length(v_def) - length(replace(v_def, $vvo11$    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);$vvo11$, ''))) / length($vvo11$    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);$vvo11$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #11 count != 1'; END IF;
  v_def := replace(v_def, $vvo11$    v_foe := bs_navycard_foe(v_snap, v_seed, v_ti);
    v_repb := bs_skirmish(v_snap, CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END, 0, 0, v_foe, v_now);$vvo11$, $vvn11$    v_foe := bs_navycard_foe(CASE WHEN v_team THEN v_snap || jsonb_build_object('__tm', v_tmerge) ELSE v_snap END, v_seed, v_ti);
    v_repb := bs_skirmish(v_snap, (CASE WHEN v_team THEN v_ev || jsonb_build_object('__tm', v_tmerge) ELSE v_ev END) || jsonb_build_object('__noGold', true), 0, 0, v_foe, v_now);$vvn11$);
  IF (length(v_def) - length(replace(v_def, $vvo12$  v_wanted := GREATEST(0, bs_jsround(bs_num(v_snap ->> 'bounty')))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted)))::int);
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)::int));
  v_snap := jsonb_set(v_snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(GREATEST(0, v_wanted - v_clear)), true);$vvo12$, ''))) / length($vvo12$  v_wanted := GREATEST(0, bs_jsround(bs_num(v_snap ->> 'bounty')))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted)))::int);
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)::int));
  v_snap := jsonb_set(v_snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(GREATEST(0, v_wanted - v_clear)), true);$vvo12$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_vevent anchor #12 count != 1'; END IF;
  v_def := replace(v_def, $vvo12$  v_wanted := GREATEST(0, bs_jsround(bs_num(v_snap ->> 'bounty')))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted)))::int);
  v_clear := GREATEST(25, LEAST(80, bs_jsround(v_wanted * 0.10)::int));
  v_snap := jsonb_set(v_snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(GREATEST(0, v_wanted - v_clear)), true);$vvo12$, $vvn12$  v_rep0 := GREATEST(0, bs_num(v_snap ->> 'rep'));
  IF v_rep0 > 0 THEN
   v_rl := LEAST(v_rep0, GREATEST(5, round(v_rep0 * 0.10)));
   IF v_rl > 0 THEN
    v_snap := jsonb_set(v_snap, '{rep}', to_jsonb(v_rep0 - v_rl), true);
    v_snap := bs_logadd(v_snap, '坐牢折名望 −' || v_rl::bigint, 'b');
   END IF;
  END IF;
  v_wanted := GREATEST(0, bs_jsround(bs_num(v_snap ->> 'bounty')))::int;
  v_sen := GREATEST(15, bs_jsround(LEAST(720, bs_jsround(60 + 4.2 * v_wanted)))::int);
  v_clear := bs_v98_wanted_clear(v_wanted);
  v_snap := jsonb_set(v_snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', v_now + v_sen * 1000, 'lastClick', 0, 'digs', 0,
    'wanted', v_wanted, 'surrender', false, 'clear', v_clear), true);
  v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(GREATEST(0, v_wanted - v_clear)), true);$vvn12$);
  IF position('''enemy'', v_foe);' in v_def) = 0 OR position('v_enc_gen ->' in v_def) > 0 OR position('bs_gen_encounter(v_snap, ''navyfoe''' in v_def) > 0
     THEN RAISE EXCEPTION 'V98PATCH bs_vevent post-check failed'; END IF;
  EXECUTE v_def;
  /* patch bs_raid：取消「同一目标每日一次」（黑吃黑 / 送大牢不限次；每次押走洗白悬赏，低于 80 即无赏金） */
  v_def := pg_get_functiondef('public.bs_raid'::regproc);
  IF (length(v_def) - length(replace(v_def, $vra0$IF EXISTS (SELECT 1 FROM bs_ledger WHERE kind = 'raid' AND from_name = a.name AND to_name = t.name AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')) THEN RETURN jsonb_build_object('ok', false, 'msg', '今日已经劫过这位船长，明日请早'); END IF;$vra0$, ''))) / length($vra0$IF EXISTS (SELECT 1 FROM bs_ledger WHERE kind = 'raid' AND from_name = a.name AND to_name = t.name AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')) THEN RETURN jsonb_build_object('ok', false, 'msg', '今日已经劫过这位船长，明日请早'); END IF;$vra0$) <> 1 THEN RAISE EXCEPTION 'V98PATCH bs_raid anchor #0 count != 1'; END IF;
  v_def := replace(v_def, $vra0$IF EXISTS (SELECT 1 FROM bs_ledger WHERE kind = 'raid' AND from_name = a.name AND to_name = t.name AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')) THEN RETURN jsonb_build_object('ok', false, 'msg', '今日已经劫过这位船长，明日请早'); END IF;$vra0$, '');
  IF position('今日已经劫过这位船长' in v_def) > 0 OR position('date_trunc' in v_def) > 0 OR position('INSERT INTO bs_ledger' in v_def) = 0 OR position('''won'', false' in v_def) = 0
     THEN RAISE EXCEPTION 'V98PATCH bs_raid post-check failed'; END IF;
  EXECUTE v_def;
END $v98patch$;
