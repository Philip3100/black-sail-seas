-- 黑帆海域 V87 云库增量（两处）：
--  (1) bs_shop_buy：商业街售出时同步店主快照的自店镜像（在线卖家轮询/重登后街面立即刷新）
--  (2) bs_make_enemy：遭遇/敌船锚定改用「不含士气的我方战力」，修正高士气生成敌人同步变强、反而吃亏的反向（V87 实测 135 场景×6 档：胜率随士气单调下降 → 修复后单调上升）
-- 依赖 V86（bs_shops / bs_shop_buy 已存在）；仅 CREATE OR REPLACE 两个函数，不改表与权限模型。

CREATE OR REPLACE FUNCTION public.bs_shop_buy(p_token text, p_rev bigint, p_snap jsonb, p_owner text, p_iid text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; s bs_shops%ROWTYPE;
 v_day text; v_today date; v_mkt jsonb; v_snap jsonb; v_owner text := btrim(coalesce(p_owner, '')); v_iid text := coalesce(p_iid, '');
 v_ix int := -1; v_item jsonb; v_price int; v_gold bigint; v_bag jsonb; v_left int; v_j int;
 v_tsnap jsonb; v_tgold bigint; v_tstats jsonb; v_newrev bigint; v_newiid text; v_cols jsonb; v_sitems jsonb; v_bought bigint;
 v_st jsonb; v_sg bigint; v_ss bigint;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
 IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
 IF v_owner = '' OR v_iid = '' THEN RETURN jsonb_build_object('ok', false, 'msg', '这家店已经不在街上了'); END IF;
 IF v_owner = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '不能买自己的商品'); END IF;
 v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today);
 IF p_rev IS DISTINCT FROM a.rev THEN
  RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END);
 END IF;
 -- 统一锁序：账号按名字序加锁（与 bs_gift 一致），再锁店铺行；bs_shop 仅锁店铺行，买自己的店已排除，避免死锁
 IF a.name < v_owner THEN
  PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  PERFORM 1 FROM bs_accounts WHERE name = v_owner FOR UPDATE;
 ELSE
  PERFORM 1 FROM bs_accounts WHERE name = v_owner FOR UPDATE;
  PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
 END IF;
 SELECT * INTO a FROM bs_accounts WHERE name = a.name;
 SELECT * INTO t FROM bs_accounts WHERE name = v_owner;
 IF t.name IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '这家店已经不在街上了'); END IF;
 IF p_rev IS DISTINCT FROM a.rev THEN
  RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END);
 END IF;
 SELECT * INTO s FROM bs_shops WHERE owner = v_owner FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '这家店已经不在街上了'); END IF;
 IF jsonb_array_length(s.items) > 0 THEN
  FOR v_j IN 0 .. (jsonb_array_length(s.items) - 1) LOOP
   IF (s.items -> v_j ->> 'iid') = v_iid THEN v_ix := v_j; v_item := s.items -> v_j; EXIT; END IF;
  END LOOP;
 END IF;
 IF v_ix < 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '这件商品已经下架了'); END IF;
 IF coalesce((v_item ->> 'stock')::int, 0) <= 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '已经售罄了'); END IF;
 v_price := GREATEST(1, LEAST(999, round(bs_num(v_item ->> 'price'))::int));
 v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day);
 v_gold := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap ->> 'gold'))))::bigint;
 IF v_gold < v_price THEN RETURN jsonb_build_object('ok', false, 'msg', '金币不足，还差 ' || (v_price - v_gold) || ' 金'); END IF;
 v_bag := CASE WHEN jsonb_typeof(v_snap -> 'bag') = 'array' THEN v_snap -> 'bag' ELSE '[]'::jsonb END;
 IF jsonb_array_length(v_bag) >= 60 THEN RETURN jsonb_build_object('ok', false, 'msg', '背包已满 60 件，先赠送或销毁一些'); END IF;
 v_newiid := 'it' || substr(md5(random()::text || clock_timestamp()::text || a.name), 1, 12);
 v_left := GREATEST(0, (v_item ->> 'stock')::int - 1);
 v_item := jsonb_set(jsonb_set(v_item, '{stock}', to_jsonb(v_left)), '{sold}', to_jsonb(LEAST(999999, coalesce((v_item ->> 'sold')::int, 0) + 1)));
 v_sitems := jsonb_set(s.items, ARRAY[v_ix::text], v_item);
 -- 买家：扣金、进包、记购买数、写日志
 v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(v_gold - v_price), true);
 v_snap := jsonb_set(v_snap, '{bag}', v_bag || jsonb_build_array(jsonb_build_object('iid', v_newiid, 'name', v_item ->> 'name', 'paid', v_price, 'from', s.name, 'at', (extract(epoch from now()) * 1000)::bigint)), true);
 v_st := CASE WHEN jsonb_typeof(v_snap -> 'stats') = 'object' THEN v_snap -> 'stats' ELSE '{}'::jsonb END;
 v_bought := GREATEST(0, round(bs_num(v_st ->> 'bought'))::bigint) + 1;
 v_snap := jsonb_set(v_snap, '{stats,bought}', to_jsonb(v_bought), true);
 v_snap := bs_logadd(v_snap, '在「' || s.name || '」买下「' || (v_item ->> 'name') || '」 −' || v_price || ' 金（已进航海背包）', 'g');
 v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_snap ->> 'gold')))::bigint)), true);
 v_cols := bs_cols(v_snap);
 UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1,
  gold = (v_cols ->> 'gold')::bigint, rep = (v_cols ->> 'rep')::int, bounty = (v_cols ->> 'bounty')::int,
  crew = (v_cols ->> 'crew')::int, port = v_cols ->> 'port', state_code = v_cols ->> 'sc',
  power = (v_cols ->> 'power')::int, captain_tier = (v_cols ->> 'tier')::int, garrison_port = v_cols ->> 'gp',
  hurt_until = CASE WHEN v_cols ->> 'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols ->> 'hurt_ms')::bigint / 1000.0) END,
  updated_at = now(), last_seen_at = now()
 WHERE name = a.name RETURNING rev INTO v_newrev;
 -- 店主：货款实时入账（金币 + 销售统计 + 日志），离线事件只做提示
 IF t.snap IS NOT NULL THEN
  v_tgold := GREATEST(0, LEAST(999999999, bs_jsround(bs_num(t.snap ->> 'gold')) + v_price))::bigint;
  v_tstats := CASE WHEN jsonb_typeof(t.snap -> 'stats') = 'object' THEN t.snap -> 'stats' ELSE '{}'::jsonb END;
  v_sg := LEAST(999999999, GREATEST(0, round(bs_num(v_tstats ->> 'shopGold'))::bigint + v_price));
  v_ss := LEAST(999999, GREATEST(0, round(bs_num(v_tstats ->> 'shopSales'))::bigint + 1));
  v_tstats := jsonb_set(jsonb_set(v_tstats, '{shopGold}', to_jsonb(v_sg), true), '{shopSales}', to_jsonb(v_ss), true);
  v_tsnap := jsonb_set(jsonb_set(t.snap, '{gold}', to_jsonb(v_tgold), true), '{stats}', v_tstats, true);
  v_tsnap := bs_logadd(v_tsnap, '店铺「' || s.name || '」卖出「' || (v_item ->> 'name') || '」 +' || v_price || ' 金已入账', 'g');
  -- V87：店主快照内的自店镜像同步为最新库存/已售；在线卖家轮询拉回后街面立即刷新（不再停在旧库存）
  v_tsnap := jsonb_set(v_tsnap, '{shop}', jsonb_build_object('name', s.name, 'items', v_sitems), true);
  UPDATE bs_accounts SET snap = v_tsnap, rev = t.rev + 1, gold = v_tgold, updated_at = now() WHERE name = v_owner;
 END IF;
 UPDATE bs_shops SET items = v_sitems, updated_at = now() WHERE owner = v_owner;
 INSERT INTO bs_ledger (kind, from_name, to_name, gold, payload) VALUES ('shop_buy', a.name, v_owner, v_price, jsonb_build_object('shop', s.name, 'item', v_item ->> 'name'));
 INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (v_owner, 'shop_sale', a.name, jsonb_build_object('shop', s.name, 'item', v_item ->> 'name', 'gold', v_price, 'left', v_left));
 RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'snap', v_snap, 'day', v_day, 'mkt', v_mkt,
  'item', v_item ->> 'name', 'price', v_price, 'gold', (v_cols ->> 'gold')::bigint, 'left', v_left,
  'shop', jsonb_build_object('owner', v_owner, 'ownerName', s.owner_name, 'name', s.name, 'items', v_sitems));
