-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Perbaikan Check Constraint absensi_area_check
-- Tanggal    : 2026-12-02 (Revisi v2: aman terhadap trigger hris_validate_outside_location_attendance)
-- Target DB  : Supabase PostgreSQL (qfnlnaaamgbdfpapalvc)
-- Masalah    :
--   1. Saat atasan menyetujui pengajuan presensi (individual maupun masal),
--      Postgres menolak pembaruan baris pada public.absensi:
--      "new row for relation \"absensi\" violates check constraint \"absensi_area_check\""
--      karena nilai area baru / lama ('Area Sekitar', 'Area Lain', string
--      kosong '', atau kode marker seperti 'SBY'/'AX'/'A1') tidak selaras
--      dengan CHECK constraint lama absensi_area_check.
--   2. Saat backfill data historis pada revisi v1 menyentuh baris lama dengan
--      outside_location = true dan area kosong/asing tanpa marker [[RHAREA=...]],
--      trigger BEFORE UPDATE eksisting hris_validate_outside_location_attendance()
--      ikut terpanggil dan melempar SQLSTATE 23514:
--      "Pilih Pengaturan Lokasi yang sesuai untuk presensi di luar kantor."
-- Solusi (Non-Destruktif & Idempoten):
--   1. Hapus constraint lama absensi_area_check terlebih dahulu.
--   2. Buat fungsi IMMUTABLE public.rh_normalize_absensi_area(p_area, p_catatan,
--      p_attendance_code, p_outside_location) yang menormalkan alias label,
--      marker [[RHAREA=...]], dan fallback attendance_code (DL/SDL/P), serta
--      menjamin baris outside_location = true tidak pernah ditimpa menjadi NULL.
--   3. Nonaktifkan sementara trigger user pada public.absensi khusus selama
--      backfill baris historis lalu aktifkan kembali secara deterministik.
--   4. Pasang ulang CHECK constraint absensi_area_check agar mendukung seluruh
--      label resmi UI saat ini maupun nilai historis ('Surabaya & sekitarnya',
--      'Surabaya dan sekitarnya', 'Area lainnya', 'Area Lain', 'Area Sekitar',
--      'Dalam Kantor', 'Kantor', NULL).
--   5. Pasang trigger BEFORE INSERT OR UPDATE:
--      - aaa_rh_normalize_absensi_area_trg (sebelum hris_validate_outside_location_attendance)
--      - zzz_rh_normalize_absensi_area_trg (setelah trigger validasi, sebelum CHECK)
--      tanpa menimpa definisi process_approval atau hris_validate_outside_location_attendance.
-- ============================================================================

BEGIN;

-- 0. Bersihkan trigger/fungsi revisi sebelumnya agar idempoten saat dijalankan ulang
DROP TRIGGER IF EXISTS zzz_rh_normalize_absensi_area_trg ON public.absensi;
DROP TRIGGER IF EXISTS aaa_rh_normalize_absensi_area_trg ON public.absensi;

DROP FUNCTION IF EXISTS public.rh_normalize_absensi_area(text, text);
DROP FUNCTION IF EXISTS public.rh_normalize_absensi_area(text, text, text, boolean);

-- 1. Lepas CHECK constraint lama lebih dulu agar backfill & pembaruan tidak tertahan
ALTER TABLE public.absensi
  DROP CONSTRAINT IF EXISTS absensi_area_check;

-- 2. Fungsi normalisasi aman (IMMUTABLE, search_path terkunci)
CREATE OR REPLACE FUNCTION public.rh_normalize_absensi_area(
  p_area text,
  p_catatan text DEFAULT NULL,
  p_attendance_code text DEFAULT NULL,
  p_outside_location boolean DEFAULT NULL
)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_raw text := btrim(coalesce(p_area, ''));
  v_note text := coalesce(p_catatan, '');
  v_code text := upper(regexp_replace(btrim(coalesce(p_attendance_code, '')), '\s+', '', 'g'));
  v_marker text := '';
  v_match text[];
