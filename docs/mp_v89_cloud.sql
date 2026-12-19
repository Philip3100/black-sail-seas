-- 黑帆海域 V89 · 联机整队驻守分账 + 船队驻守态校验
-- 依赖 V82~V88；bs_save 在 V84 基础上增加 team garrison 按份额写回；bs_team 增加 garr_start/garr_end 与驻守期动作守卫；bs_team_poll 增 rev 与失效驻守自动清理（登记后 15 秒宽限期，避免刚发起就被队友轮询误清）。

CREATE OR REPLACE FUNCTION public.bs_save(p_token text, p_snap jsonb, p_rev bigint, p_pub jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  a bs_accounts%ROWTYPE; v_snap jsonb; v_gold bigint; v_rep int; v_bounty int; v_crew int; v_port text; v_sc text;
  v_power int; v_tier int; v_gp text; v_hurt timestamptz; v_newrev bigint;
  v_req_k text; v_req_c int; v_ck text; v_hasg boolean;
  v_newk text; v_newfrom timestamptz; v_newdone int; v_newcred timestamptz;
  v_cred int := 0; v_cg bigint := 0; v_cw int := 0;
  v_allowed int; v_gap double precision; v_maxinc int; v_claim int;
  v_kk text; v_kg text; i int; cj jsonb;
  v_day text; v_today date; v_mkt jsonb; v_conf jsonb; v_hasenc boolean;
  v_tg jsonb; v_m jsonb; v_tname text; v_tsum double precision; v_tsh double precision;
  v_tmg bigint; v_tmw int; v_tmsg text; v_selfg bigint := 0; v_selfw int := 0; v_team boolean := false;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  v_day := bs_day_cn(now()); v_today := v_day::date; v_mkt := bs_mkt_roll(a.mkt, a.mkt_day, v_today);
  IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
  IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
  IF p_rev IS DISTINCT FROM a.rev THEN
    v_conf := CASE WHEN a.snap IS NULL THEN NULL ELSE a.snap || jsonb_build_object('market', v_mkt, 'mktDay', v_day) END;
    RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', v_conf);
  END IF;
  v_req_k := NULLIF(p_snap->'__gc'->>'k', '');
  v_req_c := CASE WHEN coalesce(p_snap->'__gc'->>'c', '') ~ '^[0-9]{1,9}$' THEN LEAST(100000000, (p_snap->'__gc'->>'c')::int) ELSE 0 END;
  v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false, 'market', v_mkt, 'mktDay', v_day);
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
  v_hasg := v_gp IS NOT NULL;
  IF v_hasg THEN
    v_ck := v_gp || '#' || coalesce(NULLIF(regexp_replace(coalesce(v_snap->'garrison'->>'gid', '0'), '[^0-9]', '', 'g'), ''), '0');
    IF p_snap->'__gc' IS NULL THEN
      v_req_c := CASE WHEN coalesce(v_snap->'garrison'->>'cycles', '') ~ '^[0-9]{1,9}$' THEN (v_snap->'garrison'->>'cycles')::int ELSE 0 END;
    END IF;
  END IF;
  v_newk := NULL; v_newfrom := NULL; v_newdone := 0; v_newcred := NULL;
  IF v_hasg THEN
    IF a.g_key IS NOT NULL AND a.g_key = v_ck AND a.g_from IS NOT NULL THEN
      v_allowed := floor(extract(epoch FROM (now() - a.g_from)) / 300.0)::int;
      v_gap := extract(epoch FROM (now() - coalesce(a.g_cred_at, a.g_from)));
      v_maxinc := CASE WHEN v_gap > 1200 THEN 12 ELSE floor(v_gap / 300.0)::int + 1 END;
      v_claim := LEAST(v_req_c, v_allowed, a.g_done + v_maxinc);
      v_cred := GREATEST(0, v_claim - a.g_done);
      v_newk := a.g_key; v_newfrom := a.g_from; v_newdone := a.g_done + v_cred; v_newcred := now();
    ELSE
      v_newk := v_ck; v_newfrom := now(); v_newdone := 0; v_newcred := now();
    END IF;
  ELSE
    IF a.g_key IS NOT NULL AND v_req_k IS NOT NULL AND a.g_key = v_req_k AND a.g_from IS NOT NULL THEN
      v_allowed := floor(extract(epoch FROM (now() - a.g_from)) / 300.0)::int;
      v_gap := extract(epoch FROM (now() - coalesce(a.g_cred_at, a.g_from)));
      v_maxinc := CASE WHEN v_gap > 1200 THEN 12 ELSE floor(v_gap / 300.0)::int + 1 END;
      v_claim := LEAST(v_req_c, v_allowed, a.g_done + v_maxinc);
      v_cred := GREATEST(0, v_claim - a.g_done);
      v_newdone := 0;
    END IF;
  END IF;
  IF v_cred > 0 THEN
    v_kk := split_part(a.g_key, '#', 1);
    v_kg := split_part(a.g_key, '#', 2);
    FOR i IN 0..(v_cred - 1) LOOP
      cj := bs_garr_cycle(v_kk, v_kg, a.g_done + i);
      v_cg := v_cg + coalesce((cj->>'toll')::bigint, 0);
      v_cw := v_cw + coalesce((cj->>'wanted')::int, 0);
    END LOOP;
    v_selfg := v_cg; v_selfw := v_cw;
    /* V89 联机整队驻守：队长云端船队若正同港驻守，过路费/通缉按份额写回各真人队友账号（余数归队长） */
    IF v_hasg THEN
      v_tg := NULL;
      SELECT x.state -> 'garrison' INTO v_tg FROM bs_teams x
       WHERE x.leader = a.name AND jsonb_typeof(x.state -> 'garrison') = 'object' LIMIT 1;
      IF v_tg IS NOT NULL AND (v_tg ->> 'port') = v_kk
         AND regexp_replace(coalesce(v_tg ->> 'gid', '0'), '[^0-9]', '', 'g') = v_kg
         AND jsonb_typeof(v_tg -> 'members') = 'array' AND jsonb_array_length(v_tg -> 'members') >= 2 THEN
        v_team := true;
        SELECT coalesce(sum(GREATEST(0, LEAST(1, coalesce(bs_num(m ->> 'share'), 0)))), 0) INTO v_tsum
          FROM jsonb_array_elements(v_tg -> 'members') m;
        FOR v_m IN SELECT x FROM jsonb_array_elements(v_tg -> 'members') x LOOP
          v_tname := btrim(coalesce(v_m ->> 'name', ''));
          IF v_tname = '' OR v_tname = a.name THEN CONTINUE; END IF;
          IF v_tsum <= 0 THEN CONTINUE; END IF;
          v_tsh := GREATEST(0, LEAST(1, coalesce(bs_num(v_m ->> 'share'), 0)));
          v_tmg := floor(v_cg * v_tsh / v_tsum)::bigint;
          v_tmw := floor(v_cw * v_tsh / v_tsum)::int;
          IF v_tmg <= 0 AND v_tmw <= 0 THEN CONTINUE; END IF;
          IF NOT EXISTS (SELECT 1 FROM bs_teams x WHERE x.leader = a.name AND x.members @> jsonb_build_array(jsonb_build_object('name', v_tname))) THEN CONTINUE; END IF;
          v_tmsg := left('船队驻守 ' || v_kk || ' 分账：过路船 ' || v_cred || ' 艘 · +' || v_tmg || ' 金 / 通缉 +' || v_tmw || '（队长 ' || a.name || '）', 140);
          UPDATE bs_accounts t SET
            snap = bs_logadd(jsonb_set(jsonb_set(t.snap,
                     '{gold}', to_jsonb(LEAST(999999999, GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint) + v_tmg)), true),
                     '{bounty}', to_jsonb(LEAST(999999999, GREATEST(0, round(bs_num(t.snap->>'bounty'))::bigint) + v_tmw)), true),
                   v_tmsg, 'g'),
            gold = LEAST(999999999, GREATEST(0, round(bs_num(t.snap->>'gold'))::bigint) + v_tmg),
            bounty = LEAST(999999999, GREATEST(0, round(bs_num(t.snap->>'bounty'))::bigint) + v_tmw),
            rev = t.rev + 1, updated_at = now()
           WHERE t.name = v_tname AND t.snap IS NOT NULL;
          IF FOUND THEN
            v_selfg := GREATEST(0, v_selfg - v_tmg);
            v_selfw := GREATEST(0, v_selfw - v_tmw);
            INSERT INTO bs_events (to_name, kind, from_name, payload)
             VALUES (v_tname, 'team_garr', a.name, jsonb_build_object('port', v_kk, 'gold', v_tmg, 'wanted', v_tmw, 'ships', v_cred));
          END IF;
        END LOOP;
      END IF;
    END IF;
    v_gold := LEAST(999999999, v_gold + v_selfg);
    v_bounty := LEAST(999999999, v_bounty + v_selfw);
    v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(v_gold));
    v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(v_bounty));
    IF v_hasg AND jsonb_typeof(v_snap->'garrison') = 'object' THEN
      v_snap := jsonb_set(v_snap, '{garrison,tolls}', to_jsonb(coalesce((v_snap->'garrison'->>'tolls')::int, 0) + v_cred));
      v_snap := jsonb_set(v_snap, '{garrison,tollGold}', to_jsonb(coalesce((v_snap->'garrison'->>'tollGold')::int, 0) + v_cg::int));
      v_snap := jsonb_set(v_snap, '{garrison,wanted}', to_jsonb(coalesce((v_snap->'garrison'->>'wanted')::int, 0) + v_cw));
    END IF;
  ELSE
    v_selfg := 0; v_selfw := 0;
  END IF;
  v_hasenc := NOT (v_snap->'encounter' IS NULL OR jsonb_typeof(v_snap->'encounter') = 'null');
  UPDATE bs_accounts SET
    snap = v_snap, rev = a.rev + 1, rep = v_rep, bounty = v_bounty, gold = v_gold, crew = v_crew,
    port = v_port, state_code = v_sc, power = v_power, captain_tier = v_tier, garrison_port = v_gp,
    hurt_until = v_hurt, g_key = v_newk, g_from = v_newfrom, g_done = v_newdone, g_cred_at = v_newcred,
    mkt = v_mkt, mkt_day = v_today,
    enc = CASE WHEN v_hasenc THEN a.enc ELSE NULL END, enc_id = CASE WHEN v_hasenc THEN a.enc_id ELSE NULL END,
    updated_at = now(), last_seen_at = now()
   WHERE name = a.name RETURNING rev INTO v_newrev;
  RETURN jsonb_build_object('ok', true, 'rev', v_newrev,
    'gc', jsonb_build_object('cycles', v_cred, 'gold', v_cg, 'wanted', v_cw,
      'selfGold', v_selfg, 'selfWanted', v_selfw, 'team', v_team),
    'gd', v_newdone, 'gk', v_newk, 'mkt', v_mkt, 'day', v_day);
