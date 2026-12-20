-- V91：商业街命名合规补丁（网页防封）——店名/商品名上架前先过审
--   1) 新增 bs_name_check(p_name,p_max,p_min)：'' = 通过，否则返回原因码（empty/len/symbols/text/url/digits/word/repeat）
--      词表与客户端 index.html 的 MOD_WORDS / MOD_EN 保持一致；比对前做 NFKC 之外的归一：去零宽、去空格、去常见标点、转小写。
--   2) bs_shop：open / rename 店名走 bs_name_check(name,8,2)；add 商品名走 bs_name_check(name,8,1) 并把上限 12→8。
--   3) bs_street：返回街面前过滤掉不合规店名/商品名（老数据兜底，不让违规名再出现在公屏）；旧版 snap.shop 自愈同样校验。
-- 依赖：mp_v86_cloud.sql（bs_shops / bs_shop / bs_street / bs_clean_label）。客户端 V91 先拦一道给出即时提示，本层防直连 RPC。

CREATE OR REPLACE FUNCTION public.bs_name_check(p_name text, p_max integer, p_min integer)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
DECLARE
 v_name text; v_low text; v_sq text;
BEGIN
 -- V91 命名合规检查：''=通过；否则返回原因码（empty/len/symbols/text/url/digits/word/repeat）
 v_name := btrim(coalesce(p_name, ''));
 IF v_name = '' THEN RETURN 'empty'; END IF;
 IF char_length(v_name) < GREATEST(1, coalesce(p_min, 1)) OR char_length(v_name) > GREATEST(1, coalesce(p_max, 8)) THEN RETURN 'len'; END IF;
 v_low := lower(regexp_replace(v_name, E'[\u200B-\u200F\u202A-\u202E\u2060-\u2064\uFEFF]', '', 'g'));
 v_sq := regexp_replace(regexp_replace(v_low, '[[:space:]]', '', 'g'), '[-_.·•~^*+=|\\/:;,，。、！!？?@#￥$%&''"“”‘’（）()\[\]【】{}《》<>]', '', 'g');
 IF v_sq = '' OR char_length(v_sq) < GREATEST(1, coalesce(p_min, 1)) THEN RETURN 'symbols'; END IF;
 IF v_sq !~ '[a-z_]' AND v_sq !~ '[\u4e00-\u9fff]' THEN RETURN 'text'; END IF;
 IF v_sq ~ '(https?:|www[.。]|[a-z0-9-]+\.(com|cn|net|org|top|xyz|icu|vip|cc|me|io|shop|app|site|club))' THEN RETURN 'url'; END IF;
 IF v_sq ~ '[0-9]{5,}' THEN RETURN 'digits'; END IF;
 IF v_sq ~ '牛逼|牛b|傻逼|傻b|煞笔|沙比|装逼|逼格|屌爆|屌丝|鸡巴|几把|妈的|他妈|你妈|草泥马|草你妈|操你|日你|干你|去死|贱人|贱货|婊子|妓女|王八蛋|滚蛋|狗东西|傻吊|脑残|做爱|性交|口交|肛交|裸聊|裸照|裸体|裸奔|黄片|黄图|黄网|约炮|一夜情|卖淫|援交|嫖娼|招嫖|强奸|迷奸|轮奸|淫秽|淫荡|发情|阴茎|阴道|小穴|骚货|浪货|色情|成人视频|成人电影|福利姬|赌博|赌场|博彩|六合彩|百家乐|下注|冰毒|海洛因|大麻|摇头丸|毒品|贩毒|制毒|吸毒|炸弹|炸药|制爆|爆炸物|恐怖袭击|恐怖分子|杀人|分尸|碎尸|洗钱|诈骗|传销|枪支|制枪|贩枪|法轮功|六四|台独|港独|藏独|疆独|东突|颠覆政权|政变|共产党|习近平|毛泽东|靖国神社|旭日旗|731部队|支那|反华|辱华|官方|官网|旗舰|认证|授权|管理员|客服|系统公告|gm|唯一指定|加我|微信|weixin|wechat|vx|v信|qq|扣扣|加群|群号|扫码|二维码|代练|代充|外挂|脚本|私服|刷金|刷币|收金|卖金|收号|卖号|低价出|淘宝|拼多多|闲鱼' THEN RETURN 'word'; END IF;
 IF v_low ~ '(^|[^a-z])(fuck|fck|shit|bitch|asshole|dick|pussy|cunt|porn|xxx|sex|nigger|nazi|casino|gambling|drugs?)([^a-z]|$)' OR v_sq ~ '(^|[^a-z])(fuck|fck|shit|bitch|asshole|dick|pussy|cunt|porn|xxx|sex|nigger|nazi|casino|gambling|drugs?)([^a-z]|$)' THEN RETURN 'word'; END IF;
 IF v_sq ~ '(.)\1{3,}' THEN RETURN 'repeat'; END IF;
 RETURN '';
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
 v_name text; v_iname text; v_qr text; v_pr text; v_mod text;
 v_qty int; v_price int; v_stock int;
 v_item jsonb; v_items jsonb; v_iid text; v_j int; v_ix int := -1;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;

 IF v_act = 'open' THEN
  v_name := bs_clean_label(v_data ->> 'name', 64);
  v_mod := bs_name_check(v_name, 8, 2);
  IF v_mod IN ('empty', 'len', 'symbols') THEN RETURN jsonb_build_object('ok', false, 'msg', '店名需 2–8 个字'); END IF;
  IF v_mod <> '' THEN RETURN jsonb_build_object('ok', false, 'msg', '店名不合规（低俗、广告、冒充官方、网址等），换一个'); END IF;
  SELECT * INTO s FROM bs_shops WHERE owner = a.name FOR UPDATE;
  IF FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '你已经有一家店了'); END IF;
  BEGIN
   INSERT INTO bs_shops (owner, owner_name, name, items) VALUES (a.name, a.name, v_name, '[]'::jsonb) RETURNING * INTO s;
  EXCEPTION WHEN unique_violation THEN
   RETURN jsonb_build_object('ok', false, 'msg', '街上已有同名店铺，换一个店名');
  END;
  RETURN jsonb_build_object('ok', true, 'shop', jsonb_build_object('name', s.name, 'items', s.items));

 ELSIF v_act = 'rename' THEN
  v_name := bs_clean_label(v_data ->> 'name', 64);
  v_mod := bs_name_check(v_name, 8, 2);
  IF v_mod IN ('empty', 'len', 'symbols') THEN RETURN jsonb_build_object('ok', false, 'msg', '店名需 2–8 个字'); END IF;
  IF v_mod <> '' THEN RETURN jsonb_build_object('ok', false, 'msg', '店名不合规（低俗、广告、冒充官方、网址等），换一个'); END IF;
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
  v_iname := bs_clean_label(v_data ->> 'name', 64);
  v_mod := bs_name_check(v_iname, 8, 1);
  IF v_mod IN ('empty', 'len', 'symbols') THEN RETURN jsonb_build_object('ok', false, 'msg', '给小物起个名字（1–8 字）'); END IF;
  IF v_mod <> '' THEN RETURN jsonb_build_object('ok', false, 'msg', '商品名不合规（低俗、广告、冒充官方、网址等），换一个'); END IF;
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
  IF char_length(v_sname) >= 2 AND bs_name_check(v_sname, 32, 2) = '' THEN
   v_items := '[]'::jsonb;
   IF jsonb_typeof(a.snap -> 'shop' -> 'items') = 'array' THEN
    FOR v_raw IN SELECT x FROM jsonb_array_elements(a.snap -> 'shop' -> 'items') x LOOP
     EXIT WHEN jsonb_array_length(v_items) >= 20;
     IF jsonb_typeof(v_raw) <> 'object' THEN CONTINUE; END IF;
     v_iname := bs_clean_label(v_raw ->> 'name', 12);
     IF v_iname = '' OR bs_name_check(v_iname, 32, 1) <> '' THEN CONTINUE; END IF;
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
  FROM (SELECT s.owner, s.owner_name, s.name,
         coalesce((SELECT jsonb_agg(e ORDER BY o) FROM jsonb_array_elements(s.items) WITH ORDINALITY AS t(e,o) WHERE bs_name_check(e ->> 'name', 32, 1) = ''), '[]'::jsonb) AS items,
         s.updated_at
        FROM bs_shops s JOIN bs_accounts a2 ON a2.name = s.owner
        WHERE bs_name_check(s.name, 32, 2) = ''
        ORDER BY s.updated_at DESC, s.owner ASC LIMIT 200) q;
 RETURN jsonb_build_object('ok', true, 'shops', v_shops, 'mine', v_mine);
END $function$;
