-- ============================================================================
-- ReHolz HRIS — Migrasi SQL: Bucket Privat 'profile-photos' &
--               'employee-documents' + Helper Backfill Base64 Legacy
-- Tanggal    : 2026-12-13
-- Cakupan    :
--   1. Membuat bucket Storage privat 'profile-photos' (batas 5 MB,
--      JPG/PNG/WEBP) dan 'employee-documents' (batas 10 MB, PDF/JPG/PNG/WEBP)
--      tanpa kebijakan baca publik (signed URL lewat Edge Function 'api').
--   2. Tabel audit upload 'public.hr_profile_photo_uploads' dan
--      'public.hr_employee_document_uploads' (RLS aktif).
--   3. Menambahkan kolom 'storage_path' pada 'public.employee_documents' tanpa
--      merusak kolom/data 'file_data' legacy.
--   4. Memperbarui 'save_my_face', 'hr_save_face_reference',
--      'hr_save_employee_doc', 'hr_get_employee_doc', 'hr_list_employee_docs',
--      dan 'hr_delete_employee_doc' agar menerima path Storage maupun
--      fallback Base64 legacy secara aman.
--   5. Menambahkan RPC otorisasi upload/akses Storage + helper backfill
--      SUPERADMIN-only 'rh_admin_list_legacy_base64_blobs' dan
--      'rh_admin_mark_blob_migrated' untuk memindahkan Base64 lama ke bucket.
-- ============================================================================

BEGIN;

-- 1. Bucket Storage privat untuk Foto Profil & Dokumen Karyawan
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  (
    'profile-photos',
    'profile-photos',
    false,
    5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp']
  ),
  (
    'employee-documents',
    'employee-documents',
    false,
    10485760,
    ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp']
  )
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

-- Hapus policy storage publik bila ada pada kedua bucket privat ini
DO $$
DECLARE
  v_pol record;
BEGIN
  FOR v_pol IN
    SELECT policyname
    FROM pg_policies
    WHERE schemaname = 'storage'
      AND tablename = 'objects'
      AND (policyname ILIKE '%profile%photo%' OR policyname ILIKE '%employee%doc%')
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON storage.objects', v_pol.policyname);
  END LOOP;
END $$;

-- 2. Kolom storage_path pada employee_documents + tabel audit upload
ALTER TABLE public.employee_documents
  ADD COLUMN IF NOT EXISTS storage_path text;

