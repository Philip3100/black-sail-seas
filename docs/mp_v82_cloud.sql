-- 黑帆海域 V82 联机底座 · 云数据库表与 RPC（一次建好，之后版本沿用）
-- 约定：
--  * 所有表启用 RLS 且不建任何 policy；对 anon / authenticated / PUBLIC 全部收权。
--  * 客户端只能调用 SECURITY DEFINER 的 bs_* RPC；每个 RPC 内校验 token，跨用户改动全在单事务内原子完成。
--  * 服务端只管「账号 + 云存档 + 跨玩家账本（赠礼/打劫/捞人/过路费/黑吃黑/处置）」，
--    单人推图/跑商/行情/战斗仍由客户端模拟并把整份快照推上来（服务端钳制数值与体积）。

-- 1) 账号 + 快照 + 公开摘要
CREATE TABLE public.bs_accounts (
  name text PRIMARY KEY,
  c_salt text NOT NULL,
  s_salt text NOT NULL,
  pass_hash text NOT NULL,
  token_hash text,
  token_until timestamptz,
  snap jsonb,
  rev bigint NOT NULL DEFAULT 0,
  fail_n int NOT NULL DEFAULT 0,
  fail_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz,
  updated_at timestamptz,
  rep int NOT NULL DEFAULT 0,
  bounty int NOT NULL DEFAULT 0,
  power int NOT NULL DEFAULT 0,
  crew int NOT NULL DEFAULT 1,
  gold bigint NOT NULL DEFAULT 0,
  port text,
  state_code text NOT NULL DEFAULT 'port',
  garrison_port text,
  captain_tier int NOT NULL DEFAULT 1,
  hurt_until timestamptz,
  CONSTRAINT bs_name_ck CHECK (name ~ '^([A-Za-z0-9_]|[一-鿿]){1,12}$')
);
-- 2) 离线事件（被抢/收到赠礼/过路费入账…），bs_world 取走后标记已读
CREATE TABLE public.bs_events (
  id bigserial PRIMARY KEY,
  to_name text NOT NULL,
  kind text NOT NULL,
  from_name text,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  seen boolean NOT NULL DEFAULT false
);
CREATE INDEX bs_events_to_idx ON public.bs_events (to_name, id DESC);
-- 3) 账本（幂等/每日限次/留痕）
CREATE TABLE public.bs_ledger (
  id bigserial PRIMARY KEY,
  kind text NOT NULL,
  from_name text,
  to_name text,
  gold int NOT NULL DEFAULT 0,
  payload jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX bs_ledger_from_idx ON public.bs_ledger (from_name, kind, created_at DESC);
CREATE INDEX bs_ledger_to_idx ON public.bs_ledger (to_name, kind, created_at DESC);

ALTER TABLE public.bs_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bs_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.bs_ledger ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.bs_accounts, public.bs_events, public.bs_ledger FROM PUBLIC, anon, authenticated;

-- 工具函数
CREATE OR REPLACE FUNCTION public.bs_num(p_text text) RETURNS numeric
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE v numeric;
BEGIN
  IF p_text IS NULL OR btrim(p_text) = '' THEN RETURN 0; END IF;
  BEGIN v := p_text::numeric; EXCEPTION WHEN OTHERS THEN RETURN 0; END;
  IF v = 'NaN'::numeric OR v = 'Infinity'::numeric OR v = '-Infinity'::numeric THEN RETURN 0; END IF;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION public.bs_newtoken() RETURNS text
LANGUAGE sql VOLATILE AS $$
  SELECT replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '')
$$;

CREATE OR REPLACE FUNCTION public.bs_hash(p_client text, p_salt text) RETURNS text
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE v text := encode(sha256(convert_to(p_salt || '|' || p_client, 'UTF8')), 'hex'); i int;
BEGIN
  FOR i IN 1..800 LOOP
    v := encode(sha256(convert_to(p_salt || v, 'UTF8')), 'hex');
  END LOOP;
  RETURN v;
END $$;

CREATE OR REPLACE FUNCTION public.bs_captier(p_snap jsonb) RETURNS int
LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE((SELECT GREATEST(1, LEAST(5, round(bs_num(u->>'tier'))::int))
    FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_snap->'crew') = 'array' THEN p_snap->'crew' ELSE '[]'::jsonb END) u
    WHERE COALESCE(u->>'captain', '') = 'true' LIMIT 1), 1)
$$;

CREATE OR REPLACE FUNCTION public.bs_caphurt(p_snap jsonb) RETURNS boolean
LANGUAGE sql STABLE AS $$
  SELECT EXISTS (
    SELECT 1 FROM jsonb_array_elements(CASE WHEN jsonb_typeof(p_snap->'crew') = 'array' THEN p_snap->'crew' ELSE '[]'::jsonb END) u
    WHERE COALESCE(u->>'captain', '') = 'true'
      AND COALESCE(u->>'hurt', '') = 'true'
      AND (bs_num(u->>'hurtAt')::bigint + 180000) > (extract(epoch from now()) * 1000)::bigint)
$$;

CREATE OR REPLACE FUNCTION public.bs_hurtcap(p_snap jsonb, p_now bigint) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN jsonb_typeof(p_snap->'crew') <> 'array' THEN p_snap
    ELSE jsonb_set(p_snap, '{crew}', COALESCE((
      SELECT jsonb_agg(CASE WHEN COALESCE(u->>'captain', '') = 'true' THEN u || jsonb_build_object('hurt', true, 'hurtAt', p_now) ELSE u END ORDER BY ord)
      FROM jsonb_array_elements(p_snap->'crew') WITH ORDINALITY AS t(u, ord)), '[]'::jsonb)) END
