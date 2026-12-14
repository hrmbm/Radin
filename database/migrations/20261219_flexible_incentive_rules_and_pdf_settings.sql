-- Segmen 28: Pemisahan Aturan Baku vs Kelayakan Komponen Insentif (Fleksibel dari Settings rh_app_rules) & Sinkronisasi Penuh Reimbursement

CREATE OR REPLACE FUNCTION public.rh_inc_json_text_array(p_arr jsonb, p_default text[])
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'pg_catalog', 'public'
AS $function$
  SELECT CASE
    WHEN p_arr IS NULL OR jsonb_typeof(p_arr) <> 'array' THEN coalesce(p_default, '{}'::text[])
    ELSE coalesce((
      SELECT array_agg(DISTINCT upper(btrim(elem))) FILTER (WHERE nullif(btrim(elem), '') IS NOT NULL)
      FROM jsonb_array_elements_text(p_arr) AS elem
    ), '{}'::text[])
  END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_inc_component_list(
  p_rules jsonb,
  p_comp text,
  p_field text,
  p_default text[] DEFAULT '{}'::text[]
)
 RETURNS text[]
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_rules jsonb := CASE WHEN jsonb_typeof(p_rules->'incentiveComponentRules') = 'object' THEN p_rules->'incentiveComponentRules' ELSE '{}'::jsonb END;
  v_cfg jsonb := v_rules->upper(btrim(coalesce(p_comp, '')));
BEGIN
  IF v_cfg IS NULL OR jsonb_typeof(v_cfg) <> 'object' OR NOT (v_cfg ? p_field) THEN
    RETURN coalesce(p_default, '{}'::text[]);
  END IF;
  RETURN public.rh_inc_json_text_array(v_cfg->p_field, p_default);
END;
$function$;

CREATE OR REPLACE FUNCTION public.rh_inc_component_eligible(
  p_rules jsonb,
  p_comp text,
  p_employee_id text,
  p_job_code text,
  p_branch text DEFAULT ''::text,
  p_role text DEFAULT ''::text
)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_comp text := upper(btrim(coalesce(p_comp, '')));
  v_emp text := upper(btrim(coalesce(p_employee_id, '')));
  v_job text := upper(btrim(coalesce(p_job_code, '')));
  v_branch text := regexp_replace(upper(btrim(coalesce(p_branch, ''))), '\s+', ' ', 'g');
  v_role text := upper(btrim(coalesce(p_role, '')));
  v_all jsonb := CASE WHEN jsonb_typeof(p_rules->'incentiveComponentRules') = 'object' THEN p_rules->'incentiveComponentRules' ELSE '{}'::jsonb END;
  v_cfg jsonb := coalesce(v_all->v_comp, '{}'::jsonb);
  v_def_mode text := 'ALL_EXCEPT';
  v_def_jobs text[] := '{}'::text[];
  v_def_excl_branches text[] := '{}'::text[];
  v_def_allow_super boolean := false;
  v_enabled boolean := true;
  v_mode text;
  v_jobs text[];
  v_excl_branches text[];
  v_inc_emps text[];
  v_exc_emps text[];
  v_allow_super boolean;