CREATE INDEX IF NOT EXISTS idx_empdoc_storage_path
  ON public.employee_documents USING btree (storage_path)
  WHERE storage_path IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.hr_profile_photo_uploads (
  storage_path text PRIMARY KEY,
  target_employee_id text NOT NULL REFERENCES public.karyawan(employee_id) ON DELETE CASCADE,
  actor_employee_id text NOT NULL REFERENCES public.karyawan(employee_id) ON DELETE CASCADE,
  uploaded_at timestamp with time zone,
  applied_at timestamp with time zone,
  expires_at timestamp with time zone NOT NULL,
  created_at timestamp with time zone NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_hr_profile_photo_uploads_owner
  ON public.hr_profile_photo_uploads USING btree (target_employee_id, expires_at DESC);

ALTER TABLE public.hr_profile_photo_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.hr_profile_photo_uploads FROM PUBLIC;
GRANT ALL ON TABLE public.hr_profile_photo_uploads TO service_role;

CREATE TABLE IF NOT EXISTS public.hr_employee_document_uploads (
  storage_path text PRIMARY KEY,
  employee_id text NOT NULL REFERENCES public.karyawan(employee_id) ON DELETE CASCADE,
  actor_employee_id text NOT NULL REFERENCES public.karyawan(employee_id) ON DELETE CASCADE,
  jenis text,
  filename text,
  mime text,
  document_id text REFERENCES public.employee_documents(id) ON DELETE SET NULL,
  uploaded_at timestamp with time zone,
  expires_at timestamp with time zone NOT NULL,
  created_at timestamp with time zone NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_hr_employee_document_uploads_owner
  ON public.hr_employee_document_uploads USING btree (employee_id, expires_at DESC);

ALTER TABLE public.hr_employee_document_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.hr_employee_document_uploads FROM PUBLIC;
GRANT ALL ON TABLE public.hr_employee_document_uploads TO service_role;

-- 3. RPC Otorisasi Upload & Akses Bucket 'profile-photos'
CREATE OR REPLACE FUNCTION public.authorize_profile_photo_upload(
  p_token text,
  p_target_employee_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_target_id text;
  v_target public.karyawan;
  v_object_path text;
  v_storage_path text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.status_akun, 'AKTIF')) <> 'AKTIF' THEN
    RAISE EXCEPTION 'Akun karyawan tidak aktif.' USING ERRCODE = '42501';
  END IF;

  v_target_id := COALESCE(NULLIF(btrim(coalesce(p_target_employee_id, '')), ''), v_emp.employee_id);
  IF upper(v_target_id) <> upper(btrim(v_emp.employee_id)) THEN
    IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
      RAISE EXCEPTION 'Hanya Superadmin yang dapat mengunggah foto profil karyawan lain.' USING ERRCODE = '42501';
    END IF;
  ELSIF upper(coalesce(v_emp.role, '')) = 'ADMIN' THEN
    RAISE EXCEPTION 'Role Admin tidak dapat mengubah foto profil.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_target
  FROM public.karyawan k
  WHERE upper(btrim(k.employee_id)) = upper(btrim(v_target_id))
  LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan target tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;
  IF upper(coalesce(v_target.status_akun, 'AKTIF')) <> 'AKTIF' THEN
    RAISE EXCEPTION 'Karyawan tidak aktif. Foto referensi tidak diubah.' USING ERRCODE = '42501';
  END IF;

  v_object_path := v_target.employee_id || '/' || gen_random_uuid()::text;
  v_storage_path := 'profile-photos/' || v_object_path;

  DELETE FROM public.hr_profile_photo_uploads
  WHERE target_employee_id = v_target.employee_id
    AND uploaded_at IS NULL
    AND expires_at < now() - interval '1 day';

  INSERT INTO public.hr_profile_photo_uploads (
    storage_path, target_employee_id, actor_employee_id, expires_at
  ) VALUES (
    v_storage_path, v_target.employee_id, v_emp.employee_id, now() + interval '15 minutes'
  );

  RETURN jsonb_build_object(
    'success', true,
    'bucket', 'profile-photos',
    'object_path', v_object_path,
    'storage_path', v_storage_path,
    'target_employee_id', v_target.employee_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_profile_photo_upload(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_profile_photo_upload(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.confirm_profile_photo_upload(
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
  v_clean text := regexp_replace(btrim(coalesce(p_storage_path, '')), '^profile-photos/', '', 'i');
  v_full text := 'profile-photos/' || v_clean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  UPDATE public.hr_profile_photo_uploads
  SET uploaded_at = now()
  WHERE storage_path IN (v_raw, v_full, v_clean)
    AND actor_employee_id = v_emp.employee_id
    AND uploaded_at IS NULL
    AND expires_at > now();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Konfirmasi upload foto profil tidak valid atau kedaluwarsa.' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object('success', true, 'storage_path', v_full, 'object_path', v_clean);
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_profile_photo_upload(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.confirm_profile_photo_upload(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.authorize_profile_photo_access(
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
  v_clean text := regexp_replace(btrim(coalesce(p_storage_path, '')), '^profile-photos/', '', 'i');
  v_full text := CASE WHEN v_clean = '' THEN '' ELSE 'profile-photos/' || v_clean END;
  v_found boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF v_clean = '' OR length(v_raw) > 500 OR v_clean LIKE '%..%' THEN
    RAISE EXCEPTION 'Path foto profil tidak valid.' USING ERRCODE = '22023';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.karyawan k
    WHERE k.face_photo IN (v_raw, v_full, v_clean)
  ) OR EXISTS (
    SELECT 1 FROM public.hr_profile_photo_uploads u
    WHERE u.storage_path IN (v_raw, v_full, v_clean)
      AND (u.actor_employee_id = v_emp.employee_id OR u.target_employee_id = v_emp.employee_id)
  ) INTO v_found;

  IF NOT v_found THEN
    RAISE EXCEPTION 'Foto profil tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  RETURN jsonb_build_object('success', true, 'bucket', 'profile-photos', 'object_path', v_clean, 'storage_path', v_full);
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_profile_photo_access(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_profile_photo_access(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.authorize_profile_photo_access_batch(
  p_token text,
  p_storage_paths text[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_path text;
  v_clean text;
  v_full text;
  v_objects text[] := '{}'::text[];
  v_found boolean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF p_storage_paths IS NULL OR cardinality(p_storage_paths) = 0 OR cardinality(p_storage_paths) > 100 THEN
    RAISE EXCEPTION 'Daftar path foto profil tidak valid (maksimal 100 file per batch).' USING ERRCODE = '22023';
  END IF;

  FOREACH v_path IN ARRAY p_storage_paths LOOP
    v_path := btrim(coalesce(v_path, ''));
    v_clean := regexp_replace(v_path, '^profile-photos/', '', 'i');
    v_full := CASE WHEN v_clean = '' THEN '' ELSE 'profile-photos/' || v_clean END;
    IF v_clean = '' OR length(v_path) > 500 OR v_clean LIKE '%..%' THEN
      RAISE EXCEPTION 'Salah satu path foto profil tidak valid.' USING ERRCODE = '22023';
    END IF;
    SELECT EXISTS (
      SELECT 1 FROM public.karyawan k
      WHERE k.face_photo IN (v_path, v_full, v_clean)
    ) OR EXISTS (
      SELECT 1 FROM public.hr_profile_photo_uploads u
      WHERE u.storage_path IN (v_path, v_full, v_clean)
        AND (u.actor_employee_id = v_emp.employee_id OR u.target_employee_id = v_emp.employee_id)
    ) INTO v_found;
    IF NOT v_found THEN
      RAISE EXCEPTION 'Salah satu foto profil tidak ditemukan.' USING ERRCODE = 'P0002';
    END IF;
    v_objects := array_append(v_objects, v_clean);
  END LOOP;

  RETURN jsonb_build_object('success', true, 'bucket', 'profile-photos', 'object_paths', to_jsonb(v_objects));
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_profile_photo_access_batch(text, text[]) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_profile_photo_access_batch(text, text[]) TO anon, authenticated, service_role;

-- 4. Perbarui save_my_face & hr_save_face_reference agar menerima Storage path atau legacy Base64
CREATE OR REPLACE FUNCTION public.save_my_face(
  p_token text,
  p_descriptor double precision[],
  p_photo text DEFAULT NULL::text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_photo text := NULLIF(BTRIM(COALESCE(p_photo, '')), '');
  v_is_bucket boolean := false;
  v_ver integer;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF v_emp.employee_id IS NULL OR v_emp.status_akun <> 'AKTIF' THEN
    RAISE EXCEPTION 'Active employee session required.' USING ERRCODE = '42501';
  END IF;
  IF p_descriptor IS NULL OR array_length(p_descriptor, 1) <> 128 THEN
    RAISE EXCEPTION 'A valid 128-value face descriptor is required.' USING ERRCODE = '22023';
  END IF;

  IF v_photo IS NOT NULL THEN
    IF v_photo ~* '^(profile-photos|fotoreholz)/[^\s]+$' AND v_photo NOT LIKE '%..%' THEN
      v_is_bucket := true;
      IF v_photo ~* '^profile-photos/' THEN
        PERFORM 1 FROM public.hr_profile_photo_uploads u
        WHERE u.storage_path = v_photo
          AND u.target_employee_id = v_emp.employee_id
          AND u.uploaded_at IS NOT NULL;
        IF NOT FOUND AND COALESCE(v_emp.face_photo, '') <> v_photo THEN
          RAISE EXCEPTION 'Upload foto profil belum terkonfirmasi untuk akun ini.' USING ERRCODE = '42501';
        END IF;
      END IF;
    ELSIF length(v_photo) <= 1000000 AND v_photo ~* '^data:image/(jpeg|jpg|png|webp);base64,' THEN
      v_is_bucket := false;
    ELSE
      RAISE EXCEPTION 'Profile photo must be a Storage object path or valid compressed image under 1 MB.' USING ERRCODE = '22023';
    END IF;
  END IF;

  UPDATE public.karyawan
  SET face = p_descriptor::public.vector,
      face_version = COALESCE(face_version, 0) + 1,
      face_photo = COALESCE(v_photo, face_photo),
      face_photo_ver = COALESCE(face_photo_ver, 0) + 1,
      face_updated_at = now(),
      updated_at = now()
  WHERE employee_id = v_emp.employee_id
  RETURNING face_photo_ver INTO v_ver;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee profile was not found.' USING ERRCODE = 'P0002';
  END IF;

  IF v_is_bucket AND v_photo ~* '^profile-photos/' THEN
    UPDATE public.hr_profile_photo_uploads
    SET applied_at = now()
    WHERE storage_path = v_photo
      AND target_employee_id = v_emp.employee_id;
  END IF;

  RETURN json_build_object(
    'success', true,
    'message', 'Profile photo and Face ID updated.',
    'facePhotoVer', COALESCE(v_ver, COALESCE(v_emp.face_photo_ver, 0) + 1),
    'photoPath', CASE WHEN v_is_bucket THEN v_photo ELSE NULL END
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_save_face_reference(
  p_token text,
  p_employee_id text,
  p_descriptor double precision[],
  p_photo text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_actor public.karyawan;
  v_target public.karyawan;
  v_photo text := NULLIF(BTRIM(COALESCE(p_photo, '')), '');
  v_is_bucket boolean := false;
BEGIN
  v_actor := public.session_karyawan(p_token);
  IF v_actor.employee_id IS NULL THEN
    RAISE EXCEPTION 'Sesi tidak valid. Silakan masuk kembali.';
  END IF;
  IF upper(coalesce(v_actor.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can manage employee face references.' USING ERRCODE = '42501';
  END IF;
  IF p_employee_id IS NULL OR length(trim(p_employee_id)) = 0 THEN
    RAISE EXCEPTION 'ID karyawan wajib diisi.';
  END IF;
  IF p_descriptor IS NULL OR array_length(p_descriptor, 1) <> 128 THEN
    RAISE EXCEPTION 'Descriptor wajah tidak valid.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM unnest(p_descriptor) AS d(v)
    WHERE v IS NULL OR v::text IN ('NaN', 'Infinity', '-Infinity')
  ) THEN
    RAISE EXCEPTION 'Descriptor wajah berisi angka tidak valid.';
  END IF;
  IF v_photo IS NULL THEN
    RAISE EXCEPTION 'Foto referensi wajib disertakan.';
  END IF;

  SELECT * INTO v_target
  FROM public.karyawan
  WHERE employee_id = trim(p_employee_id)
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.';
  END IF;
  IF v_target.status_akun IS DISTINCT FROM 'AKTIF' THEN
    RAISE EXCEPTION 'Karyawan tidak aktif. Foto referensi tidak diubah.';
  END IF;

  IF v_photo ~* '^(profile-photos|fotoreholz)/[^\s]+$' AND v_photo NOT LIKE '%..%' THEN
    v_is_bucket := true;
    IF v_photo ~* '^profile-photos/' THEN
      PERFORM 1 FROM public.hr_profile_photo_uploads u
      WHERE u.storage_path = v_photo
        AND u.target_employee_id = v_target.employee_id
        AND u.uploaded_at IS NOT NULL;
      IF NOT FOUND AND COALESCE(v_target.face_photo, '') <> v_photo THEN
        RAISE EXCEPTION 'Upload foto profil karyawan belum terkonfirmasi.' USING ERRCODE = '42501';
      END IF;
    END IF;
  ELSIF length(v_photo) <= 4194304 AND v_photo ~* '^data:image/[^;]+;base64,' THEN
    v_is_bucket := false;
  ELSE
    RAISE EXCEPTION 'Format atau ukuran foto referensi tidak valid.';
  END IF;

  UPDATE public.karyawan
  SET face = p_descriptor::public.vector,
      face_version = COALESCE(face_version, 0) + 1,
      face_photo = v_photo,
      face_photo_ver = COALESCE(face_photo_ver, 0) + 1,
      face_updated_at = now(),
      updated_at = now()
  WHERE employee_id = v_target.employee_id;

  IF v_is_bucket AND v_photo ~* '^profile-photos/' THEN
    UPDATE public.hr_profile_photo_uploads
    SET applied_at = now()
    WHERE storage_path = v_photo
      AND target_employee_id = v_target.employee_id;
  END IF;

  RETURN json_build_object(
    'success', true,
    'message', 'Foto referensi Face ID berhasil diperbarui. Hak akses tidak berubah.',
    'employee_id', v_target.employee_id,
    'photoPath', CASE WHEN v_is_bucket THEN v_photo ELSE NULL END
  );
END;
$$;

-- 5. RPC Otorisasi Upload, Akses, Simpan, Baca, Daftar, & Hapus Bucket 'employee-documents'
CREATE OR REPLACE FUNCTION public.authorize_employee_document_upload(
  p_token text,
  p_nik text,
  p_jenis text DEFAULT 'LAINNYA',
  p_filename text DEFAULT 'dokumen.pdf',
  p_mime text DEFAULT 'application/pdf'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_target public.karyawan;
  v_nik text := btrim(coalesce(p_nik, ''));
  v_jenis text := COALESCE(NULLIF(regexp_replace(upper(btrim(coalesce(p_jenis, ''))), '[^A-Z0-9_-]', '', 'g'), ''), 'LAINNYA');
  v_mime text := lower(btrim(coalesce(p_mime, 'application/pdf')));
  v_ext text;
  v_object_path text;
  v_storage_path text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;
  IF v_nik = '' THEN
    RAISE EXCEPTION 'NIK karyawan wajib diisi.' USING ERRCODE = '22023';
  END IF;
  IF v_mime NOT IN ('application/pdf', 'image/jpeg', 'image/png', 'image/webp') THEN
    RAISE EXCEPTION 'Format dokumen harus PDF, JPG, PNG, atau WEBP.' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_target
  FROM public.karyawan k
  WHERE k.employee_id = v_nik
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  v_ext := CASE v_mime
    WHEN 'application/pdf' THEN 'pdf'
    WHEN 'image/png' THEN 'png'
    WHEN 'image/webp' THEN 'webp'
    ELSE 'jpg'
  END;
  v_object_path := v_target.employee_id || '/' || v_jenis || '/' || gen_random_uuid()::text || '.' || v_ext;
  v_storage_path := 'employee-documents/' || v_object_path;

  DELETE FROM public.hr_employee_document_uploads
  WHERE employee_id = v_target.employee_id
    AND uploaded_at IS NULL
    AND expires_at < now() - interval '1 day';

  INSERT INTO public.hr_employee_document_uploads (
    storage_path, employee_id, actor_employee_id, jenis, filename, mime, expires_at
  ) VALUES (
    v_storage_path, v_target.employee_id, v_emp.employee_id, v_jenis,
    COALESCE(NULLIF(btrim(coalesce(p_filename, '')), ''), 'dokumen.' || v_ext),
    v_mime, now() + interval '15 minutes'
  );

  RETURN jsonb_build_object(
    'success', true,
    'bucket', 'employee-documents',
    'object_path', v_object_path,
    'storage_path', v_storage_path
  );
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_employee_document_upload(text, text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_employee_document_upload(text, text, text, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.confirm_employee_document_upload(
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
  v_clean text := regexp_replace(btrim(coalesce(p_storage_path, '')), '^employee-documents/', '', 'i');
  v_full text := 'employee-documents/' || v_clean;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;

  UPDATE public.hr_employee_document_uploads
  SET uploaded_at = now()
  WHERE storage_path IN (v_raw, v_full, v_clean)
    AND actor_employee_id = v_emp.employee_id
    AND uploaded_at IS NULL
    AND expires_at > now();

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Konfirmasi upload dokumen karyawan tidak valid atau kedaluwarsa.' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object('success', true, 'storage_path', v_full, 'object_path', v_clean);
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_employee_document_upload(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.confirm_employee_document_upload(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.authorize_employee_document_access(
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
  v_clean text := regexp_replace(btrim(coalesce(p_storage_path, '')), '^employee-documents/', '', 'i');
  v_full text := CASE WHEN v_clean = '' THEN '' ELSE 'employee-documents/' || v_clean END;
  v_doc public.employee_documents%ROWTYPE;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF v_clean = '' OR length(v_raw) > 500 OR v_clean LIKE '%..%' THEN
    RAISE EXCEPTION 'Path dokumen karyawan tidak valid.' USING ERRCODE = '22023';
  END IF;

  SELECT d.* INTO v_doc
  FROM public.employee_documents d
  WHERE d.storage_path IN (v_raw, v_full, v_clean)
  ORDER BY d.created_at DESC
  LIMIT 1;

  IF NOT FOUND THEN
    IF upper(coalesce(v_emp.role, '')) = 'SUPERADMIN' AND EXISTS (
      SELECT 1 FROM public.hr_employee_document_uploads u
      WHERE u.storage_path IN (v_raw, v_full, v_clean)
        AND u.actor_employee_id = v_emp.employee_id
    ) THEN
      RETURN jsonb_build_object('success', true, 'bucket', 'employee-documents', 'object_path', v_clean);
    END IF;
    RAISE EXCEPTION 'Dokumen karyawan tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  IF upper(coalesce(v_emp.role, '')) NOT IN ('HR', 'ADMIN', 'SUPERADMIN')
     AND upper(btrim(v_emp.employee_id)) <> upper(btrim(v_doc.employee_id)) THEN
    RAISE EXCEPTION 'Akses ditolak.' USING ERRCODE = '42501';
  END IF;

  RETURN jsonb_build_object('success', true, 'bucket', 'employee-documents', 'object_path', v_clean, 'storage_path', v_full);
END;
$$;

REVOKE ALL ON FUNCTION public.authorize_employee_document_access(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.authorize_employee_document_access(text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.hr_list_employee_docs(
  p_token text,
  p_nik text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_out json;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) NOT IN ('HR', 'ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Akses ditolak.' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.karyawan WHERE employee_id = p_nik) THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  SELECT COALESCE(
    json_agg(
      json_build_object(
        'id', d.id,
        'jenis', d.jenis,
        'filename', d.filename,
        'mime', d.mime,
        'storagePath', d.storage_path,
        'hasFile', (NULLIF(btrim(coalesce(d.storage_path, d.file_data, '')), '') IS NOT NULL),
        'uploadedBy', d.uploaded_by,
        'uploadedAt', to_char(d.created_at AT TIME ZONE 'Asia/Jakarta', 'DD/MM/YYYY HH24:MI')
      ) ORDER BY d.created_at DESC
    ),
    '[]'::json
  )
  INTO v_out
  FROM public.employee_documents d
  WHERE d.employee_id = p_nik;

  RETURN json_build_object('ok', true, 'list', v_out);
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_save_employee_doc(
  p_token text,
  p_nik text,
  p_jenis text,
  p_filename text,
  p_mime text,
  p_base64 text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_id text;
  v_payload text := btrim(coalesce(p_base64, ''));
  v_is_bucket boolean := false;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;
  IF p_nik IS NULL OR trim(p_nik) = '' THEN
    RAISE EXCEPTION 'NIK karyawan wajib diisi.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.karyawan WHERE employee_id = p_nik) THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.';
  END IF;
  IF p_filename IS NULL OR trim(p_filename) = '' THEN
    RAISE EXCEPTION 'Nama file wajib diisi.';
  END IF;

  IF v_payload ~* '^employee-documents/[^\s]+$' AND v_payload NOT LIKE '%..%' THEN
    v_is_bucket := true;
    PERFORM 1 FROM public.hr_employee_document_uploads u
    WHERE u.storage_path = v_payload
      AND u.employee_id = p_nik
      AND u.uploaded_at IS NOT NULL;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Upload dokumen karyawan belum terkonfirmasi.' USING ERRCODE = '42501';
    END IF;
  ELSIF v_payload = '' OR length(v_payload) > 3000000 THEN
    RAISE EXCEPTION 'File kosong atau melebihi batas ukuran.';
  END IF;

  v_id := 'DOC-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));

  INSERT INTO public.employee_documents (
    id, employee_id, jenis, filename, mime, file_data, storage_path, uploaded_by
  )
  VALUES (
    v_id,
    p_nik,
    COALESCE(NULLIF(trim(p_jenis), ''), 'LAINNYA'),
    p_filename,
    COALESCE(NULLIF(trim(p_mime), ''), 'application/octet-stream'),
    CASE WHEN v_is_bucket THEN NULL ELSE v_payload END,
    CASE WHEN v_is_bucket THEN v_payload ELSE NULL END,
    v_emp.employee_id
  );

  IF v_is_bucket THEN
    UPDATE public.hr_employee_document_uploads
    SET document_id = v_id
    WHERE storage_path = v_payload
      AND employee_id = p_nik;
  END IF;

  PERFORM public.log_activity(p_token, 'CREATE', 'KARYAWAN', p_nik, 'Unggah dokumen ' || p_filename);

  RETURN json_build_object(
    'ok', true,
    'id', v_id,
    'storagePath', CASE WHEN v_is_bucket THEN v_payload ELSE NULL END,
    'message', 'Dokumen tersimpan.'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_get_employee_doc(
  p_token text,
  p_id text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_d public.employee_documents;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) NOT IN ('HR', 'ADMIN', 'SUPERADMIN') THEN
    RAISE EXCEPTION 'Akses ditolak.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_d
  FROM public.employee_documents
  WHERE id = p_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dokumen tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  RETURN json_build_object(
    'ok', true,
    'id', v_d.id,
    'filename', v_d.filename,
    'mime', v_d.mime,
    'storagePath', v_d.storage_path,
    'fileData', CASE WHEN NULLIF(btrim(coalesce(v_d.storage_path, '')), '') IS NOT NULL THEN NULL ELSE v_d.file_data END
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.hr_delete_employee_doc(
  p_token text,
  p_id text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_employee_id text;
  v_filename text;
  v_storage_path text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.employee_documents
  WHERE id = p_id
  RETURNING employee_id, filename, storage_path
  INTO v_employee_id, v_filename, v_storage_path;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dokumen tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  PERFORM public.log_activity(
    p_token, 'DELETE', 'KARYAWAN', v_employee_id,
    'Hapus dokumen ' || COALESCE(v_filename, p_id)
  );

  RETURN json_build_object(
    'ok', true,
    'message', 'Dokumen dihapus.',
    'storagePath', v_storage_path
  );
END;
$$;

-- 6. Helper Backfill Legacy Base64 -> Bucket (SUPERADMIN-only, dipanggil Edge Function)
CREATE OR REPLACE FUNCTION public.rh_admin_list_legacy_base64_blobs(
  p_token text,
  p_kind text,
  p_limit integer DEFAULT 10
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_kind text := lower(btrim(coalesce(p_kind, '')));
  v_limit integer := GREATEST(1, LEAST(25, COALESCE(p_limit, 10)));
  v_rows jsonb := '[]'::jsonb;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can migrate legacy Base64 blobs.' USING ERRCODE = '42501';
  END IF;

  IF v_kind = 'profile_photo' THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', k.employee_id,
      'employee_id', k.employee_id,
      'data_url', k.face_photo
    ) ORDER BY k.employee_id), '[]'::jsonb)
    INTO v_rows
    FROM (
      SELECT employee_id, face_photo
      FROM public.karyawan
      WHERE face_photo ~* '^\s*data:image/'
      ORDER BY employee_id
      LIMIT v_limit
    ) k;
  ELSIF v_kind = 'employee_document' THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', d.id,
      'employee_id', d.employee_id,
      'jenis', d.jenis,
      'filename', d.filename,
      'mime', d.mime,
      'data_url', d.file_data
    ) ORDER BY d.created_at), '[]'::jsonb)
    INTO v_rows
    FROM (
      SELECT id, employee_id, jenis, filename, mime, file_data, created_at
      FROM public.employee_documents
      WHERE NULLIF(btrim(coalesce(storage_path, '')), '') IS NULL
        AND NULLIF(btrim(coalesce(file_data, '')), '') IS NOT NULL
      ORDER BY created_at
      LIMIT v_limit
    ) d;
  ELSIF v_kind = 'timeoff_attachment' THEN
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'employee_id', p.employee_id,
      'kode_cuti', p.kode_cuti,
      'data_url', p.dokumen_path
    ) ORDER BY p."timestamp"), '[]'::jsonb)
    INTO v_rows
    FROM (
      SELECT id, employee_id, kode_cuti, dokumen_path, "timestamp"
      FROM public.pengajuan_cuti
      WHERE NULLIF(btrim(coalesce(dokumen_path, '')), '') IS NOT NULL
        AND (
          dokumen_path ~* '^\s*data:'
          OR (length(dokumen_path) > 512 AND regexp_replace(btrim(dokumen_path), '\s+', '', 'g') ~ '^[A-Za-z0-9+/=]+$')
        )
      ORDER BY "timestamp"
      LIMIT v_limit
    ) p;
  ELSE
    RAISE EXCEPTION 'Jenis migrasi blob tidak dikenal: %.', p_kind USING ERRCODE = '22023';
  END IF;

  RETURN jsonb_build_object('ok', true, 'kind', v_kind, 'items', v_rows);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_admin_list_legacy_base64_blobs(text, text, integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_list_legacy_base64_blobs(text, text, integer) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.rh_admin_mark_blob_migrated(
  p_token text,
  p_kind text,
  p_row_id text,
  p_storage_path text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_kind text := lower(btrim(coalesce(p_kind, '')));
  v_row_id text := btrim(coalesce(p_row_id, ''));
  v_path text := btrim(coalesce(p_storage_path, ''));
  v_emp_id text;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can update migrated blob references.' USING ERRCODE = '42501';
  END IF;
  IF v_row_id = '' OR v_path = '' OR v_path LIKE '%..%' THEN
    RAISE EXCEPTION 'Parameter migrasi blob tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF v_kind = 'profile_photo' AND v_path ~* '^profile-photos/' THEN
    UPDATE public.karyawan
    SET face_photo = v_path,
        face_photo_ver = COALESCE(face_photo_ver, 0) + 1,
        updated_at = now()
    WHERE employee_id = v_row_id
      AND face_photo ~* '^\s*data:image/'
    RETURNING employee_id INTO v_emp_id;
  ELSIF v_kind = 'employee_document' AND v_path ~* '^employee-documents/' THEN
    UPDATE public.employee_documents
    SET storage_path = v_path,
        file_data = NULL
    WHERE id = v_row_id
      AND NULLIF(btrim(coalesce(storage_path, '')), '') IS NULL
    RETURNING employee_id INTO v_emp_id;
  ELSIF v_kind = 'timeoff_attachment' AND v_path ~* '^timeoff-attachments/' THEN
    UPDATE public.pengajuan_cuti
    SET dokumen_path = v_path
    WHERE id = v_row_id
      AND (
        dokumen_path ~* '^\s*data:'
        OR (length(dokumen_path) > 512 AND regexp_replace(btrim(dokumen_path), '\s+', '', 'g') ~ '^[A-Za-z0-9+/=]+$')
      )
    RETURNING employee_id INTO v_emp_id;
  ELSE
    RAISE EXCEPTION 'Kombinasi kind dan path migrasi tidak valid.' USING ERRCODE = '22023';
  END IF;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'skipped', true, 'id', v_row_id);
  END IF;

  RETURN jsonb_build_object('ok', true, 'id', v_row_id, 'employee_id', v_emp_id, 'storagePath', v_path);
END;
$$;

REVOKE ALL ON FUNCTION public.rh_admin_mark_blob_migrated(text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.rh_admin_mark_blob_migrated(text, text, text, text) TO anon, authenticated, service_role;

COMMIT;
