-- Migration: 20261209_backend_10wib_push_and_realtime_notifications.sql
-- Tujuan:
--   Notifikasi pengingat Approval jam 10:00 WIB berbasis Backend -> Frontend (semi-realtime + Web Push OS/PWA):
--   1. Tabel public.hris_push_subscriptions untuk menyimpan endpoint Web Push device approver.
--   2. Tabel public.hris_approval_digest_logs (dipublikasikan ke supabase_realtime) untuk idempotensi harian jam 10:00 WIB
--      sekaligus push semi-realtime ke aplikasi/PWA yang sedang terbuka.
--   3. RPC untuk membaca VAPID public key, mendaftar/menghapus push subscription, mengumpulkan antrean pending per approver
--      pada pukul 10:00 WIB (termasuk delegasi aktif), dan mencatat hasil pengiriman push.
--   4. Jadwal pg_cron harian pukul 10:00 WIB ('0 3 * * *' UTC) memanggil Edge Function approver-digest-push via pg_net.

-- ============================================================================
-- 1. Tabel Push Subscription & Log Digest Harian 10:00 WIB
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.hris_push_subscriptions (
  id uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  employee_id text NOT NULL REFERENCES public.karyawan(employee_id) ON DELETE CASCADE,
  endpoint text NOT NULL,
  p256dh text NOT NULL,
  auth text NOT NULL,
  user_agent text,
  is_active boolean NOT NULL DEFAULT true,
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hris_push_subscriptions_emp_endpoint_key UNIQUE (employee_id, endpoint)
);

CREATE INDEX IF NOT EXISTS idx_hris_push_subscriptions_emp_active
  ON public.hris_push_subscriptions (employee_id, is_active);

REVOKE ALL ON TABLE public.hris_push_subscriptions FROM anon, authenticated;
ALTER TABLE public.hris_push_subscriptions ENABLE ROW LEVEL SECURITY;

CREATE TABLE IF NOT EXISTS public.hris_approval_digest_logs (
  id uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
  digest_date date NOT NULL,
  employee_id text NOT NULL REFERENCES public.karyawan(employee_id) ON DELETE CASCADE,
  pending_total integer NOT NULL DEFAULT 0,
  absensi_count integer NOT NULL DEFAULT 0,
  cuti_count integer NOT NULL DEFAULT 0,
  reimbursement_count integer NOT NULL DEFAULT 0,
  checkpoint_count integer NOT NULL DEFAULT 0,
  title text NOT NULL,
  body text NOT NULL,
  push_attempted integer NOT NULL DEFAULT 0,
  push_succeeded integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT hris_approval_digest_logs_date_emp_key UNIQUE (digest_date, employee_id)
);

CREATE INDEX IF NOT EXISTS idx_hris_approval_digest_logs_emp_date
  ON public.hris_approval_digest_logs (employee_id, digest_date DESC);

