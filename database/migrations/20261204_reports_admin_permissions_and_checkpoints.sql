-- =============================================================================
-- ReHolz HRIS Migration: 20261204_reports_admin_permissions_and_checkpoints
--
-- Scope:
--   1. Standardisasi area absensi: hilangkan istilah "Surabaya & Sekitarnya"
--      -> "Area Sekitar" pada tabel absensi & pesan error submit_dayoff_attendance_with_photo.
--   2. Hak self-service karyawan untuk role ADMIN: hapus blokir role ADMIN
--      pada pembatalan pengajuan Time Off & Reimbursement milik sendiri.
--   3. Tabel public.sales_checkpoints + sequence + RPC:
--      - public.rh_submit_checkpoint(...)
--      - public.rh_get_my_checkpoints(...)
--      - public.rh_get_sales_checkpoints(...)
--   4. Pastikan default rolePermissions ada pada public.rh_app_rules.
-- =============================================================================

-- 1. Bersihkan data & pesan area lama ("Surabaya & Sekitarnya" -> "Area Sekitar").
DO $$
DECLARE
  v_def text;
  v_new_def text;
BEGIN
  IF to_regclass('public.absensi') IS NOT NULL THEN
    UPDATE public.absensi
    SET area = 'Area Sekitar'
    WHERE lower(coalesce(area, '')) ~ 'surabaya.*sekitar';
  END IF;

  IF to_regprocedure('public.submit_dayoff_attendance_with_photo(text,text,double precision,double precision,double precision,text,text,text,text,text,jsonb)') IS NOT NULL THEN
    SELECT pg_get_functiondef('public.submit_dayoff_attendance_with_photo(text,text,double precision,double precision,double precision,text,text,text,text,text,jsonb)'::regprocedure)
      INTO v_def;
    IF v_def IS NOT NULL AND v_def ~* 'Surabaya\s*(?:&|dan)?\s*Sekitarnya' THEN
      v_new_def := regexp_replace(v_def, 'Surabaya\s*(?:&|dan)?\s*Sekitarnya', 'Area Sekitar', 'gi');
      EXECUTE v_new_def;
    END IF;
  END IF;
END
$$;

-- 2. Izinkan ADMIN melakukan pembatalan pengajuan pribadi (Time Off & Reimbursement).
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

-- 3. Tabel Checkpoint Sales / Roaming Mobile & RPC terkait.
CREATE SEQUENCE IF NOT EXISTS public.sales_checkpoints_seq START WITH 1 INCREMENT BY 1;

CREATE TABLE IF NOT EXISTS public.sales_checkpoints (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sequence_no bigint NOT NULL DEFAULT nextval('public.sales_checkpoints_seq'),
  checkpoint_at timestamp with time zone NOT NULL DEFAULT now(),
  checkpoint_date date NOT NULL DEFAULT ((now() AT TIME ZONE 'Asia/Jakarta')::date),
  employee_id text NOT NULL,
  employee_name text NOT NULL,
  start_from text NOT NULL,
  latitude double precision NOT NULL,
  longitude double precision NOT NULL,
  accuracy double precision,
  arrived_coord text NOT NULL,
  transport_mode text NOT NULL CHECK (transport_mode IN ('Mobil', 'Motor', 'Umum')),
  remarks text NOT NULL DEFAULT '',
  note text NOT NULL DEFAULT '',
  company_firm text NOT NULL DEFAULT '',
  pic_client text NOT NULL DEFAULT '',
  phone text NOT NULL DEFAULT '',
  created_at timestamp with time zone NOT NULL DEFAULT now()
);

ALTER TABLE public.sales_checkpoints ENABLE ROW LEVEL SECURITY;

CREATE INDEX IF NOT EXISTS idx_sales_checkpoints_date_emp
  ON public.sales_checkpoints (checkpoint_date, employee_id, checkpoint_at);
CREATE INDEX IF NOT EXISTS idx_sales_checkpoints_emp_at
  ON public.sales_checkpoints (employee_id, checkpoint_at DESC);