END $function$;

GRANT EXECUTE ON FUNCTION public.bs_shop_buy(p_token text, p_rev bigint, p_snap jsonb, p_owner text, p_iid text) TO anon, authenticated;

-- (2) bs_make_enemy（V84 定义 + 锚定去士气）
CREATE OR REPLACE FUNCTION public.bs_make_enemy(p_snap jsonb, p_a bigint, p_navy boolean, p_t integer, p_pa double precision, p_mult double precision, p_opt jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ DECLARE opt jsonb := coalesce(p_opt, '{}'::jsonb); navy boolean := coalesce(p_navy, false); t int := GREATEST(0, LEAST(6, coalesce(p_t, 0))); maxTier int; anchor double precision; mo0 double precision; avg double precision; shipF double precision; morale double precision; man double precision; a bigint := p_a; r double precision; n int; n0 int; crew jsonb := '[]'::jsonb; crew_try jsonb; crew_new jsonb; i int; k int; tt int; md double precision; lo double precision; hi double precision; u jsonb; fp_count int; a0 double precision; bf jsonb; sf0 double precision; man0 double precision; mor0 double precision; tp0 double precision; need double precision; q double precision; cap double precision; m double precision; tgt double precision; mt int; rest_len int; best_tt int; best_k int; best_diff double precision; p double precision; p0 double precision; kk double precision; found boolean; v_tier int;  BEGIN anchor := GREATEST(0, coalesce(p_pa, 0)); IF anchor > 0 THEN mo0 := coalesce(bs_num(p_snap ->> 'morale'), 50) + coalesce((bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap -> 'heroes') = 'array' THEN p_snap -> 'heroes' ELSE '[]'::jsonb END) ->> 'morale')::double precision, 0); anchor := anchor / GREATEST(0.5, 1 + (mo0 - 50) * 0.004); END IF; IF opt ? 'maxTier' THEN maxTier := (opt->>'maxTier')::int; ELSE maxTier := CASE WHEN navy AND t >= 5 THEN 6 ELSE 5 END; END IF; IF opt ? 'avgT' THEN avg := (opt->>'avgT')::double precision; ELSE avg := 1 + 0.6*t + CASE WHEN navy THEN 0.4 ELSE 0 END; END IF; avg := GREATEST(1, LEAST(maxTier, avg)); IF opt ? 'shipF' THEN shipF := (opt->>'shipF')::double precision; ELSE a := bs_rng_next(a); shipF := 1.0 + bs_rng_val(a)*0.6 + t*0.04; END IF; IF opt ? 'morale' THEN morale := (opt->>'morale')::double precision; ELSE a := bs_rng_next(a); morale := LEAST(100, 55 + floor(bs_rng_val(a)*25) + t*2); END IF; IF opt ? 'man' THEN man := (opt->>'man')::double precision; ELSE a := bs_rng_next(a); man := 4 + bs_rng_val(a)*4 + t*0.15; END IF; a := bs_rng_next(a); r := bs_rng_val(a); n := 10 + floor(r * CASE WHEN navy THEN 20 ELSE 10 END)::int; FOR i IN 0..n-1 LOOP a := bs_rng_next(a); v_tier := GREATEST(1, LEAST(maxTier, floor(avg + (bs_rng_val(a) - 0.5)*2 + 0.5)::int)); crew := crew || jsonb_build_array(jsonb_build_object('id', 'enemy-'||i, 'shipId', coalesce(opt->>'shipId','enemy'), 'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(i % 4)+1], 'tier', v_tier, 'alive', true, 'hurt', false, 'xp', 0)); END LOOP; IF anchor > 0 THEN m := GREATEST(0.1, coalesce(p_mult, 1)); fp_count := 0; a0 := 0; FOR u IN SELECT x FROM jsonb_array_elements(coalesce(p_snap->'crew','[]'::jsonb)) x LOOP CONTINUE WHEN coalesce(u->>'alive','true') = 'false' OR coalesce((u->>'hurt')::boolean, false); fp_count := fp_count + 1; a0 := a0 + coalesce(NULLIF((u->>'tier')::double precision, 0), 1); END LOOP; IF fp_count > 0 THEN a0 := a0 / fp_count; ELSE a0 := avg; END IF; n0 := GREATEST(1, fp_count); bf := bs_hero_buffs(CASE WHEN jsonb_typeof(p_snap->'heroes')='array' THEN p_snap->'heroes' ELSE '[]'::jsonb END); sf0 := bs_ship_factor((p_snap->'ship'->>'dur')::double precision, (p_snap->'ship'->>'maxdur')::double precision, (p_snap->'ship'->>'cannon')::double precision, (p_snap->'ship'->>'armor')::double precision); man0 := (p_snap->'ship'->>'speed')::double precision * 0.6 + coalesce((bf->>'maneuver')::double precision, 0); mor0 := GREATEST(30, LEAST(100, coalesce((p_snap->>'morale')::double precision, 60) + coalesce((bf->>'morale')::double precision, 0))); IF NOT (opt ? 'shipF') THEN shipF := sf0; END IF; IF NOT (opt ? 'morale') THEN morale := mor0; END IF; IF NOT (opt ? 'man') THEN man := man0; END IF; tp0 := bs_tp(GREATEST(1, LEAST(maxTier, a0))); need := tp0 * sf0 / GREATEST(0.05, shipF); IF need <= bs_tp(maxTier) * 1.001 THEN lo := 1; hi := maxTier; FOR k IN 1..18 LOOP md := (lo + hi) / 2; IF bs_tp(md) < need THEN lo := md; ELSE hi := md; END IF; END LOOP; IF opt ? 'avgT' THEN avg := (opt->>'avgT')::double precision; ELSE avg := (lo + hi) / 2; END IF; avg := GREATEST(1, LEAST(maxTier, avg)); ELSE avg := maxTier; END IF; q := LEAST(1, bs_tp(avg) * shipF / GREATEST(0.01, tp0 * sf0)); IF opt ? 'cap' THEN cap := (opt->>'cap')::double precision; ELSE cap := GREATEST(ceil(n0 * 1.45) + 2, ceil(n0 * m / GREATEST(0.25, q)) + 2); END IF; n := GREATEST(2, LEAST(cap, bs_jsround(n0 * m / GREATEST(0.25, q))))::int; crew := '[]'::jsonb; FOR i IN 0..n-1 LOOP a := bs_rng_next(a); v_tier := GREATEST(1, LEAST(maxTier, floor(avg + (bs_rng_val(a) - 0.5)*2 + 0.5)::int)); crew := crew || jsonb_build_array(jsonb_build_object('id', 'enemy-'||i, 'shipId', coalesce(opt->>'shipId','enemy'), 'branch', (ARRAY['炮击','帆缆','登船','瞭望'])[(i % 4)+1], 'tier', v_tier, 'alive', true, 'hurt', false, 'xp', 0)); END LOOP; END IF; IF navy AND t >= 5 AND NOT (opt ? 'noLegend') THEN crew := jsonb_set(crew, ARRAY['0','tier'], to_jsonb(6)); crew := jsonb_set(crew, ARRAY['0','hero'], 'true'::jsonb); crew := jsonb_set(crew, ARRAY['0','name'], to_jsonb('传奇舰长'::text)); END IF; IF anchor > 0 THEN tgt := anchor * GREATEST(0.1, coalesce(p_mult, 1)); mt := LEAST(maxTier, 5); rest_len := 0; FOR u IN SELECT x FROM jsonb_array_elements(crew) x LOOP IF NOT coalesce((u->>'hero')::boolean, false) THEN rest_len := rest_len + 1; END IF; END LOOP; IF rest_len > 0 THEN found := false; best_tt := NULL; best_k := NULL; best_diff := NULL; FOR tt IN 1..mt LOOP FOR k IN 0..rest_len LOOP EXIT WHEN tt >= mt AND k > 0; crew_try := bs_enemy_tiers(crew, mt, tt, k); p := bs_combat_power(crew_try, n, shipF, morale, man, 0, 'B'); IF NOT found OR abs(p - tgt) < best_diff THEN found := true; best_tt := tt; best_k := k; best_diff := abs(p - tgt); END IF; EXIT WHEN p > tgt * 1.06; END LOOP; END LOOP; IF found THEN crew := bs_enemy_tiers(crew, mt, best_tt, best_k); END IF; END IF; IF tgt > 0 THEN p0 := bs_combat_power(crew, n, shipF, morale, man, 0, 'B'); IF p0 > 0 THEN kk := tgt / p0; IF abs(kk - 1) > 1e-6 THEN crew_new := '[]'::jsonb; FOR u IN SELECT x FROM jsonb_array_elements(crew) x LOOP IF jsonb_typeof(u->'buff') = 'number' THEN crew_new := crew_new || jsonb_build_array(jsonb_set(u, '{buff}', to_jsonb(GREATEST(-0.9, kk * (1 + (u->>'buff')::double precision) - 1)), true)); ELSE crew_new := crew_new || jsonb_build_array(jsonb_set(u, '{buff}', to_jsonb(GREATEST(-0.9, kk - 1)), true)); END IF; END LOOP; crew := crew_new; END IF; END IF; END IF; END IF; RETURN jsonb_build_object('enemy', jsonb_build_object('roster', crew, 'eff', n, 'shipF', shipF, 'morale', morale, 'maneuver', man), 'a', a); END $function$;

GRANT EXECUTE ON FUNCTION public.bs_make_enemy(p_snap jsonb, p_a bigint, p_navy boolean, p_t integer, p_pa double precision, p_mult double precision, p_opt jsonb) TO anon, authenticated;
