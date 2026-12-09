import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import vm from 'node:vm';

const ROOT = process.cwd();
const indexHtml = fs.readFileSync(path.join(ROOT, 'index.html'), 'utf8');
const swJs = fs.readFileSync(path.join(ROOT, 'sw.js'), 'utf8');
const sqlMig = fs.readFileSync(
  path.join(ROOT, 'database/migrations/20261208_dashboard_delegation_reimbursement_incentive_fixes.sql'),
  'utf8'
);
const sqlNotifMig = fs.readFileSync(
  path.join(ROOT, 'database/migrations/20261209_backend_10wib_push_and_realtime_notifications.sql'),
  'utf8'
);
const edgeDigestFn = fs.readFileSync(
  path.join(ROOT, 'database/Schema/edge_functions/functions/approver-digest-push/index.ts'),
  'utf8'
);

function extractScriptBlocks(html) {
  const blocks = [];
  const re = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let m;
  while ((m = re.exec(html)) !== null) {
    const attrs = m[1] || '';
    if (/\bsrc\s*=/.test(attrs)) continue;
    blocks.push(m[2] || '');
  }
  return blocks;
}

function loadSlice(startMarker, endMarker, sandboxExtra = {}) {
  const start = indexHtml.indexOf(startMarker);
  const end = indexHtml.indexOf(endMarker, start);
  assert.ok(start >= 0, `Missing start marker: ${startMarker}`);
  assert.ok(end > start, `Missing end marker: ${endMarker}`);
  const code = indexHtml.slice(start, end);
  const ctx = {
    window: {},
    console,
    Intl,
    Date,
    Math,
    Number,
    String,
    Array,
    Object,
    Set,
    Map,
    JSON,
    localStorage: { getItem: () => null, setItem: () => {} },
    ...sandboxExtra
  };
  ctx.window = ctx;
  vm.runInNewContext(code, ctx);
  return ctx;
}

test('HTML inline scripts and service worker parse without syntax errors', () => {
  const blocks = extractScriptBlocks(indexHtml);
  assert.ok(blocks.length >= 2, 'Expected inline <script> blocks in index.html');
  blocks.forEach((code, idx) => {
    assert.doesNotThrow(() => {
      new vm.Script(code, { filename: `index-inline-${idx}.js` });
    }, `Inline script #${idx} syntax error`);
  });
  assert.doesNotThrow(() => {
    new vm.Script(swJs, { filename: 'sw.js' });
  }, 'sw.js syntax error');
});

test('PWA Service Worker & index.html release/cache versions match v14.20.0-backend-push / v98', () => {
  assert.match(swJs, /RH_SW_RELEASE\s*=\s*'v98-backend-push-notif'/);
  assert.match(swJs, /RH_SHELL_CACHE\s*=\s*'rehholz-app-shell-v98'/);
  assert.match(swJs, /RH_EXPECTED_HTML_RELEASE\s*=\s*'v14\.20\.0-backend-push'/);
  assert.match(indexHtml, /<meta\s+name="reholz-release"\s+content="v14\.20\.0-backend-push">/);
  assert.match(indexHtml, /sw\.js\?v=98/);
});

test('Legacy client-side 10:00 WIB notification timers and Web Audio chime code are completely removed', () => {
  const removedFrontendTokens = [
    'rhComputeApproverNotificationState',
    'RH_NOTIF_SOUND_KEY',
    'rhIsNotifSoundEnabled',
    'rhSetNotifSoundEnabled',
    'rhPlayNotificationChime',
    'rhCheck10WibApproverNotification',
    'rhRenderMobileNotifBar',
    'rhInit10WibApproverTimer',
    'rhMobileNotifBar',
    'rkNotifReminderBar',
    'rkNotifTest10Btn',
    'rkNotifSoundBtn',
    'REHOLZ_PLAY_NOTIF_SOUND',
    'periodicsync',
    'APPROVER_REMINDER_CHECK'
  ];
  for (const token of removedFrontendTokens) {
    assert.equal(indexHtml.includes(token), false, `Legacy notification token still present in index.html: ${token}`);
  }

  const removedSwTokens = [
    'RH_NOTIF_DB_NAME',
    'reholz_pwa_notif_v1',
    'maybeShow10WibApproverNotification',
    'notifyOpenClientsToPlayChime',
    'getWibClock',
    'REHOLZ_PLAY_NOTIF_SOUND',
    'APPROVER_REMINDER_CHECK',
    'periodicsync',
    'reholz-approver-10wib\''
  ];
  for (const token of removedSwTokens) {
    assert.equal(swJs.includes(token), false, `Legacy notification token still present in sw.js: ${token}`);
  }
});