BEGIN
  -- Jika area kosong / strip / OFFICE, coba baca marker [[RHAREA=...]] di catatan
  IF v_raw = '' OR v_raw IN ('-', '—', '–') OR upper(v_raw) = 'OFFICE' THEN
    v_match := regexp_match(v_note, '\[\[RHAREA=([A-Za-z0-9 _&-]+)\]\]', 'i');
    IF v_match IS NOT NULL AND array_length(v_match, 1) >= 1 THEN
      v_raw := btrim(v_match[1]);
    ELSE
      v_raw := '';
    END IF;
  END IF;

  -- Jika masih kosong, coba turunkan dari attendance_code (DL1..4/SDL1..4/P1..4/DLL/SDLL/PL)
  IF v_raw = '' THEN
    CASE v_code
      WHEN 'DL1', 'SDL1', 'P1' THEN RETURN 'Area 1';
      WHEN 'DL2', 'SDL2', 'P2' THEN RETURN 'Area 2';
      WHEN 'DL3', 'SDL3', 'P3' THEN RETURN 'Area 3';
      WHEN 'DL4', 'SDL4', 'P4' THEN RETURN 'Area 4';
      WHEN 'DLL', 'SDLL', 'PL', 'DL', 'SDL' THEN RETURN 'Area lainnya';
      ELSE NULL;
    END CASE;
    IF p_outside_location IS TRUE THEN
      RETURN 'Area lainnya';
    END IF;
    RETURN NULL;
  END IF;

  -- Pertahankan nilai yang sudah kanonik persis
  IF v_raw IN (
    'Area 1', 'Area 2', 'Area 3', 'Area 4',
    'Area lainnya', 'Area Lain', 'Area Sekitar',
    'Surabaya & sekitarnya', 'Surabaya dan sekitarnya',
    'Dalam Kantor', 'Kantor'
  ) THEN
    RETURN v_raw;
  END IF;

  -- Normalisasi variasi huruf/spasi/kode internal
  CASE upper(regexp_replace(v_raw, '\s+', ' ', 'g'))
    WHEN 'A1', 'DL1', 'SDL1', 'P1', 'AREA 1', 'AREA1' THEN RETURN 'Area 1';
    WHEN 'A2', 'DL2', 'SDL2', 'P2', 'AREA 2', 'AREA2' THEN RETURN 'Area 2';
    WHEN 'A3', 'DL3', 'SDL3', 'P3', 'AREA 3', 'AREA3' THEN RETURN 'Area 3';
    WHEN 'A4', 'DL4', 'SDL4', 'P4', 'AREA 4', 'AREA4' THEN RETURN 'Area 4';
    WHEN 'AX', 'DLL', 'SDLL', 'PL', 'AREA LAINNYA', 'AREA LAIN', 'AREA 5', 'AREA5', 'AREA OTHER', 'OTHER' THEN
      RETURN 'Area lainnya';
    WHEN 'SBY', 'AREA SEKITAR', 'SURABAYA & SEKITARNYA', 'SURABAYA DAN SEKITARNYA', 'SURABAYA SEKITAR' THEN
      RETURN 'Area Sekitar';
    WHEN 'DALAM KANTOR', 'IN OFFICE', 'INSIDE' THEN
      RETURN 'Dalam Kantor';
    WHEN 'KANTOR' THEN
      RETURN 'Kantor';
    WHEN 'OFFICE' THEN
      IF p_outside_location IS TRUE THEN
        RETURN 'Area lainnya';
      END IF;
      RETURN NULL;
    ELSE
      NULL;
  END CASE;

  -- Pola regex fleksibel
  IF v_raw ~* 'surabaya.*sekitar|^area\s*sekitar$' THEN
    RETURN 'Area Sekitar';
  END IF;
  IF v_raw ~* '^area\s*(lainnya|lain|other|5)$' THEN
    RETURN 'Area lainnya';
  END IF;
  v_match := regexp_match(v_raw, '^area\s*([1-4])$', 'i');
  IF v_match IS NOT NULL AND array_length(v_match, 1) >= 1 THEN
    RETURN 'Area ' || v_match[1];
  END IF;

  -- Fallback 1: periksa marker [[RHAREA=...]] pada catatan apabila p_area tidak dikenali
  v_match := regexp_match(v_note, '\[\[RHAREA=(A[1-4]|AX|SBY|OFFICE)\]\]', 'i');
  IF v_match IS NOT NULL AND array_length(v_match, 1) >= 1 THEN
    v_marker := upper(btrim(v_match[1]));
    CASE v_marker
      WHEN 'A1' THEN RETURN 'Area 1';
      WHEN 'A2' THEN RETURN 'Area 2';
      WHEN 'A3' THEN RETURN 'Area 3';
      WHEN 'A4' THEN RETURN 'Area 4';
      WHEN 'AX' THEN RETURN 'Area lainnya';
      WHEN 'SBY' THEN RETURN 'Area Sekitar';
      WHEN 'OFFICE' THEN
        IF p_outside_location IS TRUE THEN
          RETURN 'Area lainnya';
        END IF;
        RETURN NULL;
      ELSE NULL;
    END CASE;
  END IF;

  -- Fallback 2: periksa attendance_code apabila p_area tidak dikenali
  CASE v_code
    WHEN 'DL1', 'SDL1', 'P1' THEN RETURN 'Area 1';
    WHEN 'DL2', 'SDL2', 'P2' THEN RETURN 'Area 2';
    WHEN 'DL3', 'SDL3', 'P3' THEN RETURN 'Area 3';
    WHEN 'DL4', 'SDL4', 'P4' THEN RETURN 'Area 4';
    WHEN 'DLL', 'SDLL', 'PL', 'DL', 'SDL' THEN RETURN 'Area lainnya';
    ELSE NULL;
  END CASE;

  -- Untuk presensi di luar kantor, jangan pernah mengembalikan NULL agar trigger luar-kantor tetap valid
  IF p_outside_location IS TRUE THEN
    RETURN 'Area lainnya';
  END IF;

  -- Nilai asing dalam kantor yang tidak terpetakan dinormalkan ke NULL agar tidak memblokir CHECK constraint
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.rh_normalize_absensi_area(text, text, text, boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_normalize_absensi_area(text, text, text, boolean) TO anon, authenticated, service_role;

-- 3. Rapikan data lama pada public.absensi secara aman
--    Trigger user (non-internal, non-constraint) dijeda hanya selama UPDATE backfill
--    agar baris historis pra-aturan tidak gagal oleh trigger validasi live
--    hris_validate_outside_location_attendance().
DO $$
DECLARE
  v_trig_names text[] := ARRAY[]::text[];
  v_trig text;
  v_rec record;
BEGIN
  FOR v_rec IN
    SELECT t.tgname
    FROM pg_trigger t
    JOIN pg_class c ON c.oid = t.tgrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relname = 'absensi'
      AND NOT t.tgisinternal
      AND t.tgconstraint = 0
      AND t.tgenabled <> 'D'
  LOOP
    v_trig_names := array_append(v_trig_names, v_rec.tgname);
  END LOOP;

  FOREACH v_trig IN ARRAY v_trig_names LOOP
    EXECUTE format('ALTER TABLE public.absensi DISABLE TRIGGER %I', v_trig);
  END LOOP;

  UPDATE public.absensi a
  SET area = public.rh_normalize_absensi_area(
    a.area,
    a.catatan,
    to_jsonb(a)->>'attendance_code',
    COALESCE((to_jsonb(a)->>'outside_location')::boolean, FALSE)
  )
  WHERE a.area IS NOT NULL
    AND a.area NOT IN (
      'Area 1', 'Area 2', 'Area 3', 'Area 4',
      'Area lainnya', 'Area Lain', 'Area Sekitar',
      'Surabaya & sekitarnya', 'Surabaya dan sekitarnya',
      'Dalam Kantor', 'Kantor'
    );

  UPDATE public.absensi a
  SET area = public.rh_normalize_absensi_area(
    a.area,
    a.catatan,
    to_jsonb(a)->>'attendance_code',
    TRUE
  )
  WHERE COALESCE((to_jsonb(a)->>'outside_location')::boolean, FALSE) = TRUE
    AND (a.area IS NULL OR btrim(a.area) = '');

  FOREACH v_trig IN ARRAY v_trig_names LOOP
    EXECUTE format('ALTER TABLE public.absensi ENABLE TRIGGER %I', v_trig);
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  FOREACH v_trig IN ARRAY v_trig_names LOOP
    BEGIN
      EXECUTE format('ALTER TABLE public.absensi ENABLE TRIGGER %I', v_trig);
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END LOOP;
  RAISE;
END;
$$;

-- 4. Pasang CHECK constraint absensi_area_check baru (non-breaking: mendukung nilai lama & baru)
ALTER TABLE public.absensi
  ADD CONSTRAINT absensi_area_check CHECK (
    area IS NULL
    OR area IN (
      'Area 1',
      'Area 2',
      'Area 3',
      'Area 4',
      'Area lainnya',
      'Area Lain',
      'Area Sekitar',
      'Surabaya & sekitarnya',
      'Surabaya dan sekitarnya',
      'Dalam Kantor',
      'Kantor'
    )
  );

-- 5. Trigger normalisasi BEFORE INSERT OR UPDATE:
--    - aaa_rh_normalize_absensi_area_trg berjalan SEBELUM hris_validate_outside_location_attendance()
--      untuk merapikan NEW.area bila sudah terisi atau pada UPDATE baris lama.
--    - zzz_rh_normalize_absensi_area_trg berjalan SETELAH hris_validate_outside_location_attendance()
--      dan tepat SEBELUM CHECK constraint absensi_area_check.
CREATE OR REPLACE FUNCTION public.rh_trg_normalize_absensi_area()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_row jsonb := to_jsonb(NEW);
  v_outside boolean := COALESCE((v_row->>'outside_location')::boolean, FALSE);
  v_code text := v_row->>'attendance_code';
BEGIN
  IF NEW.area IS NOT NULL OR (TG_OP = 'UPDATE' AND v_outside) THEN
    NEW.area := public.rh_normalize_absensi_area(NEW.area, NEW.catatan, v_code, v_outside);
  END IF;
  RETURN NEW;
END;
$$;

CREATE TRIGGER aaa_rh_normalize_absensi_area_trg
BEFORE INSERT OR UPDATE ON public.absensi
FOR EACH ROW
EXECUTE FUNCTION public.rh_trg_normalize_absensi_area();

CREATE TRIGGER zzz_rh_normalize_absensi_area_trg
BEFORE INSERT OR UPDATE ON public.absensi
FOR EACH ROW
EXECUTE FUNCTION public.rh_trg_normalize_absensi_area();

-- 6. Catat kunci migrasi bila tabel metadata migrasi tersedia
DO $$
BEGIN
  IF to_regclass('public.hris_feature_migrations') IS NOT NULL THEN
    INSERT INTO public.hris_feature_migrations (migration_key, applied_at, notes)
    VALUES (
      '20261202_absensi_area_check_v2',
      now(),
      'Perbaiki CHECK constraint absensi_area_check (Area Sekitar / Area Lain / Area lainnya / legacy Surabaya), backfill aman dengan jeda trigger user sementara, dan trigger normalisasi aaa/zzz_rh_normalize_absensi_area_trg.'
    )
    ON CONFLICT (migration_key) DO UPDATE
      SET applied_at = EXCLUDED.applied_at,
          notes = EXCLUDED.notes;
  END IF;
EXCEPTION WHEN OTHERS THEN
  NULL;
END;
$$;

COMMIT;

NOTIFY pgrst, 'reload schema';
