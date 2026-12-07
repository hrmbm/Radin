-- Migration: 20261208_dashboard_delegation_reimbursement_incentive_fixes.sql
-- Tujuan:
--   1. Menyamakan populasi & perhitungan Tidak Hadir antara hr_attendance_today dan hr_get_dashboard_panels
--   2. Audit & perbaikan Uang Makan hari Sabtu: selain SS, SM, PM tidak mendapat uang makan pada hari Sabtu
--   3. Memperluas hr_get_reimbursement_recap untuk Rekap Reimbursement (semua status, NIK, approval_line_id, pending_stage, On/Over Budget)
--   4. Perbaikan menyeluruh Delegasi Approval di seluruh RPC antrean, pemrosesan, monitoring, dashboard, dan bootstrap
--   5. Pengecualian Insentif fleksibel per komponen (Uang Makan, Transport, Pulsa, Dinas Luar, Piket, dll.)

-- ============================================================================
-- 1. Pengecualian Insentif Fleksibel per Komponen
-- ============================================================================
ALTER TABLE public.incentive_employee_exclusions
  ADD COLUMN IF NOT EXISTS excluded_components jsonb NOT NULL DEFAULT '["ALL"]'::jsonb;

UPDATE public.incentive_employee_exclusions
SET excluded_components = '["ALL"]'::jsonb
WHERE excluded_components IS NULL
   OR jsonb_typeof(excluded_components) <> 'array'
   OR (is_excluded = true AND jsonb_array_length(excluded_components) = 0);

CREATE OR REPLACE FUNCTION public.hr_get_incentive_exclusions(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_rows jsonb;
BEGIN
  v_emp := public.hris_assert_incentive_reader(p_token);

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'employee_id', x.employee_id,
    'nama', k.nama,
    'branch', k.branch,
    'job_code', k.job_code,
    'status_akun', k.status_akun,
    'is_excluded', x.is_excluded,
    'excluded_components', CASE
      WHEN x.excluded_components IS NOT NULL
        AND jsonb_typeof(x.excluded_components) = 'array'
        AND jsonb_array_length(x.excluded_components) > 0
      THEN x.excluded_components
      ELSE '["ALL"]'::jsonb
    END,
    'reason', x.reason,
    'updated_at', x.updated_at
  ) ORDER BY k.nama, x.employee_id), '[]'::jsonb)
  INTO v_rows
  FROM public.incentive_employee_exclusions x
  JOIN public.karyawan k ON k.employee_id = x.employee_id
  WHERE x.is_excluded = true;

  RETURN jsonb_build_object('ok', true, 'exclusions', v_rows);
END;
$function$;

DROP FUNCTION IF EXISTS public.hr_set_incentive_employee_exclusion(text, text, boolean, text);

CREATE OR REPLACE FUNCTION public.hr_set_incentive_employee_exclusion(
  p_token text,
  p_employee_id text,
  p_is_excluded boolean,
  p_reason text DEFAULT NULL::text,
  p_excluded_components jsonb DEFAULT NULL::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_target public.karyawan;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_components jsonb := '[]'::jsonb;
  v_allowed text[] := ARRAY[
    'ALL', 'MEAL', 'TRANSPORT', 'PHONE', 'OUTSIDE',
    'PIKET', 'FAMILY_TRIP', 'EXTRA_TRANSPORT', 'REIMBURSEMENT'
  ];
  v_tok text;
  v_clean text[] := '{}'::text[];
  v_changed integer := 0;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Hanya Superadmin yang dapat mengubah pengecualian insentif.' USING ERRCODE = '42501';
  END IF;

  IF nullif(btrim(coalesce(p_employee_id, '')), '') IS NULL OR p_is_excluded IS NULL THEN
    RAISE EXCEPTION 'Karyawan dan status pengecualian wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF v_reason IS NOT NULL AND length(v_reason) > 300 THEN
    RAISE EXCEPTION 'Alasan pengecualian maksimal 300 karakter.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target
  FROM public.karyawan
  WHERE employee_id = btrim(p_employee_id)
  FOR UPDATE;

  IF NOT FOUND OR v_target.status_akun <> 'AKTIF' THEN
    RAISE EXCEPTION 'Karyawan aktif tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF p_is_excluded THEN
    IF p_excluded_components IS NOT NULL AND jsonb_typeof(p_excluded_components) = 'array' THEN
      FOR v_tok IN SELECT upper(btrim(elem)) FROM jsonb_array_elements_text(p_excluded_components) AS elem LOOP
        IF v_tok = ANY(v_allowed) AND NOT (v_tok = ANY(v_clean)) THEN
          v_clean := array_append(v_clean, v_tok);
        END IF;
      END LOOP;
    END IF;
    IF coalesce(array_length(v_clean, 1), 0) = 0 OR 'ALL' = ANY(v_clean) THEN
      v_components := '["ALL"]'::jsonb;
    ELSE
      v_components := to_jsonb(v_clean);
    END IF;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('public.incentive_employee_exclusions'));

  IF p_is_excluded THEN
    INSERT INTO public.incentive_employee_exclusions (
      employee_id, is_excluded, excluded_components, reason, updated_by_employee_id, created_at, updated_at
    ) VALUES (
      v_target.employee_id, true, v_components, v_reason, v_emp.employee_id, now(), now()
    )
    ON CONFLICT (employee_id) DO UPDATE SET
      is_excluded = true,
      excluded_components = EXCLUDED.excluded_components,
      reason = EXCLUDED.reason,
      updated_by_employee_id = EXCLUDED.updated_by_employee_id,
      updated_at = now();

    PERFORM public.log_activity(
      p_token, 'UPDATE', 'INSENTIF', v_target.employee_id,
      'Karyawan dikecualikan dari komponen insentif: ' || v_components::text, 'SUCCESS'
    );

    RETURN jsonb_build_object(
      'ok', true,
      'employee_id', v_target.employee_id,
      'is_excluded', true,
      'excluded_components', v_components,
      'message', CASE
        WHEN v_components ? 'ALL' THEN 'Karyawan berhasil dikecualikan dari seluruh komponen insentif.'
        ELSE 'Pengecualian komponen insentif karyawan berhasil diperbarui.'
      END
    );
  ELSE
    UPDATE public.incentive_employee_exclusions
    SET
      is_excluded = false,
      excluded_components = '[]'::jsonb,
      reason = NULL,
      updated_by_employee_id = v_emp.employee_id,
      updated_at = now()
    WHERE employee_id = v_target.employee_id;
    GET DIAGNOSTICS v_changed = ROW_COUNT;

    PERFORM public.log_activity(
      p_token, 'UPDATE', 'INSENTIF', v_target.employee_id,
      'Pengecualian insentif karyawan dipulihkan (' || v_changed || ' baris).', 'SUCCESS'
    );

    RETURN jsonb_build_object(
      'ok', true,
      'employee_id', v_target.employee_id,
      'is_excluded', false,
      'excluded_components', '[]'::jsonb,
      'message', 'Karyawan berhasil dipulihkan ke perhitungan dan rekap insentif.'
    );
  END IF;
END;
$function$;