END $function$;

GRANT EXECUTE ON FUNCTION public.bs_save(text, jsonb, bigint, jsonb) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_team_poll(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
 a bs_accounts%ROWTYPE; t bs_teams%ROWTYPE; v_members jsonb := '[]'::jsonb; v_inv jsonb := '[]'::jsonb;
 v_m jsonb; v_acc bs_accounts%ROWTYPE; v_self jsonb := NULL; v_lead bs_accounts%ROWTYPE; v_gtime bigint;
 v_now_ms bigint := (extract(epoch from now()) * 1000)::bigint;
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
  RETURN jsonb_build_object('ok', true, 'team', NULL, 'invites', v_inv, 'rev', a.rev);
 END IF;
 /* V89：整队驻守状态若与队长当前驻守不符（撤守/被夺港/入狱/换港），自动清掉，队友立即解锁；
    登记后 15 秒宽限期，等队长客户端把驻守快照 push 上来（避免刚发起就被队友轮询误清）。 */
 IF jsonb_typeof(t.state -> 'garrison') = 'object' THEN
  v_gtime := CASE WHEN coalesce(t.state -> 'garrison' ->> 'at', '') ~ '^[0-9]+$' THEN (t.state -> 'garrison' ->> 'at')::bigint ELSE 0 END;
  SELECT * INTO v_lead FROM bs_accounts WHERE name = t.leader;
  IF (v_gtime <= 0 OR v_now_ms - v_gtime > 15000) AND (
     NOT FOUND OR v_lead.state_code <> 'port'
     OR v_lead.garrison_port IS DISTINCT FROM (t.state -> 'garrison' ->> 'port')
     OR coalesce(v_lead.snap -> 'garrison' ->> 'port', '') <> (t.state -> 'garrison' ->> 'port')
     OR coalesce(NULLIF(regexp_replace(coalesce(v_lead.snap -> 'garrison' ->> 'gid', '0'), '[^0-9]', '', 'g'), ''), '0')
        <> coalesce(NULLIF(regexp_replace(coalesce(t.state -> 'garrison' ->> 'gid', '0'), '[^0-9]', '', 'g'), ''), '0')) THEN
   t.state := coalesce(t.state, '{}'::jsonb) - 'garrison';
   t.seq := t.seq + 1;
   UPDATE bs_teams SET state = t.state, seq = t.seq, updated_at = now() WHERE id = t.id;
  END IF;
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
  'rev', a.rev,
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
 v_garr jsonb; v_port text; v_gid text; v_mem jsonb; v_ssum double precision; v_share double precision; v_oth double precision; v_memf jsonb;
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
  IF jsonb_typeof(t.state -> 'garrison') = 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：等队长撤守后再入队'); END IF;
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

 v_garr := CASE WHEN jsonb_typeof(t.state -> 'garrison') = 'object' THEN t.state -> 'garrison' ELSE NULL END;

 /* V89：整队驻守（云端队伍）——队长拍板，全员同港；份额由服务端归一化后存入 state.garrison，
    bs_save 结算 NPC 过路船时按此份额把金币/通缉写回各真人队友账号。 */
 IF v_act = 'garr_start' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能决定整队驻守'); END IF;
  IF t.status <> 'port' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能驻守'); END IF;
  IF a.state_code <> 'port' OR a.port IS NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '只有在港才能驻守'); END IF;
  v_port := btrim(coalesce(d ->> 'port', ''));
  IF v_port NOT IN ('黑帆港', '渔村港', '皇家港', '东方商港') OR v_port <> a.port THEN
   RETURN jsonb_build_object('ok', false, 'msg', '只能在当前所在港驻守');
  END IF;
  IF jsonb_array_length(t.members) < 2 THEN RETURN jsonb_build_object('ok', false, 'msg', '队伍只有 1 船：直接单人驻守即可'); END IF;
  v_gid := regexp_replace(coalesce(d ->> 'gid', '1'), '[^0-9]', '', 'g');
  IF v_gid = '' THEN v_gid := '1'; END IF;
  v_mem := '[]'::jsonb; v_ssum := 0;
  FOR v_m IN SELECT x FROM jsonb_array_elements(t.members) x LOOP
   v_name := btrim(coalesce(v_m ->> 'name', ''));
   IF v_name = '' THEN CONTINUE; END IF;
   IF v_name <> a.name THEN
    SELECT * INTO v_tgt FROM bs_accounts WHERE name = v_name;
    IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'msg', v_name || ' 的账号不存在'); END IF;
    IF v_tgt.state_code <> 'port' OR v_tgt.port IS DISTINCT FROM v_port THEN
     RETURN jsonb_build_object('ok', false, 'msg', v_name || ' 不在 ' || v_port || '，全员到港才能整队驻守');
    END IF;
   END IF;
   v_share := NULL;
   IF jsonb_typeof(d -> 'shares') = 'array' THEN
    SELECT GREATEST(0, LEAST(1, coalesce(bs_num(x2 ->> 'share'), 0))) INTO v_share
      FROM jsonb_array_elements(d -> 'shares') x2 WHERE coalesce(x2 ->> 'name', '') = v_name LIMIT 1;
   END IF;
   IF v_share IS NULL OR v_share <= 0 THEN v_share := 1; END IF;
   v_mem := v_mem || jsonb_build_array(jsonb_build_object('name', v_name, 'share', v_share));
   v_ssum := v_ssum + v_share;
  END LOOP;
  IF v_ssum <= 0 OR jsonb_array_length(v_mem) < 2 THEN RETURN jsonb_build_object('ok', false, 'msg', '队伍人数不足或份额无效'); END IF;
  v_memf := '[]'::jsonb; v_oth := 0;
  FOR v_m IN SELECT x FROM jsonb_array_elements(v_mem) x LOOP
   v_name := v_m ->> 'name';
   IF v_name = a.name THEN CONTINUE; END IF;
   v_share := round((coalesce(bs_num(v_m ->> 'share'), 1) / v_ssum)::numeric, 6)::double precision;
   v_memf := v_memf || jsonb_build_array(jsonb_build_object('name', v_name, 'share', v_share));
   v_oth := v_oth + v_share;
  END LOOP;
  v_memf := jsonb_build_array(jsonb_build_object('name', a.name, 'share', GREATEST(0, round((1 - v_oth)::numeric, 6)))) || v_memf;
  v_state := coalesce(t.state, '{}'::jsonb) || jsonb_build_object('garrison', jsonb_build_object('port', v_port, 'gid', v_gid, 'lead', a.name, 'members', v_memf, 'at', v_now_ms));
  UPDATE bs_teams SET state = v_state, seq = t.seq + 1, updated_at = now() WHERE id = t.id RETURNING seq INTO v_seq;
  RETURN jsonb_build_object('ok', true, 'seq', v_seq, 'garrison', jsonb_build_object('port', v_port, 'gid', v_gid, 'lead', a.name, 'members', v_memf));
 END IF;

 IF v_act = 'garr_end' THEN
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能撤销整队驻守'); END IF;
  UPDATE bs_teams SET state = coalesce(t.state, '{}'::jsonb) - 'garrison', seq = t.seq + 1, updated_at = now() WHERE id = t.id RETURNING seq INTO v_seq;
  RETURN jsonb_build_object('ok', true, 'seq', v_seq);
 END IF;

 IF v_act = 'invite' THEN
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先撤销驻守再邀请'); END IF;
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
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：无需准备，等队长撤守'); END IF;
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
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先撤销驻守再选点'); END IF;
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
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先撤销驻守再请离'); END IF;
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
  IF v_garr IS NOT NULL THEN
   SELECT * INTO v_leader FROM bs_accounts WHERE name = t.leader;
   IF FOUND AND coalesce(v_leader.last_seen_at, 'epoch'::timestamptz) > now() - interval '2 minutes' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先等队长撤销驻守（队长离线超 2 分钟可单独退出）');
   END IF;
   UPDATE bs_teams SET members = coalesce((SELECT jsonb_agg(x) FROM jsonb_array_elements(t.members) x WHERE x ->> 'name' <> a.name), '[]'::jsonb),
     state = jsonb_set(coalesce(t.state, '{}'::jsonb), '{garrison,members}',
       coalesce((SELECT jsonb_agg(y) FROM jsonb_array_elements(coalesce(t.state -> 'garrison' -> 'members', '[]'::jsonb)) y WHERE coalesce(y ->> 'name', '') <> a.name), '[]'::jsonb), true),
     seq = t.seq + 1, updated_at = now() WHERE id = t.id;
   RETURN jsonb_build_object('ok', true);
  END IF;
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
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先撤销驻守再解散'); END IF;
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能解散队伍'); END IF;
  IF t.status = 'sailing' THEN RETURN jsonb_build_object('ok', false, 'msg', '航行中不能解散（到港后再解散）'); END IF;
  DELETE FROM bs_teams WHERE id = t.id;
  RETURN jsonb_build_object('ok', true);
 END IF;

 IF v_act = 'depart' THEN
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先撤销驻守再出发'); END IF;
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
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：暂不同步航程状态'); END IF;
  IF t.leader <> a.name THEN RETURN jsonb_build_object('ok', false, 'msg', '只有队长能同步船队状态'); END IF;
  IF jsonb_typeof(d -> 'state') <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '状态格式无效'); END IF;
  IF octet_length((d -> 'state')::text) > 60000 THEN RETURN jsonb_build_object('ok', false, 'msg', '船队状态过大'); END IF;
  /* V88：port 也允许同步（大厅状态持久化） */
  v_dest := NULLIF(btrim(coalesce(d -> 'state' -> 'lobby' ->> 'dest', '')), '');
  UPDATE bs_teams SET state = d -> 'state', dest = coalesce(v_dest, dest), seq = t.seq + 1, updated_at = now() WHERE id = t.id RETURNING seq INTO v_seq;
  RETURN jsonb_build_object('ok', true, 'seq', v_seq);
 END IF;

 IF v_act = 'settle' THEN
  IF v_garr IS NOT NULL THEN RETURN jsonb_build_object('ok', false, 'msg', '船队驻守中：先撤销驻守'); END IF;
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
