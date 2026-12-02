-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Pembatalan Pengajuan, Anti-Overlap Time Off &
--               Penyesuaian Absensi Hari Ini
-- Tanggal    : 2026-12-03 (Revisi v2: deteksi tabel & kolom dinamis bebas 42P01)
-- Target DB  : Supabase PostgreSQL (qfnlnaaamgbdfpapalvc)
-- Masalah yang Diperbaiki pada Revisi v2:
--   - Menghilangkan referensi statis waktu-kompilasi ke public.cuti / %ROWTYPE /
--     public.cuti_tahunan (yang memicu ERROR 42P01: relation "public.cuti" does
--     not exist saat nama tabel Time Off di database berbeda).
--   - Mendeteksi tabel Time Off, kuota cuti, dan reimbursement beserta nama
--     kolom aktualnya secara dinamis lewat pg_catalog + pg_proc + EXECUTE
--     format(...) berbasis jsonb.
-- Cakupan:
--   1. Kolom & status 'DIBATALKAN' serta kolom pengajuan pembatalan 2 tahap
--      pada tabel Time Off dan tabel Reimbursement.
--   2. RPC pembatalan langsung (belum disetujui) & ajukan pembatalan beralasan
--      (sudah disetujui) + persetujuan 2 tahap (Atasan -> Superadmin/HR)
--      dengan dukungan delegasi aktif.
--   3. RPC rh_get_pending_cancellation_approvals(p_token) untuk memuat antrean
--      persetujuan pembatalan Time Off & Reimbursement.
--   4. Trigger BEFORE INSERT rh_trg_prevent_cuti_overlap() pada tabel Time Off
--      untuk mencegah pengajuan tumpang tindih di hari yang sama.
--   5. Pembaruan hr_save_attendance_adjustment agar penyesuaian INSERT diizinkan
--      hingga tanggal hari ini (WIB), menolak hanya tanggal masa depan.
-- ============================================================================

BEGIN;

-- 1. Helper internal pencari tabel Time Off, Kuota Cuti, dan Reimbursement
--    berdasarkan struktur pg_catalog & definisi fungsi RPC yang terpasang.
CREATE OR REPLACE FUNCTION public.rh_cuti_table_name()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_candidates text[] := ARRAY[
    'cuti', 'pengajuan_cuti', 'cuti_izin', 'izin_cuti', 'permohonan_cuti',
    'riwayat_cuti', 'cuti_requests', 'time_off', 'time_off_requests',
    'timeoff_requests', 'leave_requests', 'leave_applications', 'hr_cuti',
    'pengajuan_time_off', 'absensi_cuti'
  ];
  v_excluded text[] := ARRAY[
    'karyawan', 'karyawan_users', 'absensi', 'lokasi_kantor', 'settings',
    'master_cuti', 'cuti_tahunan', 'kuota_cuti', 'saldo_cuti', 'jatah_cuti',
    'karyawan_cuti', 'holidays', 'holiday', 'hari_libur', 'working_calendar',
    'attendance_employee_branch_history', 'approval_delegations',
    'hris_approval_delegations', 'log_activity', 'notifications',
    'reimbursements', 'reimbursement_requests', 'reimbursement',
    'pengajuan_reimbursement', 'reimburse', 'hr_app_rules', 'rh_app_rules',
    'hris_feature_migrations'
  ];
  v_cand text;
  v_relid oid;
  v_proc record;
  v_fn_def text;
  v_rec record;
  v_tbl text;
BEGIN
  -- 1a. Periksa kandidat nama tabel umum di schema public
  FOREACH v_cand IN ARRAY v_candidates LOOP
    SELECT c.oid INTO v_relid
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = v_cand
      AND c.relkind IN ('r', 'p')
    LIMIT 1;

    IF v_relid IS NOT NULL AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_relid AND a.attnum > 0 AND NOT a.attisdropped
        AND a.attname IN ('tanggal_mulai', 'start_date', 'tgl_mulai')
    ) THEN
      RETURN v_cand;
    END IF;
  END LOOP;

  -- 1b. Inspeksi definisi fungsi Time Off yang ada di database (submit_cuti, dll.)
  FOR v_proc IN
    SELECT p.oid
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prokind IN ('f', 'p')
      AND p.proname !~ '^rh_'
      AND (
        p.proname IN ('submit_cuti', 'process_cuti_approval', 'get_riwayat_cuti', 'get_my_timeoff_request_detail', 'hr_get_leave_list_v2')
        OR p.proname ~* '(submit_cuti|process_cuti|riwayat_cuti|timeoff_request|leave_list)'
      )
    ORDER BY (
      CASE p.proname
        WHEN 'submit_cuti' THEN 1
        WHEN 'process_cuti_approval' THEN 2
        WHEN 'get_riwayat_cuti' THEN 3
        WHEN 'get_my_timeoff_request_detail' THEN 4
        WHEN 'hr_get_leave_list_v2' THEN 5
        ELSE 10
      END
    ), p.proname
  LOOP
    BEGIN
      v_fn_def := pg_catalog.pg_get_functiondef(v_proc.oid);
    EXCEPTION WHEN OTHERS THEN
      CONTINUE;
    END;

    FOR v_rec IN
      SELECT lower(btrim(coalesce(m[1], ''))) AS tbl
      FROM pg_catalog.regexp_matches(
        coalesce(v_fn_def, ''),
        '(?:insert\s+into|update|from)\s+(?:public\.)?"?([a-z_][a-z0-9_]*)"?',
        'gi'
      ) AS m
    LOOP
      v_tbl := v_rec.tbl;
      CONTINUE WHEN v_tbl = '' OR v_tbl = ANY(v_excluded);

      SELECT c.oid INTO v_relid
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname = v_tbl
        AND c.relkind IN ('r', 'p')
      LIMIT 1;

      IF v_relid IS NOT NULL
         AND EXISTS (
           SELECT 1 FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = v_relid AND a.attnum > 0 AND NOT a.attisdropped
             AND a.attname IN ('tanggal_mulai', 'start_date', 'tgl_mulai')
         )
         AND EXISTS (
           SELECT 1 FROM pg_catalog.pg_attribute a
           WHERE a.attrelid = v_relid AND a.attnum > 0 AND NOT a.attisdropped
             AND a.attname IN ('tanggal_selesai', 'end_date', 'tgl_selesai')
         ) THEN
        RETURN v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  -- 1c. Fallback pemindaian struktur kolom di seluruh tabel dasar schema public
  SELECT c.relname INTO v_tbl
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public'
    AND c.relkind IN ('r', 'p')
    AND c.relname <> ALL(v_excluded)
    AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
        AND a.attname IN ('tanggal_mulai', 'start_date', 'tgl_mulai')
    )
    AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
        AND a.attname IN ('tanggal_selesai', 'end_date', 'tgl_selesai')
    )
    AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
        AND a.attname IN ('kode_cuti', 'kode', 'time_off_code', 'status_atasan', 'manager_status', 'alasan')
    )
  ORDER BY (c.relname ~* '(cuti|time.?off|leave|izin|permohonan|pengajuan)') DESC, c.relname
  LIMIT 1;

  RETURN coalesce(v_tbl, '');
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cuti_table_name() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_cuti_table_name() TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_cuti_schema_info()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_tbl text := public.rh_cuti_table_name();
  v_relid oid;
  v_cols text[];
  v_pick text;
  v_id_col text := '';
  v_emp_col text := '';
  v_kode_col text := '';
  v_start_col text := '';
  v_end_col text := '';
  v_days_col text := '';
  v_sa_col text := '';
  v_sh_col text := '';
  v_st_col text := '';
  v_al_col text := '';
