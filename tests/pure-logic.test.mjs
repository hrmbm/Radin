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
