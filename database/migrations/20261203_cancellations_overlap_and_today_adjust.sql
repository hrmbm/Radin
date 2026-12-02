-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Pembatalan Pengajuan, Anti-Overlap Time Off &
--               Penyesuaian Absensi Hari Ini
-- Tanggal    : 2026-12-03
-- Target DB  : Supabase PostgreSQL (qfnlnaaamgbdfpapalvc)
-- Cakupan    :
--   1. Kolom & status 'DIBATALKAN' serta kolom pengajuan pembatalan 2 tahap
--      pada public.cuti dan tabel reimbursement (reimbursement_requests /
--      reimbursements).
--   2. RPC pembatalan langsung (status belum disetujui) & pengajuan pembatalan
--      beralasan untuk pengajuan yang sudah disetujui + persetujuan 2 tahap
--      (Atasan -> Superadmin/HR) dengan dukungan delegasi aktif.
--   3. RPC rh_get_pending_cancellation_approvals(p_token) untuk memuat antrean
--      persetujuan pembatalan Time Off & Reimbursement secara aman.
--   4. Trigger BEFORE INSERT rh_trg_prevent_cuti_overlap() pada public.cuti
--      untuk mencegah pengajuan Time Off tumpang tindih di hari yang sama.
--   5. Pembaruan hr_save_attendance_adjustment agar penyesuaian INSERT diizinkan
--      hingga tanggal hari ini (WIB), menolak hanya tanggal masa depan.
-- ============================================================================

BEGIN;

-- 1. Helper internal pencari nama tabel reimbursement yang terpasang.
CREATE OR REPLACE FUNCTION public.rh_reimbursement_table_name()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
BEGIN
  IF to_regclass('public.reimbursement_requests') IS NOT NULL THEN
    RETURN 'reimbursement_requests';
  ELSIF to_regclass('public.reimbursements') IS NOT NULL THEN
    RETURN 'reimbursements';
  END IF;
  RETURN '';
END;
$$;

REVOKE ALL ON FUNCTION public.rh_reimbursement_table_name() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.rh_reimbursement_table_name() TO anon, authenticated, service_role;

-- 2. Tambahkan kolom pembatalan & izinkan status 'DIBATALKAN' pada public.cuti
--    serta tabel reimbursement secara idempoten.
DO $$
DECLARE
  v_con record;
  v_reim_tbl text := public.rh_reimbursement_table_name();