BEGIN
  IF v_tbl = '' THEN
    RETURN jsonb_build_object('table', '');
  END IF;

  SELECT c.oid INTO v_relid
  FROM pg_catalog.pg_class c
  JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = v_tbl AND c.relkind IN ('r', 'p')
  LIMIT 1;

  IF v_relid IS NULL THEN
    RETURN jsonb_build_object('table', '');
  END IF;

  SELECT coalesce(array_agg(a.attname), '{}'::text[]) INTO v_cols
  FROM pg_catalog.pg_attribute a
  WHERE a.attrelid = v_relid AND a.attnum > 0 AND NOT a.attisdropped;

  FOREACH v_pick IN ARRAY ARRAY['id', 'request_id', 'cuti_id'] LOOP
    IF v_pick = ANY(v_cols) THEN v_id_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['employee_id', 'nik'] LOOP
    IF v_pick = ANY(v_cols) THEN v_emp_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['kode_cuti', 'kode', 'time_off_code'] LOOP
    IF v_pick = ANY(v_cols) THEN v_kode_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['tanggal_mulai', 'start_date', 'tgl_mulai'] LOOP
    IF v_pick = ANY(v_cols) THEN v_start_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['tanggal_selesai', 'end_date', 'tgl_selesai'] LOOP
    IF v_pick = ANY(v_cols) THEN v_end_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['total_hari', 'days', 'total_days'] LOOP
    IF v_pick = ANY(v_cols) THEN v_days_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['status_atasan', 'manager_status'] LOOP
    IF v_pick = ANY(v_cols) THEN v_sa_col := v_pick; EXIT; END IF;
  END LOOP;
  FOREACH v_pick IN ARRAY ARRAY['status_hr', 'hr_status', 'superadmin_status'] LOOP
    IF v_pick = ANY(v_cols) THEN v_sh_col := v_pick; EXIT; END IF;
  END LOOP;
  IF 'status' = ANY(v_cols) THEN
    v_st_col := 'status';
  END IF;
  FOREACH v_pick IN ARRAY ARRAY['approval_line_id', 'atasan_id', 'manager_employee_id'] LOOP
    IF v_pick = ANY(v_cols) THEN v_al_col := v_pick; EXIT; END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'table', v_tbl,
    'id_col', coalesce(nullif(v_id_col, ''), 'id'),
    'emp_col', coalesce(nullif(v_emp_col, ''), 'employee_id'),
    'kode_col', v_kode_col,
    'start_col', coalesce(nullif(v_start_col, ''), 'tanggal_mulai'),
    'end_col', coalesce(nullif(v_end_col, ''), 'tanggal_selesai'),
    'days_col', v_days_col,
    'status_atasan_col', v_sa_col,
    'status_hr_col', v_sh_col,
    'status_col', v_st_col,
    'approval_line_col', v_al_col
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cuti_schema_info() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_cuti_schema_info() TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_cuti_quota_table_name()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_cand text;
  v_relid oid;
BEGIN
  FOREACH v_cand IN ARRAY ARRAY[
    'cuti_tahunan', 'kuota_cuti', 'saldo_cuti', 'jatah_cuti',
    'leave_balances', 'leave_quotas', 'karyawan_cuti'
  ] LOOP
    SELECT c.oid INTO v_relid
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_cand AND c.relkind IN ('r', 'p')
    LIMIT 1;
    IF v_relid IS NOT NULL THEN
      RETURN v_cand;
    END IF;
  END LOOP;
  RETURN '';
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cuti_quota_table_name() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_cuti_quota_table_name() TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_reimbursement_table_name()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_cand text;
  v_relid oid;
  v_proc record;
  v_fn_def text;
  v_rec record;
  v_tbl text;
  v_excluded text[] := ARRAY[
    'karyawan', 'karyawan_users', 'absensi', 'lokasi_kantor', 'settings',
    'reimbursement_limits', 'hr_reimbursement_limits', 'rh_app_rules',
    'hr_app_rules', 'hris_feature_migrations'
  ];
BEGIN
  FOREACH v_cand IN ARRAY ARRAY[
    'reimbursement_requests', 'reimbursements', 'reimbursement',
    'pengajuan_reimbursement', 'reimburse', 'klaim_reimbursement'
  ] LOOP
    SELECT c.oid INTO v_relid
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_cand AND c.relkind IN ('r', 'p')
    LIMIT 1;
    IF v_relid IS NOT NULL THEN
      RETURN v_cand;
    END IF;
  END LOOP;

  FOR v_proc IN
    SELECT p.oid
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prokind IN ('f', 'p')
      AND p.proname !~ '^rh_'
      AND p.proname ~* 'reimbursement'
  LOOP
    BEGIN
      v_fn_def := pg_catalog.pg_get_functiondef(v_proc.oid);
    EXCEPTION WHEN OTHERS THEN
      CONTINUE;
    END;
    FOR v_rec IN
      SELECT lower(btrim(coalesce(m[1], ''))) AS tbl
      FROM pg_catalog.regexp_matches(
        coalesce(v_fn_def, ''),
        '(?:insert\s+into|update|from)\s+(?:public\.)?"?([a-z_][a-z0-9_]*)"?',
        'gi'
      ) AS m
    LOOP
      v_tbl := v_rec.tbl;
      CONTINUE WHEN v_tbl = '' OR v_tbl = ANY(v_excluded);
      SELECT c.oid INTO v_relid
      FROM pg_catalog.pg_class c
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = v_tbl AND c.relkind IN ('r', 'p')
      LIMIT 1;
      IF v_relid IS NOT NULL AND v_tbl ~* 'reimb' THEN
        RETURN v_tbl;
      END IF;
    END LOOP;
  END LOOP;

  RETURN '';
END;
$$;

REVOKE ALL ON FUNCTION public.rh_reimbursement_table_name() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_reimbursement_table_name() TO anon, authenticated, service_role;

-- 2. Tambahkan kolom pembatalan & izinkan status 'DIBATALKAN' pada tabel Time Off
--    aktual serta tabel Reimbursement secara idempoten.
DO $$
DECLARE
  v_con record;
  v_cuti_info jsonb := public.rh_cuti_schema_info();
  v_cuti_tbl text := coalesce(v_cuti_info->>'table', '');
  v_sa_col text := coalesce(v_cuti_info->>'status_atasan_col', '');
  v_sh_col text := coalesce(v_cuti_info->>'status_hr_col', '');
  v_st_col text := coalesce(v_cuti_info->>'status_col', '');
  v_reim_tbl text := public.rh_reimbursement_table_name();
  v_all_tables text;
