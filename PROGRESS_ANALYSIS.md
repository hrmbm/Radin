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