BEGIN
  IF to_regclass('public.cuti') IS NOT NULL THEN
    ALTER TABLE public.cuti
      ADD COLUMN IF NOT EXISTS cancel_status text,
      ADD COLUMN IF NOT EXISTS cancel_reason text,
      ADD COLUMN IF NOT EXISTS cancel_requested_at timestamp with time zone,
      ADD COLUMN IF NOT EXISTS cancel_atasan_by text,
      ADD COLUMN IF NOT EXISTS cancel_atasan_at timestamp with time zone,
      ADD COLUMN IF NOT EXISTS cancel_atasan_note text,
      ADD COLUMN IF NOT EXISTS cancel_hr_by text,
      ADD COLUMN IF NOT EXISTS cancel_hr_at timestamp with time zone,
      ADD COLUMN IF NOT EXISTS cancel_hr_note text,
      ADD COLUMN IF NOT EXISTS cancelled_at timestamp with time zone;

    FOR v_con IN
      SELECT c.conname, pg_get_constraintdef(c.oid) AS def
      FROM pg_constraint c
      WHERE c.conrelid = 'public.cuti'::regclass
        AND c.contype = 'c'
        AND (pg_get_constraintdef(c.oid) ILIKE '%status_atasan%'
          OR pg_get_constraintdef(c.oid) ILIKE '%status_hr%'
          OR pg_get_constraintdef(c.oid) ILIKE '%cancel_status%')
    LOOP
      EXECUTE format('ALTER TABLE public.cuti DROP CONSTRAINT IF EXISTS %I', v_con.conname);
    END LOOP;

    ALTER TABLE public.cuti
      ADD CONSTRAINT cuti_status_atasan_check
        CHECK (upper(coalesce(status_atasan, 'PENDING')) IN ('PENDING', 'DISETUJUI', 'DITOLAK', 'APPROVED', 'REJECTED', 'DIBATALKAN', 'CANCELLED')),
      ADD CONSTRAINT cuti_status_hr_check
        CHECK (upper(coalesce(status_hr, 'PENDING')) IN ('PENDING', 'DISETUJUI', 'DITOLAK', 'APPROVED', 'REJECTED', 'DIBATALKAN', 'CANCELLED')),
      ADD CONSTRAINT cuti_cancel_status_check
        CHECK (cancel_status IS NULL OR upper(cancel_status) IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK'));
  END IF;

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
      FROM pg_constraint c
      WHERE c.conrelid = format('public.%I', v_reim_tbl)::regclass
        AND c.contype = 'c'
        AND (pg_get_constraintdef(c.oid) ILIKE '%status%'
          OR pg_get_constraintdef(c.oid) ILIKE '%cancel_status%')
    LOOP
      EXECUTE format('ALTER TABLE public.%I DROP CONSTRAINT IF EXISTS %I', v_reim_tbl, v_con.conname);
    END LOOP;

    EXECUTE format($fmt$
      ALTER TABLE public.%I
        ADD CONSTRAINT %I CHECK (upper(coalesce(status, 'PENDING_ATASAN')) IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'APPROVED', 'DITOLAK_ATASAN', 'DITOLAK_HR', 'DITOLAK', 'DIBATALKAN', 'CANCELLED')),
        ADD CONSTRAINT %I CHECK (cancel_status IS NULL OR upper(cancel_status) IN ('PENDING_ATASAN', 'PENDING_HR', 'DISETUJUI', 'DITOLAK'))
    $fmt$, v_reim_tbl, v_reim_tbl || '_status_check', v_reim_tbl || '_cancel_status_check');
  END IF;
END $$;

