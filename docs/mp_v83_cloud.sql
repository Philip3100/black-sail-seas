-- V83：驻守 NPC 过路船收益由服务端按时间闸门结算（bs_save 内完成），客户端只推进周期与展示。
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS g_key text;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS g_from timestamptz;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS g_done integer NOT NULL DEFAULT 0;
ALTER TABLE public.bs_accounts ADD COLUMN IF NOT EXISTS g_cred_at timestamptz;

CREATE OR REPLACE FUNCTION public.bs_fnv1a(p_s text) RETURNS bigint
LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public' AS $$
DECLARE h bigint := 2166136261; i int; ch text;
BEGIN
  IF p_s IS NULL THEN RETURN h; END IF;
  FOR i IN 1..char_length(p_s) LOOP
    ch := substr(p_s, i, 1);
    h := (((h # (ascii(ch)::bigint)) * 16777619::bigint) & 4294967295::bigint);
  END LOOP;
  RETURN h & 4294967295::bigint;
END $$;

CREATE OR REPLACE FUNCTION public.bs_mul32(p_a bigint, p_b bigint) RETURNS bigint
LANGUAGE sql IMMUTABLE SET search_path TO 'public' AS $$
  SELECT (((((p_a & 65535) * (p_b & 4294967295)) + (((((p_a >> 16) & 65535) * (p_b & 4294967295)) & 65535) * 65536)) & 4294967295))
$$;

CREATE OR REPLACE FUNCTION public.bs_garr_cycle(p_port text, p_gid text, p_cycle int) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE SET search_path TO 'public' AS $$
DECLARE
  a bigint; t bigint; t1 bigint; t2 bigint; k int;
  r double precision[] := array[]::double precision[];
  crew_n int; cargo_v bigint; payer bigint; base bigint; cap bigint; toll int;
BEGIN
  a := bs_fnv1a('blacksail|v5|garrflow|' || p_port || '|' || p_gid || '|' || p_cycle::text);
  FOR k IN 1..3 LOOP
    a := (a + 1831565813) & 4294967295;
    t1 := (a | 1);
    t := (a # (a >> 15)) & 4294967295;
    t := bs_mul32(t, t1);
    t1 := (t # (t >> 7)) & 4294967295;
    t2 := bs_mul32(t1, (t | 61));
    t := (t # ((t + t2) & 4294967295)) & 4294967295;
    r[k] := ((t # (t >> 14)) & 4294967295)::double precision / 4294967296.0;
  END LOOP;
  crew_n := 6 + floor(r[1] * 7.0)::int;
  cargo_v := floor(120.0 + r[2] * 980.0 + 0.5)::bigint;
  payer := 150 + floor(r[3] * 700.0)::bigint;
  base := floor((crew_n::double precision * 3.0 + cargo_v::double precision * 0.06) + 0.5)::bigint;
  cap := floor(payer::double precision * 0.15)::bigint;
  IF cap > 300 THEN cap := 300; END IF;
  IF cap < 0 THEN cap := 0; END IF;
  IF base < 0 THEN base := 0; END IF;
  IF base < cap THEN toll := base::int; ELSE toll := cap::int; END IF;
  RETURN jsonb_build_object('toll', toll, 'wanted', ceil(toll::double precision / 15.0)::int, 'crew', crew_n, 'cargo', cargo_v, 'payer', payer);
END $$;

REVOKE ALL ON FUNCTION public.bs_fnv1a(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_mul32(bigint, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.bs_garr_cycle(text, text, int) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.bs_save(p_token text, p_snap jsonb, p_rev bigint, p_pub jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  a bs_accounts%ROWTYPE;
  v_snap jsonb; v_gold bigint; v_rep int; v_bounty int; v_crew int; v_port text; v_sc text;
  v_power int; v_tier int; v_gp text; v_hurt timestamptz; v_newrev bigint;
  v_req_k text; v_req_c int; v_ck text; v_hasg boolean;
  v_newk text; v_newfrom timestamptz; v_newdone int; v_newcred timestamptz;
  v_cred int := 0; v_cg bigint := 0; v_cw int := 0;
  v_allowed int; v_gap double precision; v_maxinc int; v_claim int;
  v_kk text; v_kg text; i int; cj jsonb;
BEGIN
  SELECT * INTO a FROM bs_accounts WHERE token_hash = encode(sha256(convert_to(coalesce(p_token, ''), 'UTF8')), 'hex') AND token_until > now() FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'auth', true, 'msg', '登录已过期，请重新登船'); END IF;
  IF p_snap IS NULL OR jsonb_typeof(p_snap) <> 'object' THEN RETURN jsonb_build_object('ok', false, 'msg', '存档格式无效'); END IF;
  IF octet_length(p_snap::text) > 98304 THEN RETURN jsonb_build_object('ok', false, 'msg', '存档过大，无法保存'); END IF;
  IF p_rev IS DISTINCT FROM a.rev THEN RETURN jsonb_build_object('ok', false, 'conflict', true, 'rev', a.rev, 'snap', a.snap); END IF;

  v_req_k := NULLIF(p_snap->'__gc'->>'k', '');
  v_req_c := CASE WHEN coalesce(p_snap->'__gc'->>'c', '') ~ '^[0-9]{1,9}$' THEN LEAST(100000000, (p_snap->'__gc'->>'c')::int) ELSE 0 END;
  v_snap := (p_snap - '__gc') || jsonb_build_object('friends', '[]'::jsonb, 'demoMode', false);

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

  /* v83：驻守 NPC 过路船结算。客户端只推进 g.cycles；服务端按真实流逝时间（每 300 秒 1 周期上限）与确定性种子补入金币/通缉。 */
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
    v_gold := LEAST(999999999, v_gold + v_cg);
    v_bounty := LEAST(999999999, v_bounty + v_cw);
    v_snap := jsonb_set(v_snap, '{gold}', to_jsonb(v_gold));
    v_snap := jsonb_set(v_snap, '{bounty}', to_jsonb(v_bounty));
    IF v_hasg AND jsonb_typeof(v_snap->'garrison') = 'object' THEN
      v_snap := jsonb_set(v_snap, '{garrison,tolls}', to_jsonb(coalesce((v_snap->'garrison'->>'tolls')::int, 0) + v_cred));
      v_snap := jsonb_set(v_snap, '{garrison,tollGold}', to_jsonb(coalesce((v_snap->'garrison'->>'tollGold')::int, 0) + v_cg::int));
      v_snap := jsonb_set(v_snap, '{garrison,wanted}', to_jsonb(coalesce((v_snap->'garrison'->>'wanted')::int, 0) + v_cw));
    END IF;
  END IF;

  UPDATE bs_accounts SET
    snap = v_snap, rev = a.rev + 1, rep = v_rep, bounty = v_bounty, gold = v_gold, crew = v_crew,
    port = v_port, state_code = v_sc, power = v_power, captain_tier = v_tier, garrison_port = v_gp,
    hurt_until = v_hurt, g_key = v_newk, g_from = v_newfrom, g_done = v_newdone, g_cred_at = v_newcred,
    updated_at = now(), last_seen_at = now()
   WHERE name = a.name RETURNING rev INTO v_newrev;

  RETURN jsonb_build_object('ok', true, 'rev', v_newrev,
    'gc', jsonb_build_object('cycles', v_cred, 'gold', v_cg, 'wanted', v_cw),
    'gd', v_newdone, 'gk', v_newk);
END $function$;

GRANT EXECUTE ON FUNCTION public.bs_save(text, jsonb, bigint, jsonb) TO anon, authenticated;