$$;

CREATE OR REPLACE FUNCTION public.bs_pub(a public.bs_accounts) RETURNS jsonb
LANGUAGE sql STABLE AS $$
  SELECT jsonb_build_object(
    'name', a.name, 'rep', a.rep, 'bounty', a.bounty, 'power', a.power, 'crew', a.crew, 'gold', a.gold,
    'port', a.port, 'state', a.state_code, 'tier', a.captain_tier, 'garrison', a.garrison_port,
    'online', (a.last_seen_at IS NOT NULL AND a.last_seen_at > now() - interval '5 minutes'),
    'hurtUntil', (CASE WHEN a.hurt_until IS NOT NULL AND a.hurt_until > now() THEN floor(extract(epoch from a.hurt_until) * 1000)::bigint ELSE 0 END),
    'route', (CASE WHEN jsonb_typeof(a.snap->'voyage') = 'object' AND a.snap->'voyage'->>'to' IS NOT NULL
      THEN jsonb_build_object('from', a.snap->'voyage'->>'from', 'to', a.snap->'voyage'->>'to', 'start', bs_num(a.snap->'voyage'->>'startAt')::bigint)
      ELSE NULL END),
    'jail', (CASE WHEN jsonb_typeof(a.snap->'jail') = 'object'
      THEN jsonb_build_object('sentence', GREATEST(1, LEAST(720, round(bs_num(a.snap->'jail'->>'sentence'))::int)), 'until', bs_num(a.snap->'jail'->>'until')::bigint, 'home', a.snap->'jail'->>'home')
      ELSE NULL END)
  )
$$;

-- 账号：注册 / 登录 / 续期 / 登出 / 拉档
CREATE OR REPLACE FUNCTION public.bs_register(p_name text, p_hash text, p_salt text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_name text := btrim(coalesce(p_name, '')); v_ssalt text; v_hash text; v_token text;
BEGIN
  IF v_name = '' OR v_name !~ '^([A-Za-z0-9_]|[一-鿿]){1,12}$' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '船长名限 1–12 位：中文 / 字母 / 数字 / 下划线');
  END IF;
  IF p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' OR p_salt IS NULL OR length(p_salt) < 16 OR length(p_salt) > 64 THEN
    RETURN jsonb_build_object('ok', false, 'msg', '口令格式无效');
  END IF;
  IF EXISTS (SELECT 1 FROM bs_accounts WHERE name = v_name) THEN
    RETURN jsonb_build_object('ok', false, 'msg', '这名号已有船长在案，请换一个，或直接登船');
  END IF;
  v_ssalt := replace(gen_random_uuid()::text, '-', '');
  v_hash := bs_hash(p_hash, v_ssalt);
  v_token := bs_newtoken();
  BEGIN
    INSERT INTO bs_accounts (name, c_salt, s_salt, pass_hash, token_hash, token_until, created_at, last_seen_at)
    VALUES (v_name, p_salt, v_ssalt, v_hash, encode(sha256(convert_to(v_token, 'UTF8')), 'hex'), now() + interval '14 days', now(), now());
  EXCEPTION WHEN unique_violation THEN
    RETURN jsonb_build_object('ok', false, 'msg', '这名号已有船长在案，请换一个，或直接登船');
  END;
  RETURN jsonb_build_object('ok', true, 'name', v_name, 'token', v_token, 'rev', 0, 'snap', NULL);
END $$;

CREATE OR REPLACE FUNCTION public.bs_login(p_name text, p_hash text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_name text := btrim(coalesce(p_name, '')); a bs_accounts%ROWTYPE; v_tok text;
BEGIN
  IF p_hash IS NULL OR p_hash !~ '^[0-9a-f]{64}$' THEN RETURN jsonb_build_object('ok', false, 'msg', '船长名或口令不符'); END IF;
  SELECT * INTO a FROM bs_accounts WHERE name = v_name FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '船长名或口令不符'); END IF;
  IF a.fail_n >= 8 AND a.fail_at IS NOT NULL AND a.fail_at > now() - interval '10 minutes' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '尝试过于频繁，请 10 分钟后再试');
  END IF;
  IF bs_hash(p_hash, a.s_salt) <> a.pass_hash THEN
    UPDATE bs_accounts SET fail_n = CASE WHEN fail_at IS NOT NULL AND fail_at > now() - interval '10 minutes' THEN fail_n + 1 ELSE 1 END, fail_at = now() WHERE name = v_name;
    RETURN jsonb_build_object('ok', false, 'msg', '船长名或口令不符');
  END IF;
  v_tok := bs_newtoken();
  UPDATE bs_accounts SET token_hash = encode(sha256(convert_to(v_tok, 'UTF8')), 'hex'), token_until = now() + interval '14 days', fail_n = 0, fail_at = NULL, last_seen_at = now() WHERE name = v_name;
  RETURN jsonb_build_object('ok', true, 'name', a.name, 'token', v_tok, 'rev', a.rev, 'snap', a.snap);
END $$;

