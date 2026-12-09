-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Bucket Privat 'timeoff-attachments' &
--               Optimasi Performa Query Time Off
-- Tanggal    : 2026-12-12
-- Cakupan    :
--   1. Membuat bucket Storage privat 'timeoff-attachments' (batas 8 MB,
--      JPG/PNG/WEBP/PDF) + pengetatan akses (signed URL lewat Edge Function).
--   2. Tabel tracking 'public.hr_timeoff_attachment_uploads' beserta RPC
--      otorisasi upload, konfirmasi upload, dan otorisasi akses signed URL.
--   3. Memperbarui 'public.submit_cuti' agar menautkan request_id pada upload
--      bucket yang terkonfirmasi.
--   4. Menghapus blob Base64 mentah dari payload query daftar Time Off
--      ('cuti_to_json', 'hr_get_leave_list_v2', 'rh_admin_get_timeoff_range')
--      dengan penanda ringan '__INLINE__' untuk lampiran legacy serta RPC
--      lazy single-row 'hr_get_timeoff_attachment'.
--   5. Mengganti filter non-SARGable EXTRACT(YEAR FROM ...) pada
--      'hr_get_leave_list_v2' menjadi rentang tanggal & menambah indeks komposit
--      pada 'public.pengajuan_cuti'.
-- ============================================================================

BEGIN;

-- 1. Bucket Storage privat untuk lampiran Time Off
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'timeoff-attachments',
  'timeoff-attachments',
  false,
  8388608,
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

-- Hapus kebijakan publik bila ada pada bucket privat timeoff-attachments
DO $$
DECLARE
  v_pol record;
BEGIN
  FOR v_pol IN
    SELECT policyname
    FROM pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND policyname ILIKE '%timeoff%attachment%'
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON storage.objects', v_pol.policyname);
  END LOOP;
END $$;

