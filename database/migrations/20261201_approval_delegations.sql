-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Delegasi Persetujuan (Approval Delegation)
-- Tanggal    : 2026-12-01
-- Target DB  : Supabase PostgreSQL (qfnlnaaamgbdfpapalvc)
-- Catatan    : Menyimpan & mengevaluasi konfigurasi approvalDelegations pada
--              public.rh_app_rules serta menyediakan fungsi helper SQL agar
--              RPC approval (Presensi, Time Off, Reimbursement) dapat memvalidasi
--              delegasi aktif dari Direktur / Atasan kepada penerima delegasi.
-- ============================================================================

BEGIN;

-- 1. Helper SQL untuk menyelesaikan daftar NIK pemberi delegasi aktif
--    untuk seorang aktor (p_actor_nik) pada tanggal hari ini (WIB).
CREATE OR REPLACE FUNCTION public.rh_delegators_for_actor(
  p_actor_nik text,
  p_today date DEFAULT (timezone('Asia/Jakarta', now()))::date
)
RETURNS text[]
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_rules jsonb;
  v_list jsonb;
  v_actor text := upper(btrim(coalesce(p_actor_nik, '')));
  v_today date := coalesce(p_today, (timezone('Asia/Jakarta', now()))::date);
  v_item jsonb;
  v_delegator text;
  v_delegate text;
  v_start text;
  v_end text;
  v_out text[] := '{}'::text[];
BEGIN
  IF v_actor = '' THEN
    RETURN v_out;
  END IF;

  SELECT r.rules INTO v_rules
  FROM public.rh_app_rules r
  WHERE r.id = 'default';

  v_list := coalesce(v_rules->'approvalDelegations', '[]'::jsonb);
  IF jsonb_typeof(v_list) <> 'array' THEN
    RETURN v_out;
  END IF;

  FOR v_item IN SELECT elem FROM jsonb_array_elements(v_list) AS elem
  LOOP
    CONTINUE WHEN jsonb_typeof(v_item) <> 'object';
    CONTINUE WHEN coalesce((v_item->>'active')::boolean, true) = false;

    v_delegator := upper(btrim(coalesce(v_item->>'delegatorNik', v_item->>'delegator_nik', '')));
    v_delegate := upper(btrim(coalesce(v_item->>'delegateNik', v_item->>'delegate_nik', '')));
    CONTINUE WHEN v_delegator = '' OR v_delegate = '' OR v_delegator = v_delegate;
    CONTINUE WHEN v_delegate <> v_actor;

    v_start := btrim(coalesce(v_item->>'startDate', v_item->>'start_date', ''));
    v_end := btrim(coalesce(v_item->>'endDate', v_item->>'end_date', ''));
    IF v_start ~ '^\d{4}-\d{2}-\d{2}$' AND v_today < v_start::date THEN
      CONTINUE;
    END IF;
    IF v_end ~ '^\d{4}-\d{2}-\d{2}$' AND v_today > v_end::date THEN
      CONTINUE;
    END IF;

    IF NOT (v_delegator = ANY(v_out)) THEN
      v_out := array_append(v_out, v_delegator);
    END IF;
  END LOOP;

  RETURN v_out;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_delegators_for_actor(text, date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_delegators_for_actor(text, date) TO anon, authenticated, service_role;

-- 2. Helper SQL: apakah aktor menerima delegasi aktif dari seorang SUPERADMIN.
CREATE OR REPLACE FUNCTION public.rh_actor_has_superadmin_delegation(
  p_actor_nik text,
  p_today date DEFAULT (timezone('Asia/Jakarta', now()))::date
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_delegators text[];
BEGIN
  v_delegators := public.rh_delegators_for_actor(p_actor_nik, p_today);
  IF coalesce(array_length(v_delegators, 1), 0) = 0 THEN
    RETURN false;
  END IF;

  RETURN EXISTS (
    SELECT 1
    FROM public.karyawan k
    WHERE upper(btrim(coalesce(k.employee_id, ''))) = ANY(v_delegators)
      AND upper(btrim(coalesce(k.role, ''))) = 'SUPERADMIN'
      AND upper(btrim(coalesce(k.status_akun, 'AKTIF'))) = 'AKTIF'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_actor_has_superadmin_delegation(text, date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_actor_has_superadmin_delegation(text, date) TO anon, authenticated, service_role;

-- 3. Perbarui default payload hr_get_app_rules agar menyertakan kunci approvalDelegations.
CREATE OR REPLACE FUNCTION public.hr_get_app_rules(
  p_token text,
  p_nik text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.rh_app_rules%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);

  SELECT * INTO v_row
  FROM public.rh_app_rules
  WHERE id = 'default';

  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'ok', true,
      'configured', false,
      'updatedAt', null,
      'updatedBy', '',
      'rules', jsonb_build_object(
        'version', 1,
        'updatedAt', null,
        'updatedBy', '',
        'areas', '{}'::jsonb,
        'employeeAreaRules', '{}'::jsonb,
        'employeeSecondaryOffices', '{}'::jsonb,
        'approvalDelegations', '[]'::jsonb,
        'attendancePolicy', '{}'::jsonb
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'configured', true,
    'updatedAt', v_row.updated_at,
    'updatedBy', coalesce(v_row.updated_by, ''),
    'rules', coalesce(v_row.rules, '{}'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_get_app_rules(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_app_rules(text, text) TO anon, authenticated, service_role;

-- 4. Catat migrasi di public.hris_feature_migrations & muat ulang schema cache PostgREST.
INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
VALUES (
  '20261201_approval_delegations_v1',
  now(),
  'Helper SQL rh_delegators_for_actor & rh_actor_has_superadmin_delegation + skema approvalDelegations di hr_get_app_rules.'
)
ON CONFLICT (migration_key) DO UPDATE
  SET applied_at = EXCLUDED.applied_at,
      notes = EXCLUDED.notes;

COMMIT;

NOTIFY pgrst, 'reload schema';