CREATE OR REPLACE FUNCTION public.bs_resume(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  UPDATE bs_accounts SET last_seen_at = now(), token_until = now() + interval '14 days' WHERE name = a.name;
  RETURN jsonb_build_object('ok', true, 'name', a.name, 'rev', a.rev, 'snap', a.snap);
END $$;

CREATE OR REPLACE FUNCTION public.bs_logout(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
BEGIN
  UPDATE bs_accounts SET token_hash = NULL, token_until = NULL WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex');
  RETURN jsonb_build_object('ok', true);
END $$;

CREATE OR REPLACE FUNCTION public.bs_pull(p_token text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
  RETURN jsonb_build_object('ok', true, 'name', a.name, 'rev', a.rev, 'snap', a.snap);
END $$;

-- 云存档：乐观锁 rev；服务端钳制关键数值、剔除演示好友、限制 96KB
CREATE OR REPLACE FUNCTION public.bs_save(p_token text, p_snap jsonb, p_rev bigint, p_pub jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; v_snap jsonb; v_gold bigint; v_rep int; v_bounty int; v_crew int; v_port text;
  v_sc text; v_power int; v_tier int; v_gp text; v_hurt timestamptz; v_newrev bigint;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
  IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
  IF p_rev IS DISTINCT FROM a.rev THEN
    RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', a.snap);
  END IF;
  v_snap := p_snap || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false);
  v_gold := GREATEST(0, LEAST(999999999, round(bs_num(v_snap->>'gold'))::bigint));
  v_rep := GREATEST(0, LEAST(999999999, round(bs_num(v_snap->>'rep'))::bigint))::int;
  v_bounty := GREATEST(0, LEAST(999999999, round(bs_num(v_snap->>'bounty'))::bigint))::int;
  v_crew := CASE WHEN jsonb_typeof(v_snap->'crew') = 'array' THEN GREATEST(1, LEAST(9999, jsonb_array_length(v_snap->'crew'))) ELSE 1 END;
  v_port := CASE WHEN v_snap->>'port' IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_snap->>'port' ELSE NULL END;
  v_sc := CASE WHEN coalesce(p_pub->>'state', '') IN ('port', 'sail', 'jail', 'battle', 'voyage') THEN p_pub->>'state' ELSE 'port' END;
  v_power := GREATEST(0, LEAST(99999999, round(bs_num(coalesce(p_pub->>'power', '0')))::bigint))::int;
  v_tier := bs_captier(v_snap);
  v_gp := CASE WHEN v_sc = 'port' AND v_snap->'garrison'->>'port' IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_snap->'garrison'->>'port' ELSE NULL END;
  v_hurt := NULL;
  IF bs_caphurt(v_snap) THEN
    SELECT to_timestamp((bs_num(u->>'hurtAt')::bigint + 180000) / 1000.0) INTO v_hurt
    FROM jsonb_array_elements(v_snap->'crew') u WHERE coalesce(u->>'captain', '') = 'true' LIMIT 1;
  END IF;
  UPDATE bs_accounts SET snap = v_snap, rev = a.rev + 1, rep = v_rep, bounty = v_bounty, gold = v_gold, crew = v_crew,
    port = v_port, state_code = v_sc, power = v_power, captain_tier = v_tier, garrison_port = v_gp, hurt_until = v_hurt,
    updated_at = now(), last_seen_at = now()
  WHERE name = a.name RETURNING rev INTO v_newrev;
  RETURN jsonb_build_object('ok', true, 'rev', v_newrev);
END $$;

-- 世界：全服声望榜 / 悬赏榜 / 同港真人 / 海上真人 / 在线数 / 未读事件
CREATE OR REPLACE FUNCTION public.bs_world(p_token text, p_port text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; v_port text; v_ev jsonb; v_top jsonb; v_bounty jsonb; v_here jsonb; v_sea jsonb; v_online int;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
  v_port := CASE WHEN p_port IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN p_port ELSE NULL END;
  SELECT coalesce(jsonb_agg(e), '[]'::jsonb) INTO v_ev FROM (
    SELECT jsonb_build_object('id', id, 'kind', kind, 'from', from_name, 'payload', payload, 'at', floor(extract(epoch from created_at) * 1000)::bigint) e
    FROM bs_events WHERE to_name = a.name AND NOT seen ORDER BY id DESC LIMIT 20) t;
  UPDATE bs_events SET seen = true WHERE to_name = a.name AND NOT seen AND id IN (SELECT (x->>'id')::bigint FROM jsonb_array_elements(v_ev) x);
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.rep DESC, t.created_at ASC), '[]'::jsonb) INTO v_top
    FROM (SELECT * FROM bs_accounts ORDER BY rep DESC, created_at ASC LIMIT 20) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.bounty DESC, t.name ASC), '[]'::jsonb) INTO v_bounty
    FROM (SELECT * FROM bs_accounts WHERE bounty > 0 ORDER BY bounty DESC, name ASC LIMIT 10) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_here
    FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND port = v_port AND state_code = 'port' AND last_seen_at > now() - interval '30 minutes' ORDER BY name ASC LIMIT 40) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_sea
    FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code IN ('sail', 'voyage') AND last_seen_at > now() - interval '10 minutes'
          AND jsonb_typeof(snap->'voyage') = 'object' AND snap->'voyage'->>'to' IS NOT NULL ORDER BY name ASC LIMIT 40) t;
  SELECT count(*) INTO v_online FROM bs_accounts WHERE last_seen_at > now() - interval '5 minutes';
  RETURN jsonb_build_object('ok', true, 'rev', a.rev, 'name', a.name, 'top', v_top, 'bounty', v_bounty, 'here', v_here, 'sea', v_sea, 'online', v_online, 'events', v_ev);