-- 3. Trigger anti-overlap Time Off pada public.cuti:
--    Tidak boleh ada Time Off berbeda / ganda di hari yang sama ketika status
--    pengajuan sebelumnya masih aktif (bukan DITOLAK / DIBATALKAN).
CREATE OR REPLACE FUNCTION public.rh_prevent_cuti_overlap()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_conflict record;
BEGIN
  IF NEW.employee_id IS NULL OR NEW.tanggal_mulai IS NULL OR NEW.tanggal_selesai IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT c.id, c.kode_cuti, c.tanggal_mulai, c.tanggal_selesai
  INTO v_conflict
  FROM public.cuti c
  WHERE upper(btrim(coalesce(c.employee_id, ''))) = upper(btrim(coalesce(NEW.employee_id, '')))
    AND (TG_OP = 'INSERT' OR c.id::text <> coalesce(NEW.id::text, ''))
    AND upper(coalesce(c.status_atasan, 'PENDING')) NOT IN ('DITOLAK', 'REJECTED', 'DIBATALKAN', 'CANCELLED')
    AND upper(coalesce(c.status_hr, 'PENDING')) NOT IN ('DITOLAK', 'REJECTED', 'DIBATALKAN', 'CANCELLED')
    AND upper(coalesce(c.cancel_status, '')) <> 'DISETUJUI'
    AND daterange(c.tanggal_mulai::date, c.tanggal_selesai::date, '[]')
        && daterange(NEW.tanggal_mulai::date, NEW.tanggal_selesai::date, '[]')
  LIMIT 1;

  IF FOUND THEN
    RAISE EXCEPTION 'Pengajuan Time Off bertabrakan dengan pengajuan % (% s/d %) yang masih aktif/disetujui.',
      coalesce(v_conflict.kode_cuti, 'Time Off'),
      to_char(v_conflict.tanggal_mulai::date, 'YYYY-MM-DD'),
      to_char(v_conflict.tanggal_selesai::date, 'YYYY-MM-DD')
      USING ERRCODE = '22023';
  END IF;

  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.cuti') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS rh_trg_prevent_cuti_overlap ON public.cuti;
    CREATE TRIGGER rh_trg_prevent_cuti_overlap
      BEFORE INSERT ON public.cuti
      FOR EACH ROW
      EXECUTE FUNCTION public.rh_prevent_cuti_overlap();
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
  v_row public.cuti%ROWTYPE;
  v_a text;
  v_h text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Akses ubah data tidak tersedia untuk akun ini.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_row
  FROM public.cuti
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(coalesce(v_row.employee_id, ''))) <> upper(btrim(coalesce(v_emp.employee_id, ''))) THEN
    RAISE EXCEPTION 'Anda hanya dapat membatalkan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_a := upper(coalesce(v_row.status_atasan, 'PENDING'));
  v_h := upper(coalesce(v_row.status_hr, 'PENDING'));

  IF v_a IN ('DITOLAK', 'REJECTED', 'DIBATALKAN', 'CANCELLED')
     OR v_h IN ('DITOLAK', 'REJECTED', 'DIBATALKAN', 'CANCELLED') THEN
    RAISE EXCEPTION 'Pengajuan sudah ditutup atau dibatalkan sebelumnya.' USING ERRCODE = '22023';
  END IF;

  IF v_a IN ('DISETUJUI', 'APPROVED') AND v_h IN ('DISETUJUI', 'APPROVED') THEN
    RAISE EXCEPTION 'Pengajuan yang sudah disetujui harus melalui Ajukan Pembatalan.' USING ERRCODE = '22023';
  END IF;

  UPDATE public.cuti
  SET status_atasan = 'DIBATALKAN',
      status_hr = 'DIBATALKAN',
      cancelled_at = now()
  WHERE id = v_row.id;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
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
  v_row public.cuti%ROWTYPE;
  v_reason text := regexp_replace(btrim(coalesce(p_reason, '')), '\s+', ' ', 'g');
  v_a text;
  v_h text;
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

  SELECT * INTO v_row
  FROM public.cuti
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(btrim(coalesce(v_row.employee_id, ''))) <> upper(btrim(coalesce(v_emp.employee_id, ''))) THEN
    RAISE EXCEPTION 'Anda hanya dapat mengajukan pembatalan untuk pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_a := upper(coalesce(v_row.status_atasan, 'PENDING'));
  v_h := upper(coalesce(v_row.status_hr, 'PENDING'));

  IF NOT (v_a IN ('DISETUJUI', 'APPROVED') AND v_h IN ('DISETUJUI', 'APPROVED')) THEN
    RAISE EXCEPTION 'Hanya pengajuan yang sudah disetujui yang dapat diajukan pembatalan.' USING ERRCODE = '22023';
  END IF;

  IF upper(coalesce(v_row.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Permintaan pembatalan untuk pengajuan ini sedang diproses.' USING ERRCODE = '22023';
  END IF;

  v_mgr := public.rh_employee_manager_id(v_row.employee_id);
  IF coalesce(v_mgr, '') = '' THEN
    v_next_stage := 'PENDING_HR';
  END IF;

  UPDATE public.cuti
  SET cancel_status = v_next_stage,
      cancel_reason = v_reason,
      cancel_requested_at = now(),
      cancel_atasan_by = NULL,
      cancel_atasan_at = NULL,
      cancel_atasan_note = NULL,
      cancel_hr_by = NULL,
      cancel_hr_at = NULL,
      cancel_hr_note = NULL
  WHERE id = v_row.id;

  RETURN jsonb_build_object(
    'ok', true,
    'id', v_row.id,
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
  v_row public.cuti%ROWTYPE;
  v_action text := upper(btrim(coalesce(p_action, '')));
  v_note text := btrim(coalesce(p_alasan, ''));
  v_actor text;
  v_role text;
  v_requester text;
  v_mgr text;
  v_delegators text[];
  v_is_super boolean := false;
  v_cstatus text;
  v_today date := (timezone('Asia/Jakarta', now()))::date;
  v_year integer;
  v_days numeric;
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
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

  SELECT * INTO v_row
  FROM public.cuti
  WHERE id::text = btrim(coalesce(p_id, ''))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pengajuan Time Off tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_requester := upper(btrim(coalesce(v_row.employee_id, '')));
  IF v_requester = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses persetujuan pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_cstatus := upper(coalesce(v_row.cancel_status, ''));
  IF v_cstatus NOT IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Pengajuan ini tidak sedang menunggu persetujuan pembatalan.' USING ERRCODE = '22023';
  END IF;

  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  v_mgr := public.rh_employee_manager_id(v_row.employee_id);

  IF v_cstatus = 'PENDING_ATASAN' THEN
    IF NOT (v_mgr <> '' AND (v_actor = v_mgr OR v_mgr = ANY(v_delegators))) THEN
      RAISE EXCEPTION 'Anda bukan atasan atau penerima delegasi yang berwenang.' USING ERRCODE = '42501';
    END IF;
    IF v_action = 'APPROVE' THEN
      UPDATE public.cuti
      SET cancel_status = 'PENDING_HR',
          cancel_atasan_by = coalesce(nullif(btrim(v_emp.nama), ''), v_actor),
          cancel_atasan_at = now(),
          cancel_atasan_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'cancelStatus', 'PENDING_HR', 'message', 'Pembatalan disetujui atasan, diteruskan ke Superadmin.');
    ELSE
      UPDATE public.cuti
      SET cancel_status = 'DITOLAK',
          cancel_atasan_by = coalesce(nullif(btrim(v_emp.nama), ''), v_actor),
          cancel_atasan_at = now(),
          cancel_atasan_note = v_note
      WHERE id = v_row.id;
      RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'cancelStatus', 'DITOLAK', 'message', 'Permintaan pembatalan ditolak oleh atasan.');
    END IF;
  END IF;

  IF NOT v_is_super THEN
    RAISE EXCEPTION 'Hanya Superadmin (atau penerima delegasi Superadmin) yang dapat memproses tahap akhir.' USING ERRCODE = '42501';
  END IF;

  IF v_action = 'APPROVE' THEN
    UPDATE public.cuti
    SET cancel_status = 'DISETUJUI',
        cancel_hr_by = coalesce(nullif(btrim(v_emp.nama), ''), v_actor),
        cancel_hr_at = now(),
        cancel_hr_note = v_note,
        status_atasan = 'DIBATALKAN',
        status_hr = 'DIBATALKAN',
        cancelled_at = now()
    WHERE id = v_row.id;

    IF upper(coalesce(v_row.kode_cuti, '')) = 'CT' AND to_regclass('public.cuti_tahunan') IS NOT NULL THEN
      v_year := extract(year FROM v_row.tanggal_mulai::date)::integer;
      v_days := coalesce(v_row.total_hari, 0);
      IF v_days > 0 THEN
        UPDATE public.cuti_tahunan
        SET sisa = coalesce(sisa, 0) + v_days
        WHERE upper(btrim(coalesce(employee_id, ''))) = v_requester
          AND tahun = v_year;
      END IF;
    END IF;

    RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'cancelStatus', 'DISETUJUI', 'status', 'DIBATALKAN', 'message', 'Pembatalan Time Off disetujui.');
  ELSE
    UPDATE public.cuti
    SET cancel_status = 'DITOLAK',
        cancel_hr_by = coalesce(nullif(btrim(v_emp.nama), ''), v_actor),
        cancel_hr_at = now(),
        cancel_hr_note = v_note
    WHERE id = v_row.id;
    RETURN jsonb_build_object('ok', true, 'id', v_row.id, 'cancelStatus', 'DITOLAK', 'message', 'Permintaan pembatalan Time Off ditolak.');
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

  v_owner := upper(btrim(coalesce(v_row->>'employee_id', '')));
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

  v_owner := upper(btrim(coalesce(v_row->>'employee_id', '')));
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

  v_mgr := public.rh_employee_manager_id(v_row->>'employee_id');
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
  v_delegators text[];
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

  v_requester := upper(btrim(coalesce(v_row->>'employee_id', '')));
  IF v_requester = v_actor THEN
    RAISE EXCEPTION 'Anda tidak dapat memproses pengajuan milik sendiri.' USING ERRCODE = '42501';
  END IF;

  v_cstatus := upper(btrim(coalesce(v_row->>'cancel_status', '')));
  IF v_cstatus NOT IN ('PENDING_ATASAN', 'PENDING_HR') THEN
    RAISE EXCEPTION 'Pengajuan ini tidak sedang menunggu persetujuan pembatalan.' USING ERRCODE = '22023';
  END IF;

  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super := (v_role = 'SUPERADMIN') OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);
  v_mgr := upper(btrim(coalesce(v_row->>'approval_line_id', public.rh_employee_manager_id(v_row->>'employee_id'), '')));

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
  v_delegators text[];
  v_is_super boolean := false;
  v_cuti jsonb := '[]'::jsonb;
  v_reim jsonb := '[]'::jsonb;
  v_tbl text := public.rh_reimbursement_table_name();