test('Backend 10:00 WIB pg_cron + Web Push + Supabase Realtime pipeline is wired end-to-end', () => {
  // Service worker handles OS push notifications natively (silent: false)
  assert.match(swJs, /self\.addEventListener\('push'/);
  assert.match(swJs, /silent:\s*false/);
  assert.match(swJs, /renotify:\s*true/);
  assert.match(swJs, /vibrate:\s*\[220,\s*100,\s*220,\s*100,\s*280\]/);
  assert.match(swJs, /REHOLZ_OPEN_APPROVALS/);

  // Frontend subscribes to PushManager & Supabase Realtime digest table
  assert.match(indexHtml, /rh_get_push_public_config/);
  assert.match(indexHtml, /rh_upsert_push_subscription/);
  assert.match(indexHtml, /rh_remove_push_subscription/);
  assert.match(indexHtml, /hris_approval_digest_logs/);
  assert.match(indexHtml, /approver-digest-push\?action=public_key/);
  assert.match(indexHtml, /rhInitBackendNotifications/);
  assert.match(indexHtml, /rhCleanupBackendNotifications/);

  // SQL migration schedules 10:00 WIB ('0 3 * * *' UTC) & collects digests including delegations
  assert.match(sqlNotifMig, /hris_push_subscriptions/);
  assert.match(sqlNotifMig, /hris_approval_digest_logs/);
  assert.match(sqlNotifMig, /supabase_realtime/);
  assert.match(sqlNotifMig, /rh_collect_daily_approver_digests/);
  assert.match(sqlNotifMig, /rh_delegators_for_actor/);
  assert.match(sqlNotifMig, /rh_actor_has_superadmin_delegation/);
  assert.match(sqlNotifMig, /'0 3 \* \* \*'/);
  assert.match(sqlNotifMig, /rh_trigger_10wib_digest_job/);

  // Edge function sends encrypted Web Push notifications
  assert.match(edgeDigestFn, /webpush\.sendNotification/);
  assert.match(edgeDigestFn, /rh_collect_daily_approver_digests/);
  assert.match(edgeDigestFn, /rh_mark_digest_push_result/);
  assert.match(edgeDigestFn, /rh_deactivate_push_endpoint/);
});

test('rhComputeIncentiveRowTotals honors flexible excluded_components (partial and ALL)', () => {
  const ctx = loadSlice(
    'function rhComputeIncentiveRowTotals(row, formula)',
    'function rhComputeIncentiveBkkBreakdown('
  );
  const baseRow = {
    job_code: 'STAFF',
    meal_amount: 100000,
    meal_days: 5,
    transport_amount: 76925,
    transport_days: 5,
    phone_amount: 19230,
    phone_days: 5,
    outside_amount: 150000,
    area_1_amount: 150000,
    picket_amount: 60000,
    picket_hours: 4
  };
  const partial = ctx.rhComputeIncentiveRowTotals({
    ...baseRow,
    excluded_components: ['MEAL', 'TRANSPORT']
  }, {});
  assert.equal(partial.meal, 0);
  assert.equal(partial.mealDays, 0);
  assert.equal(partial.transport, 0);
  assert.equal(partial.transportDays, 0);
  assert.equal(partial.phone, 19230);
  assert.equal(partial.outside, 150000);
  assert.equal(partial.picket, 60000);
  assert.equal(partial.total, 19230 + 150000 + 60000);

  const full = ctx.rhComputeIncentiveRowTotals({
    ...baseRow,
    excluded_components: ['ALL']
  }, {});
  assert.equal(full.total, 0);
  assert.equal(full.meal, 0);
  assert.equal(full.phone, 0);
  assert.equal(full.outside, 0);
});

test('Delegation helpers normalize legacy keys and grant effective approver & acting rights', () => {
  const ctx = loadSlice(
    'function rhApprovalTodayIso(',
    'function rhDefaultRolePermissions('
  );
  const normalized = ctx.rhNormalizeApprovalDelegations([
    {
      from_nik: 'EMP-MGR',
      to_nik: 'EMP-DEL',
      start_date: '2025-01-01',
      end_date: '2099-12-31',
      active: true
    }
  ]);
  assert.equal(normalized.length, 1);
  assert.equal(normalized[0].delegatorNik, 'EMP-MGR');
  assert.equal(normalized[0].delegateNik, 'EMP-DEL');

  const rules = { approvalDelegations: normalized };
  const user = { nik: 'EMP-DEL', role: 'KARYAWAN', hasSubordinates: false };
  assert.equal(ctx.rhIsEffectiveApproverUser(user, false, rules, [], '2026-12-08'), true);
  assert.equal(
    ctx.rhCanActApprovalWithDelegation(
      'cuti',
      { approvalLineId: 'EMP-MGR', nik: 'EMP-STAFF', statusAtasan: 'PENDING', statusHR: 'PENDING' },
      user,
      rules,
      [],
      '2026-12-08'
    ),
    true
  );
  assert.equal(
    ctx.rhCanActApprovalWithDelegation(
      'reimbursement',
      { approval_line_id: 'EMP-MGR', nik: 'EMP-STAFF', status: 'PENDING_ATASAN', pending_stage: 'ATASAN' },
      user,
      rules,
      [],
      '2026-12-08'
    ),
    true
  );
});

test('Sidebar, Settings hub, Area Lain modal, and Saturday meal controls exist in expected locations', () => {
  // Rekap Reimbursement in sidebar + page container
  assert.match(indexHtml, /<button data-p="reimbursementRecap">[\s\S]*?Rekap Reimbursement<\/button>/);
  assert.match(indexHtml, /<section class="rk-page" id="rkp-reimbursementRecap"><\/section>/);
  assert.match(indexHtml, /function renderReimbursementRecapPage\(\)/);

  // Setting Insentif moved out of Insentif group and into Settings hub
  const insentifGroupMatch = indexHtml.match(/Insentif<span class="rk-chev">[\s\S]*?<\/div>\s*<\/div>/);
  assert.ok(insentifGroupMatch, 'Insentif sidebar group exists');
  assert.doesNotMatch(insentifGroupMatch[0], /data-p="incentive-settings"/);
  assert.match(indexHtml, /SETTINGS_SUBPAGES\s*=\s*\[[^\]]*'incentive-settings'/);

  // Area Lain warning copy & green/red choices
  assert.match(indexHtml, /id="ovAreaLainWarn"/);
  assert.match(indexHtml, /Pilih Area ini jika anda sedang ditugaskan untuk Dinas Luar \(tidak berada di sekitar kota homebase anda bekerja\)/);
  assert.match(indexHtml, /id="btnAreaSekitar"[^>]*>Pilih area sekitar<\/button>/);
  assert.match(indexHtml, /id="btnLanjutkanAreaLain"[^>]*>Lanjutkan Area Lain<\/button>/);

  // Saturday meal & flexible exclusions
  assert.match(indexHtml, /meal_saturday_only_field_leads/);
  assert.match(indexHtml, /INCENTIVE_EXCLUSION_COMPONENTS/);
});

test('SQL migration includes all required RPC updates & fixes', () => {
  assert.match(sqlMig, /rh_is_employee_scheduled_workday/);
  assert.match(sqlMig, /hr_attendance_today/);
  assert.match(sqlMig, /hr_get_dashboard_panels/);
  assert.match(sqlMig, /excluded_components/);
  assert.match(sqlMig, /hr_set_incentive_employee_exclusion/);
  assert.match(sqlMig, /meal_saturday_only_field_leads/);
  assert.match(sqlMig, /rh_cp_is_actor_delegate_or_mgr/);
  assert.match(sqlMig, /hr_get_reimbursement_recap/);
});

test('SQL 20261210 + server.js + index.html cover MO/CI checkpoints, diff-area rules, Pasuruan PM & JSON probe fix', () => {
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const serverJs = fs.readFileSync(path.join(ROOT, 'server.js'), 'utf8');

  assert.ok(/checkpoint_type/.test(sql20261210), 'SQL missing checkpoint_type');
  assert.ok(/rh_submit_checkpoint/.test(sql20261210), 'SQL missing rh_submit_checkpoint');
  assert.ok(/rh_get_pending_checkpoint_approvals[\s\S]*?'\[\]'::jsonb/.test(sql20261210), 'rh_get_pending_checkpoint_approvals must return empty []');
  assert.ok(/employeeDiffClockOutArea/.test(sql20261210), 'SQL missing employeeDiffClockOutArea');
  assert.ok(/FROM public\.sales_checkpoints[\s\S]*?pasuruan/i.test(sql20261210), 'SQL pm_pasuruan_daily must include sales_checkpoints for Pasuruan visits');
  assert.ok(/rh_collect_daily_approver_digests/.test(sql20261210), 'SQL missing rh_collect_daily_approver_digests');

  // server.js guarantees JSON responses for /api/* (never HTML '<')
  assert.match(serverJs, /app\.use\('\/api'/);
  assert.match(serverJs, /res\.status\(404\)\.json/);

  // Frontend Test Ringan probe parses text safely, falls back to direct CORS REST/Storage probe, and clarifies Target PAT not needed
  assert.ok(/\.\/api\/migration\/probe/.test(indexHtml), 'Missing relative migration probe path');
  assert.ok(/runDirectBrowserProbe/.test(indexHtml), 'Missing direct browser probe fallback');
  assert.ok(/Service Role Key Target \(Tidak butuh PAT\)/.test(indexHtml), 'Missing Target PAT clarity label');

  // Checkpoint sidebar moved to Checkpoint >> Sales + Checkpoint >> Construction & Instalation (pure tables + XLSX, no embedded maps)
  assert.ok(/Checkpoint<span class="rk-chev">/.test(indexHtml), 'Missing Checkpoint sidebar group');
  assert.ok(/<button data-p="sales">[\s\S]{0,400}Sales<\/button>/.test(indexHtml), 'Missing Sales submenu under Checkpoint');
  assert.ok(/<button data-p="construction">[\s\S]{0,400}Construction &amp; Instalation<\/button>/.test(indexHtml), 'Missing Construction & Instalation submenu');
  assert.equal(indexHtml.includes('id="rkSalesMap"'), false, 'Checkpoint Sales must NOT render embedded map');
  assert.equal(indexHtml.includes('id="rkCiMap"'), false, 'Checkpoint CI must NOT render embedded map');
  assert.equal(indexHtml.includes('paintDedicatedCheckpointMap'), false, 'Dedicated checkpoint page map renderer must be removed');
  assert.ok(/exportSalesCheckpointsXlsx/.test(indexHtml), 'Sales table must support XLSX export');
  assert.ok(/exportConstructionCheckpointsXlsx/.test(indexHtml), 'CI table must support XLSX export');
  assert.ok(/<th>Nomor<\/th><th>Tanggal<\/th><th>Nama Sales<\/th><th>Start dari<\/th><th>Tiba di<\/th><th>Mode Transport<\/th><th>Remarks<\/th><th>Note<\/th><th>Firma<\/th><th>PIC Client<\/th><th>No\. Telepon<\/th>['\s+]*<\/tr>/.test(indexHtml), 'Sales table must omit Status column (11 cols)');
  assert.ok(/<th>Nomor<\/th><th>Tanggal<\/th><th>Nama Karyawan<\/th><th>Start dari<\/th><th>Tiba di<\/th><th>Remarks<\/th>['\s+]*<\/tr>/.test(indexHtml), 'CI table must use concise 6-column layout without Status');
  assert.ok(/id="rkAttLiveMap"[\s\S]{0,500}Checkpoint MO[\s\S]{0,200}Checkpoint CI/.test(indexHtml), 'Unified map must live in Persebaran Karyawan');
  assert.ok(/id="rkAttLiveTypeFilter"/.test(indexHtml), 'Persebaran Karyawan should include map layer filter (Semua / MO / CI / Active)');

  // MO Remarks dropdown has exact 7 options & CI has simplified fields
  ['Pilih', 'Presentasi Online', 'Follow Up', 'Nego (Ada Quote)', 'Koordinasi (Ada Kontrak)', 'Problem!', 'Office Work (tidak ada kegiatan presentasi)'].forEach((opt) => {
    assert.ok(indexHtml.includes(opt), `Missing MO Remarks option: ${opt}`);
  });
  assert.ok(/id="cpFieldRemarksText"/.test(indexHtml), 'Missing CI Remarks container');
  assert.ok(/id="cpRemarksText"/.test(indexHtml), 'Missing CI Remarks text input');
});

test('Settings helpers resolve per-employee Checkpoint MO/CI mode and Diff Clock-In/Out Area permissions', () => {
  const ctx = loadSlice(
    'function rhFindMapEntryByNik(',
    'function rhEvaluateMultiOfficeCheck('
  );
  const rules = {
    attendancePolicy: { lockClockOutAreaToClockIn: true },
    employeeCheckpointModes: { 'RH002': 'CI', 'RH003': 'NONE' },
    employeeDiffClockOutArea: { 'RH002': true, 'RH004': false }
  };
  assert.equal(ctx.rhResolveEmployeeCheckpointMode(rules, { nik: 'RH001' }), 'MO');
  assert.equal(ctx.rhResolveEmployeeCheckpointMode(rules, { nik: 'rh002' }), 'CI');
  assert.equal(ctx.rhResolveEmployeeCheckpointMode(rules, { nik: 'RH003' }), 'NONE');

  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'RH001').allowed, false);
  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'rh002').allowed, true);
  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'rh002').source, 'custom');
  assert.equal(ctx.rhResolveEmployeeDiffClockOutArea(rules, 'RH004').allowed, false);
});