END $$;

-- 打招呼：同一港口 · 同一对方每日首次由账本判定
CREATE OR REPLACE FUNCTION public.bs_greet(p_token text, p_target text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_first boolean := false;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  SELECT * INTO t FROM bs_accounts WHERE name = btrim(coalesce(p_target, ''));
  IF NOT FOUND OR t.name = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
  IF a.state_code <> 'port' OR t.state_code <> 'port' OR a.port IS NULL OR a.port <> t.port OR t.last_seen_at IS NULL OR t.last_seen_at < now() - interval '15 minutes' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '不在同一港口，或对方不在线');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM bs_ledger WHERE kind = 'greet' AND from_name = a.name AND to_name = t.name
      AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')) THEN
    INSERT INTO bs_ledger (kind, from_name, to_name, gold) VALUES ('greet', a.name, t.name, 1);
    UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
    v_first := true;
  END IF;
  RETURN jsonb_build_object('ok', true, 'first', v_first);
END $$;

-- 赠礼金币：双人快照原子加减（1–500 金）
CREATE OR REPLACE FUNCTION public.bs_gift(p_token text, p_target text, p_gold int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_tname text := btrim(coalesce(p_target, '')); v_mygold bigint; v_tgold bigint; v_take int; v_myrev bigint; v_trev bigint;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  IF p_gold IS NULL OR p_gold < 1 OR p_gold > 500 THEN RETURN jsonb_build_object('ok', false, 'msg', '赠送金币须在 1–500 之间'); END IF;
  IF v_tname = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '不能给自己赠礼'); END IF;
  IF a.name < v_tname THEN
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
  ELSE
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  END IF;
  SELECT * INTO a FROM bs_accounts WHERE name = a.name;
  SELECT * INTO t FROM bs_accounts WHERE name = v_tname;
  IF NOT FOUND OR t.name IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
  IF a.snap IS NULL OR t.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '对方尚未入档，稍后再试'); END IF;
  v_mygold := GREATEST(0, round(bs_num(a.snap->>'gold'))::bigint);
  v_tgold := GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint);
  v_take := LEAST(p_gold, v_mygold)::int;
  IF v_take < 1 THEN RETURN jsonb_build_object('ok', false, 'msg', '金币不足'); END IF;
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{gold}', to_jsonb(v_mygold - v_take)), gold = v_mygold - v_take, rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  UPDATE bs_accounts SET snap = jsonb_set(t.snap, '{gold}', to_jsonb(v_tgold + v_take)), gold = v_tgold + v_take, rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
  INSERT INTO bs_ledger (kind, from_name, to_name, gold) VALUES ('gift', a.name, t.name, v_take);
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'gift', a.name, jsonb_build_object('gold', v_take));
  RETURN jsonb_build_object('ok', true, 'gold', v_take, 'myGold', v_mygold - v_take, 'myRev', v_myrev, 'targetGold', v_tgold + v_take, 'targetRev', v_trev);
END $$;