-- 2. Tabel audit upload sementara untuk timeoff-attachments
CREATE TABLE IF NOT EXISTS public.hr_timeoff_attachment_uploads (
  storage_path text PRIMARY KEY,
  employee_id text NOT NULL REFERENCES public.karyawan(employee_id),
  kode_cuti text,
  request_id text REFERENCES public.pengajuan_cuti(id) ON DELETE SET NULL,
  uploaded_at timestamp with time zone,
  expires_at timestamp with time zone NOT NULL,
  created_at timestamp with time zone NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_hr_timeoff_attachment_uploads_owner
  ON public.hr_timeoff_attachment_uploads USING btree (employee_id, expires_at DESC);

ALTER TABLE public.hr_timeoff_attachment_uploads ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.hr_timeoff_attachment_uploads FROM PUBLIC;
GRANT ALL ON TABLE public.hr_timeoff_attachment_uploads TO service_role;

-- 3. Indeks performa untuk query daftar & filter Time Off
CREATE INDEX IF NOT EXISTS idx_pengajuan_cuti_dates_ts
  ON public.pengajuan_cuti USING btree (tanggal_mulai, tanggal_selesai, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_pengajuan_cuti_emp_ts
  ON public.pengajuan_cuti USING btree (employee_id, "timestamp" DESC);

CREATE INDEX IF NOT EXISTS idx_pengajuan_cuti_upper_emp_ts
  ON public.pengajuan_cuti USING btree (upper(btrim(employee_id)), "timestamp" DESC);

-- 4. Helper otorisasi baca lampiran & referensi ringan daftar Time Off
CREATE OR REPLACE FUNCTION public.rh_timeoff_list_doc_ref(p_doc text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE
    WHEN NULLIF(BTRIM(COALESCE(p_doc, '')), '') IS NULL THEN NULL::text
    WHEN p_doc ~* '^\s*data:' THEN '__INLINE__'::text
    WHEN length(p_doc) > 512 AND regexp_replace(BTRIM(p_doc), '\s+', '', 'g') ~ '^[A-Za-z0-9+/=]+$' THEN '__INLINE__'::text
    ELSE BTRIM(p_doc)
  END;
$$;

REVOKE ALL ON FUNCTION public.rh_timeoff_list_doc_ref(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_timeoff_list_doc_ref(text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_can_view_timeoff_row(
  p_actor public.karyawan,
  p_req public.pengajuan_cuti
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_actor_id text := upper(btrim(coalesce(p_actor.employee_id, '')));
  v_actor_role text := upper(btrim(coalesce(p_actor.role, '')));
  v_owner_id text := upper(btrim(coalesce(p_req.employee_id, '')));
  v_approval_line text := '';
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
BEGIN
  IF v_actor_id = '' THEN
    RETURN false;
  END IF;
  IF v_actor_id = v_owner_id THEN
    RETURN true;
  END IF;
  IF v_actor_role IN ('HR', 'ADMIN', 'SUPERADMIN') THEN
    RETURN true;
  END IF;

  IF to_regprocedure('public.rh_actor_has_superadmin_delegation(text, date)') IS NOT NULL THEN
    v_is_super_eff := public.rh_actor_has_superadmin_delegation(v_actor_id, v_today);
    IF v_is_super_eff THEN
      RETURN true;
    END IF;
  END IF;

  SELECT upper(btrim(coalesce(k.approval_line_id, '')))
  INTO v_approval_line
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = v_owner_id
  LIMIT 1;

  IF v_approval_line <> '' AND v_approval_line = v_actor_id THEN
    RETURN true;
  END IF;

  IF v_approval_line <> '' AND to_regprocedure('public.rh_delegators_for_actor(text, date)') IS NOT NULL THEN
    v_delegators := public.rh_delegators_for_actor(v_actor_id, v_today);
    IF v_approval_line = ANY(v_delegators) THEN
      RETURN true;
    END IF;
  END IF;

  RETURN false;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_can_view_timeoff_row(public.karyawan, public.pengajuan_cuti) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_can_view_timeoff_row(public.karyawan, public.pengajuan_cuti) TO anon, authenticated, service_role;

-- 5. RPC Upload & Signed URL Access untuk bucket 'timeoff-attachments'
CREATE OR REPLACE FUNCTION public.authorize_timeoff_attachment_upload(
  p_token text,
  p_kode text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_kode text := NULLIF(regexp_replace(upper(btrim(coalesce(p_kode, ''))), '[^A-Z0-9_-]', '', 'g'), '');
  v_object_path text;
  v_storage_path text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Role Admin tidak dapat mengunggah lampiran Time Off.' USING ERRCODE = '42501';
  END IF;
  IF upper(coalesce(v_emp.status_akun, 'AKTIF')) <> 'AKTIF' THEN
    RAISE EXCEPTION 'Akun karyawan tidak aktif.' USING ERRCODE = '42501';
  END IF;

  v_object_path := v_emp.employee_id || '/' || COALESCE(v_kode, 'TIMEOFF') || '/' || gen_random_uuid()::text;
  v_storage_path := 'timeoff-attachments/' || v_object_path;

  -- Bersihkan tiket kedaluwarsa milik karyawan ini
  DELETE FROM public.hr_timeoff_attachment_uploads
  WHERE employee_id = v_emp.employee_id
    AND uploaded_at IS NULL
    AND expires_at < now() - interval '1 day';

  INSERT INTO public.hr_timeoff_attachment_uploads (
    storage_path, employee_id, kode_cuti, expires_at
  ) VALUES (
    v_storage_path, v_emp.employee_id, v_kode, now() + interval '15 minutes'
  );

  RETURN jsonb_build_object(
    'success', true,
    'bucket', 'timeoff-attachments',
    'object_path', v_object_path,
    'storage_path', v_storage_path
  );
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_timeoff_attachment_upload(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_timeoff_attachment_upload(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.confirm_timeoff_attachment_upload(
  p_token text,
  p_storage_path text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_clean text := regexp_replace(btrim(coalesce(p_storage_path, '')), '^timeoff-attachments/', '', 'i');
  v_full text := 'timeoff-attachments/' || v_clean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  UPDATE public.hr_timeoff_attachment_uploads
  SET uploaded_at = now()
  WHERE storage_path IN (btrim(coalesce(p_storage_path, '')), v_full, v_clean)
    AND employee_id = v_emp.employee_id
    AND uploaded_at IS NULL
    AND expires_at > now();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Konfirmasi upload lampiran Time Off tidak valid atau kedaluwarsa.' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object('success', true, 'storage_path', v_full, 'object_path', v_clean);
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_timeoff_attachment_upload(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.confirm_timeoff_attachment_upload(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.authorize_timeoff_attachment_access(
  p_token text,
  p_storage_path text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_raw text := btrim(coalesce(p_storage_path, ''));
  v_clean text := regexp_replace(btrim(coalesce(p_storage_path, '')), '^timeoff-attachments/', '', 'i');
  v_full text := CASE WHEN v_clean = '' THEN '' ELSE 'timeoff-attachments/' || v_clean END;
  v_req public.pengajuan_cuti%ROWTYPE;
  v_upload public.hr_timeoff_attachment_uploads%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF v_clean = '' OR length(v_raw) > 500 THEN
    RAISE EXCEPTION 'Path lampiran Time Off tidak valid.' USING ERRCODE = '22023';
  END IF;

  SELECT p.* INTO v_req
  FROM public.pengajuan_cuti p
  WHERE p.dokumen_path IN (v_raw, v_full, v_clean)
  ORDER BY p."timestamp" DESC
  LIMIT 1;

  IF FOUND THEN
    IF public.rh_can_view_timeoff_row(v_emp, v_req) THEN
      RETURN jsonb_build_object('success', true, 'bucket', 'timeoff-attachments', 'object_path', v_clean);
    END IF;
    RAISE EXCEPTION 'Anda tidak berhak melihat lampiran Time Off ini.' USING ERRCODE = '42501';
  END IF;

  -- Pemilik yang baru mengunggah sebelum submit selesai tetap diperbolehkan
  SELECT u.* INTO v_upload
  FROM public.hr_timeoff_attachment_uploads u
  WHERE u.storage_path IN (v_raw, v_full, v_clean)
    AND upper(btrim(u.employee_id)) = upper(btrim(v_emp.employee_id))
  LIMIT 1;
  IF FOUND THEN
    RETURN jsonb_build_object('success', true, 'bucket', 'timeoff-attachments', 'object_path', v_clean);
  END IF;

  RAISE EXCEPTION 'Lampiran Time Off tidak ditemukan atau belum terhubung ke pengajuan.' USING ERRCODE = 'P0002';
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_timeoff_attachment_access(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_timeoff_attachment_access(text, text) TO anon, authenticated, service_role;

-- 6. RPC lazy-load lampiran satu pengajuan Time Off (untuk lampiran Base64 legacy atau refresh)
CREATE OR REPLACE FUNCTION public.hr_get_timeoff_attachment(
  p_token text,
  p_id text
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_req public.pengajuan_cuti%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF NULLIF(btrim(coalesce(p_id, '')), '') IS NULL THEN
    RAISE EXCEPTION 'ID pengajuan Time Off tidak valid.' USING ERRCODE = '22023';
  END IF;

  SELECT p.* INTO v_req
  FROM public.pengajuan_cuti p
  WHERE p.id = btrim(p_id)
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF NOT public.rh_can_view_timeoff_row(v_emp, v_req) THEN
    RAISE EXCEPTION 'Anda tidak berhak melihat lampiran Time Off ini.' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_req.id,
    'dokumen_path', v_req.dokumen_path,
    'dokumenPath', v_req.dokumen_path
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_get_timeoff_attachment(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_timeoff_attachment(text, text) TO anon, authenticated, service_role;

-- 7. Perbarui cuti_to_json agar tidak mengirim Base64 mentah dalam query daftar
CREATE OR REPLACE FUNCTION public.cuti_to_json(c public.pengajuan_cuti)
RETURNS json
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
  SELECT json_build_object(
    'id', c.id,
    'waktuPengajuan', to_char((c.timestamp AT TIME ZONE 'Asia/Jakarta'), 'DD/MM/YYYY HH24:MI'),
    'submitted_at', c.timestamp,
    'nik', c.employee_id,
    'nama', c.nama,
    'kode', c.kode_cuti,
    'dinasLuarSakit', COALESCE(c.dinas_luar_sakit, false),
    'areaSakit', c.area_sakit,
    'keterangan', c.keterangan_cuti,
    'tanggalMulai', to_char(c.tanggal_mulai, 'YYYY-MM-DD'),
    'tanggalSelesai', to_char(c.tanggal_selesai, 'YYYY-MM-DD'),
    'totalHari', c.total_hari,
    'alasan', c.alasan,
    'dokumenUrl', public.rh_timeoff_list_doc_ref(c.dokumen_path),
    'hasAttachment', (NULLIF(BTRIM(COALESCE(c.dokumen_path, '')), '') IS NOT NULL),
    'statusAtasan', c.status_atasan,
    'statusHR', c.status_hr,
    'alasanAtasan', c.alasan_atasan,
    'alasanHR', c.alasan_hr,
    'timestampAtasan', c.timestamp_atasan,
    'timestampHR', c.timestamp_hr,
    'approvalLineId', (SELECT k.approval_line_id FROM public.karyawan k WHERE k.employee_id = c.employee_id LIMIT 1),
    'approvalLineName', (SELECT m.nama FROM public.karyawan k LEFT JOIN public.karyawan m ON m.employee_id = k.approval_line_id WHERE k.employee_id = c.employee_id LIMIT 1),
    'delegateTo', c.delegate_to,
    'delegateToName', (SELECT k.nama FROM public.karyawan k WHERE k.employee_id = c.delegate_to LIMIT 1),
    'cancelStatus', c.cancel_status,
    'cancelReason', c.cancel_reason,
    'cancelRequestedAt', c.cancel_requested_at,
    'cancelledAt', c.cancelled_at,
    'cancelAtasanBy', c.cancel_atasan_by,
    'cancelAtasanNote', c.cancel_atasan_note,
    'cancelHrBy', c.cancel_hr_by,
    'cancelHrNote', c.cancel_hr_note
  );
$$;

-- 8. Optimasi hr_get_leave_list_v2: SARGable filter tanggal + tanpa Base64 mentah
CREATE OR REPLACE FUNCTION public.hr_get_leave_list_v2(
  p_token text,
  p_year integer
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_list jsonb;
  v_actor text;
  v_role text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_delegators text[] := '{}'::text[];
  v_is_super_eff boolean := false;
  v_is_approver boolean := false;
  v_year_start date;
  v_year_end date;
  v_ts_start timestamptz;
  v_ts_end timestamptz;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(coalesce(v_emp.role, ''));

  IF to_regprocedure('public.rh_delegators_for_actor(text, date)') IS NOT NULL THEN
    v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  END IF;
  IF to_regprocedure('public.rh_actor_has_superadmin_delegation(text, date)') IS NOT NULL THEN
    v_is_super_eff := public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  END IF;

  v_is_approver := EXISTS (
    SELECT 1 FROM public.karyawan b
    WHERE b.status_akun = 'AKTIF'
      AND (
        upper(btrim(coalesce(b.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(b.approval_line_id, ''))) = ANY(v_delegators)
      )
  );

  IF v_role NOT IN ('HR', 'ADMIN', 'SUPERADMIN') AND NOT v_is_super_eff AND NOT v_is_approver THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;
  IF p_year IS NULL OR p_year NOT BETWEEN 2000 AND 2100 THEN
    RAISE EXCEPTION 'Invalid year.' USING ERRCODE = '22023';
  END IF;

  v_year_start := make_date(p_year, 1, 1);
  v_year_end := make_date(p_year, 12, 31);
  v_ts_start := (v_year_start::timestamp AT TIME ZONE 'Asia/Jakarta');
  v_ts_end := ((v_year_end + 1)::timestamp AT TIME ZONE 'Asia/Jakarta');

  SELECT COALESCE(jsonb_agg(to_jsonb(r) ORDER BY r.submitted_at DESC), '[]'::jsonb)
  INTO v_list
  FROM (
    SELECT
      p.id,
      p."timestamp" AS submitted_at,
      p."timestamp" AS "timestamp",
      p.employee_id,
      p.employee_id AS nik,
      UPPER(COALESCE(NULLIF(BTRIM(k.nama), ''), NULLIF(BTRIM(p.nama), ''), '')) AS nama,
      p.kode_cuti,
      COALESCE(NULLIF(BTRIM(p.keterangan_cuti), ''), p.kode_cuti) AS keterangan_cuti,
      p.tanggal_mulai,
      p.tanggal_selesai,
      p.total_hari,
      p.alasan,
      public.rh_timeoff_list_doc_ref(p.dokumen_path) AS dokumen_path,
      (NULLIF(BTRIM(COALESCE(p.dokumen_path, '')), '') IS NOT NULL) AS has_attachment,
      p.status_atasan,
      p.status_hr,
      p.alasan_atasan,
      p.alasan_hr,
      p.timestamp_atasan,
      p.timestamp_hr,
      k.approval_line_name,
      k.approval_line_id,
      p.delegate_to,
      d.nama AS delegate_name,
      COALESCE(p.dinas_luar_sakit, false) AS dinas_luar_sakit,
      p.area_sakit,
      p.cancel_status,
      p.cancel_reason,
      p.cancel_requested_at,
      p.cancel_atasan_by,
      p.cancel_atasan_note,
      p.cancel_hr_by,
      p.cancel_hr_note,
      p.cancelled_at
    FROM public.pengajuan_cuti p
    LEFT JOIN public.karyawan k ON k.employee_id = p.employee_id
    LEFT JOIN public.karyawan d ON d.employee_id = p.delegate_to
    WHERE (
      (p.tanggal_mulai BETWEEN v_year_start AND v_year_end)
      OR (p.tanggal_selesai BETWEEN v_year_start AND v_year_end)
      OR (p.tanggal_mulai <= v_year_end AND p.tanggal_selesai >= v_year_start)
      OR (p.tanggal_mulai IS NULL AND p.tanggal_selesai IS NULL AND p."timestamp" >= v_ts_start AND p."timestamp" < v_ts_end)
    )
      AND (
        v_role IN ('HR', 'ADMIN', 'SUPERADMIN')
        OR v_is_super_eff
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
        OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
      )
  ) r;

  RETURN jsonb_build_object('ok', true, 'list', v_list);
END;
$$;

REVOKE ALL ON FUNCTION public.hr_get_leave_list_v2(text, integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_get_leave_list_v2(text, integer) TO anon, authenticated, service_role;

-- 9. Perbarui rh_admin_get_timeoff_range dengan filter timestamp SARGable & dokumen ringan
CREATE OR REPLACE FUNCTION public.rh_admin_get_timeoff_range(
  p_token text,
  p_start_date date,
  p_end_date date,
  p_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_admin public.karyawan;
  v_emp_filter text := nullif(upper(btrim(coalesce(p_employee_id, ''))), '');
  v_from date := coalesce(p_start_date, ((now() AT TIME ZONE 'Asia/Jakarta')::date - interval '30 day')::date);
  v_to date := coalesce(p_end_date, (now() AT TIME ZONE 'Asia/Jakarta')::date);
  v_ts_from timestamptz;
  v_ts_to timestamptz;
  v_records jsonb;
BEGIN
  v_admin := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_admin.role, '')) NOT IN ('ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Only Admin and Superadmin can view Time Off records.' USING ERRCODE = '42501';
  END IF;
  IF v_to < v_from OR (v_to - v_from) > 400 THEN
    RAISE EXCEPTION 'Rentang tanggal tidak valid (maksimal 401 hari).' USING ERRCODE = '22023';
  END IF;

  v_ts_from := (v_from::timestamp AT TIME ZONE 'Asia/Jakarta');
  v_ts_to := ((v_to + 1)::timestamp AT TIME ZONE 'Asia/Jakarta');

  SELECT COALESCE(jsonb_agg(to_jsonb(q) ORDER BY q.requested_at DESC), '[]'::jsonb)
  INTO v_records
  FROM (
    SELECT
      p.id,
      p."timestamp" AS requested_at,
      p.employee_id,
      coalesce(nullif(btrim(p.nama), ''), k.nama, p.employee_id) AS nama,
      p.kode_cuti,
      p.keterangan_cuti,
      p.tanggal_mulai,
      p.tanggal_selesai,
      p.total_hari,
      p.alasan,
      public.rh_timeoff_list_doc_ref(p.dokumen_path) AS dokumen_path,
      (NULLIF(BTRIM(COALESCE(p.dokumen_path, '')), '') IS NOT NULL) AS has_attachment,
      p.status_atasan,
      p.status_hr,
      p.alasan_atasan,
      p.alasan_hr,
      p.timestamp_atasan,
      p.timestamp_hr,
      p.delegate_to,
      p.dinas_luar_sakit,
      public.rh_normalize_absensi_area(p.area_sakit, NULL, NULL, p.dinas_luar_sakit) AS area_sakit
    FROM public.pengajuan_cuti p
    LEFT JOIN public.karyawan k ON upper(btrim(k.employee_id)) = upper(btrim(p.employee_id))
    WHERE (
      (p.tanggal_mulai <= v_to AND p.tanggal_selesai >= v_from)
      OR (p."timestamp" >= v_ts_from AND p."timestamp" < v_ts_to)
    )
      AND (v_emp_filter IS NULL OR upper(btrim(p.employee_id)) = v_emp_filter)
    ORDER BY p."timestamp" DESC
    LIMIT 1000
  ) q;

  RETURN jsonb_build_object('ok', true, 'success', true, 'from', v_from, 'to', v_to, 'records', v_records);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_admin_get_timeoff_range(text, date, date, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_get_timeoff_range(text, date, date, text) TO anon, authenticated, service_role;

-- 10. Perbarui submit_cuti agar menautkan request_id ke hr_timeoff_attachment_uploads
CREATE OR REPLACE FUNCTION public.submit_cuti(
  p_token text,
  p_kode text,
  p_mulai date,
  p_selesai date,
  p_alasan text,
  p_dokumen text,
  p_delegate_to text,
  p_sakit_dinas_luar boolean,
  p_sakit_area text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_master public.master_cuti;
  v_id text;
  v_days integer;
  v_year integer;
  v_sisa integer;
  v_delegate text := NULLIF(BTRIM(COALESCE(p_delegate_to, '')), '');
  v_sick_outside boolean := COALESCE(p_sakit_dinas_luar, false);
  v_sick_area text := NULLIF(BTRIM(COALESCE(p_sakit_area, '')), '');
  v_rules jsonb := '{}'::jsonb;
  v_attach_rules jsonb := '{}'::jsonb;
  v_attach_mode text := 'CUSTOM';
  v_attach_required boolean := false;
  v_dok_clean text := NULLIF(BTRIM(COALESCE(p_dokumen, '')), '');
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF UPPER(COALESCE(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Role Admin hanya dapat melihat data.' USING ERRCODE = '42501';
  END IF;
  IF p_mulai IS NULL OR p_selesai IS NULL THEN
    RAISE EXCEPTION 'Silakan pilih tanggal mulai dan selesai.' USING ERRCODE = '22023';
  END IF;
  IF p_selesai < p_mulai THEN
    RAISE EXCEPTION 'Tanggal selesai tidak boleh lebih awal dari tanggal mulai.' USING ERRCODE = '22023';
  END IF;
  IF NULLIF(BTRIM(COALESCE(p_alasan, '')), '') IS NULL THEN
    RAISE EXCEPTION 'Alasan wajib diisi.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_master
  FROM public.master_cuti
  WHERE kode = UPPER(BTRIM(COALESCE(p_kode, '')))
    AND status = 'AKTIF';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Jenis Time Off yang dipilih tidak aktif.' USING ERRCODE = '22023';
  END IF;

  IF v_sick_area IS NOT NULL AND lower(btrim(v_sick_area)) IN ('area lainnya', 'area 5', 'area5', 'ax', 'other', 'area other') THEN
    v_sick_area := 'Area Lain';
  END IF;

  IF v_master.kode <> 'SDR' AND (v_sick_outside OR v_sick_area IS NOT NULL) THEN
    RAISE EXCEPTION 'Area dinas luar sakit hanya berlaku untuk SDR.' USING ERRCODE = '22023';
  END IF;
  IF v_master.kode = 'SDR' AND v_sick_outside AND (v_sick_area IS NULL OR v_sick_area NOT IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')) THEN
    RAISE EXCEPTION 'Pilih area dinas luar yang valid (Area 1–4 atau Area Lain) untuk SDR.' USING ERRCODE = '22023';
  END IF;
  IF v_master.kode = 'SDR' AND NOT v_sick_outside THEN
    v_sick_area := NULL;
  END IF;

  BEGIN
    SELECT r.rules INTO v_rules
    FROM public.rh_app_rules r
    WHERE r.id = 'default'
    LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    v_rules := '{}'::jsonb;
  END;
  v_attach_rules := COALESCE(v_rules->'timeoffAttachmentRules', '{}'::jsonb);
  v_attach_mode := UPPER(COALESCE(NULLIF(BTRIM(v_attach_rules->>'mode'), ''), 'CUSTOM'));

  IF v_attach_mode = 'ALL_REQUIRED' THEN
    v_attach_required := true;
  ELSIF v_attach_mode = 'ALL_OPTIONAL' THEN
    v_attach_required := false;
  ELSE
    IF jsonb_typeof(v_attach_rules->'byCode'->v_master.kode) = 'boolean' THEN
      v_attach_required := (v_attach_rules->'byCode'->>v_master.kode)::boolean;
    ELSE
      v_attach_required := COALESCE(
        (to_jsonb(v_master)->>'wajib_dokumen')::boolean,
        v_master.kode IN ('SDR','CKM','CRM','CMA','CKA','CBA','CL','CK','CIH','CIM','CTPDP','CTSPB')
      );
    END IF;
  END IF;

  IF v_attach_required AND v_dok_clean IS NULL THEN
    RAISE EXCEPTION 'Lampiran dokumen wajib diunggah untuk jenis Time Off %.', v_master.kode USING ERRCODE = '22023';
  END IF;

  v_days := p_selesai - p_mulai + 1;
  v_year := EXTRACT(YEAR FROM p_mulai)::integer;

  IF v_delegate IS NOT NULL THEN
    IF v_delegate = v_emp.employee_id THEN
      RAISE EXCEPTION 'Pilih karyawan lain sebagai delegasi, atau kosongkan delegasi.' USING ERRCODE = '22023';
    END IF;
    PERFORM 1 FROM public.karyawan k
    WHERE k.employee_id = v_delegate AND k.status_akun = 'AKTIF';
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Delegasi yang dipilih bukan karyawan aktif ReHolz.' USING ERRCODE = '22023';
    END IF;
  END IF;

  IF v_master.kode = 'CT' THEN
    SELECT s.sisa INTO v_sisa
    FROM public.sisa_cuti s
    WHERE s.employee_id = v_emp.employee_id
      AND s.tahun = v_year
      AND s.kode_cuti = 'CT';
    IF NOT FOUND THEN
      v_sisa := COALESCE(public.hris_calculate_remaining_leave(v_emp.employee_id, v_year, 'CT'), 0);
    END IF;
    IF v_sisa < v_days THEN
      RAISE EXCEPTION 'Sisa cuti tahunan tidak mencukupi (tersisa: % hari).', v_sisa USING ERRCODE = '22023';
    END IF;
  END IF;

  v_id := 'CT-' || to_char(clock_timestamp(), 'YYYYMMDDHH24MISSMS') || '-' || v_emp.employee_id;
  INSERT INTO public.pengajuan_cuti (
    id, employee_id, nama, kode_cuti, keterangan_cuti,
    tanggal_mulai, tanggal_selesai, total_hari, alasan, dokumen_path,
    delegate_to, status_atasan, status_hr, dinas_luar_sakit, area_sakit
  ) VALUES (
    v_id, v_emp.employee_id, v_emp.nama, v_master.kode, v_master.keterangan,
    p_mulai, p_selesai, v_days, BTRIM(p_alasan), v_dok_clean,
    v_delegate,
    CASE WHEN v_emp.approval_line_id IS NULL THEN 'DISETUJUI' ELSE 'PENDING' END,
    'PENDING',
    CASE WHEN v_master.kode = 'SDR' THEN v_sick_outside ELSE false END,
    CASE WHEN v_master.kode = 'SDR' AND v_sick_outside THEN v_sick_area ELSE NULL END
  );

  IF v_dok_clean IS NOT NULL AND v_dok_clean ~* '^timeoff-attachments/' THEN
    UPDATE public.hr_timeoff_attachment_uploads
    SET request_id = v_id,
        uploaded_at = COALESCE(uploaded_at, now())
    WHERE storage_path = v_dok_clean
      AND employee_id = v_emp.employee_id;
  END IF;

  RETURN json_build_object('success', true, 'message', 'Pengajuan Time Off berhasil dikirim.', 'id', v_id);
END;
$$;

COMMIT;