BEGIN
  IF v_comp IN ('EXTRA_TRANSPORT', 'REIMBURSEMENT') THEN
    v_def_mode := 'ONLY_SELECTED';
  END IF;
  IF v_comp IN ('MEAL', 'TRANSPORT') THEN
    v_def_jobs := ARRAY['HYBRID', 'WFA']::text[];
  ELSIF v_comp = 'EXTRA_TRANSPORT' THEN
    v_def_jobs := ARRAY['PM']::text[];
    v_def_excl_branches := ARRAY['PASURUAN']::text[];
  ELSIF v_comp = 'REIMBURSEMENT' THEN
    v_def_jobs := ARRAY['HYBRID', 'WFA']::text[];
    v_def_allow_super := true;
  END IF;

  IF jsonb_typeof(v_cfg) = 'object' AND (v_cfg ? 'enabled') AND jsonb_typeof(v_cfg->'enabled') = 'boolean' THEN
    v_enabled := (v_cfg->>'enabled')::boolean;
  END IF;
  IF NOT v_enabled THEN
    RETURN false;
  END IF;

  v_exc_emps := CASE WHEN jsonb_typeof(v_cfg) = 'object' AND (v_cfg ? 'excludeEmployees')
    THEN public.rh_inc_json_text_array(v_cfg->'excludeEmployees', '{}'::text[])
    ELSE '{}'::text[] END;
  IF v_emp <> '' AND v_emp = ANY(v_exc_emps) THEN
    RETURN false;
  END IF;

  v_inc_emps := CASE WHEN jsonb_typeof(v_cfg) = 'object' AND (v_cfg ? 'includeEmployees')
    THEN public.rh_inc_json_text_array(v_cfg->'includeEmployees', '{}'::text[])
    ELSE '{}'::text[] END;
  IF v_emp <> '' AND v_emp = ANY(v_inc_emps) THEN
    RETURN true;
  END IF;

  IF v_comp = 'EXTRA_TRANSPORT' THEN
    v_excl_branches := CASE WHEN jsonb_typeof(v_cfg) = 'object' AND (v_cfg ? 'excludeHomeBranches')
      THEN public.rh_inc_json_text_array(v_cfg->'excludeHomeBranches', v_def_excl_branches)
      ELSE v_def_excl_branches END;
    IF v_branch <> '' AND v_branch = ANY(v_excl_branches) THEN
      RETURN false;
    END IF;
  END IF;

  IF v_comp = 'REIMBURSEMENT' THEN
    v_allow_super := CASE WHEN jsonb_typeof(v_cfg) = 'object' AND (v_cfg ? 'allowSuperadmin') AND jsonb_typeof(v_cfg->'allowSuperadmin') = 'boolean'
      THEN (v_cfg->>'allowSuperadmin')::boolean
      ELSE v_def_allow_super END;
    IF v_allow_super AND v_role = 'SUPERADMIN' THEN
      RETURN true;
    END IF;
  END IF;

  v_mode := upper(btrim(coalesce(nullif(v_cfg->>'mode', ''), v_def_mode)));
  IF v_mode NOT IN ('ALL_EXCEPT', 'ONLY_SELECTED') THEN
    v_mode := v_def_mode;
  END IF;
  v_jobs := CASE WHEN jsonb_typeof(v_cfg) = 'object' AND (v_cfg ? 'jobCodes')
    THEN public.rh_inc_json_text_array(v_cfg->'jobCodes', v_def_jobs)
    ELSE v_def_jobs END;

  IF v_mode = 'ONLY_SELECTED' THEN
    RETURN (v_job <> '' AND v_job = ANY(v_jobs));
  END IF;
  RETURN NOT (v_job <> '' AND v_job = ANY(v_jobs));
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_get_my_reimbursement_balance(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_today date := (now() AT TIME ZONE 'Asia/Jakarta')::date;
  v_start date; v_end date; v_e_limit numeric(14,2); v_t_limit numeric(14,2);
  v_e_approved numeric(14,2); v_e_pending numeric(14,2); v_t_approved numeric(14,2); v_t_pending numeric(14,2);
  v_e_spent numeric(14,2); v_e_reserved numeric(14,2); v_t_spent numeric(14,2); v_t_reserved numeric(14,2);
BEGIN
  v_emp := public.session_karyawan(p_token);
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;
  IF NOT public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', v_emp.employee_id, v_emp.job_code, v_emp.branch, v_emp.role) THEN
    RAISE EXCEPTION 'Modul reimbursement belum diaktifkan untuk akun atau jabatan Anda sesuai pengaturan.' USING ERRCODE='42501';
  END IF;
  SELECT entertain_limit,transport_limit INTO v_e_limit,v_t_limit FROM public.incentive_reimbursement_limits WHERE id=1;
  SELECT b.period_start,b.period_end INTO v_start,v_end FROM public.hr_reimbursement_period_bounds(v_today) b;
  SELECT coalesce(sum(amount),0) INTO v_e_approved FROM public.hr_reimbursement_requests
    WHERE employee_id=v_emp.employee_id AND category='ENTERTAIN' AND period_start=v_start AND status='DISETUJUI';
  SELECT coalesce(sum(amount),0) INTO v_e_pending FROM public.hr_reimbursement_requests
    WHERE employee_id=v_emp.employee_id AND category='ENTERTAIN' AND period_start=v_start AND status IN ('PENDING_ATASAN','PENDING_HR');
  SELECT coalesce(sum(amount),0) INTO v_t_approved FROM public.hr_reimbursement_requests
    WHERE employee_id=v_emp.employee_id AND category='TRANSPORT' AND period_start=v_start AND status='DISETUJUI';
  SELECT coalesce(sum(amount),0) INTO v_t_pending FROM public.hr_reimbursement_requests
    WHERE employee_id=v_emp.employee_id AND category='TRANSPORT' AND period_start=v_start AND status IN ('PENDING_ATASAN','PENDING_HR');
  v_e_spent:=least(v_e_limit,v_e_approved); v_e_reserved:=least(v_e_pending,greatest(0,v_e_limit-v_e_spent));
  v_t_spent:=least(v_t_limit,v_t_approved); v_t_reserved:=least(v_t_pending,greatest(0,v_t_limit-v_t_spent));
  RETURN jsonb_build_object(
    'ok',true,'period',jsonb_build_object('start_date',v_start,'end_date',v_end),
    'entertain',jsonb_build_object('budget',v_e_limit,'spent',v_e_spent,'pending_reserved',v_e_reserved,'available',greatest(0,v_e_limit-v_e_spent-v_e_reserved)),
    'transport',jsonb_build_object('budget',v_t_limit,'spent',v_t_spent,'pending_reserved',v_t_reserved,'available',greatest(0,v_t_limit-v_t_spent-v_t_reserved))
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_get_my_reimbursement_requests(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_rows jsonb;
  v_entertain_limit numeric(14,2);
  v_transport_limit numeric(14,2);
BEGIN
  v_emp:=public.session_karyawan(p_token);
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;
  IF NOT public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', v_emp.employee_id, v_emp.job_code, v_emp.branch, v_emp.role) THEN
    RAISE EXCEPTION 'Modul reimbursement belum diaktifkan untuk akun atau jabatan Anda sesuai pengaturan.' USING ERRCODE='42501';
  END IF;
  SELECT entertain_limit,transport_limit INTO v_entertain_limit,v_transport_limit FROM public.incentive_reimbursement_limits WHERE id=1;
  WITH active_rows AS (
    SELECT r.*,
      sum(CASE WHEN r.status IN ('PENDING_ATASAN','PENDING_HR','DISETUJUI') THEN r.amount ELSE 0 END)
        OVER(PARTITION BY r.employee_id,r.category,r.period_start ORDER BY r.created_at,r.id
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total
    FROM public.hr_reimbursement_requests r
    WHERE r.employee_id=v_emp.employee_id
      AND r.status IN ('PENDING_ATASAN','PENDING_HR','DISETUJUI','DITOLAK_ATASAN','DITOLAK_HR')
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id',a.id,'category',a.category,'request_date',a.request_date,'amount',a.amount,'note',a.note,
    'attachment_path',a.attachment_path,'status',a.status,'period_start',a.period_start,'period_end',a.period_end,
    'over_budget_amount',CASE WHEN a.status IN ('DITOLAK_ATASAN','DITOLAK_HR') THEN 0 ELSE
      GREATEST(0,a.running_total-CASE WHEN a.category='ENTERTAIN' THEN v_entertain_limit ELSE v_transport_limit END)
      - GREATEST(0,a.running_total-a.amount-CASE WHEN a.category='ENTERTAIN' THEN v_entertain_limit ELSE v_transport_limit END) END,
    'manager_note',a.manager_note,'hr_note',a.hr_note,'created_at',a.created_at
  ) ORDER BY a.created_at DESC),'[]'::jsonb)
  INTO v_rows FROM active_rows a;
  RETURN jsonb_build_object('ok',true,'requests',v_rows);
END;
$function$;

CREATE OR REPLACE FUNCTION public.authorize_reimbursement_attachment_upload(p_token text, p_category text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_category text:=upper(btrim(coalesce(p_category,'')));
  v_path text;
BEGIN
  v_emp:=public.session_karyawan(p_token);
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;
  IF NOT public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', v_emp.employee_id, v_emp.job_code, v_emp.branch, v_emp.role)
     OR v_category NOT IN ('ENTERTAIN','TRANSPORT') THEN
    RAISE EXCEPTION 'Akses upload lampiran reimbursement ditolak.' USING ERRCODE='42501';
  END IF;
  v_path:=v_emp.employee_id||'/'||v_category||'/'||gen_random_uuid()::text;
  INSERT INTO public.hr_reimbursement_attachment_uploads(storage_path,employee_id,category,expires_at)
  VALUES(v_path,v_emp.employee_id,v_category,now()+interval '15 minutes');
  RETURN jsonb_build_object('success',true,'storage_path',v_path);
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_submit_reimbursement_request(p_token text, p_category text, p_tanggal date, p_nominal numeric, p_catatan text DEFAULT ''::text, p_lampiran text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan; v_manager public.karyawan; v_app_rules jsonb := '{}'::jsonb;
  v_category text:=upper(btrim(coalesce(p_category,'')));
  v_start date; v_end date; v_current_start date; v_current_end date; v_budget numeric(14,2); v_approved numeric(14,2); v_pending numeric(14,2);
  v_spent numeric(14,2); v_reserved numeric(14,2); v_available numeric(14,2); v_entertain_limit numeric(14,2); v_transport_limit numeric(14,2);
  v_note text:=btrim(coalesce(p_catatan,'')); v_id text; v_attachment public.hr_reimbursement_attachment_uploads%ROWTYPE;
BEGIN
  v_emp:=public.session_karyawan(p_token);
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;
  IF NOT public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', v_emp.employee_id, v_emp.job_code, v_emp.branch, v_emp.role) THEN
    RAISE EXCEPTION 'Pengajuan reimbursement belum diaktifkan untuk akun atau jabatan Anda sesuai pengaturan.' USING ERRCODE='42501';
  END IF;
  IF v_category NOT IN ('ENTERTAIN','TRANSPORT') THEN RAISE EXCEPTION 'Kategori reimbursement tidak valid.' USING ERRCODE='22023'; END IF;
  IF p_tanggal IS NULL OR p_nominal IS NULL OR p_nominal<=0 THEN RAISE EXCEPTION 'Tanggal dan nominal positif wajib diisi.' USING ERRCODE='22023'; END IF;
  IF length(v_note)>1000 THEN RAISE EXCEPTION 'Catatan maksimal 1.000 karakter.' USING ERRCODE='22023'; END IF;
  SELECT k.* INTO v_manager FROM public.karyawan k
    WHERE k.employee_id=v_emp.approval_line_id AND k.status_akun='AKTIF' AND upper(coalesce(k.role,'')) IN ('KARYAWAN','SUPERADMIN');
  IF v_emp.approval_line_id IS NULL OR v_emp.approval_line_id=v_emp.employee_id OR NOT FOUND THEN
    RAISE EXCEPTION 'Atasan langsung aktif belum ditetapkan. Hubungi HR sebelum mengajukan reimbursement.' USING ERRCODE='22023';
  END IF;
  SELECT b.period_start,b.period_end INTO v_start,v_end FROM public.hr_reimbursement_period_bounds(p_tanggal) b;
  SELECT b.period_start,b.period_end INTO v_current_start,v_current_end
    FROM public.hr_reimbursement_period_bounds((now() AT TIME ZONE 'Asia/Jakarta')::date) b;
  IF p_tanggal<v_current_start OR p_tanggal>(now() AT TIME ZONE 'Asia/Jakarta')::date THEN
    RAISE EXCEPTION 'Tanggal pengeluaran harus berada pada periode payroll berjalan dan tidak boleh di masa depan.' USING ERRCODE='22023';
  END IF;
  SELECT entertain_limit,transport_limit INTO v_entertain_limit,v_transport_limit FROM public.incentive_reimbursement_limits WHERE id=1;
  v_budget:=CASE WHEN v_category='ENTERTAIN' THEN v_entertain_limit ELSE v_transport_limit END;
  INSERT INTO public.hr_reimbursement_period_locks(employee_id,category,period_start) VALUES(v_emp.employee_id,v_category,v_start)
    ON CONFLICT(employee_id,category,period_start) DO UPDATE SET touched_at=now();
  PERFORM 1 FROM public.hr_reimbursement_period_locks WHERE employee_id=v_emp.employee_id AND category=v_category AND period_start=v_start FOR UPDATE;
  SELECT coalesce(sum(amount),0) INTO v_approved FROM public.hr_reimbursement_requests
    WHERE employee_id=v_emp.employee_id AND category=v_category AND period_start=v_start AND status='DISETUJUI';
  SELECT coalesce(sum(amount),0) INTO v_pending FROM public.hr_reimbursement_requests
    WHERE employee_id=v_emp.employee_id AND category=v_category AND period_start=v_start AND status IN ('PENDING_ATASAN','PENDING_HR');
  v_spent:=least(v_budget,v_approved);
  v_reserved:=least(v_pending,greatest(0,v_budget-v_spent));
  v_available:=greatest(0,v_budget-v_spent-v_reserved);
  IF p_nominal>v_available AND v_note='' THEN
    RAISE EXCEPTION 'Catatan wajib diisi untuk pengajuan Over Budget.' USING ERRCODE='22023';
  END IF;
  IF nullif(btrim(coalesce(p_lampiran,'')),'') IS NULL THEN
    RAISE EXCEPTION 'Bukti transaksi wajib dilampirkan.' USING ERRCODE='22023';
  END IF;
  IF p_lampiran IS NOT NULL THEN
    SELECT * INTO v_attachment FROM public.hr_reimbursement_attachment_uploads u
      WHERE u.storage_path=p_lampiran AND u.employee_id=v_emp.employee_id AND u.category=v_category
        AND u.uploaded_at IS NOT NULL AND u.request_id IS NULL AND u.expires_at>now()
      FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Lampiran tidak valid, belum terunggah, atau bukan milik akun Anda.' USING ERRCODE='42501'; END IF;
  END IF;
  v_id:='RMB-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,20));
  INSERT INTO public.hr_reimbursement_requests(id,employee_id,category,request_date,period_start,period_end,amount,
    budget_available_at_submission,over_budget_at_submission,note,attachment_path,status)
  VALUES(v_id,v_emp.employee_id,v_category,p_tanggal,v_start,v_end,p_nominal,v_available,
    greatest(0,p_nominal-v_available),v_note,p_lampiran,'PENDING_ATASAN');
  UPDATE public.hr_reimbursement_attachment_uploads SET request_id=v_id WHERE storage_path=p_lampiran;
  INSERT INTO public.approval_log(id,actor_id,actor_role,action_type,target_id,target_nik,status,alasan)
  VALUES('RMBLOG-'||gen_random_uuid()::text,v_emp.employee_id,v_emp.role,'REIMBURSEMENT_SUBMIT',v_id,v_emp.employee_id,'PENDING_ATASAN',v_note);
  RETURN jsonb_build_object('ok',true,'id',v_id,'status','PENDING_ATASAN','period_start',v_start,'period_end',v_end,
    'over_budget_amount',greatest(0,p_nominal-v_available),'within_budget_amount',least(p_nominal,v_available),
    'message',CASE WHEN p_nominal>v_available THEN 'Pengajuan Over Budget berhasil dikirim ke atasan langsung.' ELSE 'Pengajuan reimbursement berhasil dikirim ke atasan langsung.' END);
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
  v_app_rules jsonb := '{}'::jsonb;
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

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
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
    'hr_approver_name', ha.nama, 'hr_note', r.hr_note,
    'face_photo_ver', COALESCE(k.face_photo_ver, 0), 'facePhotoVer', COALESCE(k.face_photo_ver, 0)
  ) ORDER BY r.created_at), '[]'::jsonb)
  INTO v_rows
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON upper(btrim(coalesce(k.employee_id, ''))) = upper(btrim(coalesce(r.employee_id, '')))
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
    AND public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role);

  RETURN jsonb_build_object('ok', true, 'requests', v_rows);