test('Checkpoints require ZERO approval and route polylines start from Clockin with Red (MO) / Yellow (CI) teardrops', () => {
  const apprCtx = loadSlice('function rhApprovalTodayIso(', 'function rhDefaultRolePermissions(');
  const superUser = { nik: 'SA01', role: 'SUPERADMIN', hasSubordinates: true };
  assert.equal(
    apprCtx.rhCanActApprovalWithDelegation('checkpoint', { approval_line_id: 'SA01', nik: 'RH01', status: 'PENDING_ATASAN' }, superUser, {}, [], '2026-12-08'),
    false
  );
  assert.equal(apprCtx.rhCanDirectCancelCheckpoint({ employee_id: 'RH01', status: 'DISETUJUI' }, 'RH01'), true);
  assert.equal(apprCtx.rhCanRequestCancelCheckpoint({ employee_id: 'RH01', status: 'DISETUJUI' }, 'RH01'), false);

  const mapCtx = loadSlice('var RH_STANDARD_AREAS = [', 'function rhFormatTime24(');
  const moPin = mapCtx.rhCheckpointMapPinHtml('MO');
  const ciPin = mapCtx.rhCheckpointMapPinHtml('CI');
  assert.match(moPin, /#D92D20/);
  assert.match(moPin, /viewBox="0 0 25 41"/);
  assert.match(ciPin, /#EAB308/);
  assert.match(ciPin, /viewBox="0 0 25 41"/);

  const cpRows = [
    { id: 'c1', employee_id: 'RH01', employee_name: 'Andi', checkpoint_type: 'MO', tanggal: '2026-12-08', timestamp: '2026-12-08T09:00:00+07:00', latitude: -7.26, longitude: 112.75, start_from: 'Kantor', arrived_coord: '-7.26, 112.75', remarks: 'Follow Up' },
    { id: 'c2', employee_id: 'RH01', employee_name: 'Andi', checkpoint_type: 'MO', tanggal: '2026-12-08', timestamp: '2026-12-08T11:00:00+07:00', latitude: -7.29, longitude: 112.73, start_from: '-7.26, 112.75', arrived_coord: '-7.29, 112.73', remarks: 'Nego (Ada Quote)' },
    { id: 'c3', employee_id: 'RH02', employee_name: 'Budi', checkpoint_type: 'CI', tanggal: '2026-12-08', timestamp: '2026-12-08T10:00:00+07:00', latitude: -7.64, longitude: 112.90, start_from: 'Kantor Surabaya', arrived_coord: '-7.64, 112.90', remarks: 'Pemasangan lemari' }
  ];
  const attRows = [
    { employee_id: 'RH01', date: '2026-12-08', tipe: 'MASUK', time: '08:00', latitude: -7.25, longitude: 112.74, location_address: 'Kantor Pusat' },
    { employee_id: 'RH02', date: '2026-12-08', tipe: 'MASUK', time: '08:05', latitude: -7.25, longitude: 112.74, location_address: 'Kantor Pusat' }
  ];
  const groups = mapCtx.rhGroupCheckpointRoutesByEmployee(cpRows, attRows, { checkpointType: 'ALL' });
  assert.equal(groups.length, 2);
  const moGroup = groups.find((g) => g.checkpointType === 'MO');
  assert.ok(moGroup.clockInPoint, 'Clock-in starting point included');
  assert.equal(moGroup.polyline.length, 3, 'Route connects ClockIn -> CP1 -> CP2');
  assert.deepEqual(Array.from(moGroup.polyline[0]), [-7.25, 112.74]);
});

test('Audit Insentif reconciles 100% (Selisih = Rp 0) with Rekap Insentif across exclusions, caps, diff-area & Pasuruan PM checkpoint', () => {
  const ctx = loadSlice('var RH_STANDARD_AREAS = [', 'window.rhBuildIncentiveAuditView = rhBuildIncentiveAuditView;');
  const formula = {
    meal_other: 20000,
    meal_ob: 15000,
    transport_daily: 15385,
    transport_cap: 400000,
    transport_threshold: 25,
    phone_daily: 3846,
    phone_cap: 100000,
    phone_threshold: 25,
    piket_hourly_rate: 15000,
    extra_transport_pm_pasuruan: 100000
  };
  const recapRows = [
    {
      employee_id: 'RH10',
      nama: 'Sari PM',
      job_code: 'PM',
      branch: 'Surabaya',
      attendance_days: 2,
      punctual_days: 2,
      meal_amount: 20000,
      transport_amount: 15385,
      phone_amount: 7692,
      area_1_amount: 150000,
      outside_amount: 150000,
      picket_amount: 0,
      extra_transport_amount: 100000,
      family_trip_amount: 50000,
      reimburse_entertain_amount: 200000,
      reimburse_transport_amount: 75000,
      underpayment_amount: 10000,
      excluded_components: ['MEAL'],
      details: [
        {
          date: '2026-12-07',
          attendance_code: 'H',
          area: 'Kantor',
          clock_in: '08:00',
          clock_out: '17:00',
          punctuality_status: 'ON_TIME',
          meal_amount: 20000,
          transport_eligible: true,
          phone_eligible: true,
          pasuruan_checkpoint: true,
          extra_transport_eligible: true
        },
        {
          date: '2026-12-08',
          attendance_code: 'DL1',
          area: 'Area 1',
          clock_in: '08:00',
          clock_out: '17:00',
          punctuality_status: 'ON_TIME',
          meal_amount: 0,
          transport_eligible: false,
          phone_eligible: true,
          outside_amount: 150000,
          diff_clock_area_replaced: true,
          clock_in_area: 'Kantor',
          clock_out_area: 'Area 1'
        }
      ]
    }
  ];

  const auditAll = ctx.rhBuildIncentiveAuditView(recapRows, 'ALL', '', formula);
  assert.equal(auditAll.kpis.diffAmount, 0, 'Total checked-all Audit must equal Rekap with Rp 0 diff');
  assert.equal(auditAll.summaryRows.length, 1);
  assert.equal(auditAll.summaryRows[0].compValues.MEAL, 0, 'Excluded MEAL must remain 0 in Audit');
  assert.equal(auditAll.summaryRows[0].compValues.EXTRA_TRANSPORT, 100000, 'PM Pasuruan visit via checkpoint included');
  assert.equal(auditAll.summaryRows[0].compValues.OUTSIDE_1, 150000);
  assert.equal(auditAll.summaryRows[0].diff, 0);

  // Multi-component checkbox subset
  const auditSubset = ctx.rhBuildIncentiveAuditView(recapRows, ['OUTSIDE_1', 'EXTRA_TRANSPORT'], '', formula);
  assert.equal(auditSubset.activeComponents.length, 2);
  assert.equal(auditSubset.kpis.totalAmount, 250000);
});

test('Excel column header filter & smart value comparison helpers sort Rp currency and filter unique values', () => {
  const ctx = loadSlice('function rhNormalizeExcelFilterValue(', 'window.rhExcelFilterValueMatches = rhExcelFilterValueMatches;');
  assert.equal(ctx.rhCompareExcelCellValues('Rp 15.000', 'Rp 1.200.000', 'asc') < 0, true);
  assert.equal(ctx.rhCompareExcelCellValues('08/12/2026', '01/12/2026', 'desc') < 0, true);

  const opts = ctx.rhExcelFilterCollectOptions(['Area 1', 'Area 2', 'Area 1', '', 'Area Lain'], 'area 1');
  assert.equal(opts.length, 1);
  assert.equal(opts[0].value, 'Area 1');
  assert.equal(opts[0].count, 2);

  assert.equal(ctx.rhExcelFilterValueMatches('  Area 1 ', new Set(['Area 1'])), true);
  assert.equal(ctx.rhExcelFilterValueMatches('Area 2', new Set(['Area 1'])), false);
  assert.ok(/function rhInitExcelColumnFilters\(\)/.test(indexHtml), 'Missing rhInitExcelColumnFilters');
  assert.ok(/rhExcelFilterPop/.test(indexHtml), 'Missing rhExcelFilterPop');
});

test('SQL 20261211 fixes incentive recap RPC timeout, Pasuruan boundary, schema guards & hris_feature_migrations columns', () => {
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const sql20261211 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql'),
    'utf8'
  );

  [sql20261210, sql20261211].forEach((sql) => {
    const sqlNoComments = sql.replace(/--[^\n]*/g, '');
    assert.equal(/\\bpasuruan\\b/i.test(sqlNoComments), false, 'SQL must NOT use POSIX backspace \\bpasuruan\\b');
    assert.match(sqlNoComments, /\\ypasuruan\\y/i);
    assert.equal(/hris_feature_migrations\s*\(\s*migration_key\s*,\s*note\s*\)/i.test(sqlNoComments), false, 'SQL must NOT insert into nonexistent note column');
  });

  assert.match(sql20261211, /excluded_components/);
  assert.match(sql20261211, /sales_checkpoints/);
  assert.match(sql20261211, /SET\s+statement_timeout\s+TO\s+'60s'/i);
  assert.match(sql20261211, /GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.hr_get_incentive_employee_recap/i);
  assert.match(sql20261211, /NOTIFY\s+pgrst\s*,\s*'reload schema'/i);
  assert.match(sql20261211, /notes/i);
});

test('Pure date helpers format dates, timestamps, periods, and Personal File XLSX exports in dd-mm-yyyy', () => {
  const dateCtx = loadSlice('function rhFormatDateDmy(', 'function rhUpdateManageSelection(');
  assert.equal(dateCtx.rhFormatDateDmy('2026-12-08'), '08-12-2026');
  assert.equal(dateCtx.rhFormatDateDmy('8/12/2026'), '08-12-2026');
  assert.equal(dateCtx.rhFormatDateDmy('2026-12-08T03:05:00Z'), '08-12-2026');
  assert.equal(dateCtx.rhFormatDateDmy(''), '—');
  assert.equal(dateCtx.rhFormatDateDmy(null, ''), '');

  assert.equal(dateCtx.rhFormatDateTimeDmy('2026-12-08T03:05:00Z'), '08-12-2026 10:05');
  assert.equal(
    dateCtx.rhFormatDateTimeDmy('2026-12-08 09:15:30', { seconds: true, wib: true }),
    '08-12-2026 09:15:30 WIB'
  );
  assert.equal(dateCtx.rhFormatPeriodRangeDmy('2026-11-06', '2026-12-05'), '06-11-2026 s.d. 05-12-2026');

  const bounds = dateCtx.rhMonthBoundsDmy('2026-12');
  assert.deepEqual(
    {
      from: bounds.from,
      to: bounds.to,
      fromDmy: bounds.fromDmy,
      toDmy: bounds.toDmy,
      label: bounds.label
    },
    {
      from: '2026-11-06',
      to: '2026-12-05',
      fromDmy: '06-11-2026',
      toDmy: '05-12-2026',
      label: '06-11-2026 s.d. 05-12-2026'
    }
  );

  const exportCtx = loadSlice('function rhBuildPersonalFileExportRows(', 'function rhBranchKeyPure(');
  const rows = exportCtx.rhBuildPersonalFileExportRows(
    [
      {
        nik: 'RH-100',
        nama: 'Budi Santoso',
        birth_date: '1992-04-15',
        join_date: '2022-01-10',
        contract_end_date: '2027-01-10'
      }
    ],
    {},
    {}
  );
  assert.equal(rows.length, 2);
  const hdr = rows[0];
  const row = rows[1];
  assert.equal(row[hdr.indexOf('Tanggal Lahir')], '15-04-1992');
  assert.equal(row[hdr.indexOf('Tanggal Bergabung')], '10-01-2022');
  assert.equal(row[hdr.indexOf('Akhir Kontrak')], '10-01-2027');
  assert.match(row[hdr.indexOf('Masa Kerja')], /\d+ tahun \d+ bulan \d+ hari/);
});

test('Incentive RPC fallback, period chips, filter Apply button contrast, and Clean UI markers hold', () => {
  // Frontend RPC fallback helper & both callers
  assert.match(indexHtml, /function rhFetchIncentiveEmployeeRecap\(params,\s*opts\)/);
  assert.match(indexHtml, /hr_get_incentive_employee_recap__base/);
  assert.match(indexHtml, /function loadIncentiveEmployeeRecap\(force\)[\s\S]{0,1400}rhFetchIncentiveEmployeeRecap\(/);
  assert.match(indexHtml, /function loadIncentiveAuditRecap\(force\)[\s\S]{0,1400}rhFetchIncentiveEmployeeRecap\(/);

  // Period chips on period-bound tables
  [
    'rkAttMonitorPeriod',
    'rkSalesPeriod',
    'rkCiPeriod',
    'rkCalPeriod',
    'rkCutiPeriod',
    'rkSummaryPeriod',
    'rkLogPeriod',
    'rkReimRecapRange',
    'Kontrak Berakhir (60 Hari)</h3><span class="rk-period-chip">',
    'Rekap Insentif Karyawan</h3><span class="rk-period-chip">'
  ].forEach((token) => {
    assert.ok(indexHtml.includes(token), `Missing period chip token: ${token}`);
  });

  // Explicit high-contrast CSS for Terapkan button inside document.body popover
  assert.match(indexHtml, /\.rh-xl-pop \.rk-mini\.primary\s*\{[\s\S]*?#007850\s*!important[\s\S]*?#FFFFFF\s*!important/);

  // Clean UI: helper/guide DOM blocks removed from render templates
  assert.equal(indexHtml.includes('class="rk-pin-intro"'), false, 'Pin intro guide copy should be removed');
  assert.equal(indexHtml.includes('class="rk-pin-help"'), false, 'Pin help guide box should be removed');
  assert.equal(indexHtml.includes('class="rk-mitra-subordinate-note"'), false, 'Mitra subordinate guide copy should be removed');
  assert.equal(indexHtml.includes('id="rkCalSyncNote"'), false, 'Idle calendar sync note element should be removed');
});

test('Checkpoint CP2, CP3+ locks Start dari strictly to previous checkpoint coordinate in frontend & SQL', () => {
  const ctx = loadSlice('var RH_STANDARD_AREAS = [', 'function rhUpdateManageSelection(');
  const today = '2026-12-08';

  // CP1 (no prior active checkpoint) -> empty (editable)
  assert.equal(ctx.rhResolveNextCheckpointStartFrom([], today, 'MO', 'RH01'), '');
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom(
      [{ id: 'cp0', employee_id: 'RH01', checkpoint_type: 'MO', checkpoint_date: today, status: 'DIBATALKAN', latitude: -7.2, longitude: 112.7 }],
      today,
      'MO',
      'RH01'
    ),
    ''
  );

  // CP2 -> must return CP1 coordinate even if company_firm is present (never company_firm)
  const cp1 = {
    id: 'cp1',
    employee_id: 'RH01',
    checkpoint_type: 'MO',
    checkpoint_date: today,
    checkpoint_at: '2026-12-08T09:00:00+07:00',
    sequence_no: 1,
    company_firm: 'PT Maju Jaya',
    latitude: -7.250000,
    longitude: 112.740000,
    arrived_coord: '-7.250000, 112.740000',
    status: 'DISETUJUI'
  };
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom([cp1], today, 'MO', 'RH01'),
    '-7.250000, 112.740000'
  );
  // Different checkpoint type or employee remains CP1 -> ''
  assert.equal(ctx.rhResolveNextCheckpointStartFrom([cp1], today, 'CI', 'RH01'), '');
  assert.equal(ctx.rhResolveNextCheckpointStartFrom([cp1], today, 'MO', 'RH02'), '');

  // CP3 -> must return CP2 coordinate even if CP2 only has lat/lon
  const cp2 = {
    id: 'cp2',
    employee_id: 'RH01',
    checkpoint_type: 'MO',
    checkpoint_date: today,
    checkpoint_at: '2026-12-08T11:30:00+07:00',
    sequence_no: 2,
    company_firm: 'CV Klien Dua',
    latitude: -7.289123,
    longitude: 112.734567,
    status: 'DISETUJUI'
  };
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom([cp1, cp2], today, 'MO', 'RH01'),
    '-7.289123, 112.734567'
  );

  // If CP2 is cancelled, CP2 next start falls back to CP1 coordinate
  const cp2Cancelled = Object.assign({}, cp2, { status: 'DIBATALKAN' });
  assert.equal(
    ctx.rhResolveNextCheckpointStartFrom([cp1, cp2Cancelled], today, 'MO', 'RH01'),
    '-7.250000, 112.740000'
  );

  // Frontend locks #cpStartFrom readonly & enforces lockedPrevStart on submitCheckpoint
  assert.match(indexHtml, /#s-checkpoint \.cp-field input\[readonly\],#s-checkpoint \.cp-field input\.cp-input-locked/);
  assert.match(indexHtml, /function applyCheckpointAutoStartFrom\(rows, force\)[\s\S]{0,800}startEl\.readOnly\s*=\s*true[\s\S]{0,300}cp-input-locked/);
  assert.match(indexHtml, /function submitCheckpoint\(\)[\s\S]{0,1600}lockedPrevStart\s*=\s*rhResolveNextCheckpointStartFrom/);

  // Both SQL migrations enforce v_prev_coord on rh_submit_checkpoint
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const sql20261211 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql'),
    'utf8'
  );
  [sql20261210, sql20261211].forEach((sql) => {
    assert.match(sql, /INTO\s+v_prev_coord[\s\S]{0,600}IF\s+NULLIF\(btrim\(coalesce\(v_prev_coord,\s*''\)\),\s*''\)\s+IS\s+NOT\s+NULL\s+THEN\s+v_start\s*:=\s*btrim\(v_prev_coord\)/i);
  });
});

test('SQL 42804 UNION fix, DB indexes, read-only period date range fields, and recap/audit optimizations hold', () => {
  const sql20261210 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql'),
    'utf8'
  );
  const sql20261211 = fs.readFileSync(
    path.join(ROOT, 'database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql'),
    'utf8'
  );

  // 1. SQL 42804 UNION alignment & CTE optimizations in both 20261210 and 20261211
  [sql20261210, sql20261211].forEach((sql) => {
    const dailySeedMatch = sql.match(/,\s*daily_seed AS \([\s\S]*?\)\s*,\s*day0 AS \(/);
    assert.ok(dailySeedMatch, 'Missing daily_seed CTE');
    assert.equal(/SELECT\s+d\.\*/i.test(dailySeedMatch[0]), false, 'daily_seed must not use bare SELECT d.*');
    assert.match(dailySeedMatch[0], /d\.area_count::bigint AS area_count/);
    assert.match(dailySeedMatch[0], /d\.attendance_marker::text AS attendance_marker/);
    assert.match(dailySeedMatch[0], /sd\.area_count::bigint AS area_count/);
    assert.match(dailySeedMatch[0], /sd\.attendance_marker::text AS attendance_marker/);
    assert.match(sql, /approved_period_leave AS \(/);
    assert.match(sql, /raw_rhatt_tag/);
    assert.match(sql, /norm_area/);
  });

  // 2. Composite DB indexes in 20261211
  [
    'idx_absensi_emp_tgl',
    'idx_sales_cp_date_emp',
    'idx_pengajuan_cuti_approved_dates',
    'idx_reim_req_period_emp'
  ].forEach((idxName) => {
    assert.ok(sql20261211.includes(idxName), `Missing index ${idxName} in 20261211`);
  });

  // 3. Read-only Rentang Tanggal inputs on Rekap Insentif, Audit Insentif, and Rekap Reimbursement
  ['rkIncEmpPeriodRange', 'rkIncAuditPeriodRange', 'rkReimRecapPeriodRange'].forEach((id) => {
    assert.match(indexHtml, new RegExp(`id="${id}"[^>]*readonly\\s+aria-readonly="true"`));
  });
  assert.match(indexHtml, /\.rk-in\.rk-period-readonly/);

  // 4. Optimization helpers, race guards, cache slicing & deterministic SQL error classification
  assert.match(indexHtml, /function rhInvalidateIncentiveRecapCache\(\)/);
  assert.match(indexHtml, /window\.__RH_INC_ALL_RECAP_CACHE/);
  assert.match(indexHtml, /window\.__RH_INC_INFLIGHT/);
  assert.match(indexHtml, /reqSeq\s*!==\s*incentiveUI\._reqSeq/);
  assert.match(indexHtml, /reqSeq\s*!==\s*incentiveAuditUI\._reqSeq/);
  assert.match(indexHtml, /reqSeq\s*!==\s*reimRecapUI\._reqSeq/);

  const optCtx = loadSlice(
    'function rhSliceAllEmployeeRecapPack(',
    'function rhFetchIncentiveEmployeeRecap('
  );
  assert.equal(optCtx.rhIsRetryableIncentiveRpcError({ code: '42804', message: 'UNION types text and bigint cannot be matched' }), false);
  assert.equal(optCtx.rhIsRetryableIncentiveRpcError({ code: 'PGRST202', message: 'Could not find function' }), true);
  assert.equal(optCtx.rhIsRetryableIncentiveRpcError({ code: '57014', message: 'statement timeout' }), true);

  const sliced = optCtx.rhSliceAllEmployeeRecapPack(
    { ok: true, records: [{ employee_id: 'RH01', total: 10 }, { employee_id: 'RH02', total: 20 }] },
    'RH02'
  );
  assert.equal(sliced.records.length, 1);
  assert.equal(sliced.records[0].employee_id, 'RH02');

  // 5. Incentive PDF slip uses concise '- Overbudget' label
  assert.equal(indexHtml.includes('Overbudget (bagian Entertain/Transport · non-payable)'), false);
  assert.match(indexHtml, /rowHtml\('- Overbudget'/);
});

test('Migrasi DB Colab & Apps Script vault embedding, token error guards, and UI modal hold', async () => {
  const migCtx = loadSlice(
    'var RH_MIGRATION_VAULT_STORAGE_KEY =',
    'window.rhNormalizeCancelState = rhNormalizeCancelState;',
    {
      crypto: globalThis.crypto,
      btoa: (str) => Buffer.from(str, 'binary').toString('base64'),
      atob: (b64) => Buffer.from(b64, 'base64').toString('binary'),
      TextEncoder,
      TextDecoder
    }
  );

  // 1. Live AES-256-GCM vault round-trip & embedded Colab notebook skips token prompt
  const sampleCfg = {
    sourceUrl: 'https://srcproj123.supabase.co',
    sourceServiceKey: 'srv_key_1',
    sourcePooler: 'postgres://postgres.srcproj123:pw@aws-0-ap-southeast-1.pooler.supabase.com:5432/postgres',
    targetUrl: 'https://tgtproj456.supabase.co',
    targetServiceKey: 'tgt_key_2'
  };
  const vault = await migCtx.rhEncryptMigrationVault(sampleCfg, 'rahasia99');
  const token = migCtx.rhEncodeVaultToken(vault);
  assert.match(token, /^REHOLZ_VAULT_V1:/);
  const decodedVault = migCtx.rhDecodeVaultToken(token);
  const decrypted = await migCtx.rhDecryptMigrationVault(decodedVault, 'rahasia99');
  assert.equal(decrypted.sourceRef, 'srcproj123');
  assert.equal(decrypted.targetRef, 'tgtproj456');

  const nbWithVault = JSON.parse(migCtx.rhBuildColabMigrationNotebook({ encryptedVault: vault }));
  const cell2Src = nbWithVault.cells[2].source.join('');
  assert.match(cell2Src, new RegExp(`EMBEDDED_VAULT_TOKEN = "${token.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}"`));
  assert.match(cell2Src, /if embedded:/);
  assert.doesNotMatch(cell2Src, /getpass\.getpass\("Tempel Token Konfigurasi/);

  // 2. Static GitHub Colab notebook & generated empty notebook match safe input() + validation guards
  const staticNb = JSON.parse(
    fs.readFileSync(path.join(ROOT, 'colab/ReHolz_Full_Supabase_Migration.ipynb'), 'utf8')
  );
  const emptyGeneratedNb = JSON.parse(migCtx.rhBuildColabMigrationNotebook({}));
  assert.deepEqual(staticNb, emptyGeneratedNb);
  const staticCell2 = staticNb.cells[2].source.join('');
  assert.match(staticCell2, /token = input\("Tempel Token Konfigurasi \(REHOLZ_VAULT_V1:\.\.\.\): "\)\.strip\(\)/);
  assert.match(staticCell2, /Format Token Konfigurasi tidak valid \(jangan masukkan password pada kolom Token\)/);
  assert.match(staticNb.cells[3].source.join(''), /SRC_POOLER_URI/);
  assert.match(staticNb.cells[4].source.join(''), /has_target = bool\(tgt_url and tgt_key\)/);
  assert.match(staticNb.cells[5].source.join(''), /PAT Supabase kosong/);

  // 3. Apps Script embeds encrypted JSON directly (no token needed) & uses valid table names
  const gsVault = await migCtx.rhEncryptGsVault(sampleCfg, 'rahasia99');
  const decryptedGs = await migCtx.rhDecryptGsVault(gsVault, 'rahasia99');
  assert.equal(decryptedGs.sourceServiceKey, 'srv_key_1');
  const gsCode = migCtx.rhBuildAppsScriptBackupCode({ encryptedGsVault: gsVault });
  assert.match(gsCode, /var ENCRYPTED_CONFIG_JSON = "/);
  assert.match(gsCode, /'hr_reimbursement_requests'/);
  assert.match(gsCode, /'activity_log'/);
  assert.match(gsCode, /REHOLZ_CONFIG_PASSWORD/);
  assert.equal(gsCode.includes('REHOLZ_VAULT_V1'), false);

  // 4. UI makes password-only .ipynb download primary, provides explicit token modal for GitHub Colab, and has execCommand clipboard fallback
  assert.match(indexHtml, /id="rkMigDownloadColabBtn">Unduh Colab \(\.ipynb · Cukup Password\)<\/button>/);
  assert.match(indexHtml, /id="rkMigOpenColabBtn">Buka Colab GitHub \(Pakai Token\)<\/button>/);
  assert.match(indexHtml, /function openColabTokenModal\(token,\s*copiedOk,\s*targetColabUrl\)/);
  assert.match(indexHtml, /id="rkMigTokenInput"/);
  assert.match(indexHtml, /document\.execCommand\('copy'\)/);
});