-- 船长单挑打劫：高阶胜，抢 5%（8–40 封顶）；同阶两败俱伤；败者船长重伤 180 秒
CREATE OR REPLACE FUNCTION public.bs_rob(p_token text, p_target text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_tname text := btrim(coalesce(p_target, ''));
  mt int; ft int; v_take int := 0; v_mygold bigint; v_tgold bigint; v_asnap jsonb; v_tsnap jsonb;
  v_now bigint := (extract(epoch from now()) * 1000)::bigint; v_a_hurt timestamptz; v_t_hurt timestamptz; v_res text;
  v_myrev bigint; v_trev bigint; v_ahurt bigint := 0; v_thurt bigint := 0; v_lost int := 0;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  IF v_tname = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '不能向自己动手'); END IF;
  IF a.state_code <> 'port' OR a.port IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '你不在港口，没法动手'); END IF;
  IF a.name < v_tname THEN
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
  ELSE
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  END IF;
  SELECT * INTO a FROM bs_accounts WHERE name = a.name;
  SELECT * INTO t FROM bs_accounts WHERE name = v_tname;
  IF t.name IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
  IF t.state_code <> 'port' OR t.port IS NULL OR t.port <> a.port THEN RETURN jsonb_build_object('ok', false, 'msg', '不在同一港口，没法动手'); END IF;
  IF t.last_seen_at IS NULL OR t.last_seen_at < now() - interval '15 minutes' THEN RETURN jsonb_build_object('ok', false, 'msg', '对方不在线'); END IF;
  IF a.snap IS NULL OR t.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '对方尚未入档，稍后再试'); END IF;
  IF bs_caphurt(a.snap) THEN RETURN jsonb_build_object('ok', false, 'msg', '你的船长还在养伤'); END IF;
  IF bs_caphurt(t.snap) THEN RETURN jsonb_build_object('ok', false, 'msg', '对方的船长还在养伤，打不了'); END IF;
  mt := bs_captier(a.snap); ft := bs_captier(t.snap);
  v_mygold := GREATEST(0, round(bs_num(a.snap->>'gold'))::bigint);
  v_tgold := GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint);
  v_asnap := a.snap; v_tsnap := t.snap;
  IF mt > ft THEN
    IF v_tgold > 0 THEN v_take := LEAST(v_tgold, 40, GREATEST(8, round(v_tgold * 0.05)))::int; END IF;
    v_mygold := v_mygold + v_take; v_tgold := v_tgold - v_take;
    v_asnap := jsonb_set(v_asnap, '{gold}', to_jsonb(v_mygold));
    v_tsnap := jsonb_set(bs_hurtcap(v_tsnap, v_now), '{gold}', to_jsonb(v_tgold));
    v_t_hurt := now() + interval '180 seconds'; v_lost := v_take; v_res := 'win';
  ELSIF mt < ft THEN
    IF v_mygold > 0 THEN v_take := LEAST(v_mygold, 40, GREATEST(8, round(v_mygold * 0.05)))::int; END IF;
    v_mygold := v_mygold - v_take; v_tgold := v_tgold + v_take;
    v_asnap := jsonb_set(bs_hurtcap(v_asnap, v_now), '{gold}', to_jsonb(v_mygold));
    v_tsnap := jsonb_set(v_tsnap, '{gold}', to_jsonb(v_tgold));
    v_a_hurt := now() + interval '180 seconds'; v_lost := v_take; v_res := 'lose';
  ELSE
    v_asnap := bs_hurtcap(v_asnap, v_now); v_tsnap := bs_hurtcap(v_tsnap, v_now);
    v_a_hurt := now() + interval '180 seconds'; v_t_hurt := now() + interval '180 seconds'; v_res := 'even';
  END IF;
  UPDATE bs_accounts SET snap = v_asnap, gold = v_mygold, rev = a.rev + 1, hurt_until = coalesce(v_a_hurt, hurt_until), last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  UPDATE bs_accounts SET snap = v_tsnap, gold = v_tgold, rev = t.rev + 1, hurt_until = coalesce(v_t_hurt, hurt_until), updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
  INSERT INTO bs_ledger (kind, from_name, to_name, gold, payload) VALUES ('rob', a.name, t.name, CASE WHEN v_res = 'win' THEN v_take ELSE 0 END, jsonb_build_object('result', v_res, 'take', v_take, 'tierA', mt, 'tierB', ft));
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'rob', a.name, jsonb_build_object('result', CASE v_res WHEN 'win' THEN 'robbed' WHEN 'lose' THEN 'won' ELSE 'even' END, 'gold', v_take));
  RETURN jsonb_build_object('ok', true, 'result', v_res, 'take', v_take, 'tierA', mt, 'tierB', ft,
    'myGold', v_mygold, 'myRev', v_myrev, 'myHurtUntil', CASE WHEN v_a_hurt IS NOT NULL THEN floor(extract(epoch from v_a_hurt) * 1000)::bigint ELSE 0 END,
    'targetGold', v_tgold, 'targetRev', v_trev, 'targetHurtUntil', CASE WHEN v_t_hurt IS NOT NULL THEN floor(extract(epoch from v_t_hurt) * 1000)::bigint ELSE 0 END);
END $$;

-- 捞人：付赎金把坐牢的真人捞出来（金币销毁）
CREATE OR REPLACE FUNCTION public.bs_bail(p_token text, p_target text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_tname text := btrim(coalesce(p_target, ''));
  v_sen numeric; v_cost int; v_mygold bigint; v_tgold bigint; v_home text; v_myrev bigint; v_trev bigint;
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
  IF t.name IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '名册里没有这位船长'); END IF;
  IF t.snap IS NULL OR jsonb_typeof(t.snap->'jail') <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '对方不在地牢'); END IF;
  v_sen := GREATEST(1, LEAST(720, bs_num(t.snap->'jail'->>'sentence')));
  v_cost := CEIL(CEIL(v_sen * 2) * 0.85)::int;
  v_mygold := GREATEST(0, round(bs_num(a.snap->>'gold'))::bigint);
  v_tgold := GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint);
  IF v_mygold < v_cost THEN RETURN jsonb_build_object('ok', false, 'msg', '捞人需要 ' || v_cost || ' 金，金币不足'); END IF;
  v_home := coalesce(t.snap->'jail'->>'home', t.port, '黑帆港');
  IF v_home NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_home := '黑帆港'; END IF;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(a.snap, '{gold}', to_jsonb(v_mygold - v_cost)), '{gold}', to_jsonb(v_mygold - v_cost)), gold = v_mygold - v_cost, rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(jsonb_set(t.snap, '{jail}', 'null'::jsonb), '{port}', to_jsonb(v_home)), '{port}', to_jsonb(v_home)), port = v_home, state_code = 'port', rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
  INSERT INTO bs_ledger (kind, from_name, to_name, gold) VALUES ('bail', a.name, t.name, v_cost);
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'bail', a.name, jsonb_build_object('gold', v_cost, 'port', v_home));
  RETURN jsonb_build_object('ok', true, 'cost', v_cost, 'myGold', v_mygold - v_cost, 'myRev', v_myrev, 'targetGold', v_tgold, 'targetRev', v_trev, 'targetPort', v_home);
END $$;

