-- V92：注册船长名合规过滤（公屏 UGC 防封）——注册时复用 V91 的 bs_name_check
--   规则：1–12 位中文/字母/数字/下划线（表约束不变）；至少含文字（不能纯数字/下划线）；
--   bs_name_check(p_name,12,1) 与商业街同词表（低俗辱骂/色情/赌毒暴恐/政治历史敏感/冒充官方/广告导流/网址/长数字/刷屏）。
--   注意：仅作用于 bs_register（新号）；bs_login 不拦，避免存量老号被锁在外面。
-- 依赖：mp_v82_cloud.sql（bs_register）、mp_v91_cloud.sql（bs_name_check）。

CREATE OR REPLACE FUNCTION public.bs_register(p_name text, p_hash text, p_salt text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public' AS $$
DECLARE v_name text := btrim(coalesce(p_name, '')); v_ssalt text; v_hash text; v_token text;
BEGIN
  IF v_name = '' OR v_name !~ '^([A-Za-z0-9_]|[一-鿿]){1,12}$' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '船长名限 1–12 位：中文 / 字母 / 数字 / 下划线');
  END IF;
  IF v_name !~ '[A-Za-z一-鿿]' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '船长名至少要有文字（不能只有数字或下划线）');
  END IF;
  IF bs_name_check(v_name, 12, 1) <> '' THEN
    RETURN jsonb_build_object('ok', false, 'msg', '船长名含违规用语（低俗、广告、冒充官方等），换一个');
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