BEGIN
  IF v_cuti_tbl = '' THEN
    SELECT coalesce(string_agg(c.relname, ', ' ORDER BY c.relname), '(kosong)')
    INTO v_all_tables
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p');
    RAISE EXCEPTION 'Tabel pengajuan Time Off tidak ditemukan di schema public. Daftar tabel yang ada: %', v_all_tables;
  END IF;

  EXECUTE format($fmt$
    ALTER TABLE public.%I
      ADD COLUMN IF NOT EXISTS cancel_status text,
      ADD COLUMN IF NOT EXISTS cancel_reason text,
      ADD COLUMN IF NOT EXISTS cancel_requested_at timestamp with time zone,
      ADD COLUMN IF NOT EXISTS cancel_atasan_by text,
      ADD COLUMN IF NOT EXISTS cancel_atasan_at timestamp with time zone,
      ADD COLUMN IF NOT EXISTS cancel_atasan_note text,
      ADD COLUMN IF NOT EXISTS cancel_hr_by text,
      ADD COLUMN IF NOT EXISTS cancel_hr_at timestamp with time zone,
      ADD COLUMN IF NOT EXISTS cancel_hr_note text,
      ADD COLUMN IF NOT EXISTS cancelled_at timestamp with time zone
  $fmt$, v_cuti_tbl);

  FOR v_con IN
    SELECT c.conname
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = format('public.%I', v_cuti_tbl)::regclass
      AND c.contype = 'c'
      AND (
        pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%status_atasan%'
        OR pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%manager_status%'
        OR pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%status_hr%'
        OR pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%hr_status%'
        OR pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%cancel_status%'
        OR (v_st_col <> '' AND pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%status%')
      )
  LOOP
    EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I', v_cuti_tbl, v_con.conname);
  END LOOP;

  IF v_sa_col <> '' THEN
    EXECUTE format($fmt$
      ALTER TABLE public.%I
        ADD CONSTRAINT %I CHECK (upper(coalesce(nullif(btrim(%I::text), ''), 'PENDING')) IN ('PENDING', 'PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'APPROVED', 'REJECTED', 'DIBATALKAN', 'CANCELLED')) NOT VALID
    $fmt$, v_cuti_tbl, v_cuti_tbl || '_status_atasan_check', v_sa_col);
  END IF;

  IF v_sh_col <> '' THEN
    EXECUTE format($fmt$
      ALTER TABLE public.%I
        ADD CONSTRAINT %I CHECK (upper(coalesce(nullif(btrim(%I::text), ''), 'PENDING')) IN ('PENDING', 'PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'APPROVED', 'REJECTED', 'DIBATALKAN', 'CANCELLED')) NOT VALID
    $fmt$, v_cuti_tbl, v_cuti_tbl || '_status_hr_check', v_sh_col);
  END IF;

  IF v_st_col <> '' THEN
    EXECUTE format($fmt$
      ALTER TABLE public.%I
        ADD CONSTRAINT %I CHECK (upper(coalesce(nullif(btrim(%I::text), ''), 'PENDING_ATASAN')) IN ('PENDING', 'PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'APPROVED', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DITOLAK', 'REJECTED', 'DIBATALKAN', 'CANCELLED')) NOT VALID
    $fmt$, v_cuti_tbl, v_cuti_tbl || '_status_check', v_st_col);
  END IF;

  EXECUTE format($fmt$
    ALTER TABLE public.%I
      ADD CONSTRAINT %I CHECK (cancel_status IS NULL OR upper(cancel_status) IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK')) NOT VALID
  $fmt$, v_cuti_tbl, v_cuti_tbl || '_cancel_status_check');

  IF v_reim_tbl <> '' THEN
    EXECUTE format($fmt$
      ALTER TABLE public.%I
        ADD COLUMN IF NOT EXISTS cancel_status text,
        ADD COLUMN IF NOT EXISTS cancel_reason text,
        ADD COLUMN IF NOT EXISTS cancel_requested_at timestamp with time zone,
        ADD COLUMN IF NOT EXISTS cancel_atasan_by text,
        ADD COLUMN IF NOT EXISTS cancel_atasan_at timestamp with time zone,
        ADD COLUMN IF NOT EXISTS cancel_atasan_note text,
        ADD COLUMN IF NOT EXISTS cancel_hr_by text,
        ADD COLUMN IF NOT EXISTS cancel_hr_at timestamp with time zone,
        ADD COLUMN IF NOT EXISTS cancel_hr_note text,
        ADD COLUMN IF NOT EXISTS cancelled_at timestamp with time zone
    $fmt$, v_reim_tbl);

    FOR v_con IN
      SELECT c.conname
      FROM pg_catalog.pg_constraint c
      WHERE c.conrelid = format('public.%I', v_reim_tbl)::regclass
        AND c.contype = 'c'
        AND (
          pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%status%'
          OR pg_catalog.pg_get_constraintdef(c.oid) ILIKE '%cancel_status%'
        )
    LOOP
      EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I', v_reim_tbl, v_con.conname);
    END LOOP;

    IF EXISTS (
      SELECT 1
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public' AND c.relname = v_reim_tbl AND c.relkind IN ('r', 'p')
        AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'status'
    ) THEN
      EXECUTE format($fmt$
        ALTER TABLE public.%I
          ADD CONSTRAINT %I CHECK (upper(coalesce(nullif(btrim(status::text), ''), 'PENDING_ATASAN')) IN ('PENDING', 'PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'APPROVED', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DITOLAK', 'REJECTED', 'DIBATALKAN', 'CANCELLED')) NOT VALID
      $fmt$, v_reim_tbl, v_reim_tbl || '_status_check');
    END IF;

    EXECUTE format($fmt$
      ALTER TABLE public.%I
        ADD CONSTRAINT %I CHECK (cancel_status IS NULL OR upper(cancel_status) IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK')) NOT VALID
    $fmt$, v_reim_tbl, v_reim_tbl || '_cancel_status_check');
  END IF;
END $$;

-- 3. Trigger anti-overlap Time Off:
--    Tidak boleh ada Time Off berbeda / ganda di hari yang sama ketika status
--    pengajuan sebelumnya masih aktif (bukan DITOLAK / DIBATALKAN).
CREATE OR REPLACE FUNCTION public.rh_prevent_cuti_overlap()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_info jsonb := public.rh_cuti_schema_info();
  v_tbl text := coalesce(v_info->>'table', '');
  v_id_col text := coalesce(nullif(v_info->>'id_col', ''), 'id');
  v_emp_col text := coalesce(nullif(v_info->>'emp_col', ''), 'employee_id');
  v_kode_col text := coalesce(v_info->>'kode_col', '');
  v_start_col text := coalesce(nullif(v_info->>'start_col', ''), 'tanggal_mulai');
  v_end_col text := coalesce(nullif(v_info->>'end_col', ''), 'tanggal_selesai');
  v_sa_col text := coalesce(v_info->>'status_atasan_col', '');
  v_sh_col text := coalesce(v_info->>'status_hr_col', '');
  v_st_col text := coalesce(v_info->>'status_col', '');
  v_new jsonb := to_jsonb(NEW);
  v_emp_val text := upper(btrim(coalesce(v_new->>v_emp_col, '')));
  v_start_val text := btrim(coalesce(v_new->>v_start_col, ''));
  v_end_val text := btrim(coalesce(v_new->>v_end_col, ''));
  v_id_val text := btrim(coalesce(v_new->>v_id_col, ''));
  v_status_filters text := '1=1';
  v_kode_expr text := '''Time Off''::text';
  v_conflict jsonb;
BEGIN
  IF v_tbl = '' OR v_emp_val = '' OR v_start_val = '' OR v_end_val = '' THEN
    RETURN NEW;
  END IF;

  IF v_kode_col <> '' THEN
    v_kode_expr := format('coalesce(%I::text, ''Time Off'')', v_kode_col);
  END IF;

  IF v_sa_col <> '' THEN
    v_status_filters := v_status_filters || format(
      ' AND upper(coalesce(%I::text, ''PENDING'')) NOT IN (''DITOLAK'', ''DITOLAK_ATASAN'', ''DITOLAK_HR'', ''REJECTED'', ''DIBATALKAN'', ''CANCELLED'')',
      v_sa_col
    );
  END IF;
  IF v_sh_col <> '' THEN
    v_status_filters := v_status_filters || format(
      ' AND upper(coalesce(%I::text, ''PENDING'')) NOT IN (''DITOLAK'', ''DITOLAK_ATASAN'', ''DITOLAK_HR'', ''REJECTED'', ''DIBATALKAN'', ''CANCELLED'')',
      v_sh_col
    );
  END IF;
  IF v_st_col <> '' THEN
    v_status_filters := v_status_filters || format(
      ' AND upper(coalesce(%I::text, ''PENDING'')) NOT IN (''DITOLAK'', ''DITOLAK_ATASAN'', ''DITOLAK_HR'', ''REJECTED'', ''DIBATALKAN'', ''CANCELLED'')',
      v_st_col
    );
  END IF;

  EXECUTE format($fmt$
    SELECT jsonb_build_object(
      'id', %I::text,
      'kode', %s,
      'mulai', to_char(%I::date, 'YYYY-MM-DD'),
      'selesai', to_char(%I::date, 'YYYY-MM-DD')
    )
    FROM public.%I
    WHERE upper(btrim(coalesce(%I::text, ''))) = $1
      AND ($2 = '' OR %I::text <> $2)
      AND %I IS NOT NULL
      AND %I IS NOT NULL
      AND upper(coalesce(cancel_status, '')) <> 'DISETUJUI'
      AND %s
      AND daterange(least(%I::date, %I::date), greatest(%I::date, %I::date), '[]')
          && daterange(least($3::date, $4::date), greatest($3::date, $4::date), '[]')
    LIMIT 1
  $fmt$,
    v_id_col, v_kode_expr, v_start_col, v_end_col,
    v_tbl, v_emp_col, v_id_col, v_start_col, v_end_col, v_status_filters,
    v_start_col, v_end_col, v_start_col, v_end_col
  )
  INTO v_conflict
  USING v_emp_val, (CASE WHEN TG_OP = 'INSERT' THEN '' ELSE v_id_val END), v_start_val, v_end_val;

  IF v_conflict IS NOT NULL THEN
    RAISE EXCEPTION 'Pengajuan Time Off bertabrakan dengan pengajuan % (% s/d %) yang masih aktif/disetujui.',
      coalesce(v_conflict->>'kode', 'Time Off'),
      coalesce(v_conflict->>'mulai', ''),
      coalesce(v_conflict->>'selesai', '')
      USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END;
$$;

DO $$
DECLARE
  v_cuti_tbl text := public.rh_cuti_table_name();
BEGIN
  IF v_cuti_tbl <> '' THEN
    EXECUTE format('DROP TRIGGER IF EXISTS rh_trg_prevent_cuti_overlap ON public.%I', v_cuti_tbl);
    EXECUTE format(
      'CREATE TRIGGER rh_trg_prevent_cuti_overlap BEFORE INSERT ON public.%I FOR EACH ROW EXECUTE FUNCTION public.rh_prevent_cuti_overlap()',
      v_cuti_tbl
    );
  END IF;
END $$;

-- 4. Helper internal penyelesaian id atasan karyawan.
CREATE OR REPLACE FUNCTION public.rh_employee_manager_id(p_employee_id text)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
  SELECT upper(btrim(coalesce(k.approval_line_id, '')))
  FROM public.karyawan k
  WHERE upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(p_employee_id, '')))
  LIMIT 1;
$$;

-- 5. RPC Pembatalan Langsung Time Off (status belum final disetujui & belum ditolak).
CREATE OR REPLACE FUNCTION public.rh_cancel_cuti_request(
  p_token text,
  p_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_info jsonb := public.rh_cuti_schema_info();
  v_tbl text := coalesce(v_info->>'table', '');
  v_id_col text := coalesce(nullif(v_info->>'id_col', ''), 'id');
  v_emp_col text := coalesce(nullif(v_info->>'emp_col', ''), 'employee_id');
  v_sa_col text := coalesce(v_info->>'status_atasan_col', '');
  v_sh_col text := coalesce(v_info->>'status_hr_col', '');
  v_st_col text := coalesce(v_info->>'status_col', '');
  v_target_id text := btrim(coalesce(p_id, ''));
  v_row jsonb;
  v_owner text;
  v_a text;
  v_h text;
  v_st text;
  v_approved boolean := false;
  v_set_parts text[] := ARRAY[]::text[];
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;
  IF v_tbl = '' THEN
    RAISE EXCEPTION 'Tabel Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  EXECUTE format('SELECT to_jsonb(r) FROM public.%I r WHERE r.%I::text = $1 LIMIT 1', v_tbl, v_id_col)
    INTO v_row USING v_target_id;

  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_owner := upper(btrim(coalesce(v_row->>v_emp_col, v_row->>'employee_id', v_row->>'nik', '')));
  IF v_owner <> upper(btrim(coalesce(v_emp.employee_id, ''))) THEN
    RAISE EXCEPTION 'Anda hanya dapat membatalkan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_a := CASE WHEN v_sa_col <> '' THEN upper(btrim(coalesce(v_row->>v_sa_col, 'PENDING'))) ELSE '' END;
  v_h := CASE WHEN v_sh_col <> '' THEN upper(btrim(coalesce(v_row->>v_sh_col, 'PENDING'))) ELSE '' END;
  v_st := CASE WHEN v_st_col <> '' THEN upper(btrim(coalesce(v_row->>v_st_col, ''))) ELSE '' END;

  IF v_a IN ('DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'REJECTED', 'DIBATALKAN', 'CANCELLED')
     OR v_h IN ('DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'REJECTED', 'DIBATALKAN', 'CANCELLED')
     OR v_st IN ('DITOLAK', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'REJECTED', 'DIBATALKAN', 'CANCELLED') THEN
    RAISE EXCEPTION 'Pengajuan sudah ditutup atau dibatalkan sebelumnya.' USING ERRCODE = '22023';
  END IF;

  v_approved := (v_sa_col <> '' AND v_sh_col <> '' AND v_a IN ('DISETUJUI', 'APPROVED') AND v_h IN ('DISETUJUI', 'APPROVED'))
             OR (v_st IN ('DISETUJUI', 'APPROVED'));

  IF v_approved THEN
    RAISE EXCEPTION 'Pengajuan yang sudah disetujui harus melalui Ajukan Pembatalan.' USING ERRCODE = '22023';
  END IF;

  IF v_sa_col <> '' THEN
    v_set_parts := array_append(v_set_parts, format('%I = %L', v_sa_col, 'DIBATALKAN'));
  END IF;
  IF v_sh_col <> '' THEN
    v_set_parts := array_append(v_set_parts, format('%I = %L', v_sh_col, 'DIBATALKAN'));
  END IF;
  IF v_st_col <> '' THEN
    v_set_parts := array_append(v_set_parts, format('%I = %L', v_st_col, 'DIBATALKAN'));
  END IF;
  v_set_parts := array_append(v_set_parts, 'cancelled_at = now()');

  EXECUTE format('UPDATE public.%I SET %s WHERE %I::text = $1', v_tbl, array_to_string(v_set_parts, ', '), v_id_col)
    USING v_target_id;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row->>v_id_col,
    'status', 'DIBATALKAN',
    'message', 'Pengajuan Time Off berhasil dibatalkan.'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cancel_cuti_request(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_cancel_cuti_request(text, text) TO anon, authenticated, service_role;

-- 6. RPC Ajukan Pembatalan Time Off yang sudah DISETUJUI.
CREATE OR REPLACE FUNCTION public.rh_request_cuti_cancellation(
  p_token text,
  p_id text,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_info jsonb := public.rh_cuti_schema_info();
  v_tbl text := coalesce(v_info->>'table', '');
  v_id_col text := coalesce(nullif(v_info->>'id_col', ''), 'id');
  v_emp_col text := coalesce(nullif(v_info->>'emp_col', ''), 'employee_id');
  v_sa_col text := coalesce(v_info->>'status_atasan_col', '');
  v_sh_col text := coalesce(v_info->>'status_hr_col', '');
  v_st_col text := coalesce(v_info->>'status_col', '');
  v_target_id text := btrim(coalesce(p_id, ''));
  v_reason text := regexp_replace(btrim(coalesce(p_reason, '')), '\s+', ' ', 'g');
  v_row jsonb;
  v_owner text;
  v_a text;
  v_h text;
  v_st text;
  v_approved boolean := false;
  v_mgr text;
  v_next_stage text := 'PENDING_ATASAN';
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;
  IF char_length(v_reason) < 3 THEN
    RAISE EXCEPTION 'Alasan pembatalan minimal 3 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_tbl = '' THEN
    RAISE EXCEPTION 'Tabel Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  EXECUTE format('SELECT to_jsonb(r) FROM public.%I r WHERE r.%I::text = $1 LIMIT 1', v_tbl, v_id_col)
    INTO v_row USING v_target_id;

  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_owner := upper(btrim(coalesce(v_row->>v_emp_col, v_row->>'employee_id', v_row->>'nik', '')));
  IF v_owner <> upper(btrim(coalesce(v_emp.employee_id, ''))) THEN
    RAISE EXCEPTION 'Anda hanya dapat mengajukan pembatalan untuk pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_a := CASE WHEN v_sa_col <> '' THEN upper(btrim(coalesce(v_row->>v_sa_col, 'PENDING'))) ELSE '' END;
  v_h := CASE WHEN v_sh_col <> '' THEN upper(btrim(coalesce(v_row->>v_sh_col, 'PENDING'))) ELSE '' END;
  v_st := CASE WHEN v_st_col <> '' THEN upper(btrim(coalesce(v_row->>v_st_col, ''))) ELSE '' END;

  v_approved := (v_sa_col <> '' AND v_sh_col <> '' AND v_a IN ('DISETUJUI', 'APPROVED') AND v_h IN ('DISETUJUI', 'APPROVED'))
             OR (v_st IN ('DISETUJUI', 'APPROVED'));

  IF NOT v_approved THEN
    RAISE EXCEPTION 'Hanya pengajuan yang sudah disetujui yang dapat diajukan pembatalan.' USING ERRCODE = '22023';
  END IF;

  IF upper(coalesce(v_row->>'cancel_status', '')) IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Permintaan pembatalan untuk pengajuan ini sedang diproses.' USING ERRCODE = '22023';
  END IF;

  v_mgr := public.rh_employee_manager_id(v_owner);
  IF coalesce(v_mgr, '') = '' THEN
    v_next_stage := 'PENDING_HR';
  END IF;

  EXECUTE format($fmt$
    UPDATE public.%I
    SET cancel_status = $2,
        cancel_reason = $3,
        cancel_requested_at = now(),
        cancel_atasan_by = NULL,
        cancel_atasan_at = NULL,
        cancel_atasan_note = NULL,
        cancel_hr_by = NULL,
        cancel_hr_at = NULL,
        cancel_hr_note = NULL
    WHERE %I::text = $1
  $fmt$, v_tbl, v_id_col) USING v_target_id, v_next_stage, v_reason;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row->>v_id_col,
    'cancelStatus', v_next_stage,
    'message', 'Permintaan pembatalan Time Off terkirim dan menunggu persetujuan.'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_request_cuti_cancellation(text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_request_cuti_cancellation(text, text, text) TO anon, authenticated, service_role;

-- 7. RPC Persetujuan Pembatalan Time Off (2 tahap: ATASAN -> SUPERADMIN/HR, dukung delegasi).
CREATE OR REPLACE FUNCTION public.rh_process_cuti_cancellation(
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
  v_info jsonb := public.rh_cuti_schema_info();
  v_tbl text := coalesce(v_info->>'table', '');
  v_id_col text := coalesce(nullif(v_info->>'id_col', ''), 'id');
  v_emp_col text := coalesce(nullif(v_info->>'emp_col', ''), 'employee_id');
  v_kode_col text := coalesce(v_info->>'kode_col', '');
  v_start_col text := coalesce(nullif(v_info->>'start_col', ''), 'tanggal_mulai');
  v_end_col text := coalesce(nullif(v_info->>'end_col', ''), 'tanggal_selesai');
  v_days_col text := coalesce(v_info->>'days_col', '');
  v_sa_col text := coalesce(v_info->>'status_atasan_col', '');
  v_sh_col text := coalesce(v_info->>'status_hr_col', '');
  v_st_col text := coalesce(v_info->>'status_col', '');
  v_al_col text := coalesce(v_info->>'approval_line_col', '');
  v_target_id text := btrim(coalesce(p_id, ''));
  v_row jsonb;
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_actor_name text;
  v_role text;
  v_requester text;
  v_mgr text;
  v_delegators text[] := '{}'::text[];
  v_is_super boolean := false;
  v_cstatus text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_set_parts text[] := ARRAY[]::text[];
  v_kode text;
  v_start_text text;
  v_end_text text;
  v_year integer;
  v_days numeric := 0;
  v_quota_tbl text := '';
  v_q_relid oid;
  v_q_cols text[];
  v_q_emp_col text := '';
  v_q_year_col text := '';
  v_q_sisa_col text := '';
  v_q_used_col text := '';
  v_q_pick text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_actor_name := coalesce(nullif(btrim(v_emp.nama), ''), v_actor);
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  IF v_role = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;
  IF v_action NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Tindakan persetujuan tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF v_action = 'REJECT' AND v_note = '' THEN
    RAISE EXCEPTION 'Isi catatan penolakan pembatalan.' USING ERRCODE = '22023';
  END IF;
  IF v_tbl = '' THEN
    RAISE EXCEPTION 'Tabel Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  EXECUTE format('SELECT to_jsonb(r) FROM public.%I r WHERE r.%I::text = $1 LIMIT 1', v_tbl, v_id_col)
    INTO v_row USING v_target_id;

  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_requester := upper(btrim(coalesce(v_row->>v_emp_col, v_row->>'employee_id', v_row->>'nik', '')));
  IF v_requester = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses persetujuan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_cstatus := upper(btrim(coalesce(v_row->>'cancel_status', '')));
  IF v_cstatus NOT IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Pengajuan ini tidak sedang menunggu persetujuan pembatalan.' USING ERRCODE = '22023';
  END IF;

  IF to_regprocedure('public.rh_delegators_for_actor(text, date)') IS NOT NULL THEN
    v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  END IF;
  v_is_super := (v_role = 'SUPERADMIN')
    OR (to_regprocedure('public.rh_actor_has_superadmin_delegation(text, date)') IS NOT NULL
        AND public.rh_actor_has_superadmin_delegation(v_actor, v_today));

  v_mgr := upper(btrim(coalesce(
    CASE WHEN v_al_col <> '' THEN nullif(v_row->>v_al_col, '') ELSE NULL END,
    public.rh_employee_manager_id(v_requester),
    ''
  )));

  IF v_cstatus = 'PENDING_ATASAN' THEN
    IF NOT (v_mgr <> '' AND (v_actor = v_mgr OR v_mgr = ANY(v_delegators))) THEN
      RAISE EXCEPTION 'Anda bukan atasan atau penerima delegasi yang berwenang.' USING ERRCODE = '42501';
    END IF;
    IF v_action = 'APPROVE' THEN
      EXECUTE format($fmt$
        UPDATE public.%I
        SET cancel_status = 'PENDING_HR',
            cancel_atasan_by = $2,
            cancel_atasan_at = now(),
            cancel_atasan_note = $3
        WHERE %I::text = $1
      $fmt$, v_tbl, v_id_col) USING v_target_id, v_actor_name, v_note;
      RETURN jsonb_build_object('ok', true, 'id', v_row->>v_id_col, 'cancelStatus', 'PENDING_HR', 'message', 'Pembatalan disetujui atasan, diteruskan ke Superadmin.');
    ELSE
      EXECUTE format($fmt$
        UPDATE public.%I
        SET cancel_status = 'DITOLAK',
            cancel_atasan_by = $2,
            cancel_atasan_at = now(),
            cancel_atasan_note = $3
        WHERE %I::text = $1
      $fmt$, v_tbl, v_id_col) USING v_target_id, v_actor_name, v_note;
      RETURN jsonb_build_object('ok', true, 'id', v_row->>v_id_col, 'cancelStatus', 'DITOLAK', 'message', 'Permintaan pembatalan ditolak oleh atasan.');
    END IF;
  END IF;

  IF NOT v_is_super THEN
    RAISE EXCEPTION 'Hanya Superadmin (atau penerima delegasi Superadmin) yang dapat memproses tahap akhir.' USING ERRCODE = '42501';
  END IF;

  IF v_action = 'APPROVE' THEN
    v_set_parts := ARRAY[
      'cancel_status = ''DISETUJUI''',
      'cancel_hr_by = $2',
      'cancel_hr_at = now()',
      'cancel_hr_note = $3',
      'cancelled_at = now()'
    ];
    IF v_sa_col <> '' THEN
      v_set_parts := array_append(v_set_parts, format('%I = %L', v_sa_col, 'DIBATALKAN'));
    END IF;
    IF v_sh_col <> '' THEN
      v_set_parts := array_append(v_set_parts, format('%I = %L', v_sh_col, 'DIBATALKAN'));
    END IF;
    IF v_st_col <> '' THEN
      v_set_parts := array_append(v_set_parts, format('%I = %L', v_st_col, 'DIBATALKAN'));
    END IF;

    EXECUTE format('UPDATE public.%I SET %s WHERE %I::text = $1', v_tbl, array_to_string(v_set_parts, ', '), v_id_col)
      USING v_target_id, v_actor_name, v_note;

    v_kode := upper(btrim(coalesce(
      CASE WHEN v_kode_col <> '' THEN v_row->>v_kode_col ELSE NULL END,
      v_row->>'kode_cuti', v_row->>'kode', v_row->>'time_off_code', ''
    )));
    v_start_text := btrim(coalesce(v_row->>v_start_col, v_row->>'tanggal_mulai', v_row->>'start_date', ''));
    v_end_text := btrim(coalesce(v_row->>v_end_col, v_row->>'tanggal_selesai', v_row->>'end_date', ''));

    IF v_kode = 'CT' AND v_start_text <> '' THEN
      v_quota_tbl := public.rh_cuti_quota_table_name();
      IF v_quota_tbl <> '' THEN
        v_year := extract(year FROM v_start_text::date)::integer;
        IF v_days_col <> '' AND coalesce(v_row->>v_days_col, '') ~ '^\d+(\.\d+)?$' THEN
          v_days := (v_row->>v_days_col)::numeric;
        ELSIF v_end_text <> '' THEN
          v_days := greatest(0, (v_end_text::date - v_start_text::date) + 1);
        END IF;

        IF v_days > 0 THEN
          SELECT c.oid INTO v_q_relid
          FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname = 'public' AND c.relname = v_quota_tbl AND c.relkind IN ('r', 'p')
          LIMIT 1;

          IF v_q_relid IS NOT NULL THEN
            SELECT coalesce(array_agg(a.attname), '{}'::text[]) INTO v_q_cols
            FROM pg_catalog.pg_attribute a
            WHERE a.attrelid = v_q_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attgenerated = '';

            FOREACH v_q_pick IN ARRAY ARRAY['employee_id', 'nik'] LOOP
              IF v_q_pick = ANY(v_q_cols) THEN v_q_emp_col := v_q_pick; EXIT; END IF;
            END LOOP;
            FOREACH v_q_pick IN ARRAY ARRAY['tahun', 'year'] LOOP
              IF v_q_pick = ANY(v_q_cols) THEN v_q_year_col := v_q_pick; EXIT; END IF;
            END LOOP;
            FOREACH v_q_pick IN ARRAY ARRAY['sisa', 'remaining', 'kuota_sisa'] LOOP
              IF v_q_pick = ANY(v_q_cols) THEN v_q_sisa_col := v_q_pick; EXIT; END IF;
            END LOOP;
            FOREACH v_q_pick IN ARRAY ARRAY['terpakai', 'used'] LOOP
              IF v_q_pick = ANY(v_q_cols) THEN v_q_used_col := v_q_pick; EXIT; END IF;
            END LOOP;

            IF v_q_emp_col <> '' AND v_q_year_col <> '' THEN
              IF v_q_sisa_col <> '' THEN
                EXECUTE format(
                  'UPDATE public.%I SET %I = coalesce(%I, 0) + $3 WHERE upper(btrim(coalesce(%I::text, ''''))) = $1 AND %I::integer = $2',
                  v_quota_tbl, v_q_sisa_col, v_q_sisa_col, v_q_emp_col, v_q_year_col
                ) USING v_requester, v_year, v_days;
              ELSIF v_q_used_col <> '' THEN
                EXECUTE format(
                  'UPDATE public.%I SET %I = greatest(0, coalesce(%I, 0) - $3) WHERE upper(btrim(coalesce(%I::text, ''''))) = $1 AND %I::integer = $2',
                  v_quota_tbl, v_q_used_col, v_q_used_col, v_q_emp_col, v_q_year_col
                ) USING v_requester, v_year, v_days;
              END IF;
            END IF;
          END IF;
        END IF;
      END IF;
    END IF;

    RETURN jsonb_build_object('ok', true, 'id', v_row->>v_id_col, 'cancelStatus', 'DISETUJUI', 'status', 'DIBATALKAN', 'message', 'Pembatalan Time Off disetujui.');
  ELSE
    EXECUTE format($fmt$
      UPDATE public.%I
      SET cancel_status = 'DITOLAK',
          cancel_hr_by = $2,
          cancel_hr_at = now(),
          cancel_hr_note = $3
      WHERE %I::text = $1
    $fmt$, v_tbl, v_id_col) USING v_target_id, v_actor_name, v_note;
    RETURN jsonb_build_object('ok', true, 'id', v_row->>v_id_col, 'cancelStatus', 'DITOLAK', 'message', 'Permintaan pembatalan Time Off ditolak.');
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_process_cuti_cancellation(text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_process_cuti_cancellation(text, text, text, text) TO anon, authenticated, service_role;

-- 8. RPC Pembatalan Langsung Reimbursement (belum final disetujui).
CREATE OR REPLACE FUNCTION public.rh_cancel_reimbursement_request(
  p_token text,
  p_id text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_tbl text := public.rh_reimbursement_table_name();
  v_row jsonb;
  v_status text;
  v_owner text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;
  IF v_tbl = '' THEN
    RAISE EXCEPTION 'Tabel reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  EXECUTE format('SELECT to_jsonb(r) FROM public.%I r WHERE r.id::text = $1 LIMIT 1', v_tbl)
    INTO v_row USING btrim(coalesce(p_id, ''));
  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Pengajuan Reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_owner := upper(btrim(coalesce(v_row->>'employee_id', v_row->>'nik', '')));
  IF v_owner <> upper(btrim(coalesce(v_emp.employee_id, ''))) THEN
    RAISE EXCEPTION 'Anda hanya dapat membatalkan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_status := upper(btrim(coalesce(v_row->>'status', '')));
  IF v_status NOT IN ('PENDING_ATASAN', 'PENDING_HR', 'PENDING') THEN
    RAISE EXCEPTION 'Hanya pengajuan yang belum disetujui yang dapat langsung dibatalkan.' USING ERRCODE = '22023';
  END IF;

  EXECUTE format('UPDATE public.%I SET status = $2, cancelled_at = now() WHERE id::text = $1', v_tbl)
    USING btrim(coalesce(p_id, '')), 'DIBATALKAN';

  RETURN jsonb_build_object('ok', true, 'id', p_id, 'status', 'DIBATALKAN', 'message', 'Pengajuan Reimbursement berhasil dibatalkan.');
END;
$$;

REVOKE ALL ON FUNCTION public.rh_cancel_reimbursement_request(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_cancel_reimbursement_request(text, text) TO anon, authenticated, service_role;

-- 9. RPC Ajukan Pembatalan Reimbursement yang sudah DISETUJUI.
CREATE OR REPLACE FUNCTION public.rh_request_reimbursement_cancellation(
  p_token text,
  p_id text,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_tbl text := public.rh_reimbursement_table_name();
  v_reason text := regexp_replace(btrim(coalesce(p_reason, '')), '\s+', ' ', 'g');
  v_row jsonb;
  v_status text;
  v_cstatus text;
  v_owner text;
  v_mgr text;
  v_next_stage text := 'PENDING_ATASAN';
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;
  IF char_length(v_reason) < 3 THEN
    RAISE EXCEPTION 'Alasan pembatalan minimal 3 karakter.' USING ERRCODE = '22023';
  END IF;
  IF v_tbl = '' THEN
    RAISE EXCEPTION 'Tabel reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  EXECUTE format('SELECT to_jsonb(r) FROM public.%I r WHERE r.id::text = $1 LIMIT 1', v_tbl)
    INTO v_row USING btrim(coalesce(p_id, ''));
  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Pengajuan Reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_owner := upper(btrim(coalesce(v_row->>'employee_id', v_row->>'nik', '')));
  IF v_owner <> upper(btrim(coalesce(v_emp.employee_id, ''))) THEN
    RAISE EXCEPTION 'Anda hanya dapat mengajukan pembatalan untuk pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_status := upper(btrim(coalesce(v_row->>'status', '')));
  IF v_status NOT IN ('DISETUJUI', 'APPROVED') THEN
    RAISE EXCEPTION 'Hanya pengajuan yang sudah disetujui yang dapat diajukan pembatalan.' USING ERRCODE = '22023';
  END IF;

  v_cstatus := upper(btrim(coalesce(v_row->>'cancel_status', '')));
  IF v_cstatus IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Permintaan pembatalan untuk pengajuan ini sedang diproses.' USING ERRCODE = '22023';
  END IF;

  v_mgr := public.rh_employee_manager_id(v_owner);
  IF coalesce(v_mgr, '') = '' THEN
    v_next_stage := 'PENDING_HR';
  END IF;

  EXECUTE format($fmt$
    UPDATE public.%I
    SET cancel_status = $2,
        cancel_reason = $3,
        cancel_requested_at = now(),
        cancel_atasan_by = NULL,
        cancel_atasan_at = NULL,
        cancel_atasan_note = NULL,
        cancel_hr_by = NULL,
        cancel_hr_at = NULL,
        cancel_hr_note = NULL
    WHERE id::text = $1
  $fmt$, v_tbl) USING btrim(coalesce(p_id, '')), v_next_stage, v_reason;

  RETURN jsonb_build_object(
    'ok', true,
    'id', p_id,
    'cancelStatus', v_next_stage,
    'message', 'Permintaan pembatalan Reimbursement terkirim dan menunggu persetujuan.'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_request_reimbursement_cancellation(text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_request_reimbursement_cancellation(text, text, text) TO anon, authenticated, service_role;

-- 10. RPC Persetujuan Pembatalan Reimbursement (2 tahap + delegasi).
CREATE OR REPLACE FUNCTION public.rh_process_reimbursement_cancellation(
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
  v_tbl text := public.rh_reimbursement_table_name();
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_actor_name text;
  v_role text;
  v_row jsonb;
  v_requester text;
  v_mgr text;
  v_delegators text[] := '{}'::text[];
  v_is_super boolean := false;
  v_cstatus text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_actor_name := coalesce(nullif(btrim(v_emp.nama), ''), v_actor);
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  IF v_role = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;
  IF v_action NOT IN ('APPROVE', 'REJECT') THEN
    RAISE EXCEPTION 'Tindakan persetujuan tidak valid.' USING ERRCODE = '22023';
  END IF;
  IF v_action = 'REJECT' AND v_note = '' THEN
    RAISE EXCEPTION 'Isi catatan penolakan pembatalan.' USING ERRCODE = '22023';
  END IF;
  IF v_tbl = '' THEN
    RAISE EXCEPTION 'Tabel reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  EXECUTE format('SELECT to_jsonb(r) FROM public.%I r WHERE r.id::text = $1 LIMIT 1', v_tbl)
    INTO v_row USING btrim(coalesce(p_id, ''));
  IF v_row IS NULL THEN
    RAISE EXCEPTION 'Pengajuan Reimbursement tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_requester := upper(btrim(coalesce(v_row->>'employee_id', v_row->>'nik', '')));
  IF v_requester = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_cstatus := upper(btrim(coalesce(v_row->>'cancel_status', '')));
  IF v_cstatus NOT IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Pengajuan ini tidak sedang menunggu persetujuan pembatalan.' USING ERRCODE = '22023';
  END IF;

  IF to_regprocedure('public.rh_delegators_for_actor(text, date)') IS NOT NULL THEN
    v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  END IF;
  v_is_super := (v_role = 'SUPERADMIN')
    OR (to_regprocedure('public.rh_actor_has_superadmin_delegation(text, date)') IS NOT NULL
        AND public.rh_actor_has_superadmin_delegation(v_actor, v_today));

  v_mgr := upper(btrim(coalesce(v_row->>'approval_line_id', public.rh_employee_manager_id(v_requester), '')));

  IF v_cstatus = 'PENDING_ATASAN' THEN
    IF NOT (v_mgr <> '' AND (v_actor = v_mgr OR v_mgr = ANY(v_delegators))) THEN
      RAISE EXCEPTION 'Anda bukan atasan atau penerima delegasi yang berwenang.' USING ERRCODE = '42501';
    END IF;
    IF v_action = 'APPROVE' THEN
      EXECUTE format($fmt$
        UPDATE public.%I
        SET cancel_status = 'PENDING_HR',
            cancel_atasan_by = $2,
            cancel_atasan_at = now(),
            cancel_atasan_note = $3
        WHERE id::text = $1
      $fmt$, v_tbl) USING btrim(coalesce(p_id, '')), v_actor_name, v_note;
      RETURN jsonb_build_object('ok', true, 'id', p_id, 'cancelStatus', 'PENDING_HR', 'message', 'Pembatalan disetujui atasan, diteruskan ke Superadmin.');
    ELSE
      EXECUTE format($fmt$
        UPDATE public.%I
        SET cancel_status = 'DITOLAK',
            cancel_atasan_by = $2,
            cancel_atasan_at = now(),
            cancel_atasan_note = $3
        WHERE id::text = $1
      $fmt$, v_tbl) USING btrim(coalesce(p_id, '')), v_actor_name, v_note;
      RETURN jsonb_build_object('ok', true, 'id', p_id, 'cancelStatus', 'DITOLAK', 'message', 'Permintaan pembatalan Reimbursement ditolak atasan.');
    END IF;
  END IF;

  IF NOT v_is_super THEN
    RAISE EXCEPTION 'Hanya Superadmin (atau penerima delegasi Superadmin) yang dapat memproses tahap akhir.' USING ERRCODE = '42501';
  END IF;

  IF v_action = 'APPROVE' THEN
    EXECUTE format($fmt$
      UPDATE public.%I
      SET cancel_status = 'DISETUJUI',
          cancel_hr_by = $2,
          cancel_hr_at = now(),
          cancel_hr_note = $3,
          status = 'DIBATALKAN',
          cancelled_at = now()
      WHERE id::text = $1
    $fmt$, v_tbl) USING btrim(coalesce(p_id, '')), v_actor_name, v_note;
    RETURN jsonb_build_object('ok', true, 'id', p_id, 'cancelStatus', 'DISETUJUI', 'status', 'DIBATALKAN', 'message', 'Pembatalan Reimbursement disetujui.');
  ELSE
    EXECUTE format($fmt$
      UPDATE public.%I
      SET cancel_status = 'DITOLAK',
          cancel_hr_by = $2,
          cancel_hr_at = now(),
          cancel_hr_note = $3
      WHERE id::text = $1
    $fmt$, v_tbl) USING btrim(coalesce(p_id, '')), v_actor_name, v_note;
    RETURN jsonb_build_object('ok', true, 'id', p_id, 'cancelStatus', 'DITOLAK', 'message', 'Permintaan pembatalan Reimbursement ditolak.');
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_process_reimbursement_cancellation(text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_process_reimbursement_cancellation(text, text, text, text) TO anon, authenticated, service_role;

-- 11. RPC daftar antrean persetujuan pembatalan Time Off & Reimbursement untuk
--     atasan langsung, Superadmin, serta penerima delegasi aktif.
CREATE OR REPLACE FUNCTION public.rh_get_pending_cancellation_approvals(
  p_token text
)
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
  v_delegators text[] := '{}'::text[];
  v_is_super boolean := false;
  v_cuti jsonb := '[]'::jsonb;
  v_reim jsonb := '[]'::jsonb;
  v_cuti_info jsonb := public.rh_cuti_schema_info();
  v_cuti_tbl text := coalesce(v_cuti_info->>'table', '');
  v_cuti_emp_col text := coalesce(nullif(v_cuti_info->>'emp_col', ''), 'employee_id');
  v_tbl text := public.rh_reimbursement_table_name();
  v_reim_relid oid;
  v_reim_emp_col text := 'employee_id';
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  IF to_regprocedure('public.rh_delegators_for_actor(text, date)') IS NOT NULL THEN
    v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  END IF;
  v_is_super := (v_role IN ('SUPERADMIN', 'ADMIN'))
    OR (to_regprocedure('public.rh_actor_has_superadmin_delegation(text, date)') IS NOT NULL
        AND public.rh_actor_has_superadmin_delegation(v_actor, v_today));

  IF v_cuti_tbl <> '' THEN
    EXECUTE format($fmt$
      SELECT coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object(
        'employee_id', coalesce(c.%I::text, ''),
        'nama', coalesce(k.nama, c.%I::text),
        'approval_line_id', k.approval_line_id,
        'approval_line_name', coalesce(m.nama, '')
      ) ORDER BY c.cancel_requested_at DESC NULLS LAST), '[]'::jsonb)
      FROM public.%I c
      LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(c.%I::text, '')))
      LEFT JOIN public.karyawan m ON upper(btrim(coalesce(m.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
      WHERE upper(coalesce(c.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR')
        AND (
          $1
          OR (
            upper(coalesce(c.cancel_status, '')) = 'PENDING_ATASAN'
            AND upper(btrim(coalesce(k.approval_line_id, ''))) <> ''
            AND (
              upper(btrim(coalesce(k.approval_line_id, ''))) = $2
              OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY($3)
            )
          )
        )
    $fmt$, v_cuti_emp_col, v_cuti_emp_col, v_cuti_tbl, v_cuti_emp_col)
    INTO v_cuti USING v_is_super, v_actor, v_delegators;
  END IF;

  IF v_tbl <> '' THEN
    SELECT c.oid INTO v_reim_relid
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relname = v_tbl AND c.relkind IN ('r', 'p')
    LIMIT 1;
    IF v_reim_relid IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_reim_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'employee_id'
    ) AND EXISTS (
      SELECT 1 FROM pg_catalog.pg_attribute a
      WHERE a.attrelid = v_reim_relid AND a.attnum > 0 AND NOT a.attisdropped AND a.attname = 'nik'
    ) THEN
      v_reim_emp_col := 'nik';
    END IF;

    EXECUTE format($fmt$
      SELECT coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object(
        'employee_id', coalesce(r.%I::text, ''),
        'employee_name', coalesce(k.nama, r.%I::text),
        'approval_line_id', k.approval_line_id,
        'approval_line_name', coalesce(m.nama, ''),
        'pending_stage', CASE WHEN upper(coalesce(r.cancel_status, '')) = 'PENDING_HR' THEN 'HR' ELSE 'ATASAN' END
      ) ORDER BY r.cancel_requested_at DESC NULLS LAST), '[]'::jsonb)
      FROM public.%I r
      LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.%I::text, '')))
      LEFT JOIN public.karyawan m ON upper(btrim(coalesce(m.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
      WHERE upper(coalesce(r.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR')
        AND (
          $1
          OR (
            upper(coalesce(r.cancel_status, '')) = 'PENDING_ATASAN'
            AND upper(btrim(coalesce(k.approval_line_id, ''))) <> ''
            AND (
              upper(btrim(coalesce(k.approval_line_id, ''))) = $2
              OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY($3)
            )
          )
        )
    $fmt$, v_reim_emp_col, v_reim_emp_col, v_tbl, v_reim_emp_col)
    INTO v_reim USING v_is_super, v_actor, v_delegators;
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'cuti', coalesce(v_cuti, '[]'::jsonb),
    'reimbursement', coalesce(v_reim, '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_pending_cancellation_approvals(text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_pending_cancellation_approvals(text) TO anon, authenticated, service_role;

-- 12. Longgarkan penyesuaian absensi INSERT di hr_save_attendance_adjustment agar
--     dapat menambahkan data absensi untuk hari ini (date <= hari ini WIB).
DO $$
DECLARE
  v_proc record;
  v_def text;
  v_new_def text;
BEGIN
  FOR v_proc IN
    SELECT p.oid, pg_catalog.pg_get_functiondef(p.oid) AS def
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'hr_save_attendance_adjustment'
  LOOP
    v_def := v_proc.def;
    v_new_def := regexp_replace(
      v_def,
      '\m(p_date|p_tanggal|v_date)\s*>=\s*(\(?\s*timezone\(\s*''Asia/Jakarta''\s*,\s*now\(\)\s*\)\s*\)?::date|v_today|current_date)\M',
      '\1 > \2',
      'gi'
    );
    IF v_new_def <> v_def THEN
      EXECUTE v_new_def;
    END IF;
  END LOOP;
END $$;

-- 13. Catat migrasi di public.hris_feature_migrations & muat ulang schema cache PostgREST.
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
    VALUES (
      '20261203_cancellations_overlap_and_today_adjust_v2',
      now(),
      'Pembatalan pengajuan Time Off & Reimbursement (sebelum & sesudah disetujui), anti-overlap Time Off, dan penyesuaian absensi hari ini dengan deteksi tabel & kolom dinamis bebas 42P01.'
    )
    ON CONFLICT (migration_key) DO UPDATE
      SET applied_at = EXCLUDED.applied_at,
          notes = EXCLUDED.notes;
  END IF;
EXCEPTION WHEN OTHERS THEN
  NULL;
END $$;

COMMIT;

NOTIFY pgrst, 'reload schema';