BEGIN
  v_emp := public.session_karyawan(p_token);
  v_actor := upper(btrim(coalesce(v_emp.employee_id, '')));
  v_role := upper(btrim(coalesce(v_emp.role, '')));
  v_delegators := public.rh_delegators_for_actor(v_actor, v_today);
  v_is_super := (v_role IN ('SUPERADMIN', 'ADMIN')) OR public.rh_actor_has_superadmin_delegation(v_actor, v_today);

  IF to_regclass('public.cuti') IS NOT NULL THEN
    SELECT coalesce(jsonb_agg(to_jsonb(c) || jsonb_build_object(
      'nama', coalesce(k.nama, c.employee_id),
      'approval_line_id', k.approval_line_id,
      'approval_line_name', coalesce(m.nama, '')
    ) ORDER BY c.cancel_requested_at DESC NULLS LAST), '[]'::jsonb)
    INTO v_cuti
    FROM public.cuti c
    LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(c.employee_id, '')))
    LEFT JOIN public.karyawan m ON upper(btrim(coalesce(m.employee_id, ''))) = upper(btrim(coalesce(k.approval_line_id, '')))
    WHERE upper(coalesce(c.cancel_status, '')) IN ('PENDING_ATASAN', 'PENDING_HR')
      AND (
        v_is_super
        OR (
          upper(coalesce(c.cancel_status, '')) = 'PENDING_ATASAN'
          AND upper(btrim(coalesce(k.approval_line_id, ''))) <> ''
          AND (
            upper(btrim(coalesce(k.approval_line_id, ''))) = v_actor
            OR upper(btrim(coalesce(k.approval_line_id, ''))) = ANY(v_delegators)
          )
        )
      );
  END IF;

  IF v_tbl <> '' THEN
    EXECUTE format($fmt$
      SELECT coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object(
        'employee_name', coalesce(k.nama, r.employee_id),
        'approval_line_id', k.approval_line_id,
        'approval_line_name', coalesce(m.nama, ''),
        'pending_stage', CASE WHEN upper(coalesce(r.cancel_status, '')) = 'PENDING_HR' THEN 'HR' ELSE 'ATASAN' END
      ) ORDER BY r.cancel_requested_at DESC NULLS LAST), '[]'::jsonb)
      FROM public.%I r
      LEFT JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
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
    $fmt$, v_tbl) INTO v_reim USING v_is_super, v_actor, v_delegators;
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
    SELECT p.oid, pg_get_functiondef(p.oid) AS def
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'hr_save_attendance_adjustment'
  LOOP
    v_def := v_proc.def;
    v_new_def := replace(v_def, 'p_date >= (timezone(''Asia/Jakarta'', now()))::date', 'p_date > (timezone(''Asia/Jakarta'', now()))::date');
    v_new_def := replace(v_new_def, 'p_date >= v_today', 'p_date > v_today');
    v_new_def := replace(v_new_def, 'p_date >= current_date', 'p_date > current_date');
    IF v_new_def <> v_def THEN
      EXECUTE v_new_def;
    END IF;
  END LOOP;
END $$;

-- 13. Catat migrasi di public.hris_feature_migrations & muat ulang schema cache PostgREST.
INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
VALUES (
  '20261203_cancellations_overlap_and_today_adjust_v1',
  now(),
  'Pembatalan pengajuan Time Off & Reimbursement (sebelum & sesudah disetujui), anti-overlap Time Off, dan dukungan penyesuaian absensi hari ini.'
)
ON CONFLICT (migration_key) DO UPDATE
  SET applied_at = EXCLUDED.applied_at,
      notes = EXCLUDED.notes;

COMMIT;

NOTIFY pgrst, 'reload schema';