REVOKE ALL ON TABLE public.hris_approval_digest_logs FROM anon, authenticated;
GRANT SELECT ON TABLE public.hris_approval_digest_logs TO anon, authenticated;
ALTER TABLE public.hris_approval_digest_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS hris_approval_digest_logs_realtime_select ON public.hris_approval_digest_logs;
CREATE POLICY hris_approval_digest_logs_realtime_select
  ON public.hris_approval_digest_logs
  FOR SELECT
  TO anon, authenticated
  USING (digest_date >= ((timezone('Asia/Jakarta', now()))::date - 2));

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    IF NOT EXISTS (
      SELECT 1
      FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime'
        AND schemaname = 'public'
        AND tablename = 'hris_approval_digest_logs'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.hris_approval_digest_logs;
    END IF;
  END IF;
EXCEPTION
  WHEN OTHERS THEN
    NULL;
END $$;

-- ============================================================================
-- 2. RPC Konfigurasi & Manajemen Push Subscription Client
-- ============================================================================
CREATE OR REPLACE FUNCTION public.rh_get_push_public_config(p_token text DEFAULT NULL::text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_rules jsonb := '{}'::jsonb;
  v_pub text := '';
BEGIN
  IF NULLIF(BTRIM(COALESCE(p_token, '')), '') IS NOT NULL THEN
    PERFORM public.session_karyawan(p_token);
  END IF;

  SELECT COALESCE(rules, '{}'::jsonb)
  INTO v_rules
  FROM public.rh_app_rules
  WHERE id = 'default'
  LIMIT 1;

  v_pub := NULLIF(BTRIM(COALESCE(
    v_rules->>'webPushVapidPublicKey',
    v_rules->>'web_push_vapid_public_key',
    ''
  )), '');

  IF v_pub IS NULL THEN
    SELECT NULLIF(BTRIM(COALESCE(value, '')), '')
    INTO v_pub
    FROM public.hris_settings
    WHERE key IN ('web_push_vapid_public_key', 'webPushVapidPublicKey')
    ORDER BY key
    LIMIT 1;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'vapid_public_key', v_pub,
    'configured', (v_pub IS NOT NULL)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_upsert_push_subscription(
  p_token text,
  p_endpoint text,
  p_p256dh text,
  p_auth text,
  p_user_agent text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_endpoint text := NULLIF(BTRIM(COALESCE(p_endpoint, '')), '');
  v_p256dh text := NULLIF(BTRIM(COALESCE(p_p256dh, '')), '');
  v_auth text := NULLIF(BTRIM(COALESCE(p_auth, '')), '');
  v_ua text := LEFT(NULLIF(BTRIM(COALESCE(p_user_agent, '')), ''), 300);
BEGIN
  v_emp := public.session_karyawan(p_token);

  IF v_endpoint IS NULL OR v_p256dh IS NULL OR v_auth IS NULL THEN
    RAISE EXCEPTION 'Data Push Subscription tidak lengkap.' USING ERRCODE = '22023';
  END IF;

  -- Jika endpoint yang sama sebelumnya dipakai user lain pada perangkat bersama, nonaktifkan agar tidak salah kirim.
  UPDATE public.hris_push_subscriptions
  SET is_active = false,
      updated_at = now()
  WHERE endpoint = v_endpoint
    AND employee_id <> v_emp.employee_id
    AND is_active = true;

  INSERT INTO public.hris_push_subscriptions (
    employee_id, endpoint, p256dh, auth, user_agent, is_active, last_seen_at, updated_at
  ) VALUES (
    v_emp.employee_id, v_endpoint, v_p256dh, v_auth, v_ua, true, now(), now()
  )
  ON CONFLICT (employee_id, endpoint)
  DO UPDATE SET
    p256dh = EXCLUDED.p256dh,
    auth = EXCLUDED.auth,
    user_agent = COALESCE(EXCLUDED.user_agent, public.hris_push_subscriptions.user_agent),
    is_active = true,
    last_seen_at = now(),
    updated_at = now();

  RETURN jsonb_build_object(
    'ok', true,
    'employee_id', v_emp.employee_id
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_remove_push_subscription(
  p_token text,
  p_endpoint text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_endpoint text := NULLIF(BTRIM(COALESCE(p_endpoint, '')), '');
  v_count integer := 0;
BEGIN
  v_emp := public.session_karyawan(p_token);

  UPDATE public.hris_push_subscriptions
  SET is_active = false,
      updated_at = now()
  WHERE employee_id = v_emp.employee_id
    AND is_active = true
    AND (v_endpoint IS NULL OR endpoint = v_endpoint);

  GET DIAGNOSTICS v_count = ROW_COUNT;

  RETURN jsonb_build_object(
    'ok', true,
    'deactivated', v_count
  );
END;
$function$;

-- ============================================================================
-- 3. Pengumpulan Digest Harian Approver Jam 10:00 WIB (Backend Authoritative)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.rh_collect_daily_approver_digests(
  p_digest_date date DEFAULT ((timezone('Asia/Jakarta', now()))::date),
  p_force boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_date date := COALESCE(p_digest_date, (timezone('Asia/Jakarta', now()))::date);
  v_digests jsonb := '[]'::jsonb;
  v_emp RECORD;
  v_actor text;
  v_role text;
  v_delegators text[];
  v_is_super_eff boolean;
  v_abs integer;
  v_cuti integer;
  v_reim integer;
  v_cp integer;
  v_total integer;
  v_parts text[];
  v_title text;
  v_body text;
  v_subs jsonb;
  v_inserted_id uuid;
BEGIN
  FOR v_emp IN
    SELECT k.employee_id, k.nama, upper(btrim(coalesce(k.role, ''))) AS role
    FROM public.karyawan k
    WHERE upper(btrim(coalesce(k.status_akun, ''))) = 'AKTIF'
  LOOP
    v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
    v_role := v_emp.role;
    IF v_actor = '' OR v_role NOT IN ('KARYAWAN', 'SUPERADMIN') THEN
      CONTINUE;
    END IF;

    v_delegators := public.rh_delegators_for_actor(v_actor, v_date);
    v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_date);

    -- Lewati karyawan biasa yang tidak punya bawahan, tidak punya delegasi, dan bukan superadmin efektif
    IF NOT v_is_super_eff
       AND coalesce(array_length(v_delegators, 1), 0) = 0
       AND NOT EXISTS (
         SELECT 1
         FROM public.karyawan sub
         WHERE upper(btrim(coalesce(sub.status_akun, ''))) = 'AKTIF'
           AND upper(btrim(coalesce(sub.approval_line_id, ''))) = v_actor
           AND upper(btrim(coalesce(sub.employee_id, ''))) <> v_actor
       ) THEN
      CONTINUE;
    END IF;

    -- 1. Presensi Pending
    SELECT count(*)::integer INTO v_abs
    FROM public.absensi a
    LEFT JOIN public.karyawan ak ON ak.employee_id = a.employee_id
    WHERE a.status_approval IN ('PENDING_ATASAN', 'PENDING_HR')
      AND upper(btrim(coalesce(a.employee_id, ''))) <> v_actor
      AND (
        (a.status_approval = 'PENDING_ATASAN'
          AND (
            upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = ANY(v_delegators)
          ))
        OR (a.status_approval = 'PENDING_HR' AND v_is_super_eff)
      );

    -- 2. Time Off (Cuti / Izin / Pembatalan) Pending
    SELECT count(*)::integer INTO v_cuti
    FROM public.pengajuan_cuti c
    JOIN public.karyawan ck ON ck.employee_id = c.employee_id
    WHERE upper(btrim(coalesce(c.employee_id, ''))) <> v_actor
      AND c.cancelled_at IS NULL
      AND (
        (upper(coalesce(c.cancel_status, '')) = 'PENDING_ATASAN'
          AND (
            upper(btrim(coalesce(ck.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(ck.approval_line_id, ''))) = ANY(v_delegators)
          ))
        OR (upper(coalesce(c.cancel_status, '')) = 'PENDING_HR' AND v_is_super_eff)
        OR (
          coalesce(btrim(c.cancel_status), '') = ''
          AND (
            (c.status_atasan = 'PENDING'
              AND (
                upper(btrim(coalesce(ck.approval_line_id, ''))) = v_actor
                OR upper(btrim(coalesce(ck.approval_line_id, ''))) = ANY(v_delegators)
              ))
            OR (c.status_atasan = 'DISETUJUI' AND c.status_hr = 'PENDING' AND v_is_super_eff)
          )
        )
      );

    -- 3. Reimbursement (Pengajuan & Pembatalan) Pending
    SELECT count(*)::integer INTO v_reim
    FROM public.hr_reimbursement_requests r
    JOIN public.karyawan rk ON rk.employee_id = r.employee_id
    WHERE upper(btrim(coalesce(r.employee_id, ''))) <> v_actor
      AND r.cancelled_at IS NULL
      AND upper(coalesce(r.status, '')) NOT IN ('DISETUJUI', 'APPROVED', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN', 'CANCELLED')
      AND (upper(coalesce(rk.job_code, '')) = 'HYBRID' OR upper(coalesce(rk.role, '')) = 'SUPERADMIN')
      AND (
        (
          (upper(coalesce(r.cancel_status, '')) = 'PENDING_ATASAN' OR upper(coalesce(r.status, '')) = 'PENDING_CANCEL_ATASAN')
          AND (
            upper(btrim(coalesce(rk.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(rk.approval_line_id, ''))) = ANY(v_delegators)
          )
        )
        OR (
          (upper(coalesce(r.cancel_status, '')) = 'PENDING_HR' OR upper(coalesce(r.status, '')) = 'PENDING_CANCEL_HR')
          AND v_is_super_eff
        )
        OR (
          coalesce(btrim(r.cancel_status), '') = ''
          AND (
            (r.status = 'PENDING_ATASAN'
              AND (
                upper(btrim(coalesce(rk.approval_line_id, ''))) = v_actor
                OR upper(btrim(coalesce(rk.approval_line_id, ''))) = ANY(v_delegators)
              ))
            OR (r.status = 'PENDING_HR' AND v_is_super_eff)
          )
        )
      );

    -- 4. Sales Checkpoint Pending
    SELECT count(*)::integer INTO v_cp
    FROM public.sales_checkpoints sc
    LEFT JOIN public.karyawan sk ON upper(btrim(sk.employee_id)) = upper(btrim(sc.employee_id))
    WHERE upper(btrim(coalesce(sc.employee_id, ''))) <> v_actor
      AND (
        (upper(coalesce(sc.cancel_status, '')) = 'PENDING_ATASAN'
          AND (
            upper(btrim(coalesce(sc.atasan_id, sk.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(sc.atasan_id, sk.approval_line_id, ''))) = ANY(v_delegators)
          ))
        OR (upper(coalesce(sc.cancel_status, '')) = 'PENDING_HR' AND v_is_super_eff)
        OR (
          coalesce(btrim(sc.cancel_status), '') = ''
          AND (
            (upper(coalesce(sc.status, '')) = 'PENDING_ATASAN'
              AND (
                upper(btrim(coalesce(sc.atasan_id, sk.approval_line_id, ''))) = v_actor
                OR upper(btrim(coalesce(sc.atasan_id, sk.approval_line_id, ''))) = ANY(v_delegators)
              ))
            OR (upper(coalesce(sc.status, '')) = 'PENDING_HR' AND v_is_super_eff)
          )
        )
      );

    v_total := coalesce(v_abs, 0) + coalesce(v_cuti, 0) + coalesce(v_reim, 0) + coalesce(v_cp, 0);
    IF v_total <= 0 THEN
      CONTINUE;
    END IF;

    v_parts := '{}'::text[];
    IF v_abs > 0 THEN v_parts := array_append(v_parts, v_abs || ' Presensi'); END IF;
    IF v_cuti > 0 THEN v_parts := array_append(v_parts, v_cuti || ' Time Off'); END IF;
    IF v_reim > 0 THEN v_parts := array_append(v_parts, v_reim || ' Reimbursement'); END IF;
    IF v_cp > 0 THEN v_parts := array_append(v_parts, v_cp || ' Checkpoint'); END IF;

    v_title := 'Ada ' || v_total || ' Pengajuan yang menunggu Approval Anda';
    v_body := array_to_string(v_parts, ' · ') || ' — Ketuk untuk meninjau & memproses persetujuan.';

    v_inserted_id := NULL;
    IF p_force THEN
      INSERT INTO public.hris_approval_digest_logs (
        digest_date, employee_id, pending_total,
        absensi_count, cuti_count, reimbursement_count, checkpoint_count,
        title, body
      ) VALUES (
        v_date, v_emp.employee_id, v_total,
        v_abs, v_cuti, v_reim, v_cp,
        v_title, v_body
      )
      ON CONFLICT (digest_date, employee_id)
      DO UPDATE SET
        pending_total = EXCLUDED.pending_total,
        absensi_count = EXCLUDED.absensi_count,
        cuti_count = EXCLUDED.cuti_count,
        reimbursement_count = EXCLUDED.reimbursement_count,
        checkpoint_count = EXCLUDED.checkpoint_count,
        title = EXCLUDED.title,
        body = EXCLUDED.body,
        created_at = now()
      RETURNING id INTO v_inserted_id;
    ELSE
      INSERT INTO public.hris_approval_digest_logs (
        digest_date, employee_id, pending_total,
        absensi_count, cuti_count, reimbursement_count, checkpoint_count,
        title, body
      ) VALUES (
        v_date, v_emp.employee_id, v_total,
        v_abs, v_cuti, v_reim, v_cp,
        v_title, v_body
      )
      ON CONFLICT (digest_date, employee_id) DO NOTHING
      RETURNING id INTO v_inserted_id;
    END IF;

    IF v_inserted_id IS NULL THEN
      -- Sudah terkirim hari ini dan tidak dipaksa kirim ulang
      CONTINUE;
    END IF;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', s.id,
      'endpoint', s.endpoint,
      'p256dh', s.p256dh,
      'auth', s.auth
    )), '[]'::jsonb)
    INTO v_subs
    FROM public.hris_push_subscriptions s
    WHERE upper(btrim(coalesce(s.employee_id, ''))) = v_actor
      AND s.is_active = true;

    v_digests := v_digests || jsonb_build_object(
      'log_id', v_inserted_id,
      'digest_date', v_date,
      'employee_id', v_emp.employee_id,
      'nama', v_emp.nama,
      'pending_total', v_total,
      'title', v_title,
      'body', v_body,
      'subscriptions', v_subs
    );
  END LOOP;

  RETURN jsonb_build_object(
    'ok', true,
    'digest_date', v_date,
    'count', jsonb_array_length(v_digests),
    'digests', v_digests
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_mark_digest_push_result(
  p_log_id uuid,
  p_attempted integer,
  p_succeeded integer
)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
  UPDATE public.hris_approval_digest_logs
  SET push_attempted = coalesce(p_attempted, 0),
      push_succeeded = coalesce(p_succeeded, 0)
  WHERE id = p_log_id;
$function$;

CREATE OR REPLACE FUNCTION public.rh_deactivate_push_endpoint(p_endpoint text)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
  UPDATE public.hris_push_subscriptions
  SET is_active = false,
      updated_at = now()
  WHERE endpoint = p_endpoint;
$function$;

-- Hanya service_role yang boleh memicu digest & manajemen log/endpoint internal
REVOKE ALL ON FUNCTION public.rh_collect_daily_approver_digests(date, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.rh_mark_digest_push_result(uuid, integer, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.rh_deactivate_push_endpoint(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rh_collect_daily_approver_digests(date, boolean) TO service_role;
GRANT EXECUTE ON FUNCTION public.rh_mark_digest_push_result(uuid, integer, integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.rh_deactivate_push_endpoint(text) TO service_role;

GRANT EXECUTE ON FUNCTION public.rh_get_push_public_config(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rh_upsert_push_subscription(text, text, text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rh_remove_push_subscription(text, text) TO anon, authenticated, service_role;

-- ============================================================================
-- 4. Jadwal pg_cron Pukul 10:00 WIB ('0 3 * * *' UTC) -> Edge Function via pg_net
--    Menggunakan Vault secret `digest_worker_secret` & `supabase_project_url`
--    (fallback URL proyek standar jika secret URL belum diset di Vault).
-- ============================================================================
CREATE OR REPLACE FUNCTION public.rh_trigger_10wib_digest_job()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public', 'extensions', 'vault'
AS $function$
DECLARE
  v_url text := '';
  v_secret text := '';
  v_req_id bigint;
BEGIN
  SELECT decrypted_secret INTO v_url
  FROM vault.decrypted_secrets
  WHERE name IN ('supabase_project_url', 'SUPABASE_URL')
  ORDER BY name
  LIMIT 1;

  IF NULLIF(BTRIM(COALESCE(v_url, '')), '') IS NULL THEN
    v_url := 'https://qfnlnaaamgbdfpapalvc.supabase.co';
  END IF;

  SELECT decrypted_secret INTO v_secret
  FROM vault.decrypted_secrets
  WHERE name IN ('digest_worker_secret', 'DIGEST_WORKER_SECRET')
  ORDER BY name
  LIMIT 1;

  IF NULLIF(BTRIM(COALESCE(v_secret, '')), '') IS NULL THEN
    -- Tetap jalankan pengumpulan log internal sehingga Realtime tetap menyala pada jam 10:00 WIB
    -- meskipun secret pg_net menuju Edge Function belum ditambahkan di Vault.
    RETURN public.rh_collect_daily_approver_digests((timezone('Asia/Jakarta', now()))::date, false);
  END IF;

  SELECT net.http_post(
    url := rtrim(v_url, '/') || '/functions/v1/approver-digest-push',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-digest-secret', v_secret
    ),
    body := jsonb_build_object('source', 'pg_cron_10wib', 'force', false)
  ) INTO v_req_id;

  RETURN jsonb_build_object('ok', true, 'request_id', v_req_id);
END;
$function$;

REVOKE ALL ON FUNCTION public.rh_trigger_10wib_digest_job() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rh_trigger_10wib_digest_job() TO service_role;

DO $$
DECLARE
  v_job_id bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    FOR v_job_id IN
      SELECT jobid FROM cron.job WHERE jobname = 'reholz-approver-10wib-digest'
    LOOP
      PERFORM cron.unschedule(v_job_id);
    END LOOP;

    -- 03:00 UTC = 10:00 WIB setiap hari
    PERFORM cron.schedule(
      'reholz-approver-10wib-digest',
      '0 3 * * *',
      $cron$SELECT public.rh_trigger_10wib_digest_job();$cron$
    );
  END IF;
EXCEPTION
  WHEN OTHERS THEN
    RAISE NOTICE 'Penjadwalan pg_cron belum dapat diselesaikan otomatis: %', SQLERRM;
END $$;
