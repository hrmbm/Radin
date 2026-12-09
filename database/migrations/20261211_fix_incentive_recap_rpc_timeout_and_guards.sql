-- ============================================================================
-- Migrasi 20261211: Perbaikan Stabilitas RPC Rekap & Audit Insentif
--  1. Schema guards idempoten (excluded_components, kolom sales_checkpoints).
--  2. Memperbaiki regex word boundary PostgreSQL \bpasuruan\b -> \ypasuruan\y
--     pada hris_incentive_calculate serta menaikkan statement_timeout ke 60s.
--  3. Mendeklarasikan ulang hr_get_incentive_employee_recap dan
--     hr_get_incentive_employee_recap__base TANPA STABLE, dengan
--     SET statement_timeout TO '60s', GRANT EXECUTE penuh, dan reload schema
--     cache PostgREST agar panggilan RPC Rekap Insentif & Audit Insentif stabil.
-- ============================================================================

-- 1. Guard kolom tabel dependensi agar hris_incentive_calculate selalu valid
ALTER TABLE IF EXISTS public.incentive_employee_exclusions
  ADD COLUMN IF NOT EXISTS excluded_components jsonb NOT NULL DEFAULT '["ALL"]'::jsonb;

UPDATE public.incentive_employee_exclusions
SET excluded_components = '["ALL"]'::jsonb
WHERE is_excluded = true
  AND (
    excluded_components IS NULL
    OR jsonb_typeof(excluded_components) <> 'array'
    OR jsonb_array_length(excluded_components) = 0
  );

ALTER TABLE IF EXISTS public.sales_checkpoints
  ADD COLUMN IF NOT EXISTS checkpoint_type text NOT NULL DEFAULT 'MO',
  ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'DISETUJUI',
  ADD COLUMN IF NOT EXISTS cancel_status text,
  ADD COLUMN IF NOT EXISTS checkpoint_date date,
  ADD COLUMN IF NOT EXISTS checkpoint_at timestamptz,
  ADD COLUMN IF NOT EXISTS created_at timestamptz DEFAULT now(),
  ADD COLUMN IF NOT EXISTS note text DEFAULT '';

ALTER TABLE IF EXISTS public.sales_checkpoints
  ALTER COLUMN checkpoint_type SET DEFAULT 'MO',
  ALTER COLUMN status SET DEFAULT 'DISETUJUI';

UPDATE public.sales_checkpoints
SET checkpoint_type = 'MO'
WHERE UPPER(BTRIM(COALESCE(checkpoint_type, ''))) NOT IN ('MO', 'CI');

-- Pastikan checkpoint_date terisi jika sebelumnya masih NULL
UPDATE public.sales_checkpoints
SET checkpoint_date = COALESCE(
  checkpoint_date,
  (timezone('Asia/Jakarta', COALESCE(checkpoint_at, created_at, now())))::date
)
WHERE checkpoint_date IS NULL;

-- 1b. Indeks komposit untuk mempercepat query periode Rekap/Audit Insentif & Reimbursement
CREATE INDEX IF NOT EXISTS idx_absensi_emp_tgl
  ON public.absensi (employee_id, tanggal);

CREATE INDEX IF NOT EXISTS idx_sales_cp_date_emp
  ON public.sales_checkpoints (checkpoint_date, employee_id);

CREATE INDEX IF NOT EXISTS idx_pengajuan_cuti_approved_dates
  ON public.pengajuan_cuti (status_atasan, status_hr, tanggal_mulai, tanggal_selesai);

CREATE INDEX IF NOT EXISTS idx_reim_req_period_emp
  ON public.hr_reimbursement_requests (period_start, period_end, employee_id);

