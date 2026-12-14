# Plan & Progress — Audit & Perbaikan ReHolz HRIS (v14.19.0)

Dokumen ini mencatat seluruh **rencana kerja**, **hasil baca/analisa**, dan **setiap segmen progress implementasi hingga verifikasi** sesuai aturan wajib pencatatan progress.

---

## Rencana Kerja (Plan)

1. **Sinkronisasi Kartu Dashboard "Tidak Hadir" vs Panel "Karyawan Absen Hari Ini" (Req #1)**
   - Menyamakan definisi karyawan aktif yang wajib absen hari ini antara `public.hr_attendance_today` dan `public.hr_get_dashboard_panels` (filter `join_date <= today`, `contract_end_date IS NULL OR contract_end_date >= today`, pengecekan jadwal kerja cabang/hari libur melalui `attendance_resolved_day_type` + `attendance_schedule_rules`, dukungan delegasi atasan, serta konsistensi status `MASUK`).
   - Memastikan `fillDashToday` dan `paintDashboardPanels` di `index.html` melakukan rekonsiliasi angka sehingga angka kartu **Tidak Hadir** di Dashboard selalu identik dengan daftar **Karyawan Absen Hari Ini**.

2. **Notifikasi PWA Gaya HP + Nada Dering Jam 10:00 WIB (Req #2)**
   - Memperbaiki kontrak payload `SET_APP_BADGE` antara `index.html` (`rhSyncPwaBadgeAndReminder`) dan `sw.js` (selama ini `sw.js` membaca `data.state.enabled` & `data.count` yang tidak dikirim oleh `index.html`, sehingga notifikasi 10:00 WIB di Service Worker selalu ter-skip).
   - Memperbarui teks notifikasi menjadi **`"Ada N Pengajuan yang menunggu Approval Anda"`** dengan rincian pengajuan, `silent: false`, `vibrate`, `renotify: true`, serta dukungan event `push`, `periodicsync`, `visibilitychange`/`focus` catch-up.
   - Menambahkan pembangkit nada notifikasi multi-tone berbasis Web Audio API (`rhPlayNotificationChime()`) dengan kontrol on/off (`localStorage`), auto-unlock saat interaksi pengguna pertama, tombol **"Tes Notif"** & **"Nada Aktif/Senyap"** di bar desktop (`#rkNotifReminderBar`) dan bar mobile (`#s-inbox`), serta menaikkan versi Service Worker menjadi `v97-hris-audit-fixes` (`v14.19.0-hris-fixes`) agar seluruh PWA yang sudah terpasang otomatis memperbarui worker & cache.

3. **Audit & Perbaikan Aturan Uang Makan Hari Sabtu (Req #3)**
   - Audit database (`hris_incentive_calculate`) dan frontend (`INCENTIVE_DEFAULTS`, `formulaConfigFromForm`, `renderIncentiveFormulaPage`).
   - Mengimplementasikan aturan kelayakan `meal_saturday_only_field_leads` (aktif secara default): pada **hari Sabtu (`ISODOW = 6`)**, hanya kode jabatan **`SS`**, **`SM`**, dan **`PM`** (non-HYBRID/WFA, tepat waktu, non-dinas-luar) yang memperoleh Uang Makan; kode jabatan lain (termasuk `STAFF`, `MGR`, `OB`) tidak menerima Uang Makan pada hari Sabtu karena jam kerja setengah hari.

4. **Submenu Reimbursement & Halaman `Rekap Reimbursement` (Req #4)**
   - Menambahkan submenu kedua di bawah grup sidebar `Reimbursement`: **Pengajuan Reimbursement** (`reimbursementRequest`) dan **Rekap Reimbursement** (`reimbursementRecap`).
   - Mengembangkan RPC `hr_get_reimbursement_recap` agar mendukung filter status (`ALL` untuk semua pengajuan maupun filter status tertentu), menyertakan `nik`, `approval_line_id`, `pending_stage`, `cancel_status`, `within_budget_amount`, `over_budget_amount`, `over_budget_at_submission`, `attachment_path`, dan membuka akses baca bagi Approver tim serta HR/Admin/Superadmin tanpa merusak fungsi Cetak Reimbursement yang sudah ada.
   - Membangun halaman desktop `Rekap Reimbursement` dengan filter periode payroll, status approval, kategori, pencarian tabel, ringkasan total & budget, serta kolom persis: **`Tanggal | Nama | NIK | Nominal | Keterangan | Status Budget | Status Approval | Aksi`** (badge `On Budget` / `Over Budget`, tombol Lihat Detail & Setujui/Tolak untuk baris yang berhak diproses, serta tombol Cetak).

5. **Perbaikan Total `Delegasi Approval` (Req #5)**
   - Memperbaiki helper SQL `rh_delegators_for_actor` agar mendukung seluruh variasi key alias (`delegatorNik`, `delegator_nik`, `fromNik`, `from_nik` dan `delegateNik`, `delegate_nik`, `toNik`, `to_nik`) serta format tanggal.
   - Memperbaiki `rh_cp_is_actor_delegate_or_mgr` yang sebelumnya tidak membaca tabel `public.rh_app_rules` (hanya membaca `app_settings`/`hris_settings`).
   - Menyuntikkan cek delegasi (`rh_delegators_for_actor` & `rh_actor_has_superadmin_delegation`) serta blokir self-approval ke seluruh RPC persetujuan & antrean: `bootstrap`, `rh_is_active_approver`, `get_pending_approvals`, `process_approval`, `process_cuti_approval`, `hr_get_pending_reimbursement_approvals`, `process_reimbursement_approval`, `hr_get_reimbursement_approval_status`, `get_team_activity`, `hr_attendance_today`, `hr_get_attendance_monitoring`, `rh_get_pending_checkpoint_approvals`, `rh_process_checkpoint_approval`, dan `rh_process_checkpoint_cancellation`.
   - Memastikan frontend (`rhApplyWorkRulesToRuntime`, `loadBootstrap`, `refreshPending`, `renderApprovalDelegationPage`) langsung menyegarkan status `S.approver`, menu role desktop/mobile, dan lencana pending begitu aturan kerja dimuat atau delegasi disimpan.

6. **Pemindahan `Setting Insentif` ke `Settings` & Pengecualian Komponen Fleksibel (Req #6)**
   - Menghapus item `Setting Insentif` dari grup sidebar `Insentif` dan memindahkannya ke dalam hub **`Settings`** (`SETTINGS_SUBPAGES`, `renderSettingsHubPage`, breadcrumb `"Kembali ke Settings"`), sekaligus menyesuaikan `rolePermissions` & `ROLE_ACCESS_META`.
   - Memperluas tabel `public.incentive_employee_exclusions` dengan kolom `excluded_components jsonb NOT NULL DEFAULT '["ALL"]'::jsonb`, memperbarui RPC `hr_get_incentive_exclusions`, `hr_set_incentive_employee_exclusion`, dan `hris_incentive_calculate` agar mendukung pengecualian parsial per komponen (`MEAL`, `TRANSPORT`, `PHONE`, `OUTSIDE`, `PIKET`, `FAMILY_TRIP`, `EXTRA_TRANSPORT`, `REIMBURSEMENT`, atau `ALL`), serta melengkapi UI tab `Pengecualian` dengan checklist komponen yang fleksibel dan tombol edit.

7. **Modal Peringatan Pemilihan `Area Lain` (Req #7)**
   - Menambahkan overlay dialog konfirmasi `#ovAreaLainWarn` dengan pesan persis: *"Pilih Area ini jika anda sedang ditugaskan untuk Dinas Luar (tidak berada di sekitar kota homebase anda bekerja)"* dan 2 pilihan tombol: **`Pilih area sekitar`** (hijau) dan **`Lanjutkan Area Lain`** (merah).
   - Menghubungkan trigger pada perubahan `#outArea` ke `'Area Lain'` serta penjagaan di `outsideProceed()`.

8. **Verifikasi Menyeluruh, Pembersihan & Unit Test (Req #8)**
   - Menambahkan pengujian unit di `/tests/pure-logic.test.mjs`, memvalidasi sintaks semua `<script>` di `/index.html` dan `/sw.js`, menjalankan `compile_applet` & `lint_applet`, menghapus `/bun.lock`, serta memeriksa HTTP 200 di `http://127.0.0.1:3000/`.

---

## Log Progress Terperinci

### Segmen 1 — Audit Awal & Identifikasi Akar Masalah (Selesai)
- **Temuan #1 (Dashboard Tidak Hadir)**:
  - `hr_attendance_today` (`routine_definitions.sql:14813`) menghitung `v_total` dari seluruh `karyawan WHERE status_akun='AKTIF'` tanpa memfilter `join_date`, `contract_end_date`, maupun hari libur terjadwal (`attendance_resolved_day_type` + `attendance_schedule_rules`). Status hadir juga menghitung `PENDING_ATASAN`/`PENDING_HR`.
  - `hr_get_dashboard_panels` (`20261207:1110-1124`) hanya menghitung `absent_today` dari karyawan `join_date <= today` yang belum `MASUK` berstatus `VALID`/`DISETUJUI` (sehingga `PENDING_ATASAN`/`PENDING_HR` tetap dianggap belum absen pada panel, namun terhitung hadir pada `hr_attendance_today`), dan juga belum mengecualikan cabang/hari non-kerja.
- **Temuan #2 (Notifikasi PWA & Nada 10:00 WIB)**:
  - `index.html:11637` mengirim `{ type: 'SET_APP_BADGE', badgeCount, pendingTotal, ... }`, sedangkan `sw.js:294` membaca `data.state` (`state.enabled`, `state.isApprover`, `state.pendingTotal`, `state.summaryText`) dan `data.count`. Karena `data.state` selalu kosong/nonaktif, notifikasi pukul 10:00 WIB dari Service Worker selalu gagal terkirim (`maybeShow10WibApproverNotification` mengembalikan `false`).
  - Judul notifikasi masih `"ReHolz HRIS: N Pengajuan Menunggu Persetujuan"` (belum `"Ada N Pengajuan yang menunggu Approval Anda"`), belum ada `silent: false`, pola getar (`vibrate`), maupun pemutar nada notifikasi.
- **Temuan #3 (Audit Uang Makan Hari Sabtu)**:
  - Hasil pengecekan `hris_incentive_calculate` (`20261205_full_sync_formulas_areas_deactivation_and_manage.sql:1837-1839`) membuktikan bahwa **`meal_eligible` TIDAK memiliki pengecekan hari Sabtu (`EXTRACT(ISODOW FROM c.tanggal) = 6`) sama sekali**. Akibatnya, saat ini semua karyawan non-`HYBRID`/non-`WFA` (`STAFF`, `MGR`, `OB`, dll.) masih tetap mendapat Uang Makan pada hari Sabtu. Diperlukan aturan eksplisit agar hari Sabtu hanya memberi Uang Makan kepada kode jabatan `SS`, `SM`, dan `PM`.
- **Temuan #4 (Reimbursement Submenu & Rekap)**:
  - Sidebar `Reimbursement` (`index.html:18477`) baru memiliki 1 tombol `Pengajuan Reimbursement`.
  - RPC `hr_get_reimbursement_recap` (`routine_definitions.sql:16991`) hanya membaca baris `status='DISETUJUI'`, tidak mengembalikan `pending_stage`/`cancel_status`/`over_budget_at_submission`, tidak menyertakan `job_code`/`approval_line_id`, dan tidak bisa diakses oleh approver selain pembaca insentif penuh.
- **Temuan #5 (Delegasi Approval)**:
  - `bootstrap`, `rh_is_active_approver`, `get_pending_approvals`, `process_approval`, `process_cuti_approval`, `hr_get_pending_reimbursement_approvals`, `process_reimbursement_approval`, `hr_get_reimbursement_approval_status`, `get_team_activity`, `hr_attendance_today`, dan `hr_get_attendance_monitoring` semuanya masih memeriksa `approval_line_id = v_emp.employee_id` atau `v_role = 'SUPERADMIN'` secara langsung tanpa helper `rh_delegators_for_actor` / `rh_actor_has_superadmin_delegation`.
  - `rh_cp_is_actor_delegate_or_mgr` (`20261207:217`) bahkan membaca `app_settings`/`hris_settings` alih-alih `public.rh_app_rules`, serta hanya membaca alias `fromNik`/`toNik` (tidak membaca `delegatorNik`/`delegateNik`), sedangkan `rh_delegators_for_actor` hanya membaca `delegatorNik`/`delegateNik`.
  - `rh_get_pending_checkpoint_approvals`, `rh_process_checkpoint_approval`, dan `rh_process_checkpoint_cancellation` masih memeriksa `v_role = 'SUPERADMIN'` langsung untuk tahap `PENDING_HR` tanpa `rh_actor_has_superadmin_delegation`.
- **Temuan #6 (Setting Insentif & Pengecualian Fleksibel)**:
  - `incentive-settings` saat ini masih berada di sidebar grup `Insentif` (`index.html:18494`) dan belum masuk `SETTINGS_SUBPAGES` / `renderSettingsHubPage`.
  - `incentive_employee_exclusions` & `hris_incentive_calculate` baru mendukung pengecualian total (menghapus seluruh baris karyawan) — belum mendukung pengecualian spesifik per komponen (`Uang Makan`, `Transport`, `Pulsa`, `Dinas Luar`, `Piket`, `Kompensasi Keluarga`, `Ekstra Transport`, `Reimbursement`).
- **Temuan #7 (Warning Area Lain)**:
  - `<select id="outArea">` di `#ovOutside` (`index.html:4165, 12566`) belum menampilkan dialog peringatan dengan dua opsi (`Pilih area sekitar` hijau & `Lanjutkan Area Lain` merah) saat pengguna memilih `Area Lain`.

### Segmen 2 — Pembuatan Migrasi SQL Backend (Selesai)
- File dibuat: `/database/migrations/20261208_dashboard_delegation_reimbursement_incentive_fixes.sql`
- Perubahan SQL yang diterapkan:
  1. **Pengecualian Insentif Fleksibel**: menambah kolom `excluded_components jsonb DEFAULT '["ALL"]'` pada `public.incentive_employee_exclusions`; memperbarui `hr_get_incentive_exclusions`, `hr_set_incentive_employee_exclusion` (mendukung komponen spesifik `MEAL`, `TRANSPORT`, `PHONE`, `OUTSIDE`, `PIKET`, `FAMILY_TRIP`, `EXTRA_TRANSPORT`, `REIMBURSEMENT`, atau `ALL`), serta `hris_incentive_calculate` agar karyawan yang dikecualikan sebagian tetap dihitung untuk komponen lain.
  2. **Audit & Aturan Uang Makan Hari Sabtu**: menambahkan pengecekan `meal_saturday_only_field_leads` (default `true`) di `hris_incentive_calculate` sehingga pada hari Sabtu (`ISODOW = 6`) hanya kode jabatan `SS`, `SM`, dan `PM` yang berhak mendapat Uang Makan, serta menambahkan catatan audit pada detail harian.
  3. **Rekap Reimbursement Penuh**: memperbarui `hr_get_reimbursement_recap(p_token, p_start_date, p_end_date, p_employee_id, p_status)` agar mendukung `p_status='ALL'` serta mengembalikan `nik`, `approval_line_id`, `pending_stage`, `cancel_status`, `within_budget_amount`, `over_budget_amount`, `attachment_path`, dan akses untuk Approver tim selain HR/Admin/Superadmin.
  4. **Konsistensi Dashboard "Tidak Hadir"**: menambahkan helper `rh_is_employee_scheduled_workday` dan menyatukan definisi populasi terjadwal + status `MASUK` (`VALID`, `DISETUJUI`, `PENDING_ATASAN`, `PENDING_HR`) di `hr_attendance_today` dan `hr_get_dashboard_panels`.
  5. **Perbaikan Delegasi Approval Backend**: menyeragamkan `rh_delegators_for_actor` (seluruh alias `delegatorNik`/`delegator_nik`/`fromNik`/`from_nik` & `delegateNik`/`delegate_nik`/`toNik`/`to_nik`), `rh_actor_has_superadmin_delegation`, `rh_is_active_approver`, `rh_cp_is_actor_delegate_or_mgr` (kini membaca `public.rh_app_rules`), `bootstrap`, `get_pending_approvals`, `process_approval`, `process_cuti_approval`, `hr_get_pending_reimbursement_approvals`, `process_reimbursement_approval`, `hr_get_reimbursement_approval_status`, `get_team_activity`, `rh_get_pending_checkpoint_approvals`, `rh_process_checkpoint_approval`, dan `rh_process_checkpoint_cancellation`.

### Segmen 3 — Pembaruan Service Worker & Nada Notifikasi PWA (Selesai)
- File diubah: `/sw.js` & `/index.html`
- Perubahan yang diterapkan:
  1. Menaikkan `RH_SW_RELEASE = 'v97-hris-audit-fixes'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v97'`, dan `RH_EXPECTED_HTML_RELEASE = 'v14.19.0-hris-fixes'`, serta `RH_HTML_RELEASE` / `__RH_SW_URL = './sw.js?v=97'` pada `index.html` agar perangkat yang sudah memasang PWA otomatis memperbarui Service Worker dan cache shell.
  2. Memperbaiki payload `SET_APP_BADGE` di `rhSyncPwaBadgeAndReminder` agar menyertakan objek `state` lengkap (`enabled`, `isApprover`, `pendingTotal`, `summaryText`, `soundEnabled`) dan `sw.js` mendukung format flat maupun nested.
  3. Mengubah format notifikasi 10:00 WIB menjadi **`"Ada N Pengajuan yang menunggu Approval Anda"`** (`silent: !soundEnabled`, `vibrate: [220, 100, 220, 100, 280]`, `renotify: true`, `requireInteraction: true`), menambahkan listener event `push` di `sw.js`, dan siaran `REHOLZ_PLAY_NOTIF_SOUND` ke klien PWA yang terbuka.
  4. Menambahkan pemutar nada multi-tone Web Audio API (`rhPlayNotificationChime()`, `rhUnlockNotifAudio()`, `rhSetNotifSoundEnabled()`), bilah kontrol notifikasi mobile (`#rhMobileNotifBar`), tombol **`Nada Aktif/Senyap`** + **`Tes Notif`** di panel desktop (`#rkNotifReminderBar`), serta pengecekan otomatis saat app bangkit (`visibilitychange` / `focus`).

### Segmen 4 — Implementasi Frontend Lengkap di `/index.html` (Selesai)
- File diubah: `/index.html`
- Perubahan yang diterapkan:
  1. **Dashboard Tidak Hadir (`reconcileDashAbsentStat`)**: Menambahkan fungsi rekonsiliasi pada `paintDashboardPanels()` dan `fillDashToday()` agar angka kartu **Tidak Hadir** (`#rkDashStatTidakHadir`) selalu sinkron dengan jumlah daftar **Karyawan Absen Hari Ini** (`absent_today.length`) dan membedakan status izin/cuti vs absen penuh.
  2. **Modal Konfirmasi `Area Lain` (`#ovAreaLainWarn`)**: Menambahkan dialog dengan teks persis *"Pilih Area ini jika anda sedang ditugaskan untuk Dinas Luar (tidak berada di sekitar kota homebase anda bekerja)"* dan dua tombol aksi: **`Pilih area sekitar`** (hijau, `.rh-btn-area-sekitar`) serta **`Lanjutkan Area Lain`** (merah, `.rh-btn-area-lain`), terhubung ke perubahan `#outArea` dan `outsideProceed()`.
  3. **Delegasi Approval Langsung Aktif**: Menyimpan `S._rawHasSubordinates`, menormalkan alias `from_nik`/`to_nik` di `rhNormalizeApprovalDelegations`, menghitung ulang `S.approver` & me-render ulang navigasi secara reaktif di `rhApplyWorkRulesToRuntime()`, serta memanggil `refreshBadge()` dan `refreshPending()` saat delegasi disimpan.
  4. **Pemindahan `Setting Insentif` ke `Settings`**: Memindahkan `incentive-settings` dari grup sidebar `Insentif` ke dalam hub **`Settings`** (`SETTINGS_SUBPAGES`, `renderSettingsHubPage`, `ROLE_ACCESS_META`, dan `rhDefaultRolePermissions`).
  5. **Pengecualian Insentif Fleksibel & Aturan Sabtu**: Memperluas `rhComputeIncentiveRowTotals` dan tab `Pengecualian Insentif` dengan `INCENTIVE_EXCLUSION_COMPONENTS` (`ALL`, `MEAL`, `TRANSPORT`, `PHONE`, `OUTSIDE`, `PIKET`, `FAMILY_TRIP`, `EXTRA_TRANSPORT`, `REIMBURSEMENT`), kolom badge komponen, tombol `Ubah` & `Pulihkan`, serta menambahkan opsi `meal_saturday_only_field_leads` (default aktif) di `Formula & Skema Insentif` + matriks hak komponen.
  6. **Menu & Halaman `Rekap Reimbursement`**: Menambahkan submenu `Rekap Reimbursement` di bawah grup sidebar `Reimbursement` lengkap dengan halaman `#rkp-reimbursementRecap` (filter bulan/tahun payroll, status approval, kategori, pencarian, KPI ringkasan, tabel kolom `Tanggal | Nama | NIK | Nominal | Keterangan | Status Budget | Status Approval | Aksi`, badge `On Budget` / `Over Budget`, modal detail & persetujuan langsung, serta tombol Cetak Reimbursement).

### Segmen 5 — Pengujian, Verifikasi Build, dan Pembersihan (Selesai)
- File dibuat: `/tests/pure-logic.test.mjs` (7 skenario pengujian terotomasi).
- Pembersihan: Menghapus file sisa `/bun.lock`.
- Hasil Verifikasi:
  - `node --check sw.js`: Lolos tanpa error sintaks.
  - `node --test tests/pure-logic.test.mjs` (termasuk parsing `vm.Script` untuk seluruh blok `<script>` inline di `index.html`): **7/7 Passed (0 Failed)**.
  - HTTP Check `http://127.0.0.1:3000/`: **200 OK**.
  - Build & Lint (`compile_applet` & `lint_applet`): Lolos bersih.

---

### Segmen 6 — Penghapusan Total Mekanisme Notifikasi Lama & Pembangunan Arsitektur Backend Jam 10:00 WIB (Selesai)
- **Analisa & Perubahan Arah (ACC Pengguna)**:
  - Pendekatan lama di sisi klien (timer `setInterval`, penyimpanan state di IndexedDB `reholz_pwa_notif_v1`, `periodicsync`, pembangkit nada sintetis Web Audio `rhPlayNotificationChime`, tombol `Tes Notif`, tombol `Nada Aktif/Senyap`, bilah `#rhMobileNotifBar` dan `#rkNotifReminderBar`) dibatalkan karena notifikasi harus dipicu dari **backend setiap jam 10:00 WIB** dan diterima frontend secara semi-realtime maupun saat PWA ditutup (layaknya pesan WA/SMS dengan suara bawaan perangkat).
- **Implementasi Backend Database & Edge Function**:
  - File baru `/database/migrations/20261209_backend_10wib_push_and_realtime_notifications.sql`:
    - Tabel `public.hris_push_subscriptions` (menyimpan endpoint Web Push per karyawan/perangkat, RLS tertutup untuk klien).
    - Tabel `public.hris_approval_digest_logs` (`UNIQUE (digest_date, employee_id)`), dipublikasikan ke `supabase_realtime` dengan kebijakan `SELECT` aman tanpa PII agar aplikasi yang terbuka menerima pembaruan semi-realtime.
    - RPC klien: `rh_get_push_public_config`, `rh_upsert_push_subscription`, dan `rh_remove_push_subscription`.
    - RPC internal `rh_collect_daily_approver_digests`: menghitung total pengajuan pending (`absensi`, `pengajuan_cuti`, `hr_reimbursement_requests`, `sales_checkpoints`) per approver aktif termasuk **delegasi aktif** (`rh_delegators_for_actor` & `rh_actor_has_superadmin_delegation`) dan hanya mencatat/mengirim jika `pending_total > 0`.
    - Jadwal `pg_cron` `'reholz-approver-10wib-digest'` pada **`'0 3 * * *'`** (10:00 WIB setiap hari) memanggil `rh_trigger_10wib_digest_job()` -> `pg_net` -> Edge Function `approver-digest-push`.
  - File baru `/database/Schema/edge_functions/functions/approver-digest-push/index.ts`:
    - Menyediakan endpoint `public_key` untuk membaca `VAPID_PUBLIC_KEY`.
    - Memverifikasi `x-digest-secret` (`DIGEST_WORKER_SECRET`) atau `Authorization: Bearer <SUPABASE_SERVICE_ROLE_KEY>`, memanggil `rh_collect_daily_approver_digests`, mengirim Web Push terenkripsi (`npm:web-push@3.6.7`, `TTL: 43200`, `urgency: 'high'`) ke setiap perangkat approver, menonaktifkan endpoint kedaluwarsa (`404`/`410`), dan memperbarui status kirim log.
- **Pembersihan Total & Integrasi Frontend + Service Worker**:
  - `/sw.js` diperbarui ke **`v98-backend-push-notif`** (`RH_SHELL_CACHE = 'rehholz-app-shell-v98'`, `RH_EXPECTED_HTML_RELEASE = 'v14.20.0-backend-push'`): menghapus seluruh kode timer/IndexedDB/chime (`RH_NOTIF_DB_NAME`, `maybeShow10WibApproverNotification`, `periodicsync`, `APPROVER_REMINDER_CHECK`, `REHOLZ_PLAY_NOTIF_SOUND`), mempertahankan penyelarasan badge ikon (`SET_APP_BADGE`), serta menambahkan handler event `push` murni dari backend (`silent: false`, `renotify: true`, `vibrate`, ketuk untuk membuka Approval).
  - `/index.html` diperbarui ke **`v14.20.0-backend-push`** (`./sw.js?v=98`): menghapus bersih seluruh blok `rhComputeApproverNotificationState`, `RH_NOTIF_SOUND_KEY` / Web Audio synthesizer, `rhCheck10WibApproverNotification`, `rhRenderMobileNotifBar`, `rhInit10WibApproverTimer`, `#rhMobileNotifBar`, `#rkNotifReminderBar`, serta CSS terkait; menggantinya dengan pendaftaran `PushManager` (`rhEnsurePushSubscription`, `rhUnsubscribePushOnLogout`), langganan semi-realtime `hris_approval_digest_logs` (`rhStartRealtimeDigestListener` + deduplikasi `tag` via `reg.getNotifications`), sinkronisasi status approver dinamis saat delegasi berubah (`rhApplyWorkRulesToRuntime`), dan bilah opt-in izin Push minimal (`#rhPushOptInBar` / `#rkPushOptInBar`) yang hanya tampil bila izin browser masih `'default'`.

### Segmen 7 — Pembaruan Unit Test & Verifikasi Akhir Arsitektur Notifikasi Backend (Selesai)
- Pembaruan `/tests/pure-logic.test.mjs`: menambahkan validasi penghapusan seluruh token notifikasi timer/chime lama di `index.html` & `sw.js`, sekaligus verifikasi penuh pipeline Web Push, Supabase Realtime, migrasi SQL `20261209`, dan Edge Function `approver-digest-push`.
- Hasil Verifikasi:
  - `node --check sw.js`: Lolos tanpa error sintaks.
  - `node --test tests/pure-logic.test.mjs`: **8/8 Passed (0 Failed)** (termasuk validasi sintaks `vm.Script` untuk seluruh inline `<script>` di `index.html`).
  - HTTP Check `http://127.0.0.1:3000/`: **200 OK**.
  - Build & Lint (`compile_applet` & `lint_applet`): Lolos bersih.

---

# Plan & Progress — Refactoring & Penyempurnaan Sistem v15 (17 Poin Utama)

---

## Rencana Kerja Lengkap (Plan)

1. **Sinkronisasi Rekap Insentif & Audit Insentif + Desain Ulang Tabel & Filter Komponen Checkbox (Req #1, #2, #6)**
   - Audit fungsi backend `hris_incentive_calculate` + `hr_get_incentive_employee_recap` dan frontend `rhComputeIncentiveRowTotals` + `rhBuildIncentiveAuditView` + `paintIncentiveAuditPage`.
   - Menghilangkan seluruh ketidaksinkronan (pengecualian komponen `excluded_components`, tutup bulanan `transport_cap`/`phone_cap`, penyertaan semua komponen `Transport`, `Pulsa`, `Kompensasi Pulang`, `Reimbursement`, `Kurang Bayar`, serta `Ekstra Transport PM ke Pasuruan` termasuk kunjungan Checkpoint).
   - Mengubah UI filter Audit Insentif dari single dropdown menjadi **checkbox per komponen** yang bisa dicentang bebas, serta mendesain ulang tabel Audit Insentif menjadi tabel rekonsiliasi per komponen & per hari yang totalnya 100% cocok dengan `Rekap Insentif`.

2. **Filter Header Ala Excel pada Semua Tabel & UI Bersih (Req #3, #16)**
   - Membangun mesin filter header ala Excel universal (`rhInitExcelTableHeaders`) yang bekerja pada seluruh tabel interaktif (baik tabel dengan sort otomatis, multi-row header `rowspan`/`colspan` seperti `Rekap Insentif`, maupun tabel dengan custom sort seperti `Rekap Absensi`, `Daftar Karyawan`, `Laporan Absensi`, `Sales`, `Construction & Instalation`, `Audit Insentif`, `Rekap Time Off`, `Rekap Reimbursement`, `Manajemen Data`, `Aturan Pekerjaan`, `Log`, dll.), terintegrasi rapi satu tempat dengan ikon sort pada header kolom. Mengecualikan tabel khusus cetak (`Cetak PDF/Rekap/BKK/Reimbursement`).
   - Membersihkan panduan-panduan instruksional yang tidak perlu (`.rk-note`, subteks panduan panjang) di seluruh antarmuka agar UI tetap bersih.

3. **Checkpoint MO & Checkpoint CI, Tanpa Persetujuan, Menu Sidebar & Peta Rute (Req #4, #5, #7, #8, #9, #10, #11)**
   - Mengubah nama fitur Checkpoint lama menjadi **`Checkpoint MO`** dan mengganti field **Remarks** menjadi dropdown dengan opsi persis: `Pilih` (default, wajib pilih lain sebelum submit), `Presentasi Online`, `Follow Up`, `Nego (Ada Quote)`, `Koordinasi (Ada Kontrak)`, `Problem!`, `Office Work (tidak ada kegiatan presentasi)`.
   - Menambahkan fitur baru **`Checkpoint CI`** yang lebih sederhana: hanya berisi **Start dari** (berlanjut otomatis dari CP sebelumnya), **Tiba di** (GPS), dan **Remarks** teks bebas biasa (tanpa dropdown/mode transport/note/firma/PIC/telepon).
   - Menambahkan pengaturan di **Settings (`Aturan Pekerjaan & Area`)** untuk menentukan per karyawan mana yang menampilkan **`Checkpoint MO`**, **`Checkpoint CI`**, atau **Nonaktif**.
   - **Menghapus seluruh alur persetujuan Checkpoint**: penyimpanan langsung berstatus `DISETUJUI`, pembatalan langsung oleh pemilik/admin tanpa antrean approval, menghapus kategori Checkpoint dari `rh_get_pending_checkpoint_approvals`, digest 10:00 WIB `rh_collect_daily_approver_digests`, `Menunggu Persetujuan` desktop, dan Inbox mobile.
   - Memindahkan menu sidebar **`Sales`** ke dalam grup baru **`Checkpoint >> Sales`** dan menambah submenu **`Checkpoint >> Construction & Instalation`** lengkap dengan tabel data, filter Excel, peta rute, dan ekspor XLSX.
   - Membentuk garis rute peta dari **`Clockin > CP1 > CP2 > CP3 > ...`** untuk Sales maupun CI, dengan **jarum dan garis merah** untuk **Checkpoint MO** dan **jarum dan garis kuning** berukuran & berbentuk persis sama untuk **Checkpoint CI**.

4. **Aturan Beda Area Clock-In / Clock-Out & Kunjungan PM Surabaya ke Pasuruan (Req #12, #13, #14)**
   - Menambahkan menu di **Settings (`Aturan Pekerjaan & Area`)** untuk menentukan karyawan mana saja yang **diizinkan Clock In & Clock Out di area berbeda**.
   - Memperbarui backend (`submit_attendance`, `hris_validate_outside_location_attendance`, `hris_incentive_calculate`) dan frontend (`openOutside`, `outsideProceed`):
     - Jika karyawan yang diizinkan melakukan Clock In di Kantor lalu Clock Out di Dinas Luar (misal `Area 1`), hak Kantor (`Uang Makan` & `Transport`) hari tersebut hilang/tidak dihitung dan **digantikan oleh hak Dinas Luar `Area 1`** (termasuk bila Clock In di Area X dan Clock Out di Kantor, atau memilih area berbeda).
     - Jika seorang **PM** yang berhomebase utama bukan Pasuruan (misal Surabaya) mampir ke Kantor Pasuruan — baik melalui **Clock In / Clock Out** maupun melalui **Checkpoint** (koordinat di radius kantor Pasuruan aktif atau keterangan mengarah ke Kantor Pasuruan) — maka hari tersebut berhak atas **Ekstra Transport**.

5. **Perbaikan DB Migration `Test Ringan` + Penjelasan PAT & Verifikasi Penuh (Req #15, #17)**
   - Memperbaiki kegagalan `Test Ringan (source)` & `Test Ringan (target)` (`Unexpected token '<', "<html> <he"... is not valid JSON`) pada `server.js` dan `index.html` dengan jalur relatif `./api/migration/probe`, pembacaan teks + pengecekan JSON aman, middleware JSON `/api/*`, serta fallback probe langsung ke Supabase REST & Storage API apabila berjalan di hosting statis tanpa backend Node.
   - Menambah pengujian unit di `/tests/pure-logic.test.mjs`, memvalidasi sintaks semua script, menjalankan `compile_applet`, `lint_applet`, `node --test`, dan verifikasi HTTP `/api/migration/probe`.

---

## Log Progress Terperinci

### Segmen 1 — Membaca & Analisa Kode Eksisting per Sub-Segmen (Selesai)
- **Sub-segmen 1A (Backend Checkpoint & Persetujuan — `20261204`, `20261206`, `20261207`, `20261209`)**:
  - Ditemukan constraint `transport_mode CHECK (transport_mode IN ('Mobil', 'Motor', 'Umum'))` pada `public.sales_checkpoints` yang menghalangi input `Checkpoint CI` yang tidak memakai Mode Transport.
  - Ditemukan `rh_submit_checkpoint` pada `20261207` mengeset `PENDING_ATASAN`/`PENDING_HR` alih-alih langsung `DISETUJUI`, serta `rh_get_pending_checkpoint_approvals` & `rh_collect_daily_approver_digests` (`20261209`) ikut menghitung antrean approval Checkpoint.
  - Solusi: Tambah kolom `checkpoint_type text DEFAULT 'MO'`, longgarkan constraint `transport_mode`, simpan langsung sebagai `DISETUJUI`, kosongkan antrean & digest approval Checkpoint, dan dukung filter `p_checkpoint_type` di `rh_get_my_checkpoints` & `rh_get_sales_checkpoints`.
- **Sub-segmen 1B (Backend Absensi & Insentif — `routine_definitions.sql:24165–24435`, `20261205`, `20261208`)**:
  - `submit_attendance` sudah mengevaluasi cabang sekunder via `rh_get_secondary_branches`, namun belum membaca flag per-karyawan izin Clock Out beda area (`employeeDiffClockOutArea`) pada `rh_app_rules` saat validasi Clock Out di `hris_validate_outside_location_attendance`.
  - Di `hris_incentive_calculate` (`20261208`), CTE `daily0` masih bergantung pada `area_count <= 1` dan pemilihan `area` masih `COALESCE(MASUK, PULANG)`. Jika `MASUK = Area 1` dan `PULANG = Area 2`, `area_count = 2` membuat kedua area gugur. Jika `MASUK = Kantor` dan `PULANG = Area 1`, `outside_flag` sudah `TRUE` namun perlu sinkronisasi penuh dengan `employeeDiffClockOutArea` agar `Uang Makan` & `Transport` Kantor digantikan oleh `Area 1` sesuai aturan (dan mendukung urutan `PULANG` sebagai area penentu bila berbeda untuk karyawan yang diizinkan).
  - CTE `pm_pasuruan_daily` pada `hris_incentive_calculate` baru memeriksa tabel `public.absensi`, belum memeriksa tabel `public.sales_checkpoints` (MO maupun CI). Perlu ditambah union query terhadap `public.sales_checkpoints` yang beririsan radius `lokasi_kantor` Pasuruan aktif atau penyebutan Kantor Pasuruan.
- **Sub-segmen 1C (Frontend Audit Insentif vs Rekap Insentif — `index.html:5623–5685, 7017–7195, 27058–27118, 28770–28915`)**:
  - Teridentifikasi 4 sumber utama ketidakcocokan di `rhBuildIncentiveAuditView`:
    1. Tidak menerapkan `emp.excluded_components` pada nilai harian (`dMeal`, `dTransAmt`, `dPhoneAmt`, `dOutAmt`, `dPiketAmt`, `dExtra`), berbeda dengan `rhComputeIncentiveRowTotals` pada Rekap Insentif.
    2. Mode `'ALL'` pada baris `7127` menjumlahkan `dMeal + dOutAmt + dPiketAmt + dExtra` — **kehilangan** `Transport`, `Pulsa`, `Kompensasi Pulang Keluarga`, `Reimbursement`, dan `Kurang Bayar`.
    3. Baris `TRANSPORT`/`PHONE` menampilkan tarif harian rata-rata tanpa rekonsiliasi selisih pembulatan/batas maksimal bulanan (`cap` saat `>= 25 hari`).
    4. `rhEnrichIncentiveExtraTransport` hanya mendeteksi kunjungan Pasuruan dari `details[]` absensi, belum memperhitungkan checkpoint Pasuruan ketika memakai fallback preview.
  - Dropdown `#rkIncAuditSegment` akan diganti menjadi **checkbox multi-komponen** lengkap dengan tabel Audit baru yang menampilkan kolom per komponen terpilih, Subtotal, Total Audit, Rekonsiliasi dengan Rekap, dan rincian harian akurat.
- **Sub-segmen 1D (Navigasi Sidebar, Settings, Checkpoint UI & Peta — `index.html:3342–3695, 7947–7973, 12815–12961, 13646–14190, 18722–18895, 19445–19930, 23650–23940`)**:
  - Sidebar `#rkNav` masih menempatkan `Sales` di bawah `Waktu & Kehadiran`; perlu grup baru **`Checkpoint`** (`Sales` & `Construction & Instalation`).
  - `openOutside()` / `outsideProceed()` hanya mengecek `attendancePolicy.lockClockOutAreaToClockIn` secara global; perlu mengecek override per-karyawan `employeeDiffClockOutArea[nik]` yang dikonfigurasi pada Settings.
  - `paintAttLiveMap`, `rhGroupCheckpointRoutesByEmployee`, dan halaman Sales/CI perlu membentuk jalur polyline mulai dari titik **`Clock In`** karyawan (`[ClockIn, CP1, CP2, ...]`), dengan jarum & garis merah untuk MO serta kuning untuk CI.
- **Sub-segmen 1E (DB Migration `Test Ringan` — `server.js:198–260`, `index.html:30240–30285`)**:
  - `runProbe` di `index.html:30265` memanggil `fetch('/api/migration/probe', ...)` lalu langsung `await resp.json()`. Saat aplikasi berjalan di static host (seperti GitHub Pages) atau subpath tanpa handler `/api/migration/probe`, server mengembalikan halaman `<html>...` (404/fallback SPA), menyebabkan error `Unexpected token '<', "<html> <he"... is not valid JSON`.
  - Perbaikan: gunakan `./api/migration/probe`, baca body sebagai `text()` lalu validasi JSON, pastikan `server.js` mengembalikan JSON untuk semua `/api/*`, dan tambahkan **fallback probe browser langsung** ke endpoint REST (`/rest/v1/`) dan Storage (`/storage/v1/bucket`) menggunakan `Service Role Key` target/sumber (keduanya mendukung CORS tanpa butuh PAT).

### Segmen 2 — Migrasi SQL Backend (`20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql`) (Selesai)
- File dibuat: `/database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql`.
- Sub-segmen yang dikerjakan:
  - **2A (Skema `public.sales_checkpoints` & Checkpoint MO/CI)**: Menambah kolom `checkpoint_type text DEFAULT 'MO'`, melonggarkan constraint `transport_mode` (membolehkan `'-'` untuk `Checkpoint CI`), memutakhirkan data checkpoint lama yang masih berstatus pending menjadi `DISETUJUI`.
  - **2B (RPC Checkpoint Tanpa Approval)**: Memperbarui `rh_submit_checkpoint` (mendukung `p_checkpoint_type` `'MO'|'CI'`, validasi dropdown Remarks MO vs Remarks teks bebas CI, langsung menyimpan sebagai `DISETUJUI`), `rh_cancel_checkpoint_request` (batal langsung oleh pemilik/admin), `rh_get_pending_checkpoint_approvals` (selalu kosong `'[]'`), `rh_collect_daily_approver_digests` (`v_cp := 0`), `rh_get_my_checkpoints`, `rh_get_sales_checkpoints` (filter `p_checkpoint_type`), serta `hr_get_dashboard_panels`.
  - **2C (`hris_incentive_calculate` — Beda Area & PM Pasuruan)**: Membaca `employeeDiffClockOutArea` dari `rh_app_rules`, menggantikan hak Kantor (`Uang Makan` & `Transport`) dengan `Dinas Luar Area X` ketika Clock In di Kantor lalu Clock Out di luar kantor, menangani pergantian area Clock In/Out bagi karyawan yang diizinkan, serta memperluas `pm_pasuruan_daily` agar kunjungan PM non-Pasuruan ke Kantor Pasuruan via **Absensi (Clock In/Out)** maupun **Checkpoint (MO/CI)** sama-sama memperoleh Ekstra Transport.

### Segmen 3 — Perbaikan `Test Ringan` Migrasi DB & Klarifikasi PAT (Selesai)
- File diubah: `/server.js` & `/index.html`.
- Sub-segmen yang dikerjakan:
  - **3A (`server.js`)**: Menambahkan middleware JSON 404 & error handler untuk semua rute `/api/*` agar tidak pernah jatuh ke fallback HTML `index.html`.
  - **3B (`index.html` `runProbe` & `runDirectBrowserProbe`)**: Mengubah pemanggilan ke jalur relatif `./api/migration/probe`, membaca respons sebagai teks sebelum parsing JSON, serta menyediakan fallback **probe browser langsung** ke endpoint Supabase `/rest/v1/` dan `/storage/v1/bucket` bila backend Node tidak tersedia (seperti GitHub Pages), serta memperjelas label bahwa project **Target tidak membutuhkan PAT** (PAT hanya opsional untuk cek Edge Functions via Management API).

### Segmen 4 — Pengaturan Settings untuk Mode Checkpoint (MO / CI) & Izin Beda Area Clock In/Out (Selesai)
- File diubah: `/index.html`.
- Sub-segmen yang dikerjakan:
  - **4A (`rhDefaultWorkRules` & `rhNormalizeWorkRules`)**: Menambah field `employeeCheckpointModes` (`'MO' | 'CI' | 'NONE'`) dan `employeeDiffClockOutArea` (`boolean`) serta helper `rhResolveEmployeeCheckpointMode` dan `rhResolveEmployeeDiffClockOutArea` yang diekspor ke `window` & `window.rhWorkRules`.
  - **4B (`Settings Hub` & `Aturan Pekerjaan` Tab 4)**: Menambahkan kartu pintasan **`Checkpoint (MO / CI) & Beda Area`** di Settings dan Tab 4 khusus **`4. Checkpoint (MO/CI) & Beda Area`** berisi matriks per karyawan untuk memilih mode **`Checkpoint MO`**, **`Checkpoint CI`**, atau **`Nonaktif`** serta checkbox izin **Beda Area Clock In & Out**.
  - **4C (`openOutside` & `outsideProceed`)**: Menghubungkan izin beda area per karyawan ke dialog luar kantor Clock Out agar karyawan yang diizinkan tidak lagi terkunci pada area Clock In.

### Segmen 5 — Checkpoint MO / CI, Penghapusan Approval, Menu Sidebar & Peta Rute Clockin > CP1 > CP2 (Selesai)
- File diubah: `/index.html`.
- Sub-segmen yang dikerjakan:
  - **5A (Pure Helpers, Peta Teardrop Merah & Kuning, dan API Bridge)**: Menambahkan `rhNormalizeCheckpointType`, memperbarui `rhAssignDailyCheckpointNumbers` agar berurutan per `(employee|tanggal|checkpointType)`, memperbarui `rhGroupCheckpointRoutesByEmployee` agar polyline dimulai dari titik `Clock In` karyawan (`[ClockIn, CP1, CP2, ...]`), menambahkan `rhCheckpointMapPinHtml` (Merah `#D92D20` untuk `MO`, Kuning `#EAB308` dengan border `#854D0E` untuk `CI` berukuran & berbentuk SVG teardrop `25x41` identik), serta `rhCheckpointClockInPinHtml` & `rhFormatCheckpointMapTooltip`. Memperbarui API bridge untuk `p_checkpoint_type` serta menihilkan antrean `getPendingCheckpointApprovals` & approval RPC.
  - **5B (Mobile UI `Checkpoint MO` vs `Checkpoint CI`)**: Mengganti label tombol mobile menjadi `Checkpoint MO` / `Checkpoint CI` (atau disembunyikan saat `NONE`) sesuai pengaturan Settings per karyawan. Mengganti Remarks `Checkpoint MO` menjadi dropdown persis 7 opsi (`Pilih` default wajib pilih, `Presentasi Online`, `Follow Up`, `Nego (Ada Quote)`, `Koordinasi (Ada Kontrak)`, `Problem!`, `Office Work (tidak ada kegiatan presentasi)`). Menyederhanakan `Checkpoint CI` agar hanya menampilkan `Start dari`, `Tiba di`, dan `Remarks` teks bebas tanpa dropdown/note/firma/PIC/telepon. Menghilangkan seluruh pengajuan pembatalan/approval checkpoint sehingga langsung tersimpan `DISETUJUI` dan dapat dibatalkan langsung tanpa antrean persetujuan (mobile Inbox maupun 10:00 WIB digest).
  - **5C (Desktop Sidebar, Construction & Instalation, Peta Rute & Penghapusan Approval Desktop)**: Memindahkan `Sales` dari grup `Waktu & Kehadiran` ke grup baru **`Checkpoint`** bersama submenu baru **`Construction & Instalation`** (`#rkp-construction`). Memperbarui `Persebaran Karyawan` (`paintAttLiveMap`), `Checkpoint >> Sales` (`#rkSalesMap` merah), dan `Checkpoint >> Construction & Instalation` (`#rkCiMap` kuning) untuk menggambar rute `Clockin > CP1 > CP2 > ...`. Menghapus seluruh item dan dialog persetujuan checkpoint dari `Menunggu Persetujuan`, notifikasi desktop, dan `renderSalesPage`.

### Segmen 6 — Sinkronisasi Audit Insentif vs Rekap Insentif, Filter Checkbox Multi-Komponen & Tabel Rekonsiliasi (Selesai)
- File diubah: `/index.html`.
- Sub-segmen yang dikerjakan:
  - **6A (Model 14 Komponen Kanonik & Rekonsiliasi `rhBuildIncentiveAuditView`)**:
    - Menambahkan `RH_AUDIT_BASE_COMPONENTS` berisi 14 komponen resmi yang persis menyusun kolom **Rekap Insentif**: `MEAL` (Uang Makan), `TRANSPORT` (Transport), `PHONE` (Pulsa), `OUTSIDE_1` (Area 1), `OUTSIDE_2` (Area 2), `OUTSIDE_3` (Area 3), `OUTSIDE_4` (Area 4), `OUTSIDE_LAIN` (Area Lain), `PIKET` (Uang Piket), `EXTRA_TRANSPORT` (Ekstra Transport), `FAMILY_TRIP` (Kompensasi Pulang), `REIM_ENTERTAIN` (Reimb. Entertain), `REIM_TRANSPORT` (Reimb. Transport), dan `UNDERPAYMENT` (Kurang Bayar).
    - Memperbarui `rhEnrichIncentiveExtraTransport` untuk ikut mengenali kunjungan PM non-Pasuruan via Checkpoint (`d.pasuruan_checkpoint === true`), serta menyinkronkan pengecualian komponen `emp.excluded_components` (`rhAuditEmployeeExclSet`), batas maksimal bulanan `transport_cap`/`phone_cap` (>= 25 hari hadir dengan baris penyesuaian pembulatan/cap), dan aturan beda area Clock In/Out.
    - Memperbarui `rhBuildIncentiveAuditView` agar mendukung seleksi multi-komponen (`selectedKeys` array maupun string backward-compatible `'ALL'`) dan menghasilkan **Summary Rekonsiliasi per Karyawan** (`summaryRows`: jumlah per komponen terpilih, Subtotal Harian, Penyesuaian Cap & Berkala, Total Audit, Total Rekap, Selisih) serta **Detail Harian & Penyesuaian** yang jumlah totalnya **100% sinkron dengan `rhComputeIncentiveRowTotals` (`Selisih = Rp 0`)**.
  - **6B (Desain Ulang UI `Audit Insentif`, Filter Checkbox Komponen & Ekspor XLSX 2 Sheet)**:
    - Mengganti dropdown `#rkIncAuditSegment` pada `renderIncentiveAuditPage` dan `paintIncentiveAuditPage` menjadi **panel checklist komponen** (setiap komponen bisa dicentang bebas + tombol preset cepat `Semua Komponen`, `Subsidi`, `Dinas Luar`, `Kosongkan`).
    - Menampilkan 4 KPI sinkronisasi (`Total Komponen Tercentang`, `Total Rekap Insentif`, `Selisih vs Rekap` dengan indikator hijau `✓ Rp 0 (Sinkron 100%)`, dan `Karyawan & Baris Audit`), diikuti **Tabel 1: Rekonsiliasi Audit vs Rekap Insentif per Karyawan** dan **Tabel 2: Rincian Audit Harian & Penyesuaian Komponen** (beserta keterangan aturan otomatis, misal substitusi beda area, pengecualian komponen, cap >=25 hari, dan PM Surabaya ke Pasuruan).
    - Memperbarui `exportIncentiveAuditXlsx` agar mengekspor 2 sheet (`Rekonsiliasi_Karyawan` dan `Rincian_Harian_Audit`).

### Segmen 7 — Filter Header Ala Excel Universal pada Semua Tabel & Pembersihan UI (Selesai)
- File diubah: `/index.html`.
- Sub-segmen yang dikerjakan:
  - **7A (Pure Helpers & Pembanding Nilai Cerdas)**: Menambahkan `rhNormalizeExcelFilterValue`, `rhParseExcelSortValue` (pengenalan nominal `Rp 1.250.000`, angka pemisah ribuan Indonesia, tanggal ISO/`DD/MM/YYYY`, dan string lokal Indonesia), `rhCompareExcelCellValues`, `rhExcelFilterCollectOptions`, dan `rhExcelFilterValueMatches` ke `window`.
  - **7B (Mesin Filter Header Ala Excel `rhInitExcelColumnFilters` & Integrasi Sort)**:
    - Mendukung seluruh tabel interaktif (`rk-table`, `rk-incentive-table`, `rk-employee-directory`, `rk-att-monitor-table`, `rk-att-summary-table`, `rk-sales-table`, `rk-construction-table`, `rk-audit-summary-table`, `rk-audit-table`, `rk-manage-table`, `rk-reim-recap-table`, `rk-formula-matrix-table`, `rk-rules-matrix-table`, `rk-roleaccess-matrix`, dll.), termasuk **header multi-baris (`rowspan`/`colspan` seperti Rekap Insentif)** melalui `rhComputeLeafHeaders`, serta mengecualikan tabel khusus cetak (`.rk-incentive-exact-table`, `.rk-incentive-ledger-table`, `.bkk-lines`, `.rh-reimburse-table`).
    - Menyatukan ikon sort (`↕ / ▲ / ▼`) dan tombol corong filter Excel (`.rh-xl-btn`) rapi berdampingan dalam satu kontrol header `.rh-xl-th`. Popover `#rhExcelFilterPop` menyediakan opsi **Urut A → Z / Z → A**, kotak pencarian nilai kolom, `Pilih Semua` / `Kosongkan` / `Reset Kolom`, daftar checkbox nilai unik dengan jumlah baris, serta `Reset Tabel`.
    - Terhubung aman dengan tabel bersort kustom (`paintEmpSortHeaders`, `paintAttendanceMonitorSortHeaders`, `paintSummarySortHeaders`), menumpuk bersih bersama pencarian global tanpa bentrok (`classList.toggle('rh-xl-row-hidden')`), mempertahankan baris grup (`rk-ra-group-row`) dan `<tfoot>`, serta memantau pembaruan DOM tabel secara otomatis lewat `MutationObserver`.
  - **7C (Pembersihan UI / Clean UI)**: Menghapus subjudul deskriptif yang tidak perlu pada panel DB Migration dan menyingkirkan pseudo-element `::after` sort lama agar header seluruh tabel tampil rapi & seragam.

### Segmen 8 — Pengujian Unit, Verifikasi Build, Lint & Runtime Server (Selesai)
- File diperbarui: `/tests/pure-logic.test.mjs`.
- Pengujian terotomasi yang ditambahkan & dijalankan:
  - Validasi SQL `20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql`, respons JSON `/api/*` di `server.js`, probe migrasi langsung di browser (`runDirectBrowserProbe`), serta kejelasan bahwa project **Target tidak membutuhkan PAT**.
  - Validasi resolusi pengaturan per karyawan (`rhResolveEmployeeCheckpointMode` & `rhResolveEmployeeDiffClockOutArea`).
  - Validasi penghapusan total approval checkpoint, pembatalan langsung, pin SVG `25x41` Merah (`MO`) & Kuning (`CI`), serta pembentukan polyline mulai dari titik `Clock In` (`Clockin > CP1 > CP2`).
  - Validasi rekonsiliasi 100% (`Selisih = Rp 0`) antara **Audit Insentif** dan **Rekap Insentif**, checklist multi-komponen, pengecualian komponen (`excluded_components`), beda area Clock In/Out, dan kunjungan PM Surabaya ke Pasuruan via Checkpoint.
  - Validasi helper pembanding & filter kolom header ala Excel (`Rp` currency, tanggal `DD/MM/YYYY`, pencarian opsi unik).
- Hasil Verifikasi Akhir:
  - `node --check sw.js` & `node --check server.js`: Lolos tanpa error sintaks.
  - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **13/13 Passed (0 Failed)** (termasuk parsing `vm.Script` untuk seluruh `<script>` inline di `index.html`).
  - `compile_applet`: Build berhasil bersih.
  - `lint_applet`: Linting berhasil bersih.
  - Verifikasi HTTP lokal (`http://127.0.0.1:3000/`): `GET / -> 200`, `POST /api/migration/probe -> 400 application/json` (respons JSON valid tanpa kebocoran HTML `<`).

### Segmen 9 — Pemurnian Menu `Checkpoint` sebagai Tabel + Ekspor XLSX & Penyatuan Peta di `Persebaran Karyawan` (Selesai)
- **Analisa & Rencana Perubahan (Sesuai Arahan Pengguna)**:
  - Pengguna menegaskan bahwa submenu `Checkpoint >> Sales` dan `Checkpoint >> Construction & Instalation` merupakan **tabel murni beserta ekspor `.xlsx`** (bukan tempat peta), dengan kolom `Construction & Instalation` lebih ringkas mengikuti field input CI, sedangkan **seluruh peta rute dipusatkan menjadi satu di `Waktu & Kehadiran >> Persebaran Karyawan`**.
- **Implementasi pada `/index.html`**:
  1. **Penghapusan Peta dari Halaman Checkpoint**: Menghapus panel peta `#rkSalesMap`, `#rkCiMap`, fungsi `paintDedicatedCheckpointMap`, dan query absensi berlebih di `fetchSalesCheckpoints` / `fetchConstructionCheckpoints`. Menambahkan helper `rhFetchCheckpointTableRows` dengan fallback otomatis ke pemanggilan 4-parameter bila database belum menjalankan migrasi `p_checkpoint_type`.
  2. **Tabel Murni + Ekspor XLSX**:
     - **`Checkpoint >> Sales` (`rk-sales-table` & `exportSalesCheckpointsXlsx`)**: 12 kolom lengkap (`Nomor`, `Tanggal`, `Nama Sales`, `Start dari`, `Tiba di`, `Mode Transport`, `Remarks`, `Note`, `Firma`, `PIC Client`, `No. Telepon`, `Status`) lengkap dengan filter header Excel dan tombol `Ekspor Excel`.
     - **`Checkpoint >> Construction & Instalation` (`rk-construction-table` & `exportConstructionCheckpointsXlsx`)**: 7 kolom ringkas (`Nomor`, `Tanggal`, `Nama Karyawan`, `Start dari`, `Tiba di`, `Remarks`, `Status`) lengkap dengan filter header Excel dan tombol `Ekspor Excel`.
  3. **Satu Peta Terpadu di `Waktu & Kehadiran >> Persebaran Karyawan` (`#rkp-attmap`)**: Menampilkan secara terpadu **Clock In Aktif**, rute **Checkpoint MO** (pin & garis merah dari `Clockin > CP1 > CP2`), dan rute **Checkpoint CI** (pin & garis kuning dari `Clockin > CP1 > CP2`), dilengkapi filter **`Tampilan Peta`** (`#rkAttLiveTypeFilter`: `Semua (Presensi + MO + CI)`, `Checkpoint MO (Merah)`, `Checkpoint CI (Kuning)`, `Clock In Aktif Saja`) serta ringkasan jumlah aktif, titik MO, titik CI, dan jumlah rute.
- **Pembaruan Pengujian (`/tests/pure-logic.test.mjs`)**: Memastikan `#rkSalesMap`, `#rkCiMap`, dan `paintDedicatedCheckpointMap` sudah dihapus, tabel CI 7 kolom & ekspor XLSX aktif, dan peta terpadu `#rkAttLiveMap` memiliki `#rkAttLiveTypeFilter`.
- **Hasil Verifikasi**:
  - `node --check sw.js` & `node --check server.js`: Lolos tanpa error sintaks.
  - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **13/13 Passed (0 Failed)**.
  - `compile_applet` & `lint_applet`: Lolos bersih.
  - Verifikasi HTTP `GET http://127.0.0.1:3000/`: **200 OK**.

### Segmen 10 — Penghapusan Kolom & Lencana Status pada Checkpoint (Selesai)
- **Analisa & Rencana Perubahan (Sesuai Arahan Pengguna)**:
  - Karena Checkpoint tidak lagi melalui alur persetujuan (approval), kolom `Status` pada tabel desktop serta lencana `Disetujui` pada riwayat mobile tidak diperlukan.
- **Implementasi pada `/index.html`**:
  1. **Tabel `Checkpoint >> Sales` (`rk-sales-table` & `exportSalesCheckpointsXlsx`)**: Menghapus kolom `Status` dari header/isi tabel dan ekspor `.xlsx` sehingga tersisa 11 kolom bersih (`Nomor`, `Tanggal`, `Nama Sales`, `Start dari`, `Tiba di`, `Mode Transport`, `Remarks`, `Note`, `Firma`, `PIC Client`, `No. Telepon`), mengecualikan item yang sudah dibatalkan, serta menjaga opsi `Batalkan` langsung bagi pemilik data pada kolom `Nomor`.
  2. **Tabel `Checkpoint >> Construction & Instalation` (`rk-construction-table` & `exportConstructionCheckpointsXlsx`)**: Menghapus kolom `Status` dari header/isi tabel dan ekspor `.xlsx` sehingga tersisa 6 kolom ringkas (`Nomor`, `Tanggal`, `Nama Karyawan`, `Start dari`, `Tiba di`, `Remarks`).
  3. **Riwayat Mobile (`renderTodayCheckpoints`)**: Menghapus lencana status `Disetujui` pada item checkpoint aktif (hanya menampilkan penanda apabila berstatus `Menunggu Sinkron Lokal` atau `Dibatalkan`).
- **Pembaruan Pengujian & Verifikasi**:
  - Memperbarui `/tests/pure-logic.test.mjs` untuk memvalidasi struktur 11 kolom Sales dan 6 kolom CI tanpa kolom `Status`.
  - `node --check sw.js` & `node --check server.js`: Lolos tanpa error sintaks.
  - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **13/13 Passed (0 Failed)**.
  - `compile_applet` & `lint_applet`: Lolos bersih.
  - Verifikasi HTTP `GET http://127.0.0.1:3000/`: **200 OK**.

---

## Rencana Kerja & Progress Detail (Putaran Perbaikan v14.21 — RPC Insentif, Periode Tabel, Format `dd-mm-yyyy`, Tombol Filter `Terapkan`, & Clean UI)

### Rencana (Plan)
1. **Perbaikan Kegagalan RPC `Rekap Insentif` (`hr_get_incentive_employee_recap`)**:
   - Menyediakan migrasi SQL baru `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql` agar idempoten menjaga skema (`incentive_employee_exclusions.excluded_components`, kolom `sales_checkpoints`), mengganti regex `\bpasuruan\b` (backspace ASCII di PostgreSQL) menjadi `\ypasuruan\y`, menaikkan `statement_timeout` menjadi `60s`, menghilangkan atribut `STABLE` dari `hr_get_incentive_employee_recap`, memulihkan `GRANT EXECUTE` ke `anon, authenticated, service_role`, dan mengirim `NOTIFY pgrst, 'reload schema'`.
   - Memperbarui pemanggilan RPC di frontend (`index.html`) melalui helper `rhFetchIncentiveEmployeeRecap(params)` untuk mencoba `hr_get_incentive_employee_recap`, fallback otomatis ke `hr_get_incentive_employee_recap__base` bila timeout/belum tersedia, serta menampilkan kode & pesan error asli backend pada **Rekap Insentif** maupun **Audit Insentif**.
2. **Menampilkan Rentang Periode pada Setiap Tabel Berperiode**:
   - Menambahkan badge/chip periode seragam (`.rk-table-card-head` & `.rk-period-chip`) dengan format `Periode: dd-mm-yyyy s.d. dd-mm-yyyy` pada seluruh tabel yang memiliki rentang periode (termasuk tabel dengan periode otomatis/read-only seperti Dashboard Kontrak Berakhir 60 Hari, Laporan HR Bulanan, Rekap Time Off, Monitoring Absensi + modal detail, Manajemen Data, Checkpoint Sales MO, Checkpoint CI, Kalender Kerja, Laporan Absensi, Riwayat Presensi, Log Aktivitas, Rekap Insentif, Rekap Reimbursement, serta kedua tabel Audit Insentif).
3. **Standardisasi Seluruh Tanggal ke Format `dd-mm-yyyy`**:
   - Menambahkan helper global murni (`rhFormatDateDmy`, `rhFormatDateTimeDmy`, `rhFormatPeriodRangeDmy`, `rhMonthBoundsDmy`) serta memperbarui seluruh formatter desktop, mobile, modal, tabel, notifikasi, XLSX detail tanggal, dan cetakan (menjaga format ISO hanya di `<input type="date">`, parameter RPC, nama file ekspor, dan kunci pengurutan kronologis internal).
4. **Perbaikan Tombol `Terapkan` Popover Filter Kolom**:
   - Memperbaiki cakupan variabel CSS `--rk-green` / `--rk-green-dark` dan aturan eksplisit `#007850` / `#FFFFFF` pada `.rh-xl-pop` dan `.rh-xl-pop .rk-mini` agar tombol `Terapkan` (`#rhXlApplyBtn`) serta `Batal` / `Reset Tabel` kontras dan terlihat jelas.
5. **Pembersihan UI (Clean UI Tanpa Panduan Berlebih)**:
   - Menghapus teks panduan/pengantar dan note idle status yang tidak diperlukan (Ubah PIN, Daftar Bawahan Mitra, Pengecualian Insentif, Note Sinkron Kalender Kerja, Subtitle Panduan Komponen Audit, serta idle status note pada Setting Dokumen/Batas Reimbursement/Formula/Rekap Insentif yang tetap disembunyikan otomatis melalui `.rk-incentive-note:empty`).
6. **Pengujian & Verifikasi Menyeluruh**:
   - Memperbarui `/tests/pure-logic.test.mjs`, menjalankan `node --check`, `node --test`, `compile_applet`, `lint_applet`, dan memverifikasi server port `3000`.

### Segmen 11 — Hasil Reading & Analisa Lengkap per Segmen & Sub-Segmen (Selesai)
- **Sub-Segmen 11A (Analisa Skema SQL `schema.sql`, `20261208`, & `20261210` untuk Kegagalan RPC `hr_get_incentive_employee_recap`)**:
  - Membaca `/database/Schema/database/schema.sql` baris `4340–4395` dan menemukan bahwa `public.hr_get_incentive_employee_recap(text, date, date, text)` dideklarasikan `STABLE SECURITY DEFINER` tanpa `SET statement_timeout`, berbeda dari `public.hr_get_incentive_employee_recap__base` yang non-`STABLE` dan memiliki `SET statement_timeout TO '30s'`. Pada periode bulanan dengan banyak karyawan aktif, eksekusi `hris_incentive_calculate` melebihi timeout default API PostgREST (`57014`).
  - Membaca `/database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql` baris `750–1713`:
    - Baris `842` melakukan query langsung ke `x.excluded_components` pada `public.incentive_employee_exclusions`; jika migrasi `20261208` terlewat atau belum diterapkan penuh, query gagal dengan `42703` (`column x.excluded_components does not exist`).
    - Baris `1102` dan `1131` memakai pola regex `\bpasuruan\b` — dalam PostgreSQL POSIX regex, `\b` berarti ASCII backspace (`0x08`), bukan word boundary (harus `\y`), sehingga pencocokan kata `pasuruan` via teks gagal diam-diam.
    - Baris `1118–1120` membaca `sc.checkpoint_date`, `sc.status`, dan `sc.cancel_status` dari `public.sales_checkpoints`; perlu guard idempoten `ADD COLUMN IF NOT EXISTS` sebelum kompilasi/eksekusi fungsi.
    - Migrasi `20261210` tidak mendeklarasikan ulang wrapper `hr_get_incentive_employee_recap` dengan timeout lebih panjang (`60s`) maupun memanggil `GRANT EXECUTE` ulang.
- **Sub-Segmen 11B (Analisa Frontend Error Masking di `loadIncentiveEmployeeRecap` & `loadIncentiveAuditRecap`)**:
  - Membaca `/index.html` baris `22895–22915` (`rpcOptionalDirect`), `28444–28476` (`loadIncentiveEmployeeRecap`), dan `29504–29531` (`loadIncentiveAuditRecap`).
  - Ditemukan bahwa `rpcOptionalDirect` sebenarnya menyimpan error asli di `window.__RH_OPTIONAL_RPC_LAST_ERROR = { function, message, code }` lalu mengembalikan `null`, tetapi `loadIncentiveEmployeeRecap` (`28458`) langsung menimpa dengan pesan statis `"RPC hr_get_incentive_employee_recap belum tersedia atau gagal. Jalankan patch backend terlebih dahulu."` tanpa menampilkan penyebab sebenarnya (`57014`, `42703`, `42501`, `P0002`, dll.) dan tanpa fallback ke `hr_get_incentive_employee_recap__base`.
- **Sub-Segmen 11C (Analisa Popover Filter Header `#rhExcelFilterPop` & Tombol `Terapkan`)**:
  - Membaca `/index.html` baris `18117–18124`, `18281–18291`, `30660–30692`, dan `34730–34880`.
  - Teridentifikasi penyebab tombol `Terapkan` (`#rhXlApplyBtn`) tidak terlihat: `#rhXlApplyBtn` memakai kelas `rk-mini primary` yang mengacu pada `var(--rk-green)`, namun variabel CSS `--rk-green` dan `--rk-green-dark` hanya didefinisikan di dalam selektor `#rhDesk`, sedangkan `rhEnsureExcelFilterPopover()` menempelkan `#rhExcelFilterPop` langsung ke `document.body` (di luar `#rhDesk`). Akibatnya `background` dan `border-color` tidak terdefinisi (transparan/putih) dengan teks `#fff` di atas background putih popover.
- **Sub-Segmen 11D (Analisa Format Tanggal Global Menuju `dd-mm-yyyy`)**:
  - Membaca & melakukan `grep` di `/index.html` pada formatter pure helpers (`5882–5920`, `7275`, `7448`, `7715–7722`, `8182–8215`), mobile & inbox (`9717–9721`, `15320–15336`, `16540–16568`, `17003–17075`, `17355–17450`), desktop management/delegation/announcement/directory/mitra (`20189`, `20439–20443`, `20666`, `20686`, `20834`, `22997–23008`), monitoring/checkpoint/approval/kalender/timeoff/rekap (`23998–24004`, `24202`, `24857–24870`, `24977`, `25005`, `25036`, `25119–25122`, `25338–25339`, `25511–25535`, `25887`, `25917`, `26541–26613`, `26950–26989`), log & laporan & insentif/reimbursement/cetak (`27404`, `27420`, `27500–27515`, `27971`, `28039–28128`, `28477–28494`, `28661–28743`, `29211–29248`, `29356`, `29620`, `30194`, `31237`, `31265`).
  - Memastikan pengurutan tanggal pada tabel kustom (`attMonFilteredRows` baris `24868`, `summaryV10Filtered` baris `26957`, dan `rhParseExcelSortValue` baris `8200–8210`) tetap memakai nilai kronologis ISO/UTC meski teks tampilan diubah ke `dd-mm-yyyy`.
- **Sub-Segmen 11E (Audit Seluruh Tabel yang Memiliki Rentang Periode)**:
  - Membaca dan mendata 14 area tabel berperiode yang perlu menampilkan chip periode eksplisit `Periode: dd-mm-yyyy s.d. dd-mm-yyyy`:
    1. Dashboard `Kontrak Berakhir (60 Hari)` (`#rkDashKontrak`, rentang hari ini s.d. +60 hari).
    2. `Manajemen Data` (`#rkp-manage`, untuk tab berdata rentang seperti Presensi, Penyesuaian, Time Off, Reimbursement, Checkpoint).
    3. `Monitoring Absensi` (`#rkp-att`) dan modal detail metriknya (`#rkAttMetricDetails`).
    4. `Checkpoint >> Sales (MO)` (`#rkp-sales`).
    5. `Checkpoint >> Construction & Instalation (CI)` (`#rkp-construction`).
    6. `Kalender Kerja` (`#rkp-calendar`).
    7. `Rekap Time Off` (`#rkp-cuti`, periode tahunan `01-01-YYYY s.d. 31-12-YYYY`).
    8. `Laporan Absensi` (`#rkp-rekap`).
    9. `Log Aktivitas` (`#rkp-log`, sesuai rentang tanggal filter atau keterangan aktif).
    10. `Laporan HR Bulanan` (`#rkp-lap`, ringkasan periode bulan & keempat sub-tabel laporan).
    11. `Rekap Insentif` (`#rkp-incentive-employee`, di atas tabel pratinjau `#rkIncEmpPreview`).
    12. `Rekap Reimbursement` (`#rkp-reimbursementRecap`, pada toolbar & header kartu tabel).
    13. `Audit Insentif` (`#rkp-incentive-audit`, pada kedua kartu tabel: Rekonsiliasi per Karyawan dan Rincian Harian & Penyesuaian Komponen).
    14. `Jadwal Terkonfigurasi` (`#rkp-attset`) / `Daftar Delegasi Approval` (`#rkp-delegation`) memakai rentang berlaku per baris berformat `dd-mm-yyyy`.
- **Sub-Segmen 11F (Audit Elemen Panduan Berlebih untuk Clean UI & Pengujian Eksisting)**:
  - Membaca `/tests/pure-logic.test.mjs` baris `1–472` untuk memastikan perubahan tidak merusak kontrak pengujian yang ada.
  - Mengidentifikasi elemen panduan/note idle di `/index.html`: paragraf intro `.rk-mitra-subordinate-note` (`23666`), `#rkCalSyncNote` (`25901`, `25917`), `#rkSigNotice` (`27619`, `27665`), `#rkReimbursementLimitNote` (`27801`, `27821`), `#rkFormulaNote` (`27908`, `27950`), paragraf penjelasan `.rk-sig-intro p` di Pengecualian Insentif (`28325`), catatan default `#rkIncEmpNotice` (`28473`), teks tanda kurung pada header Komponen Audit (`29438`), serta `.rk-pin-intro` & `.rk-pin-help` di `renderChangePinPage` (`29887`, `29895`).

### Segmen 12 — Perbaikan Backend SQL RPC Rekap & Audit Insentif (Selesai)
- **Sub-Segmen 12A (Pembuatan Migrasi `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql`)**:
  - Menambahkan guard idempoten `ADD COLUMN IF NOT EXISTS excluded_components jsonb NOT NULL DEFAULT '["ALL"]'::jsonb` pada `public.incentive_employee_exclusions` beserta backfill array kosong/null.
  - Menambahkan guard idempoten kolom `checkpoint_type`, `status`, `cancel_status`, `checkpoint_date`, `checkpoint_at`, `created_at` pada `public.sales_checkpoints` dan backfill `checkpoint_date`.
- **Sub-Segmen 12B (Perbaikan `hris_incentive_calculate` & Wrapper RPC)**:
  - Mengganti pola regex `\bpasuruan\b` menjadi `\ypasuruan\y` agar word boundary POSIX PostgreSQL bekerja akurat untuk absensi maupun checkpoint PM Pasuruan.
  - Mendeklarasikan ulang `public.hr_get_incentive_employee_recap`, `public.hr_get_incentive_employee_recap__base`, dan `public.hris_incentive_calculate` **tanpa** atribut `STABLE` serta menetapkan `SET statement_timeout TO '60s'` untuk mencegah kegagalan timeout (`57014`) saat perhitungan lintas banyak karyawan.
- **Sub-Segmen 12C (Hak Akses & Penyegaran Schema Cache)**:
  - Menambahkan `GRANT EXECUTE` kepada `anon`, `authenticated`, dan `service_role`, mencatat `20261211_fix_incentive_recap_rpc_timeout_and_guards` di `public.hris_feature_migrations`, dan memicu `NOTIFY pgrst, 'reload schema';`.
- **Sub-Segmen 12D (Perbaikan Error Kolom "note" pada `hris_feature_migrations`)**:
  - Mendiagnosa dan mengatasi error `ERROR: 42703: column "note" of relation "hris_feature_migrations" does not exist`:
    - Pada tabel `public.hris_feature_migrations`, nama kolom catatan adalah `notes` (bukan `note`).
    - Memperbaiki pernyataan `INSERT` di `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql` agar menggunakan kolom `notes` serta dibungkus guard aman `to_regclass('public.hris_feature_migrations')` dan pengecekan nama kolom sebelum insert dilakukan.
    - Memastikan file migrasi `20261210` dan `20261211` bersih dari referensi `note` tunggal yang memicu error saat dijalankan di Supabase SQL Editor.

### Segmen 13 — Rekap Status Terakhir & Pekerjaan yang Belum Dilakukan (Pending Items)

#### A. Apa Saja yang SUDAH Selesai Dilakukan
1. **Perbaikan SQL Backend (`/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql`)**:
   - Guard idempoten kolom `excluded_components` pada tabel `incentive_employee_exclusions`.
   - Guard idempoten kolom `sales_checkpoints` (`checkpoint_date`, `status`, `cancel_status`, dll.).
   - Perbaikan POSIX regex PostgreSQL dari `\bpasuruan\b` (salah/backspace) menjadi `\ypasuruan\y` (word boundary valid) pada migrasi `20261210` dan `20261211`.
   - Penghapusan `STABLE` dan penetapan `SET statement_timeout TO '60s'` pada RPC `hr_get_incentive_employee_recap`, `hr_get_incentive_employee_recap__base`, dan `hris_incentive_calculate`.
   - Perbaikan error 42703 `column "note"` menjadi `notes` terguard di `hris_feature_migrations`.
   - `GRANT EXECUTE` dan `NOTIFY pgrst, 'reload schema';`.
2. **Audit & Analisa Kode Menyeluruh (Reading/Inspection Selesai)**:
   - Selesai membaca dan memetakan verbatim baris-baris kritis di `/index.html` (termasuk irisan `28425–28550` fungsi `loadIncentiveEmployeeRecap`, `incentiveRecapTable`, dan tombol aksi).
   - Memetakan 14 tabel yang memerlukan chip periode (`Periode: dd-mm-yyyy s.d. dd-mm-yyyy`).
   - Memetakan akar masalah tombol `Terapkan` pada filter popover (`#rhXlApplyBtn`) di CSS baris `18281`, `30690`, dan `34870`.
   - Memetakan titik-titik teks panduan berlebih (*helper/guide notes*) yang siap dibersihkan (Clean UI).
   - Memetakan batasan VM slice testing di `/tests/pure-logic.test.mjs` (baris `307–308`, `376`, `457`).

#### B. Daftar Pekerjaan Sisa Segmen 13B — Seluruhnya Diselesaikan di Segmen 14
- Seluruh backlog pada `/index.html`, `/tests/pure-logic.test.mjs`, dan eksekusi pengujian akhir kini telah **selesai dikerjakan dan terverifikasi** pada **Segmen 14** di bawah ini.

### Segmen 14 — Implementasi Frontend v14.21, Pengujian Unit & Verifikasi Akhir (Selesai)
- **Sub-Segmen 14A (Helper Tanggal Global `dd-mm-yyyy` & Ekspor Personal File)**:
  - Menambahkan helper murni global `rhFormatDateDmy`, `rhFormatDateTimeDmy`, `rhFormatPeriodRangeDmy`, dan `rhMonthBoundsDmy` di `/index.html` (`8270–8362`) beserta ekspor ke `window` agar dapat dipakai oleh modul maupun blok skrip klasik serta diuji terisolasi lewat `vm`.
  - Memperbarui `rhBuildPersonalFileExportRows` (`5350–5505`) dengan helper lokal `dateDmy` agar sel tanggal ekspor `.xlsx` Personal File (`Tanggal Lahir`, `Tanggal Bergabung`, `Tanggal Mutasi`, `Awal Kontrak`, `Akhir Kontrak`, `Tanggal Akhir Status Kerja`, riwayat keluarga/pendidikan/jabatan/kontrak) tampil sebagai `dd-mm-yyyy` sementara perhitungan `Masa Kerja` tetap memakai ISO `joinIso`.
- **Sub-Segmen 14B (Fallback RPC Insentif & Penampilan Error Backend Asli)**:
  - Menambahkan `rhFetchIncentiveEmployeeRecap(params)` (`23022–23040`) yang memanggil `hr_get_incentive_employee_recap`, fallback otomatis ke `hr_get_incentive_employee_recap__base` bila timeout/belum tersedia, serta meneruskan pesan `[code] message` dari `window.__RH_OPTIONAL_RPC_LAST_ERROR`.
  - Memperbarui `loadIncentiveEmployeeRecap` (`28575`) dan `loadIncentiveAuditRecap` (`29630`) agar memakai `rhFetchIncentiveEmployeeRecap` dan menampilkan pesan error asli apabila gagal.
- **Sub-Segmen 14C (Standardisasi Tanggal `dd-mm-yyyy` & Chip `Periode: dd-mm-yyyy s.d. dd-mm-yyyy` di 14 Tabel Berperiode)**:
  - Menstandarisasi tampilan tanggal/waktu (`dd-mm-yyyy` / `dd-mm-yyyy HH:MM`) pada layar mobile & approval inbox, monitoring absensi (beserta kunci sort ISO mentah di `summaryV10Filtered` dan `attMonFilteredRows`), checkpoint MO/CI, aturan absensi & jadwal berlaku, kalender kerja, rekap cuti/time off (`desktopCutiRequestedDate`, `desktopCutiStageTime`), manajemen data, log aktivitas, laporan HR bulanan (`paintLap` dengan rentang kalender `01` s.d. akhir bulan), rincian & cetak slip insentif (`incentiveEmployeeDetailTable`, `incentiveEmployeePrintPages`, `incentiveLedgerDate`, `printIncentiveReimbursement`), rekap reimbursement, profil saya, notifikasi approval desktop, serta log migrasi (`migAppendLog`, `migFormatTimestampWib`). Input `<input type="date">`, parameter RPC, nama file ekspor, dan sort key internal tetap memakai format ISO.
  - Menyematkan chip `.rk-table-card-head` / `.rk-period-chip` (`Periode: dd-mm-yyyy s.d. dd-mm-yyyy`) pada seluruh **14 tabel berperiode** termasuk yang rentangnya otomatis/read-only (Dashboard Kontrak Berakhir 60 Hari, Manajemen Data, Monitoring Absensi + modal detail metrik, Checkpoint Sales MO, Checkpoint CI, Kalender Kerja, Rekap Time Off, Laporan Absensi, Log Aktivitas, Laporan HR Bulanan, Rekap Insentif Karyawan, Rekap Reimbursement, dan kedua tabel Audit Insentif), diperbarui dinamis saat data dimuat ulang.
- **Sub-Segmen 14D (Perbaikan Kontras Tombol Filter `Terapkan` & Clean UI)**:
  - Menambahkan aturan CSS eksplisit pada `.rh-xl-pop .rk-mini.primary` dan `:hover` (`#007850 !important` / `#FFFFFF !important`, plus `.rk-mini.ghost` agar tombol tetap kontras meski popover `#rhExcelFilterPop` terpasang di `document.body` di luar `#rhDesk`).
  - Menerapkan pembersihan UI (Clean UI): menghapus teks panduan yang tidak perlu (`.rk-pin-intro`, `.rk-pin-help`, `.rk-mitra-subordinate-note`, teks intro Pengecualian Insentif, teks penjelasan tanda kurung Audit Komponen), menghapus `#rkCalSyncNote`, serta menghilangkan catatan idle pada `#rkSigNotice`, `#rkReimbursementLimitNote`, `#rkFormulaNote`, dan `#rkIncEmpNotice` (didukung aturan `.rk-incentive-note:empty { display: none; }`) sembari tetap mempertahankan pesan error/peringatan aktif.
- **Sub-Segmen 14E (Pengujian Unit & Verifikasi Akhir Aplikasi)**:
  - Memperbarui `/tests/pure-logic.test.mjs` untuk memverifikasi `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql` & `20261210` (guard kolom `notes` pada `hris_feature_migrations`, `\ypasuruan\y`, `excluded_components`, `sales_checkpoints`, `statement_timeout TO '60s'`, `GRANT EXECUTE`, `NOTIFY pgrst`), helper murni `rhFormatDateDmy`/`rhFormatDateTimeDmy`/`rhFormatPeriodRangeDmy`/`rhMonthBoundsDmy`, format `dd-mm-yyyy` pada `rhBuildPersonalFileExportRows`, fallback RPC `rhFetchIncentiveEmployeeRecap`, seluruh chip `.rk-period-chip`, CSS kontras tombol `Terapkan`, dan penghapusan DOM panduan Clean UI.
  - Hasil eksekusi verifikasi:
    - `node --check sw.js` & `node --check server.js`: Lolos tanpa error sintaks.
    - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **16/16 Passed (0 Failed)** (termasuk parsing `vm.Script` untuk seluruh `<script>` inline di `/index.html`).
    - `compile_applet`: Build berhasil (`Build succeeded - the applet is compiled`).
    - `lint_applet`: Linting berhasil (`node --check server.js`).
    - Verifikasi HTTP lokal (`GET http://127.0.0.1:3000/`): **200 OK**.

### Segmen 15 — Penguncian Field `Start dari` pada Checkpoint 2, 3, dan Seterusnya (Selesai)
- **Sub-Segmen 15A (Analisa Alur Frontend & Backend Checkpoint)**:
  - Membaca `/index.html` (`2944–2958`, `3640–3717`, `7740–8075`, `14141–14690`) dan `/database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql` (`72–250`).
  - Ditemukan dua penyebab utama:
    1. Fungsi `rhResolveNextCheckpointStartFrom` sebelumnya mengembalikan `latest.companyFirm || latest.arrivedCoord || ''`, sehingga pada Checkpoint MO yang mengisi kolom *Firma*, nilai `Start dari` pada CP 2+ terisi nama firma, bukan koordinat tiba checkpoint sebelumnya.
    2. Input `#cpStartFrom` tidak pernah dikunci (`readOnly`) saat berada pada CP 2, CP 3, dst., dan pengisian otomatis masih dilewati jika `dataset.userEdited === '1'`.
- **Sub-Segmen 15B (Perbaikan Frontend `/index.html` & Clean UI)**:
  - Memperbarui `rhResolveNextCheckpointStartFrom(rows, dateIso, checkpointType, employeeId)` agar selalu mengembalikan koordinat tiba checkpoint aktif terakhir hari yang sama (`latest.arrivedCoord` atau fallback `rhFormatCoordPair(latest.latitude, latest.longitude)`) dan mengabaikan `companyFirm`.
  - Memperbarui `applyCheckpointAutoStartFrom`, `bindCheckpointStartTracking`, `rhEnsureCheckpointDayFresh`, `cancelCheckpointRequest` (lokal), dan `submitCheckpoint` agar pada CP 2, CP 3, dst. field `#cpStartFrom` otomatis terisi koordinat checkpoint sebelumnya, terkunci `readOnly` dengan gaya visual `.cp-input-locked` yang bersih tanpa teks panduan tambahan, langsung terbuka kembali hanya apabila seluruh checkpoint aktif hari ini dibatalkan / berganti hari, serta menyinkronkan antrean checkpoint offline secara kronologis (`checkpoint_at` menaik).
- **Sub-Segmen 15C (Penegakan Backend SQL & Verifikasi Akhir)**:
  - Memperbarui `public.rh_submit_checkpoint` di `/database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql` dan menyinkronkannya ke `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql`: setelah mengunci transaksi per karyawan/jenis/hari, backend memeriksa checkpoint aktif sebelumnya (`v_prev_coord`) dan menimpa `v_start` menjadi koordinat tersebut untuk CP 2, CP 3, dst.
  - Menambahkan unit test baru pada `/tests/pure-logic.test.mjs` untuk skenario CP1 kosong/bisa diedit, CP2+ mengabaikan `company_firm` dan mengunci koordinat sebelumnya (termasuk saat CP2 dibatalkan kembali ke koordinat CP1), serta validasi SQL `v_prev_coord`.
  - Hasil Verifikasi:
    - `node --check sw.js` & `node --check server.js`: Lolos tanpa error sintaks.
    - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **17/17 Passed (0 Failed)**.
    - `compile_applet` & `lint_applet`: Lolos bersih.
    - Verifikasi HTTP `GET http://127.0.0.1:3000/`: **200 OK**.

### Segmen 16 — Perbaikan Error SQL `[42804]`, Field Read-Only `Rentang Tanggal` Periode, & Optimasi Backend/Frontend (Selesai)
- **Plan Segmen 16**:
  1. Audit penyebab error `[42804] UNION types text and bigint cannot be matched` pada RPC `hr_get_incentive_employee_recap` (`hris_incentive_calculate`) serta verifikasi kesesuaian tipe kolom dengan skema `/database/Schema/database/schema.sql`.
  2. Optimasi query `hris_incentive_calculate` dan penambahan indeks komposit pada `20261211_fix_incentive_recap_rpc_timeout_and_guards.sql` serta sinkronisasi ke `20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql`.
  3. Tambahkan field read-only `Rentang Tanggal` (format `dd-mm-yyyy s.d. dd-mm-yyyy`) langsung pada toolbar filter **Rekap Insentif**, **Audit Insentif**, dan **Rekap Reimbursement**.
  4. Optimasi frontend (`rhFetchIncentiveEmployeeRecap`, deduplikasi in-flight, slicing cache karyawan tunggal dari hasil `ALL`, short-circuit error SQL deterministik, race guard `_reqSeq`, debounce pencarian, dan invalidasi cache saat mutasi).
  5. Perbarui unit test `/tests/pure-logic.test.mjs` dan jalankan verifikasi akhir lengkap.
- **Sub-Segmen 16A (Reading & Analisa Penyebab `[42804]` serta Skema Tabel)**:
  - Meneliti fungsi `public.hris_incentive_calculate` di `20261210` & `20261211` beserta struktur tabel `public.absensi`, `public.pengajuan_cuti`, dan `public.hr_reimbursement_requests` pada `/database/Schema/database/schema.sql`.
  - Akar masalah `[42804]`: pada CTE `daily1`, `SELECT d.*, ... AS area_count` menempatkan kolom `area_count` (`bigint`) di posisi ke-26 sedangkan `attendance_marker` (`text`) di posisi ke-19. Sebaliknya CTE `sick_outside_days` menempatkan `area_count` (`1::bigint`) di posisi ke-19 dan `attendance_marker` (`NULL::text`) di posisi ke-20, sehingga `UNION ALL` di `daily_seed` gagal dengan `UNION types text and bigint cannot be matched`.
  - Selain itu, fungsi melakukan 5× subquery ke `public.pengajuan_cuti` per karyawan/hari dan evaluasi berulang `regexp_replace` / normalisasi area pada `daily0`.
- **Sub-Segmen 16B (Perbaikan & Optimasi SQL `20261210` + `20261211`)**:
  - Mengubah `daily_seed` pada `/database/migrations/20261210_checkpoint_mo_ci_audit_sync_and_area_rules.sql` dan `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql` agar kedua cabang `UNION ALL` (`daily1` dan `sick_outside_days`) memilih **28 kolom secara eksplisit lengkap dengan type cast** (`::text`, `::date`, `::time`, `::boolean`, `::bigint`, `::integer`) sehingga posisi dan tipe identik 100%. Memastikan juga cast eksplisit pada `pm_pasuruan_daily`.
  - Mengoptimasi `hris_incentive_calculate`: menambahkan CTE `approved_period_leave` (single materialized scan `public.pengajuan_cuti` untuk rentang periode), pra-komputasi `raw_rhatt_tag` dan `norm_area` di `raw_events`, serta menghilangkan duplikasi evaluasi kondisi di `period_day_flags`.
  - Menambahkan 4 indeks komposit idempoten (`CREATE INDEX IF NOT EXISTS`) pada `20261211`: `idx_absensi_emp_tgl`, `idx_sales_cp_date_emp`, `idx_pengajuan_cuti_approved_dates`, dan `idx_reim_req_period_emp`.
- **Sub-Segmen 16C (Field Read-Only `Rentang Tanggal` pada 3 Halaman Berperiode)**:
  - Menambahkan gaya `.rk-in.rk-period-readonly` dan tata letak grid responsif untuk `.rk-incentive-period-grid`, `.rk-audit-toolbar-grid`, dan `.rk-reim-recap-filters` pada `/index.html`.
  - Menambahkan helper `rhPeriodRangeText(periodValue)` dan menyematkan kontrol input read-only (`readonly aria-readonly="true" tabindex="-1"`) berlabel **Rentang Tanggal** (langsung setelah Bulan & Tahun, menampilkan e.g. `06-12-2025 s.d. 05-01-2026`) pada:
    1. **Rekap Insentif** (`#rkIncEmpPeriodRange`, tersinkron otomatis via `updateSelectedPayrollPeriod` & `loadIncentiveEmployeeRecap`).
    2. **Audit Insentif** (`#rkIncAuditPeriodRange`, tersinkron otomatis via `syncPeriodAndLoad` & `loadIncentiveAuditRecap`).
    3. **Rekap Reimbursement** (`#rkReimRecapPeriodRange`, tersinkron otomatis via `syncPeriod` & `loadReimbursementRecap`).
- **Sub-Segmen 16D (Optimasi Frontend Caching, Deduplikasi, & Race Guards)**:
  - Memperbarui `rhFetchIncentiveEmployeeRecap(params, opts)`: menambahkan cache penuh periode (`window.__RH_INC_ALL_RECAP_CACHE`, TTL 90s) agar pemilihan 1 karyawan lewat `rhSliceAllEmployeeRecapPack` atau perpindahan antara Rekap Insentif <-> Audit Insentif bersifat instan (`0 ms`), deduplikasi request in-flight (`window.__RH_INC_INFLIGHT`), opsi `{ force: true }` pada tombol **Muat Ulang**, dan `rhIsRetryableIncentiveRpcError` agar error SQL deterministik (`42804`, `42703`, `42501`, dll.) langsung dilempar tanpa panggilan ulang sia-sia ke `__base`.
  - Menambahkan `rhInvalidateIncentiveRecapCache()` dan menghubungkannya ke seluruh aksi mutasi (`saveReimbursementLimits`, `saveIncentiveFormula`, `setIncentiveEmployeeExclusion`, `saveIncentiveUnderpayment`, approval/pembatalan reimbursement desktop & mobile).
  - Menambahkan counter monotonic `_reqSeq` pada `loadIncentiveEmployeeRecap`, `loadIncentiveAuditRecap`, dan `loadReimbursementRecap`, reuse cache period-status pada `reimRecapUI`, debounce pencarian `120 ms` di `#rkReimRecapSearch`, event delegation tunggal tanpa menumpuk `body.onclick`, serta sinkronisasi nilai `#rkIncAuditSearch` setiap `paintIncentiveAuditPage()`.
- **Sub-Segmen 16E (Pengujian & Verifikasi Akhir Segmen 16)**:
  - Memperbarui `/tests/pure-logic.test.mjs` untuk memverifikasi keselarasan tipe 28 kolom `daily_seed` (mencegah kembalinya `[42804]`), CTE `approved_period_leave`, 4 indeks komposit DB, field read-only `Rentang Tanggal`, dan seluruh helper/guard optimasi frontend.
  - Hasil Verifikasi:
    - `node --check sw.js` & `node --check server.js`: Lolos tanpa error sintaks.
    - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **18/18 Passed (0 Failed)**.
    - `compile_applet` & `lint_applet`: Lolos bersih.
    - Verifikasi HTTP `GET http://127.0.0.1:3000/`: **200 OK**.

### Segmen 17 — Penyederhanaan Label `Overbudget` pada Cetak PDF Slip Insentif Per Orang (Selesai)
- **Plan Segmen 17**:
  1. Menelusuri penggunaan teks `- Overbudget (bagian Entertain/Transport · non-payable)` pada `/index.html` di fungsi cetak PDF slip insentif per orang (`incentiveEmployeePrintPages`).
  2. Menggantinya menjadi `- Overbudget` agar ringkas, konsisten dengan sub-baris `- Entertain` dan `- Transport`, serta tidak terpotong di sel tabel PDF.
  3. Memperbarui `/tests/pure-logic.test.mjs` dan memverifikasi build/lint/unit test.
- **Sub-Segmen 17A (Reading & Analisa)**:
  - Memeriksa `/index.html` (`28392–28396`): sub-baris Reimbursement pada `incentiveEmployeePrintPages` terdiri dari `- Entertain`, `- Transport`, dan `- Overbudget (bagian Entertain/Transport · non-payable)`.
- **Sub-Segmen 17B (Implementasi & Verifikasi)**:
  - Mengubah label pada `/index.html:28395` menjadi `rowHtml('- Overbudget', ...)`.
  - Menambahkan verifikasi pada `/tests/pure-logic.test.mjs` dan menjalankan `node --check`, `node --test`, `compile_applet`, dan `lint_applet`.

### Segmen 18 — Audit & Perbaikan Alur Colab / Apps Script di Menu `Migrasi DB` (Selesai)
- **Plan Segmen 18**:
  1. Meneliti penyebab pengguna dimintai token `REHOLZ_VAULT_V1:...` (input tersembunyi `··········`) dan mengalami `JSONDecodeError` saat menjalankan Google Colab dari menu **Migrasi DB**.
  2. Mengaudit seluruh ekspor lain di **Migrasi DB** (`Unduh Colab Terenkripsi (.ipynb)`, `Buka Google Colab`, `Unduh Apps Script 00:00 WIB (.gs)`, serta endpoint/sinkronisasi `server.js`) untuk memastikan tidak ada masalah serupa.
  3. Memperbaiki tampilan & alur UI **Migrasi DB** (`Unduh Colab (.ipynb · Cukup Password)` sebagai aksi utama tanpa token, modal salin token eksplisit untuk `Buka Colab GitHub (Pakai Token)`, fallback `execCommand('copy')` untuk lingkungan iframe, dan enkripsi form terkini).
  4. Memperbaiki Sel 2–5 pada `/colab/ReHolz_Full_Supabase_Migration.ipynb` dan generator `rhBuildColabMigrationNotebook`, serta memperbarui daftar tabel/pesan Apps Script pada `rhBuildAppsScriptBackupCode` dan `/server.js`.
  5. Menambahkan unit test lengkap di `/tests/pure-logic.test.mjs` serta memverifikasi dengan `node --check`, `node --test`, `compile_applet`, dan `lint_applet`.
- **Sub-Segmen 18A (Reading & Analisa Penyebab Error Colab & Audit Seluruh Alur Migrasi DB)**:
  - Menelusuri `/index.html` (`8806–9485`, `31515–32146`), `/colab/ReHolz_Full_Supabase_Migration.ipynb`, `/server.js`, serta `/database/Schema/database/schema.sql`.
  - **Temuan akar masalah**:
    1. Tombol utama sebelumnya (`Buka Google Colab (Siap Pakai)`) adalah tautan langsung ke notebook statis GitHub (`EMBEDDED_VAULT_TOKEN = ""`). Karena kosong, Sel 2 Colab menanyakan `getpass.getpass("Tempel Token Konfigurasi (REHOLZ_VAULT_V1:...): ")` yang menyembunyikan karakter (`··········`) sehingga pengguna mengira itu kolom password, lalu `json.loads(token)` meledak dengan `JSONDecodeError: Extra data: line 1 column 2 (char 1)`. Selain itu, `migCopyTextSafe` sebelumnya hanya mengandalkan `navigator.clipboard.writeText` async tanpa fallback saat diblokir iframe dan tidak menampilkan token bila diperlukan.
    2. Sebaliknya, `Unduh Colab Terenkripsi (.ipynb)` dan `Unduh Apps Script 00:00 WIB (.gs)` sudah menanam konfigurasi terenkripsi langsung (`EMBEDDED_VAULT_TOKEN` dan `ENCRYPTED_CONFIG_JSON`) sehingga hanya membutuhkan **password** (tanpa token `REHOLZ_VAULT_V1:...`).
    3. Audit tambahan menemukan: (a) `openColabBtn` sebelumnya membaca `migReadVault()` lama bukannya payload form terbaru; (b) Sel 3–5 Colab belum memberi guard jika `SRC_POOLER_URI`, `TGT_SUPABASE_URL`/`TGT_POOLER_URI`, atau `SUPABASE_ACCESS_TOKEN` (PAT opsional) kosong; (c) `DELTA_TABLES` pada `rhBuildAppsScriptBackupCode` masih menyebut nama lama `reimbursement_requests`/`activity_logs`/`notifikasi` padahal skema nyata memakai `hr_reimbursement_requests`, `activity_log`, dan `hris_approval_digest_logs`.
- **Sub-Segmen 18B (Implementasi UI Migrasi DB, Notebook Colab, Apps Script, & Server)**:
  - **UI & Clipboard (`/index.html`)**:
    - Menambahkan fallback `document.execCommand('copy')` pada `migCopyTextSafe`.
    - Menjadikan **`Unduh Colab (.ipynb · Cukup Password)`** (`#rkMigDownloadColabBtn`) sebagai tombol utama agar di Colab cukup memasukkan password (tanpa token).
    - Mengubah **`Buka Colab GitHub (Pakai Token)`** (`#rkMigOpenColabBtn`) agar membuka vault/password bila perlu, mengenkripsi state form terbaru, menyalin token, dan menampilkan modal kompak `openColabTokenModal` berisi textarea token `REHOLZ_VAULT_V1:...`, tombol `Salin Token`, dan tautan `Buka Google Colab ↗`.
    - Menambahkan dukungan tombol `Enter` pada modal password vault.
  - **Colab Notebook (`rhBuildColabMigrationNotebook` & `/colab/ReHolz_Full_Supabase_Migration.ipynb`)**:
    - Sel 2: mendeteksi `EMBEDDED_VAULT_TOKEN` terlebih dahulu dengan pesan jelas (langsung meminta password); untuk mode token manual menggunakan `input(...)` terlihat (bukan `getpass`), membersihkan spasi/tanda kutip, memvalidasi struktur `salt`/`iv`/`ciphertext`, dan memberi `RuntimeError` informatif alih-alih `JSONDecodeError`.
    - Sel 3–5: menambah guard `SRC_POOLER_URI` / `TGT_POOLER_URI`, membuat Sel 4 tetap mem-backup Storage ke Google Drive meski Target belum diisi, dan melewatkan Edge Functions di Sel 5 secara aman jika PAT kosong.
  - **Apps Script (`.gs`) & `/server.js`**:
    - Memperbarui `DELTA_TABLES` dan `MASTER_TABLES` pada `rhBuildAppsScriptBackupCode` sesuai skema aktual (`hr_reimbursement_requests`, `activity_log`, `hris_approval_digest_logs`, dll.) serta memperjelas pesan error kunci `.gs` (`unlockBackupConfig` / `REHOLZ_CONFIG_PASSWORD`), serta melengkapi `priorityOrder` di `/server.js`.
- **Sub-Segmen 18C (Pengujian & Verifikasi Akhir Segmen 18)**:
  - Menambahkan test enkripsi/dekripsi round-trip vault Colab & Apps Script, kesetaraan notebook statis vs generator, guard Sel 2–5, daftar tabel `.gs`, serta kontrol UI modal token di `/tests/pure-logic.test.mjs`.

### Segmen 19 — Perbaikan Slip PDF Insentif, Stabilitas Colab & Mirror-Sync Target Terisi, Bucket & Optimasi Time Off, serta Clean UI (Selesai)
- **Plan Segmen 19 (Approved)**:
  1. **Slip PDF Insentif Per Orang — Satuan & Qty Piket & Ekstra Transport**: Pastikan `- Uang piket` dan `- Subsidi ekstra transport` selalu menampilkan satuan (`Rupiah / hari`) dan kuantitas (`Jml hari atau jam`) whenever total/layak > 0, termasuk derivasi fallback bila salah satu field kosong serta daftar tanggal Ekstra Transport.
  2. **Slip PDF Insentif Per Orang — Kunci Tinggi Baris, Auto-Fit `Keterangan` (Prioritas Font Standar), & Format Tanggal `"2-Dec"`**: Kunci `.rk-incentive-exact-table` body row pada `9.13pt`, tambahkan formatter `rhFormatSlipShortDate` (`D-MMM` mis. `2-Dec`), dan buat pengukuran Canvas dinamis (`incentiveFitKeteranganTag`) yang memprioritaskan font standar `7.186pt` bila muat lalu mengecilkan / multi-line wrap ultra-kompak di dalam `9.13pt` bila banyak tanggal.
  3. **Kompatibilitas & Perbaikan Error Google Colab (Format Tetap Utuh)**: Perbaiki instalasi PostgreSQL client (APT signed keyring modern + auto-detect versi mayor server PG 15/16/17/18 menggantikan `apt-key` yang gagal di Ubuntu 24.04), hindari error `pg_restore` 757 pada skema sistem Supabase dengan dump/restore bersih `--schema=public` + pre-install ekstensi, serta deteksi bucket Storage & daftar Edge Function secara dinamis tanpa mengubah format 5 sel & `REHOLZ_VAULT_V1:`.
  4. **Restore & Mirror-Sync ke Target Supabase yang Sudah Terisi**: Dukung restore dan sinkronisasi ke Target yang sudah berisi tabel/baris/file baik di Google Colab maupun di backend `/server.js` + UI `Migrasi DB`: hapus baris/file Target yang berbeda/usang (berurutan aman anak -> induk sesuai FK) dan lengkapi baris/file yang kurang dari Source (induk -> anak).
  5. **Bucket `timeoff-attachments` & Optimasi Time Off**: Buat bucket Storage privat `timeoff-attachments`, tambah endpoint upload & signed URL di Edge Function `api`, kompresi gambar + lazy loading lampiran di frontend, hapus pengiriman blob Base64 dari query daftar riwayat (`hr_get_leave_list_v2`, `get_riwayat_cuti`, `get_pending_approvals`, `cuti_to_json`, `rh_admin_get_timeoff_range`), tambahkan `hr_get_timeoff_attachment`, dan optimalkan filter tanggal + indeks `pengajuan_cuti`.
  6. **Clean UI, Pencatatan Progres, & Verifikasi**: Hapus panduan/catatan UI yang tidak perlu, catat seluruh progres di `PROGRESS_ANALYSIS.md`, perbarui `/tests/pure-logic.test.mjs`, dan verifikasi `node --check`, `node --test`, `compile_applet`, dan `lint_applet`.
- **Sub-Segmen 19A (Reading & Analisa Mendalam Seluruh 6 Poin)**:
  - **1. Slip PDF Insentif (`/index.html` ~`6795–6950`, ~`28340–28430`, ~`29118`, ~`29385`)**:
    - `incentiveEmployeePrintPages` pada baris `- Subsidi ekstra transport` mengosongkan (`''`) kolom `Rupiah / hari` dan `Jml hari atau jam`. Tarif tersedia di `cfg.extra_transport_pm_pasuruan` / `cfg.extras.extra_transport`, dan jumlah hari/tanggal berasal dari `row.extra_transport_days`, `row.extra_transport_dates`, atau `details` (`extra_transport_eligible` / `pasuruan_visit`).
    - Pada `- Uang piket`, bila `picket_amount > 0` namun `picket_hours` belum terisi (atau `piket_hourly_rate` bernilai 0), perlu derivasi konsisten agar satuan & jam piket tetap tampil.
    - `dateParts(iso)` sebelumnya memakai `rhFormatDateDmy` (`02-12-2025`, panjang 10 karakter) sementara format cetak yang diminta khusus kolom `Keterangan` slip adalah `"2-Dec"` (lebih hemat ruang sekaligus sesuai permintaan, tanpa mengubah `rhFormatDateDmy` di modul lain).
    - `.rk-incentive-exact-table tbody td` sudah mengunci tinggi `9.13pt`, `font-size: 7.186pt`, `overflow: hidden`. Tanpa auto-fit, deretan tanggal panjang terpotong; dibutuhkan utilitas berbasis Canvas `measureText` yang menguji muat di `7.186pt` dahulu lalu mengecilkan font / wrap 2–3 baris di dalam `9.13pt`.
  - **2. Google Colab (`/public/assets/aistudio/ReHolz_Full_Supabase_Migration_5e070249.ipynb`, `/colab/ReHolz_Full_Supabase_Migration.ipynb`, `/index.html` `9310–9515`)**:
    - Sel 1 Colab Ubuntu 24.04 memasang `postgresql-client-16`, sedangkan Supabase berjalan di PG 17; snippet `apt-key add -` di Sel 3 memicu `Process is terminated.` pada bash `set -e`.
    - Sel 5 mengeksekusi `pg_restore` atas `full_db.dump` tanpa menyaring skema sistem (`auth`, `storage`, `realtime`, `vault`, `pgbouncer`, `extensions`, `cron`) sehingga menghasilkan 757 error kepemilikan/duplicate PK dan `CalledProcessError` sebelum Edge Functions sempat di-deploy.
    - Bucket Storage & Edge Functions sebelumnya hardcoded dan belum menyertakan bucket `timeoff-attachments`.
  - **3. Sync Target Terisi (`/server.js` `380–700` & `/index.html` `31550–32250`)**:
    - `syncSupabaseDataAndStorage` hanya melakukan `merge-duplicates` upsert setelah `allowNonEmptyTarget`, belum menghitung diff Primary Key untuk menghapus baris Target yang tidak ada di Source (anak -> induk) maupun menghapus file Storage usang di Target.
  - **4. Penyebab Lambatnya Time Off (`/database/Schema/storage/buckets.json`, `/database/Schema/database/schema.sql`, `/database/migrations/20261205...sql`, `/database/Schema/edge_functions/functions/api/index.ts`, `/index.html`)**:
    - Terkonfirmasi Time Off **tidak memiliki bucket Storage**. `submitCuti` & `submitDesktopTimeOffRequest` menyimpan seluruh lampiran gambar/PDF sebagai Base64 `data:...` ke kolom `pengajuan_cuti.dokumen_path`.
    - `hr_get_leave_list_v2`, `get_riwayat_cuti`, `get_pending_approvals`, `cuti_to_json`, dan `rh_admin_get_timeoff_range` mengembalikan seluruh blob Base64 tersebut pada query daftar, memicu TOAST decompression besar di PostgreSQL dan payload jaringan MB-an, diperparah filter `EXTRACT(YEAR FROM ...)` dan join `UPPER(BTRIM(...))` yang memblokir indeks serta double-fetch di halaman desktop.
  - **Sub-Segmen 19B (Implementasi Slip PDF Insentif Per Orang — `/index.html`)**:
  - Memperbarui `rhComputeIncentiveRowTotals` (`~6884–6960`) untuk menghitung `picketRate`, `extraTransportDays`, dan `extraTransportRate` secara deterministik dengan derivasi dua arah (`picket_amount` <-> `picket_hours`, serta `extra_transport_days` dari `row.extra_transport_days`, `row.extra_transport_dates`, detail kunjungan Pasuruan, atau tarif konfigurasi `cfg.extra_transport_pm_pasuruan` / `cfg.extras.extra_transport`) agar kolom satuan (`Rupiah / hari`) dan kuantitas (`Jml hari atau jam`) selalu tampil saat `- Uang piket` atau `- Subsidi ekstra transport` bernilai > 0.
  - Menambahkan `rhFormatSlipShortDate` (`~8375`, diekspor sebagai `window.rhFormatSlipShortDate`) yang memformat tanggal menjadi `"2-Dec"` (`D-MMM` berbahasa Inggris) khusus untuk kolom `Keterangan` pada cetak PDF slip insentif tanpa mengubah `rhFormatDateDmy` (`dd-mm-yyyy`) di tempat lain.
  - Menambahkan `rhMeasureSlipTextPt`, `rhSlipWrappedLinesCount`, `incentiveFitSlipNoteLayout` (diekspor `window.rhFitSlipNoteLayout`), dan `incentiveFitKeteranganTag` (`~28298+`) dengan pengukuran lebar teks Canvas + fallback Node: tetap memprioritaskan font standar `7.186pt` (`nowrap`, tinggi `9.13pt`) selama masih muat, lalu mengecilkan 1 baris (`7.05pt..5.0pt`), 2 baris (`4.35pt..3.55pt`), atau 3–4 baris (`2.95pt..2.05pt`) di dalam tinggi baris yang terkunci `9.13pt`.
  - Memperbarui `.rk-incentive-exact-table td` dan `.rk-ket-fit` CSS agar tinggi baris terkunci `9.13pt` tanpa pernah meluap.
- **Sub-Segmen 19C (Implementasi Perbaikan Colab, Mirror-Sync Target Terisi, & Sinkronisasi Notebook)**:
  - **Google Colab (`/index.html` `rhBuildColabMigrationNotebook` & `/colab/ReHolz_Full_Supabase_Migration.ipynb`)**:
    - Sel 1 mengganti metode `apt-key` lama dengan signed APT keyring modern PostgreSQL (`/usr/share/keyrings/postgresql-archive-keyring.gpg`) yang kompatibel dengan Ubuntu 24.04 tanpa `Process is terminated.`.
    - Sel 3 & Sel 5 menambahkan `resolve_pg_bin()` yang mendeteksi `SHOW server_version_num` pada Source/Target untuk memilih/memasang `postgresql-client` mayor yang sesuai (15/16/17/18) serta memakai `--schema=public --no-owner --no-privileges --disable-triggers` sehingga bebas dari ~757 error skema sistem Supabase saat restore.
    - Sel 4 mendeteksi semua bucket Storage secara dinamis (`GET /storage/v1/bucket` + default termasuk `timeoff-attachments`), menyinkronkan konfigurasi bucket ke Target, mengunggah file Source, dan menghapus objek Target yang usang/tidak ada di Source (mirror-sync).
    - Sel 5 membersihkan objek user pada skema `public` Target secara aman (melindungi objek milik ekstensi via `pg_depend.deptype = 'e'`) agar restore ke **Target Supabase yang sudah terisi** berjalan mulus, diikuti grant, publikasi `supabase_realtime`, `ANALYZE`, `NOTIFY pgrst`, dan deploy Edge Functions dinamis dengan flag `verify_jwt` yang akurat, sambil tetap mempertahankan format 5 sel & token `REHOLZ_VAULT_V1:`.
  - **Mirror-Sync Backend & UI (`/server.js` & `/index.html`)**:
    - Menambahkan parser skema OpenAPI (`extractOpenApiSchemaMeta`), pengurutan topologi FK (`sortTablesByFkOrder`), diff Primary Key (`buildRowPkKey`), dan perbandingan tanda tangan baris (`stableRowSignature`) pada `/server.js` sehingga `syncSupabaseDataAndStorage` menghapus baris usang pada Target secara **anak -> induk**, lalu melengkapi/memperbaiki baris kurang/berbeda secara **induk -> anak**, sekaligus menyinkronkan file & menghapus objek Storage usang di Target.
    - Memperbarui UI `Migrasi DB` (`/index.html`) dengan badge status Target terisi siap mirror-sync dan tombol langsung **`Sinkronkan ke Target`** (`#rkMigSyncNowBtn`) beserta dialog konfirmasi sebelum menimpa Target terisi.
    - Menyinkronkan `/colab/ReHolz_Full_Supabase_Migration.ipynb` 100% identik dengan output `rhBuildColabMigrationNotebook({})`.
- **Sub-Segmen 19D (Implementasi Bucket `timeoff-attachments` & Optimasi Performa Time Off)**:
  - **Migrasi SQL (`/database/migrations/20261212_timeoff_bucket_and_performance.sql`)**:
    - Membuat bucket Storage privat `timeoff-attachments` (limit 8 MB, JPG/PNG/WEBP/PDF) tanpa kebijakan akses publik serta tabel audit upload `public.hr_timeoff_attachment_uploads` (RLS aktif).
    - Menambahkan RPC otorisasi (`authorize_timeoff_attachment_upload`, `confirm_timeoff_attachment_upload`, `authorize_timeoff_attachment_access`, dan helper `rh_can_view_timeoff_row` termasuk dukungan delegasi atasan/Superadmin aktif) serta `hr_get_timeoff_attachment(p_token, p_id)` untuk lazy-load per baris.
    - Menambahkan `rh_timeoff_list_doc_ref` dan memperbarui `cuti_to_json`, `hr_get_leave_list_v2`, dan `rh_admin_get_timeoff_range` agar tidak lagi membaca/mengirim blob Base64 `data:...` pada query daftar (diganti penanda ringan `'__INLINE__'` + boolean `hasAttachment`), serta mengganti filter `EXTRACT(YEAR FROM ...)` di `hr_get_leave_list_v2` menjadi filter rentang tanggal SARGable + 3 indeks baru pada `public.pengajuan_cuti` (`idx_pengajuan_cuti_dates_ts`, `idx_pengajuan_cuti_emp_ts`, `idx_pengajuan_cuti_upper_emp_ts`).
    - Memperbarui `submit_cuti` untuk menautkan `request_id` ke `hr_timeoff_attachment_uploads`.
  - **Edge Function (`/database/Schema/edge_functions/functions/api/index.ts` & `/database/Schema/logs/supabase_cli_workspace/supabase/functions/api/index.ts`)**:
    - Menambahkan action terotorisasi `uploadTimeOffAttachment` dan `getTimeOffAttachmentSignedUrl`.
  - **Frontend (`/index.html`)**:
    - Menambahkan helper kompresi gambar (`rhCompressTimeOffImageDataUrl`, max 1600px JPEG 0.82) dan upload ke bucket privat (`rhPrepareAndUploadTimeOffAttachment`) dengan fallback aman jika Edge Function belum di-deploy, menghubungkannya ke `submitCuti` (mobile) & `submitDesktopTimeOffRequest` (desktop).
    - Memperbarui `resolveEvidenceDisplayUrl`, `rhResolveTimeOffAttachmentSource`, `paintMobileTimeOffAttachment`, dan `renderDesktopCutiAttachment` untuk signed URL cache `timeoff-attachments/...` dan lazy-fetch `hrGetTimeOffAttachment` bagi lampiran `'__INLINE__'` legacy, serta deduplikasi in-flight & `_reqSeq` pada `loadCutiData`.
- **Sub-Segmen 19E (Clean UI & Verifikasi Akhir)**:
  - **Clean UI (`/index.html`)**: Merampingkan teks banner panduan di halaman & modal `Migrasi DB` serta memastikan tampilan tetap bersih tanpa panduan yang tidak diperlukan.
  - **Unit Tests & Build Verification**:
    - Menambahkan 3 suite test baru di `/tests/pure-logic.test.mjs` mencakup Slip PDF Insentif (`picketRate`, `extraTransportRate/Days`, `rhFormatSlipShortDate`, `rhFitSlipNoteLayout`, kunci `9.13pt`), kompatibilitas Colab & mirror-sync Target terisi, serta bucket privat `timeoff-attachments` & optimasi query Time Off.
    - `node --check sw.js && node --check server.js` lolos tanpa error.
    - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **22/22 PASS**.
    - Dilanjutkan verifikasi akhir `compile_applet` dan `lint_applet`.

### Segmen 20 — Migrasi Foto Profil & Dokumen PDF Karyawan ke Bucket Storage Privat + Optimasi Beban Awal HTML (Selesai)
- **Plan Segmen 20**:
  1. **Bucket Privat Foto Profil (`profile-photos`)**: Memindahkan penyimpanan foto profil/referensi Face ID karyawan (`public.karyawan.face_photo`) ke bucket privat `profile-photos` (limit 5 MB, JPG/PNG/WEBP) dengan tabel tracking `public.hr_profile_photo_uploads`, otorisasi RPC `authorize_profile_photo_upload` / `confirm_profile_photo_upload` / `authorize_profile_photo_access(_batch)`, serta dukungan penuh fallback kompatibilitas untuk baris `data:image/...` legacy.
  2. **Bucket Privat Dokumen Karyawan (`employee-documents`)**: Memindahkan penyimpanan dokumen/PDF karyawan (`public.employee_documents.file_data`) ke bucket privat `employee-documents` (limit 10 MB, PDF/JPG/PNG/WEBP) dengan kolom `storage_path`, tabel tracking `public.hr_employee_document_uploads`, otorisasi RPC, serta pembaruan `hr_save_employee_doc`, `hr_get_employee_doc`, `hr_list_employee_docs`, dan `hr_delete_employee_doc` tanpa merusak kontrak lama.
  3. **Edge Function `api` (Upload, Signed URL Batch, Delete, & Backfill Legacy)**: Menambahkan handler terotorisasi `uploadProfilePhoto`, `getProfilePhotoSignedUrl`, `getProfilePhotoSignedUrls`, `uploadEmployeeDocument`, `getEmployeeDocumentSignedUrl`, `deleteEmployeeDocument`, serta action SUPERADMIN `migrateLegacyBlobsToBuckets` untuk memigrasikan baris Base64 lama (`karyawan.face_photo`, `employee_documents.file_data`, `pengajuan_cuti.dokumen_path`) ke Storage secara aman dan bertahap.
  4. **Optimasi Beban HTML Saat Load & Integrasi Frontend (`/index.html`)**: Menghindari pengunduhan massal foto seluruh direktori di latar saat boot (`prewarmSemiStaticData` cukup prewarm akun sendiri & tim saat startup; avatar direktori dimuat lazy saat tampil dan tombol `Refresh Data` tetap bisa memprewarm penuh), memindahkan pemuatan `face-api.js` agar tidak memblokir parse HTML awal (sudah tersedia `loadFaceApiScript()`/`ensureNets()`), serta me-resolve `profile-photos/...` & `employee-documents/...` ke signed URL dengan cache memori & fallback aman.
  5. **Sinkronisasi Colab, Tests, & Dokumentasi Migrasi SQL**: Menambahkan `profile-photos` dan `employee-documents` ke `DEFAULT_BUCKETS` generator Colab & `/colab/ReHolz_Full_Supabase_Migration.ipynb`, menambah unit test di `/tests/pure-logic.test.mjs`, mencatat progres setiap sub-segmen di `PROGRESS_ANALYSIS.md`, dan menyiapkan panduan langkah SQL migrasi untuk user.
- **Sub-Segmen 20A (Reading & Analisa Seluruh Kolom Base64 & Beban HTML)**:
  - Audit terhadap seluruh 383 kolom skema `public` (`database/Schema/database/inventory/columns.csv`) mengonfirmasi bahwa selain `absensi` (`evidence`), `hr_reimbursement_requests` (`allowance-attachments`), dan `pengajuan_cuti` (`timeoff-attachments` pada migrasi 20261212), hanya tersisa **2 kolom** yang masih menyimpan payload Base64 mentah di tabel database:
    1. `public.karyawan.face_photo` (Base64 `data:image/...` hingga 1–4 MB per karyawan; ditulis lewat `save_my_face` & `hr_save_face_reference`, dibaca massal lewat `get_face_photos` dan `get_my_face_data`).
    2. `public.employee_documents.file_data` (Base64 PDF/gambar hingga 3 MB; ditulis lewat `hr_save_employee_doc`, dibaca lewat `hr_get_employee_doc`, dihapus lewat `hr_delete_employee_doc`).
  - Audit terhadap `/index.html` (`2.13 MB`) mengonfirmasi `0` inline `data:image/...` atau `data:application/pdf` tertanam di HTML, namun ditemukan 2 beban utama saat load:
    1. `prewarmSemiStaticData()` di `loadBootstrap()` memanggil `rhWarmPhotoRows()` yang mengunduh Base64 seluruh foto karyawan lewat `get_face_photos` saat startup.
    2. Tag `<script src="https://cdn.jsdelivr.net/npm/@vladmandic/face-api@1.7.12/dist/face-api.js">` pada baris `2448` masih dimuat sinkron memblokir render awal padahal `loadFaceApiScript()` / `ensureNets()` sudah mendukung pemuatan on-demand.
- **Sub-Segmen 20B (Migrasi SQL Bucket Privat & Edge Function `api`)**:
  - **Migrasi SQL (`/database/migrations/20261213_profile_photos_and_employee_docs_buckets.sql`)**:
    - Menambahkan bucket Storage privat `profile-photos` (`public = false`, batas 5 MB, JPG/PNG/WEBP) & `employee-documents` (`public = false`, batas 10 MB, PDF/JPG/PNG/WEBP), menghapus policy publik jika ada, menambah kolom `public.employee_documents.storage_path` + indeks parsial, serta membuat tabel audit upload `public.hr_profile_photo_uploads` & `public.hr_employee_document_uploads` dengan RLS aktif.
    - Menambahkan RPC otorisasi upload/akses Storage (`authorize_profile_photo_upload`, `confirm_profile_photo_upload`, `authorize_profile_photo_access`, `authorize_profile_photo_access_batch`, `authorize_employee_document_upload`, `confirm_employee_document_upload`, `authorize_employee_document_access`).
    - Memperbarui `save_my_face`, `hr_save_face_reference`, `hr_list_employee_docs`, `hr_save_employee_doc`, `hr_get_employee_doc`, dan `hr_delete_employee_doc` agar menerima path Storage maupun fallback Base64 legacy tanpa memutus fungsi lama.
    - Menambahkan helper backfill SUPERADMIN-only `rh_admin_list_legacy_base64_blobs` & `rh_admin_mark_blob_migrated` untuk memindahkan Base64 lama (`profile_photo`, `employee_document`, `timeoff_attachment`) ke bucket secara bertahap.
  - **Edge Function (`/database/Schema/edge_functions/functions/api/index.ts` & `/database/Schema/logs/supabase_cli_workspace/supabase/functions/api/index.ts`)**:
    - Mendaftarkan & mengimplementasikan `uploadProfilePhoto`, `getProfilePhotoSignedUrl`, `getProfilePhotoSignedUrls`, `uploadEmployeeDocument`, `getEmployeeDocumentSignedUrl`, `deleteEmployeeDocument`, serta `migrateLegacyBlobsToBuckets` dan menyinkronkan kedua salinan file Edge Function agar identik byte-per-byte.
- **Sub-Segmen 20C (Integrasi Frontend `/index.html`, Optimasi Load HTML, & Sinkronisasi Colab)**:
  - **Optimasi Load HTML Awal (`/index.html`)**:
    - Menghapus tag `<script src="...face-api.js">` yang sebelumnya memblokir parsing HTML awal (`loadFaceApiScript()` & `ensureNets()` tetap memuat `face-api.js` on-demand dan pada idle setelah boot).
    - Memperbarui `prewarmSemiStaticData()` agar pada boot normal untuk role direktori (`!options.force && directoryRole`) hanya mem-prewarm foto akun sendiri (`selfId`) sementara avatar karyawan lain dimuat **lazy** saat layar/modal tampil (`hydrateFaces` & `hydrateDesktopEmployeeFaces`); aksi `Refresh Data` (`options.force === true`) tetap mem-prewarm penuh seperti sebelumnya.
  - **Bucket Foto Profil & Dokumen Karyawan (`/index.html` & `/colab/ReHolz_Full_Supabase_Migration.ipynb`)**:
    - Menambahkan `rhExtractProfilePhotoStoragePath`, `rhResolveProfilePhotoUrls` (batch signed URL cache 45 menit), `rhHydrateProfilePhotoRows`, `rhCompressProfilePhotoDataUrl` (480px JPEG 0.78), dan `rhPrepareAndUploadProfilePhoto` pada `saveFaceReferenceAndRefresh`, `faceMgrHandleUpload`, serta `saveManagedEmployeePhoto` dengan fallback aman ke Base64 terkompresi bila Edge Function belum di-deploy.
    - Memetakan `uploadProfilePhoto`, `getProfilePhotoSignedUrl(s)`, `uploadEmployeeDocument`, `getEmployeeDocumentSignedUrl`, `hrListEmployeeDocs`, `hrSaveEmployeeDoc`, `hrGetEmployeeDoc`, `hrDeleteEmployeeDoc`, dan `migrateLegacyBlobsToBuckets` di `callApi` + guard `isAdminReadOnly`, serta memperbarui `rhPhotoStableValue` agar mendukung `image/webp` dan path `profile-photos/...`.
    - Menambahkan `'profile-photos'` & `'employee-documents'` ke `DEFAULT_BUCKETS` `rhBuildColabMigrationNotebook` serta meregenerasi `/colab/ReHolz_Full_Supabase_Migration.ipynb`.
- **Sub-Segmen 20D (Verifikasi & Pengujian Akhir)**:
  - Menambahkan unit test Segmen 20 pada `/tests/pure-logic.test.mjs` serta memperbarui ekspektasi `DEFAULT_BUCKETS` 7 bucket pada tes Colab.
  - `node --check sw.js && node --check server.js`: lolos tanpa error.
  - `node --test --test-reporter=spec tests/pure-logic.test.mjs`: **23/23 PASS**.
  - Menjalankan `compile_applet` dan `lint_applet` sebagai verifikasi akhir serta menyiapkan panduan eksekusi migrasi SQL/Edge Function/backfill untuk user.

### Segmen 21 — Menampilkan Nilai Tarif Subsidi Ekstra Transport Pada Cetak PDF Hanya Untuk Karyawan yang Berhak (Selesai)
- **Plan Segmen 21**:
  1. Menyelaraskan perilaku baris `- Subsidi ekstra transport` pada `rhComputeIncentiveRowTotals` & `incentiveEmployeePrintPages` (`/index.html`) agar mengikuti konsep yang sama dengan baris `Area 1..4 & Area Lain`: tarif satuan (`extraTransportRate`, mis. `50,000`) hanya dimunculkan untuk karyawan yang berhak, dan bernilai `0` untuk karyawan yang tidak berhak.
  2. Kriteria karyawan berhak `Subsidi ekstra transport` (sesuai SQL `20261211`, Settings formula, & `rhEnrichIncentiveExtraTransport`): bukan komponen yang dikecualikan (`!isExcl('EXTRA_TRANSPORT')`), dan (`job_code === 'PM'` dengan `home_branch` bukan `'PASURUAN'`), atau memiliki nominal `extraTransport > 0` yang memang dibayarkan.
  3. Menjaga tanggal `Keterangan` (`extraDetailDates`) pada slip cetak agar tidak ikut terisi bila karyawan tersebut tidak berhak atau dikecualikan dari `EXTRA_TRANSPORT`.
  4. Menambahkan unit test di `/tests/pure-logic.test.mjs` (menguji PM non-Pasuruan, PM home base Pasuruan, non-PM seperti ST/SM/OB, serta pengecualian `EXTRA_TRANSPORT`), mencatat progres di `/PROGRESS_ANALYSIS.md`, serta memverifikasi `node --test`, `compile_applet`, dan `lint_applet`.
- **Sub-Segmen 21A (Reading & Analisa)**:
  - Pemeriksaan `/index.html` (`6908–6935` & `29106–29158`) dan `/database/migrations/20261211_fix_incentive_recap_rpc_timeout_and_guards.sql` (`762–767`, `825–834`) menemukan penyebab nilai subsidi ekstra transport tampil ke semua karyawan:
    - `rhComputeIncentiveRowTotals` mengisi `extraTransportRate = extraCfgRate` (`50,000`) secara global untuk seluruh karyawan tanpa mengecek apakah karyawan tersebut berhak (`PM` non-Pasuruan & tidak dikecualikan), dan `incentiveEmployeePrintPages` kemudian menampilkan `extraRate` selama `extraRate > 0`.
    - Berbeda dengan `Area 1..4` (`areaInfo`), di mana tarif hanya muncul untuk `job_code` yang memiliki tarif aktif dan bernilai `0` jika tidak berhak.
- **Sub-Segmen 21B (Implementasi & Verifikasi)**:
  - Memperbarui `rhComputeIncentiveRowTotals` (`/index.html:6908–6950`) untuk menghitung `extraTransportEligible` (`!isExcl('EXTRA_TRANSPORT') && ((job === 'PM' && extraHomeBranchNorm !== 'PASURUAN') || extraTransport > 0)`), sehingga `extraTransportRate`, `extraTransportDays`, dan `extraTransportEligible` otomatis bernilai `0` / `false` bagi karyawan yang tidak berhak.
  - Memperbarui `incentiveEmployeePrintPages` (`/index.html:29100–29153`) agar `extraRate`, `extraDays`, dan `extraDetailDates` mengikuti `extraEligible` serta mencetak format konsisten dengan `Area 1..4` (`50,000 | Jml | Total` untuk PM non-Pasuruan yang berhak; `0 | 0 | 0` tanpa tanggal Keterangan untuk karyawan yang tidak berhak atau dikecualikan).
  - Menambahkan suite test Segmen 21 di `/tests/pure-logic.test.mjs` dan memverifikasi hasil HTML slip PDF serta `node --test`, `compile_applet`, dan `lint_applet`.

### Segmen 22 — Kewajiban Seluruh Field Fitur Checkpoint (`*`) & UI Tetap Clean (Selesai)
- **Plan Segmen 22**:
  1. **Label Wajib (`*`) di Layar Checkpoint (`/index.html`)**: Menandai seluruh field yang tampil pada form Checkpoint MO (`Start dari`, `Tiba di`, `Mode Transport`, `Remarks`, `Note`, `Firma`, `PIC Client`, `No. Telepon`) dan Checkpoint CI (`Start dari`, `Tiba di`, `Remarks`) dengan indikator bintang merah `*` yang seragam tanpa menambah banner/teks panduan tambahan agar UI tetap clean.
  2. **Sinkronisasi Atribut Aksesibilitas & Validasi Pengiriman**: Menambahkan helper murni `rhValidateCheckpointSubmission` untuk memvalidasi setiap field wajib (termasuk `Note`, `Firma`, `PIC Client`, dan `No. Telepon` bernomor valid pada MO, serta `Start dari`, koordinat GPS `Tiba di`, dan `Remarks` pada MO/CI), menyinkronkan atribut `required` / `aria-required` hanya pada field yang aktif sesuai mode (`MO` vs `CI`) di `rhSyncCheckpointFormLayout`, dan memanggilnya dari `submitCheckpoint`.
  3. **Penjagaan Backend SQL (`/database/migrations/20261214_require_all_checkpoint_fields.sql`)**: Memperbarui fungsi `public.rh_submit_checkpoint` agar ikut mewajibkan `Note`, `Firma`, `PIC Client`, dan `No. Telepon` (mengandung angka valid) pada `Checkpoint MO` secara server-side sambil tetap mempertahankan penguncian koordinat `Start dari` CP2/CP3+.
  4. **Unit Test & Verifikasi**: Menambahkan pengujian unit di `/tests/pure-logic.test.mjs` untuk label `*`, validasi `rhValidateCheckpointSubmission` (MO & CI), dan migrasi SQL `20261214`, lalu menjalankan `node --test`, `compile_applet`, dan `lint_applet`.
- **Sub-Segmen 22A (Analisa & Audit Form Checkpoint)**:
  - Pemeriksaan `#s-checkpoint` (`index.html:3644–3712`), `rhSyncCheckpointFormLayout` (`index.html:14824–14833`), `submitCheckpoint` (`index.html:15231–15300`), dan `public.rh_submit_checkpoint` (`20261211:937–1098`) menunjukkan 4 field Checkpoint MO (`Note`, `Firma`, `PIC Client`, `No. Telepon`) sebelumnya belum bertanda `*` dan belum divalidasi di frontend maupun backend SQL.
- **Sub-Segmen 22B (Implementasi Frontend, Backend SQL & Unit Test)**:
  - Menambahkan `<b style="color:#B42318">*</b>` pada label `Note`, `Firma`, `PIC Client`, dan `No. Telepon` di `#s-checkpoint` agar seluruh field Checkpoint konsisten bertanda `*` dengan tampilan tetap clean.
  - Menambahkan `rhValidateCheckpointSubmission` (`/index.html:8140–8197`), penyelarasan atribut `required`/`aria-required` per mode di `rhSyncCheckpointFormLayout`, dan integrasi validasi ke `submitCheckpoint`.
  - Membuat migrasi SQL `/database/migrations/20261214_require_all_checkpoint_fields.sql` untuk memvalidasi `Note`, `Firma`, `PIC Client`, dan `No. Telepon` pada `public.rh_submit_checkpoint`.
  - Menambahkan unit test baru di `/tests/pure-logic.test.mjs` dan memverifikasi seluruh suite test, `compile_applet`, serta `lint_applet`.
- **Sub-Segmen 22C (Penghapusan Opsi `Office Work` pada Dropdown Remarks Checkpoint)**:
  - Menghapus `<option value="Office Work (tidak ada kegiatan presentasi)">` dari dropdown `#cpRemarks` di `/index.html`, memperbarui asserstion di `/tests/pure-logic.test.mjs` untuk memastikan opsi tersebut tidak lagi ada, serta memverifikasi `node --test`, `compile_applet`, dan `lint_applet`.

### Segmen 23 — Perlakuan Jam Kerja Fleksibel untuk Area Sekitar (Lapangan, Tidak Dianggap Late) (Selesai)
- **Plan Segmen 23**:
  1. **Audit Backend & Frontend**: Menelusuri mengapa kehadiran `Area Sekitar` (`[[RHAREA=SBY]]`) masih berstatus `Late` di kolom `Ket` Laporan Absensi maupun Monitoring Absensi, padahal `Area Sekitar` adalah kerja lapangan dengan jam kerja fleksibel seperti Dinas Luar (sementara hak tunjangannya disamakan dengan Kantor: kode presensi `H`, berhak Makan/Transport/Pulsa tanpa tarif Dinas Luar).
  2. **Perbaikan Backend SQL (`/database/migrations/20261215_area_sekitar_flexible_punctuality.sql`)**:
     - Memperbarui trigger `public.attendance_capture_schedule_snapshot()` agar Clock In lapangan (`Area 1..4`, `Area Lain`, `Area Sekitar`, non-Piket) dan `WFA`/`HYBRID` terekam `punctuality_status = 'ON_TIME'`.
     - Menjalankan backfill baris `public.absensi` historis (`MASUK` non-Piket di `Area 1..4`, `Area Lain`, `Area Sekitar`) dari `LATE` menjadi `ON_TIME`.
     - Memperbarui `public.hr_get_attendance_summary`, `public.hr_get_attendance_monitoring`, dan `public.hris_incentive_calculate` agar menyertakan `'Area Sekitar'` pada aturan jam fleksibel (kolom `Ket = 'Ontime'`, tidak dihitung Late / Early Out, expose `clock_in_area` agar Clock In Kantor telat + Clock Out Area Sekitar tetap terdeteksi Late, dan konsisten dengan Sheet 2 Excel & Uang Makan).
  3. **Perbaikan Frontend (`/index.html`)**: Menambahkan helper murni `rhIsFlexibleFieldAttendance` & `rhResolveAttendanceSummaryKet` dan menerapkannya pada `summaryV10Row`, `rhBuildSynchronizedAttendanceWorkbook`, `rhEnrichAttendanceSummaryRows`, `rhComputeAttendanceMonitorMetrics`, `attMetricOutside`, `showAttendanceMetricDetail`, `rhFormatAuditReason`, `rhBuildIncentiveAuditView`, `incentiveEmployeeDetailTable`, serta label `Jam Kerja` matriks Formula Insentif (`Fleksibel (Lapangan)`).
  4. **Unit Test & Verifikasi**: Menambah pengujian di `/tests/pure-logic.test.mjs`, mencatat progres di `/PROGRESS_ANALYSIS.md`, dan memverifikasi `node --test`, `compile_applet`, dan `lint_applet`.
- **Sub-Segmen 23A (Analisa Akar Masalah)**:
  - Ditemukan 4 titik penyebab: (1) trigger `attendance_capture_schedule_snapshot` belum membaca area lapangan (`Area Sekitar` / `Area 1..4`) sehingga menyimpan `'LATE'` ke database; (2) `hr_get_attendance_summary` hanya memeriksa `IN ('Area 1','Area 2','Area 3','Area 4','Area Lain')` dan mengecualikan `'Area Sekitar'`; (3) `hr_get_attendance_monitoring` & `hris_incentive_calculate` (`20261211`) juga mengecualikan `'Area Sekitar'` dan memakai raw `d.punctuality_status`; (4) di `/index.html`, `summaryV10Row`, `rhBuildSynchronizedAttendanceWorkbook`, `rhEnrichAttendanceSummaryRows` (`best.rank === baseRank` untuk `H`), `rhComputeAttendanceMonitorMetrics`, serta `attMetricOutside` hanya melihat `outside_location === true` atau `punctuality_status` mentah.
- **Sub-Segmen 23B (Implementasi Backend SQL `/database/migrations/20261215_area_sekitar_flexible_punctuality.sql`)**:
  - Memperbarui `attendance_capture_schedule_snapshot()`, mem-backfill data historis `absensi` (`ON_TIME`), memperbarui `hr_get_attendance_summary` (expose `clock_in_area`, `Ket = 'Ontime'` untuk Clock In `Area Sekitar`, menjaga `attendance_code = 'H'`), `hr_get_attendance_monitoring` (`has_outside_dl_in` & evaluasi `ON_TIME`/`LATE`/`is_early_clock_out`), dan `hris_incentive_calculate` (`effective_punctuality_status` dengan timeout 60s & strict `UNION` casts).
- **Sub-Segmen 23C (Implementasi Frontend `/index.html`, Unit Test & Verifikasi)**:
  - Menambahkan `rhIsFlexibleFieldAttendance` dan `rhResolveAttendanceSummaryKet`, memperbarui tabel Laporan Absensi, ekspor Excel, enrichment monitoring->summary, metrik Tepat Waktu/Terlambat/Pulang Awal Monitoring Absensi, Audit Insentif, serta matriks Formula Insentif tanpa mengubah UI yang clean.
  - Menambahkan unit test Segmen 23 di `/tests/pure-logic.test.mjs` dan memverifikasi `node --test`, `compile_applet`, dan `lint_applet`.

---

### Segmen 24 — Perbaikan Total Upload Foto Profil / Face ID (Spasi `employee_id`), Logging Aktivitas Gagal & Sukses, Migrasi Penuh Base64 -> Bucket, & Clean UI (Selesai)
- **Plan Segmen 24**:
  1. **Audit Menyeluruh Backend Live (`qfnlnaaamgbdfpapalvc`) & Frontend (`/index.html`)**: Memeriksa baris database `ST 261201`, tabel `hr_profile_photo_uploads`, `activity_log`, bucket `profile-photos`, definisi RPC live (`save_my_face`, `hr_save_face_reference`, `authorize_profile_photo_*`, `hr_save_employee_doc`, `reset_face_registration`, `log_activity`, serta seluruh RPC pembaca foto), dan memastikan tidak ada regex/validasi lain yang menolak spasi pada `employee_id` maupun memutus koneksi bucket.
  2. **Perbaikan Validasi Path Storage Berspasi & Logging Aktivitas SQL (`/database/migrations/20261216_fix_profile_photo_spaces_and_activity_logging.sql`)**: Memperbaiki pola `[^\s]+$` menjadi regex aman yang mengizinkan spasi di tengah segmen path (`employee_id` seperti `ST 261201`) sekaligus tetap memblokir karakter kontrol/traversal `..`, serta menambahkan pencatatan `public.log_activity(...)` pada aksi berhasil (`save_my_face`, `hr_save_face_reference`, `reset_face_registration`). Menerapkan migrasi dengan hati-hati ke database live.
  3. **Logging Kegagalan di Edge Function `api` & Sinkronisasi Kedua Salinan + Deploy Live**: Memastikan `uploadProfilePhoto` pada `/database/Schema/edge_functions/functions/api/index.ts` (dan salinan identiknya di `supabase_cli_workspace`) mencatat kegagalan validasi/upload/konfirmasi ke `activity_log` via `log_activity` sebelum melempar error, memverifikasi `migrateLegacyBlobsToBuckets` aman untuk seluruh variasi spasi `employee_id`, lalu men-deploy ulang Edge Function `api` ke live Supabase.
  4. **Migrasi/Backfill Seluruh Base64 Legacy ke Storage Bucket & Verifikasi Koneksi**: Memindahkan seluruh foto Base64 yang masih tersisa di `public.karyawan.face_photo` (36 baris) ke bucket `profile-photos` serta lampiran Base64 tersisa di `public.pengajuan_cuti.dokumen_path` (7 baris) ke bucket `timeoff-attachments`, lalu memverifikasi seluruh sambungan (`get_my_face_data`, `get_my_profile`, `get_face_photos`, `hr_get_employee_directory`, `hr_get_personal_file`, `get_org_chart`, `get_team_activity`, `hr_get_attendance_monitoring`, dll.) dapat membuat signed URL dan menampilkan foto dari bucket tanpa satu pun Base64 tersisa.
  5. **Perbaikan Mobile Photo Upload & Failure Logging di Frontend (`/index.html`) + Clean UI**: Memastikan deteksi wajah saat unggah foto via HP berjalan pada canvas terkompresi (`canvas`) agar tidak OOM pada kamera resolusi tinggi HP, mencatat setiap kegagalan perubahan foto profil/Face ID di sisi klien ke `activity_log` (`FAILED`), memverifikasi keutuhan semua koneksi UI mobile & desktop ke bucket, dan membersihkan teks panduan/petunjuk yang mengganggu agar UI tetap clean.
  6. **Unit Test & Verifikasi Menyeluruh**: Menambahkan test di `/tests/pure-logic.test.mjs`, mencatat seluruh progres di `/PROGRESS_ANALYSIS.md`, serta menjalankan `node --test`, `compile_applet`, `lint_applet`, dan pengecekan live DB/Storage.

- **Sub-Segmen 24A (Reading & Analisa Awal — Database Live, Storage, & Kode)**:
  - **1. Akar Masalah `ST 261201` (dan 38 dari 39 karyawan yang memiliki spasi pada `employee_id`)**:
    - Di `public.karyawan`, 38 dari 39 baris memiliki `employee_id` berspasi (termasuk `ST 261201` / `MUCH SUYANTO`); hanya 1 akun (`SFRD2345`) yang tidak mengandung spasi.
    - `authorize_profile_photo_upload` membuat path `profile-photos/ST 261201/<uuid>` (mengandung spasi). Upload file ke bucket `profile-photos` dan `confirm_profile_photo_upload` **berhasil** (terbukti ada **19 file** milik `ST 261201` di bucket & `hr_profile_photo_uploads` dengan `uploaded_at IS NOT NULL`, `applied_at IS NULL` — 16 percobaan mandiri dan 3 percobaan Superadmin `SFRD2345`).
    - Namun langkah penyimpanan ke tabel `karyawan` (`save_my_face` dan `hr_save_face_reference`) menolak path tersebut karena regex `v_photo ~* '^(profile-photos|fotoreholz)/[^\s]+$'` melarang spasi (`\s`), lalu gagal fallback `data:image/...` dan membatalkan transaksi SQL. Satu-satunya akun yang berhasil menyimpan path bucket adalah `SFRD2345` karena tidak punya spasi.
    - Bug regex `[^\s]+$` yang sama juga ditemukan pada `hr_save_employee_doc` (`^employee-documents/[^\s]+$`).
  - **2. Akar Masalah Tidak Adanya Catatan Kegagalan maupun Keberhasilan di `activity_log`**:
    - Trigger `hris_activity_row_audit` pada `public.karyawan` secara eksplisit mengecualikan kolom `'face','face_version','face_updated_at','face_photo','face_photo_ver'`.
    - `save_my_face` dan `hr_save_face_reference` belum memanggil `public.log_activity(...)`, dan saat RPC melempar `RAISE EXCEPTION`, transaksi PostgreSQL otomatis rollback sehingga tidak ada log yang tersimpan kecuali dicatat dari luar transaksi yang gagal (di Edge Function / Frontend `catch` via `rhLogActivity(..., 'FAILED')`).
  - **3. Kondisi Data Base64 Live Saat Ini (`qfnlnaaamgbdfpapalvc`)**:
    - `karyawan`: total 39 baris (`36` aktif), **`36` masih Base64**, `1` bucket (`SFRD2345`), `2` kosong (`ST 000000` & `ST 261201`), `37` memiliki vektor `face`.
    - `pengajuan_cuti`: tersisa **`7` baris Base64**.
    - `employee_documents`: `0` baris Base64. `absensi`: `0` baris Base64.
  - **4. Indikasi Masalah Tambahan di Mobile (`index.html:18772–18821`)**:
    - `changeProfileFaceByUpload` menjalankan `faceapi.detectSingleFace(img, ...)` pada elemen `<img>` resolusi penuh kamera HP sebelum/terpisah dari `canvas` terkompresi (`480px`), yang berisiko lambat/gagal memori di HP. Perlu audit lanjutan bersama fungsi upload lain serta audit teks panduan UI.
- **Sub-Segmen 24B (Audit Lanjutan RPC Storage, `activity_log`, Signed URL Spasi, & Clean UI)**:
  - **Audit Seluruh Fungsi `public` (`p.prokind = 'f'`)**: Pemindaian `pg_get_functiondef` memastikan hanya 3 fungsi yang memakai `[^\s]`: `save_my_face`, `hr_save_face_reference`, dan `hr_save_employee_doc`. Seluruh fungsi otorisasi (`authorize_profile_photo_*`, `confirm_profile_photo_upload`, `authorize_timeoff_attachment_*`, `get_face_photos`, `get_my_face_data`, `hr_get_employee_directory`, `get_org_chart`, `get_team_activity`) sudah benar memakai bucket `profile-photos` / `timeoff-attachments`.
  - **Verifikasi Live Signed URL File Berspasi (`ST 261201`)**: Pengujian baca langsung pada `profile-photos/ST 261201/9e7ebcb3-6f23-4705-aa8e-e7a9a91c4266` membuktikan `createSignedUrl` dan `createSignedUrls` berhasil menghasilkan tautan HTTP `200 image/jpeg` (`14,566` byte) meskipun path berisi spasi. `rhExtractProfilePhotoStoragePath` juga sudah melakukan `decodeURIComponent`.
  - **Audit `activity_log` & Filter UI**: `#rkLogModule` menggunakan nilai `'FACE ID'` (dengan spasi) dan `#rkLogStatus` menggunakan `'SUCCESS'` / `'FAILED'`, cocok langsung dengan `hr_get_activity_log`. Edge Function `api` (`version: 10`) aktif dengan `verify_jwt: true`.
  - **Audit `snapFacePhoto` & Upload Mobile**: `saveSelfFace` memotret video dengan ukuran `160px` (`0.65`) sehingga foto profil dari selfie terlalu kecil/buram; ditingkatkan ke `360px` (`0.78`) karena sudah disimpan di bucket privat (bukan bloat DB). Selain itu ditemukan `faceMgrHandleUpload` masih membatasi 3 MB dan menolak `image/webp`.
  - **Audit Teks Panduan UI Mengganggu**: Ditemukan `<small>` penjelasan manual panjang di bawah dropdown Peran pada form mobile `#shKarForm` (`index.html:17252`) dan paragraf instruksi `<p>Upload foto baru atau ganti foto saat ini...</p>` pada editor karyawan desktop (`index.html:24959`) yang dapat dibersihkan agar UI tetap bersih.
- **Sub-Segmen 24C (Migrasi SQL `20261216` & Verifikasi Live)**:
  - Membuat `/database/migrations/20261216_fix_profile_photo_spaces_and_activity_logging.sql`:
    - Memperbarui `public.save_my_face`, `public.hr_save_face_reference`, dan `public.hr_save_employee_doc` agar menerima spasi pada segmen path Storage (`'^(profile-photos|fotoreholz)/[^\r\n\t]+$'`, `'employee-documents/[^\r\n\t]+$'`) sambil tetap memblokir `..`, `//`, control characters, dan trailing/leading whitespace.
    - Menyelaraskan lookup karyawan menjadi `upper(btrim(...))` di `hr_save_face_reference` dan `hr_save_employee_doc`.
    - Menambahkan `public.log_activity(..., 'FACE ID', ..., 'SUCCESS')` pada `save_my_face` (`UPDATE_PROFILE_PHOTO`), `hr_save_face_reference` (`UPDATE_FACE_REFERENCE`), dan `reset_face_registration` (`RESET_FACE_ID`).
  - Menerapkan migrasi ke database live (`qfnlnaaamgbdfpapalvc`) via Management API `/database/query`, memastikan tidak ada lagi fungsi `public` dengan pola `[^\s]`, dan mencatat kunci `20261216_fix_profile_photo_spaces_and_activity_logging` di `hris_feature_migrations`.
  - Menjalankan simulasi end-to-end pada `ST 261201` (alur self-upload `save_my_face` & alur Superadmin `hr_save_face_reference` via `SFRD2345`), memverifikasi path berspasi tersimpan dan tercatat di `activity_log`, lalu membersihkan data simulasi sehingga kondisi `ST 261201` kembali bersih tanpa data dummy.
- **Sub-Segmen 24D (Pembaruan Edge Function `api` & Deploy Live v11)**:
  - Memperbarui `/database/Schema/edge_functions/functions/api/index.ts` dan menyalinnya identik byte-per-byte ke `/database/Schema/logs/supabase_cli_workspace/supabase/functions/api/index.ts`:
    - Membungkus `uploadProfilePhoto` dengan pencatatan kegagalan (`log_activity`, modul `'FACE ID'`, status `'FAILED'`, target `resolvedTarget` karyawan tujuan) apabila validasi ukuran/MIME, otorisasi, upload Storage, atau konfirmasi gagal sebelum melempar ulang error.
    - Menambahkan normalisasi `decodeURIComponent` pada mapping `createSignedUrls` di `getProfilePhotoSignedUrls` agar seluruh path berspasi selalu cocok dengan URL bertanda tangan.
  - Men-deploy ulang Edge Function `api` ke project live `qfnlnaaamgbdfpapalvc` (`status: 'ACTIVE'`, `version: 11`, `verify_jwt: true`).
- **Sub-Segmen 24E (Migrasi Penuh Base64 -> Bucket Privat & Verifikasi Seluruh Sambungan Live)**:
  - Menjalankan `migrateLegacyBlobsToBuckets` melalui Edge Function `api` v11 secara bertahap dengan sesi Superadmin sementara (`SFRD2345`) hingga seluruh antrean selesai tanpa kegagalan (`failed = 0`).
  - Seluruh **`36` baris Base64** pada `public.karyawan.face_photo` dan **`7` baris Base64** pada `public.pengajuan_cuti.dokumen_path` telah berpindah ke Storage bucket privat (`profile-photos` & `timeoff-attachments`); pemeriksaan live memastikan `0` sisa Base64 pada `karyawan`, `pengajuan_cuti`, dan `employee_documents`.
  - Memverifikasi seluruh **`37/37` file `karyawan.face_photo`** via `getProfilePhotoSignedUrls` -> HTTP `200` dan seluruh **`7/7` file `pengajuan_cuti.dokumen_path`** via `getTimeOffAttachmentSignedUrl` -> HTTP `200`.
  - Memverifikasi sambungan RPC live (`get_face_photos`, `get_my_face_data`, `hr_get_employee_directory`, `get_org_chart`, `get_team_activity`, `hr_get_timeoff_attachment`), seluruhnya mengembalikan path bucket privat serta `facePhotoVer` yang valid; token sesi sementara langsung dihapus setelah verifikasi selesai.
- **Sub-Segmen 24F (Penguatan Upload Mobile/Admin, Pencatatan Kegagalan Client-Side, Clean UI, & Unit Tests)**:
  - Memperbarui `/index.html`:
    - `changeProfileFaceByUpload`, `faceMgrHandleUpload`, dan `saveManagedEmployeePhoto` kini memvalidasi ukuran asli gambar (`naturalWidth || width >= 160`) lalu menjalankan deteksi `face-api` pada `detCanvas` terskala (maks `640px`) sebelum kompresi upload `480px` JPEG (`0.78`), sehingga stabil & ringan di HP. Menyamakan dukungan MIME `jpeg/jpg/png/webp` dan batas `8 MB` di `faceMgrHandleUpload`.
    - `saveSelfFace` ditingkatkan menjadi `360px` (`0.78`) karena foto disimpan ke bucket privat, dan kegagalan client-side (`saveFaceReferenceAndRefresh`, `saveSelfFace`, `changeProfileFaceByUpload`, `faceMgrHandleUpload`, `saveManagedEmployeePhoto`) kini dicatat ke `activity_log` (`modul: 'FACE ID'`, `status: 'FAILED'`).
    - Memperbaiki sinkronisasi avatar `homeAva` (`data-facenik` & `data-facever` di `renderHome`) serta me-refresh `renderHome` dan `RHDeskApi.refreshEmployeePhoto` setelah foto diperbarui.
    - Membersihkan teks panduan UI yang mengganggu di form karyawan mobile (`karBuildForm`) dan editor foto karyawan desktop (`empOpenEditor`).
  - Menambahkan regression unit test Segmen 24 pada `/tests/pure-logic.test.mjs`.

---

### Segmen 25 — Edit Fleksibel Time Off & Reimbursement di Settings Manajemen Data + Perbaikan Posisi Status Pill Persetujuan Mobile (Selesai)
- **Plan Segmen 25**:
  1. **Audit Backend Live (`qfnlnaaamgbdfpapalvc`) & Frontend (`/index.html`)**: Memeriksa definisi RPC live (`hr_save_attendance_adjustment`, `rh_admin_get_timeoff_range`, `rh_admin_get_reimbursement_range`, `hris_validate_timeoff_h7`, `rh_prevent_cuti_overlap`, `hris_log_timeoff_approval_change`, `hris_calculate_remaining_leave`, `hr_reimbursement_period_bounds`, `submit_cuti`, `hr_submit_reimbursement_request`), constraint tabel (`pengajuan_cuti`, `hr_reimbursement_requests`, `sisa_cuti`), serta alur render UI `#rkp-manage`, `#s-rdet`, `#s-adet`, dan `#s-cdet`.
  2. **Backend SQL (`/database/migrations/20261217_manage_timeoff_reimbursement_adjustment.sql` + Deploy Live)**:
     - Memperbarui `public.hris_validate_timeoff_h7()` agar melewati validasi H-7 hanya saat transaksi menandai `app.reholz_admin_adjustment = '1'` (penyesuaian resmi Superadmin), tanpa mengubah aturan H-7 untuk pengajuan reguler karyawan.
     - Memperbarui `public.rh_admin_get_timeoff_range` dan `public.rh_admin_get_reimbursement_range` agar mengembalikan kolom lengkap yang dibutuhkan untuk form edit (`cancel_status`, `cancel_reason`, `delegate_name`, `budget_available_at_submission`, `over_budget_at_submission`, `attachment_path`).
     - Membuat RPC `public.hr_save_timeoff_adjustment(...)` khusus `SUPERADMIN` (`INSERT`/`UPDATE` `pengajuan_cuti`, alasan audit log min. 8 karakter, sinkronisasi `master_cuti` & `sisa_cuti` berbasis delta agar saldo manual `sisa_cuti` tidak tertimpa, normalisasi `SDR` dinas luar & constraint check, sinkronisasi `cancel_status` & `approval_log` + `activity_log`).
     - Membuat RPC `public.hr_save_reimbursement_adjustment(...)` khusus `SUPERADMIN` (`INSERT`/`UPDATE` `hr_reimbursement_requests`, alasan audit log min. 8 karakter, hitung ulang `hr_reimbursement_period_bounds`, lock periode & hitung ulang `budget_available_at_submission` / `over_budget_at_submission` terhadap `incentive_reimbursement_limits`, sinkronisasi `status`, `cancel_status`, timestamp persetujuan, & `activity_log`).
     - Menerapkan migrasi SQL ke database live `qfnlnaaamgbdfpapalvc` serta memverifikasi signature RPC, constraint, dan grant tanpa meninggalkan data uji.
  3. **Frontend (`/index.html`) — Settings Manajemen Data (`#rkp-manage`) & Status Pill Detail Persetujuan Mobile**:
     - Menambahkan form edit/tambah fleksibel inline (`.rk-adjustment-form`) pada tab **Time Off** (`#rkTimeOffAdjustForm`) dan **Reimbursement** (`#rkReimAdjustForm`) khusus `SUPERADMIN` lengkap dengan tombol **`Pilih`** di setiap baris tabel & modal detail untuk mengisi form secara instan, perbaikan pemetaan field `rhFormatManageTimeOffRow`, serta invalidasi cache Rekap/Insentif setelah simpan.
     - Memindahkan pill status (`"Menunggu persetujuan ..."` / `"Pembatalan menunggu ..."`) **keluar dari kotak foto/peta/lampiran** pada detail Reimbursement (`buildReimbursementApprovalDetail`), Presensi (`renderAbsenDetail`), dan Time Off (`openCutiDetail`) ke `.det-status-bar` / `.rh-reim-status-bar` dengan posisi statis di area detail agar tidak pernah menutupi foto bukti, peta, nota, maupun rincian, sekaligus menghilangkan `margin-top: -16px` yang memotong area bawah kotak media.
     - Menjaga tampilan tetap **clean** tanpa teks panduan yang tidak perlu.
  4. **Unit Test & Verifikasi Menyeluruh**: Menambahkan pengujian regresi di `/tests/pure-logic.test.mjs`, mencatat seluruh progres di `/PROGRESS_ANALYSIS.md`, serta memverifikasi `node --check`, `node --test`, `compile_applet`, dan `lint_applet`.

- **Sub-Segmen 25A (Reading & Analisa Awal — Schema Live, RPC, Constraint, & UI Detail)**:
  - **1. Temuan Time Off (`pengajuan_cuti` & `sisa_cuti`)**:
    - Trigger `trg_hris_validate_timeoff_h7` menolak pengajuan H-7 secara mutlak pada `INSERT`/`UPDATE`, sehingga wajib diberi bypass `app.reholz_admin_adjustment = '1'` seperti pola `hr_save_attendance_adjustment`.
    - Tabel `sisa_cuti` menyimpan saldo tahunan khusus/carry-over per karyawan yang berbeda dari hitungan default `hris_calculate_remaining_leave`, sehingga penyesuaian cuti `CT` wajib menghitung **delta pemakaian lama vs baru** (`v_new_ct_days - v_old_ct_days`) dan menerapkannya ke baris `sisa_cuti` yang sudah ada (hanya fallback ke `hris_calculate_remaining_leave` jika baris belum ada).
    - Constraint `pengajuan_cuti_sakit_dinas_luar_check` mewajibkan `dinas_luar_sakit = false, area_sakit IS NULL` kecuali `kode_cuti = 'SDR'` dengan `area_sakit IN ('Area 1'..'Area 4','Area Lain')`.
    - `rhFormatManageTimeOffRow` di `/index.html:5943–5948` sebelumnya membaca nama kolom lama (`catatan_atasan`, `catatan_hr`, `delegasi_nik`, `outside_sick_area`, `lampiran`) padahal `rh_admin_get_timeoff_range` mengirim `alasan_atasan`, `alasan_hr`, `delegate_to`, `dinas_luar_sakit`, `area_sakit`, `dokumen_path`.
  - **2. Temuan Reimbursement (`hr_reimbursement_requests`)**:
    - Kolom `attachment_path` bersifat `nullable=YES`, sehingga Superadmin dapat menambah/mengubah catatan Reimbursement tanpa merusak pengajuan yang tidak memiliki lampiran atau tetap mempertahankan `attachment_path` lama saat `UPDATE`.
    - Constraint `hr_reimbursement_period_ck` mewajibkan `period_start <= request_date <= period_end`, sehingga perubahan `request_date` wajib menghitung ulang `hr_reimbursement_period_bounds(p_request_date)`, mengunci `hr_reimbursement_period_locks`, dan menghitung ulang `budget_available_at_submission` & `over_budget_at_submission` (mengecualikan ID baris yang sedang diedit) agar `hr_get_reimbursement_recap` dan perhitungan insentif tetap konsisten.
  - **3. Temuan Posisi Status Pill Persetujuan Mobile**:
    - Pada **Reimbursement** (`#s-rdet` / `buildReimbursementApprovalDetail`, `index.html:18130–18135`, CSS `34735`): `<span class="pill ... rh-reim-status-pill">` berada di dalam `.rh-reim-evidence-hero` dengan `position: absolute !important; left: 12px; top: 12px;` menutupi nota/bukti lampiran.
    - Pada **Presensi** (`#s-adet` / `renderAbsenDetail`, `index.html:18486–18492`, CSS `1445–1468`): `<div class="det-pill">` berada di dalam `.det-hero` dengan `position: absolute; top: 10px; left: 50%; transform: translateX(-50%)` menutupi peta/foto bukti, ditambah `.det-body { margin-top: -16px }` yang menarik kotak isi ke atas area media.
    - Pada **Time Off** (`#s-cdet` / `openCutiDetail`, `index.html:16547`): masih membungkus badge status di `<div class="det-hero is-status-only">` dengan pull `-16px` ke `.det-body`.

- **Sub-Segmen 25B (Backend SQL `/database/migrations/20261217_manage_timeoff_reimbursement_adjustment.sql` & Deploy Live Supabase)**:
  - Menambahkan bypass H-7 khusus penyesuaian Superadmin (`app.reholz_admin_adjustment = '1'`) pada `public.hris_validate_timeoff_h7()` sambil tetap mempertahankan validasi H-7 pada pengajuan reguler.
  - Memperluas `public.rh_admin_get_timeoff_range` (menambah `delegate_name`, `cancel_status`, `cancel_reason`, `cancelled_at`) dan `public.rh_admin_get_reimbursement_range` (menambah `budget_available_at_submission`, `over_budget_at_submission`, `cancel_status`, `cancel_reason`, `cancelled_at`, `attachment_path`).
  - Membuat `public.hr_save_timeoff_adjustment` (17 parameter, khusus `SUPERADMIN`, validasi `master_cuti` + alasan audit log >= 8 karakter, normalisasi `SDR` dinas luar, sinkronisasi `DIBATALKAN`/`cancel_status`, delta sync `sisa_cuti` tahunan, dan `log_activity` modul `PENYESUAIAN_TIME_OFF`) serta `public.hr_save_reimbursement_adjustment` (12 parameter, khusus `SUPERADMIN`, hitung ulang periode & lock `hr_reimbursement_period_locks`, hitung ulang budget/overbudget terhadap `incentive_reimbursement_limits`, `approval_log` + `log_activity` modul `PENYESUAIAN_REIMBURSEMENT`).
  - Menerapkan migrasi ke project live `qfnlnaaamgbdfpapalvc`, memastikan `GRANT EXECUTE` ke `anon`, `authenticated`, `service_role`, mencatat `20261217_manage_timeoff_reimbursement_adjustment` di `hris_feature_migrations`, serta memverifikasi skenario `INSERT`/`UPDATE` Time Off (`CT`, `CM`, `SDR` Area 2) & Reimbursement (`ENTERTAIN` -> `TRANSPORT`) dalam transaksi `ROLLBACK` (`DRYRUN_ROLLBACK_OK`) tanpa meninggalkan data uji.

- **Sub-Segmen 25C (Frontend `/index.html` — Settings Manajemen Data Time Off & Reimbursement + Posisi Status Pill Mobile)**:
  - Memperbarui helper `rhFormatManageTimeOffRow` agar membaca kolom kanonis (`alasan_atasan`, `alasan_hr`, `delegate_name`, `dinas_luar_sakit`, `area_sakit`, `dokumen_path`, `cancel_status`, `cancel_reason`) dan menambahkan helper murni `rhComputeTimeOffDaysInclusive`, `rhBuildTimeOffAdjustPayload`, serta `rhBuildReimbursementAdjustPayload`.
  - Menambahkan guard read-only & bridge `api()` untuk `adminSaveTimeOffAdjustment` (`hr_save_timeoff_adjustment`) dan `adminSaveReimbursementAdjustment` (`hr_save_reimbursement_adjustment`).
  - Menambahkan form edit/tambah fleksibel inline `#rkTimeOffAdjustForm` dan `#rkReimAdjustForm` di `#rkp-manage`, tombol `Pilih` di baris tabel & `Ubah Data Ini` pada `openManageTimeOffModal` (termasuk resolusi tautan lampiran signed URL via `resolveEvidenceDisplayUrl` dan `ensureManageSelectOption` untuk karyawan/delegasi non-aktif), sinkronisasi state SDR, serta invalidasi cache Rekap/Insentif setelah simpan.
  - Memindahkan pill status di detail Reimbursement (`buildReimbursementApprovalDetail`), Presensi (`renderAbsenDetail`), dan Time Off (`openCutiDetail`) ke `.det-status-bar` / `.rh-reim-status-bar` dengan posisi statis di dalam `.det-body` / `.rh-reim-detail-body`, serta meniadakan `position: absolute` pada `.det-pill`/`.rh-reim-status-pill` dan `margin-top: -16px` pada `.det-body`.

- **Sub-Segmen 25D (Unit Test & Verifikasi Akhir)**:
  - Menambahkan pengujian regresi Segmen 25 di `/tests/pure-logic.test.mjs` yang mencakup migrasi SQL `20261217`, helper `rhFormatManageTimeOffRow`, `rhComputeTimeOffDaysInclusive`, `rhBuildTimeOffAdjustPayload`, `rhBuildReimbursementAdjustPayload`, wiring API & form `#rkp-manage`, serta penempatan status pill detail persetujuan di luar kotak foto/peta/nota.
  - Memverifikasi `node --check sw.js`, `node --check server.js`, `node --test --test-reporter=spec tests/pure-logic.test.mjs` (`28/28` lulus), `compile_applet`, dan `lint_applet`.

- **Sub-Segmen 25E (Perbaikan Iframe `confirm()` Blocker pada Simpan Penyesuaian & Hapus Data Manajemen Data, Handler Submit Form, Inline Validation Feedback, & Toast Z-Index)**:
  - **Analisa & Root Cause**:
    - Uji langsung RPC live (`hr_save_timeoff_adjustment` dan `hr_save_reimbursement_adjustment`) melalui PostgREST dengan `SET LOCAL ROLE anon` dan token `app_sessions` milik `SUPERADMIN` berhasil `100%` (`INSERT`/`UPDATE` + rollback bersih), sedangkan pengecekan `activity_log` membuktikan klik **`Simpan Penyesuaian`** dari pratinjau aplikasi tidak pernah mengirim request ke Supabase.
    - Penyebab utama: semua handler simpan & hapus di `#rkp-manage` (`adminSaveAttendanceAdjustment`, `adminSaveTimeOffAdjustment`, `adminSaveReimbursementAdjustment`, `adminManageDelete`, `adminManageDeleteSelected`, `adminManageDeleteCheckpointRange`, `adminManageDeleteToday`) memanggil `window.confirm(...)` native sebelum RPC berjalan; di dalam pratinjau iframe / konteks ter-sandbox, dialog native `confirm()` diblokir dan langsung mengembalikan `false` secara diam-diam tanpa pesan error.
    - Selain itu: `#rkTimeOffAdjustForm` dan `#rkReimAdjustForm` belum memiliki delegated `submit` handler pada `#rkp-manage`, CSS `.rk-toast` hanya aktif di `@media (min-width: 1024px)` dengan `z-index: 1200` (di bawah modal), form belum menampilkan banner validasi inline yang memfokuskan field bermasalah, dan penyesuaian tanggal > 400 hari dari rentang filter aktif berpotensi memicu error batas 401 hari saat refresh tabel.
  - **Perbaikan di `/index.html` & `/tests/pure-logic.test.mjs`**:
    - Mengganti seluruh `window.confirm(...)` pada 7 handler `#rkp-manage` dengan modal konfirmasi in-app `rhManageConfirm(...)` (`#rkManageConfirmShade`, `z-index: 10110`, mendukung keyboard `Escape` dan klik backdrop).
    - Menambahkan banner umpan balik inline `.rk-manage-form-msg` (`setManageFormFeedback` + `focusManageField`) di `#rkAttendanceAdjustForm`, `#rkTimeOffAdjustForm`, dan `#rkReimAdjustForm`, delegated `submit` listener pada `#rkp-manage`, helper `applyManageSavedDateRange` (penjaga batas <= 400 hari), serta aturan dasar `.rk-toast` global dengan `z-index: 10120`.
    - Memperluas pengujian regresi Segmen 25 di `/tests/pure-logic.test.mjs` agar memastikan tidak ada lagi pemanggilan `confirm(` native pada handler `#rkp-manage` serta memverifikasi kelengkapan elemen form dan `rhManageConfirm`.

---

### Segmen 26 — Pratinjau PDF Langsung di Antarmuka & Pembaruan Otomatis PWA Tanpa Klik Manual (Selesai)
- **Plan Segmen 26**:
  1. **Analisa Root Cause Pratinjau PDF & Auto-Update PWA**:
     - Lampiran pengajuan Time Off & Reimbursement disimpan di Supabase Storage sebagai object path UUID tanpa ekstensi (`.pdf` tidak selalu ada pada path) dan tabel tidak mengirim MIME, sementara pratinjau sebelumnya mengandalkan `<iframe>` yang tidak dapat merender PDF di mobile PWA/WebView atau langsung menolak format tak berekstensi.
     - Pemeriksaan pembaruan PWA (`rhCheckForAppUpdate`) sebelumnya hanya membandingkan `<meta name="reholz-release">` (dan cooldown 45 detik), sehingga pembaruan `index.html` saat marker rilis & `RH_SW_RELEASE` tidak berubah tidak memicu reload otomatis hingga pengguna menekan **Muat Ulang Aplikasi** secara manual.
  2. **Pratinjau PDF & Media Cerdas Langsung di UI (`/index.html` + `/sw.js`)**:
     - Menambahkan loader `ensurePdfJs()` (`pdfjs-dist@3.11.174` dengan worker + fallback `disableWorker: true`, dan allowlist cache CDN di `/sw.js`) serta `rhRenderPdfInline(...)` untuk merender seluruh halaman PDF ke `<canvas>` HiDPI yang dapat digulir langsung di antarmuka (disertai fallback `<iframe>` + tautan `Buka PDF ↗` bila offline/non-CORS).
     - Menambahkan `rhFetchAttachmentProbe(...)` (`Content-Type` + pengecekan header biner `%PDF-`) dan `rhRenderAttachmentSmart(...)` agar path Storage tanpa ekstensi otomatis mendeteksi PDF vs gambar/audio/video.
     - Menyambungkan `rhRenderAttachmentSmart` ke **seluruh titik pratinjau pengajuan**: Mobile Time Off (`paintMobileTimeOffAttachment`), Mobile & Desktop Reimbursement (`paintReimbursementAttachmentPreview`), Desktop Time Off (`renderDesktopCutiAttachment`), dan Modal Detail Time Off Settings (`openManageTimeOffModal`), lengkap dengan CSS `.rh-pdf-viewer` dan penyesuaian `.is-pdf`.
  3. **Pembaruan Otomatis PWA Berbasis Content-Signature & SW Signal (`/index.html` + `/sw.js`)**:
     - Menandai blok `<style data-rh-app="1">` dan `<script data-rh-app="1">` serta menambahkan `rhExtractHtmlAppSignature(...)` & `rhGetCurrentDocumentAppSignature()` agar setiap perubahan konten aplikasi terdeteksi otomatis meskipun `reholz-release` tetap `v14.20.0-backend-push`.
     - Menurunkan cooldown cek menjadi `8` detik, mengecek saat startup (`1` detik setelah boot), `visibilitychange`, `pageshow`, `focus`, `online`, interval `60` detik saat tab aktif, dan pesan `REHOLZ_SW_UPDATED` dari Service Worker, serta menampung `__rhPendingAutoUpdateTarget` bila kamera/submit sedang aktif dan menjalankannya otomatis melalui `rhFlushPendingAppUpdate()` begitu selesai.
  4. **Unit Test & Verifikasi**: Menambahkan regresi Segmen 26 di `/tests/pure-logic.test.mjs` dan memverifikasi `node --check`, `node --test`, `compile_applet`, dan `lint_applet`.
- **Progress Segmen 26**:
  - `/sw.js`: Mengizinkan cache CDN `pdfjs-dist@3.11.174/` pada `isImmutableCdnAsset` dan mengirim pesan `REHOLZ_SW_UPDATED` ke client aktif saat `activate`, sambil mempertahankan konstanta `RH_SW_RELEASE`, `RH_SHELL_CACHE`, dan `RH_EXPECTED_HTML_RELEASE`.
  - `/index.html`: Menambahkan `ensurePdfJs`, `rhDataUrlToUint8Array`, `rhIsPdfBytes`, `rhFetchAttachmentProbe`, `rhRenderPdfInline`, `rhRenderAttachmentSmart`, CSS `#rh-pdf-viewer-styles`, wiring keempat viewer pengajuan, serta mekanisme auto-update berbasis content-signature (`rhExtractHtmlAppSignature`, `rhGetCurrentDocumentAppSignature`, `rhShouldAutoReloadUpdate`, `rhFlushPendingAppUpdate`, `rhCheckForAppUpdate`).
  - `/tests/pure-logic.test.mjs`: Menambahkan pengujian PDF magic bytes, wiring keempat viewer, kecocokan 1:1 signature DOM vs raw HTML, dan simulasi auto-update tanpa reload loop.

---

### Segmen 27 — Format Tabel Cetak Reimbursement, Penyesuaian Slip PDF Insentif (Non-Hybrid/WFA vs Hybrid/WFA), Foto Profil Pengaju Desktop, & Lampiran Mobile di Atas (Tersembunyi Jika Kosong) (Selesai)
- **Plan Segmen 27**:
  1. **Analisa & Sinkronisasi Rumus/Backend (`/database/migrations/20261218_reimburse_print_wfa_and_profile_photos_sync.sql`)**:
     - Memeriksa seluruh RPC & formula yang terhubung (`hris_incentive_calculate`, `hr_get_reimbursement_recap`, `get_face_photos`, `absensi_to_json`, `cuti_to_json`, `hr_get_pending_reimbursement_approvals`, `rh_get_pending_cancellation_approvals`) pada project live `qfnlnaaamgbdfpapalvc` tanpa mengubah total bayar (`total_amount`) yang sudah berjalan.
     - Menyelaraskan `reimb_by_emp` di `hris_incentive_calculate` dan filter default `hr_get_reimbursement_recap` agar menerima `HYBRID` dan `WFA` (`IN ('HYBRID', 'WFA')`), serta mengekspor field eksplisit `reimbursement_entertain_over_budget_amount` dan `reimbursement_transport_over_budget_amount` (plus limit di `formula.config`) agar slip, Rekap Insentif, BKK, dan Audit tetap sinkron Rp 0 selisih.
     - Menambahkan `facePhotoVer` / `face_photo_ver` dari `karyawan` ke `absensi_to_json`, `cuti_to_json`, `hr_get_pending_reimbursement_approvals`, dan `rh_get_pending_cancellation_approvals`, serta menormalisasi pencocokan `employee_id` di `get_face_photos` (`upper(btrim(...))`).
  2. **Format Tabel Cetak Reimbursement (`printIncentiveReimbursement` di `/index.html`)**:
     - Mengubah output cetak menjadi satu tabel 9 kolom dengan header 3 baris bertingkat (`Nama / NIK` rowspan 3, grup kiri `Entertain` colspan 4 & grup kanan `Transport` colspan 4 -> `Tanggal`, `Deskripsi`, `Jumlah` colspan 2 -> `On Budget`, `Over Budget` per kategori).
     - Mengelompokkan pengajuan `DISETUJUI` per karyawan dengan `rowspan` pada kolom `Nama / NIK`, memasangkan daftar Entertain (kiri) & Transport (kanan) secara kronologis sejajar, menampilkan total `On Budget` & `Over Budget` per kategori pada `<tfoot>`, ringkasan total, serta penandatangan resmi tanpa panduan tambahan.
  3. **Cetak PDF Insentif Per Karyawan & Sinkronisasi Formula (`/index.html`)**:
     - Memperbarui `rhComputeIncentiveRowTotals` dan `rhDiscoverIncentiveAuditSegments` untuk menghitung & mengenali `reimEntertainOverbudget` dan `reimTransportOverbudget` secara terpisah dengan tetap mempertahankan `reimOverbudget` & `total` non-ganda.
     - Memisahkan susunan baris slip cetak `incentiveEmployeePrintPages`:
       - Selain Hybrid & WFA: menghilangkan bagian `Reimbursement` seluruhnya (menyisakan `Uang makan`, `Subsidi Transport`, `Subsidi Pulsa`, `Insentif dinas luar` `- Area 1..4` & `- Area Lain`, `Kompensasi pulang ke keluarga`, `Lain - lain` `- Uang piket` & `- Subsidi ekstra transport`, `Kurang bayar bulan lalu`, `Total`).
       - Karyawan Hybrid / WFA: menghilangkan `- Area 1..4` dan `- Subsidi ekstra transport`, serta menampilkan `Reimbursement` (`- Entertain`, `- Entertain Over Budget`, `- Transport`, `- Transport Over Budget`).
  4. **Foto Profil Pengaju pada Desktop ("Menunggu Persetujuan" & "Notifikasi")**:
     - Mengganti fallback inisial tanpa `data-facenik` pada `openDesktopAttendanceDetail`, menyertakan `facePhotoVer` hasil RPC pada `openDesktopAttendanceDetail`, `openDesktopCutiDetail`, `buildReimbursementApprovalDetail`, dan `aprItem`, menormalisasi pencocokan NIK + konversi URL stabil pada `hydrateDesktopEmployeeFaces`, menambahkan `#rkAttApprovalShade` ke retry `setDeskPhotoNode`, memanggil `hydrateDesktopEmployeeFaces` di `renderAprPage` & `paintUsers`, serta menampilkan foto profil pengaju pada item approval di dropdown Notifikasi Desktop (`deskBuildApprovalItems` & `paintDeskNotifItems`).
  5. **Lampiran Detail Mobile Selalu di Atas & Tersembunyi Bila Tidak Ada Lampiran**:
     - Memindahkan kontainer lampiran `openCutiDetail` (Time Off Mobile) ke bagian paling atas sebelum `.det-body` dan hanya merendernya saat pengajuan memiliki lampiran; menyembunyikan kontainer lampiran kosong pada Mobile Reimbursement (`.rh-reim-evidence-hero.is-compact`) dan Mobile Presensi (`renderAbsenDetail` saat tanpa koordinat & tanpa bukti, atau hanya peta penuh `is-single-map` saat koordinat ada tanpa foto bukti).
  6. **Unit Test & Verifikasi Menyeluruh**: Menambahkan regresi Segmen 27 di `/tests/pure-logic.test.mjs`, mencatat seluruh progres di `/PROGRESS_ANALYSIS.md`, serta memverifikasi `node --check`, `node --test`, `compile_applet`, dan `lint_applet`.

- **Sub-Segmen 27A (Reading & Analisa Awal — Audit Kode Frontend, Test, & Fungsi SQL Live)**:
  - **1. Hasil Pembacaan Cetak Reimbursement (`printIncentiveReimbursement`, `/index.html:31183–31276`) & `hr_get_reimbursement_recap`**:
    - Sebelumnya `printIncentiveReimbursement` merender dua tabel terpisah (ENTERTAIN lalu TRANSPORT) dengan 8 kolom (`Karyawan | Tanggal | Keterangan | Dalam Budget | Over Budget | Nominal | Status | Bukti`), belum memakai 1 tabel 9 kolom berkelompok per `Nama / NIK` dengan split kiri `Entertain` dan kanan `Transport`.
    - `hr_get_reimbursement_recap` sudah mengembalikan `within_budget_amount` dan `over_budget_amount` kronologis per pengajuan, namun filter default (`v_status_filter = ''`) masih membatasi `upper(coalesce(k.job_code, '')) = 'HYBRID'`.
  - **2. Hasil Pembacaan Slip Insentif Per Karyawan (`incentiveEmployeePrintPages`, `rhComputeIncentiveRowTotals`, `rhDiscoverIncentiveAuditSegments`, & SQL Live `hris_incentive_calculate`)**:
    - `hris_incentive_calculate` di database live (`v5`, `incentive_reimbursement_limits`: Entertain Rp1.800.000, Transport Rp1.200.000) sudah mengecualikan Uang Makan & Transport untuk `HYBRID` dan `WFA` (`NOT IN ('HYBRID','WFA')`), tetapi CTE `reimb_by_emp` masih memfilter `upper(coalesce(e.job_code,''))='HYBRID'` dan baru mengembalikan `reimbursement_over_budget_amount` gabungan tanpa rincian overbudget Entertain vs Transport.
    - `incentiveEmployeePrintPages` (`30633–30652`) sebelumnya merender seluruh 19 baris secara seragam untuk semua `job_code`, sehingga Non-Hybrid/WFA masih menampilkan bagian `Reimbursement` dan Hybrid/WFA masih menampilkan `Area 1..4`, `- Subsidi ekstra transport`, serta `- Overbudget` gabungan.
    - Audit & BKK (`rhComputeIncentiveBkkBreakdown`, `rhBuildIncentiveAuditData`) menghitung total dari komponen payable (tanpa menggandakan overbudget non-payable), sehingga pemecahan `- Entertain Over Budget` & `- Transport Over Budget` pada slip tetap menjaga `Total` sinkron Rp 0 selisih terhadap Rekap Insentif, BKK, dan Audit.
  - **3. Hasil Pembacaan Foto Profil Pengaju Desktop (`openDesktopAttendanceDetail`, `openDesktopCutiDetail`, `paintMyApprovalsPage`, `renderAprPage`, `paintDeskNotifItems`, `hydrateDesktopEmployeeFaces`, & SQL Live)**:
    - RPC live `absensi_to_json`, `cuti_to_json`, `hr_get_pending_reimbursement_approvals`, dan `rh_get_pending_cancellation_approvals` tidak menyertakan `facePhotoVer`/`face_photo_ver`, padahal seluruh karyawan berfoto pada live DB memiliki `face_photo_ver = 2` dan `RHMediaCache.get(nik, ver)` memeriksa kecocokan persis `c.ver !== ver` (berbeda dengan cache hit saat `ver=2`).
    - `openDesktopAttendanceDetail` (`27946, 27975`) merender `.rk-att-avatar-fallback` tanpa `data-facenik` setiap kali `empFind(nik)` kosong (selalu terjadi pada approver non-admin) dan memanggil `hydrateFaces()` alih-alih `hydrateDesktopEmployeeFaces(shade)`.
    - `deskBuildApprovalItems` & `paintDeskNotifItems` (`32587–32681`) hanya merender ikon jenis dokumen tanpa avatar `[data-facenik]` pengaju dan tidak memanggil `hydrateDesktopEmployeeFaces`.
    - `hydrateDesktopEmployeeFaces` (`25802–25857`) tidak menormalisasi huruf besar/kecil NIK dan belum memanggil `rhPhotoStableValue` untuk mengonversi URL bertanda tangan sementara menjadi cache stabil seperti pada jalur Mobile.
  - **4. Hasil Pembacaan Lampiran Detail Pengajuan Mobile (`openCutiDetail`, `buildReimbursementApprovalDetail`, `renderAbsenDetail`)**:
    - Mobile Time Off (`openCutiDetail`, `17160–17167`): `attachmentMarkup` sebelumnya diletakkan di bagian paling bawah `.det-body` (setelah tombol/pembatalan) dan `#cdetFilePreview` menampilkan kotak pesan `"Tidak ada lampiran pada pengajuan ini."` saat kosong.
    - Mobile Reimbursement (`buildReimbursementApprovalDetail`, `18747`): `.rh-reim-evidence-hero.is-compact` masih tampil di mobile saat tidak ada lampiran.
    - Mobile Presensi (`renderAbsenDetail`, `19096–19102`): saat koordinat GPS ada tetapi foto bukti kosong, slot kanan tetap kosong; saat koordinat & foto bukti sama-sama kosong, `.det-hero.is-status-only` tetap menampilkan `"Foto bukti tidak tersedia."`.

- **Sub-Segmen 27B (Backend SQL Migration & Verifikasi Database Live `20261218_reimburse_print_wfa_and_profile_photos_sync.sql`)**:
  - **File Migration**: Membuat `/database/migrations/20261218_reimburse_print_wfa_and_profile_photos_sync.sql` dan men-deploy ke project Supabase live (`HTTP 201`), tercatat pada tabel `public.hris_feature_migrations` (`mig_key = '20261218_reimburse_print_wfa_and_profile_photos_sync'`).
  - **Perubahan Fungsi & Verifikasi Live**:
    1. `public.hris_incentive_calculate`: CTE `reimb_by_emp` menerima `HYBRID` & `WFA`, mengekspor field per-record `reimbursement_entertain_over_budget_amount` & `reimbursement_transport_over_budget_amount`, dan menyertakan `reimbursement_entertain_limit` (`1800000`) & `reimbursement_transport_limit` (`1200000`) pada `formula.config`. Hasil verifikasi live (`2026-11-21` s/d `2026-12-20`, `NULL`): `rec_count = 27`, `with_ob_keys = 27`, mencakup baris `HYBRID` dan `WFA` tanpa selisih komponen bayar.
    2. `public.hr_get_reimbursement_recap`, `public.hr_get_pending_reimbursement_tracking`, `public.process_reimbursement_approval`: Menyamakan cakupan `job_code IN ('HYBRID', 'WFA')`.
    3. `public.absensi_to_json`, `public.cuti_to_json`, `public.hr_get_pending_reimbursement_approvals`, `public.rh_get_pending_cancellation_approvals`, `public.get_face_photos`: Menyertakan `facePhotoVer` / `face_photo_ver` dari tabel `karyawan` (`abs_fpv = 2`, `cuti_fpv = 2` terverifikasi live) dan menormalisasi pencocokan `upper(btrim(employee_id))`.

- **Sub-Segmen 27C (Cetak Reimbursement 9 Kolom, Slip PDF Insentif Non-Hybrid/WFA vs Hybrid/WFA, & Sinkronisasi Formula)**:
  - `rhComputeIncentiveRowTotals` & `rhDiscoverIncentiveAuditSegments` & `rhBuildIncentiveAuditView` (`/index.html`):
    - Menambahkan perhitungan `reimEntertainOverbudget` dan `reimTransportOverbudget` berbasis field backend eksplisit (dengan fallback batas `reimbursement_entertain_limit` / `reimbursement_transport_limit`), menjaga `reimOverbudget` dan `total` tetap sinkron Rp 0 selisih tanpa menggandakan nominal non-payable ke total insentif.
    - Mendaftarkan field overbudget & limit baru ke `knownRowKeys` Audit Insentif agar tidak memicu kolom dinamis `DYN:*` dan memperbarui keterangan Audit Entertain/Transport.
  - `incentiveEmployeePrintPages` (`/index.html`):
    - Karyawan selain `HYBRID` & `WFA` tidak lagi merender bagian `Reimbursement` (`Uang makan`, `Subsidi Transport`, `Subsidi Pulsa`, `Insentif dinas luar` `- Area 1..4` & `- Area Lain`, `Kompensasi pulang ke keluarga`, `Lain - lain` `- Uang piket` & `- Subsidi ekstra transport`, `Kurang bayar bulan lalu`, `Total`).
    - Karyawan `HYBRID` / `WFA` tidak lagi merender `- Area 1..4` maupun `- Subsidi ekstra transport`, serta merender `- Area Lain` dan bagian `Reimbursement` (`- Entertain`, `- Entertain Over Budget`, `- Transport`, `- Transport Over Budget`).
  - `rhBuildReimbursementPrintModel` & `printIncentiveReimbursement` (`/index.html`):
    - Mengganti dua tabel terpisah menjadi 1 tabel 9 kolom (`Nama / NIK` rowspan 3, grup `Entertain` & `Transport` colspan 4 -> `Tanggal`, `Deskripsi`, `Jumlah` colspan 2 -> `On Budget`, `Over Budget`).
    - Mengelompokkan item disetujui per karyawan (`rowspan` `Nama / NIK`), mengurutkan kronologis sejajar Entertain (kiri) & Transport (kanan) dengan padding sel kosong rapi, menjumlahkan total kolom `On Budget` & `Over Budget` per kategori pada `<tfoot>`, tanpa teks panduan berlebih.

- **Sub-Segmen 27D (Foto Profil Pengaju Desktop & Penempatan Lampiran Mobile di Atas / Tersembunyi Bila Kosong)**:
  - **Foto Profil Pengaju Desktop (`/index.html`)**:
    - `hydrateDesktopEmployeeFaces` & `setDeskPhotoNode`: Menormalkan NIK case-insensitive, memeriksa fallback `DATA.faceVer` / cache bila `data-facever` = `0`, mengonversi signed URL via `rhPhotoStableValue`, dan menambahkan `#rkAttApprovalShade` serta `#rkNotifPanel` ke target retry.
    - `openDesktopAttendanceDetail` & `openDesktopCutiDetail`: Selalu membentuk `requesterObj` dengan `empAvatarMarkup(..., false)` walau `empFind` null (termasuk memakai `facePhotoVer` dari hasil RPC / `DATA.faceVer`), serta memanggil `hydrateDesktopEmployeeFaces`.
    - `deskBuildApprovalItems`, `paintDeskNotifItems`, `renderAprPage`, & `paintUsers`: Menyertakan `nik`/`nama`/`faceVer` pada item persetujuan dropdown Notifikasi Desktop dengan avatar `.rk-ava.rk-notif-ava` dan memanggil `hydrateDesktopEmployeeFaces`.
  - **Lampiran Detail Mobile Selalu di Atas & Disembunyikan Bila Kosong (`/index.html`)**:
    - Mobile Time Off (`openCutiDetail` & `paintMobileTimeOffAttachment`): Kontainer lampiran `.rh-cuti-evidence-hero` dirender di atas `.det-body` hanya bila pengajuan memiliki lampiran, tanpa kotak teks `"Tidak ada lampiran pada pengajuan ini."`, dan tetap mendukung pratinjau PDF inline.
    - Mobile Reimbursement (`paintReimbursementAttachmentPreview` & CSS `body:not(.rh-desk-on) .rh-reim-evidence-hero.is-compact`): Kontainer bukti tersembunyi otomatis di tampilan mobile saat tidak ada lampiran, sambil mempertahankan layout 2 kolom Desktop.
    - Mobile Presensi (`renderAbsenDetail` & CSS `.det-hero.is-single-map`): Peta tampil penuh bila koordinat ada tanpa foto bukti, dan blok `.det-hero` dihilangkan sepenuhnya (`hero = ''`) saat koordinat maupun foto bukti sama-sama kosong.

- **Sub-Segmen 27E (Unit Test, Audit Akhir, & Verifikasi Build/Lint)**:
  - Memperbarui `/tests/pure-logic.test.mjs` untuk pengujian Segmen 27 lengkap (migration SQL `20261218`, `rhBuildReimbursementPrintModel` 9 kolom, perbandingan slip `HYBRID`/`WFA` vs non-Hybrid/WFA + konsistensi total `Rp 0` selisih + Audit `DYN:*` bersih, foto profil desktop, dan penempatan/penyembunyian lampiran mobile).
  - Status Segmen 27: Selesai terverifikasi.

---

### Segmen 28 — Komponen Slip PDF Insentif Fleksibel per Karyawan, Dropdown Pencarian Karyawan Global, Pemisahan Aturan Baku vs Kelayakan Penerima, Dashboard Total Karyawan Aktif, UI Clean, & Jaminan Auto-Update PWA (Selesai)
- **Plan Segmen 28**:
  1. **Analisa Menyeluruh & Pencatatan Progres (`Sub-Segmen 28A`)**:
     - Mengaudit seluruh RPC backend (`hris_incentive_calculate`, `hr_get_app_rules`, `hr_save_app_rules`, `hr_get_incentive_formula`, `hr_save_incentive_formula`, serta 7 RPC Reimbursement), struktur `RH_WORK_RULES` (`rh_app_rules`), `incentiveEmployeePrintPages`, ke-23+ dropdown pemilihan karyawan (Mobile & Desktop), perhitungan kartu KPI Dashboard, elemen panduan/catatan UI, dan cakupan sidik jari auto-update PWA (`/index.html`, `/sw.js`, `/server.js`).
  2. **Backend SQL Migration & Verifikasi Database Live (`Sub-Segmen 28B`, `/database/migrations/20261219_flexible_incentive_rules_and_pdf_settings.sql`)**:
     - Membuat helper SQL `public.rh_inc_component_eligible(...)` dan `public.rh_inc_job_in_list(...)` yang membaca `incentiveComponentRules` pada `public.rh_app_rules` dengan perilaku default identik agar tidak mengubah nominal eksisting tanpa perubahan pengaturan.
     - Memperbarui `public.hris_incentive_calculate` serta ketujuh RPC Reimbursement (`hr_get_my_reimbursement_balance`, `hr_get_my_reimbursement_requests`, `hr_submit_reimbursement_request`, `hr_get_reimbursement_recap`, `hr_get_pending_reimbursement_tracking`, `hr_get_pending_reimbursement_approvals`, `process_reimbursement_approval`) dan `hr_save_incentive_formula` agar pemisahan **Aturan Baku** vs **Kelayakan Penerima** berjalan penuh hingga server, lalu men-deploy dan memverifikasi lewat skenario uji `ROLLBACK` + perhitungan riil `2026-11-21` s/d `2026-12-20`.
  3. **Dropdown Pencarian Karyawan di Semua Titik & UI Clean (`Sub-Segmen 28C`)**:
     - Membangun widget progresif `.rh-sselect` (`rhFilterSearchSelectOptions`, `rhEnhanceSearchableSelect`, `rhSyncSearchableSelect`) lengkap dengan kolom ketik pencarian (`<input type="search">`), sinkronisasi otomatis nilai terprogram (`HTMLSelectElement.prototype` value descriptor + `MutationObserver`), dan navigasi keyboard, lalu memasangkannya ke **seluruh 23+ dropdown karyawan** (Mobile & Desktop) dan seluruh pemilih karyawan baru di Settings.
  4. **Pemisahan Aturan Baku vs Kelayakan Komponen & Pengaturan Komponen Slip PDF Per Karyawan (`Sub-Segmen 28D`)**:
     - Memisahkan **Aturan Baku & Tarif** (di `Formula`) dari **Kelayakan Penerima per Komponen** (`MEAL`, `TRANSPORT`, `PHONE`, `OUTSIDE`, `EXTRA_TRANSPORT`, `FAMILY_TRIP`, `PIKET`, `REIMBURSEMENT` beserta mode `Semua kecuali...` / `Hanya yang dipilih`, daftar kode jabatan, opsi khusus Sabtu/OB/cabang asal, dan pengecualian/penambahan per individu karyawan) yang disimpan terpadu di `rh_app_rules` dan disinkronkan ke Audit, Rekap Insentif, BKK, Reimbursement, serta Slip PDF.
     - Menambahkan tab pengaturan **Komponen Slip PDF** di `#rkp-incentive-settings` untuk mengatur komponen mana yang tampil atau tersembunyi di Cetak PDF Insentif per karyawan (`incentivePdfComponents`), menyembunyikan header grup yang seluruh sub-itemnya dimatikan, menjaga baris `Total` tetap sinkron Rp 0 selisih terhadap komponen bayar, dan menjaga UI tetap bersih tanpa catatan/panduan berlebih.
  5. **Dashboard `Total Karyawan Aktif`, Audit UI Clean, Jaminan Auto-Update PWA Total, & Pengujian (`Sub-Segmen 28E`)**:
     - Memperbarui Dashboard agar menampilkan kartu **`Total Karyawan Aktif`** (memfilter `rhIsActiveEmployee(emp)`) dan menyinkronkan kartu sebaran tenaga kerja aktif sementara tetap menjaga data non-aktif untuk hitungan mutasi/keluar.
     - Menutup celah sidik jari PWA dengan memberi atribut `data-rh-app="1"` pada **seluruh** blok `<style>` dan `<script>` inline di `/index.html`, memperkuat `Cache-Control: no-store` di `/server.js`, menyinkronkan rilis `v14.21.0-flex-incentive` & `v99-flex-incentive-pwa`, menulis unit test lengkap di `/tests/pure-logic.test.mjs`, serta memverifikasi `compile_applet`, `lint_applet`, dan `node --test`.

- **Sub-Segmen 28A (Reading & Analisa Menyeluruh — Audit Kode Frontend, Backend SQL, Dropdown, & Celah PWA)**:
  - **1. Hasil Pembacaan Cetak PDF Insentif (`incentiveEmployeePrintPages`, `/index.html:30633–30720`)**:
    - Sebelumnya logika tampilan baris slip cetak hanya bercabang dua secara paten di kode berdasarkan `jobCode` (`HYBRID`/`WFA` vs lainnya), belum bisa dikustomisasi per individu karyawan melalui Settings.
    - Pemisahan yang diperlukan: konfigurasi `incentivePdfComponents` pada `rh_app_rules` dengan 16 kunci komponen slip (`meal`, `transport`, `phone`, `area1..4`, `areaLain`, `familyTrip`, `picket`, `extraTransport`, `reimEntertain`, `reimEntertainOverbudget`, `reimTransport`, `reimTransportOverbudget`, `underpayment`) beserta fallback default sesuai kelompok kerja saat karyawan belum dikustomisasi, serta penyembunyian otomatis judul seksi kosong (`Insentif dinas luar`, `Lain - lain`, `Reimbursement`) dan pemertahanan baris `Total` tetap akurat.
  - **2. Hasil Pembacaan Aturan Insentif & Backend RPC (`20261218_reimburse_print_wfa_and_profile_photos_sync.sql`, `routine_definitions.sql`, & `/index.html:4700–5860, 7015–7700, 30350–30620`)**:
    - Di backend `hris_incentive_calculate` dan `hr_get_my_reimbursement_*` / `hr_submit_reimbursement_request` / `hr_get_reimbursement_recap` / `hr_get_pending_reimbursement_*` / `process_reimbursement_approval`, aturan kelayakan masih bercampur secara hardcode dengan tarif:
      - `meal_eligible` & `transport_eligible` mematenkan `job_code NOT IN ('HYBRID','WFA')`;
      - Uang Makan Sabtu mematenkan `job_code IN ('SS','SM','PM')` & OB meal `job_code = 'OB'`;
      - Ekstra Transport mematenkan `job_code = 'PM'` + `branch <> 'PASURUAN'`;
      - Reimbursement mematenkan `job_code IN ('HYBRID','WFA')` + pengecualian `SUPERADMIN`.
    - Di sisi UI Reimbursement (`rhReimbursementCanSubmitUser`) dan Ekstra Transport (`rhEnrichIncentiveExtraTransport`) serta `rhComputeIncentiveRowTotals` / `rhBuildIncentiveAuditView` juga masih mengulang aturan hardcoded tersebut.
    - Karena `hr_get_app_rules` terbuka untuk semua karyawan yang terautentikasi (`hr_save_app_rules` khusus `SUPERADMIN`), menyimpan `incentiveComponentRules` dan `incentivePdfComponents` di `rh_app_rules` memungkinkan sinkronisasi instan antara UI Settings, Portal Mobile/Desktop Reimbursement, Kalkulasi SQL, Rekap, BKK, Audit, dan Slip PDF.
  - **3. Hasil Pembacaan Seluruh Dropdown Pemilihan Karyawan (`index.html`)**:
    - Teridentifikasi **23** `<select>` pemilihan karyawan yang belum memiliki input ketik pencarian: `#ctDelegate`, `#admKaryawan`, `#kAtasan` (Mobile); `#rkDelDelegator`, `#rkDelDelegate`, `#rkManageEmployee`, `#rkAdjustEmployee`, `#rkToAdjustEmployee`, `#rkToAdjustDelegate`, `#rkReimAdjustEmployee`, `#edManager`, `#rkAttLiveEmpFilter`, `#rkTorDelegate`, `#rkPfNik`, `#rkSigScope`, `#rkSigPreparedBy`, `#rkSigApprovedBy`, `#rkSigRecapPreparedBy`, `#rkSigRecapApprovedBy`, `#rkIncExclusionEmployee`, `#rkIncEmpNik`, `#rkUnderpaymentNik`, `#rkIncAuditNik` (Desktop) — ditambah pemilih karyawan baru pada Settings PDF & Kelayakan Komponen.
  - **4. Hasil Pembacaan Dashboard Total Karyawan (`paintDash` & `renderDash`, `/index.html:24497–24520, 25232–25265`) & Clean UI**:
    - `dashCache.employeeList` berisi karyawan `AKTIF` maupun `NONAKTIF` (dibutuhkan oleh `dashMovementForPeriod` untuk menghitung karyawan keluar/resign). Kartu statistik utama & keempat kartu sebaran di `paintDash` / `renderDash` masih membaca `list.length` mentah (`Total Karyawan`) alih-alih menyaring `status_akun === 'AKTIF'` (`Total Karyawan Aktif`).
    - Badge `HYBRID & SUPERADMIN` pada batas reimbursement juga perlu diperbarui mengikuti status aturan fleksibel, dan tampilan baru di Settings dirancang bersih tanpa catatan panduan yang tidak perlu.
  - **5. Hasil Pembacaan Mekanisme Auto-Update PWA (`/index.html`, `/sw.js`, `/server.js`)**:
    - Ditemukan celah nyata: dari **61** blok `<style>` / `<script>` pada `/index.html`, baru **8** blok yang memiliki atribut `data-rh-app="1"`, sementara **53** blok `<style id="...">` lain tidak memiliki `data-rh-app="1"`, dan `server.js` masih memakai `Cache-Control: no-cache` tanpa `no-store` untuk `/index.html`, `/sw.js`, dan `/manifest.webmanifest`. Memberi `data-rh-app="1"` pada **seluruh** blok `<style>` dan `<script>` inline di `/index.html` serta menambahkan test verifikasi otomatis di `tests/pure-logic.test.mjs` memastikan **setiap** perubahan CSS/JS/konfigurasi sekecil apa pun mengubah hash `rhExtractHtmlAppSignature` secara deterministik dan memicu auto-update PWA + reload mulus.

- **Sub-Segmen 28B (Backend SQL Migration `/database/migrations/20261219_flexible_incentive_rules_and_pdf_settings.sql` & Verifikasi Live Database)**:
  - **File Migration & Deploy Live**: Membuat `/database/migrations/20261219_flexible_incentive_rules_and_pdf_settings.sql` dan menerapkannya ke project live `qfnlnaaamgbdfpapalvc` (`hris_feature_migrations.migration_key = '20261219_flexible_incentive_rules_and_pdf_settings'`).
  - **Fungsi SQL Baru & Diperbarui**:
    1. Menambahkan helper murni `public.rh_inc_json_text_array`, `public.rh_inc_component_list`, dan `public.rh_inc_component_eligible` yang membaca `rh_app_rules.rules->'incentiveComponentRules'` untuk memeriksa kelayakan komponen `MEAL`, `TRANSPORT`, `PHONE`, `OUTSIDE`, `EXTRA_TRANSPORT`, `FAMILY_TRIP`, `PIKET`, dan `REIMBURSEMENT` berdasarkan mode (`ALL_EXCEPT` / `ONLY_SELECTED`), daftar kode jabatan, cabang asal (`excludeHomeBranches`), pengecualian/inklusi individu karyawan (`excludeEmployees` / `includeEmployees`), serta fallback default identik dengan kebijakan eksisting.
    2. Memperbarui `public.hris_incentive_calculate` agar memisahkan **Aturan Baku** (tarif & ambang formula) dari **Kelayakan Penerima** berbasis `rh_inc_component_eligible` & `rh_inc_component_list` (`saturdayJobCodes`, `obMealJobCodes`, `targetBranches`), sekaligus tetap menghormati pengecualian per karyawan pada `incentive_employee_exclusions` dan menyertakan `component_rules` pada keluaran `formula.config`.
    3. Memperbarui ketujuh RPC Reimbursement plus upload bukti (`hr_get_my_reimbursement_balance`, `hr_get_my_reimbursement_requests`, `authorize_reimbursement_attachment_upload`, `hr_submit_reimbursement_request`, `hr_get_pending_reimbursement_approvals`, `hr_get_reimbursement_recap`, `hr_get_pending_reimbursement_tracking`, `process_reimbursement_approval`) agar konsisten mengikuti `rh_inc_component_eligible(..., 'REIMBURSEMENT', ...)` alih-alih hardcode `HYBRID`/`WFA`.
  - **Hasil Verifikasi Live**:
    - Uji perbandingan periode `2026-11-21` s/d `2026-12-20` sebelum vs sesudah migrasi: `22` karyawan, total identik `Rp 12.663.886`, **`DIFFS: []` (Rp 0 selisih)**.
    - Uji helper `rh_inc_component_eligible` memverifikasi default (`HYBRID MEAL = false`, `STAFF MEAL = true`) sekaligus kelayakan dinamis (`unlocked_hybrid_meal = true`, `unlocked_staff_reimb = true`, `included_hybrid_meal = true`, `excluded_staff_meal = false`).

- **Sub-Segmen 28C (Dropdown Pencarian Karyawan Global & Helper Inti `/index.html`)**:
  - **Helper Murni Baru**: Menambahkan `RH_INCENTIVE_JOB_CODES`, `RH_INCENTIVE_COMPONENT_DEFS`, `rhDefaultIncentiveComponentRules`, `rhNormalizeIncentiveComponentRules`, `rhResolveIncentiveComponentEligible`, `RH_PDF_SLIP_COMPONENTS`, `rhDefaultIncentivePdfComponents`, `rhNormalizeIncentivePdfComponents`, `rhDefaultPdfComponentsForJob`, `rhResolveEmployeePdfComponents`, `rhIsActiveEmployee`, dan `rhFilterSearchSelectOptions`, serta menggabungkannya ke `rhDefaultWorkRules` & `rhNormalizeWorkRules` (`rh_app_rules`).
  - **Dropdown Pencarian Karyawan (`rhEnhanceSearchableSelect`, `rhSyncSearchableSelect`, `rhRefreshAllSearchableSelects`)**: Mengubah **seluruh 24 dropdown pemilihan karyawan** (Mobile & Desktop, termasuk `#ctDelegate`, `#admKaryawan`, `#kAtasan`, `#rkDelDelegator`, `#rkDelDelegate`, `#rkManageEmployee`, `#rkAdjustEmployee`, `#rkToAdjustEmployee`, `#rkToAdjustDelegate`, `#rkReimAdjustEmployee`, `#edManager`, `#rkAttLiveEmpFilter`, `#rkTorDelegate`, `#rkPfNik`, `#rkSigScope`, `#rkSigPreparedBy`, `#rkSigApprovedBy`, `#rkSigRecapPreparedBy`, `#rkSigRecapApprovedBy`, `#rkIncExclusionEmployee`, `#rkIncEmpNik`, `#rkUnderpaymentNik`, `#rkIncAuditNik`, `#rkPdfCompEmployee`, serta selector dinamis di Settings Kelayakan Komponen) agar memiliki input ketik pencarian real-time, sinkronisasi nilai otomatis (`MutationObserver` + hook descriptor `HTMLSelectElement.prototype.value`), dan navigasi keyboard tanpa memutus handler `change` eksisting.

- **Sub-Segmen 28D (Pemisahan Aturan Baku vs Kelayakan Komponen & Pengaturan Komponen Slip PDF Per Karyawan)**:
  - **Sinkronisasi Kalkulasi, Audit, Ekstra Transport, & Reimbursement (`/index.html`)**: Memperbarui `rhReimbursementCanSubmitUser`, `rhEnrichIncentiveExtraTransport`, `rhComputeIncentiveRowTotals` (tetap menjaga tanda tangan `rhComputeIncentiveRowTotals(row, formula)` + dukungan argumen ke-3 `componentRules`), `rhFormatAuditReason`, dan `rhBuildIncentiveAuditView` agar membaca `incentiveComponentRules` yang sama dengan backend SQL `20261219`.
  - **UI Pengaturan Formula & Kelayakan (`renderIncentiveFormulaPage`, `paintIncentiveComponentEligibilityGrid`, `paintFormulaSummaryMatrix`, `saveIncentiveFormula`, `renderIncentiveLimitsPage`)**: Memisahkan panel **Aturan Baku & Gerbang Perhitungan / Nominal & Ambang** dari panel **Kelayakan Penerima per Komponen** (`MEAL`, `TRANSPORT`, `PHONE`, `OUTSIDE`, `EXTRA_TRANSPORT`, `FAMILY_TRIP`, `PIKET`, `REIMBURSEMENT`, mode `ALL_EXCEPT` / `ONLY_SELECTED`, `saturdayJobCodes`, `obMealJobCodes`, `excludeHomeBranches`, `targetBranches`, `allowSuperadmin`, serta daftar karyawan khusus dengan dropdown pencarian) dan ringkasan matriks per kode jabatan, menyimpan sinkron ke `hr_save_incentive_formula` + `rhWorkRules.save`.
  - **UI Tab `Komponen Slip PDF` & Cetak Slip (`#rkp-incentive-pdf`, `renderIncentivePdfSettingsPage`, `incentiveEmployeePrintPages`, `printIncentiveEmployeeRecap`)**: Menambahkan tab baru di Settings untuk mengatur 16 komponen slip PDF per karyawan (`incentivePdfComponents`), menyembunyikan otomatis header kelompok (`Insentif dinas luar`, `Lain - lain`, `Reimbursement`) ketika seluruh item di bawahnya dinonaktifkan, dan menjaga baris **`Total`** tetap akurat sesuai total insentif yang dibayarkan.

- **Sub-Segmen 28E (Dashboard `Total Karyawan Aktif`, Clean UI, Auto-Update PWA Total, & Verifikasi Akhir)**:
  - **Dashboard KPI Aktif (`renderDash` & `paintDash`)**: Mengubah kartu `Total Karyawan` menjadi **`Total Karyawan Aktif`** (sublabel `Karyawan berstatus aktif`) menggunakan filter `rhIsActiveEmployee`, dan menyinkronkan keempat kartu sebaran (`Status Karyawan`, `Masa Kerja`, `Level Jabatan`, `Gender`) ke populasi aktif, sambil mempertahankan `dashCache.employeeList` utuh untuk histori pergerakan/resign (`dashMovementForPeriod`).
  - **Clean UI & Jaminan Auto-Update PWA Total (`/index.html`, `/sw.js`, `/server.js`)**: Membersihkan catatan/panduan berlebih, menandai **seluruh** blok `<style>` dan `<script>` inline di `/index.html` dengan `data-rh-app="1"` sehingga perubahan HTML/CSS/JS sekecil apa pun mengubah hash `rhExtractHtmlAppSignature` dan memicu auto-reload mulus, memperkuat header `Cache-Control: no-cache, no-store, must-revalidate` + `Pragma: no-cache` + `Expires: 0` di `/server.js`, dan memperbarui rilis ke **`v14.21.0-flex-incentive` / `sw.js?v=99` (`v99-flex-incentive-pwa`)**.
  - **Verifikasi**: `node --check sw.js`, `node --check server.js`, `node --test tests/pure-logic.test.mjs`, `compile_applet`, `lint_applet`, dan uji HTTP server lokal terverifikasi lolos.

---

### Segmen 29 — Perbaikan Akar Masalah Loading Splash Berputar Tanpa Henti Pasca-Update (`v14.21.1` / `sw.js?v=100`) (Selesai)
- **Plan Segmen 29**:
  1. **Analisa / Reading Akar Masalah (`Sub-Segmen 29A`)**: Menelusuri alur startup (`<script type="module" data-rh-app="1">`, `startSearchSelectObserver()`, `rhRefreshAllSearchableSelects()`, `rhSyncSearchableSelect()`, `bootApp()`, `runReleaseUpgradeGate()`, `prepareInitialAssets()`, dan `setPrepProgress()`) untuk menemukan penyebab aplikasi terjebak di layar splash berputar tanpa batas setelah pembaruan `v14.21.0`.
  2. **Perbaikan Sinkron & Non-Looping (`Sub-Segmen 29B`)**: Menghentikan loop mikrotask `MutationObserver`, mengamankan idempotensi `rhSyncSearchableSelect()`, menambahkan guard re-entrancy + `takeRecords()`, memperketat filter mutasi hanya untuk elemen `SELECT` sasaran baru, menjadwalkan refresh secara asinkron (`setTimeout(..., 0)`), menyelaraskan `<meta name="app-release">`, serta merilis `v14.21.1-flex-incentive` / `sw.js?v=100`.
  3. **Regresi & Verifikasi (`Sub-Segmen 29C`)**: Menambahkan simulasi DOM `MutationObserver` terotomasi di `/tests/pure-logic.test.mjs` dan memverifikasi build, lint, sintaks, serta server lokal HTTP 200.

- **Sub-Segmen 29A (Reading & Analisa Akar Masalah Infinite Spinner)**:
  - **Penyebab Pasti**:
    1. Pada Segmen 28, `startSearchSelectObserver()` (`/index.html`) memasang `MutationObserver` (`bodyMo`) pada `document.body` (`{ childList: true, subtree: true }`) yang langsung memicu `rhRefreshAllSearchableSelects()` **secara sinkron** setiap kali ada `muts[i].addedNodes.length > 0`.
    2. Setiap pemanggilan `rhRefreshAllSearchableSelects()` mengeksekusi `rhEnhanceSearchableSelect()` -> `rhSyncSearchableSelect(sel)`, dan di dalamnya menjalankan `ui.btnText.textContent = labelText;` tanpa memeriksa apakah teksnya sudah sama. Dalam standar DOM browser, pengisian properti `.textContent` pada elemen yang sudah berisi teks selalu menghapus node lama dan menyisipkan node `Text` baru (`addedNodes: [Text]`).
    3. Saat aplikasi mulai berjalan (`bootApp()` -> `runReleaseUpgradeGate()` / `prepareInitialAssets()` -> `setPrepProgress()` / `setSplash()`), pembaruan teks `#splashTxt` memicu `bodyMo` -> `rhSyncSearchableSelect` menulis ulang `.textContent` -> menyisipkan node `Text` baru di dalam `document.body` -> memicu ulang mikrotask `bodyMo` **tanpa henti**.
    4. Karena callback `MutationObserver` berjalan pada antrean **mikrotask** sebelum makrotask (`setTimeout`, `Promise.race`, termasuk timer pengaman 9 detik `s-splash`), benang utama JavaScript terkunci 100% sementara animasi putar CSS `@keyframes spin` tetap berjalan di compositor GPU — membuat aplikasi seolah berputar selamanya dan tidak pernah membuka layar login maupun beranda.

- **Sub-Segmen 29B (Implementasi Perbaikan di `/index.html` & `/sw.js`)**:
  - `rhSyncSearchableSelect` (`/index.html`): Menambahkan pengecekan nilai sebelum mutasi DOM (`if (ui.btnText.textContent !== labelText)`, `classList.contains('is-empty') !== isEmpty`, `ui.btn.disabled !== isDis`, `ui.wrap.classList.contains('is-disabled') !== isDis`) agar bersifat idempoten dan tidak memicu node `Text` baru bila label tidak berubah.
  - `rhRefreshAllSearchableSelects` (`/index.html`): Menambahkan flag re-entrancy `__rhRefreshingSearchSelects` serta membersihkan catatan mutasi internal (`__rhBodySearchMo.takeRecords()`) pada blok `finally`.
  - `startSearchSelectObserver` (`/index.html`): Mengabaikan seluruh `Text` node (`nodeType !== 1`) serta wrapper `.rh-sselect`, `.rh-sselect-popover`, dan `.rh-sselect-native`; hanya menandai `needs = true` apabila elemen `SELECT` baru yang memang masuk daftar searchable belum memiliki `__rhSearchUI`; dan menjadwalkan pemindaian via `scheduleSearchSelectRefresh()` (`setTimeout(..., 0)`) alih-alih sinkron di callback mikrotask.
  - **Rilis & PWA Update**: Memperbarui `<meta name="reholz-release">`, `<meta name="app-release">`, `RH_HTML_RELEASE`, `RH_DISPLAY_VERSION`, registrasi `./sw.js?v=100`, serta konstanta `sw.js` (`v100-flex-incentive-pwa`, `rehholz-app-shell-v100`, `RH_EXPECTED_HTML_RELEASE = 'v14.21.1-flex-incentive'`).

- **Sub-Segmen 29C (Pengujian & Verifikasi Build)**:
  - Menambahkan skenario regresi Segmen 29 di `/tests/pure-logic.test.mjs` yang mensimulasikan DOM + `MutationObserver` saat `setSplash`/`#splashTxt` diperbarui berulang kali dan saat `<select>` dinamis baru ditambahkan, memastikan nol loop mutasi dan nol penulisan `textContent` berulang.
  - Memverifikasi `node --check sw.js`, `node --check server.js`, `node --test tests/pure-logic.test.mjs`, `compile_applet`, `lint_applet`, dan respon HTTP `200 OK` (`no-store`) dari server lokal.

---

### Segmen 30 — Konsistensi Identitas & Foto Pengaju Reimbursement serta Akses Mobile Console Superadmin `/dashboard` (`v14.22.0` / `sw.js?v=101`) (Selesai)
- **Plan Segmen 30**:
  1. **Analisa & Migrasi Database Supabase (`Sub-Segmen 30A`)**:
     - Memperbarui fungsi RPC PostgreSQL (`hr_get_my_reimbursement_requests`, `admin_get_reimbursement_records`, `hr_get_pending_reimbursement_approvals`, `rh_get_pending_cancellation_approvals`, `hr_get_reimbursement_recap`, `hr_get_pending_reimbursement_tracking`) melalui migrasi `/database/migrations/20261220_reimbursement_identity_and_photo_consistency.sql` agar seluruh endpoint pengajuan, riwayat user, pembatalan, rekap, dan persetujuan Reimbursement mengembalikan kolom identitas karyawan lengkap (`employee_id`, `nik`, `employee_name`, `nama`, `job_code`, `branch`, `approval_line_id`, `approval_line_name`, `manager_approval_by`, `manager_approver_name`, `hr_approval_by`, `hr_approver_name`, status pembatalan, `face_photo_ver`, `facePhotoVer`) tanpa mengubah parameter/return signature maupun melanggar kelayakan `rh_inc_component_eligible` dari migrasi `20261219`.
  2. **Konsistensi Identitas & Foto Pengaju Reimbursement di Sisi User & Approver (`Sub-Segmen 30B`)**:
     - Menambahkan helper murni `rhLookupEmployeeByNik`, `rhResolveFaceVer`, dan `rhEnrichReimbursementRow` di `/index.html` serta menormalkan lookup case-insensitive pada `faceVerOf()` & `hydrateFaces()` (dan tidak menimpa cache foto dengan string kosong bila versi foto > 0 belum kembali dari batch).
     - Menghubungkan pengayaan identitas ke seluruh jalur User & Approver Reimbursement (`loadMyReimbursementRequests`, `loadApprovalQueueCanonical`, `loadReimbursementPage`, `openMobileReimbursementDetail`, `rhResyncReimbursementApproval`, `openApprList`, `buildReimbursementApprovalDetail`, `aprItem`, `openDesktopReimbursementDetail`, `rkResyncReimbursementQueue`, `loadReimbursementRecap`, `deskBuildApprovalItems`) sehingga tidak pernah muncul placeholder `"K"` / `"Karyawan"` / `"—"` / `"Diajukan oleh Karyawan"`, baik saat pengaju membuka riwayatnya maupun saat approver meninjau pengajuan.
  3. **Rute `/dashboard` & Konsol Mobile Khusus SUPERADMIN Tanpa Mengubah Viewport (`Sub-Segmen 30C`)**:
     - Menyediakan `/dashboard/index.html` dan routing Express `/dashboard` (`/server.js`) serta navigasi Service Worker (`/sw.js`) yang memelihara jalur aset relatif (`../?rh_dashboard=1`) dan menjaga `<meta name="viewport">` tetap utuh 100%.
     - Membuka akses `#rhDesk` di layar `< 1024px` secara eksklusif untuk akun dengan peran `SUPERADMIN` saat mengakses rute `/dashboard` (dilengkapi tombol drawer `#rkMenuToggle`, `#rkSideBackdrop`, penutupan drawer otomatis saat memilih menu, dan CSS responsif `@media (max-width: 1023.98px) body.rh-desk-on.rh-mobile-desk`), mengisolasi aturan CSS `#rhDesk` eksisting ke `body.rh-desk-on` agar aplikasi mobile standar `/` tidak berubah satu piksel pun, serta mengembalikan non-`SUPERADMIN` ke antarmuka mobile standar.
  4. **Clean UI, Update Rilis PWA, & Pengujian Terotomasi (`Sub-Segmen 30D` & `30E`)**:
     - Memastikan tidak ada catatan/panduan berlebih yang mengotori antarmuka sambil mempertahankan pesan error, validasi, status kosong, dan indikator versi `#verTxt`.
     - Memperbarui rilis ke `v14.22.0-reim-identity-mobile-superadmin` / `sw.js?v=101`, mendeploy migrasi ke Supabase live `qfnlnaaamgbdfpapalvc`, menambahkan pengujian regresi Segmen 30 di `/tests/pure-logic.test.mjs`, melengkapi laporan progres di `/PROGRESS_ANALYSIS.md`, dan memverifikasi sintaks, unit test, build, lint, serta endpoint server lokal.

- **Sub-Segmen 30A (Migrasi SQL & Deployment Live Supabase `qfnlnaaamgbdfpapalvc`)**:
  - **Root Cause Identitas `"Karyawan"`**: Pemeriksaan live RPC pada `qfnlnaaamgbdfpapalvc` membuktikan `hr_get_my_reimbursement_requests` sebelumnya tidak mengembalikan kolom `employee_id`, `nik`, `employee_name`, `nama`, `face_photo_ver`, maupun nama approver — sehingga tampilan detail Reimbursement (termasuk kasus `RMB-48285CDE1D8B4DF19919` milik `ST 260803` / `CITRA DEVI AFRINAL`) jatuh ke default `"Karyawan"` / `"K"` / `"—"`.
  - **Migrasi `/database/migrations/20261220_reimbursement_identity_and_photo_consistency.sql`**:
    - Memperbarui `hr_get_my_reimbursement_requests`, `admin_get_reimbursement_records`, `hr_get_pending_reimbursement_approvals`, `rh_get_pending_cancellation_approvals`, `hr_get_reimbursement_recap`, dan `hr_get_pending_reimbursement_tracking` dengan left-join ke `karyawan` untuk pengaju (`req`), `approval_line` (`al`), `manager_approval_by` (`mgr`), dan `hr_approval_by` (`hr`), menyertakan `face_photo_ver`, `facePhotoVer`, `approval_line_name`, `manager_approver_name`, `hr_approver_name`, dan mempertahankan penuh logika `rh_inc_component_eligible`.
    - Terverifikasi live di Supabase `qfnlnaaamgbdfpapalvc` dalam transaksi pengujian (`BEGIN ... ROLLBACK`): `hr_get_my_reimbursement_requests` pada akun `ST 260803` mengembalikan `RMB-48285CDE1D8B4DF19919` lengkap dengan `employee_name = "CITRA DEVI AFRINAL"`, `approval_line_name = "FLORENCIA IRENA"`, dan `face_photo_ver = 2`.

- **Sub-Segmen 30B (Konsistensi Identitas & Foto Pengaju Reimbursement User & Approver `/index.html`)**:
  - Memperbarui `faceVerOf(nik)` & `hydrateFaces()` agar pencarian versi foto bersifat case-insensitive (`ST 260803` vs `st 260803`) dan tidak menuliskan string kosong ke cache foto ketika `ver > 0`.
  - Menambahkan `rhLookupEmployeeByNik`, `rhResolveFaceVer`, dan `rhEnrichReimbursementRow(row, { preferSelf })` dengan guard non-bleeding (saat `preferSelf: false` pada tampilan approver/rekap, data `S.user` tidak pernah menimpa pengajuan milik karyawan lain).
  - Menghubungkan pengayaan ke `loadMyReimbursementRequests`, `loadApprovalQueueCanonical`, `loadReimbursementPage`, `openMobileReimbursementDetail`, `rhResyncReimbursementApproval`, `openApprList`, `buildReimbursementApprovalDetail` (menghapus fallback `"Karyawan"`/`"K"`), `aprItem`, `openDesktopReimbursementDetail`, `rkResyncReimbursementQueue`, `loadReimbursementRecap`, `deskBuildApprovalItems`, dan `deskBuildPersonalItems`.

- **Sub-Segmen 30C (Rute `/dashboard` & Konsol Mobile Khusus SUPERADMIN Tanpa Mengubah Viewport)**:
  - Menambahkan `/dashboard/index.html` (menyetel `sessionStorage.rh_dashboard_route = '1'` dan mengarahkan langsung ke `../?rh_dashboard=1` agar path relatif aset & service worker tetap utuh) serta rute Express `/dashboard`, `/dashboard/`, `/dashboard/index.html` di `/server.js` dengan header `no-store`.
  - Memperbarui `/sw.js` (`v101-reim-identity-mobile-superadmin-pwa`, `rehholz-app-shell-v101`) dengan `isDashboardNavigation()` dan dukungan navigasi offline/online untuk `/dashboard`.
  - Memperluas `#rhDesk` di `/index.html` dengan `#rkMenuToggle`, `#rkSideBackdrop`, `rhIsDashboardRouteActive()`, `setMobileDeskDrawer()`, `rhClearDashboardRouteFlag()`, memperbarui `evaluate()` / `evaluateThrottled()` / `goPage()` / `dashOpenAction()` / `showTip()`, mengisolasi seluruh 34 blok CSS konsol ke `body.rh-desk-on` dengan `<meta name="viewport">` tetap 100% utuh, membatasi penutupan modal `<1024px` hanya pada `body:not(.rh-mobile-desk)`, serta menambahkan stylesheet mobile Superadmin `<style id="rh-mobile-superadmin-dashboard-css" data-rh-app="1">`.

- **Sub-Segmen 30D & 30E (Clean UI, PWA Release `v14.22.0`, & Verifikasi Akhir)**:
  - Menjaga antarmuka bersih tanpa catatan/panduan tidak perlu; memperbarui rilis ke `v14.22.0-reim-identity-mobile-superadmin` / `sw.js?v=101`.
  - Menambahkan paket pengujian regresi Segmen 30 pada `/tests/pure-logic.test.mjs` dan memverifikasi sintaks (`sw.js`, `server.js`, script inline `/index.html`), unit test (`node --test`), build, lint, dan endpoint server HTTP 200 (`/` & `/dashboard`).



