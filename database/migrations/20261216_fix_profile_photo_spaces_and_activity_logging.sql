-- ReHolz HRIS: Segmen 24 — Perbaikan Upload Foto Profil & Dokumen untuk ID Karyawan Berspasi + Logging Aktivitas Face ID
-- Masalah yang diselesaikan:
-- 1. authorize_profile_photo_upload membuat path 'profile-photos/<employee_id>/<uuid>' (contoh 'profile-photos/ST 261201/...').
--    Namun save_my_face, hr_save_face_reference, dan hr_save_employee_doc menggunakan regex '[^\s]+$'
--    yang menolak spasi pada employee_id (38 dari 39 karyawan ReHolz memiliki spasi pada employee_id).
-- 2. Pembaruan & reset foto profil / Face ID sebelumnya tidak tercatat ke public.activity_log
--    (trigger audit karyawan mengecualikan kolom face_photo/face).
-- 3. Pencocokan employee_id pada hr_save_face_reference & hr_save_employee_doc diselaraskan
--    dengan authorize_profile_photo_upload memakai upper(btrim(...)).

BEGIN;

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
  IF EXISTS (
    SELECT 1 FROM unnest(p_descriptor) AS d(v)
    WHERE v IS NULL OR v::text IN ('NaN', 'Infinity', '-Infinity')
  ) THEN
    RAISE EXCEPTION 'Face descriptor contains invalid numbers.' USING ERRCODE = '22023';
  END IF;

  IF v_photo IS NOT NULL THEN
    IF v_photo ~* '^(profile-photos|fotoreholz)/[^\r\n\t]+$'
       AND v_photo NOT LIKE '%..%'
       AND v_photo NOT LIKE '%//%'
       AND v_photo !~ '/\s*$'
       AND v_photo !~ '^\s|\s$' THEN
      v_is_bucket := true;
      IF v_photo ~* '^profile-photos/' THEN
        PERFORM 1 FROM public.hr_profile_photo_uploads u
        WHERE u.storage_path = v_photo
          AND upper(btrim(u.target_employee_id)) = upper(btrim(v_emp.employee_id))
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
      AND upper(btrim(target_employee_id)) = upper(btrim(v_emp.employee_id));
  END IF;

  PERFORM public.log_activity(
    p_token,
    'UPDATE_PROFILE_PHOTO',
    'FACE ID',
    v_emp.employee_id,
    'Pembaruan foto profil & Face ID mandiri (' ||
      CASE
        WHEN v_is_bucket THEN v_photo
        WHEN v_photo IS NOT NULL THEN 'base64'
        ELSE 'descriptor'
      END || ', v' || COALESCE(v_ver, COALESCE(v_emp.face_photo_ver, 0) + 1)::text || ')',
    'SUCCESS'
  );

  RETURN json_build_object(
    'success', true,
    'message', 'Profile photo and Face ID updated.',
    'facePhotoVer', COALESCE(v_ver, COALESCE(v_emp.face_photo_ver, 0) + 1),
    'photoPath', CASE WHEN v_is_bucket THEN v_photo ELSE NULL END
  );
END;
$$;

