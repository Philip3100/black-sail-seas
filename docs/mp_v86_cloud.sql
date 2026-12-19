-- V86：商业街（玩家店铺）云端化 —— 全服玩家可互相看见店铺并购买，货款实时入账店主，战利品进买家航海背包。
-- 说明：原 V69 商业街只写在浏览器 localStorage（同一台设备的多账号才能互见）；云库新增 bs_shops 表 + 3 个业务 RPC：
--   bs_street(p_token)                                 → 街面列表（全服店铺 + 自己的店）
--   bs_shop(p_token,p_act,p_data)                      → 店主管理：open/rename/add/remove/stock/close
--   bs_shop_buy(p_token,p_rev,p_snap,p_owner,p_iid)    → 买家购买：原子扣金/进包/库存/货款入账
-- 依赖：V82 账号/联机 RPC（mp_v82_cloud.sql）。辅助函数 bs_clean_label 仅服务端内部使用。

CREATE TABLE IF NOT EXISTS public.bs_shops (
  owner text PRIMARY KEY,
  owner_name text NOT NULL,
  name text NOT NULL,
  items jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS bs_shops_name_low ON public.bs_shops (lower(name));
ALTER TABLE public.bs_shops ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.bs_shops FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_clean_label(p_text text, p_max integer)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$ SELECT btrim(left(btrim(regexp_replace(regexp_replace(regexp_replace(regexp_replace(coalesce(p_text, ''), '<[^>]*>', '', 'g'), '[<>&"`'']', '', 'g'), '[[:cntrl:]]', '', 'g'), '\s+', ' ', 'g')), GREATEST(0, coalesce(p_max, 12)))) $function$;

CREATE OR REPLACE FUNCTION public.bs_street(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE a bs_accounts%ROWTYPE; v_shops jsonb; v_mine jsonb; v_sname text; v_iname text; v_items jsonb; v_raw jsonb; v_iid text; v_seen text[]; v_price int; v_stock int; v_sold int; v_i int := 0;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 -- 旧版云端只在 snap.shop 里留着自店镜像：首次进街时自愈写进 bs_shops，老店不丢
 IF NOT EXISTS (SELECT 1 FROM bs_shops WHERE owner = a.name) AND jsonb_typeof(a.snap -> 'shop') = 'object' THEN
  v_sname := bs_clean_label(a.snap -> 'shop' ->> 'name', 8);
  IF char_length(v_sname) >= 2 THEN
   v_items := '[]'::jsonb;
   IF jsonb_typeof(a.snap -> 'shop' -> 'items') = 'array' THEN
    FOR v_raw IN SELECT x FROM jsonb_array_elements(a.snap -> 'shop' -> 'items') x LOOP
     EXIT WHEN jsonb_array_length(v_items) >= 20;
     IF jsonb_typeof(v_raw) <> 'object' THEN CONTINUE; END IF;
     v_iname := bs_clean_label(v_raw ->> 'name', 12);
     IF v_iname = '' THEN CONTINUE; END IF;
     v_i := v_i + 1;
     v_iid := left(regexp_replace(coalesce(v_raw ->> 'iid', ''), '[^A-Za-z0-9_]', '', 'g'), 32);
     IF v_iid = '' OR (v_seen IS NOT NULL AND v_iid = ANY(v_seen)) THEN v_iid := 'si_' || v_i; END IF;
     v_seen := array_append(coalesce(v_seen, ARRAY[]::text[]), v_iid);
     v_price := GREATEST(1, LEAST(999, round(bs_num(v_raw ->> 'price'))::int));
     v_stock := GREATEST(0, LEAST(99, round(bs_num(v_raw ->> 'stock'))::int));
     v_sold := GREATEST(0, LEAST(999999, round(bs_num(v_raw ->> 'sold'))::int));
     v_items := v_items || jsonb_build_array(jsonb_build_object('iid', v_iid, 'name', v_iname, 'price', v_price, 'stock', v_stock, 'sold', v_sold));
    END LOOP;
   END IF;
   INSERT INTO bs_shops (owner, owner_name, name, items) VALUES (a.name, a.name, v_sname, v_items) ON CONFLICT DO NOTHING;
  END IF;
 END IF;
 SELECT jsonb_build_object('name', s.name, 'items', s.items) INTO v_mine FROM bs_shops s WHERE s.owner = a.name;
 SELECT coalesce(jsonb_agg(jsonb_build_object('owner', q.owner, 'ownerName', q.owner_name, 'name', q.name, 'items', q.items) ORDER BY q.updated_at DESC, q.owner ASC), '[]'::jsonb) INTO v_shops
  FROM (SELECT s.owner, s.owner_name, s.name, s.items, s.updated_at FROM bs_shops s JOIN bs_accounts a2 ON a2.name = s.owner ORDER BY s.updated_at DESC, s.owner ASC LIMIT 200) q;
 RETURN jsonb_build_object('ok', true, 'shops', v_shops, 'mine', v_mine);
END $function$;

CREATE OR REPLACE FUNCTION public.bs_shop(p_token text, p_act text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; s bs_shops%ROWTYPE;
 v_act text := coalesce(p_act, '');
 v_data jsonb := CASE WHEN jsonb_typeof(p_data) = 'object' THEN p_data ELSE '{}'::jsonb END;
 v_name text; v_iname text; v_qr text; v_pr text;
 v_qty int; v_price int; v_stock int;
 v_item jsonb; v_items jsonb; v_iid text; v_j int; v_ix int := -1;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;

 IF v_act = 'open' THEN
  v_name := bs_clean_label(v_data ->> 'name', 8);
  IF v_name = '' THEN RETURN jsonb_build_object('ok', false, 'msg', '先给店铺起个名字'); END IF;
  IF char_length(v_name) < 2 THEN RETURN jsonb_build_object('ok', false, 'msg', '店名需 2–8 个字'); END IF;
  SELECT * INTO s FROM bs_shops WHERE owner = a.name FOR UPDATE;
  IF FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '你已经有一家店了'); END IF;
  BEGIN
   INSERT INTO bs_shops (owner, owner_name, name, items) VALUES (a.name, a.name, v_name, '[]'::jsonb) RETURNING * INTO s;
  EXCEPTION WHEN unique_violation THEN
   RETURN jsonb_build_object('ok', false, 'msg', '街上已有同名店铺，换一个店名');
  END;
  RETURN jsonb_build_object('ok', true, 'shop', jsonb_build_object('name', s.name, 'items', s.items));

 ELSIF v_act = 'rename' THEN
  v_name := bs_clean_label(v_data ->> 'name', 8);
  IF v_name = '' THEN RETURN jsonb_build_object('ok', false, 'msg', '先给店铺起个名字'); END IF;
  IF char_length(v_name) < 2 THEN RETURN jsonb_build_object('ok', false, 'msg', '店名需 2–8 个字'); END IF;
  SELECT * INTO s FROM bs_shops WHERE owner = a.name FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '还没有店铺'); END IF;
  IF s.name = v_name THEN RETURN jsonb_build_object('ok', true, 'changed', false, 'shop', jsonb_build_object('name', s.name, 'items', s.items)); END IF;
  BEGIN
   UPDATE bs_shops SET name = v_name, updated_at = now() WHERE owner = a.name RETURNING * INTO s;
  EXCEPTION WHEN unique_violation THEN
   RETURN jsonb_build_object('ok', false, 'msg', '街上已有同名店铺，换一个店名');
  END;
  RETURN jsonb_build_object('ok', true, 'changed', true, 'shop', jsonb_build_object('name', s.name, 'items', s.items));

 ELSIF v_act = 'add' THEN
  v_iname := bs_clean_label(v_data ->> 'name', 12);
  IF v_iname = '' THEN RETURN jsonb_build_object('ok', false, 'msg', '给小物起个名字（1–12 字）'); END IF;
  v_qr := coalesce(v_data ->> 'qty', ''); v_pr := coalesce(v_data ->> 'price', '');
  IF v_qr !~ '^[0-9]+$' OR v_qr::numeric < 1 OR v_qr::numeric > 99 THEN RETURN jsonb_build_object('ok', false, 'msg', '数量需为 1–99 的整数'); END IF;
  IF v_pr !~ '^[0-9]+$' OR v_pr::numeric < 1 OR v_pr::numeric > 999 THEN RETURN jsonb_build_object('ok', false, 'msg', '单价需为 1–999 的整数金'); END IF;
  v_qty := v_qr::int; v_price := v_pr::int;
  SELECT * INTO s FROM bs_shops WHERE owner = a.name FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '先开张一家店铺'); END IF;
  IF jsonb_array_length(s.items) >= 20 THEN RETURN jsonb_build_object('ok', false, 'msg', '在售最多 20 条，先下架一些'); END IF;
  v_iid := 's' || substr(md5(random()::text || clock_timestamp()::text || a.name), 1, 12);
  WHILE EXISTS (SELECT 1 FROM jsonb_array_elements(s.items) e WHERE (e ->> 'iid') = v_iid) LOOP
   v_iid := 's' || substr(md5(random()::text || clock_timestamp()::text || a.name || v_iid), 1, 12);
  END LOOP;
  v_item := jsonb_build_object('iid', v_iid, 'name', v_iname, 'price', v_price, 'stock', v_qty, 'sold', 0);
  UPDATE bs_shops SET items = s.items || jsonb_build_array(v_item), updated_at = now() WHERE owner = a.name RETURNING items INTO v_items;
  RETURN jsonb_build_object('ok', true, 'shop', jsonb_build_object('name', s.name, 'items', v_items), 'item', v_item);

 ELSIF v_act = 'remove' THEN
  SELECT * INTO s FROM bs_shops WHERE owner = a.name FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '店铺不存在'); END IF;
  IF jsonb_array_length(s.items) > 0 THEN
   FOR v_j IN 0 .. (jsonb_array_length(s.items) - 1) LOOP
    IF (s.items -> v_j ->> 'iid') = coalesce(v_data ->> 'iid', '') THEN v_ix := v_j; v_item := s.items -> v_j; EXIT; END IF;
   END LOOP;
  END IF;
  IF v_ix < 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '这件商品已经不在了'); END IF;
  v_items := s.items - v_ix;
  UPDATE bs_shops SET items = v_items, updated_at = now() WHERE owner = a.name;
  RETURN jsonb_build_object('ok', true, 'shop', jsonb_build_object('name', s.name, 'items', v_items), 'item', v_item);

 ELSIF v_act = 'stock' THEN
  v_qr := coalesce(v_data ->> 'stock', '');
  IF v_qr !~ '^[0-9]+$' OR v_qr::numeric > 99 THEN RETURN jsonb_build_object('ok', false, 'msg', '库存需为 0–99 的整数'); END IF;
  v_stock := v_qr::int;
  SELECT * INTO s FROM bs_shops WHERE owner = a.name FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '店铺不存在'); END IF;
  IF jsonb_array_length(s.items) > 0 THEN
   FOR v_j IN 0 .. (jsonb_array_length(s.items) - 1) LOOP
    IF (s.items -> v_j ->> 'iid') = coalesce(v_data ->> 'iid', '') THEN v_ix := v_j; EXIT; END IF;
   END LOOP;
  END IF;
  IF v_ix < 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '这件商品已经不在了'); END IF;
  v_item := jsonb_set(s.items -> v_ix, '{stock}', to_jsonb(v_stock));
  v_items := jsonb_set(s.items, ARRAY[v_ix::text], v_item);
  UPDATE bs_shops SET items = v_items, updated_at = now() WHERE owner = a.name;
  RETURN jsonb_build_object('ok', true, 'shop', jsonb_build_object('name', s.name, 'items', v_items), 'item', v_item);

 ELSIF v_act = 'close' THEN
  DELETE FROM bs_shops WHERE owner = a.name;
  RETURN jsonb_build_object('ok', true, 'closed', true);

 ELSE
  RETURN jsonb_build_object('ok', false, 'msg', '未知操作');
 END IF;