REVOKE ALL ON FUNCTION public.hr_get_incentive_exclusions(text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_incentive_exclusions(text) TO anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.hr_set_incentive_employee_exclusion(text, text, boolean, text, jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_set_incentive_employee_exclusion(text, text, boolean, text, jsonb) TO anon, authenticated, service_role;

-- ============================================================================
-- 2. Helper Delegasi Approval (Mendukung seluruh alias & rh_app_rules)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.rh_delegators_for_actor(
  p_actor_nik text,
  p_today date DEFAULT (timezone('Asia/Jakarta'::text, now()))::date
)
RETURNS text[]
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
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
  v_active_raw text;
  v_out text[] := '{}'::text[];
BEGIN
  IF v_actor = '' THEN
    RETURN v_out;
  END IF;

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT r.rules INTO v_rules
    FROM public.rh_app_rules r
    WHERE r.id = 'default'
    LIMIT 1;
  END IF;

  IF v_rules IS NULL AND to_regclass('public.app_settings') IS NOT NULL THEN
    BEGIN
      SELECT value INTO v_rules FROM public.app_settings WHERE key = 'work_rules' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      v_rules := NULL;
    END;
  END IF;

  IF v_rules IS NULL AND to_regclass('public.hris_settings') IS NOT NULL THEN
    BEGIN
      SELECT value INTO v_rules FROM public.hris_settings WHERE key = 'work_rules' LIMIT 1;
    EXCEPTION WHEN OTHERS THEN
      v_rules := NULL;
    END;
  END IF;

  v_list := coalesce(v_rules->'approvalDelegations', '[]'::jsonb);
  IF jsonb_typeof(v_list) <> 'array' THEN
    RETURN v_out;
  END IF;

  FOR v_item IN SELECT elem FROM jsonb_array_elements(v_list) AS elem
  LOOP
    CONTINUE WHEN jsonb_typeof(v_item) <> 'object';
    v_active_raw := lower(btrim(coalesce(v_item->>'active', 'true')));
    CONTINUE WHEN v_active_raw IN ('false', '0', 'no', 'n');

    v_delegator := upper(btrim(coalesce(
      NULLIF(BTRIM(v_item->>'delegatorNik'), ''),
      NULLIF(BTRIM(v_item->>'delegator_nik'), ''),
      NULLIF(BTRIM(v_item->>'fromNik'), ''),
      NULLIF(BTRIM(v_item->>'from_nik'), ''),
      ''
    )));
    v_delegate := upper(btrim(coalesce(
      NULLIF(BTRIM(v_item->>'delegateNik'), ''),
      NULLIF(BTRIM(v_item->>'delegate_nik'), ''),
      NULLIF(BTRIM(v_item->>'toNik'), ''),
      NULLIF(BTRIM(v_item->>'to_nik'), ''),
      ''
    )));
    CONTINUE WHEN v_delegator = '' OR v_delegate = '' OR v_delegator = v_delegate;
    CONTINUE WHEN v_delegate <> v_actor;

    v_start := left(btrim(coalesce(v_item->>'startDate', v_item->>'start_date', '')), 10);
    v_end := left(btrim(coalesce(v_item->>'endDate', v_item->>'end_date', '')), 10);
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
$function$;

CREATE OR REPLACE FUNCTION public.rh_actor_has_superadmin_delegation(
  p_actor_nik text,
  p_today date DEFAULT (timezone('Asia/Jakarta'::text, now()))::date
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.rh_is_active_approver(p_employee_id text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_actor text := upper(btrim(coalesce(p_employee_id, '')));
  v_delegators text[];
BEGIN
  IF v_actor = '' THEN
    RETURN false;
  END IF;
  v_delegators := public.rh_delegators_for_actor(v_actor, (timezone('Asia/Jakarta', now()))::date);
  IF public.rh_actor_has_superadmin_delegation(v_actor, (timezone('Asia/Jakarta', now()))::date) THEN
    RETURN true;
  END IF;
  RETURN EXISTS (
    SELECT 1
    FROM public.karyawan k
    WHERE k.status_akun = 'AKTIF'
      AND (
        upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
        OR (
          coalesce(array_length(v_delegators, 1), 0) > 0
          AND upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        )
      )
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_cp_is_actor_delegate_or_mgr(p_actor text, p_target_mgr text)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_actor text := upper(btrim(coalesce(p_actor, '')));
  v_mgr text := upper(btrim(coalesce(p_target_mgr, '')));
  v_delegators text[];
BEGIN
  IF v_actor = '' OR v_mgr = '' THEN
    RETURN false;
  END IF;
  IF v_actor = v_mgr THEN
    RETURN true;
  END IF;
  v_delegators := public.rh_delegators_for_actor(v_actor, (timezone('Asia/Jakarta', now()))::date);
  RETURN v_mgr = ANY(v_delegators);
END;
$function$;

-- ============================================================================
-- 3. Helper Jadwal Kerja Harian + Konsistensi Dashboard Tidak Hadir vs Panel
-- ============================================================================
CREATE OR REPLACE FUNCTION public.rh_is_employee_scheduled_workday(
  p_employee_id text,
  p_branch text,
  p_date date
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_date date := coalesce(p_date, (timezone('Asia/Jakarta', now()))::date);
  v_branch text;
  v_day_type text;
  v_dow integer := EXTRACT(ISODOW FROM v_date)::integer;
  v_rule_workday boolean;
BEGIN
  SELECT COALESCE(
    (
      SELECT bh.branch
      FROM public.attendance_employee_branch_history bh
      WHERE upper(btrim(coalesce(bh.employee_id, ''))) = upper(btrim(coalesce(p_employee_id, '')))
        AND bh.effective_from <= v_date
        AND (bh.effective_to IS NULL OR bh.effective_to >= v_date)
      ORDER BY bh.effective_from DESC
      LIMIT 1
    ),
    NULLIF(BTRIM(coalesce(p_branch, '')), ''),
    'Pusat'
  ) INTO v_branch;

  v_day_type := public.attendance_resolved_day_type(v_date, v_branch);
  IF v_day_type IN ('SUNDAY', 'NATIONAL_HOLIDAY', 'DAY_OFF') THEN
    RETURN false;
  END IF;

  SELECT sr.is_workday
  INTO v_rule_workday
  FROM public.attendance_schedule_rules sr
  WHERE LOWER(BTRIM(sr.branch)) = LOWER(BTRIM(v_branch))
    AND sr.effective_from <= v_date
    AND (sr.effective_to IS NULL OR sr.effective_to >= v_date)
    AND (
      sr.day_of_week = v_dow
      OR (v_dow = 7 AND v_day_type = 'WORKING_DAY' AND sr.day_of_week BETWEEN 1 AND 6 AND sr.is_workday = TRUE)
    )
    AND NOT (
      v_dow = 7 AND v_day_type = 'WORKING_DAY' AND sr.day_of_week = 7 AND sr.is_workday = FALSE
    )
  ORDER BY CASE WHEN sr.day_of_week = v_dow THEN 0 ELSE 1 END,
           sr.effective_from DESC,
           sr.day_of_week
  LIMIT 1;

  IF v_rule_workday IS NOT NULL THEN
    RETURN v_rule_workday;
  END IF;

  RETURN (v_dow <> 7);
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_attendance_today(
  p_token text,
  p_date date DEFAULT NULL::date
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_today date := COALESCE(p_date, (timezone('Asia/Jakarta', now()))::date);
  v_delegators text[] := '{}'::text[];
  v_is_admin boolean := false;
  v_list json;
  v_total int := 0;
  v_hadir int := 0;
  v_tidak_hadir int := 0;
  v_cuti int := 0;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := UPPER(COALESCE(v_emp.role, ''));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_admin := v_role IN ('HR', 'ADMIN', 'SUPERADMIN')
    OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  IF NOT v_is_admin AND NOT public.rh_is_active_approver(v_emp.employee_id) THEN
    RAISE EXCEPTION 'Akses ditolak.' USING ERRCODE = '42501';
  END IF;

  WITH base_emp AS (
    SELECT
      k.employee_id,
      k.nama,
      k.branch,
      public.rh_is_employee_scheduled_workday(k.employee_id, k.branch, v_today) AS is_scheduled,
      (
        SELECT c.kode_cuti
        FROM public.pengajuan_cuti c
        WHERE c.employee_id = k.employee_id
          AND c.status_atasan = 'DISETUJUI'
          AND c.status_hr = 'DISETUJUI'
          AND c.tanggal_mulai <= v_today
          AND c.tanggal_selesai >= v_today
        ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC
        LIMIT 1
      ) AS time_off_code
    FROM public.karyawan k
    WHERE k.status_akun = 'AKTIF'
      AND (k.join_date IS NULL OR k.join_date <= v_today)
      AND (k.contract_end_date IS NULL OR k.contract_end_date >= v_today)
      AND (
        v_is_admin
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
      )
  ), att_agg AS (
    SELECT
      b.employee_id AS nik,
      b.nama,
      b.is_scheduled,
      b.time_off_code,
      min(CASE WHEN a.tipe = 'MASUK' THEN to_char(a.jam, 'HH24:MI') END) AS "jamMasuk",
      max(CASE WHEN a.tipe = 'PULANG' THEN to_char(a.jam, 'HH24:MI') END) AS "jamPulang",
      CASE
        WHEN bool_or(a.tipe = 'MASUK') AND bool_or(a.tipe = 'PULANG') THEN 'HADIR'
        WHEN bool_or(a.tipe = 'MASUK') THEN 'BELUM_PULANG'
        ELSE 'BELUM_HADIR'
      END AS status
    FROM base_emp b
    LEFT JOIN public.absensi a
      ON a.employee_id = b.employee_id
     AND a.tanggal = v_today
     AND a.status_approval IN ('VALID', 'DISETUJUI', 'PENDING_ATASAN', 'PENDING_HR')
    GROUP BY b.employee_id, b.nama, b.is_scheduled, b.time_off_code
  )
  SELECT
    COALESCE(json_agg(
      json_build_object(
        'nik', x.nik,
        'nama', x.nama,
        'jamMasuk', x."jamMasuk",
        'jamPulang', x."jamPulang",
        'status', x.status,
        'scheduled', x.is_scheduled,
        'timeOffCode', x.time_off_code
      ) ORDER BY x.nama
    ), '[]'::json),
    COUNT(*) FILTER (WHERE x.is_scheduled)::int,
    COUNT(*) FILTER (WHERE x.is_scheduled AND x.status IN ('HADIR', 'BELUM_PULANG'))::int,
    COUNT(*) FILTER (WHERE x.is_scheduled AND x.status = 'BELUM_HADIR')::int,
    COUNT(*) FILTER (WHERE x.is_scheduled AND x.status = 'BELUM_HADIR' AND x.time_off_code IS NOT NULL)::int
  INTO v_list, v_total, v_hadir, v_tidak_hadir, v_cuti
  FROM att_agg x;

  RETURN json_build_object(
    'ok', true,
    'tanggal', to_char(v_today, 'YYYY-MM-DD'),
    'total', v_total,
    'hadir', v_hadir,
    'tidak_hadir', v_tidak_hadir,
    'cuti', v_cuti,
    'list', v_list
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_get_dashboard_panels(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_delegators text[] := '{}'::text[];
  v_start date;
  v_end date;
  v_calc jsonb;
  v_row jsonb;
  v_employee_id text;
  v_area1 numeric := 0;
  v_area2 numeric := 0;
  v_area3 numeric := 0;
  v_area4 numeric := 0;
  v_arealain numeric := 0;
  v_transport numeric := 0;
  v_entertain numeric := 0;
  v_absent jsonb;
  v_cp_total bigint := 0;
  v_cp_sales_count bigint := 0;
  v_cp_recent jsonb := '[]'::jsonb;
  v_admin boolean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_admin := UPPER(COALESCE(v_emp.role,'')) IN ('HR','ADMIN','SUPERADMIN')
    OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  IF NOT v_admin AND NOT public.rh_is_active_approver(v_emp.employee_id) THEN
    RAISE EXCEPTION 'Access denied.' USING ERRCODE='42501';
  END IF;
  SELECT b.period_start, b.period_end INTO v_start, v_end FROM public.hr_reimbursement_period_bounds(v_today) b;

  IF v_admin THEN
    v_calc := public.hris_incentive_calculate(v_start, v_end, NULL);
    FOR v_row IN SELECT value FROM jsonb_array_elements(COALESCE(v_calc->'records','[]'::jsonb)) LOOP
      v_area1 := v_area1 + COALESCE(NULLIF(v_row->>'area_1_amount','')::numeric,0);
      v_area2 := v_area2 + COALESCE(NULLIF(v_row->>'area_2_amount','')::numeric,0);
      v_area3 := v_area3 + COALESCE(NULLIF(v_row->>'area_3_amount','')::numeric,0);
      v_area4 := v_area4 + COALESCE(NULLIF(v_row->>'area_4_amount','')::numeric,0);
      v_arealain := v_arealain + COALESCE(NULLIF(v_row->>'area_lain_amount','')::numeric,0);
    END LOOP;
  ELSE
    FOR v_employee_id IN
      SELECT k.employee_id
      FROM public.karyawan k
      WHERE k.status_akun='AKTIF'
        AND (
          upper(btrim(coalesce(k.approval_line_id,''))) = v_actor
          OR upper(btrim(coalesce(k.approval_line_id,''))) = ANY(v_delegators)
        )
    LOOP
      v_calc := public.hris_incentive_calculate(v_start, v_end, v_employee_id);
      FOR v_row IN SELECT value FROM jsonb_array_elements(COALESCE(v_calc->'records','[]'::jsonb)) LOOP
        v_area1 := v_area1 + COALESCE(NULLIF(v_row->>'area_1_amount','')::numeric,0);
        v_area2 := v_area2 + COALESCE(NULLIF(v_row->>'area_2_amount','')::numeric,0);
        v_area3 := v_area3 + COALESCE(NULLIF(v_row->>'area_3_amount','')::numeric,0);
        v_area4 := v_area4 + COALESCE(NULLIF(v_row->>'area_4_amount','')::numeric,0);
        v_arealain := v_arealain + COALESCE(NULLIF(v_row->>'area_lain_amount','')::numeric,0);
      END LOOP;
    END LOOP;
  END IF;

  SELECT COALESCE(SUM(r.amount) FILTER (WHERE r.category='TRANSPORT'),0),
         COALESCE(SUM(r.amount) FILTER (WHERE r.category='ENTERTAIN'),0)
    INTO v_transport, v_entertain
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON k.employee_id=r.employee_id
  WHERE r.status='DISETUJUI' AND r.period_start=v_start AND r.period_end=v_end
    AND (UPPER(COALESCE(k.job_code,''))='HYBRID' OR UPPER(COALESCE(k.role,''))='SUPERADMIN')
    AND (
      v_admin
      OR upper(btrim(coalesce(k.approval_line_id,''))) = v_actor
      OR upper(btrim(coalesce(k.approval_line_id,''))) = ANY(v_delegators)
    );

  SELECT COALESCE(jsonb_agg(jsonb_build_object('employee_id',q.employee_id,'nama',q.nama,'time_off_code',q.time_off_code)
      ORDER BY q.nama),'[]'::jsonb)
  INTO v_absent
  FROM (
    SELECT k.employee_id, k.nama,
      (SELECT c.kode_cuti FROM public.pengajuan_cuti c
       WHERE c.employee_id=k.employee_id AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
         AND c.tanggal_mulai<=v_today AND c.tanggal_selesai>=v_today
       ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC LIMIT 1) AS time_off_code
    FROM public.karyawan k
    WHERE k.status_akun='AKTIF'
      AND (k.join_date IS NULL OR k.join_date<=v_today)
      AND (k.contract_end_date IS NULL OR k.contract_end_date>=v_today)
      AND public.rh_is_employee_scheduled_workday(k.employee_id, k.branch, v_today)
      AND (
        v_admin
        OR upper(btrim(coalesce(k.approval_line_id,''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id,''))) = ANY(v_delegators)
      )
      AND NOT EXISTS (
        SELECT 1 FROM public.absensi a
        WHERE a.employee_id=k.employee_id
          AND a.tanggal=v_today
          AND a.tipe='MASUK'
          AND COALESCE(a.status_approval,'VALID') IN ('VALID','DISETUJUI','PENDING_ATASAN','PENDING_HR')
      )
  ) q;

  IF to_regclass('public.sales_checkpoints') IS NOT NULL THEN
    SELECT
      COUNT(*)::bigint,
      COUNT(DISTINCT upper(btrim(sc.employee_id)))::bigint
    INTO v_cp_total, v_cp_sales_count
    FROM public.sales_checkpoints sc
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
    WHERE sc.checkpoint_date = v_today
      AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
      AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI'
      AND (
        v_admin
        OR upper(btrim(coalesce(k.approval_line_id,''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id,''))) = ANY(v_delegators)
      );

    SELECT COALESCE(jsonb_agg(item ORDER BY cp_at DESC, seq DESC), '[]'::jsonb)
    INTO v_cp_recent
    FROM (
      SELECT
        sc.checkpoint_at AS cp_at,
        sc.daily_seq AS seq,
        jsonb_build_object(
          'id', sc.id,
          'nomor', lpad(sc.daily_seq::text, 4, '0'),
          'sequence_no', sc.daily_seq,
          'checkpoint_at', sc.checkpoint_at,
          'checkpoint_date', sc.checkpoint_date,
          'employee_id', sc.employee_id,
          'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
          'start_from', sc.start_from,
          'arrived_coord', sc.arrived_coord,
          'latitude', sc.latitude,
          'longitude', sc.longitude,
          'transport_mode', sc.transport_mode,
          'remarks', sc.remarks,
          'note', sc.note,
          'company_firm', sc.company_firm,
          'pic_client', sc.pic_client,
          'phone', sc.phone,
          'status', sc.status,
          'cancel_status', sc.cancel_status
        ) AS item
      FROM (
        SELECT
          s.*,
          ROW_NUMBER() OVER (
            PARTITION BY upper(btrim(s.employee_id)), s.checkpoint_date
            ORDER BY s.checkpoint_at ASC, s.sequence_no ASC, s.id ASC
          ) AS daily_seq
        FROM public.sales_checkpoints s
        WHERE s.checkpoint_date = v_today
          AND upper(coalesce(s.status, '')) <> 'DIBATALKAN'
          AND upper(coalesce(s.cancel_status, '')) <> 'DISETUJUI'
      ) sc
      LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
      WHERE (
        v_admin
        OR upper(btrim(coalesce(k.approval_line_id,''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id,''))) = ANY(v_delegators)
      )
      ORDER BY sc.checkpoint_at DESC, sc.daily_seq DESC
      LIMIT 6
    ) latest_cp;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'period', jsonb_build_object('start_date', v_start, 'end_date', v_end),
    'hybrid_expense', jsonb_build_object('transport', v_transport, 'entertain', v_entertain),
    'outside_incentive', jsonb_build_object('area_1', v_area1, 'area_2', v_area2, 'area_3', v_area3, 'area_4', v_area4, 'area_lain', v_arealain),
    'absent_today', v_absent,
    'sales_checkpoints_today', jsonb_build_object(
      'date', v_today,
      'total', coalesce(v_cp_total, 0),
      'sales_count', coalesce(v_cp_sales_count, 0),
      'recent', coalesce(v_cp_recent, '[]'::jsonb)
    )
  );
END;
$function$;

-- ============================================================================
-- 4. Perhitungan Insentif: Uang Makan Hari Sabtu (hanya SS, SM, PM) + Pengecualian Komponen Fleksibel
-- ============================================================================
CREATE OR REPLACE FUNCTION public.hris_incentive_calculate(
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_formula public.incentive_formula_versions%ROWTYPE;
  v_records jsonb;
  v_cfg jsonb;
  v_reimbursement_entertain_limit numeric(14,2) := 0;
  v_reimbursement_transport_limit numeric(14,2) := 0;
  v_pm_pasuruan_rate numeric := 0;
  v_family_trip_rate numeric := 360000;
  v_today_wib date := (timezone('Asia/Jakarta', now()))::date;
  v_is_period_ended boolean := false;
BEGIN
  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date
     OR (p_end_date - p_start_date) > 62 THEN
    RAISE EXCEPTION 'Rentang periode insentif tidak valid (maksimal 63 hari inklusif).' USING ERRCODE = '22023';
  END IF;
  v_is_period_ended := (v_today_wib >= p_end_date);

  SELECT * INTO v_formula
  FROM public.incentive_formula_versions
  WHERE effective_from <= p_end_date
  ORDER BY effective_from DESC, version_no DESC
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Belum ada formula yang efektif untuk periode ini. Simpan formula backend terlebih dahulu.' USING ERRCODE = 'P0002';
  END IF;
  v_cfg := v_formula.config;

  IF nullif(btrim(coalesce(v_cfg->>'extra_transport_pm_pasuruan', '')), '') IS NOT NULL THEN
    v_pm_pasuruan_rate := greatest(0, (v_cfg->>'extra_transport_pm_pasuruan')::numeric);
  ELSIF nullif(btrim(coalesce(v_cfg->'extras'->>'extra_transport', '')), '') IS NOT NULL THEN
    v_pm_pasuruan_rate := greatest(0, (v_cfg->'extras'->>'extra_transport')::numeric);
  END IF;

  IF nullif(btrim(coalesce(v_cfg->>'family_trip_amount', '')), '') IS NOT NULL THEN
    v_family_trip_rate := greatest(0, (v_cfg->>'family_trip_amount')::numeric);
  ELSIF nullif(btrim(coalesce(v_cfg->'extras'->>'family_trip', '')), '') IS NOT NULL THEN
    v_family_trip_rate := greatest(0, (v_cfg->'extras'->>'family_trip')::numeric);
  END IF;

  SELECT COALESCE(entertain_limit, 0), COALESCE(transport_limit, 0)
  INTO v_reimbursement_entertain_limit, v_reimbursement_transport_limit
  FROM public.incentive_reimbursement_limits WHERE id=1;

  WITH emp_exclusions AS (
    SELECT
      x.employee_id,
      x.is_excluded,
      CASE
        WHEN x.is_excluded IS NOT TRUE THEN '[]'::jsonb
        WHEN x.excluded_components IS NULL
          OR jsonb_typeof(x.excluded_components) <> 'array'
          OR jsonb_array_length(x.excluded_components) = 0 THEN '["ALL"]'::jsonb
        ELSE x.excluded_components
      END AS comps
    FROM public.incentive_employee_exclusions x
    WHERE x.is_excluded = true
  ), employees AS (
    SELECT
      k.employee_id, k.nama, k.branch, k.organization, k.job_position, k.job_code,
      k.bank_name, k.bank_account, k.join_date, k.contract_end_date,
      COALESCE(ex.comps, '[]'::jsonb) AS excluded_components
    FROM public.karyawan k
    LEFT JOIN emp_exclusions ex ON ex.employee_id = k.employee_id
    WHERE k.status_akun = 'AKTIF'
      AND (p_employee_id IS NULL OR k.employee_id = p_employee_id)
      AND NOT COALESCE(ex.comps ? 'ALL', false)
  ), raw_events AS (
    SELECT a.*
    FROM public.absensi a
    JOIN employees e ON e.employee_id = a.employee_id
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
  ), daily0 AS (
    SELECT
      a.employee_id,
      a.tanggal,
      min(a.jam) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_in,
      max(a.jam) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_out,
      max(a.status_approval) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_in_status,
      max(a.status_approval) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_out_status,
      bool_or(a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS valid_clock_in,
      bool_or(a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS valid_clock_out,
      bool_or(a.status_approval IN ('VALID','DISETUJUI')) AS any_final,
      bool_or(a.status_approval IN ('PENDING_ATASAN','PENDING_HR')) AS has_pending,
      bool_or(a.status_approval IN ('DITOLAK_ATASAN','DITOLAK_HR','DITOLAK')) AS has_rejected,
      bool_or(a.outside_location) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_in_outside,
      bool_or(a.outside_location) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')) AS clock_out_outside,
      public.rh_normalize_absensi_area(
        COALESCE(
          max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
          max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL)
        ),
        COALESCE(
          max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
        ),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.status_approval IN ('VALID','DISETUJUI'))
      ) AS area,
      count(DISTINCT public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location))
        FILTER (
          WHERE a.tipe IN ('MASUK','PULANG')
            AND a.status_approval IN ('VALID','DISETUJUI')
            AND a.outside_location IS TRUE
            AND public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
        ) AS area_count,
      CASE
        upper(coalesce(
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        ))
        WHEN 'P5' THEN 'PL'
        WHEN 'SDL5' THEN 'SDLL'
        WHEN 'DL5' THEN 'DLL'
        ELSE nullif(upper(coalesce(
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]'))
            FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        )), '')
      END AS attendance_marker,
      max(a.punctuality_status) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS punctuality_status,
      max(a.scheduled_check_in_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS scheduled_check_in,
      max(a.late_tolerance_minutes_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS late_tolerance_minutes,
      max(a.branch_target) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS branch_target,
      count(*) AS event_count,
      string_agg(DISTINCT a.status_approval, ', ' ORDER BY a.status_approval) AS statuses
    FROM raw_events a
    GROUP BY a.employee_id, a.tanggal
  ), period_calendar_base AS (
    SELECT e.employee_id, g.dt::date AS tanggal,
      COALESCE((
        SELECT bh.branch
        FROM public.attendance_employee_branch_history bh
        WHERE bh.employee_id=e.employee_id
          AND bh.effective_from<=g.dt::date
          AND (bh.effective_to IS NULL OR bh.effective_to>=g.dt::date)
        ORDER BY bh.effective_from DESC LIMIT 1
      ), NULLIF(BTRIM(e.branch),''), 'Pusat') AS day_branch
    FROM employees e
    CROSS JOIN LATERAL generate_series(p_start_date,p_end_date,interval '1 day') g(dt)
    WHERE (e.join_date IS NULL OR g.dt::date>=e.join_date)
      AND (e.contract_end_date IS NULL OR g.dt::date<=e.contract_end_date)
  ), resolved_day_types AS (
    SELECT
      u.tanggal,
      u.branch_key,
      public.attendance_resolved_day_type(u.tanggal, u.branch_sample) AS day_type
    FROM (
      SELECT
        b.tanggal,
        LOWER(BTRIM(b.day_branch)) AS branch_key,
        MIN(b.day_branch) AS branch_sample
      FROM period_calendar_base b
      GROUP BY b.tanggal, LOWER(BTRIM(b.day_branch))
    ) u
  ), sick_outside_days AS (
    SELECT c.employee_id::text AS employee_id, g.dt::date AS tanggal,
      NULL::time AS clock_in, NULL::time AS clock_out,
      NULL::text AS clock_in_status, NULL::text AS clock_out_status,
      FALSE AS valid_clock_in, FALSE AS valid_clock_out, FALSE AS any_final,
      FALSE AS has_pending, FALSE AS has_rejected,
      FALSE AS clock_in_outside, FALSE AS clock_out_outside,
      public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE) AS area,
      1::bigint AS area_count,
      NULL::text AS attendance_marker, NULL::text AS punctuality_status,
      NULL::time AS scheduled_check_in, NULL::integer AS late_tolerance_minutes,
      NULL::text AS branch_target,
      0::bigint AS event_count, 'APPROVED_SDR_DL'::text AS statuses,
      TRUE AS sick_outside
    FROM public.pengajuan_cuti c
    CROSS JOIN LATERAL generate_series(c.tanggal_mulai,c.tanggal_selesai,interval '1 day') g(dt)
    JOIN employees e ON e.employee_id=c.employee_id
    CROSS JOIN LATERAL (
      SELECT COALESCE((
        SELECT bh.branch
        FROM public.attendance_employee_branch_history bh
        WHERE bh.employee_id=c.employee_id
          AND bh.effective_from<=g.dt::date
          AND (bh.effective_to IS NULL OR bh.effective_to>=g.dt::date)
        ORDER BY bh.effective_from DESC LIMIT 1
      ), NULLIF(BTRIM(e.branch),''), 'Pusat') AS day_branch
    ) branch_at_day
    CROSS JOIN LATERAL (
      SELECT public.attendance_resolved_day_type(g.dt::date, branch_at_day.day_branch) AS day_type
    ) dt_resolved
    JOIN LATERAL (
      SELECT sr.is_workday
      FROM public.attendance_schedule_rules sr
      WHERE LOWER(BTRIM(sr.branch))=LOWER(BTRIM(branch_at_day.day_branch))
        AND sr.effective_from<=g.dt::date
        AND (sr.effective_to IS NULL OR sr.effective_to>=g.dt::date)
        AND (
          dt_resolved.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF')
          OR (EXTRACT(ISODOW FROM g.dt::date)::integer=7 AND dt_resolved.day_type='WORKING_DAY')
        )
        AND (
          sr.day_of_week=EXTRACT(ISODOW FROM g.dt::date)::integer
          OR (EXTRACT(ISODOW FROM g.dt::date)::integer=7 AND dt_resolved.day_type='WORKING_DAY' AND sr.day_of_week BETWEEN 1 AND 6 AND sr.is_workday=TRUE)
        )
        AND NOT (
          EXTRACT(ISODOW FROM g.dt::date)::integer=7 AND dt_resolved.day_type='WORKING_DAY' AND sr.day_of_week=7 AND sr.is_workday=FALSE
        )
      ORDER BY CASE WHEN sr.day_of_week=EXTRACT(ISODOW FROM g.dt::date)::integer THEN 0 ELSE 1 END,
               sr.effective_from DESC,sr.day_of_week
      LIMIT 1
    ) schedule_for_day ON schedule_for_day.is_workday=TRUE
    WHERE c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE
      AND public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
      AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
      AND g.dt::date BETWEEN p_start_date AND p_end_date
      AND NOT EXISTS (SELECT 1 FROM daily0 d WHERE d.employee_id=c.employee_id AND d.tanggal=g.dt::date)
  ), daily_seed AS (
    SELECT d.*,
      EXISTS (SELECT 1 FROM public.pengajuan_cuti c WHERE c.employee_id=d.employee_id
        AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
        AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
        AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal) AS sick_outside,
      COALESCE(
        (SELECT public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE)
         FROM public.pengajuan_cuti c WHERE c.employee_id=d.employee_id
           AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
           AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
           AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal
         ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC LIMIT 1),
        d.area
      ) AS effective_area
    FROM daily0 d
    UNION ALL
    SELECT sd.*, sd.area AS effective_area FROM sick_outside_days sd
  ), day0 AS (
    SELECT d.*,
      CASE WHEN d.sick_outside THEN TRUE
           WHEN d.effective_area = 'Area Sekitar' THEN FALSE
           ELSE (coalesce(d.clock_in_outside,false) OR coalesce(d.clock_out_outside,false)) END AS outside_flag,
      EXISTS (
        SELECT 1 FROM public.pengajuan_cuti c
        WHERE c.employee_id=d.employee_id
          AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
          AND c.tanggal_mulai <= d.tanggal AND c.tanggal_selesai >= d.tanggal
          AND NOT (d.sick_outside AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE)
      ) AS timeoff_conflict
    FROM daily_seed d
  ), classified AS (
    SELECT d.*,
      CASE
        WHEN d.sick_outside AND d.effective_area='Area 1' THEN 'SDR-DL1'
        WHEN d.sick_outside AND d.effective_area='Area 2' THEN 'SDR-DL2'
        WHEN d.sick_outside AND d.effective_area='Area 3' THEN 'SDR-DL3'
        WHEN d.sick_outside AND d.effective_area='Area 4' THEN 'SDR-DL4'
        WHEN d.sick_outside AND d.effective_area='Area Lain' THEN 'SDR-DLL'
        WHEN d.attendance_marker IS NOT NULL AND d.attendance_marker <> 'H' THEN d.attendance_marker
        WHEN d.effective_area = 'Area Sekitar' AND d.any_final THEN 'H'
        WHEN d.outside_flag AND d.effective_area='Area 1' THEN 'DL1'
        WHEN d.outside_flag AND d.effective_area='Area 2' THEN 'DL2'
        WHEN d.outside_flag AND d.effective_area='Area 3' THEN 'DL3'
        WHEN d.outside_flag AND d.effective_area='Area 4' THEN 'DL4'
        WHEN d.outside_flag AND d.effective_area='Area Lain' THEN 'DLL'
        WHEN d.any_final THEN 'H'
        ELSE '—'
      END AS attendance_code,
      CASE d.effective_area
        WHEN 'Area 1' THEN 'AREA 1' WHEN 'Area 2' THEN 'AREA 2'
        WHEN 'Area 3' THEN 'AREA 3' WHEN 'Area 4' THEN 'AREA 4'
        WHEN 'Area Lain' THEN 'AREA LAIN' ELSE NULL END AS area_rate_key,
      CASE
        WHEN d.punctuality_status IN ('EARLY','ON_TIME') THEN TRUE
        WHEN d.punctuality_status='LATE' THEN FALSE
        WHEN d.clock_in IS NOT NULL AND d.scheduled_check_in IS NOT NULL
          AND d.late_tolerance_minutes IS NOT NULL
          THEN d.clock_in <= (d.scheduled_check_in + make_interval(mins => d.late_tolerance_minutes))::time
        ELSE FALSE
      END AS on_time_by_snapshot
    FROM day0 d
  ), rated AS (
    SELECT c.*,
      UPPER(COALESCE(e.job_code,'')) AS emp_job_code,
      e.excluded_components,
      (UPPER(COALESCE(e.job_code,'')) IN ('HYBRID','WFA')) AS is_flexible_no_allowance,
      CASE WHEN NOT (e.excluded_components ? 'OUTSIDE') AND (
             c.sick_outside
             OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
                 AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true))
             OR (c.outside_flag AND c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL'))
           )
        THEN NULLIF(v_cfg->'outside_rates'->c.area_rate_key->>upper(coalesce(e.job_code,'')),'')::numeric
        ELSE NULL END AS outside_rate,
      (NOT c.sick_outside AND (c.attendance_marker = 'P' OR c.attendance_marker IN ('P1','P2','P3','P4','PL'))) AS is_picket,
      (NOT c.sick_outside AND c.attendance_marker IN ('SDL1','SDL2','SDL3','SDL4','SDLL')) AS is_standby,
      (c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside) AS attendance_eligible,
      (NOT (e.excluded_components ? 'TRANSPORT')
        AND c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside AND NOT c.outside_flag
        AND UPPER(COALESCE(e.job_code,'')) NOT IN ('HYBRID','WFA')
        AND coalesce(c.attendance_marker,'') NOT IN ('P1','P2','P3','P4','PL','SDL1','SDL2','SDL3','SDL4','SDLL')) AS transport_eligible,
      (NOT (e.excluded_components ? 'PHONE')
        AND c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside) AS phone_eligible,
      (NOT (e.excluded_components ? 'MEAL')
        AND c.valid_clock_in AND NOT c.timeoff_conflict AND NOT c.sick_outside AND NOT c.outside_flag
        AND UPPER(COALESCE(e.job_code,'')) NOT IN ('HYBRID','WFA')
        AND (
          NOT coalesce((v_cfg->'eligibility'->>'meal_saturday_only_field_leads')::boolean, true)
          OR EXTRACT(ISODOW FROM c.tanggal)::integer <> 6
          OR UPPER(COALESCE(e.job_code,'')) IN ('SS','SM','PM')
        )
        AND (
          NOT coalesce((v_cfg->'eligibility'->>'meal_requires_on_time')::boolean, true)
          OR c.on_time_by_snapshot
        )) AS meal_eligible,
      (NOT (e.excluded_components ? 'OUTSIDE')
        AND (c.sick_outside OR c.any_final) AND NOT c.timeoff_conflict AND (c.sick_outside OR c.area_count <= 1)
        AND (c.sick_outside OR c.outside_flag) AND c.area_rate_key IS NOT NULL
        AND (c.sick_outside OR c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL')
          OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
            AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true)))) AS outside_eligible,
      CASE
        WHEN NOT (e.excluded_components ? 'PIKET')
         AND NOT c.sick_outside AND c.clock_in IS NOT NULL AND c.clock_out IS NOT NULL AND c.clock_out > c.clock_in
         AND c.clock_in_status IN ('VALID','DISETUJUI') AND c.clock_out_status IN ('VALID','DISETUJUI')
         AND NOT c.timeoff_conflict AND c.area_count <= 1
         AND ((c.attendance_marker='P' AND (NOT coalesce(c.clock_in_outside,false) OR c.effective_area='Area Sekitar'))
           OR (c.attendance_marker IN ('P1','P2','P3','P4','PL') AND coalesce(c.clock_in_outside,false)))
        THEN CASE
          WHEN floor(extract(epoch FROM (c.clock_out-c.clock_in))/3600)::integer >= coalesce((v_cfg->>'piket_min_hours')::integer,4)
          THEN least(coalesce((v_cfg->>'piket_max_hours')::integer,8),
               floor(extract(epoch FROM (c.clock_out-c.clock_in))/3600)::integer)
          ELSE 0
        END
        ELSE 0
      END AS picket_paid_hours
    FROM classified c
    JOIN employees e ON e.employee_id=c.employee_id
  ), daily_calc AS (
    SELECT r.*, e.nama, e.branch, e.organization, e.job_position, e.job_code,
      CASE WHEN r.meal_eligible THEN
        CASE WHEN upper(coalesce(e.job_code,''))='OB' THEN coalesce((v_cfg->>'meal_ob')::numeric,0)
             ELSE coalesce((v_cfg->>'meal_other')::numeric,0) END
      ELSE 0 END AS meal_amount_day,
      CASE WHEN r.outside_eligible AND r.outside_rate IS NOT NULL THEN r.outside_rate ELSE 0 END AS outside_amount_day,
      CASE WHEN NOT (r.excluded_components ? 'PIKET') AND r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)
        THEN r.picket_paid_hours * coalesce((v_cfg->>'piket_hourly_rate')::numeric,15000) ELSE 0 END AS picket_amount_day,
      (NOT (r.excluded_components ? 'PIKET') AND r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)) AS picket_eligible,
      (UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND regexp_replace(upper(btrim(coalesce(r.branch_target,''))), '\s+', ' ', 'g') = 'PASURUAN'
        AND NOT r.outside_flag
        AND r.any_final) AS pasuruan_visit_flag,
      array_remove(ARRAY[
        CASE WHEN r.timeoff_conflict THEN 'Konflik: ada absensi pada tanggal Time Off final; hari dikecualikan.' END,
        CASE WHEN r.area_count > 1 AND NOT r.sick_outside THEN 'Konflik area: lebih dari satu Area pada tanggal yang sama; tarif area dan Piket dikecualikan.' END,
        CASE WHEN r.has_pending THEN 'Ada event absensi yang masih menunggu approval; event pending tidak dihitung.' END,
        CASE WHEN r.has_rejected THEN 'Ada event absensi yang ditolak; event tersebut tidak dihitung.' END,
        CASE WHEN r.is_flexible_no_allowance AND NOT r.outside_flag AND NOT r.sick_outside AND r.any_final
          THEN 'Job Code ' || UPPER(COALESCE(e.job_code,'')) || ': tidak menerima uang makan & transport (jam kerja fleksibel).' END,
        CASE WHEN r.valid_clock_in AND NOT r.timeoff_conflict AND NOT r.sick_outside AND NOT r.outside_flag AND NOT r.is_flexible_no_allowance
          AND coalesce((v_cfg->'eligibility'->>'meal_saturday_only_field_leads')::boolean, true)
          AND EXTRACT(ISODOW FROM r.tanggal)::integer = 6
          AND UPPER(COALESCE(e.job_code,'')) NOT IN ('SS','SM','PM')
          THEN 'Hari Sabtu (setengah hari): uang makan khusus jabatan SS, SM, PM.' END,
        CASE WHEN r.outside_flag AND NOT r.sick_outside AND r.area IS NULL THEN 'Dinas luar tanpa Area tervalidasi pada Clock In/Clock Out; tarif DL tidak dihitung.' END,
        CASE WHEN r.sick_outside AND NOT (r.excluded_components ? 'OUTSIDE') AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif SDR-DL belum aktif: periksa kombinasi Area dan Kode Jabatan pada Formula Insentif.' END,
        CASE WHEN r.outside_eligible AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif DL untuk kombinasi Area/Job Code kosong atau nol; nominal tidak dibayarkan.' END,
        CASE WHEN r.valid_clock_in AND NOT r.is_flexible_no_allowance AND r.clock_in IS NOT NULL AND r.punctuality_status IS NULL AND r.scheduled_check_in IS NULL THEN 'Uang makan tidak dihitung: snapshot jadwal masuk tidak tersedia.' END,
        CASE WHEN r.is_picket AND (r.clock_in IS NULL OR r.clock_out IS NULL) THEN 'Piket belum memiliki pasangan Clock In dan Clock Out; jam Piket belum dapat dihitung.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out <= r.clock_in THEN 'Durasi Piket tidak valid: Clock Out tidak setelah Clock In.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out > r.clock_in
          AND r.picket_paid_hours < coalesce((v_cfg->>'piket_min_hours')::integer,4) THEN 'Durasi Piket di bawah 4 jam; nominal Piket Rp0.' END,
        CASE WHEN r.is_picket AND r.clock_in_status NOT IN ('VALID','DISETUJUI') THEN 'Piket belum mendapat persetujuan final; nominal Piket tidak dihitung.' END,
        CASE WHEN nullif(btrim(e.job_code),'') IS NULL AND r.outside_flag THEN 'Job Code kosong; tarif dinas luar tidak dihitung.' END
      ], NULL) AS day_warnings
    FROM rated r JOIN employees e ON e.employee_id=r.employee_id
  ), period_calendar AS (
    SELECT b.employee_id, b.tanggal, b.day_branch,
      rdt.day_type,
      COALESCE(schedule_for_day.is_workday,FALSE)
        AND rdt.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF') AS is_workday,
      (schedule_for_day.is_workday IS NOT NULL) AS schedule_known
    FROM period_calendar_base b
    JOIN resolved_day_types rdt
      ON rdt.tanggal = b.tanggal AND rdt.branch_key = LOWER(BTRIM(b.day_branch))
    LEFT JOIN LATERAL (
      SELECT sr.is_workday
      FROM public.attendance_schedule_rules sr
      WHERE LOWER(BTRIM(sr.branch))=LOWER(BTRIM(b.day_branch))
        AND sr.effective_from<=b.tanggal
        AND (sr.effective_to IS NULL OR sr.effective_to>=b.tanggal)
        AND (
          rdt.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF')
          OR (EXTRACT(ISODOW FROM b.tanggal)::integer=7 AND rdt.day_type='WORKING_DAY')
        )
        AND (
          sr.day_of_week=EXTRACT(ISODOW FROM b.tanggal)::integer
          OR (EXTRACT(ISODOW FROM b.tanggal)::integer=7 AND rdt.day_type='WORKING_DAY' AND sr.day_of_week BETWEEN 1 AND 6 AND sr.is_workday=TRUE)
        )
        AND NOT (
          EXTRACT(ISODOW FROM b.tanggal)::integer=7 AND rdt.day_type='WORKING_DAY' AND sr.day_of_week=7 AND sr.is_workday=FALSE
        )
      ORDER BY CASE WHEN sr.day_of_week=EXTRACT(ISODOW FROM b.tanggal)::integer THEN 0 ELSE 1 END,
               sr.effective_from DESC,sr.day_of_week
      LIMIT 1
    ) schedule_for_day ON TRUE
  ), period_day_flags AS (
    SELECT pc.employee_id, pc.tanggal, pc.day_branch, pc.day_type, pc.is_workday, pc.schedule_known,
      COALESCE(att.outside_attendance,FALSE) OR COALESCE(sick.sick_outside,FALSE) AS outside_day,
      COALESCE(att.home_branch_attendance,FALSE) AS home_return_day,
      COALESCE(att.special_dayoff_marker,FALSE) AS special_dayoff_marker,
      COALESCE(sick.sick_outside,FALSE) AS sick_outside_day
    FROM period_calendar pc
    LEFT JOIN LATERAL (
      SELECT
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE
          AND public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) AS outside_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND (
            COALESCE(a.outside_location,FALSE)=FALSE
            OR public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) = 'Area Sekitar'
          )) AS home_branch_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND upper(coalesce(substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(P[1-5]?|PL|SDL[1-5]|SDLL)\]\]'),'')) ~ '^(P[1-4]|PL|P5|SDL[1-5]|SDLL)$') AS special_dayoff_marker
      FROM raw_events a
      WHERE a.employee_id=pc.employee_id AND a.tanggal=pc.tanggal
    ) att ON TRUE
    LEFT JOIN LATERAL (
      SELECT EXISTS (
        SELECT 1 FROM public.pengajuan_cuti c
        WHERE c.employee_id=pc.employee_id AND c.kode_cuti='SDR'
          AND c.dinas_luar_sakit IS TRUE
          AND public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE) IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
          AND c.status_atasan='DISETUJUI' AND c.status_hr='DISETUJUI'
          AND c.tanggal_mulai<=pc.tanggal AND c.tanggal_selesai>=pc.tanggal
      ) AS sick_outside
    ) sick ON TRUE
  ), employee_period_flags AS (
    SELECT e.employee_id,
      COUNT(*) FILTER (WHERE f.is_workday) AS scheduled_work_days,
      COUNT(*) FILTER (WHERE f.is_workday AND f.outside_day) AS outside_work_days,
      BOOL_OR(f.home_return_day) AS returned_home,
      COALESCE(jsonb_agg(jsonb_build_object(
        'date',f.tanggal,'workday',f.is_workday,
        'sick_outside',f.sick_outside_day,
        'outside_day',f.outside_day,
        'home_return',f.home_return_day,
        'standby_or_picket',f.special_dayoff_marker
      ) ORDER BY f.tanggal) FILTER (
        WHERE f.is_workday OR (NOT f.is_workday AND (f.special_dayoff_marker OR f.sick_outside_day))
      ),'[]'::jsonb) AS family_trip_dates,
      COUNT(*) FILTER (WHERE NOT f.is_workday AND (f.special_dayoff_marker OR f.sick_outside_day)) AS special_off_days,
      COUNT(*) FILTER (WHERE f.day_type NOT IN ('SUNDAY','NATIONAL_HOLIDAY','DAY_OFF') AND NOT f.schedule_known) AS schedule_unknown_days
    FROM employees e
    LEFT JOIN period_day_flags f ON f.employee_id=e.employee_id
    GROUP BY e.employee_id
  ), pm_pasuruan_daily AS (
    SELECT a.employee_id, a.tanggal
    FROM raw_events a
    JOIN employees e ON e.employee_id=a.employee_id
    WHERE UPPER(COALESCE(e.job_code,''))='PM'
      AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
      AND (
        regexp_replace(upper(btrim(coalesce(a.branch_target,''))), '\s+', ' ', 'g') = 'PASURUAN'
        OR coalesce(a.catatan,'') ~* '\bpasuruan\b'
      )
      AND a.status_approval IN ('VALID','DISETUJUI')
      AND COALESCE(public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location), '') !~* '^area\s*[1-4]'
      AND a.tipe IN ('MASUK','PULANG')
    GROUP BY a.employee_id,a.tanggal
  ), pm_pasuruan_period AS (
    SELECT e.employee_id,
      COUNT(p.tanggal)::integer AS pasuruan_days,
      COALESCE(jsonb_agg(p.tanggal ORDER BY p.tanggal) FILTER (WHERE p.tanggal IS NOT NULL),'[]'::jsonb) AS pasuruan_dates
    FROM employees e
    LEFT JOIN pm_pasuruan_daily p ON p.employee_id=e.employee_id
    GROUP BY e.employee_id
  ), reimb_by_emp AS (
    SELECT
      r.employee_id,
      COALESCE(SUM(r.amount) FILTER (WHERE r.category='ENTERTAIN'), 0) AS entertain_amount,
      COALESCE(SUM(r.amount) FILTER (WHERE r.category='TRANSPORT'), 0) AS transport_amount
    FROM public.hr_reimbursement_requests r
    JOIN employees e ON e.employee_id = r.employee_id
    WHERE upper(coalesce(e.job_code,''))='HYBRID'
      AND NOT (e.excluded_components ? 'REIMBURSEMENT')
      AND r.period_start=p_start_date AND r.period_end=p_end_date
      AND r.status='DISETUJUI'
    GROUP BY r.employee_id
  ), underpay_by_emp AS (
    SELECT u.employee_id, u.amount
    FROM public.incentive_underpayments u
    WHERE u.period_start=p_start_date AND u.period_end=p_end_date
  ), per_employee AS (
    SELECT e.employee_id, e.nama, e.branch, e.organization, e.job_position, e.job_code, e.bank_name, e.bank_account,
      e.excluded_components,
      count(*) FILTER (WHERE d.attendance_eligible) AS attendance_days,
      count(*) FILTER (WHERE d.meal_eligible) AS punctual_days,
      coalesce(sum(d.meal_amount_day),0)::numeric(18,0) AS meal_amount,
      count(*) FILTER (WHERE d.transport_eligible) AS transport_days,
      CASE WHEN e.excluded_components ? 'TRANSPORT' THEN 0
           WHEN count(*) FILTER (WHERE d.transport_eligible) >= coalesce((v_cfg->>'transport_threshold')::integer,25)
        THEN coalesce((v_cfg->>'transport_cap')::numeric,0)
        ELSE (count(*) FILTER (WHERE d.transport_eligible) * coalesce((v_cfg->>'transport_daily')::numeric,0)) END::numeric(18,0) AS transport_amount,
      count(*) FILTER (WHERE d.phone_eligible) AS phone_days,
      CASE WHEN e.excluded_components ? 'PHONE' THEN 0
           WHEN count(*) FILTER (WHERE d.phone_eligible) >= coalesce((v_cfg->>'phone_threshold')::integer,25)
        THEN coalesce((v_cfg->>'phone_cap')::numeric,0)
        ELSE (count(*) FILTER (WHERE d.phone_eligible) * coalesce((v_cfg->>'phone_daily')::numeric,0)) END::numeric(18,0) AS phone_amount,
      count(*) FILTER (WHERE d.outside_eligible) AS outside_days,
      coalesce(sum(d.outside_amount_day),0)::numeric(18,0) AS outside_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 1'),0)::numeric(18,0) AS area_1_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 2'),0)::numeric(18,0) AS area_2_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 3'),0)::numeric(18,0) AS area_3_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA 4'),0)::numeric(18,0) AS area_4_amount,
      coalesce(sum(d.outside_amount_day) FILTER (WHERE d.area_rate_key='AREA LAIN'),0)::numeric(18,0) AS area_lain_amount,
      count(*) FILTER (WHERE d.picket_eligible) AS picket_days,
      coalesce(sum(d.picket_paid_hours),0) AS picket_hours,
      coalesce(sum(d.picket_amount_day),0)::numeric(18,0) AS picket_amount,
      CASE WHEN NOT (e.excluded_components ? 'FAMILY_TRIP')
        AND v_is_period_ended
        AND v_family_trip_rate > 0
        AND COALESCE(epf.scheduled_work_days,0)>0
        AND epf.outside_work_days=epf.scheduled_work_days
        AND COALESCE(epf.schedule_unknown_days,0)=0
        AND COALESCE(epf.returned_home,FALSE)=FALSE
        THEN round(v_family_trip_rate) ELSE 0 END::numeric(18,0) AS family_trip_amount,
      CASE WHEN NOT (e.excluded_components ? 'EXTRA_TRANSPORT')
        AND UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND COALESCE(pp.pasuruan_days,0)>0
        AND v_pm_pasuruan_rate > 0
        THEN round(pp.pasuruan_days * v_pm_pasuruan_rate) ELSE 0 END::numeric(18,0) AS extra_transport_amount,
      COALESCE(epf.scheduled_work_days,0) AS family_trip_scheduled_work_days,
      COALESCE(epf.outside_work_days,0) AS family_trip_outside_work_days,
      COALESCE(epf.returned_home,FALSE) AS returned_home,
      COALESCE(epf.family_trip_dates,'[]'::jsonb) AS family_trip_dates,
      COALESCE(epf.special_off_days,0) AS family_trip_special_off_days,
      COALESCE(epf.schedule_unknown_days,0) AS family_trip_schedule_unknown_days,
      CASE WHEN e.excluded_components ? 'EXTRA_TRANSPORT' THEN 0 ELSE COALESCE(pp.pasuruan_days,0) END AS extra_transport_days,
      CASE WHEN e.excluded_components ? 'EXTRA_TRANSPORT' THEN '[]'::jsonb ELSE COALESCE(pp.pasuruan_dates,'[]'::jsonb) END AS extra_transport_dates,
      COALESCE(rb.entertain_amount, 0) AS reimbursement_entertain_amount,
      COALESCE(rb.transport_amount, 0) AS reimbursement_transport_amount,
      COALESCE(up.amount, 0) AS underpayment_amount,
      coalesce(jsonb_agg(jsonb_build_object(
        'date', d.tanggal,
        'attendance_code', d.attendance_code,
        'clock_in', d.clock_in,
        'clock_out', d.clock_out,
        'clock_in_status', d.clock_in_status,
        'clock_out_status', d.clock_out_status,
        'area', d.effective_area,
        'office_branch', d.branch_target,
        'pasuruan_visit', d.pasuruan_visit_flag,
        'extra_transport_eligible', (d.pasuruan_visit_flag AND NOT (e.excluded_components ? 'EXTRA_TRANSPORT')),
        'outside_location', d.outside_flag,
        'punctuality_status', d.punctuality_status,
        'scheduled_check_in', d.scheduled_check_in,
        'late_tolerance_minutes', d.late_tolerance_minutes,
        'meal_eligible', d.meal_eligible,
        'meal_amount', d.meal_amount_day,
        'transport_eligible', d.transport_eligible,
        'phone_eligible', d.phone_eligible,
        'outside_eligible', d.outside_eligible,
        'outside_rate_key', d.area_rate_key,
        'outside_job_code', e.job_code,
        'outside_rate', d.outside_rate,
        'outside_rate_configured', (d.outside_rate IS NOT NULL AND d.outside_rate > 0),
        'outside_amount', d.outside_amount_day,
        'picket_hours_paid', d.picket_paid_hours,
        'picket_amount', d.picket_amount_day,
        'warnings', to_jsonb(d.day_warnings)
      ) ORDER BY d.tanggal) FILTER (WHERE d.event_count > 0 OR d.sick_outside), '[]'::jsonb) AS details,
      coalesce(jsonb_agg(jsonb_build_object('date',d.tanggal,'warnings',to_jsonb(d.day_warnings)) ORDER BY d.tanggal)
        FILTER (WHERE cardinality(d.day_warnings)>0), '[]'::jsonb) AS warnings
    FROM employees e
    LEFT JOIN daily_calc d ON d.employee_id=e.employee_id
    LEFT JOIN employee_period_flags epf ON epf.employee_id=e.employee_id
    LEFT JOIN pm_pasuruan_period pp ON pp.employee_id=e.employee_id
    LEFT JOIN reimb_by_emp rb ON rb.employee_id=e.employee_id
    LEFT JOIN underpay_by_emp up ON up.employee_id=e.employee_id
    GROUP BY e.employee_id, e.nama, e.branch, e.organization, e.job_position, e.job_code,
      e.bank_name, e.bank_account, e.excluded_components, epf.scheduled_work_days, epf.outside_work_days,
      epf.returned_home, epf.family_trip_dates, epf.special_off_days, epf.schedule_unknown_days,
      pp.pasuruan_days, pp.pasuruan_dates, rb.entertain_amount, rb.transport_amount, up.amount
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'employee_id', x.employee_id,
    'nama', x.nama,
    'branch', x.branch,
    'home_branch', x.branch,
    'organization', x.organization,
    'job_position', x.job_position,
    'job_code', x.job_code,
    'bank_name', x.bank_name,
    'bank_account', x.bank_account,
    'excluded_components', x.excluded_components,
    'attendance_days', x.attendance_days,
    'punctual_days', x.punctual_days,
    'meal_days', x.punctual_days,
    'meal_amount', x.meal_amount,
    'transport_days', x.transport_days,
    'transport_amount', x.transport_amount,
    'phone_days', x.phone_days,
    'phone_amount', x.phone_amount,
    'outside_days', x.outside_days,
    'outside_amount', x.outside_amount,
    'area_1_amount', x.area_1_amount,
    'area_2_amount', x.area_2_amount,
    'area_3_amount', x.area_3_amount,
    'area_4_amount', x.area_4_amount,
    'area_lain_amount', x.area_lain_amount,
    'family_trip_amount', x.family_trip_amount,
    'family_trip_eligible', (x.family_trip_amount > 0),
    'extra_transport_amount', x.extra_transport_amount,
    'underpayment_last_month_amount', x.underpayment_amount,
    'reimbursement_entertain_amount', x.reimbursement_entertain_amount,
    'reimbursement_transport_amount', x.reimbursement_transport_amount,
    'reimbursement_over_budget_amount',
      GREATEST(0, x.reimbursement_entertain_amount - v_reimbursement_entertain_limit)
      + GREATEST(0, x.reimbursement_transport_amount - v_reimbursement_transport_limit),
    'picket_days', x.picket_days,
    'picket_hours', x.picket_hours,
    'picket_amount', x.picket_amount,
    'family_trip_scheduled_work_days', x.family_trip_scheduled_work_days,
    'family_trip_outside_work_days', x.family_trip_outside_work_days,
    'family_trip_returned_home', x.returned_home,
    'family_trip_dates', x.family_trip_dates,
    'family_trip_special_off_days', x.family_trip_special_off_days,
    'family_trip_schedule_unknown_days', x.family_trip_schedule_unknown_days,
    'extra_transport_days', x.extra_transport_days,
    'extra_transport_dates', x.extra_transport_dates,
    'extra_amount', 0,
    'total_amount',
      COALESCE(x.meal_amount,0)+COALESCE(x.transport_amount,0)+COALESCE(x.phone_amount,0)
      +COALESCE(x.outside_amount,0)+COALESCE(x.picket_amount,0)+COALESCE(x.family_trip_amount,0)
      +COALESCE(x.extra_transport_amount,0)
      +x.reimbursement_entertain_amount+x.reimbursement_transport_amount
      +x.underpayment_amount,
    'details', x.details,
    'warnings', x.warnings
  ) ORDER BY x.nama), '[]'::jsonb) INTO v_records
  FROM per_employee x;

  RETURN jsonb_build_object(
    'ok', true,
    'period', jsonb_build_object('start_date',p_start_date,'end_date',p_end_date,'timezone','Asia/Jakarta'),
    'formula', jsonb_build_object('version',v_formula.version_no,'effective_from',v_formula.effective_from,'config',v_formula.config),
    'records', v_records
  );