-- 2. Perbarui hris_incentive_calculate dengan statement_timeout 60s & regex \ypasuruan\y
CREATE OR REPLACE FUNCTION public.hris_incentive_calculate(
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
SET statement_timeout TO '60s'
AS $$
DECLARE
  v_formula public.incentive_formula_versions%ROWTYPE;
  v_records jsonb;
  v_cfg jsonb;
  v_app_rules jsonb := '{}'::jsonb;
  v_diff_area_map jsonb := '{}'::jsonb;
  v_global_diff_allowed boolean := false;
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

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb)
    INTO v_app_rules
    FROM public.rh_app_rules
    WHERE id = 'default'
    LIMIT 1;
  END IF;
  v_diff_area_map := COALESCE(v_app_rules->'employeeDiffClockOutArea', '{}'::jsonb);
  IF jsonb_typeof(v_diff_area_map) <> 'object' THEN
    v_diff_area_map := '{}'::jsonb;
  END IF;
  v_global_diff_allowed := NOT COALESCE((v_app_rules->'attendancePolicy'->>'lockClockOutAreaToClockIn')::boolean, false);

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
  ), diff_area_emps AS (
    SELECT upper(btrim(key)) AS emp_key,
           (lower(btrim(value)) IN ('true','1','yes')) AS allowed
    FROM jsonb_each_text(v_diff_area_map)
  ), employees AS (
    SELECT
      k.employee_id, k.nama, k.branch, k.organization, k.job_position, k.job_code,
      k.bank_name, k.bank_account, k.join_date, k.contract_end_date,
      COALESCE(ex.comps, '[]'::jsonb) AS excluded_components,
      COALESCE(da.allowed, v_global_diff_allowed) AS allow_diff_clock_area
    FROM public.karyawan k
    LEFT JOIN emp_exclusions ex ON ex.employee_id = k.employee_id
    LEFT JOIN diff_area_emps da ON da.emp_key = upper(btrim(k.employee_id))
    WHERE k.status_akun = 'AKTIF'
      AND (p_employee_id IS NULL OR k.employee_id = p_employee_id)
      AND NOT COALESCE(ex.comps ? 'ALL', false)
  ), pasuruan_offices AS (
    SELECT lk.latitude, lk.longitude, GREATEST(COALESCE(lk.radius_m, 150), 150) AS radius_m
    FROM public.lokasi_kantor lk
    WHERE lk.status = 'AKTIF'
      AND regexp_replace(upper(btrim(coalesce(lk.branch,''))), '\s+', ' ', 'g') = 'PASURUAN'
      AND lk.latitude IS NOT NULL
      AND lk.longitude IS NOT NULL
  ), raw_events AS (
    SELECT a.*,
      substring(COALESCE(a.catatan,'') FROM '\[\[RHATT=(H|P[1-5]?|PL|SDL[1-5]|SDLL|DL[1-5]|DLL)\]\]') AS raw_rhatt_tag,
      public.rh_normalize_absensi_area(a.area, a.catatan, NULL, a.outside_location) AS norm_area
    FROM public.absensi a
    JOIN employees e ON e.employee_id = a.employee_id
    WHERE a.tanggal BETWEEN p_start_date AND p_end_date
  ), approved_period_leave AS (
    SELECT
      c.employee_id,
      c.kode_cuti,
      c.dinas_luar_sakit,
      c.area_sakit,
      c.tanggal_mulai,
      c.tanggal_selesai,
      c."timestamp",
      CASE
        WHEN c.kode_cuti = 'SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
        THEN public.rh_normalize_absensi_area(c.area_sakit, NULL, NULL, TRUE)
        ELSE NULL::text
      END AS normalized_sick_area
    FROM public.pengajuan_cuti c
    JOIN employees e ON e.employee_id = c.employee_id
    WHERE c.status_atasan = 'DISETUJUI'
      AND c.status_hr = 'DISETUJUI'
      AND c.tanggal_mulai <= p_end_date
      AND c.tanggal_selesai >= p_start_date
  ), daily0 AS (
    SELECT
      a.employee_id::text AS employee_id,
      a.tanggal::date AS tanggal,
      bool_or(e.allow_diff_clock_area) AS allow_diff_clock_area,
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
        max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
        max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS clock_in_area,
      public.rh_normalize_absensi_area(
        max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
        max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS clock_out_area,
      public.rh_normalize_absensi_area(
        COALESCE(
          max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
          max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL)
        ),
        COALESCE(
          max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE),
          max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI'))
        ),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.status_approval IN ('VALID','DISETUJUI'))
      ) AS area,
      count(DISTINCT a.norm_area)
        FILTER (
          WHERE a.tipe IN ('MASUK','PULANG')
            AND a.status_approval IN ('VALID','DISETUJUI')
            AND a.outside_location IS TRUE
            AND a.norm_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
        ) AS raw_area_count,
      CASE
        upper(coalesce(
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        ))
        WHEN 'P5' THEN 'PL'
        WHEN 'SDL5' THEN 'SDLL'
        WHEN 'DL5' THEN 'DLL'
        ELSE nullif(upper(coalesce(
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
          max(a.raw_rhatt_tag) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
          ''
        )), '')
      END AS attendance_marker,
      max(a.punctuality_status) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS punctuality_status,
      max(a.scheduled_check_in_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS scheduled_check_in,
      max(a.late_tolerance_minutes_snapshot) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')) AS late_tolerance_minutes,
      COALESCE(
        max(a.branch_target) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
        max(a.branch_target) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS branch_target,
      count(*) AS event_count,
      string_agg(DISTINCT a.status_approval, ', ' ORDER BY a.status_approval) AS statuses
    FROM raw_events a
    JOIN employees e ON e.employee_id = a.employee_id
    GROUP BY a.employee_id, a.tanggal
  ), daily1 AS (
    SELECT d.*,
      CASE
        WHEN d.raw_area_count > 1 AND d.allow_diff_clock_area THEN 1::bigint
        ELSE d.raw_area_count
      END AS area_count
    FROM daily0 d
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
      FALSE AS allow_diff_clock_area,
      NULL::time AS clock_in, NULL::time AS clock_out,
      NULL::text AS clock_in_status, NULL::text AS clock_out_status,
      FALSE AS valid_clock_in, FALSE AS valid_clock_out, FALSE AS any_final,
      FALSE AS has_pending, FALSE AS has_rejected,
      FALSE AS clock_in_outside, FALSE AS clock_out_outside,
      NULL::text AS clock_in_area, NULL::text AS clock_out_area,
      c.normalized_sick_area::text AS area,
      1::bigint AS raw_area_count,
      1::bigint AS area_count,
      NULL::text AS attendance_marker, NULL::text AS punctuality_status,
      NULL::time AS scheduled_check_in, NULL::integer AS late_tolerance_minutes,
      NULL::text AS branch_target,
      0::bigint AS event_count, 'APPROVED_SDR_DL'::text AS statuses,
      TRUE AS sick_outside
    FROM approved_period_leave c
    CROSS JOIN LATERAL generate_series(GREATEST(c.tanggal_mulai, p_start_date), LEAST(c.tanggal_selesai, p_end_date), interval '1 day') g(dt)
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
      AND c.normalized_sick_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
      AND NOT EXISTS (SELECT 1 FROM daily1 d WHERE d.employee_id=c.employee_id AND d.tanggal=g.dt::date)
  ), daily_seed AS (
    SELECT
      d.employee_id::text AS employee_id,
      d.tanggal::date AS tanggal,
      d.allow_diff_clock_area::boolean AS allow_diff_clock_area,
      d.clock_in::time AS clock_in,
      d.clock_out::time AS clock_out,
      d.clock_in_status::text AS clock_in_status,
      d.clock_out_status::text AS clock_out_status,
      d.valid_clock_in::boolean AS valid_clock_in,
      d.valid_clock_out::boolean AS valid_clock_out,
      d.any_final::boolean AS any_final,
      d.has_pending::boolean AS has_pending,
      d.has_rejected::boolean AS has_rejected,
      d.clock_in_outside::boolean AS clock_in_outside,
      d.clock_out_outside::boolean AS clock_out_outside,
      d.clock_in_area::text AS clock_in_area,
      d.clock_out_area::text AS clock_out_area,
      d.area::text AS area,
      d.raw_area_count::bigint AS raw_area_count,
      d.area_count::bigint AS area_count,
      d.attendance_marker::text AS attendance_marker,
      d.punctuality_status::text AS punctuality_status,
      d.scheduled_check_in::time AS scheduled_check_in,
      d.late_tolerance_minutes::integer AS late_tolerance_minutes,
      d.branch_target::text AS branch_target,
      d.event_count::bigint AS event_count,
      d.statuses::text AS statuses,
      EXISTS (
        SELECT 1 FROM approved_period_leave c
        WHERE c.employee_id=d.employee_id
          AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
          AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal
      ) AS sick_outside,
      COALESCE(
        (SELECT c.normalized_sick_area
         FROM approved_period_leave c
         WHERE c.employee_id=d.employee_id
           AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE AND c.area_sakit IS NOT NULL
           AND c.tanggal_mulai<=d.tanggal AND c.tanggal_selesai>=d.tanggal
         ORDER BY c.tanggal_mulai DESC, c."timestamp" DESC LIMIT 1),
        d.area
      )::text AS effective_area
    FROM daily1 d
    UNION ALL
    SELECT
      sd.employee_id::text AS employee_id,
      sd.tanggal::date AS tanggal,
      sd.allow_diff_clock_area::boolean AS allow_diff_clock_area,
      sd.clock_in::time AS clock_in,
      sd.clock_out::time AS clock_out,
      sd.clock_in_status::text AS clock_in_status,
      sd.clock_out_status::text AS clock_out_status,
      sd.valid_clock_in::boolean AS valid_clock_in,
      sd.valid_clock_out::boolean AS valid_clock_out,
      sd.any_final::boolean AS any_final,
      sd.has_pending::boolean AS has_pending,
      sd.has_rejected::boolean AS has_rejected,
      sd.clock_in_outside::boolean AS clock_in_outside,
      sd.clock_out_outside::boolean AS clock_out_outside,
      sd.clock_in_area::text AS clock_in_area,
      sd.clock_out_area::text AS clock_out_area,
      sd.area::text AS area,
      sd.raw_area_count::bigint AS raw_area_count,
      sd.area_count::bigint AS area_count,
      sd.attendance_marker::text AS attendance_marker,
      sd.punctuality_status::text AS punctuality_status,
      sd.scheduled_check_in::time AS scheduled_check_in,
      sd.late_tolerance_minutes::integer AS late_tolerance_minutes,
      sd.branch_target::text AS branch_target,
      sd.event_count::bigint AS event_count,
      sd.statuses::text AS statuses,
      sd.sick_outside::boolean AS sick_outside,
      sd.area::text AS effective_area
    FROM sick_outside_days sd
  ), day0 AS (
    SELECT d.*,
      CASE WHEN d.sick_outside THEN TRUE
           WHEN d.effective_area = 'Area Sekitar' THEN FALSE
           ELSE (coalesce(d.clock_in_outside,false) OR coalesce(d.clock_out_outside,false)) END AS outside_flag,
      EXISTS (
        SELECT 1 FROM approved_period_leave c
        WHERE c.employee_id=d.employee_id
          AND c.tanggal_mulai <= d.tanggal AND c.tanggal_selesai >= d.tanggal
          AND NOT (d.sick_outside AND c.kode_cuti='SDR' AND c.dinas_luar_sakit IS TRUE)
      ) AS timeoff_conflict
    FROM daily_seed d
  ), pm_pasuruan_daily AS (
    SELECT emp_id AS employee_id, visit_date AS tanggal,
      string_agg(DISTINCT src, ' + ' ORDER BY src) AS pasuruan_source
    FROM (
      SELECT a.employee_id::text AS emp_id, a.tanggal::date AS visit_date, 'ABSENSI'::text AS src
      FROM raw_events a
      JOIN employees e ON e.employee_id=a.employee_id
      WHERE UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND a.status_approval IN ('VALID','DISETUJUI')
        AND a.tipe IN ('MASUK','PULANG')
        AND (
          regexp_replace(upper(btrim(coalesce(a.branch_target,''))), '\s+', ' ', 'g') = 'PASURUAN'
          OR (
            COALESCE(a.outside_location, FALSE) = FALSE
            AND regexp_replace(upper(btrim(coalesce(a.catatan,''))), '\s+', ' ', 'g') ~* '\ypasuruan\y'
          )
          OR (
            a.latitude IS NOT NULL AND a.longitude IS NOT NULL
            AND EXISTS (
              SELECT 1 FROM pasuruan_offices po
              WHERE public.haversine_m(a.latitude, a.longitude, po.latitude, po.longitude) <= po.radius_m
            )
          )
        )
      UNION ALL
      SELECT e.employee_id::text AS emp_id, sc.checkpoint_date::date AS visit_date, 'CHECKPOINT'::text AS src
      FROM public.sales_checkpoints sc
      JOIN employees e ON upper(btrim(e.employee_id)) = upper(btrim(sc.employee_id))
      WHERE UPPER(COALESCE(e.job_code,''))='PM'
        AND regexp_replace(upper(btrim(coalesce(e.branch,''))), '\s+', ' ', 'g') <> 'PASURUAN'
        AND sc.checkpoint_date BETWEEN p_start_date AND p_end_date
        AND upper(coalesce(sc.status,'')) <> 'DIBATALKAN'
        AND upper(coalesce(sc.cancel_status,'')) <> 'DISETUJUI'
        AND (
          (
            sc.latitude IS NOT NULL AND sc.longitude IS NOT NULL
            AND EXISTS (
              SELECT 1 FROM pasuruan_offices po
              WHERE public.haversine_m(sc.latitude, sc.longitude, po.latitude, po.longitude) <= po.radius_m
            )
          )
          OR (
            coalesce(sc.start_from,'') || ' ' || coalesce(sc.remarks,'') || ' ' || coalesce(sc.note,'') || ' ' || coalesce(sc.company_firm,'')
            ~* '(kantor\s*pasuruan|\ypasuruan\y)'
          )
        )
    ) visits
    GROUP BY emp_id, visit_date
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
      (ppd.tanggal IS NOT NULL) AS pasuruan_visit_flag,
      ppd.pasuruan_source AS pasuruan_visit_source,
      array_remove(ARRAY[
        CASE WHEN r.timeoff_conflict THEN 'Konflik: ada absensi pada tanggal Time Off final; hari dikecualikan.' END,
        CASE WHEN r.area_count > 1 AND NOT r.sick_outside THEN 'Konflik area: lebih dari satu Area pada tanggal yang sama; tarif area dan Piket dikecualikan.' END,
        CASE WHEN (NOT coalesce(r.clock_in_outside, false)) AND coalesce(r.clock_out_outside, false) AND r.outside_flag AND NOT r.sick_outside
          THEN 'Beda area Clock In (Kantor) & Clock Out (' || COALESCE(r.effective_area, 'Dinas Luar') || '): hak Kantor (Uang Makan & Transport) digantikan ' || COALESCE(r.effective_area, 'Dinas Luar') || '.' END,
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
    FROM rated r
    JOIN employees e ON e.employee_id=r.employee_id
    LEFT JOIN pm_pasuruan_daily ppd ON ppd.employee_id=r.employee_id AND ppd.tanggal=r.tanggal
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
          AND a.norm_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) AS outside_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND (
            COALESCE(a.outside_location,FALSE)=FALSE
            OR a.norm_area = 'Area Sekitar'
          )) AS home_branch_attendance,
        BOOL_OR(a.status_approval IN ('VALID','DISETUJUI')
          AND upper(coalesce(a.raw_rhatt_tag,'')) ~ '^(P[1-4]|PL|P5|SDL[1-5]|SDLL)$') AS special_dayoff_marker
      FROM raw_events a
      WHERE a.employee_id=pc.employee_id AND a.tanggal=pc.tanggal
    ) att ON TRUE
    LEFT JOIN LATERAL (
      SELECT EXISTS (
        SELECT 1 FROM approved_period_leave c
        WHERE c.employee_id=pc.employee_id AND c.kode_cuti='SDR'
          AND c.dinas_luar_sakit IS TRUE
          AND c.normalized_sick_area IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')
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
        'clock_in_area', d.clock_in_area,
        'clock_out_area', d.clock_out_area,
        'area', d.effective_area,
        'office_branch', d.branch_target,
        'pasuruan_visit', d.pasuruan_visit_flag,
        'pasuruan_source', d.pasuruan_visit_source,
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

-- 3. Wrapper RPC Rekap Insentif (non-STABLE, statement_timeout 60s)
CREATE OR REPLACE FUNCTION public.hr_get_incentive_employee_recap(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
SET statement_timeout TO '60s'
AS $$
DECLARE
  v_emp public.karyawan;
BEGIN
  v_emp := public.hris_assert_incentive_reader(p_token);
  IF p_employee_id IS NOT NULL AND btrim(p_employee_id) <> '' AND NOT EXISTS (
    SELECT 1 FROM public.karyawan WHERE employee_id=p_employee_id AND status_akun='AKTIF'
  ) THEN
    RAISE EXCEPTION 'Karyawan tidak aktif atau tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;
  RETURN public.hris_incentive_calculate(p_start_date, p_end_date, nullif(btrim(coalesce(p_employee_id,'')), ''));
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_get_incentive_employee_recap__base(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
SET statement_timeout TO '60s'
AS $$
  SELECT public.hr_get_incentive_employee_recap(p_token, p_start_date, p_end_date, p_employee_id);
$$;

REVOKE ALL ON FUNCTION public.hris_incentive_calculate(date, date, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hr_get_incentive_employee_recap(text, date, date, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_incentive_employee_recap__base(text, date, date, text) TO anon, authenticated, service_role;

-- 4. Pastikan rh_submit_checkpoint mengunci Start dari = koordinat checkpoint sebelumnya untuk CP2, CP3, dst.
CREATE OR REPLACE FUNCTION public.rh_submit_checkpoint(
  p_token text,
  p_start_from text,
  p_lat double precision,
  p_lon double precision,
  p_accuracy double precision DEFAULT NULL,
  p_transport_mode text DEFAULT NULL,
  p_remarks text DEFAULT '',
  p_note text DEFAULT '',
  p_company_firm text DEFAULT '',
  p_pic_client text DEFAULT '',
  p_phone text DEFAULT '',
  p_checkpoint_type text DEFAULT 'MO'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_now timestamptz := now();
  v_today date := (v_now AT TIME ZONE 'Asia/Jakarta')::date;
  v_emp_key text;
  v_next_seq bigint;
  v_prev_coord text;
  v_type text := upper(btrim(coalesce(p_checkpoint_type, 'MO')));
  v_start text := btrim(coalesce(p_start_from, ''));
  v_mode text := btrim(coalesce(p_transport_mode, ''));
  v_remarks text := btrim(coalesce(p_remarks, ''));
  v_note text := btrim(coalesce(p_note, ''));
  v_firm text := btrim(coalesce(p_company_firm, ''));
  v_pic text := btrim(coalesce(p_pic_client, ''));
  v_phone text := btrim(coalesce(p_phone, ''));
  v_mgr text;
  v_coord text;
  v_row public.sales_checkpoints%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_emp_key := upper(btrim(v_emp.employee_id));

  IF v_type NOT IN ('MO', 'CI') THEN
    v_type := 'MO';
  END IF;

  IF p_lat IS NULL OR p_lon IS NULL OR abs(p_lat) > 90 OR abs(p_lon) > 180 OR (p_lat = 0 AND p_lon = 0) THEN
    RAISE EXCEPTION 'Koordinat GPS Tiba di wajib valid.' USING ERRCODE = '22023';
  END IF;

  IF v_type = 'CI' THEN
    v_mode := '-';
    IF v_remarks = '' THEN
      RAISE EXCEPTION 'Kolom Remarks wajib diisi.' USING ERRCODE = '22023';
    END IF;
    v_note := '';
    v_firm := '';
    v_pic := '';
    v_phone := '';
  ELSE
    IF v_mode = '' OR lower(v_mode) IN ('pilih', 'pilih...') THEN
      RAISE EXCEPTION 'Pilih Mode Transport terlebih dahulu.' USING ERRCODE = '22023';
    END IF;
    IF v_mode NOT IN ('Mobil', 'Motor', 'Umum') THEN
      RAISE EXCEPTION 'Mode Transport harus Mobil, Motor, atau Umum.' USING ERRCODE = '22023';
    END IF;
    IF v_remarks = '' OR lower(v_remarks) IN ('pilih', 'pilih...') THEN
      RAISE EXCEPTION 'Pilih Remarks Checkpoint MO terlebih dahulu.' USING ERRCODE = '22023';
    END IF;
  END IF;

  v_mgr := NULLIF(BTRIM(coalesce(v_emp.approval_line_id, '')), '');
  v_coord := trim(to_char(p_lat, 'FM990.000000')) || ', ' || trim(to_char(p_lon, 'FM990.000000'));

  PERFORM pg_advisory_xact_lock(hashtext('sales_checkpoint_daily:' || v_type || ':' || v_emp_key || ':' || v_today::text));

  SELECT COALESCE(
           NULLIF(btrim(sc.arrived_coord), ''),
           CASE
             WHEN sc.latitude IS NOT NULL AND sc.longitude IS NOT NULL AND NOT (sc.latitude = 0 AND sc.longitude = 0)
             THEN trim(to_char(sc.latitude, 'FM990.000000')) || ', ' || trim(to_char(sc.longitude, 'FM990.000000'))
             ELSE NULL
           END
         )
  INTO v_prev_coord
  FROM public.sales_checkpoints sc
  WHERE upper(btrim(sc.employee_id)) = v_emp_key
    AND sc.checkpoint_date = v_today
    AND upper(coalesce(sc.checkpoint_type, 'MO')) = v_type
    AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
    AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI'
  ORDER BY sc.checkpoint_at DESC NULLS LAST, sc.sequence_no DESC NULLS LAST, sc.created_at DESC NULLS LAST
  LIMIT 1;

  IF NULLIF(btrim(coalesce(v_prev_coord, '')), '') IS NOT NULL THEN
    v_start := btrim(v_prev_coord);
  END IF;

  IF v_start = '' THEN
    RAISE EXCEPTION 'Kolom Start dari wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(MAX(sc.sequence_no), 0) + 1
  INTO v_next_seq
  FROM public.sales_checkpoints sc
  WHERE upper(btrim(sc.employee_id)) = v_emp_key
    AND sc.checkpoint_date = v_today
    AND upper(coalesce(sc.checkpoint_type, 'MO')) = v_type
    AND upper(coalesce(sc.status, '')) <> 'DIBATALKAN'
    AND upper(coalesce(sc.cancel_status, '')) <> 'DISETUJUI';

  INSERT INTO public.sales_checkpoints (
    checkpoint_type, sequence_no, checkpoint_at, checkpoint_date,
    employee_id, employee_name, start_from, latitude, longitude, accuracy,
    arrived_coord, transport_mode, remarks, note, company_firm, pic_client, phone,
    status, status_atasan, status_hr, atasan_id
  )
  VALUES (
    v_type, v_next_seq, v_now, v_today,
    v_emp.employee_id, coalesce(nullif(btrim(v_emp.nama), ''), v_emp.employee_id),
    v_start, p_lat, p_lon, p_accuracy,
    v_coord, v_mode, v_remarks, v_note, v_firm, v_pic, v_phone,
    'DISETUJUI', 'DISETUJUI', 'DISETUJUI', v_mgr
  )
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'checkpoint_type', v_row.checkpoint_type,
    'nomor', lpad(v_row.sequence_no::text, 4, '0'),
    'sequence_no', v_row.sequence_no,
    'message', CASE WHEN v_type = 'CI' THEN 'Checkpoint CI berhasil dicatat.' ELSE 'Checkpoint MO berhasil dicatat.' END,
    'checkpoint', jsonb_build_object(
      'id', v_row.id,
      'checkpoint_type', v_row.checkpoint_type,
      'nomor', lpad(v_row.sequence_no::text, 4, '0'),
      'sequence_no', v_row.sequence_no,
      'checkpoint_at', v_row.checkpoint_at,
      'checkpoint_date', v_row.checkpoint_date,
      'employee_id', v_row.employee_id,
      'employee_name', v_row.employee_name,
      'start_from', v_row.start_from,
      'latitude', v_row.latitude,
      'longitude', v_row.longitude,
      'accuracy', v_row.accuracy,
      'arrived_coord', v_row.arrived_coord,
      'transport_mode', v_row.transport_mode,
      'remarks', v_row.remarks,
      'note', v_row.note,
      'company_firm', v_row.company_firm,
      'pic_client', v_row.pic_client,
      'phone', v_row.phone,
      'status', v_row.status,
      'status_atasan', v_row.status_atasan,
      'status_hr', v_row.status_hr,
      'atasan_id', v_row.atasan_id,
      'approval_line_id', v_row.atasan_id,
      'cancel_status', v_row.cancel_status
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text, text) TO anon, authenticated, service_role;

DO $$
DECLARE
  v_note_col text;
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    SELECT c.column_name INTO v_note_col
    FROM information_schema.columns c
    WHERE c.table_schema = 'public'
      AND c.table_name = 'hris_feature_migrations'
      AND c.column_name IN ('notes', 'note')
    ORDER BY CASE WHEN c.column_name = 'notes' THEN 0 ELSE 1 END
    LIMIT 1;

    IF v_note_col IS NOT NULL THEN
      EXECUTE format(
        'INSERT INTO public.hris_feature_migrations (migration_key, applied_at, %I) VALUES ($1, now(), $2) ' ||
        'ON CONFLICT (migration_key) DO UPDATE SET applied_at = EXCLUDED.applied_at, %I = EXCLUDED.%I',
        v_note_col, v_note_col, v_note_col
      )
      USING
        '20261211_fix_incentive_recap_rpc_timeout_and_guards',
        'Perbaikan RPC hr_get_incentive_employee_recap (non-STABLE, statement_timeout 60s), schema guard excluded_components/sales_checkpoints, regex \ypasuruan\y, serta GRANT + reload schema cache.';
    ELSE
      INSERT INTO public.hris_feature_migrations (migration_key, applied_at)
      VALUES ('20261211_fix_incentive_recap_rpc_timeout_and_guards', now())
      ON CONFLICT (migration_key) DO UPDATE
        SET applied_at = EXCLUDED.applied_at;
    END IF;
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