END $function$;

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
  UPDATE bs_accounts SET snap = v_tsnap, rev = t.rev + 1, gold = v_tgold, updated_at = now() WHERE name = v_owner;
 END IF;
 UPDATE bs_shops SET items = v_sitems, updated_at = now() WHERE owner = v_owner;
 INSERT INTO bs_ledger (kind, from_name, to_name, gold, payload) VALUES ('shop_buy', a.name, v_owner, v_price, jsonb_build_object('shop', s.name, 'item', v_item ->> 'name'));
 INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (v_owner, 'shop_sale', a.name, jsonb_build_object('shop', s.name, 'item', v_item ->> 'name', 'gold', v_price, 'left', v_left));
 RETURN jsonb_build_object('ok', true, 'rev', v_newrev, 'snap', v_snap, 'day', v_day, 'mkt', v_mkt,
  'item', v_item ->> 'name', 'price', v_price, 'gold', (v_cols ->> 'gold')::bigint, 'left', v_left,
  'shop', jsonb_build_object('owner', v_owner, 'ownerName', s.owner_name, 'name', s.name, 'items', v_sitems));
END $function$;

-- 辅助函数仅限服务端内部调用，不直接对客户端开放
REVOKE ALL ON FUNCTION public.bs_clean_label(p_text text, p_max integer) FROM PUBLIC, anon, authenticated;

-- 业务 RPC 对客户端开放
GRANT EXECUTE ON FUNCTION public.bs_street(p_token text), public.bs_shop(p_token text, p_act text, p_data jsonb), public.bs_shop_buy(p_token text, p_rev bigint, p_snap jsonb, p_owner text, p_iid text) TO anon, authenticated;