-- 真人驻守过路费：到港者付给驻守者（服务端上限 = 300 与到港者金币 15%）
CREATE OR REPLACE FUNCTION public.bs_toll(p_token text, p_owner text, p_toll int) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_oname text := btrim(coalesce(p_owner, ''));
  v_port text; v_toll int; v_mygold bigint; v_ogold bigint; v_obounty bigint; v_ogarr jsonb; v_pts int; v_myrev bigint; v_orev bigint;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  IF v_oname = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '该港无人驻守'); END IF;
  v_port := coalesce(nullif(a.snap->'voyage'->>'to', ''), a.port);
  IF a.name < v_oname THEN
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = v_oname FOR UPDATE;
  ELSE
    PERFORM 1 FROM bs_accounts WHERE name = v_oname FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  END IF;
  SELECT * INTO a FROM bs_accounts WHERE name = a.name;
  SELECT * INTO t FROM bs_accounts WHERE name = v_oname;
  IF t.name IS NULL OR t.garrison_port IS NULL OR t.state_code <> 'port' OR v_port IS DISTINCT FROM t.garrison_port THEN
    RETURN jsonb_build_object('ok', false, 'msg', '该港无人驻守');
  END IF;
  IF a.snap IS NULL OR t.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '对方尚未入档'); END IF;
  v_mygold := GREATEST(0, round(bs_num(a.snap->>'gold'))::bigint);
  v_ogold := GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint);
  v_obounty := GREATEST(0, round(bs_num(t.snap->>'bounty'))::bigint);
  v_toll := GREATEST(0, LEAST(coalesce(p_toll, 0), 300, floor(v_mygold * 0.15)::int, v_mygold::int));
  IF v_toll <= 0 THEN RETURN jsonb_build_object('ok', false, 'msg', '金币不足，缴不起过路费'); END IF;
  v_pts := CEIL(v_toll / 15.0)::int;
  v_ogarr := CASE WHEN jsonb_typeof(t.snap->'garrison') = 'object' THEN t.snap->'garrison' ELSE '{}'::jsonb END;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(jsonb_set(t.snap, '{gold}', to_jsonb(v_ogold + v_toll)), '{bounty}', to_jsonb(v_obounty + v_pts)), '{garrison}', v_ogarr || jsonb_build_object('tolls', round(bs_num(v_ogarr->>'tolls'))::int + 1, 'tollGold', round(bs_num(v_ogarr->>'tollGold'))::int + v_toll)),
    gold = v_ogold + v_toll, bounty = LEAST(999999999, t.bounty + v_pts), rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_orev;
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{gold}', to_jsonb(v_mygold - v_toll)), gold = v_mygold - v_toll, rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  INSERT INTO bs_ledger (kind, from_name, to_name, gold) VALUES ('toll', a.name, t.name, v_toll);
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'toll', a.name, jsonb_build_object('gold', v_toll));
  RETURN jsonb_build_object('ok', true, 'toll', v_toll, 'myGold', v_mygold - v_toll, 'myRev', v_myrev,
    'ownerGold', v_ogold + v_toll, 'ownerRev', v_orev, 'ownerBounty', v_obounty + v_pts);
END $$;

-- 武力夺港成功：清掉对方驻守
CREATE OR REPLACE FUNCTION public.bs_garrison_break(p_token text, p_target text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_tname text := btrim(coalesce(p_target, '')); v_port text; v_orev bigint;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  v_port := coalesce(nullif(a.snap->'voyage'->>'to', ''), a.port);
  IF a.name < v_tname THEN
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
  ELSE
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  END IF;
  SELECT * INTO t FROM bs_accounts WHERE name = v_tname;
  IF t.name IS NULL OR t.garrison_port IS NULL OR t.garrison_port <> v_port THEN RETURN jsonb_build_object('ok', false, 'msg', '该港无人驻守'); END IF;
  UPDATE bs_accounts SET snap = jsonb_set(t.snap, '{garrison}', 'null'::jsonb), garrison_port = NULL, rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_orev;
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'garrison_break', a.name, jsonb_build_object('port', v_port));
  RETURN jsonb_build_object('ok', true, 'ownerRev', v_orev);
END $$;