END;
$$;

-- ============================================================================
-- 5. Rekap Reimbursement Lengkap (Semua Status, NIK, Budget Status, Detail)
-- ============================================================================
DROP FUNCTION IF EXISTS public.hr_get_reimbursement_recap(text, date, date, text);

CREATE OR REPLACE FUNCTION public.hr_get_reimbursement_recap(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text,
  p_status text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_full boolean := false;
  v_is_approver boolean := false;
  v_status_filter text := upper(btrim(coalesce(p_status, '')));
  v_rows jsonb;
  v_entertain_limit numeric(14,2);
  v_transport_limit numeric(14,2);
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_full := v_role IN ('HR', 'ADMIN', 'SUPERADMIN')
    OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  v_is_approver := public.rh_is_active_approver(v_emp.employee_id);

  IF NOT v_is_full AND NOT v_is_approver THEN
    RAISE EXCEPTION 'Akses rekap reimbursement tidak diizinkan.' USING ERRCODE = '42501';
  END IF;

  IF p_start_date IS NULL OR p_end_date IS NULL OR p_start_date > p_end_date OR (p_end_date - p_start_date) > 400 THEN
    RAISE EXCEPTION 'Rentang reimbursement tidak valid.' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(entertain_limit, 1800000), COALESCE(transport_limit, 1200000)
  INTO v_entertain_limit, v_transport_limit
  FROM public.incentive_reimbursement_limits
  WHERE id = 1;

  WITH base_rows AS (
    SELECT
      r.*,
      k.nama,
      k.job_code,
      k.branch,
      k.approval_line_id,
      al.nama AS approval_line_name,
      ma.nama AS manager_approver_name,
      ha.nama AS hr_approver_name,
      CASE
        WHEN r.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN')
          OR upper(coalesce(r.cancel_status, '')) = 'DISETUJUI'
        THEN 0
        ELSE sum(
          CASE
            WHEN r.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR', 'DIBATALKAN')
              OR upper(coalesce(r.cancel_status, '')) = 'DISETUJUI'
            THEN 0 ELSE r.amount
          END
        ) OVER (
          PARTITION BY r.employee_id, r.category, r.period_start
          ORDER BY r.created_at, r.id
          ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )
      END AS running_active_total,
      CASE
        WHEN r.status = 'DISETUJUI'
        THEN sum(CASE WHEN r.status = 'DISETUJUI' THEN r.amount ELSE 0 END) OVER (
          PARTITION BY r.employee_id, r.category, r.period_start
          ORDER BY r.created_at, r.id
          ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        )
        ELSE 0
      END AS running_approved_total
    FROM public.hr_reimbursement_requests r
    JOIN public.karyawan k ON k.employee_id = r.employee_id
    LEFT JOIN public.karyawan al ON al.employee_id = k.approval_line_id
    LEFT JOIN public.karyawan ma ON ma.employee_id = r.manager_approval_by
    LEFT JOIN public.karyawan ha ON ha.employee_id = r.hr_approval_by
    WHERE r.request_date BETWEEN p_start_date AND p_end_date
      AND (NULLIF(BTRIM(coalesce(p_employee_id, '')), '') IS NULL OR r.employee_id = btrim(p_employee_id))
      AND (
        v_is_full
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        OR upper(btrim(coalesce(r.employee_id, ''))) = v_actor
      )
      AND (
        (v_status_filter = '' AND r.status = 'DISETUJUI' AND upper(coalesce(k.job_code, '')) = 'HYBRID')
        OR (v_status_filter = 'ALL')
        OR (v_status_filter = 'PENDING' AND r.status IN ('PENDING_ATASAN', 'PENDING_HR'))
        OR (v_status_filter = 'DISETUJUI' AND r.status = 'DISETUJUI')
        OR (v_status_filter = 'DITOLAK' AND r.status IN ('DITOLAK_ATASAN', 'DITOLAK_HR'))
        OR (v_status_filter = 'DIBATALKAN' AND (r.status = 'DIBATALKAN' OR upper(coalesce(r.cancel_status, '')) = 'DISETUJUI'))
        OR (v_status_filter NOT IN ('', 'ALL', 'PENDING', 'DISETUJUI', 'DITOLAK', 'DIBATALKAN') AND upper(coalesce(r.status, '')) = v_status_filter)
      )
  ), rows_calc AS (
    SELECT
      b.*,
      CASE
        WHEN b.category = 'ENTERTAIN' THEN coalesce(v_entertain_limit, 1800000)
        ELSE coalesce(v_transport_limit, 1200000)
      END AS category_limit
    FROM base_rows b
  ), rows_json AS (
    SELECT
      jsonb_build_object(
        'id', c.id,
        'request_id', c.id,
        'employee_id', c.employee_id,
        'nik', c.employee_id,
        'employee_name', c.nama,
        'nama', c.nama,
        'job_code', c.job_code,
        'branch', c.branch,
        'approval_line_id', c.approval_line_id,
        'approval_line_name', c.approval_line_name,
        'category', c.category,
        'request_date', c.request_date,
        'amount', c.amount,
        'note', c.note,
        'attachment_path', c.attachment_path,
        'period_start', c.period_start,
        'period_end', c.period_end,
        'within_budget_amount', CASE
          WHEN c.status = 'DISETUJUI' THEN
            GREATEST(0, c.amount - (GREATEST(0, c.running_approved_total - c.category_limit) - GREATEST(0, c.running_approved_total - c.amount - c.category_limit)))
          ELSE
            GREATEST(0, c.amount - COALESCE(c.over_budget_at_submission, 0))
        END,
        'over_budget_amount', CASE
          WHEN c.status = 'DISETUJUI' THEN
            GREATEST(0, c.running_approved_total - c.category_limit) - GREATEST(0, c.running_approved_total - c.amount - c.category_limit)
          ELSE
            LEAST(c.amount, GREATEST(0, COALESCE(c.over_budget_at_submission,
              CASE WHEN c.running_active_total > c.category_limit
                THEN GREATEST(0, c.running_active_total - c.category_limit) - GREATEST(0, c.running_active_total - c.amount - c.category_limit)
                ELSE 0 END
            )))
        END,
        'over_budget_at_submission', COALESCE(c.over_budget_at_submission, 0),
        'status', c.status,
        'pending_stage', CASE
          WHEN c.status = 'PENDING_ATASAN' THEN 'ATASAN'
          WHEN c.status = 'PENDING_HR' THEN 'HR'
          ELSE NULL
        END,
        'cancel_status', c.cancel_status,
        'cancel_reason', c.cancel_reason,
        'manager_approval_at', c.manager_approval_at,
        'manager_approval_by', c.manager_approval_by,
        'manager_approver_name', c.manager_approver_name,
        'manager_note', c.manager_note,
        'hr_approval_at', c.hr_approval_at,
        'hr_approval_by', c.hr_approval_by,
        'hr_approver_name', c.hr_approver_name,
        'hr_note', c.hr_note,
        'created_at', c.created_at
      ) AS item,
      c.request_date,
      c.created_at
    FROM rows_calc c
  )
  SELECT coalesce(jsonb_agg(item ORDER BY request_date DESC, created_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM rows_json;

  RETURN jsonb_build_object(
    'ok', true,
    'requests', v_rows,
    'limits', jsonb_build_object('entertain_limit', coalesce(v_entertain_limit, 1800000), 'transport_limit', coalesce(v_transport_limit, 1200000)),
    'period', jsonb_build_object('start_date', p_start_date, 'end_date', p_end_date)
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.hr_get_reimbursement_recap(text, date, date, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_reimbursement_recap(text, date, date, text, text) TO anon, authenticated, service_role;

-- ============================================================================
-- 6. RPC Delegasi Approval: bootstrap, absensi, cuti, reimbursement, tim, checkpoint
-- ============================================================================
CREATE OR REPLACE FUNCTION public.bootstrap(p_token text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_k karyawan;
  v_actor text;
  v_delegators text[] := '{}'::text[];
  v_has_super_del boolean := false;
  v_is_super_eff boolean := false;
  v_status json;
  v_office json;
  v_face json;
  v_has_sub boolean;
  v_sisa int;
  v_pending_abs bigint;
  v_pending_cuti bigint;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_year int := extract(year from (timezone('Asia/Jakarta', now()))::date)::int;
BEGIN
  v_k := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_k.employee_id, '')));
  v_role := UPPER(COALESCE(v_k.role, ''));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_has_super_del := public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR v_has_super_del;

  SELECT json_build_object(
    'masuk', coalesce(bool_or(tipe = 'MASUK'), false),
    'pulang', coalesce(bool_or(tipe = 'PULANG'), false),
    'jamMasuk', coalesce(max(case when tipe = 'MASUK' then to_char(jam, 'HH24:MI:SS') end), ''),
    'jamPulang', coalesce(max(case when tipe = 'PULANG' then to_char(jam, 'HH24:MI:SS') end), ''),
    'statusApproval', coalesce(max(status_approval), 'VALID')
  )
  INTO v_status
  FROM public.absensi
  WHERE employee_id = v_k.employee_id
    AND tanggal = v_today
    AND status_approval NOT IN ('DITOLAK_ATASAN', 'DITOLAK_HR');

  SELECT json_build_object(
    'branch', branch,
    'alamat', alamat,
    'latitude', latitude,
    'longitude', longitude,
    'radius', radius_m,
    'maxAccuracy', max_accuracy_m
  )
  INTO v_office
  FROM public.lokasi_kantor
  WHERE branch = v_k.branch
    AND status = 'AKTIF';

  SELECT json_build_object(
    'registered', v_k.face IS NOT NULL,
    'canRegister', (
      v_k.face IS NULL
      AND EXISTS (
        SELECT 1 FROM public.face_sessions fs
        WHERE fs.employee_id = v_k.employee_id
          AND fs.status = 'AUTHORIZED'
          AND fs.expires_at > now()
      )
    )
  )
  INTO v_face;

  v_has_sub := v_has_super_del OR EXISTS (
    SELECT 1 FROM public.karyawan b
    WHERE b.status_akun = 'AKTIF'
      AND (
        upper(btrim(coalesce(b.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(b.approval_line_id, ''))) = ANY(v_delegators)
      )
  );

  SELECT coalesce(
    (SELECT sisa FROM public.sisa_cuti
      WHERE employee_id = v_k.employee_id AND tahun = v_year AND kode_cuti = 'CT'),
    public.hris_calculate_remaining_leave(v_k.employee_id, v_year, 'CT'),
    0
  ) INTO v_sisa;

  SELECT count(*) INTO v_pending_abs
  FROM public.absensi a
  LEFT JOIN public.karyawan ak ON ak.employee_id = a.employee_id
  WHERE upper(btrim(coalesce(a.employee_id, ''))) <> v_actor
    AND (
      (a.status_approval = 'PENDING_ATASAN'
        AND v_role IN ('KARYAWAN', 'SUPERADMIN')
        AND (
          upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = v_actor
          OR upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = ANY(v_delegators)
        ))
      OR (a.status_approval = 'PENDING_HR' AND v_is_super_eff)
      OR (v_role = 'ADMIN' AND a.status_approval IN ('PENDING_ATASAN', 'PENDING_HR'))
    );

  SELECT count(*) INTO v_pending_cuti
  FROM public.pengajuan_cuti pc
  JOIN public.karyawan pemohon ON pemohon.employee_id = pc.employee_id
  WHERE upper(btrim(coalesce(pc.employee_id, ''))) <> v_actor
    AND (
      (pc.status_atasan = 'PENDING'
        AND v_role IN ('KARYAWAN', 'SUPERADMIN')
        AND (
          upper(btrim(coalesce(pemohon.approval_line_id, ''))) = v_actor
          OR upper(btrim(coalesce(pemohon.approval_line_id, ''))) = ANY(v_delegators)
        ))
      OR (pc.status_atasan = 'DISETUJUI' AND pc.status_hr = 'PENDING' AND v_is_super_eff)
      OR (v_role = 'ADMIN' AND (
        pc.status_atasan = 'PENDING'
        OR (pc.status_atasan = 'DISETUJUI' AND pc.status_hr = 'PENDING')
      ))
    );

  RETURN json_build_object(
    'profile', public.karyawan_to_profile(v_k),
    'hasSubordinates', v_has_sub,
    'hasSuperadminDelegation', v_has_super_del,
    'status', v_status,
    'office', v_office,
    'faceStatus', v_face,
    'sisaCuti', v_sisa,
    'pendingTotal', coalesce(v_pending_abs, 0) + coalesce(v_pending_cuti, 0)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pending_approvals(p_token text)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_abs json;
  v_cuti json;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := UPPER(COALESCE(v_emp.role, ''));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  SELECT COALESCE(json_agg(public.absensi_to_json(a) ORDER BY a.timestamp DESC), '[]'::json)
  INTO v_abs
  FROM public.absensi a
  LEFT JOIN public.karyawan ak ON ak.employee_id = a.employee_id
  WHERE a.status_approval IN ('PENDING_ATASAN', 'PENDING_HR')
    AND (v_role = 'ADMIN' OR upper(btrim(coalesce(a.employee_id, ''))) <> v_actor)
    AND (
      (a.status_approval = 'PENDING_ATASAN'
        AND v_role IN ('KARYAWAN', 'SUPERADMIN')
        AND (
          upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = v_actor
          OR upper(btrim(coalesce(a.atasan_id, ak.approval_line_id, ''))) = ANY(v_delegators)
        ))
      OR (a.status_approval = 'PENDING_HR' AND v_is_super_eff)
      OR (v_role = 'ADMIN' AND a.status_approval IN ('PENDING_ATASAN', 'PENDING_HR'))
    );

  SELECT COALESCE(json_agg(public.cuti_to_json(c) ORDER BY c.timestamp DESC), '[]'::json)
  INTO v_cuti
  FROM public.pengajuan_cuti c
  JOIN public.karyawan k ON k.employee_id = c.employee_id
  WHERE (v_role = 'ADMIN' OR upper(btrim(coalesce(c.employee_id, ''))) <> v_actor)
    AND (
      (c.status_atasan = 'PENDING'
        AND v_role IN ('KARYAWAN', 'SUPERADMIN')
        AND (
          upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
          OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        ))
      OR (c.status_atasan = 'DISETUJUI' AND c.status_hr = 'PENDING' AND v_is_super_eff)
      OR (v_role = 'ADMIN' AND (
        c.status_atasan = 'PENDING'
        OR (c.status_atasan = 'DISETUJUI' AND c.status_hr = 'PENDING')
      ))
    );

  RETURN json_build_object(
    'absensi', COALESCE(v_abs, '[]'::json),
    'cuti', COALESCE(v_cuti, '[]'::json),
    'total', json_array_length(COALESCE(v_abs, '[]'::json)) + json_array_length(COALESCE(v_cuti, '[]'::json))
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_approval(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_abs public.absensi;
  v_owner_mgr text := '';
  v_new_status text;
  v_action text := UPPER(BTRIM(COALESCE(p_action, '')));
  v_role text;
  v_actor text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := UPPER(COALESCE(v_emp.role, ''));
  IF v_role = 'ADMIN' THEN
    RAISE EXCEPTION 'Administrator role is view-only. Contact Superadmin for changes.' USING ERRCODE = '42501';
  END IF;
  IF v_action NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Invalid approval action.' USING ERRCODE = '22023';
  END IF;
  IF v_action = 'REJECT' AND NULLIF(BTRIM(COALESCE(p_alasan, '')), '') IS NULL THEN
    RAISE EXCEPTION 'A rejection reason is required.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_abs FROM public.absensi WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attendance record not found.' USING ERRCODE = 'P0002'; END IF;

  IF upper(btrim(coalesce(v_abs.employee_id, ''))) = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses persetujuan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  SELECT upper(btrim(coalesce(NULLIF(BTRIM(v_abs.atasan_id), ''), k.approval_line_id, '')))
  INTO v_owner_mgr
  FROM public.karyawan k
  WHERE upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(v_abs.employee_id, '')))
  LIMIT 1;
  v_owner_mgr := coalesce(v_owner_mgr, upper(btrim(coalesce(v_abs.atasan_id, ''))));

  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF v_abs.status_approval = 'PENDING_ATASAN'
     AND v_role IN ('KARYAWAN', 'SUPERADMIN')
     AND v_owner_mgr <> ''
     AND (v_owner_mgr = v_actor OR v_owner_mgr = ANY(v_delegators)) THEN
    v_new_status := CASE WHEN v_action = 'APPROVE' THEN 'PENDING_HR' ELSE 'DITOLAK_ATASAN' END;
    UPDATE public.absensi SET
      status_approval = v_new_status,
      alasan_approval = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''),
      alasan_approval_atasan = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''),
      approval_manager_at = now(),
      approval_manager_by = v_emp.employee_id,
      approval_completed_at = CASE WHEN v_new_status = 'DITOLAK_ATASAN' THEN now() ELSE NULL END,
      foto_delete_after = NULL
    WHERE id = p_id;
  ELSIF v_abs.status_approval = 'PENDING_HR'
        AND v_is_super_eff THEN
    v_new_status := CASE WHEN v_action = 'APPROVE' THEN 'DISETUJUI' ELSE 'DITOLAK_HR' END;
    UPDATE public.absensi SET
      status_approval = v_new_status,
      alasan_approval = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''),
      alasan_approval_hr = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''),
      approval_hr_at = now(),
      approval_hr_by = v_emp.employee_id,
      approval_completed_at = now(),
      foto_delete_after = CASE
        WHEN v_new_status = 'DISETUJUI' AND foto_retention_enabled = TRUE
          AND NULLIF(BTRIM(COALESCE(storage_path, '')), '') IS NOT NULL
          AND BTRIM(storage_path) !~* '^https?://'
        THEN now() + INTERVAL '24 hours' ELSE NULL END
    WHERE id = p_id;
  ELSE
    RAISE EXCEPTION 'You are not authorized to process this attendance record, or its status has changed.' USING ERRCODE = '42501';
  END IF;

  RETURN json_build_object('success', true, 'message', 'Attendance status updated successfully.', 'status', v_new_status);
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_cuti_approval(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_cuti public.pengajuan_cuti;
  v_owner public.karyawan;
  v_action text := UPPER(BTRIM(COALESCE(p_action, '')));
  v_role text;
  v_actor text;
  v_owner_mgr text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_year integer;
  v_existing integer;
  v_has_balance boolean := false;
  v_new_balance integer;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := UPPER(COALESCE(v_emp.role, ''));
  IF v_role = 'ADMIN' THEN
    RAISE EXCEPTION 'Administrator role is view-only. Contact Superadmin for changes.' USING ERRCODE = '42501';
  END IF;
  IF v_action NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Invalid approval action.' USING ERRCODE = '22023';
  END IF;
  IF v_action = 'REJECT' AND NULLIF(BTRIM(COALESCE(p_alasan, '')), '') IS NULL THEN
    RAISE EXCEPTION 'A rejection reason is required.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_cuti FROM public.pengajuan_cuti WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Time-off request not found.' USING ERRCODE = 'P0002'; END IF;
  SELECT * INTO v_owner FROM public.karyawan WHERE employee_id = v_cuti.employee_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'The employee who submitted this request could not be found.'; END IF;

  IF upper(btrim(coalesce(v_cuti.employee_id, ''))) = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses persetujuan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_owner_mgr := upper(btrim(coalesce(v_owner.approval_line_id, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF v_cuti.status_atasan = 'PENDING'
     AND v_role IN ('KARYAWAN', 'SUPERADMIN')
     AND v_owner_mgr <> ''
     AND (v_owner_mgr = v_actor OR v_owner_mgr = ANY(v_delegators)) THEN
    IF v_action = 'APPROVE' THEN
      UPDATE public.pengajuan_cuti
      SET status_atasan = 'DISETUJUI', alasan_atasan = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''), timestamp_atasan = now()
      WHERE id = p_id;
    ELSE
      UPDATE public.pengajuan_cuti
      SET status_atasan = 'DITOLAK', alasan_atasan = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''), timestamp_atasan = now()
      WHERE id = p_id;
    END IF;

  ELSIF v_cuti.status_atasan = 'DISETUJUI'
        AND v_cuti.status_hr = 'PENDING'
        AND v_is_super_eff THEN
    IF v_action = 'APPROVE' THEN
      IF v_cuti.kode_cuti = 'CT' THEN
        v_year := EXTRACT(YEAR FROM v_cuti.tanggal_mulai)::integer;
        SELECT s.sisa INTO v_existing
        FROM public.sisa_cuti s
        WHERE s.employee_id = v_cuti.employee_id AND s.tahun = v_year AND s.kode_cuti = 'CT'
        FOR UPDATE;
        v_has_balance := FOUND;
      END IF;

      UPDATE public.pengajuan_cuti
      SET status_hr = 'DISETUJUI', alasan_hr = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''), timestamp_hr = now()
      WHERE id = p_id;

      IF v_cuti.kode_cuti = 'CT' THEN
        IF v_has_balance THEN
          v_new_balance := COALESCE(v_existing, 0) - COALESCE(v_cuti.total_hari, 0);
          IF v_new_balance < 0 THEN
            RAISE EXCEPTION 'Insufficient annual time-off balance. The request was not approved.' USING ERRCODE = '22023';
          END IF;
          UPDATE public.sisa_cuti SET sisa = v_new_balance
          WHERE employee_id = v_cuti.employee_id AND tahun = v_year AND kode_cuti = 'CT';
        ELSE
          SELECT COALESCE(m.kuota_tahunan, 0) - COALESCE((
            SELECT SUM(COALESCE(c.total_hari, 0))::integer
            FROM public.pengajuan_cuti c
            WHERE c.employee_id = v_cuti.employee_id AND c.kode_cuti = 'CT'
              AND EXTRACT(YEAR FROM c.tanggal_mulai)::integer = v_year
              AND c.status_atasan = 'DISETUJUI' AND c.status_hr = 'DISETUJUI'
          ), 0)
          INTO v_new_balance
          FROM public.master_cuti m WHERE m.kode = 'CT';
          IF v_new_balance IS NULL OR v_new_balance < 0 THEN
            RAISE EXCEPTION 'Insufficient annual time-off balance. The request was not approved.' USING ERRCODE = '22023';
          END IF;
          INSERT INTO public.sisa_cuti(employee_id, tahun, kode_cuti, sisa)
          VALUES (v_cuti.employee_id, v_year, 'CT', v_new_balance)
          ON CONFLICT (employee_id, tahun, kode_cuti) DO UPDATE SET sisa = EXCLUDED.sisa;
        END IF;
      END IF;
    ELSE
      UPDATE public.pengajuan_cuti
      SET status_hr = 'DITOLAK', alasan_hr = NULLIF(BTRIM(COALESCE(p_alasan, '')), ''), timestamp_hr = now()
      WHERE id = p_id;
    END IF;
  ELSE
    RAISE EXCEPTION 'You are not authorized to process this time-off request, or its status has changed.' USING ERRCODE = '42501';
  END IF;

  RETURN json_build_object('success', true, 'message', 'Time-off status updated successfully.');
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_get_pending_reimbursement_approvals(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_rows jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  IF v_role NOT IN ('KARYAWAN', 'SUPERADMIN') AND NOT v_is_super_eff AND NOT public.rh_is_active_approver(v_emp.employee_id) THEN
    RAISE EXCEPTION 'Akun ini tidak memiliki tugas persetujuan reimbursement.' USING ERRCODE = '42501';
  END IF;

  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id', r.id, 'request_id', r.id, 'employee_id', r.employee_id, 'employee_name', coalesce(k.nama, r.employee_id),
    'job_code', k.job_code, 'branch', k.branch, 'approval_line_id', k.approval_line_id, 'approval_line_name', al.nama,
    'category', r.category, 'request_date', r.request_date, 'amount', r.amount, 'note', r.note,
    'period_start', r.period_start, 'period_end', r.period_end, 'status', r.status,
    'pending_stage', CASE WHEN r.status = 'PENDING_ATASAN' THEN 'ATASAN' ELSE 'HR' END,
    'over_budget_amount', r.over_budget_at_submission,
    'attachment_path', r.attachment_path, 'created_at', r.created_at,
    'manager_approval_at', r.manager_approval_at, 'manager_approval_by', r.manager_approval_by,
    'manager_approver_name', ma.nama, 'manager_note', r.manager_note,
    'hr_approval_at', r.hr_approval_at, 'hr_approval_by', r.hr_approval_by,
    'hr_approver_name', ha.nama, 'hr_note', r.hr_note
  ) ORDER BY r.created_at), '[]'::jsonb)
  INTO v_rows
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON k.employee_id = r.employee_id
  LEFT JOIN public.karyawan al ON al.employee_id = k.approval_line_id
  LEFT JOIN public.karyawan ma ON ma.employee_id = r.manager_approval_by
  LEFT JOIN public.karyawan ha ON ha.employee_id = r.hr_approval_by
  WHERE upper(btrim(coalesce(r.employee_id, ''))) <> v_actor
    AND (
      (r.status = 'PENDING_ATASAN'
        AND v_role IN ('KARYAWAN', 'SUPERADMIN')
        AND (
          upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
          OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        ))
      OR (r.status = 'PENDING_HR' AND v_is_super_eff)
    )
    AND (upper(coalesce(k.job_code, '')) = 'HYBRID' OR upper(coalesce(k.role, '')) = 'SUPERADMIN');

  RETURN jsonb_build_object('ok', true, 'requests', v_rows);
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_reimbursement_approval(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text DEFAULT ''::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_owner public.karyawan;
  v_row public.hr_reimbursement_requests%ROWTYPE;
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_role text;
  v_actor text;
  v_owner_mgr text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_next text;
  v_audit_action text;
  v_msg text;
  v_manager_step boolean;
  v_hr_step boolean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  IF v_role = 'ADMIN' THEN RAISE EXCEPTION 'Administrator role is view-only.' USING ERRCODE = '42501'; END IF;
  IF v_action NOT IN ('APPROVE', 'REJECT') THEN RAISE EXCEPTION 'Aksi persetujuan tidak valid.' USING ERRCODE = '22023'; END IF;
  IF v_action = 'REJECT' AND nullif(btrim(coalesce(p_alasan, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Catatan penolakan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row FROM public.hr_reimbursement_requests WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pengajuan reimbursement tidak ditemukan.' USING ERRCODE = 'P0002'; END IF;

  IF upper(btrim(coalesce(v_row.employee_id, ''))) = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses persetujuan reimbursement milik sendiri.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_owner FROM public.karyawan WHERE employee_id = v_row.employee_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Data karyawan pengaju tidak ditemukan.' USING ERRCODE = 'P0002'; END IF;

  v_owner_mgr := upper(btrim(coalesce(v_owner.approval_line_id, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  v_manager_step := (
    v_row.status = 'PENDING_ATASAN'
    AND v_role IN ('KARYAWAN', 'SUPERADMIN')
    AND v_owner_mgr <> ''
    AND (v_owner_mgr = v_actor OR v_owner_mgr = ANY(v_delegators))
  );
  v_hr_step := (v_row.status = 'PENDING_HR' AND v_is_super_eff);

  IF v_manager_step OR v_hr_step THEN
    IF upper(coalesce(v_owner.job_code, '')) <> 'HYBRID' AND upper(coalesce(v_owner.role, '')) <> 'SUPERADMIN' THEN
      RAISE EXCEPTION 'Persetujuan Reimbursement hanya berlaku untuk pengajuan karyawan HYBRID / Superadmin.' USING ERRCODE = '42501';
    END IF;
    PERFORM set_config('app.employee_id', coalesce(v_emp.employee_id, ''), true);
    PERFORM set_config('app.hris_role', coalesce(v_emp.role, ''), true);
    IF v_manager_step THEN
      v_next := CASE WHEN v_action = 'APPROVE' THEN 'PENDING_HR' ELSE 'DITOLAK_ATASAN' END;
      UPDATE public.hr_reimbursement_requests
      SET status = v_next, manager_approval_at = now(), manager_approval_by = v_emp.employee_id,
          manager_note = nullif(btrim(coalesce(p_alasan, '')), ''), updated_at = now()
      WHERE id = p_id;
      v_audit_action := CASE WHEN v_action = 'APPROVE' THEN 'REIMBURSEMENT_MANAGER_APPROVE' ELSE 'REIMBURSEMENT_MANAGER_REJECT' END;
    ELSE
      v_next := CASE WHEN v_action = 'APPROVE' THEN 'DISETUJUI' ELSE 'DITOLAK_HR' END;
      UPDATE public.hr_reimbursement_requests
      SET status = v_next, hr_approval_at = now(), hr_approval_by = v_emp.employee_id,
          hr_note = nullif(btrim(coalesce(p_alasan, '')), ''), updated_at = now()
      WHERE id = p_id;
      v_audit_action := CASE WHEN v_action = 'APPROVE' THEN 'REIMBURSEMENT_SUPERADMIN_APPROVE' ELSE 'REIMBURSEMENT_SUPERADMIN_REJECT' END;
    END IF;
    INSERT INTO public.approval_log(id, actor_id, actor_role, action_type, target_id, target_nik, status, alasan)
    VALUES('RMBLOG-' || gen_random_uuid()::text, v_emp.employee_id, v_emp.role, v_audit_action, v_row.id, v_row.employee_id, v_next, nullif(btrim(coalesce(p_alasan, '')), ''));
    RETURN jsonb_build_object(
      'ok', true, 'id', p_id, 'status', v_next,
      'message', CASE
        WHEN v_next = 'PENDING_HR' THEN 'Disetujui atasan; menunggu persetujuan Superadmin.'
        WHEN v_next = 'DISETUJUI' THEN 'Pengajuan reimbursement disetujui.'
        ELSE 'Pengajuan reimbursement ditolak.'
      END
    );
  END IF;

  IF v_row.manager_approval_by IS NOT NULL AND v_row.manager_approval_by = v_emp.employee_id THEN
    IF v_action = 'APPROVE' AND v_row.status IN ('PENDING_HR', 'DISETUJUI', 'DITOLAK_HR') THEN
      v_msg := CASE v_row.status WHEN 'PENDING_HR' THEN 'Disetujui atasan; menunggu persetujuan Superadmin.' ELSE 'Pengajuan reimbursement sudah diproses sebelumnya.' END;
      RETURN jsonb_build_object('ok', true, 'id', p_id, 'status', v_row.status, 'already_processed', true, 'message', v_msg);
    END IF;
    IF v_action = 'REJECT' AND v_row.status = 'DITOLAK_ATASAN' THEN
      RETURN jsonb_build_object('ok', true, 'id', p_id, 'status', v_row.status, 'already_processed', true, 'message', 'Pengajuan reimbursement sudah diproses sebelumnya.');
    END IF;
  END IF;
  IF v_row.hr_approval_by IS NOT NULL AND v_row.hr_approval_by = v_emp.employee_id AND v_action = 'APPROVE' AND v_row.status = 'DISETUJUI' THEN
    RETURN jsonb_build_object('ok', true, 'id', p_id, 'status', v_row.status, 'already_processed', true, 'message', 'Pengajuan reimbursement sudah diproses sebelumnya.');
  END IF;
  IF v_row.hr_approval_by IS NOT NULL AND v_row.hr_approval_by = v_emp.employee_id AND v_action = 'REJECT' AND v_row.status = 'DITOLAK_HR' THEN
    RETURN jsonb_build_object('ok', true, 'id', p_id, 'status', v_row.status, 'already_processed', true, 'message', 'Pengajuan reimbursement sudah diproses sebelumnya.');
  END IF;

  RAISE EXCEPTION 'Tahap approval berubah atau tugas ini bukan milik Anda.' USING ERRCODE = '42501';
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_get_reimbursement_approval_status(p_token text, p_id text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_owner public.karyawan;
  v_row public.hr_reimbursement_requests%ROWTYPE;
  v_role text;
  v_actor text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(coalesce(v_emp.role, ''));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super_eff := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  SELECT * INTO v_row FROM public.hr_reimbursement_requests r WHERE r.id::text = trim(coalesce(p_id, ''));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pengajuan reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_owner FROM public.karyawan k WHERE k.employee_id = v_row.employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Data karyawan pengaju tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF NOT (
    upper(btrim(coalesce(v_row.employee_id, ''))) = v_actor
    OR v_role IN ('HR', 'ADMIN', 'SUPERADMIN')
    OR v_is_super_eff
    OR (
      v_role IN ('KARYAWAN', 'SUPERADMIN')
      AND (
        (
          v_row.status = 'PENDING_ATASAN'
          AND (
            upper(btrim(coalesce(v_owner.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(v_owner.approval_line_id, ''))) = ANY(v_delegators)
          )
        )
        OR upper(btrim(coalesce(v_row.manager_approval_by, ''))) = v_actor
      )
    )
    OR upper(btrim(coalesce(v_row.hr_approval_by, ''))) = v_actor
  ) THEN
    RAISE EXCEPTION 'Anda tidak berhak memeriksa status reimbursement ini.' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'status', v_row.status,
    'manager_approval_by', v_row.manager_approval_by,
    'manager_approval_at', v_row.manager_approval_at,
    'hr_approval_by', v_row.hr_approval_by,
    'hr_approval_at', v_row.hr_approval_at
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_team_activity(
  p_token text,
  p_date date DEFAULT NULL::date
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_emp karyawan;
  v_actor text;
  v_date date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_out json;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_date := coalesce(p_date, (timezone('Asia/Jakarta', now()))::date);
  v_delegators := public.rh_delegators_for_actor(v_actor, v_date);
  v_is_super_eff := (UPPER(COALESCE(v_emp.role, '')) IN ('HR', 'ADMIN', 'SUPERADMIN'))
    OR public.rh_actor_has_superadmin_delegation(v_actor, v_date);

  SELECT coalesce(json_agg(json_build_object(
    'nik', s.employee_id, 'nama', s.nama, 'posisi', s.job_position, 'org', s.organization,
    'faceVer', s.fver, 'clockIn', a.jin, 'clockOut', a.jout, 'status', a.st
  ) order by s.nama), '[]'::json) INTO v_out
  FROM (
    SELECT k.employee_id, k.nama, k.job_position, k.organization, coalesce(k.face_photo_ver, 0) AS fver
    FROM public.karyawan k
    WHERE k.status_akun = 'AKTIF'
      AND (
        upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
        OR (v_is_super_eff AND upper(btrim(coalesce(k.employee_id, ''))) <> v_actor AND coalesce(k.approval_line_id, '') = v_actor)
      )
  ) s
  LEFT JOIN LATERAL (
    SELECT max(case when tipe = 'MASUK' then to_char(jam, 'HH24:MI:SS') end) AS jin,
           max(case when tipe = 'PULANG' then to_char(jam, 'HH24:MI:SS') end) AS jout,
           case when bool_or(tipe = 'MASUK') and bool_or(tipe = 'PULANG') then 'HADIR'
                when bool_or(tipe = 'MASUK') then 'BELUM CLOCK OUT'
                else 'BELUM CLOCK IN' end AS st
    FROM public.absensi a
    WHERE a.employee_id = s.employee_id
      AND a.tanggal = v_date
      AND a.status_approval NOT IN ('DITOLAK_ATASAN', 'DITOLAK_HR')
  ) a ON true;

  RETURN json_build_object('success', true, 'tanggal', to_char(v_date, 'YYYY-MM-DD'), 'list', v_out);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_get_pending_checkpoint_approvals(p_token text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_is_super boolean;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(v_emp.employee_id));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_is_super := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  SELECT coalesce(jsonb_agg(item ORDER BY checkpoint_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.checkpoint_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', lpad(coalesce(sc.sequence_no, 1)::text, 4, '0'),
        'sequence_no', sc.sequence_no,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
        'approval_line_id', COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), '')),
        'atasan_id', COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), '')),
        'start_from', sc.start_from,
        'latitude', sc.latitude,
        'longitude', sc.longitude,
        'accuracy', sc.accuracy,
        'arrived_coord', sc.arrived_coord,
        'transport_mode', sc.transport_mode,
        'remarks', sc.remarks,
        'note', sc.note,
        'company_firm', sc.company_firm,
        'pic_client', sc.pic_client,
        'phone', sc.phone,
        'status', sc.status,
        'status_atasan', sc.status_atasan,
        'status_hr', sc.status_hr,
        'cancel_status', sc.cancel_status,
        'cancel_reason', sc.cancel_reason,
        'cancel_requested_at', sc.cancel_requested_at
      ) AS item
    FROM public.sales_checkpoints sc
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
    WHERE upper(btrim(sc.employee_id)) <> v_actor
      AND (
        (upper(coalesce(sc.cancel_status, '')) = 'PENDING_ATASAN'
          AND public.rh_cp_is_actor_delegate_or_mgr(v_actor, COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))))
        OR (upper(coalesce(sc.cancel_status, '')) = 'PENDING_HR' AND v_is_super)
        OR (coalesce(sc.cancel_status, '') = '' AND upper(coalesce(sc.status, '')) = 'PENDING_ATASAN'
          AND public.rh_cp_is_actor_delegate_or_mgr(v_actor, COALESCE(NULLIF(BTRIM(sc.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))))
        OR (coalesce(sc.cancel_status, '') = '' AND upper(coalesce(sc.status, '')) = 'PENDING_HR' AND v_is_super)
      )
  ) q;

  RETURN jsonb_build_object('ok', true, 'records', v_rows);
END;
$$;

CREATE OR REPLACE FUNCTION public.rh_process_checkpoint_approval(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.sales_checkpoints%ROWTYPE;
  v_act text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_is_super boolean := false;
  v_mgr text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(v_emp.employee_id));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_is_super := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF v_act NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Aksi persetujuan harus APPROVE atau REJECT.' USING ERRCODE = '22023';
  END IF;
  IF v_act = 'REJECT' AND v_note = '' THEN
    RAISE EXCEPTION 'Alasan penolakan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) = v_actor THEN
    RAISE EXCEPTION 'Tidak dapat memproses pengajuan checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(NULLIF(BTRIM(v_row.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))
  INTO v_mgr
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(btrim(v_row.employee_id))
  LIMIT 1;

  IF upper(coalesce(v_row.status, '')) = 'PENDING_ATASAN' THEN
    IF NOT public.rh_cp_is_actor_delegate_or_mgr(v_actor, v_mgr) THEN
      RAISE EXCEPTION 'Anda bukan atasan langsung atau penerima delegasi yang ditugaskan untuk checkpoint ini.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET status = 'PENDING_HR', status_atasan = 'DISETUJUI', atasan_by = v_emp.employee_id, atasan_at = now(), atasan_note = NULLIF(v_note, '')
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint disetujui atasan dan diteruskan ke Superadmin.');
    ELSE
      UPDATE public.sales_checkpoints
      SET status = 'DITOLAK_ATASAN', status_atasan = 'DITOLAK', atasan_by = v_emp.employee_id, atasan_at = now(), atasan_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint ditolak oleh atasan.');
    END IF;
  ELSIF upper(coalesce(v_row.status, '')) = 'PENDING_HR' THEN
    IF NOT v_is_super THEN
      RAISE EXCEPTION 'Tahap akhir checkpoint hanya dapat diproses oleh Superadmin atau penerima delegasi Superadmin.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET status = 'DISETUJUI', status_hr = 'DISETUJUI', hr_by = v_emp.employee_id, hr_at = now(), hr_note = NULLIF(v_note, '')
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint berhasil disetujui.');
    ELSE
      UPDATE public.sales_checkpoints
      SET status = 'DITOLAK_HR', status_hr = 'DITOLAK', hr_by = v_emp.employee_id, hr_at = now(), hr_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Checkpoint ditolak oleh Superadmin.');
    END IF;
  ELSE
    RAISE EXCEPTION 'Status checkpoint saat ini tidak menunggu persetujuan.' USING ERRCODE = '22023';
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.rh_process_checkpoint_cancellation(
  p_token text,
  p_id text,
  p_action text,
  p_alasan text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_row public.sales_checkpoints%ROWTYPE;
  v_act text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_is_super boolean := false;
  v_mgr text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(v_emp.employee_id));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_is_super := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  PERFORM set_config('app.employee_id', COALESCE(v_emp.employee_id::text, ''), true);
  PERFORM set_config('app.hris_role', COALESCE(v_emp.role, ''), true);

  IF v_act NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Aksi persetujuan harus APPROVE atau REJECT.' USING ERRCODE = '22023';
  END IF;
  IF v_act = 'REJECT' AND v_note = '' THEN
    RAISE EXCEPTION 'Alasan penolakan pembatalan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_row
  FROM public.sales_checkpoints
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Checkpoint tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(v_row.employee_id)) = v_actor THEN
    RAISE EXCEPTION 'Tidak dapat memproses pembatalan checkpoint milik sendiri.' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(NULLIF(BTRIM(v_row.atasan_id), ''), NULLIF(BTRIM(k.approval_line_id), ''))
  INTO v_mgr
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(btrim(v_row.employee_id))
  LIMIT 1;

  IF upper(coalesce(v_row.cancel_status, '')) = 'PENDING_ATASAN' THEN
    IF NOT public.rh_cp_is_actor_delegate_or_mgr(v_actor, v_mgr) THEN
      RAISE EXCEPTION 'Anda bukan atasan langsung atau penerima delegasi yang ditugaskan untuk pembatalan checkpoint ini.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET cancel_status = 'PENDING_HR', cancel_atasan_by = v_emp.employee_id, cancel_atasan_at = now(), cancel_atasan_note = NULLIF(v_note, '')
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Pembatalan checkpoint disetujui atasan dan diteruskan ke Superadmin.');
    ELSE
      UPDATE public.sales_checkpoints
      SET cancel_status = 'DITOLAK', cancel_atasan_by = v_emp.employee_id, cancel_atasan_at = now(), cancel_atasan_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Permintaan pembatalan checkpoint ditolak atasan.');
    END IF;
  ELSIF upper(coalesce(v_row.cancel_status, '')) = 'PENDING_HR' THEN
    IF NOT v_is_super THEN
      RAISE EXCEPTION 'Persetujuan akhir pembatalan checkpoint hanya dapat dilakukan Superadmin atau penerima delegasi Superadmin.' USING ERRCODE = '42501';
    END IF;
    IF v_act = 'APPROVE' THEN
      UPDATE public.sales_checkpoints
      SET
        cancel_status = 'DISETUJUI',
        cancel_hr_by = v_emp.employee_id,
        cancel_hr_at = now(),
        cancel_hr_note = NULLIF(v_note, ''),
        status = 'DIBATALKAN',
        status_atasan = 'DIBATALKAN',
        status_hr = 'DIBATALKAN',
        cancelled_at = now()
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Pembatalan checkpoint disetujui.');
    ELSE
      UPDATE public.sales_checkpoints
      SET cancel_status = 'DITOLAK', cancel_hr_by = v_emp.employee_id, cancel_hr_at = now(), cancel_hr_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'message', 'Permintaan pembatalan checkpoint ditolak Superadmin.');
    END IF;
  ELSE
    RAISE EXCEPTION 'Checkpoint tidak sedang dalam pengajuan pembatalan.' USING ERRCODE = '22023';
  END IF;
END;
$$;

-- Catat ke ledger hris_feature_migrations
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
    VALUES (
      '20261208_dashboard_delegation_reimbursement_incentive_fixes',
      now(),
      'Konsistensi Tidak Hadir dashboard, aturan Uang Makan Sabtu (SS/SM/PM), Rekap Reimbursement penuh, Delegasi Approval backend, & pengecualian insentif per komponen'
    )
    ON CONFLICT (migration_key) DO UPDATE
      SET applied_at = EXCLUDED.applied_at,
          notes = EXCLUDED.notes;
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
