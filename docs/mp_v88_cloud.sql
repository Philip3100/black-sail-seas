-- 黑帆海域 V88 真人联机组队 · 云库迁移
-- 设计：只要组队，队友只需「点准备」；目的地、航程事件、遭遇战、关隘、驻守等一切航海决策全部由队长一人完成。
--   * bs_teams：每队一行（队长、成员及准备状态、目的地、port/sailing 状态、seq 版本号、队长投影 state、待处理邀请 invites）。
--   * bs_team_poll(p_token)：任何已登录船长每 4 秒拉一次 —— 返回我所在船队（含队长投影 state / 成员状态 / 是否队长）+ 邀请我的船队列表。
--   * bs_team(p_token,p_act,p_data)：统一动作入口
--       create / invite / accept / decline / ready / dest / depart / sync / settle / kick / leave / dissolve
--     服务端校验：只有队长能 invite/dest/depart/sync/settle/kick/dissolve；只有成员本人能 ready/leave；
--     出发校验全队已准备、同港、在线；settle 由队长提交各船结算补丁（金币/名册/士气/到港），服务端按名字序原子写回各成员账号。
--   * 航程内事件/战斗仍由队长客户端（队长即权威模拟端）结算，state 只同步展示投影；到港由 settle 落账。
-- 依赖 V82~V87（bs_accounts / bs_events / bs_cols / bs_logadd / bs_ship_factor / bs_hero_buffs / bs_num / bs_jsround）。