REVOKE ALL ON FUNCTION public.save_my_face(text, double precision[], text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.save_my_face(text, double precision[], text) TO anon, authenticated, service_role;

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
  v_ver integer;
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
  WHERE upper(btrim(employee_id)) = upper(btrim(p_employee_id))
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.';
  END IF;
  IF v_target.status_akun IS DISTINCT FROM 'AKTIF' THEN
    RAISE EXCEPTION 'Karyawan tidak aktif. Foto referensi tidak diubah.';
  END IF;

  IF v_photo ~* '^(profile-photos|fotoreholz)/[^\r\n\t]+$'
     AND v_photo NOT LIKE '%..%'
     AND v_photo NOT LIKE '%//%'
     AND v_photo !~ '/\s*$'
     AND v_photo !~ '^\s|\s$' THEN
    v_is_bucket := true;
    IF v_photo ~* '^profile-photos/' THEN
      PERFORM 1 FROM public.hr_profile_photo_uploads u
      WHERE u.storage_path = v_photo
        AND upper(btrim(u.target_employee_id)) = upper(btrim(v_target.employee_id))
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
  WHERE employee_id = v_target.employee_id
  RETURNING face_photo_ver INTO v_ver;

  IF v_is_bucket AND v_photo ~* '^profile-photos/' THEN
    UPDATE public.hr_profile_photo_uploads
    SET applied_at = now()
    WHERE storage_path = v_photo
      AND upper(btrim(target_employee_id)) = upper(btrim(v_target.employee_id));
  END IF;

  PERFORM public.log_activity(
    p_token,
    'UPDATE_FACE_REFERENCE',
    'FACE ID',
    v_target.employee_id,
    'Superadmin memperbarui foto referensi Face ID untuk ' ||
      COALESCE(NULLIF(btrim(v_target.nama), ''), v_target.employee_id) ||
      ' (' || CASE WHEN v_is_bucket THEN v_photo ELSE 'base64' END ||
      ', v' || COALESCE(v_ver, COALESCE(v_target.face_photo_ver, 0) + 1)::text || ')',
    'SUCCESS'
  );

  RETURN json_build_object(
    'success', true,
    'message', 'Foto referensi Face ID berhasil diperbarui. Hak akses tidak berubah.',
    'employee_id', v_target.employee_id,
    'facePhotoVer', COALESCE(v_ver, COALESCE(v_target.face_photo_ver, 0) + 1),
    'photoPath', CASE WHEN v_is_bucket THEN v_photo ELSE NULL END
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_save_face_reference(text, text, double precision[], text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_save_face_reference(text, text, double precision[], text) TO anon, authenticated, service_role;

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
  v_target_nik text;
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
  SELECT employee_id INTO v_target_nik
  FROM public.karyawan
  WHERE upper(btrim(employee_id)) = upper(btrim(p_nik))
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.';
  END IF;
  IF p_filename IS NULL OR trim(p_filename) = '' THEN
    RAISE EXCEPTION 'Nama file wajib diisi.';
  END IF;

  IF v_payload ~* '^employee-documents/[^\r\n\t]+$'
     AND v_payload NOT LIKE '%..%'
     AND v_payload NOT LIKE '%//%'
     AND v_payload !~ '/\s*$'
     AND v_payload !~ '^\s|\s$' THEN
    v_is_bucket := true;
    PERFORM 1 FROM public.hr_employee_document_uploads u
    WHERE u.storage_path = v_payload
      AND upper(btrim(u.employee_id)) = upper(btrim(v_target_nik))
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
    v_target_nik,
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
      AND upper(btrim(employee_id)) = upper(btrim(v_target_nik));
  END IF;

  PERFORM public.log_activity(p_token, 'CREATE', 'KARYAWAN', v_target_nik, 'Unggah dokumen ' || p_filename, 'SUCCESS');

  RETURN json_build_object(
    'ok', true,
    'id', v_id,
    'storagePath', CASE WHEN v_is_bucket THEN v_payload ELSE NULL END,
    'message', 'Dokumen tersimpan.'
  );
END;
$$;

REVOKE ALL ON FUNCTION public.hr_save_employee_doc(text, text, text, text, text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.hr_save_employee_doc(text, text, text, text, text, text) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.reset_face_registration(
  p_token text,
  p_employee_id text
)
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'pg_catalog', 'public'
AS $$
DECLARE
  v_emp public.karyawan;
  v_target public.karyawan;
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role, '')) <> 'SUPERADMIN' THEN
    RAISE EXCEPTION 'Only Superadmin can perform this action.' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_target
  FROM public.karyawan
  WHERE upper(btrim(employee_id)) = upper(btrim(coalesce(p_employee_id, '')))
  LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Karyawan tidak ditemukan.' USING ERRCODE = 'P0002';
  END IF;

  UPDATE public.karyawan
  SET face = NULL,
      face_photo = NULL,
      face_photo_ver = COALESCE(face_photo_ver, 0) + 1,
      face_updated_at = now(),
      updated_at = now()
  WHERE employee_id = v_target.employee_id;

  UPDATE public.face_sessions
  SET status = 'REVOKED'
  WHERE employee_id = v_target.employee_id
    AND status = 'AUTHORIZED';

  PERFORM public.log_activity(
    p_token,
    'RESET_FACE_ID',
    'FACE ID',
    v_target.employee_id,
    'Face ID & foto profil direset untuk ' || COALESCE(NULLIF(btrim(v_target.nama), ''), v_target.employee_id),
    'SUCCESS'
  );

  RETURN json_build_object('success', true, 'message', 'Face ID & foto berhasil direset.');
END;
$$;

REVOKE ALL ON FUNCTION public.reset_face_registration(text, text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.reset_face_registration(text, text) TO anon, authenticated, service_role;

CREATE TABLE IF NOT EXISTS public.hris_feature_migrations (
  migration_key text PRIMARY KEY,
  applied_at timestamptz NOT NULL DEFAULT now(),
  notes text
);

INSERT INTO public.hris_feature_migrations (migration_key, notes)
VALUES (
  '20261216_fix_profile_photo_spaces_and_activity_logging',
  'Izinkan spasi pada path Storage (employee_id berspasi seperti ST 261201) di save_my_face, hr_save_face_reference, dan hr_save_employee_doc, samakan lookup upper(btrim(...)), serta catat aktivitas Face ID ke activity_log.'
)
ON CONFLICT (migration_key) DO UPDATE
SET applied_at = now(),
    notes = EXCLUDED.notes;

COMMIT;

NOTIFY pgrst, 'reload schema';