CREATE OR REPLACE FUNCTION public.rh_submit_checkpoint(
  p_token text,
  p_start_from text,
  p_lat double precision,
  p_lon double precision,
  p_accuracy double precision DEFAULT NULL,
  p_transport_mode text DEFAULT 'Mobil',
  p_remarks text DEFAULT '',
  p_note text DEFAULT '',
  p_company_firm text DEFAULT '',
  p_pic_client text DEFAULT '',
  p_phone text DEFAULT ''
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_start text := btrim(coalesce(p_start_from, ''));
  v_mode text := btrim(coalesce(p_transport_mode, ''));
  v_remarks text := btrim(coalesce(p_remarks, ''));
  v_note text := btrim(coalesce(p_note, ''));
  v_firm text := btrim(coalesce(p_company_firm, ''));
  v_pic text := btrim(coalesce(p_pic_client, ''));
  v_phone text := btrim(coalesce(p_phone, ''));
  v_coord text;
  v_row public.sales_checkpoints%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);

  IF v_start = '' THEN
    RAISE EXCEPTION 'Kolom Start dari wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF p_lat IS NULL OR p_lon IS NULL OR abs(p_lat) > 90 OR abs(p_lon) > 180 OR (p_lat = 0 AND p_lon = 0) THEN
    RAISE EXCEPTION 'Koordinat GPS Tiba di wajib valid.' USING ERRCODE = '22023';
  END IF;
  IF v_mode NOT IN ('Mobil', 'Motor', 'Umum') THEN
    RAISE EXCEPTION 'Mode Transport harus Mobil, Motor, atau Umum.' USING ERRCODE = '22023';
  END IF;

  v_coord := trim(to_char(p_lat, 'FM990.000000')) || ', ' || trim(to_char(p_lon, 'FM990.000000'));

  INSERT INTO public.sales_checkpoints (
    employee_id,
    employee_name,
    start_from,
    latitude,
    longitude,
    accuracy,
    arrived_coord,
    transport_mode,
    remarks,
    note,
    company_firm,
    pic_client,
    phone
  )
  VALUES (
    v_emp.employee_id,
    coalesce(nullif(btrim(v_emp.nama), ''), v_emp.employee_id),
    v_start,
    p_lat,
    p_lon,
    p_accuracy,
    v_coord,
    v_mode,
    v_remarks,
    v_note,
    v_firm,
    v_pic,
    v_phone
  )
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
    'nomor', lpad(v_row.sequence_no::text, 4, '0'),
    'message', 'Checkpoint berhasil dicatat.',
    'checkpoint', jsonb_build_object(
      'id', v_row.id,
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
      'phone', v_row.phone
    )
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_submit_checkpoint(text, text, double precision, double precision, double precision, text, text, text, text, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_get_my_checkpoints(
  p_token text,
  p_start_date date DEFAULT NULL,
  p_end_date date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_from date := coalesce(p_start_date, v_today);
  v_to date := coalesce(p_end_date, coalesce(p_start_date, v_today));
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);

  SELECT coalesce(jsonb_agg(item ORDER BY item_seq DESC, item_at DESC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.sequence_no AS item_seq,
      sc.checkpoint_at AS item_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', lpad(sc.sequence_no::text, 4, '0'),
        'sequence_no', sc.sequence_no,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', sc.employee_name,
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
        'phone', sc.phone
      ) AS item
    FROM public.sales_checkpoints sc
    WHERE upper(btrim(sc.employee_id)) = upper(btrim(v_emp.employee_id))
      AND sc.checkpoint_date BETWEEN v_from AND v_to
  ) q;

  RETURN jsonb_build_object(
    'ok', true,
    'from', v_from,
    'to', v_to,
    'records', v_rows
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_my_checkpoints(text, date, date) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_my_checkpoints(text, date, date) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_get_sales_checkpoints(
  p_token text,
  p_start_date date DEFAULT NULL,
  p_end_date date DEFAULT NULL,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_role text;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_from date := coalesce(p_start_date, v_today);
  v_to date := coalesce(p_end_date, coalesce(p_start_date, v_today));
  v_filter_emp text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_can_view boolean := false;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_role := upper(btrim(coalesce(v_emp.role, '')));

  v_can_view := v_role IN ('SUPERADMIN', 'ADMIN', 'HR');
  IF NOT v_can_view THEN
    SELECT EXISTS (
      SELECT 1 FROM public.karyawan k
      WHERE upper(btrim(coalesce(k.atasan_id, ''))) = upper(btrim(v_emp.employee_id))
        AND upper(coalesce(k.status_akun, 'AKTIF')) = 'AKTIF'
    ) INTO v_can_view;
  END IF;

  IF NOT v_can_view THEN
    v_filter_emp := upper(btrim(v_emp.employee_id));
  END IF;

  SELECT coalesce(jsonb_agg(item ORDER BY item_seq ASC, item_at ASC), '[]'::jsonb)
  INTO v_rows
  FROM (
    SELECT
      sc.sequence_no AS item_seq,
      sc.checkpoint_at AS item_at,
      jsonb_build_object(
        'id', sc.id,
        'nomor', lpad(sc.sequence_no::text, 4, '0'),
        'sequence_no', sc.sequence_no,
        'checkpoint_at', sc.checkpoint_at,
        'checkpoint_date', sc.checkpoint_date,
        'employee_id', sc.employee_id,
        'employee_name', coalesce(nullif(btrim(k.nama), ''), sc.employee_name, sc.employee_id),
        'branch', k.branch,
        'job_position', k.job_position,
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
        'phone', sc.phone
      ) AS item
    FROM public.sales_checkpoints sc
    LEFT JOIN public.karyawan k
      ON upper(btrim(k.employee_id)) = upper(btrim(sc.employee_id))
    WHERE sc.checkpoint_date BETWEEN v_from AND v_to
      AND (v_filter_emp IS NULL OR upper(btrim(sc.employee_id)) = v_filter_emp)
  ) q;

  RETURN jsonb_build_object(
    'ok', true,
    'from', v_from,
    'to', v_to,
    'records', v_rows
  );
END;
$$;

REVOKE ALL ON FUNCTION public.rh_get_sales_checkpoints(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_get_sales_checkpoints(text, date, date, text) TO anon, authenticated, service_role;

-- 4. Catat migration pada ledger.
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_name, summary)
    VALUES (
      '20261204_reports_admin_permissions_and_checkpoints',
      'Standardisasi Area Sekitar, hak self-service ADMIN, tabel & RPC sales_checkpoints, dan dukungan rolePermissions'
    )
    ON CONFLICT (migration_name) DO UPDATE
      SET summary = EXCLUDED.summary,
          applied_at = now();
  END IF;
END
$$;

NOTIFY pgrst, 'reload schema';