-- 黑吃黑（海上对真人）：每日同一目标一次；赢抢金币（封顶 300，通缉>=157 时减半）+ 全部货舱；输记事件不改对方
CREATE OR REPLACE FUNCTION public.bs_raid(p_token text, p_target text, p_won boolean) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_tname text := btrim(coalesce(p_target, ''));
  v_tgold bigint; v_tbounty bigint; v_loot bigint; v_acargo jsonb; v_tcargo jsonb; v_mygold bigint; v_myrev bigint; v_trev bigint; v_taken jsonb := '{}'::jsonb; v_g text; v_n numeric;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  IF v_tname = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '不能向自己动手'); END IF;
  IF a.state_code NOT IN ('sail', 'voyage') THEN RETURN jsonb_build_object('ok', false, 'msg', '你不在海上'); END IF;
  IF a.name < v_tname THEN
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
  ELSE
    PERFORM 1 FROM bs_accounts WHERE name = v_tname FOR UPDATE;
    PERFORM 1 FROM bs_accounts WHERE name = a.name FOR UPDATE;
  END IF;
  SELECT * INTO a FROM bs_accounts WHERE name = a.name;
  SELECT * INTO t FROM bs_accounts WHERE name = v_tname;
  IF t.name IS NULL OR t.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '对方不在海上'); END IF;
  IF t.state_code NOT IN ('sail', 'voyage') OR t.last_seen_at IS NULL OR t.last_seen_at < now() - interval '15 minutes' THEN RETURN jsonb_build_object('ok', false, 'msg', '对方不在海上'); END IF;
  IF EXISTS (SELECT 1 FROM bs_ledger WHERE kind = 'raid' AND from_name = a.name AND to_name = t.name
      AND created_at >= (date_trunc('day', now() AT TIME ZONE 'Asia/Shanghai') AT TIME ZONE 'Asia/Shanghai')) THEN
    RETURN jsonb_build_object('ok', false, 'msg', '今日已经劫过这位船长，明日请早');
  END IF;
  IF a.snap IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '存档异常'); END IF;
  IF NOT coalesce(p_won, false) THEN
    INSERT INTO bs_ledger (kind, from_name, to_name, gold, payload) VALUES ('raid', a.name, t.name, 0, jsonb_build_object('won', false));
    RETURN jsonb_build_object('ok', true, 'won', false, 'lootGold', 0, 'taken', '{}'::jsonb);
  END IF;
  IF t.port IS NULL AND t.state_code = 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '对方不在海上'); END IF;
  v_tgold := GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint);
  v_mygold := GREATEST(0, round(bs_num(a.snap->>'gold'))::bigint);
  v_tbounty := GREATEST(0, round(bs_num(t.snap->>'bounty'))::bigint);
  v_loot := CASE WHEN v_tgold <= 0 THEN 0 WHEN v_tbounty >= 157 THEN LEAST(300, floor(v_tgold * 0.5)::bigint) ELSE LEAST(300, v_tgold) END;
  v_acargo := CASE WHEN jsonb_typeof(a.snap->'cargo') = 'object' THEN a.snap->'cargo' ELSE '{}'::jsonb END;
  v_tcargo := CASE WHEN jsonb_typeof(t.snap->'cargo') = 'object' THEN t.snap->'cargo' ELSE '{}'::jsonb END;
  FOR v_g, v_n IN SELECT key, value FROM jsonb_each(v_tcargo) LOOP
    v_n := GREATEST(0, floor(bs_num(v_n::text)));
    IF v_n > 0 THEN
      v_taken := v_taken || jsonb_build_object(v_g, v_n);
      v_acargo := v_acargo || jsonb_build_object(v_g, GREATEST(0, floor(bs_num(v_acargo->>v_g))) + v_n);
    END IF;
  END LOOP;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(a.snap, '{gold}', to_jsonb(v_mygold + v_loot)), '{cargo}', v_acargo), gold = v_mygold + v_loot, rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  UPDATE bs_accounts SET snap = jsonb_set(jsonb_set(t.snap, '{gold}', to_jsonb(v_tgold - v_loot)), '{cargo}', '{}'::jsonb), gold = v_tgold - v_loot, rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
  INSERT INTO bs_ledger (kind, from_name, to_name, gold, payload) VALUES ('raid', a.name, t.name, v_loot::int, jsonb_build_object('taken', v_taken));
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'raid', a.name, jsonb_build_object('gold', v_loot, 'taken', v_taken));
  RETURN jsonb_build_object('ok', true, 'won', true, 'lootGold', v_loot, 'taken', v_taken, 'myGold', v_mygold + v_loot, 'myRev', v_myrev, 'targetGold', v_tgold - v_loot, 'targetRev', v_trev);
END $$;

-- 战败处置：赢家选释放（自己声望 +2）或押去黑帆地牢（自己通缉 +8，对方 30+通缉*2 秒封顶 240）
CREATE OR REPLACE FUNCTION public.bs_dispo(p_token text, p_target text, p_mode text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; t bs_accounts%ROWTYPE; v_tname text := btrim(coalesce(p_target, ''));
  v_mode text := CASE WHEN p_mode = 'jail' THEN 'jail' ELSE 'release' END; v_sen int; v_rep bigint; v_bounty bigint; v_myrev bigint; v_trev bigint; v_home text; v_tsnap jsonb;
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
  v_rep := GREATEST(0, round(bs_num(a.snap->>'rep'))::bigint);
  v_bounty := GREATEST(0, round(bs_num(a.snap->>'bounty'))::bigint);
  IF v_mode = 'release' THEN
    UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{rep}', to_jsonb(v_rep + 2)), rep = LEAST(999999999, a.rep + 2), rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
    INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'dispo_release', a.name, '{}'::jsonb);
    RETURN jsonb_build_object('ok', true, 'mode', 'release', 'myRev', v_myrev, 'myRep', v_rep + 2);
  END IF;
  IF jsonb_typeof(t.snap->'jail') = 'object' THEN RETURN jsonb_build_object('ok', true, 'mode', 'jail', 'already', true); END IF;
  v_sen := LEAST(240, GREATEST(30, 30 + round(bs_num(t.snap->>'bounty'))::int * 2));
  v_home := coalesce(nullif(t.snap->>'port', ''), '黑帆港');
  IF v_home NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_home := '黑帆港'; END IF;
  v_tsnap := jsonb_set(t.snap, '{jail}', jsonb_build_object('sentence', v_sen, 'until', (extract(epoch from now()) * 1000)::bigint + v_sen * 1000, 'home', v_home, 'wanted', round(bs_num(t.snap->>'bounty'))::int));
  UPDATE bs_accounts SET snap = v_tsnap, state_code = 'jail', port = v_home, rev = t.rev + 1, updated_at = now() WHERE name = t.name RETURNING rev INTO v_trev;
  UPDATE bs_accounts SET snap = jsonb_set(a.snap, '{bounty}', to_jsonb(v_bounty + 8)), bounty = LEAST(999999999, a.bounty + 8), rev = a.rev + 1, last_seen_at = now(), updated_at = now() WHERE name = a.name RETURNING rev INTO v_myrev;
  INSERT INTO bs_events (to_name, kind, from_name, payload) VALUES (t.name, 'dispo_jail', a.name, jsonb_build_object('sentence', v_sen));
  RETURN jsonb_build_object('ok', true, 'mode', 'jail', 'sentence', v_sen, 'myRev', v_myrev, 'myBounty', v_bounty + 8, 'targetRev', v_trev);