END;
$function$;

CREATE OR REPLACE FUNCTION public.hr_get_reimbursement_recap(p_token text, p_start_date date, p_end_date date, p_employee_id text DEFAULT NULL::text, p_status text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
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

  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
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
        (v_status_filter = '' AND r.status = 'DISETUJUI' AND public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role))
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

CREATE OR REPLACE FUNCTION public.hr_get_pending_reimbursement_tracking(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
  v_rows jsonb;
BEGIN
  v_emp:=public.session_karyawan(p_token);
  IF upper(coalesce(v_emp.role,'')) NOT IN ('HR','ADMIN','SUPERADMIN') THEN
    RAISE EXCEPTION 'Akses monitoring pending reimbursement hanya untuk HR, ADMIN, dan SUPERADMIN.' USING ERRCODE='42501';
  END IF;
  IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
    SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'id',r.id,'request_id',r.id,'employee_id',r.employee_id,'employee_name',coalesce(k.nama,r.employee_id),
    'category',r.category,'request_date',r.request_date,'amount',r.amount,'note',r.note,
    'period_start',r.period_start,'period_end',r.period_end,'status',r.status,
    'pending_stage',CASE WHEN r.status='PENDING_ATASAN' THEN 'ATASAN' ELSE 'HR' END,
    'pending_with',CASE WHEN r.status='PENDING_ATASAN' THEN coalesce(m.nama,k.approval_line_id,'Atasan belum dipetakan') ELSE 'Superadmin' END,
    'submitted_at',to_char(r.created_at AT TIME ZONE 'Asia/Jakarta','DD/MM/YYYY HH24:MI')
  ) ORDER BY r.created_at DESC),'[]'::jsonb)
  INTO v_rows
  FROM public.hr_reimbursement_requests r
  JOIN public.karyawan k ON k.employee_id=r.employee_id
  LEFT JOIN public.karyawan m ON m.employee_id=k.approval_line_id
  WHERE r.status IN ('PENDING_ATASAN','PENDING_HR')
    AND public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role);
  RETURN jsonb_build_object('ok',true,'records',v_rows,'total',jsonb_array_length(v_rows));
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_reimbursement_approval(p_token text, p_id text, p_action text, p_alasan text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
DECLARE
  v_emp public.karyawan;
  v_owner public.karyawan;
  v_app_rules jsonb := '{}'::jsonb;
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
    IF to_regclass('public.rh_app_rules') IS NOT NULL THEN
      SELECT COALESCE(rules, '{}'::jsonb) INTO v_app_rules FROM public.rh_app_rules WHERE id = 'default' LIMIT 1;
    END IF;
    IF NOT public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', v_owner.employee_id, v_owner.job_code, v_owner.branch, v_owner.role) THEN
      RAISE EXCEPTION 'Persetujuan Reimbursement tidak aktif untuk pengaju ini sesuai pengaturan kelayakan.' USING ERRCODE = '42501';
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

CREATE OR REPLACE FUNCTION public.hris_incentive_calculate(p_start_date date, p_end_date date, p_employee_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
 SET statement_timeout TO '60s'
AS $function$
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
  v_meal_sat_jobs text[] := ARRAY['SS','SM','PM']::text[];
  v_meal_ob_jobs text[] := ARRAY['OB']::text[];
  v_extra_target_branches text[] := ARRAY['PASURUAN']::text[];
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

  v_meal_sat_jobs := public.rh_inc_component_list(v_app_rules, 'MEAL', 'saturdayJobCodes', ARRAY['SS','SM','PM']::text[]);
  v_meal_ob_jobs := public.rh_inc_component_list(v_app_rules, 'MEAL', 'obMealJobCodes', ARRAY['OB']::text[]);
  v_extra_target_branches := public.rh_inc_component_list(v_app_rules, 'EXTRA_TRANSPORT', 'targetBranches', ARRAY['PASURUAN']::text[]);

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
      k.employee_id, k.nama, k.branch, k.organization, k.job_position, k.job_code, k.role,
      k.bank_name, k.bank_account, k.join_date, k.contract_end_date,
      COALESCE(ex.comps, '[]'::jsonb) AS excluded_components,
      COALESCE(da.allowed, v_global_diff_allowed) AS allow_diff_clock_area,
      public.rh_inc_component_eligible(v_app_rules, 'MEAL', k.employee_id, k.job_code, k.branch, k.role) AS comp_meal_ok,
      public.rh_inc_component_eligible(v_app_rules, 'TRANSPORT', k.employee_id, k.job_code, k.branch, k.role) AS comp_transport_ok,
      public.rh_inc_component_eligible(v_app_rules, 'PHONE', k.employee_id, k.job_code, k.branch, k.role) AS comp_phone_ok,
      public.rh_inc_component_eligible(v_app_rules, 'OUTSIDE', k.employee_id, k.job_code, k.branch, k.role) AS comp_outside_ok,
      public.rh_inc_component_eligible(v_app_rules, 'EXTRA_TRANSPORT', k.employee_id, k.job_code, k.branch, k.role) AS comp_extra_transport_ok,
      public.rh_inc_component_eligible(v_app_rules, 'FAMILY_TRIP', k.employee_id, k.job_code, k.branch, k.role) AS comp_family_trip_ok,
      public.rh_inc_component_eligible(v_app_rules, 'PIKET', k.employee_id, k.job_code, k.branch, k.role) AS comp_piket_ok,
      public.rh_inc_component_eligible(v_app_rules, 'REIMBURSEMENT', k.employee_id, k.job_code, k.branch, k.role) AS comp_reimb_ok
    FROM public.karyawan k
    LEFT JOIN emp_exclusions ex ON ex.employee_id = k.employee_id
    LEFT JOIN diff_area_emps da ON da.emp_key = upper(btrim(k.employee_id))
    WHERE k.status_akun = 'AKTIF'
      AND (p_employee_id IS NULL OR k.employee_id = p_employee_id)
      AND NOT COALESCE(ex.comps ? 'ALL', false)
  ), target_offices AS (
    SELECT lk.latitude, lk.longitude, GREATEST(COALESCE(lk.radius_m, 150), 150) AS radius_m,
      regexp_replace(upper(btrim(coalesce(lk.branch,''))), '\s+', ' ', 'g') AS branch_upper
    FROM public.lokasi_kantor lk
    WHERE lk.status = 'AKTIF'
      AND regexp_replace(upper(btrim(coalesce(lk.branch,''))), '\s+', ' ', 'g') = ANY(v_extra_target_branches)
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
        max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.area IS NOT NULL),
        max(a.catatan) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI')),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS clock_in_area,
      public.rh_normalize_absensi_area(
        max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.area IS NOT NULL),
        max(a.catatan) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI')),
        NULL,
        bool_or(a.outside_location) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI'))
      ) AS clock_out_area,
      public.rh_normalize_absensi_area(
        COALESCE(
          max(a.area) FILTER (WHERE a.tipe='PULANG' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
          max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.outside_location IS TRUE AND a.area IS NOT NULL),
          max(a.area) FILTER (WHERE a.tipe='MASUK' AND a.status_approval IN ('VALID','DISETUJUI') AND a.area IS NOT NULL)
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
      WHERE e.comp_extra_transport_ok
        AND NOT (e.excluded_components ? 'EXTRA_TRANSPORT')
        AND a.status_approval IN ('VALID','DISETUJUI')
        AND a.tipe IN ('MASUK','PULANG')
        AND (
          regexp_replace(upper(btrim(coalesce(a.branch_target,''))), '\s+', ' ', 'g') = ANY(v_extra_target_branches)
          OR (
            COALESCE(a.outside_location, FALSE) = FALSE
            AND EXISTS (
              SELECT 1 FROM unnest(v_extra_target_branches) AS tb(bname)
              WHERE regexp_replace(upper(btrim(coalesce(a.catatan,''))), '\s+', ' ', 'g') ~* ('\y' || regexp_replace(tb.bname, '[^A-Z0-9 ]', '', 'g') || '\y')
            )
          )
          OR (
            a.latitude IS NOT NULL AND a.longitude IS NOT NULL
            AND EXISTS (
              SELECT 1 FROM target_offices po
              WHERE public.haversine_m(a.latitude, a.longitude, po.latitude, po.longitude) <= po.radius_m
            )
          )
        )
      UNION ALL
      SELECT e.employee_id::text AS emp_id, sc.checkpoint_date::date AS visit_date, 'CHECKPOINT'::text AS src
      FROM public.sales_checkpoints sc
      JOIN employees e ON upper(btrim(e.employee_id)) = upper(btrim(sc.employee_id))
      WHERE e.comp_extra_transport_ok
        AND NOT (e.excluded_components ? 'EXTRA_TRANSPORT')
        AND sc.checkpoint_date BETWEEN p_start_date AND p_end_date
        AND upper(coalesce(sc.status,'')) <> 'DIBATALKAN'
        AND upper(coalesce(sc.cancel_status,'')) <> 'DISETUJUI'
        AND (
          (
            sc.latitude IS NOT NULL AND sc.longitude IS NOT NULL
            AND EXISTS (
              SELECT 1 FROM target_offices po
              WHERE public.haversine_m(sc.latitude, sc.longitude, po.latitude, po.longitude) <= po.radius_m
            )
          )
          OR EXISTS (
            SELECT 1 FROM unnest(v_extra_target_branches) AS tb(bname)
            WHERE coalesce(sc.start_from,'') || ' ' || coalesce(sc.remarks,'') || ' ' || coalesce(sc.note,'') || ' ' || coalesce(sc.company_firm,'')
              ~* ('(kantor\s*' || regexp_replace(tb.bname, '[^A-Z0-9 ]', '', 'g') || '|\y' || regexp_replace(tb.bname, '[^A-Z0-9 ]', '', 'g') || '\y)')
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
        WHEN d.clock_in IS NOT NULL AND (
          COALESCE(d.attendance_marker,'') ~ '^(DL|SDL)'
          OR (
            COALESCE(d.attendance_marker,'') !~ '^P'
            AND (
              COALESCE(d.clock_in_area,'') = 'Area Sekitar'
              OR (COALESCE(d.clock_in_outside,false) IS TRUE AND COALESCE(d.clock_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain','Area Sekitar'))
            )
          )
        ) THEN 'ON_TIME'
        ELSE d.punctuality_status
      END AS effective_punctuality_status,
      CASE
        WHEN d.clock_in IS NOT NULL AND (
          COALESCE(d.attendance_marker,'') ~ '^(DL|SDL)'
          OR (
            COALESCE(d.attendance_marker,'') !~ '^P'
            AND (
              COALESCE(d.clock_in_area,'') = 'Area Sekitar'
              OR (COALESCE(d.clock_in_outside,false) IS TRUE AND COALESCE(d.clock_in_area,'') IN ('Area 1','Area 2','Area 3','Area 4','Area Lain','Area Sekitar'))
            )
          )
        ) THEN TRUE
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
      e.comp_meal_ok,
      e.comp_transport_ok,
      e.comp_phone_ok,
      e.comp_outside_ok,
      e.comp_piket_ok,
      (NOT e.comp_meal_ok AND NOT e.comp_transport_ok) AS is_flexible_no_allowance,
      CASE WHEN e.comp_outside_ok AND NOT (e.excluded_components ? 'OUTSIDE') AND (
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
      (e.comp_transport_ok AND NOT (e.excluded_components ? 'TRANSPORT')
        AND c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside
        AND (NOT coalesce((v_cfg->'eligibility'->>'transport_exclude_outside')::boolean, true) OR NOT c.outside_flag)
        AND coalesce(c.attendance_marker,'') NOT IN ('P1','P2','P3','P4','PL','SDL1','SDL2','SDL3','SDL4','SDLL')) AS transport_eligible,
      (e.comp_phone_ok AND NOT (e.excluded_components ? 'PHONE')
        AND c.any_final AND NOT c.timeoff_conflict AND NOT c.sick_outside
        AND (coalesce((v_cfg->'eligibility'->>'phone_include_outside')::boolean, true) OR NOT c.outside_flag)) AS phone_eligible,
      (e.comp_meal_ok AND NOT (e.excluded_components ? 'MEAL')
        AND c.valid_clock_in AND NOT c.timeoff_conflict AND NOT c.sick_outside
        AND (NOT coalesce((v_cfg->'eligibility'->>'meal_exclude_outside')::boolean, true) OR NOT c.outside_flag)
        AND (
          NOT coalesce((v_cfg->'eligibility'->>'meal_saturday_only_field_leads')::boolean, true)
          OR EXTRACT(ISODOW FROM c.tanggal)::integer <> 6
          OR UPPER(COALESCE(e.job_code,'')) = ANY(v_meal_sat_jobs)
        )
        AND (
          NOT coalesce((v_cfg->'eligibility'->>'meal_requires_on_time')::boolean, true)
          OR c.on_time_by_snapshot
        )) AS meal_eligible,
      (e.comp_outside_ok AND NOT (e.excluded_components ? 'OUTSIDE')
        AND (c.sick_outside OR c.any_final) AND NOT c.timeoff_conflict AND (c.sick_outside OR c.area_count <= 1)
        AND (c.sick_outside OR c.outside_flag) AND c.area_rate_key IS NOT NULL
        AND (c.sick_outside OR c.attendance_code IN ('DL1','DL2','DL3','DL4','DLL')
          OR (c.attendance_code IN ('SDL1','SDL2','SDL3','SDL4','SDLL')
            AND coalesce((v_cfg->'eligibility'->>'standby_as_outside')::boolean,true)))) AS outside_eligible,
      CASE
        WHEN e.comp_piket_ok AND NOT (e.excluded_components ? 'PIKET')
         AND coalesce((v_cfg->'eligibility'->>'piket_paid')::boolean, true)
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
      e.comp_extra_transport_ok,
      CASE WHEN r.meal_eligible THEN
        CASE WHEN upper(coalesce(e.job_code,'')) = ANY(v_meal_ob_jobs) THEN coalesce((v_cfg->>'meal_ob')::numeric,0)
             ELSE coalesce((v_cfg->>'meal_other')::numeric,0) END
      ELSE 0 END AS meal_amount_day,
      CASE WHEN r.outside_eligible AND r.outside_rate IS NOT NULL THEN r.outside_rate ELSE 0 END AS outside_amount_day,
      CASE WHEN r.comp_piket_ok AND NOT (r.excluded_components ? 'PIKET')
        AND coalesce((v_cfg->'eligibility'->>'piket_paid')::boolean, true)
        AND r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)
        THEN r.picket_paid_hours * coalesce((v_cfg->>'piket_hourly_rate')::numeric,15000) ELSE 0 END AS picket_amount_day,
      (r.comp_piket_ok AND NOT (r.excluded_components ? 'PIKET')
        AND coalesce((v_cfg->'eligibility'->>'piket_paid')::boolean, true)
        AND r.is_picket AND r.picket_paid_hours >= coalesce((v_cfg->>'piket_min_hours')::integer,4)) AS picket_eligible,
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
          THEN 'Job Code ' || UPPER(COALESCE(e.job_code,'')) || ': tidak menerima uang makan & transport sesuai pengaturan kelayakan.' END,
        CASE WHEN r.valid_clock_in AND NOT r.timeoff_conflict AND NOT r.sick_outside AND NOT r.outside_flag AND r.comp_meal_ok
          AND coalesce((v_cfg->'eligibility'->>'meal_saturday_only_field_leads')::boolean, true)
          AND EXTRACT(ISODOW FROM r.tanggal)::integer = 6
          AND UPPER(COALESCE(e.job_code,'')) <> ALL(v_meal_sat_jobs)
          THEN 'Hari Sabtu (setengah hari): uang makan khusus jabatan ' || COALESCE(NULLIF(array_to_string(v_meal_sat_jobs, ', '), ''), 'tertentu') || '.' END,
        CASE WHEN r.outside_flag AND NOT r.sick_outside AND r.area IS NULL THEN 'Dinas luar tanpa Area tervalidasi pada Clock In/Clock Out; tarif DL tidak dihitung.' END,
        CASE WHEN r.sick_outside AND r.comp_outside_ok AND NOT (r.excluded_components ? 'OUTSIDE') AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif SDR-DL belum aktif: periksa kombinasi Area dan Kode Jabatan pada Formula Insentif.' END,
        CASE WHEN r.outside_eligible AND (r.outside_rate IS NULL OR r.outside_rate <= 0) THEN 'Tarif DL untuk kombinasi Area/Job Code kosong atau nol; nominal tidak dibayarkan.' END,
        CASE WHEN r.valid_clock_in AND r.comp_meal_ok AND r.clock_in IS NOT NULL AND r.effective_punctuality_status IS NULL AND r.scheduled_check_in IS NULL THEN 'Uang makan tidak dihitung: snapshot jadwal masuk tidak tersedia.' END,
        CASE WHEN r.is_picket AND (r.clock_in IS NULL OR r.clock_out IS NULL) THEN 'Piket belum memiliki pasangan Clock In dan Clock Out; jam Piket belum dapat dihitung.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out <= r.clock_in THEN 'Durasi Piket tidak valid: Clock Out tidak setelah Clock In.' END,
        CASE WHEN r.is_picket AND r.clock_in IS NOT NULL AND r.clock_out IS NOT NULL AND r.clock_out > r.clock_in
          AND r.picket_paid_hours < coalesce((v_cfg->>'piket_min_hours')::integer,4) THEN 'Durasi Piket di bawah ' || coalesce((v_cfg->>'piket_min_hours')::integer,4) || ' jam; nominal Piket Rp0.' END,
        CASE WHEN r.is_picket AND r.clock_in_status NOT IN ('VALID','DISETUJUI') THEN 'Piket belum mendapat persetujuan final; nominal Piket tidak dihitung.' END,
        CASE WHEN r.is_picket AND r.clock_out_status NOT IN ('VALID','DISETUJUI') THEN 'Clock Out Piket belum mendapat persetujuan final; nominal Piket tidak dihitung.' END,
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
    WHERE e.comp_reimb_ok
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
      e.comp_extra_transport_ok,
      count(*) FILTER (WHERE d.attendance_eligible) AS attendance_days,
      count(*) FILTER (WHERE d.meal_eligible) AS punctual_days,
      coalesce(sum(d.meal_amount_day),0)::numeric(18,0) AS meal_amount,
      count(*) FILTER (WHERE d.transport_eligible) AS transport_days,
      CASE WHEN (NOT e.comp_transport_ok) OR (e.excluded_components ? 'TRANSPORT') THEN 0
           WHEN count(*) FILTER (WHERE d.transport_eligible) >= coalesce((v_cfg->>'transport_threshold')::integer,25)
        THEN coalesce((v_cfg->>'transport_cap')::numeric,0)
        ELSE (count(*) FILTER (WHERE d.transport_eligible) * coalesce((v_cfg->>'transport_daily')::numeric,0)) END::numeric(18,0) AS transport_amount,
      count(*) FILTER (WHERE d.phone_eligible) AS phone_days,
      CASE WHEN (NOT e.comp_phone_ok) OR (e.excluded_components ? 'PHONE') THEN 0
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
      CASE WHEN e.comp_family_trip_ok AND NOT (e.excluded_components ? 'FAMILY_TRIP')
        AND v_is_period_ended
        AND v_family_trip_rate > 0
        AND COALESCE(epf.scheduled_work_days,0)>0
        AND epf.outside_work_days=epf.scheduled_work_days
        AND COALESCE(epf.schedule_unknown_days,0)=0
        AND COALESCE(epf.returned_home,FALSE)=FALSE
        THEN round(v_family_trip_rate) ELSE 0 END::numeric(18,0) AS family_trip_amount,
      CASE WHEN e.comp_extra_transport_ok AND NOT (e.excluded_components ? 'EXTRA_TRANSPORT')
        AND COALESCE(pp.pasuruan_days,0)>0
        AND v_pm_pasuruan_rate > 0
        THEN round(pp.pasuruan_days * v_pm_pasuruan_rate) ELSE 0 END::numeric(18,0) AS extra_transport_amount,
      COALESCE(epf.scheduled_work_days,0) AS family_trip_scheduled_work_days,
      COALESCE(epf.outside_work_days,0) AS family_trip_outside_work_days,
      COALESCE(epf.returned_home,FALSE) AS returned_home,
      COALESCE(epf.family_trip_dates,'[]'::jsonb) AS family_trip_dates,
      COALESCE(epf.special_off_days,0) AS family_trip_special_off_days,
      COALESCE(epf.schedule_unknown_days,0) AS family_trip_schedule_unknown_days,
      CASE WHEN (NOT e.comp_extra_transport_ok) OR (e.excluded_components ? 'EXTRA_TRANSPORT') THEN 0 ELSE COALESCE(pp.pasuruan_days,0) END AS extra_transport_days,
      CASE WHEN (NOT e.comp_extra_transport_ok) OR (e.excluded_components ? 'EXTRA_TRANSPORT') THEN '[]'::jsonb ELSE COALESCE(pp.pasuruan_dates,'[]'::jsonb) END AS extra_transport_dates,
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
        'extra_transport_eligible', (d.pasuruan_visit_flag AND e.comp_extra_transport_ok AND NOT (e.excluded_components ? 'EXTRA_TRANSPORT')),
        'outside_location', d.outside_flag,
        'punctuality_status', d.effective_punctuality_status,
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
      e.bank_name, e.bank_account, e.excluded_components, e.comp_transport_ok, e.comp_phone_ok,
      e.comp_family_trip_ok, e.comp_extra_transport_ok,
      epf.scheduled_work_days, epf.outside_work_days,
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
    'reimbursement_entertain_over_budget_amount',
      GREATEST(0, x.reimbursement_entertain_amount - v_reimbursement_entertain_limit),
    'reimbursement_transport_amount', x.reimbursement_transport_amount,
    'reimbursement_transport_over_budget_amount',
      GREATEST(0, x.reimbursement_transport_amount - v_reimbursement_transport_limit),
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
    'formula', jsonb_build_object(
      'version',v_formula.version_no,
      'effective_from',v_formula.effective_from,
      'config',coalesce(v_formula.config, '{}'::jsonb) || jsonb_build_object(
        'reimbursement_entertain_limit', v_reimbursement_entertain_limit,
        'reimbursement_transport_limit', v_reimbursement_transport_limit,
        'component_rules', coalesce(v_app_rules->'incentiveComponentRules', '{}'::jsonb)
      )
    ),
    'records', v_records
  );
END;
$function$;

GRANT EXECUTE ON FUNCTION public.rh_inc_json_text_array(jsonb, text[]) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rh_inc_component_list(jsonb, text, text, text[]) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.rh_inc_component_eligible(jsonb, text, text, text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_my_reimbursement_balance(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_my_reimbursement_requests(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.authorize_reimbursement_attachment_upload(text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_submit_reimbursement_request(text, text, date, numeric, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_pending_reimbursement_approvals(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_reimbursement_recap(text, date, date, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hr_get_pending_reimbursement_tracking(text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.process_reimbursement_approval(text, text, text, text) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.hris_incentive_calculate(date, date, text) TO anon, authenticated, service_role;

INSERT INTO public.hris_feature_migrations (migration_key, notes)
VALUES (
  '20261219_flexible_incentive_rules_and_pdf_settings',
  'Pemisahan aturan baku insentif dan kelayakan penerima per komponen berbasis rh_app_rules.incentiveComponentRules di hris_incentive_calculate serta 8 RPC reimbursement.'
)
ON CONFLICT (migration_key) DO UPDATE SET
  applied_at = now(),
  notes = EXCLUDED.notes;

NOTIFY pgrst, 'reload schema';