CREATE TABLE IF NOT EXISTS public.bs_teams (
  id text PRIMARY KEY,
  leader text NOT NULL,
  dest text,
  status text NOT NULL DEFAULT 'port',
  seq integer NOT NULL DEFAULT 0,
  members jsonb NOT NULL DEFAULT '[]'::jsonb,
  invites jsonb NOT NULL DEFAULT '[]'::jsonb,
  state jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS bs_teams_members_gin ON public.bs_teams USING gin (members jsonb_path_ops);
CREATE INDEX IF NOT EXISTS bs_teams_invites_gin ON public.bs_teams USING gin (invites jsonb_path_ops);
CREATE INDEX IF NOT EXISTS bs_teams_leader_idx ON public.bs_teams (leader);
ALTER TABLE public.bs_teams ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.bs_teams FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_team_pub(p_acc bs_accounts, p_full boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public'
AS $function$
DECLARE
 s jsonb := coalesce(p_acc.snap, '{}'::jsonb);
 bf jsonb; shipf double precision; morale double precision; sp double precision;
 crew jsonb; alive int := 1; fit int := 1;
BEGIN
 crew := CASE WHEN jsonb_typeof(s -> 'crew') = 'array' THEN s -> 'crew' ELSE '[]'::jsonb END;
 SELECT count(*) FILTER (WHERE coalesce((x ->> 'alive')::boolean, true)),
        count(*) FILTER (WHERE coalesce((x ->> 'alive')::boolean, true) AND NOT coalesce((x ->> 'hurt')::boolean, false))
   INTO alive, fit FROM jsonb_array_elements(crew) x;
 IF coalesce(alive, 0) < 1 THEN alive := 1; END IF;
 IF coalesce(fit, 0) < 1 THEN fit := 1; END IF;
 bf := bs_hero_buffs(CASE WHEN jsonb_typeof(s -> 'heroes') = 'array' THEN s -> 'heroes' ELSE '[]'::jsonb END);
 shipf := CASE WHEN jsonb_typeof(s -> 'ship') = 'object' THEN bs_ship_factor(
    coalesce((s -> 'ship' ->> 'dur')::double precision, 100), coalesce((s -> 'ship' ->> 'maxdur')::double precision, 100),
    coalesce((s -> 'ship' ->> 'cannon')::double precision, 10), coalesce((s -> 'ship' ->> 'armor')::double precision, 10)) ELSE 1 END;
 morale := LEAST(100, GREATEST(1, coalesce(bs_num(s ->> 'morale'), 50) + coalesce((bf ->> 'morale')::double precision, 0)));
 sp := coalesce((s -> 'ship' ->> 'speed')::double precision, 5);
 RETURN jsonb_build_object('name', p_acc.name, 'port', p_acc.port, 'state', p_acc.state_code,
  'gold', p_acc.gold, 'crewN', alive, 'fit', fit, 'morale', morale, 'shipF', shipf, 'speed', sp,
  'maneuver', sp * 0.6, 'power', p_acc.power, 'tier', p_acc.captain_tier,
  'online', coalesce(p_acc.last_seen_at > now() - interval '3 minutes', false),
  'crew', CASE WHEN coalesce(p_full, false) THEN crew ELSE NULL END);
END $function$;
REVOKE ALL ON FUNCTION public.bs_team_pub(public.bs_accounts, boolean) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_team_poll(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; t bs_teams%ROWTYPE; v_members jsonb := '[]'::jsonb; v_inv jsonb := '[]'::jsonb;
 v_m jsonb; v_acc bs_accounts%ROWTYPE; v_self jsonb := NULL;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now();
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
 SELECT coalesce(jsonb_agg(jsonb_build_object('team', x.id, 'leader', x.leader, 'dest', x.dest,
    'count', jsonb_array_length(x.members), 'at', floor(extract(epoch from x.updated_at) * 1000)::bigint)
    ORDER BY x.updated_at DESC), '[]'::jsonb) INTO v_inv
   FROM bs_teams x
  WHERE x.invites @> jsonb_build_array(jsonb_build_object('name', a.name)) AND x.status = 'port';
 SELECT * INTO t FROM bs_teams WHERE members @> jsonb_build_array(jsonb_build_object('name', a.name)) LIMIT 1;
 IF t.id IS NULL THEN
  RETURN jsonb_build_object('ok', true, 'team', NULL, 'invites', v_inv);
 END IF;
 FOR v_m IN SELECT x FROM jsonb_array_elements(t.members) x LOOP
  SELECT * INTO v_acc FROM bs_accounts WHERE name = (v_m ->> 'name');
  IF NOT FOUND THEN CONTINUE; END IF;
  IF v_acc.name = a.name THEN
   v_self := bs_team_pub(v_acc, true);
  ELSE
   v_self := bs_team_pub(v_acc, a.name = t.leader);
  END IF;
  v_members := v_members || jsonb_build_array(v_self || jsonb_build_object('ready', coalesce((v_m ->> 'ready')::boolean, false),
    'leader', v_acc.name = t.leader));
 END LOOP;
 RETURN jsonb_build_object('ok', true, 'invites', v_inv,
  'team', jsonb_build_object('id', t.id, 'leader', t.leader, 'isLeader', a.name = t.leader,
   'dest', t.dest, 'status', t.status, 'seq', t.seq, 'members', v_members, 'state', t.state,
   'updatedAt', floor(extract(epoch from t.updated_at) * 1000)::bigint));
END $function$;
REVOKE ALL ON FUNCTION public.bs_team_poll(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_team_poll(text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_team(p_token text, p_act text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; t bs_teams%ROWTYPE; d jsonb := coalesce(p_data, '{}'::jsonb);
 v_act text := coalesce(p_act, ''); v_max int := 5;
 v_id text; v_name text; v_team text; v_dest text; v_ready boolean; v_err text;
 v_tgt bs_accounts%ROWTYPE; v_leader bs_accounts%ROWTYPE; v_m jsonb; v_x jsonb; v_i int;
 v_snap jsonb; v_cols jsonb; v_patch jsonb; v_patches jsonb; v_pname text; v_names text[];
 v_state jsonb; v_seq int; v_now_ms bigint;
BEGIN
 SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
 IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
 UPDATE bs_accounts SET last_seen_at = now() WHERE name = a.name;
 v_now_ms := (extract(epoch from now()) * 1000)::bigint;

 IF v_act = 'create' THEN
  IF EXISTS (SELECT 1 FROM bs_teams WHERE members @> jsonb_build_array(jsonb_build_object('name', a.name))) THEN
   RETURN jsonb_build_object('ok', false, 'msg', '你已经在船队里了');
  END IF;
  IF a.state_code <> 'port' OR a.port IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '只有在港才能组建船队'); END IF;
  v_id := 'tm' || substr(md5(random()::text || clock_timestamp()::text || a.name), 1, 12);
  INSERT INTO bs_teams(id, leader, dest, status, seq, members, invites, state)
   VALUES (v_id, a.name, NULL, 'port', 1,
    jsonb_build_array(jsonb_build_object('name', a.name, 'ready', true, 'joined', v_now_ms)), '[]'::jsonb, '{}'::jsonb);
  RETURN jsonb_build_object('ok', true, 'team', v_id);
 END IF;

 IF v_act = 'decline' THEN
  v_team := btrim(coalesce(d ->> 'team', ''));
  UPDATE bs_teams SET invites = coalesce((SELECT jsonb_agg(x) FROM jsonb_array_elements(invites) x WHERE coalesce(x ->> 'name', '') <> a.name), '[]'::jsonb),
    updated_at = now()
   WHERE id = v_team AND invites @> jsonb_build_array(jsonb_build_object('name', a.name));
  RETURN jsonb_build_object('ok', true);
 END IF;

 IF v_act = 'accept' THEN
  v_team := btrim(coalesce(d ->> 'team', ''));
  SELECT * INTO t FROM bs_teams WHERE id = v_team FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '这条组队邀请已失效'); END IF;
  IF NOT (t.invites @> jsonb_build_array(jsonb_build_object('name', a.name))) THEN RETURN jsonb_build_object('ok', false, 'msg', '邀请已失效（可能已被拒绝或撤回）'); END IF;
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '船队已经出发了，等下一趟'); END IF;
  IF a.state_code <> 'port' OR a.port IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '只有在港才能入队'); END IF;
  IF t.members @> jsonb_build_array(jsonb_build_object('name', a.name)) THEN RETURN jsonb_build_object('ok', false, 'msg', '你已经在这支船队里'); END IF;
  IF jsonb_array_length(t.members) >= v_max THEN RETURN jsonb_build_object('ok', false, 'msg', '船队已满（含队长最多 ' || v_max || ' 船）'); END IF;
  IF EXISTS (SELECT 1 FROM bs_teams x WHERE x.id <> t.id AND x.members @> jsonb_build_array(jsonb_build_object('name', a.name))) THEN
   RETURN jsonb_build_object('ok', false, 'msg', '你已经在别的船队里，先退出再加入');
  END IF;
  SELECT * INTO v_leader FROM bs_accounts WHERE name = t.leader;
  IF NOT FOUND OR v_leader.state_code <> 'port' OR v_leader.port IS DISTINCT FROM a.port THEN
   RETURN jsonb_build_object('ok', false, 'msg', '队长不在本港了，这条邀请作废');
  END IF;
  UPDATE bs_teams SET members = t.members || jsonb_build_array(jsonb_build_object('name', a.name, 'ready', false, 'joined', v_now_ms)),
    invites = coalesce((SELECT jsonb_agg(x) FROM jsonb_array_elements(t.invites) x WHERE coalesce(x ->> 'name', '') <> a.name), '[]'::jsonb),
    seq = t.seq + 1, updated_at = now()
   WHERE id = t.id;
  IF jsonb_typeof(t.state -> 'lobby') = 'object' THEN
   UPDATE bs_teams SET state = jsonb_set(state, '{lobby,members}',
     coalesce(CASE WHEN jsonb_typeof(state -> 'lobby' -> 'members') = 'array' THEN state -> 'lobby' -> 'members' ELSE '[]'::jsonb END, '[]'::jsonb)
     || jsonb_build_array(jsonb_build_object('id', 'cloud:' || a.name, 'cloudName', a.name, 'name', a.name, 'ready', false,
        'place', a.port, 'gold', a.gold, 'cloud', true)), true)
    WHERE id = t.id;
  END IF;
  RETURN jsonb_build_object('ok', true, 'team', t.id, 'leader', t.leader);
 END IF;

 SELECT * INTO t FROM bs_teams WHERE members @> jsonb_build_array(jsonb_build_object('name', a.name)) LIMIT 1 FOR UPDATE;
 IF t.id IS NULL THEN
  IF v_act = 'leave' THEN RETURN jsonb_build_object('ok', true, 'note', 'not-in-team'); END IF;
  RETURN jsonb_build_object('ok', false, 'msg', '你还没有船队');
 END IF;

 IF v_act = 'invite' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能发出组队邀请'); END IF;
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能邀请队友'); END IF;
  IF a.state_code <> 'port' OR a.port IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '只有在港才能邀请队友'); END IF;
  v_name := btrim(coalesce(d ->> 'target', ''));
  IF v_name = '' OR v_name = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '无效的邀请对象'); END IF;
  IF jsonb_array_length(t.members) >= v_max THEN RETURN jsonb_build_object('ok', false, 'msg', '队伍已满（含队长最多 ' || v_max || ' 船）'); END IF;
  IF t.members @> jsonb_build_array(jsonb_build_object('name', v_name)) THEN RETURN jsonb_build_object('ok', false, 'msg', '对方已在队里'); END IF;
  SELECT * INTO v_tgt FROM bs_accounts WHERE name = v_name;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', '查无此船长'); END IF;
  IF v_tgt.state_code <> 'port' OR v_tgt.port IS DISTINCT FROM a.port THEN
   RETURN jsonb_build_object('ok', false, 'msg', '只能邀请同在 ' || a.port || ' 的船长');
  END IF;
  IF coalesce(v_tgt.last_seen_at, 'epoch'::timestamptz) < now() - interval '10 minutes' THEN
   RETURN jsonb_build_object('ok', false, 'msg', '对方不在线（10 分钟内没有活跃记录）');
  END IF;
  IF EXISTS (SELECT 1 FROM bs_teams x WHERE x.id <> t.id AND x.members @> jsonb_build_array(jsonb_build_object('name', v_name))) THEN
   RETURN jsonb_build_object('ok', false, 'msg', '对方已经在别的船队里');
  END IF;
  SELECT coalesce(jsonb_agg(x), '[]'::jsonb) INTO v_x FROM jsonb_array_elements(t.invites) x
   WHERE coalesce(x ->> 'name', '') <> v_name AND coalesce((x ->> 'at')::bigint, 0) > v_now_ms - 600000;
  v_x := v_x || jsonb_build_array(jsonb_build_object('name', v_name, 'at', v_now_ms));
  UPDATE bs_teams SET invites = v_x, seq = t.seq + 1, updated_at = now() WHERE id = t.id;
  RETURN jsonb_build_object('ok', true, 'sent', v_name);
 END IF;

 IF v_act = 'ready' THEN
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能改准备状态'); END IF;
  IF a.name = t.leader THEN RETURN jsonb_build_object('ok', true, 'ready', true); END IF;
  v_ready := coalesce((d ->> 'ready')::boolean,
    NOT coalesce((SELECT (x ->> 'ready')::boolean FROM jsonb_array_elements(t.members) x WHERE x ->> 'name' = a.name), false));
  IF a.state_code <> 'port' OR a.port IS DISTINCT FROM (SELECT port FROM bs_accounts WHERE name = t.leader) THEN
   RETURN jsonb_build_object('ok', false, 'msg', '你不在队长所在港口，无法准备');
  END IF;
  UPDATE bs_teams SET members = (SELECT jsonb_agg(CASE WHEN x ->> 'name' = a.name THEN jsonb_set(x, '{ready}', to_jsonb(v_ready), true) ELSE x END) FROM jsonb_array_elements(members) x),
    seq = seq + 1, updated_at = now() WHERE id = t.id;
  RETURN jsonb_build_object('ok', true, 'ready', v_ready);
 END IF;

 IF v_act = 'dest' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能选目的地'); END IF;
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能改目的地'); END IF;
  v_dest := btrim(coalesce(d ->> 'dest', ''));
  IF v_dest NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') OR v_dest = a.port THEN
   RETURN jsonb_build_object('ok', false, 'msg', '不能选当前港或未知港口');
  END IF;
  UPDATE bs_teams SET dest = v_dest, seq = seq + 1, updated_at = now(),
    state = CASE WHEN jsonb_typeof(state -> 'lobby') = 'object' THEN jsonb_set(state, '{lobby,dest}', to_jsonb(v_dest), true) ELSE state END
   WHERE id = t.id;
  RETURN jsonb_build_object('ok', true, 'dest', v_dest);
 END IF;

 IF v_act = 'kick' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能请离队员'); END IF;
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能请离队员'); END IF;
  v_name := btrim(coalesce(d ->> 'target', ''));
  IF v_name = '' OR v_name = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '无效对象'); END IF;
  IF NOT (t.members @> jsonb_build_array(jsonb_build_object('name', v_name))) THEN RETURN jsonb_build_object('ok', false, 'msg', '对方不在队伍里'); END IF;
  UPDATE bs_teams SET members = coalesce((SELECT jsonb_agg(x) FROM jsonb_array_elements(t.members) x WHERE x ->> 'name' <> v_name), '[]'::jsonb),
    seq = t.seq + 1, updated_at = now(),
    state = CASE WHEN jsonb_typeof(t.state -> 'lobby' -> 'members') = 'array' THEN
      jsonb_set(t.state, '{lobby,members}', coalesce((SELECT jsonb_agg(y) FROM jsonb_array_elements(t.state -> 'lobby' -> 'members') y
        WHERE coalesce(y ->> 'cloudName', '') <> v_name), '[]'::jsonb), true) ELSE t.state END
   WHERE id = t.id;
  RETURN jsonb_build_object('ok', true, 'kicked', v_name);
 END IF;

 IF v_act = 'leave' THEN
  IF t.leader = a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '你是队长：请用「解散队伍」'); END IF;
  IF t.status = 'sailing' THEN
   SELECT * INTO v_leader FROM bs_accounts WHERE name = t.leader;
   IF FOUND AND coalesce(v_leader.last_seen_at, 'epoch'::timestamptz) > now() - interval '2 minutes' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '航行中：等队长结算到港后再退队（队长离线超 2 分钟可弃船离队）');
   END IF;
  END IF;
  UPDATE bs_teams SET members = coalesce((SELECT jsonb_agg(x) FROM jsonb_array_elements(t.members) x WHERE x ->> 'name' <> a.name), '[]'::jsonb),
    status = CASE WHEN t.status = 'sailing' THEN 'port' ELSE t.status END,
    state = CASE WHEN t.status = 'sailing' THEN jsonb_set(coalesce(t.state, '{}'::jsonb), '{scene}',
      jsonb_build_object('k', 'port', 'title', '队员离队', 'desc', a.name || ' 等不到队长，弃船回港：船队航程中止'), true) ELSE t.state END,
    seq = t.seq + 1, updated_at = now() WHERE id = t.id;
  RETURN jsonb_build_object('ok', true);
 END IF;

 IF v_act = 'dissolve' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能解散队伍'); END IF;
  IF t.status = 'sailing' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能解散（到港后再解散）'); END IF;
  DELETE FROM bs_teams WHERE id = t.id;
  RETURN jsonb_build_object('ok', true);
 END IF;

 IF v_act = 'depart' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能发起出发'); END IF;
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '船队已经在航行中'); END IF;
  IF a.state_code <> 'port' OR a.port IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '只有在港才能出发'); END IF;
  v_dest := coalesce(nullif(btrim(coalesce(d ->> 'dest', '')), ''), t.dest, '');
  IF v_dest NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') OR v_dest = a.port THEN
   RETURN jsonb_build_object('ok', false, 'msg', '队长还没选好目的地');
  END IF;
  IF jsonb_array_length(t.members) < 2 THEN RETURN jsonb_build_object('ok', false, 'msg', '只有你 1 船：先邀请同港队友，或解散船队后单人出海'); END IF;
  FOR v_m IN SELECT x FROM jsonb_array_elements(t.members) x LOOP
   v_name := v_m ->> 'name';
   IF NOT coalesce((v_m ->> 'ready')::boolean, false) THEN RETURN jsonb_build_object('ok', false, 'msg', v_name || ' 还没点准备'); END IF;
   SELECT * INTO v_tgt FROM bs_accounts WHERE name = v_name;
   IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', v_name || ' 的账号不存在'); END IF;
   IF v_tgt.state_code <> 'port' OR v_tgt.port IS DISTINCT FROM a.port THEN
    RETURN jsonb_build_object('ok', false, 'msg', v_name || ' 不在 ' || a.port || '，等他会合');
   END IF;
   IF v_name <> a.name AND coalesce(v_tgt.last_seen_at, 'epoch'::timestamptz) < now() - interval '3 minutes' THEN
    RETURN jsonb_build_object('ok', false, 'msg', v_name || ' 不在线，等他上线或先请离队伍');
   END IF;
  END LOOP;
  v_state := CASE WHEN jsonb_typeof(d -> 'state') = 'object' THEN d -> 'state' ELSE t.state END;
  UPDATE bs_teams SET status = 'sailing', dest = v_dest, seq = t.seq + 1, updated_at = now(),
    state = jsonb_set(jsonb_set(coalesce(v_state, '{}'::jsonb), '{dest}', to_jsonb(v_dest), true), '{scene}',
      jsonb_build_object('k', 'idle', 'title', '启航', 'desc', '船队已出发：' || a.port || ' → ' || v_dest || '，一切由队长决策'), true)
   WHERE id = t.id RETURNING seq INTO v_seq;
  SELECT jsonb_agg(bs_team_pub(x, true) || jsonb_build_object('ready', coalesce((mm ->> 'ready')::boolean, false), 'leader', x.name = a.name) ORDER BY ord)
    INTO v_x
    FROM jsonb_array_elements(t.members) WITH ORDINALITY AS e(mm, ord)
    JOIN bs_accounts x ON x.name = (mm ->> 'name');
  RETURN jsonb_build_object('ok', true, 'team', t.id, 'seq', v_seq, 'dest', v_dest, 'members', coalesce(v_x, '[]'::jsonb));
 END IF;

 IF v_act = 'sync' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能同步船队状态'); END IF;
  IF jsonb_typeof(d -> 'state') <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '状态格式无效'); END IF;
  IF octet_length((d -> 'state')::text) > 60000 THEN RETURN jsonb_build_object('ok', false, 'msg', '船队状态过大'); END IF;
  /* V88：port 也允许同步（大厅状态持久化） */
  v_dest := NULLIF(btrim(coalesce(d -> 'state' -> 'lobby' ->> 'dest', '')), '');
  UPDATE bs_teams SET state = d -> 'state', dest = coalesce(v_dest, dest), seq = t.seq + 1, updated_at = now() WHERE id = t.id RETURNING seq INTO v_seq;
  RETURN jsonb_build_object('ok', true, 'seq', v_seq);
 END IF;

 IF v_act = 'settle' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能结算航程'); END IF;
  IF t.status <> 'sailing' THEN RETURN jsonb_build_object('ok', true, 'seq', t.seq, 'note', 'not-sailing'); END IF;
  v_patches := CASE WHEN jsonb_typeof(d -> 'patches') = 'object' THEN d -> 'patches' ELSE '{}'::jsonb END;
  v_dest := btrim(coalesce(d ->> 'port', ''));
  IF v_dest NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') THEN v_dest := a.port; END IF;
  IF v_dest IS NULL THEN v_dest := '黑帆港'; END IF;
  v_names := ARRAY(SELECT jsonb_object_keys(v_patches) ORDER BY 1);
  FOREACH v_pname IN ARRAY coalesce(v_names, ARRAY[]::text[]) LOOP
   IF v_pname = a.name THEN CONTINUE; END IF;
   IF NOT (t.members @> jsonb_build_array(jsonb_build_object('name', v_pname))) THEN CONTINUE; END IF;
   v_patch := v_patches -> v_pname;
   SELECT * INTO v_tgt FROM bs_accounts WHERE name = v_pname FOR UPDATE;
   IF NOT FOUND OR v_tgt.snap IS NULL OR jsonb_typeof(v_tgt.snap) <> 'object' THEN CONTINUE; END IF;
   v_snap := v_tgt.snap;
   IF v_patch ? 'gold' THEN
    v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(GREATEST(0, LEAST(999999999, bs_jsround(bs_num(v_patch ->> 'gold')))::bigint)), true);
   END IF;
   IF jsonb_typeof(v_patch -> 'crew') = 'array' AND jsonb_array_length(v_patch -> 'crew') BETWEEN 1 AND 500 THEN
    v_snap := jsonb_set(v_snap, '{crew}', v_patch -> 'crew', true);
   END IF;
   IF v_patch ? 'morale' THEN
    v_snap := jsonb_set(v_snap, '{morale}', to_jsonb(GREATEST(1, LEAST(100, bs_jsround(bs_num(v_patch ->> 'morale'))))), true);
   END IF;
   v_snap := jsonb_set(v_snap, '{port}', to_jsonb(v_dest), true);
   v_snap := jsonb_set(v_snap, '{voyage}', 'null'::jsonb, true);
   v_snap := jsonb_set(v_snap, '{encounter}', 'null'::jsonb, true);
   v_snap := jsonb_set(v_snap, '{lastReport}', 'null'::jsonb, true);
   v_snap := jsonb_set(v_snap, '{gate}', 'null'::jsonb, true);
   v_snap := jsonb_set(v_snap, '{sailBack}', 'false'::jsonb, true);
   v_snap := jsonb_set(v_snap, '{page}', '"port"'::jsonb, true);
   v_snap := bs_logadd(v_snap, left(coalesce(nullif(btrim(coalesce(v_patch ->> 'log', '')), ''), '船队航程（队长 ' || a.name || '）结束：抵达 ' || v_dest), 140), 'g');
   v_cols := bs_cols(v_snap);
   UPDATE bs_accounts SET snap = v_snap, rev = v_tgt.rev + 1,
     gold = (v_cols ->> 'gold')::bigint, rep = (v_cols ->> 'rep')::int, bounty = (v_cols ->> 'bounty')::int,
     crew = (v_cols ->> 'crew')::int, port = v_cols ->> 'port', state_code = coalesce(v_cols ->> 'sc', 'port'),
     power = (v_cols ->> 'power')::int, captain_tier = (v_cols ->> 'tier')::int, garrison_port = v_cols ->> 'gp',
     hurt_until = CASE WHEN v_cols ->> 'hurt_ms' IS NULL THEN NULL ELSE to_timestamp((v_cols ->> 'hurt_ms')::bigint / 1000.0) END,
     updated_at = now(), last_seen_at = now()
    WHERE name = v_pname;
   INSERT INTO bs_events (to_name, kind, from_name, payload)
    VALUES (v_pname, 'team_settle', a.name, jsonb_build_object('port', v_dest, 'gold', (v_cols ->> 'gold')::bigint,
      'note', left(coalesce(v_patch ->> 'log', ''), 140)));
  END LOOP;
  UPDATE bs_teams SET status = 'port', dest = NULL, seq = t.seq + 1, updated_at = now(),
    members = (SELECT jsonb_agg(jsonb_set(x, '{ready}', to_jsonb((x ->> 'name') = t.leader), true)) FROM jsonb_array_elements(t.members) x),
    state = CASE WHEN jsonb_typeof(d -> 'state') = 'object' THEN d -> 'state' ELSE t.state END
   WHERE id = t.id RETURNING seq INTO v_seq;
  RETURN jsonb_build_object('ok', true, 'seq', v_seq, 'port', v_dest, 'applied', to_jsonb(coalesce(v_names, ARRAY[]::text[])));
 END IF;

 RETURN jsonb_build_object('ok', false, 'msg', '未知的船队操作');
END $function$;
REVOKE ALL ON FUNCTION public.bs_team(text, text, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.bs_team(text, text, jsonb) TO anon, authenticated;