END $$;

-- 授权：内部工具不对客户端开放；业务 RPC 开放给 anon / authenticated
REVOKE ALL ON FUNCTION public.bs_num(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_newtoken() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_hash(text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_captier(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_caphurt(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_hurtcap(jsonb, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_pub(public.bs_accounts) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_register(text, text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_login(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_resume(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_logout(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_pull(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_save(text, jsonb, bigint, jsonb) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_world(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_greet(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_gift(text, text, int) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_rob(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_bail(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_toll(text, text, int) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_garrison_break(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_raid(text, text, boolean) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_dispo(text, text, text) TO anon, authenticated;

-- =====================================================================
-- V82 线上增量（2026-12-19 上线前实库已同步，以本段为准）
-- 1) bs_pub：route 兼容 voyage.startAt / voyage.start；补充 cargo（快照货舱）；
--    补充 jail 对象（sentence / until / home），供大厅/海上/地牢展示。
-- 2) bs_world：增加 garrisons（各港驻守者，3 天活跃）与 jails（在狱真人，3 天活跃）；
--    返回 rev（客户端据此判断是否 bs_pull 拉新档）。最终版签名与函数体见下。
-- 3) 新增 bs_salt(p_name)：返回注册时客户端盐 c_salt，登录前取盐；无此人返回 ok:false。
-- 4) bs_save：state_code 由 p_pub.state（客户端 cloudStateCode：port / voyage / jail）写入，
--    并以快照推导 captain_tier、garrison_port、hurt_until；force friends=[] & demoMode=false。
-- 5) 全部业务 RPC GRANT EXECUTE TO anon, authenticated；辅助函数与表 REVOKE。
-- =====================================================================
CREATE OR REPLACE FUNCTION public.bs_world(p_token text, p_port text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE a bs_accounts%ROWTYPE; v_port text; v_ev jsonb; v_top jsonb; v_bounty jsonb; v_here jsonb; v_sea jsonb; v_gar jsonb; v_jails jsonb; v_online int;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
  v_port := CASE WHEN p_port IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN p_port ELSE NULL END;
  SELECT coalesce(jsonb_agg(e), '[]'::jsonb) INTO v_ev FROM (
    SELECT jsonb_build_object('id', id, 'kind', kind, 'from', from_name, 'payload', payload, 'at', floor(extract(epoch from created_at) * 1000)::bigint) e
    FROM bs_events WHERE to_name = a.name AND NOT seen ORDER BY id DESC LIMIT 20) t;
  UPDATE bs_events SET seen = true WHERE to_name = a.name AND NOT seen AND id IN (SELECT (x->>'id')::bigint FROM jsonb_array_elements(v_ev) x);
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.rep DESC, t.created_at ASC), '[]'::jsonb) INTO v_top
    FROM (SELECT * FROM bs_accounts ORDER BY rep DESC, created_at ASC LIMIT 20) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.bounty DESC, t.name ASC), '[]'::jsonb) INTO v_bounty
    FROM (SELECT * FROM bs_accounts WHERE bounty > 0 ORDER BY bounty DESC, name ASC LIMIT 10) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_here
    FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND port = v_port AND state_code = 'port' AND last_seen_at > now() - interval '30 minutes' ORDER BY name ASC LIMIT 40) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_sea
    FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code IN ('sail', 'voyage') AND last_seen_at > now() - interval '10 minutes'
          AND jsonb_typeof(snap->'voyage') = 'object' AND snap->'voyage'->>'to' IS NOT NULL ORDER BY name ASC LIMIT 40) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_gar
    FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND garrison_port IS NOT NULL AND state_code = 'port' AND last_seen_at > now() - interval '3 days' ORDER BY name ASC LIMIT 20) t;
  SELECT coalesce(jsonb_agg(bs_pub(t) ORDER BY t.name ASC), '[]'::jsonb) INTO v_jails
    FROM (SELECT * FROM bs_accounts WHERE name <> a.name AND state_code = 'jail' AND last_seen_at > now() - interval '3 days' ORDER BY name ASC LIMIT 40) t;
  SELECT count(*) INTO v_online FROM bs_accounts WHERE last_seen_at > now() - interval '5 minutes';
  RETURN jsonb_build_object('ok', true, 'rev', a.rev, 'name', a.name, 'top', v_top, 'bounty', v_bounty, 'here', v_here, 'sea', v_sea, 'garrisons', v_gar, 'jails', v_jails, 'online', v_online, 'events', v_ev);
END $$;
CREATE OR REPLACE FUNCTION public.bs_salt(p_name text) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $$
  SELECT COALESCE((SELECT jsonb_build_object('ok', true, 'salt', c_salt) FROM bs_accounts WHERE name = btrim(coalesce(p_name, ''))), jsonb_build_object('ok', false, 'msg', '船长名或口令不符'))
$$;
GRANT EXECUTE ON FUNCTION public.bs_world(text, text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_salt(text) TO anon, authenticated;
