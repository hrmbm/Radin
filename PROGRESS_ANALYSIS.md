# ReHolz HRIS — Analisa Segmen & Progress Perbaikan

Dokumen ini mencatat seluruh hasil analisa teknis per segmen kode, akar masalah yang ditemukan, pengecekan konfigurasi, serta daftar setiap perubahan (sekecil apa pun) untuk menjaga transparansi dan kontinuitas pengerjaan.

---

## Ringkasan Pengecekan Khusus (Report Only)

### 1. Audit Akun / Email Supabase (Req #12 — Laporan Saja, Tanpa Tindakan)
- **Temuan pada codebase**:
  - `index.html` (`RH_FALLBACK_SUPABASE_URL`): `https://qfnlnaaamgbdfpapalvc.supabase.co`
  - `index.html` (`RH_FALLBACK_SUPABASE_KEY`): JWT `anon` public key dengan payload `{"iss":"supabase","ref":"qfnlnaaamgbdfpapalvc","role":"anon",...}`.
  - Tidak ada email pemilik akun Supabase, kredensial login dashboard Supabase, maupun `service_role` key yang tersimpan di file mana pun dalam repositori ini (client maupun `server.js`/`sw.js`). Yang ada di kode hanya project reference `qfnlnaaamgbdfpapalvc` + public `anon` key.

### 2. Ketergantungan AI Studio (Req #13)
- Seluruh file (`/index.html`, `/sw.js`, `/server.js`, `/manifest.webmanifest`) bebas dari ketergantungan runtime ke `ai.studio` / `aistudio` dan tetap kompatibel standalone (termasuk GitHub Pages dengan path relatif `./`).

---

## Analisa Per Segmen & Akar Masalah

### Segmen A — Rekap Absensi: Kartu & Detail "Belum Clock In" (Req #2)
- **Lokasi**: `index.html` — `attMonSummary`, `fetchAttendanceMonitoring`, `showAttendanceMetricDetail('noIn')`.
- **Akar Masalah**:
  1. `showAttendanceMetricDetail('noIn')` menggunakan filter ketat `String(r.date || '') < today` sehingga ketika pengguna memilih tanggal **hari ini** atau rentang tanggal yang berakhir hari ini, seluruh baris hari ini terbuang dan muncul pesan `"Tidak ada data pada rentang tanggal ini."`.
  2. `attMonSummary` menyisakan `noIn = null` (`—`) apabila respons `hr_get_attendance_monitoring` belum membawa angka `no_clock_in`, padahal detail `Belum Clock In` bisa dihitung langsung dari `hr_get_attendance_summary` untuk rentang `[from .. to]` (`<= today`) bagi hari kerja terjadwal (`expected_workday === true || expected_workday === 1`) yang belum memiliki `has_clock_in` dan tidak sedang `time_off_code`.
- **Rencana Perbaikan**:
  - Ubah filter tanggal menjadi inklusif hingga tanggal dipilih & `<= today` (`d >= from && d <= to && d <= today`).
  - Saat `attMonSummary(...).noIn == null`, otomatis muat `hr_get_attendance_summary` untuk `[from, to]`, hitung `noIn` secara akurat, simpan di `attMonitorState.noInDetailRows`, dan perbarui kartu `#rkAttMetric_noIn`.

### Segmen B — Dashboard Utama Approver vs Superadmin (Req #3)
- **Lokasi**: `index.html` — `desktopPageAllowed`, `renderDash`, `paintDash`, `workforceColor`.
- **Akar Masalah**:
  1. Pada `paintDash`, `collectCounts` memanggil label Inggris `['Permanent', 'Contract', 'Outsourcing', 'Intern', 'Not set']`, sedangkan `normEmployment` mengembalikan label Indonesia `['Tetap', 'Kontrak', 'Alih Daya', 'Magang', 'Belum diisi']`, dan `workforceColor` tidak menangani `'tetap'`. Akibatnya komposisi status karyawan pada dashboard selalu bermasalah.
  2. Untuk role `KARYAWAN` + `S.approver` (`isDesktopApprover()`), bila RPC `hr_get_employee_directory_summary` dibatasi di backend/mengembalikan `null`, `dashCache.employeeList` kosong sehingga panel dashboard Approver tidak sama dengan Superadmin.
- **Rencana Perbaikan**:
  - Samakan label & warna status kerja ke `['Tetap', 'Kontrak', 'Alih Daya', 'Magang', 'Belum diisi']` dan tambahkan kondisi `l === 'tetap'` di `workforceColor`.
  - Tambahkan fallback bersih pada `renderDash` (`api('getKaryawanSummary', [S.user.role])` lalu `api('getTeamActivity', [todayISO()])`) bila `hr_get_employee_directory_summary` mengembalikan `null`, sehingga tampilan `#rkp-dash` Approver identik dengan Superadmin (menu sidebar lain tetap mengikuti hak akses role masing-masing).

### Segmen C — Pembersihan Dashboard Placeholder Lama & Akun Hardcoded (Req #4 & #9)
- **Lokasi**: `index.html` — `#desktopSidebar`, `#desktopTopbar`, 3 `.desktop-only-block` di `#s-home`, option statis `#admKaryawan`, nilai default `#homeAva`/`#homeName`/`#akunAva`/`#akunName`/`#akunPos`/`#akunOrg`, CSS `.desktop-*`/`.d-*`/`.rh-placeholder-*`, fungsi `syncDesktopNav` & `showHrPlaceholder`.
- **Akar Masalah**:
  - Elemen legacy tersebut menyimpan nama dummy (`Samsul Hariyadi`, `SH`, `DIANA ANITA SARI`, `NATHANIA DEVI K`), menu placeholder usang, serta teks panduan panjang yang tidak diperlukan. Pada kondisi transisi/fallback CSS atau navigasi tertentu, halaman lama ini sempat muncul sesaat.
- **Rencana Perbaikan**:
  - Hapus seluruh markup `#desktopSidebar`, `#desktopTopbar`, `.desktop-only-block`, option karyawan statis pada `#admKaryawan`, CSS terkait (dengan tetap mempertahankan CSS `.tic` milik `#tabbar` mobile), fungsi `syncDesktopNav` / `showHrPlaceholder`, serta teks panduan berlebih (`UI Clean`).

### Segmen D — Akses Menu Pengajuan Reimbursement untuk Superadmin (Req #6)
- **Lokasi**: `index.html` — `rhIsHybridUser()`, `loadReimbursementPage()`, `submitReimbursementRequest()`, `headerTitles.reimbursementRequest`.
- **Akar Masalah**:
  - `rhIsHybridUser()` hanya mengecek `kode === 'HYBRID'` sehingga `SUPERADMIN` terblokir di mobile maupun desktop saat membuka pengajuan reimbursement.
- **Rencana Perbaikan**:
  - Izinkan `role === 'SUPERADMIN'` selain `HYBRID` (tetap memblokir `ADMIN` read-only), serta perbarui pesan info/error & judul agar mencerminkan akses `Hybrid & Superadmin`.

### Segmen E — Lonceng Notifikasi Desktop Tab "Untuk Anda" (Req #7)
- **Lokasi**: `index.html` — `RH_NOTIF_STATE`, `markAllMyNotificationsReadUi`, `setDeskNotifTab`, `renderDeskNotifications`, `Object.assign(window, ...)`.
- **Akar Masalah**:
  1. `renderDeskNotifications` memanggil `reimbursementRequestIsPending` dan `localNotifs`, tetapi keduanya belum di-export ke `window` dari `<script type="module">`, sehingga memicu `ReferenceError` dan menampilkan `"Notifikasi tidak dapat dimuat. Silakan coba lagi."`.
  2. `RH_NOTIF_STATE.desktopAt` ikut diperbarui oleh aksi mobile (`markAllMyNotificationsReadUi`), dan membuka lonceng desktop pada tab default `approvals` langsung mengisi `desktopUser` tanpa pernah memuat tab `personal`. Saat tab `Untuk Anda` diklik, dianggap `fresh === true` dan menampilkan daftar kosong.
- **Rencana Perbaikan**:
  - Export `reimbursementRequestIsPending` dan `localNotifs` ke `window`.
  - Tambahkan flag `RH_NOTIF_STATE.desktopPersonalLoaded` (reset saat ganti user/logout/invalidasi) agar tab `Untuk Anda` selalu memuat data notifikasi personal dengan benar.

### Segmen F — Semua Pending Approval: Kolom Jenis / Detail (Req #8)
- **Lokasi**: `index.html` — `paintPendingTrackingRows`, filter pencarian pending tracking, pure helpers.
- **Akar Masalah**:
  - Data masih menampilkan teks lama `"Surabaya dan sekitarnya"` / `"Surabaya & sekitarnya"` atau marker internal `[[RH...]]`, serta tidak membedakan secara tegas antara `Dinas Luar`, `Standby`, dan `Piket`.
- **Rencana Perbaikan**:
  - Buat pure helper `rhFormatPendingTrackingDisplay(row)` untuk:
    - Mengubah `Surabaya dan sekitarnya` / `Surabaya & sekitarnya` / kode area lama menjadi `Area Sekitar`.
    - Membersihkan token internal `[[RHAREA=...]]`, `[[RHATT=...]]`, `[[RHMODE=...]]`.
    - Menampilkan pembeda tegas pada kolom Jenis / Detail: `Presensi · Dinas Luar`, `Presensi · Standby`, dan `Presensi · Piket`.
  - Tambahkan unit test di `/tests/pure-logic.test.mjs`.

### Segmen G — Menu Menonaktifkan Karyawan (Mobile & Desktop) (Req #10)
- **Lokasi**: `index.html` — `#ovDeactivateModal`, `.rh-deactivate-*`, `rhNormalizeDeactivateReason`, `bindDeactivateModalEvents`, `karDeactivate`, `api('hrDeactivate')`.
- **Akar Masalah**:
  - Modal penonaktifan hanya memiliki satu textarea alasan, belum memiliki input **Tanggal Nonaktif** dan dropdown **Keterangan** (`Mengundurkan diri`, `Habis Kontrak`, `PHK`, `Lainnya`) + field **Note**.
- **Rencana Perbaikan**:
  - Tambahkan field `#rhDeactivateDate` (`<input type="date">`, default hari ini Jakarta), `#rhDeactivateCategory` (`<select>` dengan 4 opsi tersebut), dan pertahankan `#rhDeactivateReason` sebagai **Note**.
  - Perbarui `rhNormalizeDeactivateReason` (tetap backward-compatible untuk argumen string tunggal maupun objek `{ date, category, note }`) serta kirim payload lengkap + fallback kompatibel ke RPC `hrDeactivate`.

### Segmen H — Optimasi & Pemulihan Data/Gambar Setelah Reboot -> Refresh Data (Req #11 & #14)
- **Lokasi**: `index.html` (`rhWarmPhotoRows`, `prewarmSemiStaticData`, `refreshAppData`, `rebootApplication`, `runReleaseUpgradeGate`, `enterApp`) & `sw.js`.
- **Akar Masalah**:
  1. `rhWarmPhotoRows` hanya memakai 2 worker dan di dalam chunk 8 item menunggu foto satu per satu secara sekuensial (`for ... await rhPhotoStableValue(...)`), membuat pemulihan foto lambat.
  2. `rebootApplication()` menghapus `localStorage` release key sehingga setelah reload `RH_RELEASE_UPGRADE_ACTIVE` bernilai `false` dan `enterApp()` melewatkan prewarm data & foto semi-statis.
  3. `sw.js` saat `activate` melakukan `client.navigate()` paksa meski halaman aktif sudah memakai versi terbaru.
- **Rencana Perbaikan**:
  - Tingkatkan `rhWarmPhotoRows` menjadi 4 worker paralel dengan `Promise.all` per batch dan pastikan error/URL lambat tidak menghambat batch lain.
  - Tandai query `__reh_reboot` di `runReleaseUpgradeGate()` -> bersihkan URL dengan `history.replaceState` -> simpan flag sementara `sessionStorage.rh_just_rebooted = '1'` agar login berikutnya langsung menjalankan `prewarmSemiStaticData({ force: true })`.
  - Sinkronkan versi cache SW ke `v82-hris-fixes` (`v14.9.5-hris-fixes`) dan hindari reload paksa bila URL client sudah bersih & up-to-date.

### Segmen I — Kamera Absensi iPhone & Viewport / Top Blur PWA iOS (Req #15 & #16)
- **Lokasi**: `index.html` — `.cam-wrap`, `#attStep2`, `#s-att`, `.topbar`, `.splash-wrap`, `#s-login`, `@media (display-mode: standalone)`, `body::before`.
- **Akar Masalah**:
  1. Sesuai screenshot iPhone: `<video id="attVideo">` tidak diposisikan `position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover;` dengan container tinggi terukur (`clamp(270px, 46dvh, 430px)`), sehingga rasio video native terpotong di bagian atas kotak hitam sementara elips & label berada di bawahnya. Selain itu `#attStep2` kekurangan padding bawah untuk menghindari floating toolbar Safari iOS yang menutupi `#faceRecognitionInfo` dan `#kirimHint`.
  2. Mode PWA `apple-mobile-web-app-status-bar-style="black-translucent"` membuat konten atau blur topbar menembus ke area status bar / notch iPhone saat di-scroll atau saat `display-mode: standalone`, serta penggunaan `vh` murni membuat skala kurang proporsional di beberapa ukuran layar iPhone.
- **Rencana Perbaikan**:
  - Posisikan `.cam-wrap` sebagai relative frame berdimensi adaptif `clamp(270px, 46dvh, 430px)` dan `.cam-wrap video` `position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover;` + z-index berlapis (`.ellipse`, `.cam-status`, `.cam-logo-overlay`, `.cam-override`).
  - Tambahkan padding bawah ekstra pada `#attStep2` (`calc(120px + env(safe-area-inset-bottom))`) agar tombol Kirim & hint status selalu bebas dari floating bar Safari/iOS.
  - Tambahkan safe-area backdrop pada status bar iOS (`.topbar` / `body::before` di `display-mode: standalone`), gunakan `env(safe-area-inset-top/bottom/left/right)`, `100dvh`, dan `clamp(...)` untuk penskalaan PWA yang proporsional dan stabil di seluruh viewport iPhone maupun desktop.

---

## Log Perubahan Kode (Sesuai Permintaan: Semua Ubahan Dilaporkan)

### 1. `/index.html`
1. **Release Marker & Meta**:
   - `<meta name="reholz-release">` dan `<meta name="app-release">` diperbarui menjadi `v14.9.5-hris-fixes`; konstanta `RH_HTML_RELEASE = 'v14.9.5-hris-fixes'` dan `RH_DISPLAY_VERSION = 'v14.9.5'`.
   - `<meta name="apple-mobile-web-app-status-bar-style">` diubah dari `black-translucent` menjadi `default` agar konten/topbar tidak menembus area notch/status bar iPhone.
2. **Pembersihan Dashboard Placeholder Lama & Akun Hardcoded**:
   - Menghapus elemen markup `#desktopSidebar`, `#desktopTopbar`, 3 kartu `.desktop-only-block` di `#s-home`, daftar `<option>` karyawan statis di `#admKaryawan`, serta CSS legacy `#desktopSidebar`, `#desktopTopbar`, `.d-*`, `#dNotifDot`, dan `.desktop-only-block` (dengan mempertahankan CSS `.tic` yang dipakai `#tabbar` mobile).
   - Mengganti placeholder identitas lama (`Samsul Hariyadi`, `SH`, `DIANA ANITA SARI`, `NATHANIA DEVI K`) menjadi nilai netral (`—`).
   - Menghapus fungsi legacy `syncDesktopNav`, `showHrPlaceholder`, serta referensi ke `$('dWelcomeSub')`, `$('dInboxBadge')`, dan `$('dNotifDot')`.
3. **Kamera Absensi iPhone & PWA Viewport Dinamis**:
   - `.cam-wrap` ditingkatkan menggunakan `height: clamp(270px, 46dvh, 430px)`, `min-height: 270px`, `max-height: 54dvh`, dan `.cam-wrap video` dipaksa `position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover;` agar feed kamera mengisi penuh bingkai secara proporsional tanpa terpotong ke atas atau menyisakan ruang hitam di bawah.
   - `applyUiConfig()` menghapus inline `width`/`height` elips dan `.ellipse` memakai `width: min(62%, 220px); height: min(74%, 285px); z-index: 3` sehingga tetap proporsional di semua layar iPhone.
   - `#attStep2` diberi `padding-bottom: calc(120px + env(safe-area-inset-bottom))` dan `.topbar.red .back` tidak lagi memakai `backdrop-filter: blur(8px)`.
   - Ditambahkan aturan `@media all and (display-mode: standalone)` (`body::before` safe-area hijau `#007850` setinggi `env(safe-area-inset-top)`, `#s-home` memakai `padding-top: env(safe-area-inset-top)`, penonaktifan `backdrop-filter` di `.topbar`, dan padding `env(safe-area-inset-*)` + `100dvh` di `.scr`, `#s-login`, dan `.tabbar`).
4. **Menu Menonaktifkan Karyawan (Desktop & Mobile)**:
   - `#ovDeactivateModal` diperbarui dengan field **Tanggal Nonaktif** (`#rhDeactivateDate`, default hari ini Jakarta), **Keterangan** (`#rhDeactivateCategory`: `Mengundurkan diri`, `Habis Kontrak`, `PHK`, `Lainnya`), serta mempertahankan **Note** (`#rhDeactivateReason`).
   - `rhNormalizeDeactivateReason` kini memvalidasi `{ date, category, note }` (sambil tetap kompatibel dengan input string tunggal), `karDeactivate()` dan `bindDeactivateModalEvents()` menyatukan modal ini untuk mobile maupun desktop, dan `api('hrDeactivate')` mengirim `p_deactivated_at` & `p_reason_category` dengan fallback progresif ke parameter RPC lama jika fungsi SQL di backend belum memiliki parameter baru.
5. **Pengajuan Reimbursement untuk Superadmin (Desktop & Mobile)**:
   - `rhIsHybridUser()`, `loadReimbursementPage()`, `submitReimbursementRequest()`, `TITLES.reimbursementRequest`, dan `headerTitles.reimbursementRequest` kini mengizinkan role `SUPERADMIN` selain karyawan bertipe `HYBRID` (tetap memblokir `ADMIN` read-only).
6. **Lonceng Notifikasi Desktop — Tab "Untuk Anda"**:
   - Mengekspor `reimbursementRequestIsPending`, `localNotifs`, dan `rhFormatPendingTrackingDisplay` ke `window`.
   - Menambahkan `RH_NOTIF_STATE.desktopPersonalLoaded` (direset saat ganti user/logout/`resetRuntimeState`) serta guard pada `markAllMyNotificationsReadUi`, `setDeskNotifTab`, dan `renderDeskNotifications` agar tab **Untuk Anda** selalu dimuat dengan benar dan tidak dianggap `fresh` sebelum data personal benar-benar terambil.
7. **Dashboard Utama Approver == Superadmin**:
   - Menambahkan fallback di `renderDash()` ke `api('getKaryawanSummary', [curRole])` apabila `hr_get_employee_directory_summary` mengembalikan `null` untuk akun Approver (`KARYAWAN` + `S.approver`), sehingga panel & statistik `#rkp-dash` Approver tampil identik dengan Superadmin (sementara menu sidebar lain tetap dibatasi sesuai role).
   - Menyamakan label `statusRows` / `levelRows` di `paintDash` ke `['Tetap', 'Kontrak', 'Alih Daya', 'Magang', 'Belum diisi']` dan menambahkan kondisi `'tetap'` di `workforceColor`.
8. **Rekap Absensi — Kartu & Detail "Belum Clock In"**:
   - `showAttendanceMetricDetail('noIn')` mengubah filter tanggal dari `< today` menjadi `d >= from && d <= to && d <= today` agar tanggal hari ini yang dipilih tetap dihitung dan tidak menampilkan `"Tidak ada data pada rentang tanggal ini."`.
   - `fetchAttendanceMonitoring()` otomatis memanggil `hr_get_attendance_summary` saat `attMonSummary(...).noIn == null` untuk langsung mengisi angka `#rkAttMetric_noIn` dan menyimpannya di `attMonitorState.noInDetailRows`.
9. **Semua Pending Approval — Kolom Jenis / Detail & UI Clean**:
   - Menambahkan helper `rhFormatPendingTrackingDisplay(row)` dan menerapkannya pada `paintPendingTrackingRows()` (baik saat pencarian maupun render tabel) untuk mengubah `"Surabaya dan sekitarnya"` / `"Surabaya & sekitarnya"` menjadi `"Area Sekitar"`, menghapus marker `[[RH...]]`, serta membedakan tegas `Presensi · Dinas Luar`, `Presensi · Standby`, dan `Presensi · Piket`.
   - Menghapus blok panduan berlebih di `paintMyApprovalsPage()` untuk menjaga tampilan tetap bersih (`UI Clean`).
10. **Optimasi & Pemulihan Data/Gambar Setelah Reboot**:
    - `RHMediaCache.flushAll()` ditambahkan; `rhPhotoStableValue()` memakai `AbortController` ber-timeout `9000ms`.
    - `rhWarmPhotoRows()` ditingkatkan menjadi 4 worker paralel dengan `Promise.all` di dalam batch 8 item dan `await flushAll()`, sementara `prewarmSemiStaticData()` menanti penyelesaian `kvSet` & melacak kelengkapan foto (`photoWarmMeta`).
    - `runReleaseUpgradeGate()` mendeteksi query `__reh_reboot`, membersihkan URL, dan menyimpan flag `sessionStorage.rh_just_rebooted = '1'` sehingga login setelah reboot memaksa `prewarmSemiStaticData({ force: true })` di `enterApp()`.

### 2. `/sw.js`
- Diperbarui ke `RH_SW_RELEASE = 'v82-hris-fixes'`, `RH_EXPECTED_HTML_RELEASE = 'v14.9.5-hris-fixes'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v82'` (sinkron dengan `registerAppServiceWorker` -> `'./sw.js?v=82'`).
- Handler `activate` kini mengecek keberadaan cache shell versi lama dan tidak memaksa `client.navigate(...)` ulang saat parameter `__reh_reboot` aktif atau cache sudah terbaru.

### 3. `/tests/pure-logic.test.mjs`
- Menambahkan unit test untuk validasi payload baru `rhNormalizeDeactivateReason({ date, category, note })`, pemformatan `rhFormatPendingTrackingDisplay` (`Area Sekitar`, `Presensi · Dinas Luar`, `Presensi · Standby`, `Presensi · Piket`), akses reimbursement Superadmin, export `window` untuk notifikasi desktop, konfigurasi meta/CSS kamera & PWA iPhone, serta verifikasi hilangnya elemen/fungsi/nama dummy legacy.
- Memperbaiki pola pencocokan pada test terakhir agar bebas backtracking dan mencocokkan sintaks properti `Object.assign(window, ...)` secara akurat.

---

## Hasil Pemeriksaan & Verifikasi Akhir

1. **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **9/9 PASS** (~199 ms) — mencakup parsing seluruh blok `<script>`, sinkronisasi marker rilis `index.html` (`v14.9.5-hris-fixes`) ↔ `sw.js` (`v82-hris-fixes`), validasi `manifest.webmanifest`, bebas ketergantungan AI Studio, pembersihan markup/fungsi/nama dummy legacy, `rhShouldShowRemainingLeave`, `rhNormalizeDeactivateReason` (string & `{ date, category, note }`), `rhApplyWorkRuleRowMutation`, `rhFormatPendingTrackingDisplay`, akses `SUPERADMIN` pada reimbursement, export `window`, serta aturan CSS kamera & PWA iPhone.
2. **Build & Lint (`compile_applet` & `lint_applet`)**: **Berhasil tanpa error**.
3. **Verifikasi Browser Headless Chromium (`playwright-cli` pada `http://localhost:3000`) — 0 error halaman/console**:
   - **Desktop (`1440x900`)**:
     - `#desktopSidebar`, `#desktopTopbar`, `syncDesktopNav`, `showHrPlaceholder`, dan nama dummy (`Samsul Hariyadi`, `DIANA ANITA SARI`, `NATHANIA DEVI K`) terkonfirmasi hilang (`false`).
     - Dashboard `SUPERADMIN` dan `Approver` (`KARYAWAN` + `S.approver`, termasuk saat fallback `hr_get_employee_directory_summary` bernilai `null`) tampil identik (`Total Karyawan`, `Hadir`, label `Tetap` / `Kontrak` / `Alih Daya`).
     - Menu `Pengajuan Reimbursement` muncul dan terbuka untuk `SUPERADMIN`.
     - Lonceng notifikasi desktop tab **"Untuk Anda"** memuat notifikasi personal tanpa error `tidak dapat dimuat`.
     - Tabel **Semua Pending Approval** menampilkan `"Area Sekitar"` (tanpa `"Surabaya dan sekitarnya"` maupun token `[[RH...]]`) serta membedakan `Presensi · Standby`, `Presensi · Piket`, dan `Presensi · Dinas Luar`.
     - **Rekap Absensi -> Belum Clock In** untuk tanggal hari ini terisi (`1`) dan menampilkan daftar karyawan tanpa error `"Tidak ada data pada rentang tanggal ini."`.
     - Modal **Nonaktifkan Akun Karyawan** menampilkan input **Tanggal Nonaktif** (`#rhDeactivateDate`), dropdown **Keterangan** (`Mengundurkan diri`, `Habis Kontrak`, `PHK`, `Lainnya`), dan field **Note** (`#rhDeactivateReason`).
   - **Mobile / iPhone (`390x844`)**:
     - Bingkai `#attStep2 .cam-wrap` (`358x388`) terisi penuh oleh `<video id="attVideo">` (`358x388`, posisi `top` sejajar), elips (`215x275`) berada di tengah, tombol `Kirim` & hint berada pada `bottom: 711px` (jarak aman di bawah layar agar tidak tertutup toolbar Safari iOS), dan `scrollWidth === innerWidth` (`390 === 390`, tanpa overflow horizontal).
4. **Penemuan Audit Tambahan Selama Pemeriksaan**:
   - Ditambahkan `padding-top: env(safe-area-inset-top)` pada `#s-home` di mode `@media all and (display-mode: standalone)` agar sapaan beranda tidak berhimpitan dengan area status bar iPhone.

---

## Analisa & Perubahan Lanjutan (`v14.9.6-hris-opt`)

### Segmen J — Pengajuan Reimbursement untuk Karyawan Selain Hybrid dengan Role Superadmin
- **Lokasi**: `index.html` — `rhReimbursementCanSubmitUser`, `rhCanActReimbursementRow`, `rhIsHybridUser`, `reimbursementCanActApprovalRow`, `applyRoleMenus`, `resetRuntimeState`, `loadReimbursementPage`, `goPage('reimbursement')`, handler klik `notifList`, `paintDeskNotifItems`, `renderIncentiveLimitsPage`.
- **Akar Masalah yang Ditemukan**:
  1. `reimbursementCanActApprovalRow` (diubah menjadi helper murni `rhCanActReimbursementRow`) sebelumnya masih memblokir `job !== 'HYBRID'`, sehingga jika Superadmin non-Hybrid berhasil mengirim pengajuan reimbursement, pengajuan tersebut tidak dapat diproses (disetujui/ditolak) di antrean persetujuan.
  2. Klik notifikasi reimbursement pada lonceng notifikasi desktop memanggil `goPage('reimbursement')`, sedangkan daftar halaman desktop (`TITLES`) hanya mengenali `'reimbursementRequest'`, sehingga pengguna terlempar ke Dashboard.
  3. `applyRoleMenus()` tidak memanggil `syncReimbursementMenuVisibility()` secara langsung, dan pesan error saat saldo gagal dimuat belum menjelaskan apabila fungsi SQL di Supabase (`hr_get_my_reimbursement_balance` & `hr_submit_reimbursement_request`) masih membatasi `job_code = 'HYBRID'` di sisi backend.
- **Perbaikan yang Diterapkan**:
  - Menambahkan helper murni `rhReimbursementCanSubmitUser(user)` (mengizinkan `HYBRID` atau `role === 'SUPERADMIN'`, tetap memblokir `ADMIN` read-only) dan `rhCanActReimbursementRow(row, user)` (menghapus blokir `job !== 'HYBRID'` namun tetap menegakkan aturan anti self-approval, `ATASAN`, dan `HR` `SUPERADMIN`).
  - Memastikan `applyRoleMenus()` memanggil `syncReimbursementMenuVisibility()`, serta menormalisasi `goPage('reimbursement')` -> `'reimbursementRequest'` dan memperbaiki routing klik `notifList` ke `goPage('reimbursementRequest')`.
  - Memuat `hr_get_my_reimbursement_balance` dan `hr_get_my_reimbursement_requests` secara paralel (`Promise.allSettled`) di `loadReimbursementPage(force)` serta menampilkan pesan diagnostik yang jelas apabila backend Supabase masih menolak Superadmin non-Hybrid karena validasi SQL `job_code = 'HYBRID'`.
  - Memperbarui salinan keterangan pada halaman batas insentif agar mencantumkan akses `HYBRID & SUPERADMIN`, dan mereset state `RH_REIMBURSEMENT_STATE` + `__rhReimActInflight` di `resetRuntimeState()`.

### Segmen K — Optimasi Hemat Log Query & Penulisan `log_activity` pada Database
- **Lokasi**: `index.html` — `rhShouldCacheReadRpc`, `rhReadTtlForFnPure`, `rhReadParamsKey`, `rhReadInvalidateByFn`, `RH_RPC_MUTATION`, `rhLoadWorkRules`, `hydrateFaces`, `rhLogActivity`, `rhActivityLogSignature`, `enterApp`, `loadBootstrap`, `backgroundLoads`, `activate`.
- **Akar Masalah / Pemborosan Query yang Ditemukan**:
  1. `rhLoadWorkRules()` memakai `rpcUncached` meski aturan kerja jarang berubah; beberapa read RPC (`get_karyawan_options`, `hr_get_personal_file`, `admin_get_*`) belum masuk bucket TTL berjenjang yang optimal.
  2. Parameter `p_niks` pada `getFacePhotos` menghasilkan cache key berbeda untuk urutan NIK yang sama, dan `hydrateFaces()` tidak mengecek ulang foto yang sudah di-warm paralel oleh `rhWarmPhotoRows`.
  3. `rhLogActivity()` dapat mengirim write `log_activity` berulang dalam hitungan detik bila terjadi double-tap atau retry, serta tetap mencoba RPC saat token kosong.
  4. `enterApp()`, `loadBootstrap()`, `backgroundLoads()`, dan `activate()` melakukan beberapa pemanggilan ganda (`api('pingServer')`, `prewarmSemiStaticData` ganda, `loadTeam`/`loadMyRequests` duplikat saat pasca-reboot, dan `refreshBadge()` ganda saat `dashCache` kosong).
- **Perbaikan yang Diterapkan (Aman Tanpa Mengubah Fungsi / Audit Trail)**:
  - Menambahkan helper `rhShouldCacheReadRpc(fnName)` (mencakup read RPC termasuk `admin_get_*`, namun **mengecualikan `hr_get_reimbursement_approval_status`** agar verifikasi keputusan pasca-error selalu membaca status live server) dan memperluas `rhReadTtlForFnPure` ke TTL berjenjang (`300s` / `90s` / `60s` / `45s` / `20s`).
  - Menormalkan urutan & keunikan `p_niks` di `rhReadParamsKey`, menambah cek ulang `!faceCacheHas(nik, ver)` dalam loop `hydrateFaces()`, dan beralih ke `rpc('hr_get_app_rules')` saat `!force`.
  - Menambahkan `rhReadInvalidateByFn(fnPattern)` agar tombol "Muat ulang" Reimbursement hanya menyegarkan endpoint reimbursement tanpa menyapu cache modul lain, serta menambahkan `change_my_password` & `hr_upsert` ke `RH_RPC_MUTATION`.
  - Menambahkan coalescing/dedupe 15 detik (`RH_LOG_ACTIVITY_DEDUPE`, kapasitas maksimal 64 entri) pada `rhLogActivity()` berbasis `rhActivityLogSignature(...)` dan guard `!getToken()`.
  - Menghilangkan query duplikat di `enterApp()`/`loadBootstrap({ forcePrewarm })`, `backgroundLoads()` (menghapus `pingServer` redundan), dan `activate()` (menghindari `refreshBadge()` ganda saat `renderDash()` akan berjalan).

### Ringkasan File yang Diperbarui pada Tahap Ini (`v14.9.6-hris-opt`)
- `/index.html`: seluruh helper, perbaikan Reimbursement Superadmin non-Hybrid, dan optimasi query/log di atas, plus sinkronisasi marker `v14.9.6-hris-opt` (`./sw.js?v=83`).
- `/sw.js`: disinkronkan ke `RH_SW_RELEASE = 'v83-hris-opt'`, `RH_EXPECTED_HTML_RELEASE = 'v14.9.6-hris-opt'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v83'`.
- `/tests/pure-logic.test.mjs`: penambahan unit test untuk `rhReimbursementCanSubmitUser`, `rhCanActReimbursementRow`, `rhShouldCacheReadRpc`, `rhReadTtlForFnPure`, `rhActivityLogSignature`, dan routing desktop reimbursement.

---

## Analisa & Rencana Lanjutan (`v14.9.7-hris-area-xlsx-reim`)

### Segmen L — Hasil Reading & Akar Masalah (5 Poin Permintaan)

1. **Kolom `Jobcode` Kosong pada Konfigurasi Area ("Pembatasan Area Per Karyawan")**:
   - **Hasil Reading (`index.html`)**:
     - `getActiveWorkRulesEmployees()` (baris 12766–12773) memprioritaskan `DATA.karList` (`Array.isArray(DATA.karList) && DATA.karList.length ? DATA.karList : (empUI.fullList || [])`).
     - `renderWorkRulesPage()` (baris 12834) hanya memanggil `ensureKar(false)` (`loadKaryawanMgr` -> RPC `get_karyawan_summary`) dan tidak memanggil `syncEmpDirectory(false)` (`hr_get_employee_directory`).
     - RPC `get_karyawan_summary` hanya mengembalikan kolom ringkas (`nik, nama, branch, org, level, posisi, statusKerja, akun, faceVer`) tanpa `job_code`/`jobCode`, sedangkan `hr_get_employee_directory` (`empUI.fullList` / `DATA.empList`) memiliki `job_code` & `jobCode` lengkap.
   - **Solusi**:
     - Ubah `renderWorkRulesPage()` agar memuat `syncEmpDirectory(false)` dan `ensureKar(false)`.
     - Ubah `getActiveWorkRulesEmployees()` agar menggabungkan `DATA.karList`, `DATA.empList`, dan `empUI.fullList` per `nik` (dinormalisasi lewat `empNormalize`), memprioritaskan atribut lengkap dari direktori (`jobCode`, `job_code`, `job_position`, `department`, `status_akun`).

2. **Default Pembatasan Area Berdasarkan Departemen & Jobcode**:
   - **Aturan Default yang Diminta**:
     - Departemen `Purchasing` (termasuk ejaan `Purcashing`): **Tutup Semua Area** (`allowedAreas: []`).
     - Departemen `Construction Installation` untuk Jobcode `SS`, `SM`, `PM`: **Area 1–4 & Area Sekitar** (`['Area 1', 'Area 2', 'Area 3', 'Area 4', 'Area Sekitar']`).
     - Jobcode `STAFF`, `MGR`, `HYBRID`, `WFA` (selain departemen Purchasing): **Area Sekitar & Area Lainnya** (`['Area Sekitar', 'Area lainnya']`).
   - **Desain Teknis**:
     - Tambahkan pure helpers `rhDefaultAreaRuleForEmployee(emp)` dan `rhResolveEmployeeAreaRule(rules, empOrNik, standardAreaValues)` di `<script type="module">` dan ekspor ke `window` + `window.rhWorkRules`.
     - Perbarui `rhNormalizeWorkRules()` agar mempertahankan override eksplisit `{ mode: 'ALL' }` sehingga admin tetap bisa mengklik "Izinkan Semua" untuk karyawan yang terkena default.
     - Perbarui `rhApplyWorkRuleRowMutation(...)` agar mendukung argumen opsional ke-7 (`{ defaultAllowedAreas, hasDefaultRule }`) tanpa merusak kompatibilitas 6 argumen pada unit test yang sudah ada.
     - Perbarui `rhGetAllowedAreasForUser(nik, context)`, `renderWorkRulesEmpMatrixRows()`, `paintWorkRulesPage()`, dan tambahkan tombol `Reset Default Aturan` (`#rkRulesResetDefaultsBtn`) untuk mengembalikan baris ke default departemen/jobcode.

3. **Ekspor XLSX (Tombol Hijau) pada Daftar Karyawan dengan Kolom Lengkap Personal File Karyawan**:
   - **Hasil Reading (`index.html`)**:
     - `renderEmpPage()` (baris 14194–14199) baru memiliki input cari, filter organisasi, filter status, dan tombol `+ Tambah Karyawan` (`.rk-btn`, berwarna hijau `#007850`).
     - `downloadXlsx(filename, sheetName, rows, columnWidths)` (baris 16419) sudah tersedia dengan SheetJS (`xlsx@0.18.5`).
     - `ensurePfileExtrasBatch(rows)` (baris 19097) melempar error jika ada 1 karyawan gagal diambil dari `hr_get_personal_file`, sehingga untuk ekspor direktori lebih aman melakukan best-effort batch + merge data direktori agar semua baris tetap terekspor utuh (tanpa rahasia/PIN/biometrik).
   - **Solusi**:
     - Tambahkan tombol hijau `.rk-btn` `#rkEmpExportXlsx` (`Ekspor XLSX`) di toolbar `#rkp-emp`.
     - Tambahkan pure helper `rhBuildPersonalFileExportRows(employees, extraByNik, directoryByNik)` yang mengekspor seluruh 51 kolom Personal File Karyawan (Identitas & Data Pribadi, Kontak & Alamat KTP/Domisili, Data Pekerjaan, Atasan/Penyetuju & Manager, Kontrak & Masa Kerja, BPJS/NPWP/Bank, SP, Keluarga, Kontak Darurat, Riwayat Pendidikan, Riwayat Jabatan, Riwayat Kontrak) tanpa PIN/password/biometrik.

4 & 5. **Saldo & Pengajuan Reimbursement untuk Superadmin (Non-HYBRID)**:
   - **Hasil Reading (`index.html`)**:
     - Saat Superadmin non-HYBRID membuka Reimbursement, `loadReimbursementPage()` (baris 8511) memanggil `hr_get_my_reimbursement_balance` yang di sisi Supabase SQL mengembalikan `{ ok: false, message: "Modul reimbursement hanya tersedia untuk karyawan HYBRID." }`, sehingga halaman berhenti pada kartu error `"Saldo Reimbursement belum dapat dimuat."`.
     - Sementara itu, RPC `hr_get_reimbursement_limits` (batas Entertain & Transport) dan `admin_get_reimbursement_records` (riwayat pengajuan per `p_employee_id`) sudah terbuka untuk `SUPERADMIN`.
   - **Solusi**:
     - Tambahkan pure helpers `rhPayrollPeriodForDate(dateIso)` (periode payroll tgl 6–5) dan `rhBuildFallbackReimbursementBalance(limits, records, period)`.
     - Pada `loadReimbursementPage()` & `loadMyReimbursementRequests()`, bila `hr_get_my_reimbursement_balance` / `hr_get_my_reimbursement_requests` ditolak dengan pesan pembatasan `HYBRID` untuk user `SUPERADMIN`, otomatis fallback mengambil `hr_get_reimbursement_limits` + `admin_get_reimbursement_records` milik akun Superadmin tersebut sehingga saldo Entertain/Transport, tab kategori, form pengajuan, dan riwayat tampil penuh.
     - Catatan backend: untuk aksi `submitReimbursementRequest()` (`hr_submit_reimbursement_request`), pemeriksaan `job_code = 'HYBRID'` berada di fungsi SQL Supabase (`SECURITY DEFINER`) yang tidak dapat diubah dari repositori client karena tidak ada kredensial `service_role`/SQL Supabase di proyek ini; pesan error saat submit akan dijelaskan secara ringkas apabila RPC Supabase belum dilonggarkan untuk `role = 'SUPERADMIN'`.




### Ringkasan Perubahan Kode (`v14.9.7-hris-area`)

1. **`/index.html`**:
   - Marker rilis diperbarui ke `v14.9.7-hris-area` (`RH_DISPLAY_VERSION = 'v14.9.7'`, registrasi SW `./sw.js?v=84`).
   - Menambahkan helper murni (`rhDefaultAreaRuleForEmployee`, `rhResolveEmployeeAreaRule`, `rhPayrollPeriodForDate`, `rhBuildFallbackReimbursementBalance`, `rhBuildPersonalFileExportRows`) dan memperluas `rhApplyWorkRuleRowMutation` dengan parameter opsional `defaultOptions` agar kompatibel dengan default area maupun override `Izinkan Semua`.
   - Memperbarui `rhNormalizeWorkRules()`, `rhFindEmployeeForAreaRule()`, `rhGetAllowedAreasForUser()`, `renderWorkRulesPage()`, `getActiveWorkRulesEmployees()` (menggabungkan `DATA.karList`, `DATA.empList`, dan `empUI.fullList`), `renderWorkRulesEmpMatrixRows()`, dan `paintWorkRulesPage()` + tombol `#rkRulesResetDefaultsBtn` + pelebaran input cari `#rkRuleEmpSearch` (`flex: 1 1 300px; max-width: 440px`).
   - Memperbarui `renderEmpPage()` (menambahkan tombol hijau `.rk-btn` `#rkEmpExportXlsx` = `Ekspor XLSX`) dan menambahkan `exportEmployeePersonalFilesXlsx()` (ekspor 51 kolom lengkap Personal File Karyawan tanpa PIN/password/biometrik).
   - Memperbarui `loadMyReimbursementRequests()`, `loadReimbursementPage()`, `paintReimbursementPage()`, dan `submitReimbursementRequest()` agar `SUPERADMIN` non-HYBRID tetap dapat memuat saldo (melalui fallback `hr_get_reimbursement_limits` + `admin_get_reimbursement_records`), menampilkan riwayat & formulir pengajuan, serta memberikan pesan diagnostik jelas jika RPC Supabase `hr_submit_reimbursement_request` masih membatasi `job_code = 'HYBRID'`.
2. **`/sw.js`**:
   - Disinkronkan ke `RH_SW_RELEASE = 'v84-hris-area'`, `RH_EXPECTED_HTML_RELEASE = 'v14.9.7-hris-area'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v84'`.
3. **`/tests/pure-logic.test.mjs`**:
   - Menambahkan 5 suite unit test baru untuk default area per departemen/jobcode (termasuk prioritas Purchasing/Purcashing & Construction Installation `SS`/`SM`/`PM` vs `STAFF`/`MGR`/`HYBRID`/`WFA`), override kustom vs default, perhitungan periode payroll 6–5 & saldo fallback Reimbursement, struktur 51 kolom Personal File XLSX bebas rahasia, dan wiring elemen UI baru.

### Hasil Verifikasi (`v14.9.7-hris-area`)
- **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **18/18 PASS**.
- **Build & Lint (`compile_applet`, `lint_applet`)**: **Berhasil tanpa error**.
- **Verifikasi Browser Headless Chromium (`playwright-cli`, `1440x900`)**:
  - Konfigurasi Area (`#rkp-rules`): kolom `Jobcode` terisi (`DIR`, `SS`, `PM`, `STAFF`), badge `4 dibatasi`, `Default`/`Kustom`, toggle `Izinkan Semua`, dan tombol `Reset Default Area` berfungsi dengan benar.
  - Daftar Karyawan (`#rkp-emp`): tombol hijau `Ekspor XLSX` tampil rapi di samping `+ Tambah Karyawan`, mengunduh `Daftar_Karyawan_Personal_File_2026-11-30.xlsx` dengan 51 kolom lengkap Personal File tanpa field rahasia/PIN.
  - Reimbursement (`#reimbursementApp`): saat `hr_get_my_reimbursement_balance` mengembalikan penolakan `HYBRID` pada akun `SUPERADMIN` non-HYBRID, halaman tetap memuat saldo Entertain/Transport dari batas aktif & riwayat pengajuan tanpa terhenti pada `"Saldo Reimbursement belum dapat dimuat."`.
  - Perbaikan UI pasca-inspeksi visual: melebarkan `#rkRuleEmpSearch` (`flex: 1 1 300px; max-width: 440px`) agar placeholder tidak terpotong, lalu diverifikasi ulang setelah restart server.

---

## Analisa & Rencana Lanjutan (`v14.9.8-hris-homebase`)

### Segmen M — Konfigurasi Lokasi Karyawan (Home Base Utama & Home Base Kedua) + Audit Klausul Ekstra Transport PM ke Pasuruan

1. **Konfigurasi Lokasi Kantor Karyawan (Home Base Utama Tetap + Checklist Home Base Kedua)**:
   - **Hasil Reading (`index.html`)**:
     - Saat ini (`refreshAttendanceContext()` baris 6786–6790 & `inOfficeCheck()` baris 7145–7180), hanya ada satu cabang utama `S.office` (dari `profile.branch`) ditambah pengecualian hardcoded `S.pmPasuruanOffice` khusus `job_code === 'PM'` untuk cabang `'Pasuruan'`.
     - Karyawan lain yang bekerja di 2 lokasi kantor belum memiliki konfigurasi, dan lokasi kantor kedua untuk PM belum dapat diatur/diubah per karyawan lewat Settings.
     - Selain itu:
       1. `loadBootstrap()` (baris 6942) belum memuat kantor sekunder/PM Pasuruan sebelum `startAttendance()`.
       2. `inOfficeCheck()` baris 7161 memilih `preferred` berdasarkan urutan array bukan jarak terdekat saat di luar kedua kantor (`candidates.unshift(S.pmPasuruanOffice)` dapat membuat jarak terukur ke Pasuruan 45 km padahal karyawan hanya 500 m dari Surabaya).
       3. `syncAttMapOffice` / `initAttMap` hanya menggambar 1 lingkaran kantor (`S.office`), belum menampilkan lingkaran lokasi Home Base Kedua di peta presensi.
   - **Desain Solusi**:
     - Perluas `RH_WORK_RULES` (`hr_get_app_rules` / `hr_save_app_rules` + cache `rh_work_rules_v1`) dengan `employeeSecondaryOffices` (`{ [nik]: string[] }`).
     - Tambahkan helper murni yang dapat diuji di `tests/pure-logic.test.mjs`:
       - `rhDefaultSecondaryOfficesForEmployee(emp, availableBranches)` -> default `['Pasuruan']` khusus `PM` dengan `homeBase != 'Pasuruan'` (kecuali dinonaktifkan/diubah admin), dan `[]` untuk non-PM.
       - `rhResolveEmployeeSecondaryOffices(rules, empOrNik, availableBranches)` -> menghasilkan `{ primaryBranch, secondaryBranches, isCustom, source, defaultBranches }` tanpa pernah mengubah/duplikasi `primaryBranch` (`employee.branch`).
       - `rhApplySecondaryOfficeMutation(employeeSecondaryOffices, nik, branch, checked, primaryBranch, defaultOptions)` -> mutasi checklist bersih per karyawan (mendukung uncheck default PM dengan `[]` vs reset ke `{}`), memblokir mutasi pada cabang `primaryBranch`.
       - `rhEvaluateMultiOfficeCheck(gpsPos, gpsFresh, candidateOffices, distanceFn)` -> evaluasi geofence terhadap `[homeOffice, ...secondaryOffices]` (mengembalikan `inOffice: true`, `outsideByBackend: false`, `matchedSecondary: true/false`, serta memilih kantor terdekat untuk tampilan jarak bila berada di luar semua kantor).
     - Tambahkan UI Settings:
       - Kartu baru **"Lokasi Karyawan (Home Base)"** di Settings Hub (`renderSettingsHubPage`) yang langsung membuka Tab ke-3 pada halaman `Aturan Pekerjaan & Area` (`3. Lokasi Home Base Kedua` / `workRulesUI.tab = 'offices'`).
       - Matrix checklist karyawan mirip tab Pembatasan Area: kolom `NIK`, `Nama Karyawan` (`Default PM`/`Kustom`), `Jobcode`, `Departemen`, `Home Base Utama` (tetap, badge cabang), dan kolom checkbox per cabang aktif dari `getLokasiKantor` (`Pasuruan`, `Surabaya`, dll.; cabang `Home Base Utama` ditandai tercentang + terkunci `"Utama"`, cabang lain bebas dicentang/lepas sebagai `Home Base Kedua`), ditambah input cari `#rkRuleOfficeSearch`, badge `#rkRuleSecondaryCount`, tombol `Reset Default Lokasi` (`#rkRulesResetOfficesBtn`), dan tombol Simpan bersama `#rkRulesSaveBtn`.
     - Integrasikan `S.secondaryOffices` di `loadBootstrap()`, `refreshAttendanceContext()`, `inOfficeCheck()`, `renderGpsUi()`, `initAttMap()`, dan `syncAttMapOffice()`.
     - **Catatan Backend Supabase**: Saat karyawan menekan Clock In/Out di Home Base Kedua pada aplikasi, client mendeteksi `inOffice: true` sehingga dialog konfirmasi luar kantor (`openOutside`) **tidak muncul** dan presensi dikirim tanpa marker `[[RHAREA=...]]`. Untuk karyawan non-PM di kantor kedua, validasi jarak server-side pada RPC `submit_attendance_with_photo` juga perlu membaca `employeeSecondaryOffices` dari `hr_get_app_rules` apabila di sisi SQL Supabase saat ini baru memeriksa `employee.branch` + pengecualian PM Pasuruan.

2. **Audit Klausul Ekstra Transport PM Jika Kunjungan ke Kantor Pasuruan (contoh M. Chadaffi — Home Base Surabaya)**:
   - **Hasil Reading (`index.html`)**:
     - Di `incentiveRecapTable` (baris 18376), `incentiveEmployeePrintPages` (baris 18637), dan `printIncentiveBkk` (baris 19011), kolom **`Subsidi Ekstra Transport`** membaca `extra_transport_amount` (`extra_transport_subsidy_amount`, `subsidi_ekstra_transport`) dan `extra_transport_dates` (yang di baris 19260 dicatat sebagai `"Pasuruan subsidy date"`).
     - **Temuan Gap / Masalah**:
       1. Pada `Formula Insentif` (`renderIncentiveFormulaPage()`, baris 18454), bagian `05 · Komponen yang masih placeholder` menampilkan `Ekstra transport` sebagai input mati `"Belum didefinisikan"` dan `INCENTIVE_DEFAULTS.extras.extra_transport` masih `null`, serta `formulaConfigFromForm()` / `applyIncentiveFormula()` belum menyimpan maupun memuat tarif ekstra transport PM ke Pasuruan.
       2. Belum ada helper client untuk mengaudit / memperkaya tampilan tanggal & nominal Ekstra Transport PM ke Pasuruan pada `loadIncentiveEmployeeRecap()` apabila backend mengembalikan penanda kunjungan Pasuruan pada `details` atau belum mengisi `extra_transport_amount` secara otomatis ketika `Pasuruan` diset sebagai Home Base Kedua (tanpa mengubah/menimpa data nominal yang sudah final dari backend bila `extra_transport_amount` sudah terisi!).
       3. Karena `employee.branch` (`Surabaya`) dipertahankan tetap sebagai `Home Base Utama` dan tidak tertimpa saat `Pasuruan` ditambahkan ke `Home Base Kedua`, aturan identifikasi kunjungan PM ke Pasuruan (`job_code = 'PM'` dengan `home base != 'Pasuruan'` yang clock in/out di kantor `Pasuruan` tanpa konfirmasi area) tetap terjaga utuh secara logika.
   - **Desain Perbaikan Audit PM Ekstra Transport Pasuruan**:
     - Perbarui `Formula Insentif` (`renderIncentiveFormulaPage()`, `applyIncentiveFormula()`, `formulaConfigFromForm()`): pisahkan komponen **Ekstra Transport PM (Kunjungan ke Kantor Pasuruan)** dari placeholder menjadi pengaturan aktif (`rkFormulaExtraTransportPmPasuruan`, default `null`/opsional per kunjungan atau nominal tarif yang disimpan di `cfg.extras.extra_transport` / `cfg.extra_transport_pm_pasuruan`) lengkap dengan penjelasan klausul (berlaku untuk `job_code = PM` dengan Home Base Utama bukan `Pasuruan` yang absen di lokasi Kantor `Pasuruan`, tetap berhak meski `Pasuruan` di-set sebagai Home Base Kedua tanpa konfirmasi area).
     - Tambahkan pure helper `rhEnrichIncentiveExtraTransport(rows, formula, employees)` agar bila `hr_get_incentive_employee_recap` sudah mengembalikan `extra_transport_amount`, nilai backend dipertahankan utuh; sedangkan bila backend belum menghitung nominalnya (`extra_transport_amount == null`) namun `formula` menetapkan tarif `extra_transport_pm_pasuruan > 0` dan `details` memuat kunjungan kantor Pasuruan (atau `extra_transport_dates` tidak kosong), preview rekap/slip dapat menghitung estimasi + menandai audit catatan secara konsisten (tetap disertai catatan transparan jika backend RPC `hr_get_incentive_employee_recap` perlu membaca nilai tarif tersebut agar final di database).


### Ringkasan Implementasi & Hasil Verifikasi (`v14.9.8-hris-homebase`)
1. **Perubahan Kode**:
   - **`/index.html`** & **`/sw.js`**: Rilis `v14.9.8-hris-homebase` (`RH_SW_RELEASE = 'v85-hris-homebase'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v85'`).
   - **Settings → Lokasi Karyawan (Home Base Kedua)**:
     - Menambahkan `employeeSecondaryOffices` di `RH_WORK_RULES` (`hr_get_app_rules` / `hr_save_app_rules` + cache lokal), helper murni (`rhBranchKeyPure`, `rhDefaultSecondaryOfficesForEmployee`, `rhResolveEmployeeSecondaryOffices`, `rhApplySecondaryOfficeMutation`, `rhEvaluateMultiOfficeCheck`), kartu **Lokasi Karyawan (Home Base)** di Settings Hub, dan Tab **`3. Lokasi Home Base Kedua`** di halaman Aturan Pekerjaan, Area & Lokasi Kantor (kolom `Home Base Utama` tetap terkunci `"Utama"` sesuai profil karyawan, kolom checkbox per cabang aktif bebas diubah, filter cari `#rkRuleOfficeSearch`, badge `#rkRuleSecondaryCount`, tombol `Reset Default Lokasi`, dan `Simpan`).
     - Mengintegrasikan `S.secondaryOffices` pada `loadBootstrap()`, `refreshAttendanceContext()`, `rhSaveWorkRules()`, `inOfficeCheck()`, `renderGpsUi()`, `initAttMap()`, `drawSecondaryAttMapOffices()`, dan `syncAttMapOffice()` sehingga absensi di Home Base Kedua lolos geofence (`inOffice: true`) tanpa popup konfirmasi area luar (`#ovOutside`).
   - **Klausul Ekstra Transport PM ke Kantor Pasuruan**:
     - Menambahkan Seksi **`05 · Klausul Ekstra Transport PM (Kunjungan ke Kantor Pasuruan)`** (`#rkFormulaExtraTransportPmPasuruan`) di Formula Insentif dan pure helper `rhEnrichIncentiveExtraTransport()` + penanda audit `"Kunjungan Kantor Pasuruan · Ekstra Transport"` di detail Rekap Insentif (`loadIncentiveEmployeeRecap` & `incentiveEmployeeDetailTable`).
   - **`/tests/pure-logic.test.mjs`**: Menambahkan 5 unit test baru (total 23 test).
2. **Hasil Verifikasi Akhir**:
   - **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **23/23 PASS**.
   - **Playwright Headless Chromium (`1440x900`)**:
     - Settings Hub menampilkan kartu **Lokasi Karyawan (Home Base)** tanpa tumpang tindih; Tab **3. Lokasi Home Base Kedua** menampilkan Home Base Utama terkunci (`Utama`), `M. Chadaffi` (`PM`, Surabaya) tercentang default `Pasuruan` (`Default PM`), checklist `Budi Santoso` -> `Pasuruan` memperbarui jumlah multi-lokasi dan mengirim `employeeSecondaryOffices['0030'] = ['Pasuruan']` ke `hr_save_app_rules`, filter pencarian dan `Reset Default Lokasi` bekerja, serta `0` console/page errors.
     - Evaluasi multi-lokasi (`rhEvaluateMultiOfficeCheck`) di koordinat Kantor Pasuruan menghasilkan `{ inOffice: true, outsideByBackend: false, matchedSecondary: true, office: 'Pasuruan' }` dan di luar kedua kantor memilih kantor terdekat (`Surabaya`).
     - Tab **Formula Insentif** menampilkan Seksi `05 · Klausul Ekstra Transport PM (Kunjungan ke Kantor Pasuruan)` dengan input `#rkFormulaExtraTransportPmPasuruan` terisi (`50000`), dan **Rekap Insentif** menampilkan `Subsidi Ekstra Transport` `Rp 50.000`, `Total` `Rp 830.000`, catatan pratinjau lokal, serta label `"Kunjungan Kantor Pasuruan · Ekstra Transport"` pada `Catatan audit`.
   - **Catatan Integrasi Backend (Supabase)**: Validasi lokasi kantor kedua non-PM pada RPC `submit_attendance_with_photo` dan perhitungan final database pada RPC `hr_get_incentive_employee_recap` perlu membaca `app_rules.employeeSecondaryOffices` serta tarif `extra_transport_pm_pasuruan` dari konfigurasi formula di sisi Postgres/SQL agar tersinkronisasi penuh di server.


---

## Analisa & Rencana Perbaikan Lanjutan (`v14.9.9-hris-updates`)

### Segmen N — 5 Perbaikan Operasional HRIS, Sinkronisasi Aturan, Auto-Update PWA/Browser, Print Terisolasi, Penyesuaian Data & Detail Time Off

1. **Lokasi Home Base Kedua (`Pasuruan`) masih meminta persetujuan (contoh Florencia Irena)**:
   - **Hasil Reading (`index.html`)**:
     - `refreshAttendanceContext()` (baris 7105) dan `loadBootstrap()` (baris 7261) memanggil `rhLoadWorkRules(false)`. Di dalam `rhLoadWorkRules()` (baris 4178–4205), cache TTL 5 menit (`300000 ms`) terjadi di tiga lapis sekaligus (`RH_WORK_RULES_LAST_SYNC`, `RHMediaCache.kvGet('workRules')`, dan read-dedupe RPC `hr_get_app_rules` di baris 4344), ditambah inisialisasi `bootWorkRulesFromStorage()`. Akibatnya perangkat karyawan membaca aturan lama sebelum admin menambahkan `Pasuruan` sebagai Home Base Kedua.
     - `rhResolveEmployeeSecondaryOffices()` (baris 4715) dan `rhResolveEmployeeAreaRule()` (baris 4411) memakai kecocokan key persis (`Object.prototype.hasOwnProperty.call(map, nik)`). Perbedaan spasi atau huruf besar/kecil pada NIK membuat aturan tidak terbaca.
     - `resolveSecondaryOfficesForUser()` (baris 7051) memiliki kondisi `forceListRefresh ? await api('getLokasiKantor', ...) : await api('getLokasiKantor', ...)` yang tetap memakai cache RPC 5 menit, hanya membaca `response.list || response.data.list`, serta membatasi status `'AKTIF'` saja (belum menerima `'ACTIVE'`/`aktif === true`).
     - Pada penyimpanan Settings (`paintWorkRulesPage()`, baris 13862), bila `hr_save_app_rules` gagal sinkron server (`remoteSynced === false`), pesan masih terlihat netral; selain itu di sisi backend `submit_attendance_with_photo` SQL, bila aturan di Supabase belum membaca `employeeSecondaryOffices` atau belum tersinkron, server tetap dapat menandai `PENDING_ATASAN`/`PENDING_HR` walau client sudah lolos geofence.
   - **Solusi**:
     - Paksa `rhLoadWorkRules(true)` di `refreshAttendanceContext()` dan `loadBootstrap()` (tetap fallback aman ke aturan lokal bila offline), serta dukung bentuk respons fleksibel dari `hr_get_app_rules`.
     - Tambahkan helper pencocokan NIK ter-normalisasi (trim + case-insensitive) `rhFindMapEntryByNik()` untuk `employeeSecondaryOffices` dan `employeeAreaRules`.
     - Perbaiki `resolveSecondaryOfficesForUser()` & `officeRecordForBranch()` agar menerima status `AKTIF`/`ACTIVE`/boolean aktif, format array/list/`.rows`, serta bypass cache read RPC saat `forceOfficeList` aktif.
     - Tambahkan peringatan jelas saat `remoteSynced === false` pada `paintWorkRulesPage()`, serta catatan diagnostik pada `submitAttendance()` bila client sudah memverifikasi Home Base Kedua (`matchedSecondary && !ATT.outside`) tetapi respons SQL server masih `PENDING_*`.
     - **Catatan SQL Server (Supabase)**: RPC `submit_attendance_with_photo` juga perlu membaca `employeeSecondaryOffices` dari `app_rules` di Postgres agar validasi server mengikuti konfigurasi Home Base Kedua dari Settings tanpa memerlukan persetujuan manual.

2. **Pembaruan Versi Otomatis untuk Pengguna PWA Terpasang maupun Browser Reguler**:
   - **Hasil Reading (`sw.js` & `index.html`)**:
     - Di `sw.js` baris 224–239 (`fetch` mode `navigate`), ketika `index.html` baru rilis terlebih dahulu sebelum `sw.js` aktif, kondisi `body.includes(RH_EXPECTED_HTML_RELEASE)` bernilai salah sehingga Service Worker **membuang HTML jaringan yang baru** dan justru mengembalikan cache HTML versi lama!
     - Di `index.html` baris 5498–5521 (`registerAppServiceWorker`), jika `navigator.serviceWorker.controller` sudah terpasang, aplikasi langsung keluar tanpa memasang listener `updatefound` -> `SKIP_WAITING` + `controllerchange` auto-reload. Selain itu belum ada pemeriksaan periodik `<meta name="reholz-release">` via `fetch('./index.html?_rhv=...', { cache: 'no-store' })` ketika PWA dibuka kembali dari background (`visibilitychange`) atau pengguna browser tanpa SW.
   - **Solusi**:
     - Perbarui `sw.js`: pada `fetch` navigasi, jika respons jaringan `ok` dan merupakan HTML ReHolz valid (`<meta name="reholz-release"`), selalu sajikan respons jaringan terbaru (jangan diturunkan ke cache lama!) sambil memicu `self.registration.update()` bila marker rilis berbeda; tambahkan dukungan pesan `CLEAR_SHELL_CACHES`.
     - Perbarui `index.html`: tambahkan pure helper `rhShouldAutoReloadUpdate()` dengan proteksi anti-loop (`sessionStorage`) dan penundaan saat pengguna sedang merekam kamera/mengirim presensi (`ATT.submitting || CAM.run`), pasang listener `updatefound`/`controllerchange` pada `registerAppServiceWorker()`, dan jalankan `rhCheckForAppUpdate()` saat startup, `visibilitychange`, `online`, dan interval 5 menit.

3. **Rekap Insentif (`Cetak PDF` & `Cetak Rekap` & `Cetak BKK`) Pergeseran / Bocornya Latar Foto Karyawan**:
   - **Hasil Reading (`index.html`)**:
     - `printIncentiveReimbursement()` (baris 19668) menggunakan `rhPrintInIsolatedFrame(...)` di dalam `<iframe>` terpisah sehingga jendela utama tidak pernah tersentuh. Sebaliknya, `printIncentiveEmployeeMode(mode)` (baris 19679–20075) dan `printIncentiveBkk()` (baris 19570) menambahkan class `.rk-printing-incentive` / `.rh-print-standalone` ke `document.body` halaman utama lalu memanggil `window.print()`. Saat media print A4/Letter (`794px`/`816px`) aktif di bawah breakpoint `@media (min-width:1024px)`, `#rhDesk` berubah/tersembunyi dan layar `#s-home.scr.on` yang berisi avatar foto karyawan terlihat di latar belakang.
   - **Solusi**:
     - Perluas `rhPrintInIsolatedFrame(title, html, css, options)` agar mendukung `bodyClass`, menunggu font (`document.fonts.ready`) + gambar selesai dimuat, dan selalu membersihkan frame setelah cetak.
     - Arahkan `printIncentiveEmployeeMode(mode)` (`Cetak PDF` & `Cetak Rekap`) serta `printIncentiveBkk()` untuk mencetak sepenuhnya melalui `rhPrintInIsolatedFrame` dengan menyertakan seluruh gaya cetak persisnya (`#rh-incentive-factor-matrix-minor-fix`, `#rh-incentive-personalfile-revision-css`, `#rh-v146-print-fixes`, `#rh-v14-6-4-clean-settings-and-print`, dan `#rkIncentiveExactPrintCss`) dalam urutan kaskade yang identik, tanpa pernah mengubah `document.body` pada jendela utama. Tambahkan pula proteksi CSS `@media print` di halaman utama (`body.rk-printing-incentive .scr, body.rh-print-standalone .scr { display: none !important; }`).

4. **Manajemen Data → Penyesuaian Data (Selalu Tampil `Reguler` / `Dalam Kantor`)**:
   - **Hasil Reading (`index.html`)**:
     - `loadAdminManageRecords()` (baris 14137–14144) hanya memanggil `adminGetHistory` (`admin_get_attendance_history`), yang hanya mengembalikan kolom dasar (`id, tanggal, jam, tipe, statusApproval`) tanpa `catatan`, `area`, `diLuar`/`outside_location`, `attendance_mode`, `attendance_code`, maupun `office_branch`. Akibatnya baris 14189–14190 selalu jatuh ke fallback `'Dalam Kantor'` dan `'REGULER'`. Tombol `Pilih` juga belum menerjemahkan kode marker seperti `[[RHAREA=A1]]`/`AX`/`SBY` kembali ke opsi select `#rkAdjustArea`.
   - **Solusi**:
     - Saat memuat tab `adjustment` maupun `attendance` pada Manajemen Data, gabungkan `adminGetHistory` dengan pengayaan paralel best-effort dari `hrGetEmployeeHistory`, `hr_get_attendance_monitoring`, dan `hr_get_attendance_summary` untuk rentang bulan terpilih.
     - Tambahkan pure helper `rhParseAttendanceAdjustmentMeta(row, enrichMatch)` untuk mendekode area (`Area 1`–`4`, `Area Lain` / `Area lainnya`, `Area Sekitar`), kode (`DL1..4`, `SDL1..4`, `P/P1..4/PL`, `H`), cabang kantor (`Kantor Pasuruan`, `Kantor Surabaya`), status luar/dalam kantor, mode (`REGULER`, `PIKET`, `STANDBY`), dan catatan bersih. Gunakan helper ini pada tabel dan tombol `Pilih`.

5. **Manajemen Data → Time Off (2 Pengajuan dalam Sehari Tidak Bisa Diklik / Dipilih Sebelum Hapus)**:
   - **Hasil Reading (`index.html`)**:
     - Tabel Time Off pada `loadAdminManageRecords()` (baris 14223–14229) hanya merender baris statis dengan tanggal singkat tanpa jam, tanpa ID, tanpa alasan/catatan penyetuju, dan tanpa handler klik untuk inspeksi detail sebelum tombol `Hapus` ditekan.
   - **Solusi**:
     - Tambahkan pure helper `rhFormatManageTimeOffRow(row)` yang mengekstrak tanggal + jam pengajuan (`dd/mm/yyyy · HH:mm`), `#ID`, kebijakan, periode, durasi/jam, alasan lengkap, delegasi, keterangan luar kantor/sakit, status & catatan atasan/HR, serta informasi lampiran.
     - Simpan `adminManageUI.timeoffRows`, buat baris tabel Time Off interaktif (`data-rk-manage-timeoff-detail` + tombol `Detail` aksesibel dan klik baris aman yang mengabaikan klik langsung tombol `Hapus`), serta sediakan dialog detail `#rkManageTimeOffShade` / `#rkManageTimeOffModal` lengkap dengan tombol **Hapus Pengajuan Ini** untuk pengajuan yang dipilih.

### Ringkasan Implementasi & Hasil Verifikasi (`v14.9.9-hris-updates`)
1. **Perubahan Kode**:
   - **`/sw.js`** (`RH_SW_RELEASE = 'v86-hris-updates'`, `RH_EXPECTED_HTML_RELEASE = 'v14.9.9-hris-updates'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v86'`): menyajikan HTML jaringan yang memiliki `<meta name="reholz-release">` secara langsung pada navigasi (tidak pernah menurunkan versi ke cache lama bila HTML terbit lebih dulu dari SW), memicu `self.registration.update()` saat versi berbeda, dan menambahkan handler `CLEAR_SHELL_CACHES`.
   - **`/index.html`** (`v14.9.9-hris-updates`, SW `./sw.js?v=86`):
     - **Home Base Kedua (contoh Florencia Irena)**: memaksa `rhLoadWorkRules(true)` di `refreshAttendanceContext()` & `loadBootstrap()`, menggunakan `rpcUncached('get_lokasi_kantor', ...)` saat `forceListRefresh`, menoleransi variasi spasi/huruf NIK via `rhFindMapEntryByNik()`, menerima berbagai format respons `hr_get_app_rules` / status kantor `AKTIF`/`ACTIVE`, memberi peringatan eksplisit bila penyimpanan Settings belum sinkron ke server (`!saveRes.remoteSynced`), dan menampilkan catatan diagnostik bila validasi client sudah lolos Home Base Kedua (`matchedSecondary && !ATT.outside`) namun RPC SQL `submit_attendance_with_photo` di Supabase masih mengembalikan `PENDING_*`.
     - **Pembaruan Versi Otomatis (PWA & Browser)**: menambahkan `rhShouldAutoReloadUpdate()`, listener `updatefound` → `SKIP_WAITING` + `controllerchange`, serta `rhCheckForAppUpdate()` otomatis saat startup (3,5 detik), `visibilitychange`, `online`, dan tiap 5 menit (ditunda otomatis bila pengguna sedang memakai kamera/mengirim absen).
     - **Print Terisolasi Rekap Insentif (`Cetak PDF`, `Cetak Rekap`, `Cetak BKK`)**: mengalihkan pencetakan sepenuhnya melalui `rhPrintInIsolatedFrame` (`bodyClass`, menunggu gambar & `document.fonts.ready`) sehingga `document.body` utama dan layar `#s-home` (foto karyawan) tidak pernah terpengaruh atau muncul di latar belakang.
     - **Manajemen Data → Penyesuaian Data & Presensi**: memperkaya baris `adminGetHistory` secara paralel dari `hrGetEmployeeHistory`, `hr_get_attendance_monitoring`, dan `hr_get_attendance_summary`; menambahkan helper `rhParseAttendanceAdjustmentMeta()` (menampilkan lokasi beragam seperti `Area 1`–`4`, `Area Sekitar`, `Area Lain`, `Dalam Kantor · Pasuruan`, mode `Standby`/`Piket`/`Reguler`, memprioritaskan teks area eksplisit terhadap fallback kode `DL1`, membersihkan marker `[[RHAREA=...]]`/`[[RHATT=...]]`/`[[RHMODE=...]]` pada catatan, dan mengisi form `Pilih` dengan tepat).
     - **Manajemen Data → Time Off**: menambahkan helper `rhFormatManageTimeOffRow()` (mendukung alias `durasi_hari`, `status_approval`, `atasan_note`, `hr_note`), baris tabel interaktif + tombol `Detail` (`#ID` & jam pengajuan `dd/mm/yyyy · HH:mm` untuk membedakan 2 pengajuan di hari yang sama), dan modal detail `#rkManageTimeOffShade` / `#rkManageTimeOffModal` lengkap dengan tombol `Hapus Pengajuan Ini`.
   - **`/tests/pure-logic.test.mjs`**: menambahkan 5 unit test baru (total **28 test**).
2. **Hasil Verifikasi Akhir**:
   - **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **28/28 PASS** (`0` gagal).
   - **Build & Lint (`compile_applet` & `lint_applet`)**: **Berhasil tanpa error** (`node --check server.js` lolos).
   - **Verifikasi Browser Headless Chromium (`playwright-cli`)**:
     - **Desktop (`1440x900`) — Penyesuaian Data**: menampilkan lokasi & mode beragam (`Area 2 / Standby`, `Area Sekitar / Reguler`, `Dalam Kantor · Pasuruan / Reguler`) tanpa kebocoran token `[[RHMODE=...]]`, serta tombol `Pilih` mengisi form `#rkAdjustArea`, `#rkAdjustOutside`, `#rkAdjustMode`, dan catatan bersih dengan benar.
     - **Desktop (`1440x900`) — Manajemen Time Off**: 2 pengajuan pada tanggal yang sama (`29/11/2026 · 08:15 · #501` dan `08:22 · #502`) dapat diklik untuk membuka modal detail pengajuan (ID, jam, alasan, catatan atasan), lalu menghapus `#501` secara terarah dengan `#502` tetap terjaga.
     - **Desktop (`1440x900`) — Rekap Insentif (`Cetak PDF` & `Cetak Rekap`)**: kedua aksi cetak berjalan via `#rhIsolatedPrintFrame`, kelas cetak tidak menempel pada `document.body`, dan layar `#s-home` tetap `display: none` di latar belakang.
     - **Auto-Update**: `rhShouldAutoReloadUpdate()` terverifikasi memicu pembaruan saat rilis berbeda, melewati saat rilis sama, dan menunda saat kamera/presensi aktif.
     - **Mobile (`390x844`) — Florencia Irena (`rh-042` vs `RH-042`) di Kantor Pasuruan**: `S.secondaryOffices` memuat `Pasuruan`, layar Clock In menampilkan `Lokasi GPS terbaru · 0 m dari kantor (Pasuruan · Home Base Kedua)` dengan tombol `Lanjut` aktif dan tanpa popup persetujuan luar kantor (`#ovOutside`).
   - **Catatan Server SQL (Supabase)**: sisi aplikasi client kini selalu menyinkronkan `hr_get_app_rules` terbaru dan menoleransi spasi/huruf NIK; agar status akhir di database untuk karyawan Home Base Kedua juga langsung `VALID` (tanpa `PENDING_ATASAN`/`PENDING_HR`), fungsi RPC `submit_attendance_with_photo` di Supabase SQL juga perlu membaca `employeeSecondaryOffices` dari `app_rules`.

---

## Analisa & Solusi Migrasi SQL Supabase (`hr_get_app_rules` / `hr_save_app_rules` & `submit_attendance_with_photo`)

### Segmen O — Error `Could not find the function public.hr_save_app_rules` Saat Menyimpan Home Base Kedua
- **Penyebab**:
  - Frontend (`rhLoadWorkRules` dan `rhSaveWorkRules` di `/index.html`) memanggil RPC `hr_get_app_rules(p_token, p_nik)` dan `hr_save_app_rules(p_token, p_rules)`.
  - Kedua fungsi RPC tersebut belum dibuat di schema `public` database Supabase sehingga PostgREST mengembalikan `Could not find the function public.hr_save_app_rules(p_rules, p_token) in the schema cache`, membuat konfigurasi Home Base Kedua hanya tersimpan lokal di browser admin dan gagal tersinkron ke perangkat karyawan.
- **Solusi SQL (Aman, Idempoten, Memakai Validasi Sesi Bawaan `public.get_my_profile(p_token)`)**:
  1. Membuat tabel `public.rh_app_rules` (RLS aktif tanpa akses langsung `anon`, hanya diakses lewat RPC `SECURITY DEFINER`).
  2. Membuat fungsi `public.hr_get_app_rules(p_token text, p_nik text DEFAULT NULL)` untuk membaca aturan kerja & `employeeSecondaryOffices` bagi seluruh pengguna yang login.
  3. Membuat fungsi `public.hr_save_app_rules(p_token text, p_rules jsonb)` khusus role `SUPERADMIN` untuk menyimpan konfigurasi ke `public.rh_app_rules`.
  4. Membuat fungsi helper `public.rh_get_secondary_branches(p_nik text, p_primary_branch text, p_job_code text)` agar `submit_attendance_with_photo` di server dapat mengecek daftar lokasi kedua karyawan (toleran huruf besar/spasi NIK + default PM → Pasuruan).
  5. Menjalankan `NOTIFY pgrst, 'reload schema';` agar schema cache PostgREST langsung terbarui.

### Segmen P — Sinkronisasi GitHub `hrmbm/risetbaru` (`39bb1cc`) & Audit Langsung Schema Database (`database/AI_CONTEXT_qfnlnaaamgbdfpapalvc (1).txt`)
- **Sinkronisasi Repo**:
  - Kode aplikasi (`index.html`, `sw.js`, `tests/pure-logic.test.mjs`) sudah selaras dengan commit `0344e33`, dan folder `database/AI_CONTEXT_qfnlnaaamgbdfpapalvc (1).txt` (backup schema + fungsi Supabase aktual `qfnlnaaamgbdfpapalvc` tanggal `2026-11-30 08:41 UTC`) telah disinkronkan ke `/database/` (sekaligus dilindungi di `server.js` agar tidak terekspos lewat HTTP).
- **Hasil Audit Kode SQL Sebelumnya vs Database Aktual**:
  1. **Bagian yang sudah tepat**: struktur tabel `public.rh_app_rules` (dengan RLS), nama & parameter RPC `hr_get_app_rules(p_token, p_nik)` dan `hr_save_app_rules(p_token, p_rules)`, format respons JSON `{ ok, rules }`, serta `NOTIFY pgrst, 'reload schema';` sudah cocok 100% dengan pemanggilan client di `index.html`.
  2. **Hal yang perlu diperbaiki/disempurnakan dari audit dump aktual**:
     - **Validasi Sesi**: Database aktual di Supabase tidak memvalidasi sesi lewat `get_my_profile(p_token)`, melainkan memakai helper kanonis **`public.session_karyawan(p_token)`** (mengembalikan baris `public.karyawan`, memverifikasi `app_sessions` + `status_akun = 'AKTIF'`, serta dipakai oleh `hr_save_incentive_formula`, `submit_attendance`, dll.).
     - **Fungsi Presensi yang Sebenarnya Memegang Logika Geofence & PM → Pasuruan**: `submit_attendance_with_photo` ternyata hanya wrapper ke `submit_attendance_with_photo__v12_internal` yang meneruskan ke **`public.submit_attendance(p_token, p_tipe, p_lat, p_lon, p_acc, p_descriptor text, p_catatan, p_address, p_foto_base64)`**; selain itu **`public.submit_dayoff_attendance_with_photo`** juga memiliki salinan pengecekan `job_code = 'PM'` → `Pasuruan` sendiri! Jika kedua fungsi ini tidak ikut diperbarui, karyawan selain `PM` (atau cabang kedua selain Pasuruan) tetap ditolak atau dianggap `PENDING_ATASAN` oleh server saat absen di Home Base Kedua.
     - **Trigger Validasi Luar Kantor**: Trigger `hris_validate_outside_location_attendance()` memvalidasi `NEW.distance_m` terhadap `NEW.branch_target`, sehingga ketika `submit_attendance` memperbarui `v_office` (`branch_target` & `distance_m`) menggunakan `rh_get_secondary_branches(...)`, trigger otomatis mengakui absensi sebagai dalam kantor (`outside_location = false`, `status_approval = 'VALID'`).
     - **Pencatatan Migrasi & Grant Eksekusi**: Menambahkan `GRANT ALL ON FUNCTION ... TO anon, authenticated, service_role;` sesuai konvensi schema aktual dan mencatat kunci migrasi ke `public.hris_feature_migrations`.
- **Lokasi File Migrasi Final**:
  - `database/migrations/20261130_homebase_app_rules_and_attendance.sql` (siap disalin/dijalankan di Supabase SQL Editor).

---

## Analisa & Perbaikan Lanjutan (`v14.10.1-hris-area-nav`)

### Segmen Q — Error `new row for relation "absensi" violates check constraint "absensi_area_check"` Saat Menyetujui Presensi (Masal & Individual)
- **Lokasi**:
  - Client: `/index.html` (`actAbsen`, `approveMySelectedApprovals`, `submitDesktopAttendanceAction`, `adminSaveAttendanceAdjustment`, `rhAttendanceAreaMarker`, serta pure helper baru `rhNormalizeAbsensiAreaValue` dan `rhFormatAttendanceApprovalError`).
  - Database SQL: `/database/migrations/20261202_fix_absensi_area_check.sql`.
- **Akar Masalah**:
  1. Pada pembaruan label UI sebelumnya (`v14.9.5+`), label `'Surabaya & sekitarnya'` diubah ke `'Area Sekitar'` (dan `'Area lainnya'` sering tampil sebagai `'Area Lain'`). Ketika atasan menyetujui pengajuan presensi (baik individual via `actAbsen` / `submitDesktopAttendanceAction` maupun masal via `approveMySelectedApprovals` yang ketiganya memanggil RPC `process_approval`), proses `UPDATE` pada tabel `public.absensi` memicu evaluasi ulang `CHECK` constraint `absensi_area_check`. Jika kolom `area` bernilai `'Area Sekitar'`, `'Area Lain'`, kode mentah (`'SBY'`, `'AX'`, `'A1'`–`'A4'`), atau string kosong `''`, PostgreSQL menolak transaksi (`SQLSTATE 23514`).
  2. Di sisi Penyesuaian Data Admin (`adminSaveAttendanceAdjustment`), parameter `p_catatan` sebelumnya menulis label mentah `[[RHAREA=Area Sekitar]]` / `[[RHAREA=Area lainnya]]` alih-alih token kanonik `[[RHAREA=SBY]]` / `[[RHAREA=AX]]` / `[[RHAREA=A1..A4]]`.
- **Perbaikan yang Diterapkan (Aman Tanpa Mengubah Logika Approval Lainnya)**:
  1. **Migrasi SQL `/database/migrations/20261202_fix_absensi_area_check.sql`** (tanpa menimpa definisi RPC `process_approval` maupun trigger validasi existing agar alur delegasi, notifikasi, dan `attendance_code` tetap 100% utuh):
     - Membuat fungsi `IMMUTABLE` `public.rh_normalize_absensi_area(p_area text, p_catatan text DEFAULT NULL)` untuk menormalkan alias/kode (`A1..A4`, `DL1..4`, `SDL1..4`, `P1..4`, `AX`, `DLL`, `SBY`, string kosong/strip/OFFICE, dan fallback marker `[[RHAREA=...]]` di `catatan`) tanpa mengubah nilai valid existing.
     - Melakukan backfill aman pada baris lama `public.absensi` yang nilai `area`-nya berada di luar daftar kanonik.
     - Memperbarui `CHECK` constraint `absensi_area_check` pada `public.absensi` agar mendukung `NULL` serta seluruh label resmi lama & baru (`'Area 1'`, `'Area 2'`, `'Area 3'`, `'Area 4'`, `'Area lainnya'`, `'Area Lain'`, `'Area Sekitar'`, `'Surabaya & sekitarnya'`, `'Surabaya dan sekitarnya'`, `'Dalam Kantor'`, `'Kantor'`).
     - Memasang trigger `BEFORE INSERT OR UPDATE` bernama `zzz_rh_normalize_absensi_area_trg` (`public.rh_trg_normalize_absensi_area()`) yang berjalan sebelum `CHECK` constraint agar pembaruan baris saat approval individual/masal selalu lolos meski ada data campuran.
     - Mencatat kunci migrasi `'20261202_absensi_area_check_v1'` ke `public.hris_feature_migrations` serta memicu `NOTIFY pgrst, 'reload schema';`.
  2. **Perbaikan Client (`/index.html`)**:
     - Menambahkan helper `rhNormalizeAbsensiAreaValue(areaValue, noteText)` dan `rhFormatAttendanceApprovalError(err)`, lalu memasangnya pada `actAbsen`, `approveMySelectedApprovals`, dan `submitDesktopAttendanceAction` agar jika database produksi belum menjalankan migrasi `20261202_fix_absensi_area_check.sql`, pesan error langsung memberi petunjuk yang jelas.
     - Memperbaiki `adminSaveAttendanceAdjustment` dan mengekspor `window.rhAttendanceAreaMarker` agar catatan penyesuaian absensi selalu menyimpan marker kanonik `[[RHAREA=...]]` dan `p_area` yang ternormalisasi.

### Segmen R — Loop Tombol Kembali di Mobile Setelah Klik / Memproses Persetujuan
- **Lokasi**: `/index.html` (`#s-reimbursement`, `#s-adet`, `#s-cdet`, `#s-rdet`, `rhPushNavHistory`, `rhComputeMobileBackTransition`, `NAV_STACK`, `NAV_NO_STACK`, `RH_HISTORY_TRAIL`, `go`, `goBack`, `popstate`, `restoreLastScreen`, `openApprList`, `actAbsen`, `actCuti`, `actMobileReimbursement`, `switchInboxTab`, `resetRuntimeState`).
- **Akar Masalah**:
  1. Tombol kembali pada ketiga layar detail mobile (`#s-adet`, `#s-cdet`, `#s-rdet`) memanggil `onclick="go(backTarget())"` secara langsung (bukan `goBack(backTarget())`), sehingga menekan kembali dari detail ke `#s-appr` justru memanggil `navPush('s-adet', 's-appr')` dan `history.pushState('s-appr')`. Akibatnya, setelah kembali ke `#s-appr`, menekan kembali sekali lagi (baik tombol di layar maupun tombol fisik ponsel `popstate`) melempar pengguna kembali ke `#s-adet` secara berulang-ulang tanpa pernah kembali ke `#s-inbox` maupun `#s-home`.
  2. `NAV_NO_STACK` belum mengecualikan layar detail (`s-adet`, `s-cdet`, `s-rdet`), `goBack()` tidak menyinkronkan `window.history`, dan aksi `actAbsen` / `actCuti` / `actMobileReimbursement` memanggil `go('s-inbox')` / `openApprList(...)` / `go('s-appr')` dengan `pushState` sehingga layar detail yang sudah selesai tetap tertinggal di belakang `#s-appr` dalam riwayat browser.
- **Perbaikan yang Diterapkan**:
  - Mengubah tombol kembali `#s-adet`, `#s-cdet`, `#s-rdet` ke `onclick="goBack(backTarget())"` dan `#s-reimbursement` ke `onclick="goBack('s-home')"`.
  - Menambahkan pure helper `rhPushNavHistory()` (otomatis membersihkan tumpukan saat kembali ke `s-home` dan memotong siklus bila layar tujuan sudah ada di tumpukan) dan `rhComputeMobileBackTransition()` (melewati layar detail dalam `NAV_NO_STACK = {'s-login','s-splash','s-att','s-adet','s-cdet','s-rdet'}`).
  - Menyinkronkan `NAV_STACK` dengan `RH_HISTORY_TRAIL` (`rhSeq`) di `go(id, mode)` (`'replace'` vs push), `goBack()`, dan listener `popstate` sehingga tombol kembali UI maupun tombol fisik ponsel konsisten melangkah mundur `#s-adet -> #s-appr -> #s-inbox (tab Perlu persetujuan) -> #s-home` tanpa pernah berputar balik ke layar detail.
  - Menambahkan `rhReturnFromApprovalDetail(kind, fallbackScreen)` yang dipakai bersama oleh `actAbsen`, `actCuti`, dan `actMobileReimbursement` agar setelah menyetujui/menolak pengajuan, daftar `#s-appr` diperbarui dan entri detail dibersihkan dari `window.history` & `NAV_STACK`.
  - Memperbarui `restoreLastScreen()` agar jika aplikasi dimuat ulang langsung di `#s-appr`/`#s-inbox`/layar detail, struktur `NAV_STACK` parent tetap terisi rapi.

---

## Ringkasan File yang Diperbarui (`v14.10.1-hris-area-nav`)
1. **`/database/migrations/20261202_fix_absensi_area_check.sql`** *(baru)*: fungsi normalisasi `rh_normalize_absensi_area`, backfill `public.absensi`, pembaruan constraint `absensi_area_check`, trigger `zzz_rh_normalize_absensi_area_trg`, dan reload schema PostgREST.
2. **`/index.html`**: marker rilis `v14.10.1-hris-area-nav` (`./sw.js?v=88`), helper area & navigasi + error formatter approval, perbaikan `adminSaveAttendanceAdjustment`, perbaikan tombol kembali detail & sinkronisasi stack/history mobile.
3. **`/sw.js`**: disinkronkan ke `RH_SW_RELEASE = 'v88-hris-area-nav'`, `RH_EXPECTED_HTML_RELEASE = 'v14.10.1-hris-area-nav'`, `RH_SHELL_CACHE = 'rehholz-app-shell-v88'`.
4. **`/tests/pure-logic.test.mjs`**: penambahan unit test untuk `rhNormalizeAbsensiAreaValue`, `rhFormatAttendanceApprovalError`, `rhPushNavHistory`, `rhComputeMobileBackTransition`, wiring `goBack(backTarget())`, dan isi migrasi `20261202_fix_absensi_area_check.sql`.

## Hasil Pemeriksaan & Verifikasi Akhir (`v14.10.1-hris-area-nav`)
1. **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **35/35 PASS** (`0` gagal).
2. **Build & Lint (`compile_applet` & `lint_applet`)**: **Berhasil tanpa error**.
3. **Verifikasi Browser Headless Chromium (`playwright-cli`, viewport mobile `390x844`)**:
   - **Navigasi Kembali UI & Fisik (`s-home -> s-inbox -> s-appr -> s-adet`)**: menekan tombol kembali di UI maupun `goBack()` fisik berjalan mulus bertahap `s-adet -> s-appr -> s-inbox (tab Perlu persetujuan) -> s-home` tanpa berputar kembali ke layar detail.
   - **Simulasi Error Constraint `absensi_area_check` + Approval Sukses Mobile (`actAbsen`)**: saat RPC `process_approval` mengembalikan error `absensi_area_check`, pesan diagnostik langsung mengarahkan ke migrasi `20261202_fix_absensi_area_check.sql`; saat approval sukses, daftar `#s-appr` berkurang (`2 -> 1`) dan navigasi kembali tetap langsung menuju `#s-inbox -> #s-home` (`0` uncaught `pageerror`).

---

### Segmen S — Revisi v2 Migrasi `20261202_fix_absensi_area_check.sql` (Error `23514` `hris_validate_outside_location_attendance()` line 79)
- **Error Saat Eksekusi SQL v1**:
  - `ERROR: 23514: Pilih Pengaturan Lokasi yang sesuai untuk presensi di luar kantor.` (`CONTEXT: PL/pgSQL function hris_validate_outside_location_attendance() line 79 at RAISE`).
- **Akar Masalah**:
  1. Langkah backfill `UPDATE public.absensi` pada revisi v1 berjalan saat trigger `BEFORE UPDATE` eksisting `hris_validate_outside_location_attendance()` masih aktif, sekaligus menormalkan nilai `area` lama yang kosong (`''`) atau tidak ber-marker `[[RHAREA=...]]` menjadi `NULL`. Saat menyentuh baris historis `outside_location = true`, `hris_validate_outside_location_attendance()` menolak `area = NULL` dan melempar SQLSTATE `23514`.
  2. Trigger normalisasi revisi v1 hanya memakai awalan `zzz_`, padahal di PostgreSQL urutan eksekusi trigger `BEFORE` bersifat alfabetis (`aaa_...` -> `hris_...` -> `zzz_...`).
  3. Pencatatan riwayat migrasi di blok opsional sempat memakai kolom `feature_key`, padahal tabel `public.hris_feature_migrations` menggunakan kolom `migration_key`.
- **Perbaikan Revisi v2 (`/database/migrations/20261202_fix_absensi_area_check.sql`)**:
  1. Melepas constraint `absensi_area_check` terlebih dahulu sebelum backfill.
  2. Memperbarui fungsi `public.rh_normalize_absensi_area(p_area, p_catatan, p_attendance_code, p_outside_location)` agar selain memeriksa marker `[[RHAREA=...]]` juga memakai fallback `attendance_code` (`DL1..4`, `SDL1..4`, `P1..4`, `DLL`, `SDLL`, `PL`) dan menjamin baris `outside_location = true` tidak pernah dikembalikan sebagai `NULL` (fallback aman `'Area lainnya'`).
  3. Menjeda sementara trigger user non-internal pada `public.absensi` (`DISABLE TRIGGER` -> dua `UPDATE` backfill -> `ENABLE TRIGGER` termasuk blok `EXCEPTION`) agar baris historis pra-aturan tetap bersih tanpa terhenti oleh trigger validasi live.
  4. Memasang dua trigger `aaa_rh_normalize_absensi_area_trg` (sebelum `hris_validate_outside_location_attendance()`) dan `zzz_rh_normalize_absensi_area_trg` (sesudahnya, sebelum `CHECK`), serta memperbaiki kolom `migration_key` (`'20261202_absensi_area_check_v2'`).

---

## Analisa & Perbaikan Lanjutan (`v14.11.0-hris-iphone-cancel`)

### Segmen T — Hasil Reading & Analisa 15 Permintaan Pengguna
1. **Pembatalan Pengajuan Reimbursement & Time Off yang Belum Di-approve (Mobile & Desktop)**:
   - Di mobile Time Off (`openCutiDetail`, `renderCutiList`) dan Reimbursement (`paintReimbursementPage`, `buildReimbursementApprovalDetail`), sebelumnya hanya ada aksi approve/reject untuk approver dan belum ada aksi pembatalan oleh pengaju ketika status masih `PENDING`.
   - Pada desktop, `openReimbursementHistoryDetail()` selalu memanggil `openMobileReimbursementDetail()` (membuka layar mobile `#s-rdet` yang tersembunyi di mode desktop), padahal `RHDeskApi.reimbursementView(row)` sudah tersedia untuk membuka modal detail desktop. Selain itu, karyawan biasa (`KARYAWAN`) di desktop `#rkp-timeoffRequest` belum memiliki panel daftar riwayat pengajuan Time Off pribadi untuk melihat/membatalkan pengajuannya.
2. **Pengajuan Pembatalan untuk Pengajuan yang Sudah Di-approve (Alasan + Alur Approval Sama)**:
   - Untuk pengajuan berstatus `DISETUJUI` / `APPROVED`, pengaju memerlukan tombol **Ajukan Pembatalan** dan kolom isian `alasanPembatalan` (wajib >= 3 karakter). Alur persetujuan pembatalan mengikuti persetujuan 2 tahap yang sama (`ATASAN` -> `SUPERADMIN/HR`) lengkap dengan dukungan delegasi approval (`rh_delegators_for_actor`, `rh_actor_has_superadmin_delegation`) dan pemulihan kuota `cuti_tahunan` ketika pembatalan Time Off `CT` disetujui final.
   - Agar antrean persetujuan eksisting tetap aman dan kompatibel dengan database live, ditambahkan RPC khusus `rh_get_pending_cancellation_approvals(p_token)` untuk menyuplai antrean persetujuan pembatalan Time Off & Reimbursement ke `loadApprovalQueueCanonical()`, plus RPC pembatalan `rh_cancel_cuti_request`, `rh_request_cuti_cancellation`, `rh_process_cuti_cancellation`, `rh_cancel_reimbursement_request`, `rh_request_reimbursement_cancellation`, dan `rh_process_reimbursement_cancellation`.
3. **Cegah Time Off Berbeda / Double di Hari yang Sama**:
   - Validasi harus berjalan di dua sisi: helper murni `rhFindOverlappingTimeOff` di client (`submitCuti` mobile & `submitDesktopTimeOffRequest` desktop, memeriksa cache & mengambil `getRiwayatCuti` jika belum dimuat) serta trigger SQL `BEFORE INSERT` `rh_trg_prevent_cuti_overlap()` pada `public.cuti` untuk memblokir rentang `[tanggal_mulai, tanggal_selesai]` yang tumpang tindih dengan pengajuan aktif (`PENDING` atau `DISETUJUI`, bukan `DITOLAK` / `DIBATALKAN`).
4. **Mobile "Laporan Tim Saya" -> Klik Bawahan Buka Histori Kehadiran Karyawan**:
   - Di `#s-team` (`loadTeamActivity`) klik nama sebelumnya memanggil `karOpenDetail` yang hanya untuk admin/HR, sementara di `#s-home` (`renderTeam`) avatar tim belum interaktif. Keduanya diarahkan ke `openTeamMemberHistory(nik, nama)` yang memuat `#s-log` dengan `hrGetEmployeeHistory(nik, y, m)` dan pengelompokan tanggal `rhGroupAttendanceHistoryByDate`.
5. **iPhone PWA Reload & Pembaruan Versi Otomatis**:
   - Di PWA standalone iPhone tidak ada tombol reload browser dan iOS sering membekukan bfcache (`pageshow` `ev.persisted`). Solusi: tambahkan opsi **Muat Ulang Aplikasi** (shell/reload tanpa menghapus sesi login) di `openRefreshOptions()` serta menu di `#s-akun`, aktifkan pengecekan versi `rhCheckForAppUpdate(true)` saat `pageshow`, dan sinkronkan versi HTML/SW ke `v14.11.0-hris-iphone-cancel` / `v89-hris-iphone-cancel`.
6. **Masalah GPS iPhone Sering Macet & Install PWA dari Browser Non-Safari iOS**:
   - Di iOS Safari/WKWebView, `getCurrentPosition({ enableHighAccuracy: true })` kerap hang hingga timeout bila satelit GPS lemah di dalam ruangan. Perbaikan: strategi dual-request & watch restart dengan fallback `enableHighAccuracy: false` jika dalam ~4–5 detik tidak ada respons high-accuracy, pesan error spesifik untuk izin ditolak (`code === 1`), dan helper murni `rhEvaluateGpsFix`.
   - Untuk iOS selain Safari (`CriOS`, `FxiOS`, `EdgiOS`, `OPiOS`, `GSA`, WebView), ditambahkan deteksi `rhDetectIosBrowserKind()` serta tombol **Salin Tautan untuk Safari** (`#rhPwaCopyLinkBtn`) pada `#ovPwaInstallGuide` karena Apple hanya mengizinkan *Add to Home Screen* via Safari.
7. **Manajemen Data -> Penyesuaian Data Hari Ini (`date === todayISO()`)**:
   - Baris 15485 pada `adminSaveAttendanceAdjustment` menolak `action === 'INSERT' && date >= todayISO()`, dan fungsi SQL historis `hr_save_attendance_adjustment` biasanya memakai guard tanggal serupa. Keduanya dilonggarkan menjadi `date > todayISO()` agar admin dapat menambahkan penyesuaian absensi untuk **hari ini** ketika terjadi kendala absen pagi.
8. **Kompatibilitas iPhone Semua Versi**:
   - Menghindari fitur JS modern yang bermasalah di Safari iOS lama (nol regex lookbehind), mempertahankan input mobile minimal `16px` agar iOS tidak auto-zoom, `-webkit-sticky`, `-webkit-overflow-scrolling: touch`, `-webkit-fill-available`, `playsinline` / `webkit-playsinline` video, serta guard `env(safe-area-inset-*)`.
9. **Tombol Checkpoint di Bawah Clock In / Clock Out**:
   - Menambahkan tombol `#btnCheckpoint` rata tengah di bawah `.clock-pill` pada `#s-home` dengan gaya senada yang membuka layar `#s-checkpoint` (`Sedang dalam penambahan fitur`).
10 & 15. **UI Clean (Hapus Panduan Tidak Penting)**:
   - Menghapus teks panduan pengisi/basa-basi seperti `#bootHint` (`✓ Siap`), `"Tanda * wajib diisi."`, `"Kolom bertanda * wajib diisi."`, subjudul penjelasan berlebih di form/riwayat Reimbursement tanpa menghapus validasi maupun pesan error.
11. **Pencatatan Progress Kontinu**:
   - Seluruh temuan reading/analisa, implementasi, dan hasil pengujian dicatat berurutan di `/PROGRESS_ANALYSIS.md`.
12. **Perbaikan Double Sort Header Rekap Absensi & Laporan Absensi**:
   - Aturan CSS global `table th::after` dan `rhInitTableSorting()` sebelumnya menempel pada semua `<table>` termasuk `.rk-att-monitor-table` (`th[data-att-sort]`), `.rk-att-summary-table` (`th[data-summary-sort]`), dan `.rk-employee-directory` (`th[data-emp-sort]`) yang sudah mengelola panah teks dan pengurutan datanya sendiri, sehingga timbul ikon panah ganda dan bentrok DOM sort.
13. **Freeze Header Semua Tabel**:
   - Menjadikan aturan sticky `thead th` pada `.rk-table-wrap`, `.rk-manage-table-wrap`, dan wrapper tabel lain aktif di seluruh ukuran viewport (dengan tinggi scroll terukur) serta membungkus `#rkIncExclusionList` ke dalam `.rk-table-wrap`.
14. **Optimasi Rekap Time Off (`#rkp-cuti`)**:
   - Mengganti `empFind(nik)` dari pencarian linear `O(N)` per baris menjadi lookup map `O(1)`, menambah paginasi bertahap `50` baris (`cutiUI.pageSize = 50`) dengan tombol **Tampilkan lebih banyak**, debounce `160ms` pada input `#rkCutiQ`, dan hidrasi avatar terbatas pada baris yang tampil.

---

### Segmen U — Audit Menyeluruh 15 Poin, Perbaikan Gap Tersembunyi, & 2 Fitur Tambahan (`v14.12.0-hris-checkpoint-announcement`)

#### 1. Pilahan Status 15 Poin (Sudah Dikerjakan vs Gap yang Ditemukan Saat Audit)
- **Sudah Dikerjakan & Terverifikasi (Client)**:
  - **Poin 1** (*Batal pengajuan belum di-approve, mobile & desktop*): tersedia di `renderCutiList`, `openCutiDetail`, `paintReimbursementPage`, `buildReimbursementApprovalDetail`, `renderTimeOffRequestHistory`, `openDesktopCutiDetail`, dan `RHDeskApi.reimbursementView`. **Perbaikan sinkronisasi cache**: `cancelCutiRequest()` kini ikut menyelaraskan `statusAtasan: 'DIBATALKAN'` & `statusHR: 'DIBATALKAN'` pada cache lokal.
  - **Poin 2** (*Ajukan pembatalan setelah disetujui dengan alasan & approval 2 tahap*): implementasi lengkap `submitCutiCancellationRequest`, `submitReimbursementCancellationRequest`, serta `rh_get_pending_cancellation_approvals` di `loadApprovalQueueCanonical()`. *(Catatan: migrasi `20261203_cancellations_overlap_and_today_adjust.sql` wajib sudah dijalankan di Supabase SQL Editor agar RPC & trigger server aktif).*
  - **Poin 4** (*Laporan Tim Saya di mobile -> klik anggota tim buka histori kehadiran*): baris di `#s-home` (`renderTeam`) dan `#s-team` (`loadTeamActivity`) memanggil `openTeamMemberHistory(x.nik, x.nama)` dan merender histori harian di `#s-log`.
  - **Poin 5** (*PWA iPhone reload & auto-update*): opsi **Muat Ulang Aplikasi** (`reloadAppShellOnly`), auto-cek versi saat `pageshow` / `visibilitychange` / `online`, dan sinkronisasi versi HTML/SW (`v14.12.0` / `v90`).
  - **Poin 6** (*GPS iPhone & install dari browser selain Safari*): `refreshGps` memakai dual-request + fallback `enableHighAccuracy: false` setelah 4,5 detik + hard timeout 11,5 detik; `#ovPwaInstallGuide` mendeteksi browser non-Safari iOS (`rhDetectIosBrowserKind`) dengan tombol **Salin Tautan untuk Safari**.
  - **Poin 7** (*Penyesuaian Data hari ini*): validasi client `rhIsValidAdjustmentDate` mengizinkan `date <= todayISO()` untuk `INSERT` dan `UPDATE`. *(Bergantung pada `20261203_cancellations_overlap_and_today_adjust.sql` di Supabase).*
  - **Poin 8** (*Kompatibilitas iPhone semua versi*): 0 regex lookbehind, input mobile `16px`, `-webkit-sticky`, `-webkit-overflow-scrolling: touch`, `100dvh`/`-webkit-fill-available`, `playsinline`, guard safe-area.
  - **Poin 9** (*Tombol Checkpoint di bawah Clock In/Out*): `#btnCheckpoint` menuju `#s-checkpoint` (`Sedang dalam penambahan fitur`) — sekaligus ditingkatkan tampilannya pada Tambahan #1.
  - **Poin 10 & 15** (*UI Clean tanpa panduan berlebihan*): teks panduan basa-basi dihapus dan catatan sinkronisasi kalender `#rkCalSyncNote` disesuaikan ke bahasa Indonesia ringkas.
  - **Poin 11** (*Catatan progress*): seluruh hasil analisa dan perubahan ditulis kontinu di `PROGRESS_ANALYSIS.md`.
- **Gap / Bug Tersembunyi yang Ditemukan Saat Audit & Telah Diperbaiki (`v14.12.0`)**:
  - **Poin 3 (*Bug Argumen `rhFindOverlappingTimeOff`*)**: definisi fungsi menerima 4 parameter `(existingList, startDate, endDate, excludeId)`, tetapi pemanggil di `submitCuti` (mobile) dan `submitDesktopTimeOffRequest` (desktop) sebelumnya mengirim 5 argumen dengan `S.user.nik` sebagai argumen ke-2 sehingga pengecekan tanggal selalu gagal (`return null`). Diperbaiki dengan memfilter baris milik `S.user.nik` terlebih dahulu lalu memanggil `rhFindOverlappingTimeOff(ownRows, mulai, selesai, null)` pada mobile maupun desktop.
  - **Poin 14 (*Optimasi Rekap Time Off `#rkp-cuti`*)**: `empCurrentList()` sebelumnya membuat array baru `(DATA.karList || []).map(empNormalize)` setiap kali dipanggil saat halaman Daftar Karyawan belum pernah dibuka, sehingga `_empLookupCache` di `empFind(nik)` selalu cache-miss dan menormalisasi ulang seluruh karyawan di setiap baris `paintCuti()`. Diperbaiki dengan memoize `_empFallbackNormCache` (lookup menjadi `O(1)` per baris), menghapus `.map(empNormalize)` ganda di `empManagerOf`/`empSubordinatesOf`, dan menjaga hidrasi foto hanya bila elemen wajah ada.
  - **Poin 12 & 13 (*Double sort & Freeze header*)**: ditambahkan `data-no-auto-sort="1"` pada kolom `Aksi` tabel `#rkp-cuti`, `#rkp-delegation`, dan riwayat `#rkp-timeoffRequest`, serta cakupan `border-collapse: separate; border-spacing: 0` ke semua `.rk-table-wrap table` dan `.rk-employee-directory-wrap table` agar `position: sticky` stabil di semua browser termasuk iOS Safari.

#### 2. Implementasi 2 Tambahan Pengguna
1. **Tambahan #1 — Peningkatan Visibilitas Tombol `Checkpoint` (`#btnCheckpoint`)**:
   - Gaya `.checkpoint-pill-btn` diperbarui menjadi gradien hijau ReHolz ber-kontras tinggi (`linear-gradient(135deg, #007850 0%, #005C3D 100%)`), border `#004C33`, teks & ikon pin lokasi `#FFFFFF`, serta bayangan halus sehingga senada dengan tema Clock In / Clock Out dan jauh lebih menonjol di tengah.
2. **Tambahan #2 — Slot Pengumuman di Bawah Mobile + Popup + Settings Superadmin**:
   - Menambahkan **Pengumuman** pada `SETTINGS_SUBPAGES` dan Hub **Settings** (`#rkp-announcement`), lengkap dengan toggle aktif/nonaktif, judul, isi pengumuman, pratinjau mobile langsung, dan penyimpanan lewat `rhWorkRules.save()` ke `hr_app_rules` (`RH_WORK_RULES.announcement`).
   - Menambahkan slot `#homeAnnouncementSlot` di bagian paling bawah `#s-home .wrap` (di bawah `#teamBlock`) yang tampil otomatis saat pengumuman aktif, dan saat diklik membuka popup modal `#ovAnnouncement` berisi judul, isi pengumuman lengkap, dan info pembaruan.

---

### Segmen V — Perbaikan Error SQL `42P01: relation "public.cuti" does not exist` pada Migrasi `20261203`
- **Error Saat Eksekusi di Supabase SQL Editor**:
  - `ERROR: 42P01: relation "public.cuti" does not exist` (`CONTEXT: compilation of PL/pgSQL function "rh_cancel_cuti_request" near line 4`).
- **Akar Masalah**:
  - Revisi v1 pada `/database/migrations/20261203_cancellations_overlap_and_today_adjust.sql` menaruh `v_row public.cuti%ROWTYPE` dan kueri statis `FROM public.cuti` / `UPDATE public.cuti` di dalam body fungsi PL/pgSQL (`rh_prevent_cuti_overlap`, `rh_cancel_cuti_request`, `rh_request_cuti_cancellation`, `rh_process_cuti_cancellation`, dan `rh_get_pending_cancellation_approvals`), serta `UPDATE public.cuti_tahunan`.
  - PostgreSQL memvalidasi `%ROWTYPE` dan referensi tabel statis saat kompilasi `CREATE FUNCTION`, sehingga langsung gagal dengan kode `42P01` ketika nama tabel Time Off aktual di Supabase bukan `public.cuti`.
- **Perbaikan Revisi v2 (`/database/migrations/20261203_cancellations_overlap_and_today_adjust.sql`)**:
  1. Menambahkan helper deteksi dinamis berbasis `pg_catalog` & inspeksi definisi RPC eksisting (`submit_cuti`, `process_cuti_approval`, `get_riwayat_cuti`, `get_my_timeoff_request_detail`, `hr_get_leave_list_v2`, serta pemindaian kolom `information_schema`/`pg_attribute`): `public.rh_cuti_table_name()`, `public.rh_cuti_schema_info()`, `public.rh_cuti_quota_table_name()`, dan perluasan `public.rh_reimbursement_table_name()`.
  2. Menghilangkan seluruh referensi statis waktu-kompilasi ke `public.cuti`, `public.cuti%ROWTYPE`, maupun `public.cuti_tahunan`; seluruh fungsi & trigger kini memakai `jsonb` + `EXECUTE format(...)` dengan adaptasi nama kolom aktual (`id`/`request_id`, `employee_id`/`nik`, `kode_cuti`/`kode`, `tanggal_mulai`/`start_date`, `tanggal_selesai`/`end_date`, `status_atasan`/`status_hr`/`status`).
  3. Menambahkan guard `IS NOT NULL` sebelum `daterange` pada `rh_prevent_cuti_overlap()` untuk mencegah rentang tak terbatas pada baris lama, constraint `NOT VALID` agar baris historis tidak memicu `23514`, serta pesan diagnostik daftar tabel `public` bila tabel Time Off tetap tidak ditemukan.

---

### Segmen W — Perbaikan Tampilan Mobile Detail Time Off, Pembatalan Pengajuan Mobile, & Proporsi Foto/Peta Presensi (`v14.13.0-hris-mobile-fixes`)

#### 1. Hasil Reading & Analisa 3 Poin Koreksi Pengguna
1. **Pembatalan Time Off & Reimbursement di Mobile**:
   - Tombol pembatalan dan kotak alasan `.rk-cuti-cancel-box` sebelumnya hanya memiliki CSS di bawah scope desktop (`body.rh-desk-on`) dan tidak ter-style di mobile; tombol ghost Reimbursement `#reimbursementApp .rk-btn-xs.ghost` belum memiliki rule CSS mobile.
   - Fungsi `openReimbursementHistoryDetail` yang dipanggil oleh `onclick="..."` pada daftar riwayat & tombol **Ajukan Pembatalan** di mobile `#s-reimbursement` ternyata belum diekspor ke `window` dari `<script type="module">`, sehingga klik pada item riwayat maupun tombol pembatalan Reimbursement di mobile gagal memanggil handler.
   - Data `DATA.cutiList` mobile dan helper pembatalan (`rhCanDirectCancelTimeOff`, `rhCanRequestCancelTimeOff`, `rhCanDirectCancelReimbursement`, `rhCanRequestCancelReimbursement`) belum memetakan varian kolom (`manager_status`, `hr_status`, `superadmin_status`, `status`, `final_status`, `approval_status`, `MENUNGGU_*`, `PENDING_*`). Selain itu, membuka pengajuan milik sendiri lewat tab Inbox ("Untuk Anda") bisa terbaca `fromAppr = true` dan menyembunyikan kontrol pembatalan, serta posisi kotak alasan berada di bawah pratinjau lampiran yang tinggi.
2. **Ruang Kosong Besar di Atas Detail Mobile Time Off & Layar Detail Terkait (`#s-cdet`, `#s-rdet`, `#s-adet`)**:
   - Kelas `.det-hero` selalu memaksa `height: 220px` bahkan pada `#s-cdet` yang tidak memiliki peta maupun foto bukti, sehingga meninggalkan blok hijau kosong 220px di atas `.det-body` (persis seperti foto lampiran pengguna). Hal serupa terjadi pada `.rh-reim-evidence-hero` (`min-height: 176px`) ketika Reimbursement tidak memiliki lampiran, serta `#s-cdet`/`#s-rdet` kekurangan safe-area `padding-bottom` sehingga lampiran PDF/nama file di bawah terpotong bar navigasi ponsel.
3. **Foto Bocor & Proporsi Peta/Foto di Persetujuan Presensi Dinas Luar (`#s-adet`)**:
   - `.det-hero`, `.map-half`, dan `.ph-half` memakai `overflow: visible` dan pembagian tidak simetris (`52%` / `48%`), sementara aturan CSS `#adEvidenceBox img { max-height: 260px; object-fit: contain; border-radius: 10px; }` di bagian bawah CSS bentrok dengan tinggi `.det-hero` (`220px`) sehingga foto selfie portrait meluber ke luar wadah dan tidak proporsional terhadap peta Leaflet; selain itu `.det-pill` (`z-index: 2`) kalah tinggi dari layer Leaflet (`z-index: 400`).

#### 2. Perbaikan yang Diterapkan (`v14.13.0-hris-mobile-fixes`)
1. **`/index.html`**:
   - Menambahkan helper `rhExtractTimeOffStatusPair` & `rhNormalizeMobileCutiRow`, memperbarui `rhNormalizeCancelState`, `rhCanDirectCancelTimeOff`, `rhCanRequestCancelTimeOff`, `rhCanDirectCancelReimbursement`, `rhCanRequestCancelReimbursement`, `loadCutiList`, `loadCutiListSilent`, `renderCutiList`, `cutiStatus`, `openCutiDetail`, serta `handleMobileNotificationClick` (`data-notif-my-request="1"`) agar pembatalan pengajuan Time Off & Reimbursement (baik **Batalkan Pengajuan** saat pending maupun **Ajukan Pembatalan** ber-alasan saat disetujui) konsisten tampil, bisa diklik di mobile, dan otomatis fokus ke kolom alasan pembatalan.
   - Mengekspor `openReimbursementHistoryDetail`, `openMobileReimbursementDetail`, dan `renderAbsenDetail` ke `window` agar seluruh `onclick` inline mobile bekerja tanpa error scope module.
   - Menambahkan gaya mobile untuk `.rk-cuti-cancel-box` dan `#reimbursementApp .rk-btn-xs.ghost`, memindahkan blok kontrol pembatalan ke atas pratinjau lampiran, membatasi tinggi pratinjau PDF/gambar di mobile agar tetap proporsional, serta menambahkan `padding-bottom: calc(36px + env(safe-area-inset-bottom))` dan `word-break: break-all` pada tautan nama file lampiran.
   - Memperbarui `.det-hero` dengan varian `.det-hero.is-status-only` (tinggi kompak menyesuaikan pill status, menghilangkan ruang kosong 220px pada `#s-cdet` dan `#s-adet` tanpa media), `.rh-reim-evidence-hero.is-compact` pada `#s-rdet` tanpa lampiran, serta `.det-hero.is-split` (`grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); gap: 2px; height: clamp(200px, 30dvh, 240px); overflow: hidden;`) dan `#adEvidenceBox img { width: 100%; height: 100%; max-height: 100%; object-fit: cover; object-position: center 20%; border-radius: 0; }` dengan `.det-pill { z-index: 600 }` di `#s-adet`.
   - Menyinkronkan versi ke `RH_HTML_RELEASE = 'v14.13.0-hris-mobile-fixes'`, `RH_DISPLAY_VERSION = 'v14.13.0'`, dan registrasi `./sw.js?v=91`.
2. **`/sw.js`**:
   - Menyinkronkan `RH_SW_RELEASE = 'v91-hris-mobile-fixes'`, `RH_EXPECTED_HTML_RELEASE = 'v14.13.0-hris-mobile-fixes'`, dan `RH_SHELL_CACHE = 'rehholz-app-shell-v91'`.
3. **`/tests/pure-logic.test.mjs`**:
   - Menambahkan unit test untuk `rhExtractTimeOffStatusPair`, varian status pembatalan mobile Time Off & Reimbursement, rule CSS `.det-hero.is-status-only`, `.det-hero.is-split`, `#adEvidenceBox img`, `.rh-reim-evidence-hero.is-compact`, `#reimbursementApp .rk-btn-xs.ghost`, `data-notif-my-request="1"`, serta ekspor `window.openReimbursementHistoryDetail`.

#### 3. Hasil Pengujian & Verifikasi (`v14.13.0-hris-mobile-fixes`)
1. **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **43/43 PASS** (`0` gagal).
2. **Build & Lint (`compile_applet` & `lint_applet`)**: **Berhasil tanpa error**.
3. **Verifikasi Visual Browser Mobile (`playwright-cli`, viewport `390x844`)**:
   - `#s-cuti` -> klik **Ajukan Pembatalan** -> `#s-cdet`: header `.det-hero.is-status-only` kompak (tanpa ruang kosong 220px), kotak alasan & tombol **Ajukan Pembatalan** tampil rapi dan jelas tanpa terpotong.
   - `#s-reimbursement` -> klik **Ajukan Pembatalan** -> `#s-rdet`: header `.rh-reim-evidence-hero.is-compact` kompak, kotak alasan pembatalan tampil rapi di mobile.
   - `#s-adet` (Presensi dinas luar dengan peta Leaflet + foto selfie portrait tinggi `300x540`): peta dan foto terbagi tepat 50/50 sejajar, pill status tampil rapi di atas batas peta/foto, dan foto terpotong bersih di dalam frame tanpa kebocoran ke body (`0` console error/warning).

---

## Segmen X — Audit Lanjutan, Hasil Reading & Temuan Gap (`v14.14.0` → `v14.15.0`)

Hasil pembacaan mendalam seluruh modul di `/index.html`, `/sw.js`, dan `/tests/pure-logic.test.mjs` sebelum implementasi lanjutan:

1. **Sinkronisasi Istilah Lokasi, Kode Absensi & Perhitungan Laporan**:
   - `rhNormalizeAreaDisplay` pada `/index.html` belum menangani masukan legacy `Area 5` / `A5` baik di note marker `[[RHAREA=...]]` maupun teks polos (`Area 5` / `A5` harus dipetakan ke `Area Lain` atau `Area lainnya`).
   - Tabel **Rekap Absensi** (`#rkp-att` / `attMonColumns`) belum menampilkan kolom `Kode Absensi` yang dihitung melalui helper kanonik `rhResolveStandardAttendanceCode`, berbeda dengan **Laporan Absensi** (`#rkp-rekap`) dan **Audit Insentif** (`#rkp-incentive-employee`), serta `attMonIsOutside` / `attMonLocationSetting` belum mengecek marker `[[RHAREA=...]]` dan menormalkan nama pengaturan lokasi.
   - Pada cetak Slip PDF Insentif (`incentiveEmployeePrintPages` → `areaInfo`), key `AREA LAIN` belum memiliki fallback ke alias `AREA_LAIN` / `AREA 5` / `Area Lain` dan perhitungan tarif per hari saat `rate === null && count > 0 && amount > 0`, sementara seluruh agregasi total slip, Cetak Rekap, dan Cetak BKK sudah dikunci lewat `rhComputeIncentiveRowTotals` & `rhComputeIncentiveBkkBreakdown`.
2. **Audit Peran `ADMIN` & Kontrol Menu/Izin Fleksibel (Desktop + Mobile)**:
   - Di beberapa halaman konfigurasi Settings (`renderWorkRulesPage`, `paintApprovalDelegationPage`, `paintAnnouncementSettingsPage`, `renderIncentiveSignatoriesPage`, `renderIncentiveLimitsPage`, `renderIncentiveFormulaPage`, `renderIncentiveExclusionsPage`, `saveIncentiveUnderpayment`, `paintUsers`/`userSetRole`, serta `dashEnsureModal`), masih tertulis `isSuperAdminRole()` secara statis alih-alih `canEditMasterData()`. Akibatnya toggle izin `editMasterData` untuk role `ADMIN` (atau role lain) pada menu **Hak Akses & Menu Role** tidak berdampak pada modul-modul tersebut. Halaman **Hak Akses & Menu Role** (`#rkp-roleaccess`) dan **Manajemen Data / Hapus Data** (`#rkp-manage`) tetap harus dikunci khusus `SUPERADMIN` demi integritas keamanan.
   - `renderPendingTrackingPage()` dan `renderMyApprovalsPage()` masih memeriksa `isHR()` bukan `isDesktopAdmin()`.
   - Navigasi mobile (`ROLE_GATE`, `go()`, `restoreLastScreen()`, `enterApp()`, `applyRoleMenus()`, `renderTeam()`, `#itab1` / `switchInboxTab()`) belum seluruhnya mengikuti konfigurasi `mobileMenus` & `selfService` dari `RH_WORK_RULES.rolePermissions`.
3. **Konfigurasi Wajib/Opsional Lampiran Time Off di Settings (Belum Ada)**:
   - Mobile `#s-cuti` (`onCutiKode` / `submitCuti`) dan Desktop `#rkp-timeoffRequest` (`updateDesktopTimeOffFormMeta` / `submitDesktopTimeOffRequest`) masih menampilkan `Lampiran (opsional)` secara statis tanpa membaca kebijakan Settings yang persisten di `hr_app_rules` dan tanpa memblokir pengiriman saat lampiran disetel wajib.
   - Belum ada subhalaman dan kartu menu di Settings (`#rkp-timeoffattach`) untuk mengatur mode `CUSTOM` per jenis Time Off, `ALL_REQUIRED`, atau `ALL_OPTIONAL`.
4. **Checkpoint Sales, Rute Pin Merah, Optimasi Performa & Egress, serta UI Clean**:
   - RPC `rh_get_sales_checkpoints` dan `rh_get_my_checkpoints` belum masuk `rhReadTtlForFnPure` maupun diinvalidasi oleh `submitCheckpoint()`, sehingga perpindahan antar menu `Sales` dan `Persebaran Karyawan` masih melakukan fetch ulang.
   - `summaryV10Filtered()` pada **Laporan Absensi** menghitung `summaryV10Row(x)` berulang kali saat filter, sort, paint tabel, dan export Excel.
   - `paintUsers()`, `pfileEmployee()`, `signatoryEmployeeById()`, dan `incentiveLedgerBankLabel()` masih melakukan scan `O(N)` berulang per baris; `loadIncentiveEmployeeRecap()` langsung merender seluruh tabel audit detail sekaligus ketika memilih `Semua Karyawan`.
   - `renderDash()` mengosongkan dan membangun ulang DOM utama pada cache hit, dan `fillDashExtras()` selalu memanggil `hr_get_leave_list_v2` tanpa memo TTL singkat.
   - Beberapa judul/subjudul instruksional yang tidak diperlukan masih tampil pada UI desktop & checkpoint GPS.
5. **Kegagalan Pre-existing Unit Test (`/tests/pure-logic.test.mjs`)**:
   - Baris `181` hanya memotong `500` karakter dari `rhReimbursementCanSubmitUser`, terpotong sebelum `'SUPERADMIN'` dan `isSuperadmin` sehingga `1` dari `49` tes awal gagal.

---

## Segmen Y — Implementasi Lengkap, Optimasi, & Hasil Verifikasi (`v14.15.0-hris-audit-timeoff-attach`)

### 1. Perubahan yang Diterapkan

1. **`/index.html` (`v14.15.0-hris-audit-timeoff-attach`, SW `./sw.js?v=93`)**:
   - **Konfigurasi Wajib/Opsional Lampiran Time Off di Settings**:
     - Menambahkan konstanta `RH_DEFAULT_REQUIRED_TIMEOFF_CODES` dan helper murni `rhDefaultTimeOffAttachmentRules()`, `rhNormalizeTimeOffAttachmentRules()`, dan `rhResolveTimeOffAttachmentRequired(rules, kode, masterRows)`, serta menyimpannya ke dalam `RH_WORK_RULES.timeoffAttachmentRules` (`hr_app_rules`).
     - Menambahkan section `<section class="rk-page" id="rkp-timeoffattach"></section>`, kartu Settings Hub **"Lampiran Time Off"**, dan halaman konfigurasi lengkap (mode `CUSTOM` per kode cuti/izin, `ALL_REQUIRED`, `ALL_OPTIONAL`, pencarian `#rkToaSearch`, tombol reset & simpan `#rkToaSaveBtn` yang mematuhi `canEditMasterData()`).
     - Memperbarui form Time Off Mobile (`#s-cuti`: `onCutiKode()`, `submitCuti()`) dan Desktop (`#rkp-timeoffRequest`: `updateDesktopTimeOffFormMeta()`, `window.__rkRefreshTimeOffAttachment`, `submitDesktopTimeOffRequest()`) agar label lampiran berubah dinamis (`Lampiran * (Wajib)` vs `Lampiran (opsional)`) dan memblokir pengajuan jika dokumen wajib belum diunggah.
   - **Sinkronisasi Istilah Lokasi, Kode Absensi & Perhitungan Laporan**:
     - Memperbarui `rhNormalizeAreaDisplay` agar alias legacy `Area 5` / `A5` dan marker `[[RHAREA=A5]]` otomatis dipetakan ke `Area Lain` / `Area lainnya`.
     - Menambahkan kolom & ekspor Excel **`Kode Absensi`** (`attMonAttendanceCode()` memakai `rhResolveStandardAttendanceCode`) pada tabel **Rekap Absensi** (`#rkp-att` / `attMonColumns` 20 kolom), serta menyempurnakan `attMonIsOutside` & `attMonLocationSetting`.
     - Menambahkan fallback alias `AREA LAIN` (`AREA_LAIN`, `AREA 5`, `AREA5`, `Area Lain`) dan estimasi tarif harian pada cetak Slip PDF Insentif (`incentiveEmployeePrintPages()` -> `areaInfo`), menjaga sinkronisasi penuh antar seluruh laporan & perhitungan manual.
   - **Audit Peran `ADMIN`, Kontrol Menu Fleksibel & Mobile Gate**:
     - Memperbarui hak tulis di modul Settings non-destruktif (`renderWorkRulesPage`, `delegation`, `announcement`, `dashEnsureModal`, `renderEmpPage`, `incentiveSignatories`, `incentiveLimits`, `incentiveFormula`, `incentiveExclusions`, `saveIncentiveUnderpayment`) menggunakan `canEditMasterData()`, serta `renderPendingTrackingPage()` & `renderMyApprovalsPage()` menggunakan `isDesktopAdmin()`.
     - Tetap mengunci halaman **Hak Akses & Menu Role** (`#rkp-roleaccess` -> `isSuperAdminRole()`) dan **Manajemen Data / Hapus Data** (`#rkp-manage` -> `desktopRole() === 'SUPERADMIN'`) khusus untuk `SUPERADMIN`.
     - Menambahkan `isMobileScreenAllowed(scr)` serta menghubungkan `go()`, `restoreLastScreen()`, `enterApp()`, `applyRoleMenus()`, `syncReimbursementMenuVisibility()`, `renderTeam()`, dan `switchInboxTab(1)` secara dinamis ke konfigurasi `RH_WORK_RULES.rolePermissions`.
   - **Optimasi Performa, Hemat Egress & UI Clean**:
     - Memasukkan `rh_get_sales_checkpoints` dan `rh_get_my_checkpoints` ke read cache 45 detik (`rhReadTtlForFnPure`) + invalidasi otomatis `rhReadInvalidateByFn(/^rh_get_.*checkpoints/i)` pada `submitCheckpoint()`.
     - Mengoptimalkan `renderDash()` (fast-path pembaruan metrik tanpa membangun ulang DOM pada cache hit) & `fillDashExtras()` (memo 60 detik untuk `hr_get_leave_list_v2` / `hr_leave_yearly_stats`).
     - Mengoptimalkan **Laporan Absensi** (`summaryV10RowCached` dengan `WeakMap` per-pass untuk filter, sort, render tabel, dan ekspor XLSX), lookup karyawan `O(1)` (`empFind()` pada `pfileEmployee`, `signatoryEmployeeById`, `incentiveLedgerBankLabel`, serta agregasi satu-pass `usersBuildDirectReportCounts()` di `paintUsers()`), dan rendering malas `<details class="rk-card rk-inc-audit-details">` pada **Audit Insentif** agar mode `Semua Karyawan` ringan.
     - Membersihkan subjudul/teks panduan berlebih pada header halaman desktop & **Hak Akses & Menu Role**.

2. **`/sw.js`**:
   - Disinkronkan ke `RH_SW_RELEASE = 'v93-hris-audit-timeoff-attach'`, `RH_EXPECTED_HTML_RELEASE = 'v14.15.0-hris-audit-timeoff-attach'`, dan `RH_SHELL_CACHE = 'rehholz-app-shell-v93'`.

3. **`/tests/pure-logic.test.mjs`**:
   - Memperbaiki pemotongan snippet pada tes baris `181` (menggunakan batas `function rhCanActReimbursementRow(`) dan memperbarui pengecekan sinkronisasi rilis ke `v93` / `v14.15.0`.
   - Menambahkan 2 suite unit test baru untuk menguji aturan `rhResolveTimeOffAttachmentRequired` (`ALL_REQUIRED`, `ALL_OPTIONAL`, `CUSTOM`, `masterRows`, `RH_DEFAULT_REQUIRED_TIMEOFF_CODES`), normalisasi `Area 5` / `A5`, kolom & ekspor `Kode Absensi` di Rekap Absensi, cache & invalidasi checkpoint, memoization `summaryV10RowCached`, lazy `.rk-inc-audit-details`, serta konsistensi gerbang `canEditMasterData()` vs `SUPERADMIN`-only.

### 2. Hasil Verifikasi Akhir (`v14.15.0-hris-audit-timeoff-attach`)
- **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **51/51 PASS** (`0` gagal).
- **Build & Lint (`compile_applet` & `lint_applet`)**: Dicek bersama pada tahap verifikasi akhir.
- **Server & Preview (`http://localhost:3000/`)**: Verifikasi HTTP `200 OK` setelah restart dev server.

---

## Segmen Z — Audit Objektif Kode Laporan (Kasus M. Chadaffi 27 Nov 2026), Penyederhanaan Sales & Form Checkpoint Mobile (`v14.16.0-hris-sync-sales-cp`)

### 1. Hasil Analisa & Audit Objektif
1. **Penyebab Utama Selisih Kode Absensi (`H` di Laporan Absensi vs `DL1` di Audit Insentif, contoh M. Chadaffi tgl 27 Nov 2026)**:
   - Pada `hr_get_attendance_summary`, hari campuran (Clock In di luar lokasi `Area 1` + Clock Out `Dalam Kantor`, atau kolom ringkasan mengembalikan `attendance_code: 'H'`) kehilangan metadata area/mode karena baris ringkasan hanya mengambil `attendance_code` generik `'H'` / `area: 'Dalam Kantor'`, sementara seluruh event mentah tersimpan akurat pada `hr_get_attendance_monitoring` (Clock In `Area 1` berstatus `DISETUJUI`).
   - Selain itu, `rhResolveStandardAttendanceCode()` sebelumnya melakukan *early return* ketika `attendance_code` bernilai `'H'` (atau `'P'`, `'DL'`, `'SDL'`) sebelum memeriksa `clock_in_area`, `outside_rate_key`, `[[RHAREA=...]]`, `[[RHATT=...]]`, maupun `attendance_mode`; regex marker `[[RHAREA=...]]` juga belum mencakup `A5`, dan `SDR` di luar kantor belum otomatis diturunkan ke `SDR-DL1..L`.
   - `attMonIsOutside()` di Rekap Absensi dan `detailAreaNorm()` di Cetak PDF Slip Insentif juga belum memeriksa fallback area/rate key saat `outside_location` bernilai `false` pada event campuran.
2. **Menu Sales Desktop (`#rkp-sales`)**: Filter dropdown `Nama Sales` (`#rkSalesEmp`) dan `Mode Transport` (`#rkSalesMode`) tidak diperlukan karena pencarian teks bebas dan rentang tanggal sudah mencukupi.
3. **Form Checkpoint Mobile (`#s-checkpoint`) & Chaining `Start dari`**:
   - Masih terdapat kartu judul panduan (`Catat Rute Kunjungan` + badge), tombol pilihan cepat `Remarks`, serta teks placeholder contoh isian pada input.
   - Pada checkpoint kedua dan seterusnya di hari yang sama, field `Start dari` harus otomatis terisi dari titik checkpoint sebelumnya (`Firma` bila diisi, atau koordinat `Tiba di` bila `Firma` kosong).

### 2. Perubahan yang Diterapkan
1. **`/index.html` (`v14.16.0-hris-sync-sales-cp`, SW `./sw.js?v=94`)**:
   - **Sinkronisasi Kode Absensi Antar-Laporan**:
     - Memperbarui `rhResolveStandardAttendanceCode()` agar kode generik (`H`, `P`, `DL`, `SDL`) tetap mengevaluasi metadata spesifik (`[[RHATT=...]]`, `[[RHAREA=A1..A5/AX/SBY]]`, `area`, `clock_in_area`, `clock_out_area`, `outside_area`, `outside_rate_key`, `clock_in_code`, `attendance_mode`, `outside_eligible`), menurunkan `SDR` luar kantor ke `SDR-DL1..L`, serta memastikan `Area Sekitar` tetap `'H'`.
     - Menambahkan helper murni `rhEnrichAttendanceSummaryRows(summaryRows, monitoringRows)` dan mengintegrasikannya ke `fetchAttendanceSummaryV10()` (memanggil `hr_get_attendance_monitoring` via `window.rhRpc` ber-cache 60 detik untuk rentang `<= 65` hari). Event berstatus `PENDING`, `MENUNGGU`, `DITOLAK`, atau `DIBATALKAN` dikecualikan agar aturan persetujuan Laporan Absensi identik dengan Audit Insentif.
     - Menyelaraskan `attMonIsOutside()`, `rhParseAttendanceAdjustmentMeta` (`A5`/`5`), `summaryV10Row` (`EARLY` -> `Ontime`, `TERLAMBAT` -> `Late`), dan fallback `detailAreaNorm()` pada `incentiveEmployeePrintPages()`.
   - **Desktop Menu Sales (`#rkp-sales`)**: Menghapus filter `Nama Sales` (`#rkSalesEmp`) dan `Mode Transport` (`#rkSalesMode`) beserta listener & pengisian opsinya; menyisakan filter rentang tanggal dan kotak `Cari`.
   - **Mobile Checkpoint (`#s-checkpoint`) & Auto-Chaining `Start dari`**:
     - Menghapus header panduan kartu, placeholder contoh, tombol quick-choice `Remarks` (`.cp-remarks-quick` / `setCheckpointRemarkQuick()`), dan pesan status GPS bertele-tele agar seluruh kolom diisi manual secara bersih.
     - Menambahkan helper murni `rhResolveNextCheckpointStartFrom(rows)` serta `applyCheckpointAutoStartFrom()` dan pelacakan input manual (`userEdited`) pada `openCheckpointScreen()`, `loadTodayCheckpoints()`, dan `submitCheckpoint()` (baik jalur online maupun fallback lokal) sehingga `Start dari` otomatis terisi dari titik checkpoint sebelumnya.
2. **`/sw.js`**: Disinkronkan ke `v94-hris-sync-sales-cp` / `v14.16.0-hris-sync-sales-cp` / `rehholz-app-shell-v94`.
3. **`/tests/pure-logic.test.mjs`**: Memperbarui target versi `v94` / `v14.16.0` dan menambahkan 2 suite unit test untuk kasus M. Chadaffi (`H` -> `DL1`, eksklusi `PENDING`/`DITOLAK`, `CT` tetap), penghapusan `#rkSalesEmp`/`#rkSalesMode`, pembersihan panduan/quick-chips `#s-checkpoint`, serta `rhResolveNextCheckpointStartFrom()`.

### 3. Hasil Verifikasi Akhir (`v14.16.0-hris-sync-sales-cp`)
- **Unit Test (`node --test tests/pure-logic.test.mjs`)**: **53/53 PASS** (`0` gagal).
- **Build, Lint & Preview**: Diverifikasi melalui `compile_applet`, `lint_applet`, dan pengecekan HTTP `200` pada `http://localhost:3000/`.


---

## Segmen AA — Audit Migrasi SQL, Audit Arsitektur Backend, Sinkronisasi Rumus & UI Bersih (`v14.17.0-hris-full-sync`)

### Sub-Segmen AA.0: Hasil Reading, Analisa Migrasi SQL, Audit Arsitektur & Audit Rumus

1. **Hasil Pengecekan Status 2 File Migrasi SQL Terhadap Snapshot Database (`/database/Schema/database/schema.sql`, snapshot `20261204_010649_UTC`)**:
   - **`20261203_cancellations_overlap_and_today_adjust.sql`**:
     - **Status**: **Sudah dijalankan sebagian besar** di database (seluruh fungsi `rh_cancel_*`, trigger overlap cuti, dan constraint terkait sudah tercatat di `schema.sql`), **NAMUN Step 12 gagal mem-patch `hr_save_attendance_adjustment` secara diam-diam**.
     - **Penyebab**: Regex di Step 12 mencari `v_today\M`, sedangkan definisi fungsi aktual di `schema.sql` memakai variabel `v_today_wib` (`IF p_date >= v_today_wib`). Akibatnya, `INSERT` penyesuaian absensi untuk tanggal **hari ini** masih ditolak di database.
   - **`20261204_reports_admin_permissions_and_checkpoints.sql`**:
     - **Status**: **BELUM dijalankan** di database (`sales_checkpoints`, `rh_submit_checkpoint`, `rh_get_sales_checkpoints` belum ada di `schema.sql`), dan file tersebut mengandung **3 bug SQL** yang perlu diperbaiki sebelum dijalankan di Supabase SQL Editor:
       1. Baris 28–35 mencari signature `submit_dayoff_attendance_with_photo` dengan 11 argumen (`..., jsonb`), padahal signature aktif di `schema.sql` hanya **10 argumen** (tanpa `jsonb` di akhir), sehingga string `'Surabaya & Sekitarnya'` di fungsi tersebut terlewat.
       2. Baris 580 menggunakan kolom non-eksisten `k.atasan_id` pada tabel `public.karyawan`, padahal kolom resminya adalah **`k.approval_line_id`** (error PostgreSQL `42703` bila dipanggil oleh atasan/non-superadmin).
       3. Baris 640–648 melakukan `INSERT INTO public.hris_feature_migrations (migration_name, summary)`, padahal skema aktual tabel tersebut (`schema.sql`) memiliki kolom **`(migration_key, applied_at, notes)`**.
   - **Kesimpulan Tindak Lanjut Migrasi**: Perbaiki `20261204_reports_admin_permissions_and_checkpoints.sql`, tambahkan migrasi baru **`20261205_full_sync_formulas_areas_deactivation_and_manage.sql`** (termasuk perbaikan `hr_save_attendance_adjustment` hari ini + semua sinkronisasi rumus, terminologi area, nonaktif karyawan, range Manajemen Data, hapus checkpoint, dan validasi attachment Time Off), lalu jalankan keduanya di Supabase SQL Editor.

2. **Hasil Audit Arsitektur Backend (`/database/Schema/`)**:
   - **Pola Utama**: Backend berjalan dengan pola **PostgreSQL RPC-first (`SECURITY DEFINER` + token sesi `session_karyawan(p_token)`)** langsung ke Supabase PostgREST, sedangkan Edge Function (`functions/api/index.ts`) hanya dipakai efektif sebagai proxy Supabase Storage (signed URL & upload foto/lampiran) + `adminDeleteReimbursement`.
   - **Temuan Redundansi & Simplifikasi yang Perlu Dilakukan**:
     1. **Dead Legacy Handlers di Edge Function**: `database/Schema/edge_functions/functions/api/index.ts` masih menyimpan handler era Google Apps Script yang merujuk ke tabel `cuti` yang tidak ada dan kolom plaintext `pin`; layak dibersihkan pada repo backend agar Edge Function fokus sebagai storage proxy ringan.
     2. **Triplikasi Logika Kalkulasi Insentif**: Rumus insentif saat ini tersebar di 3 lapis (`hris_incentive_calculate` -> override loop di `hr_get_incentive_employee_recap` -> pengayaan ulang di frontend `rhComputeIncentiveRowTotals` / `rhEnrichIncentiveExtraTransport`), menyebabkan selisih data dan scan berulang. Konsolidasi `hris_incentive_calculate` sebagai *single source of truth* membuat payload rekap & audit jauh lebih ringan dan konsisten.
     3. **Trigger Duplikat pada `public.absensi`**: Terdapat dua trigger normalisasi area dengan nama berbeda (`aaa_rh_normalize_absensi_area_trg` dan `zzz_rh_normalize_absensi_area_trg`) pada tabel `absensi`; cukup dipertahankan satu trigger kanonik.
     4. **Evaluasi Arsitektur Umum**: Secara keseluruhan arsitektur PostgreSQL RPC-first **sudah tepat dan cukup cepat** untuk skala HRIS ReHolz tanpa perlu rewrite ke microservice terpisah, selama duplikasi kalkulasi insentif dan trigger dihilangkan serta query `Manajemen Data` diubah menjadi berbasis rentang tanggal.

3. **Hasil Audit Rumus, Kode Absensi, Terminologi & Modul Frontend**:
   - **Terminologi Area**: Masih ditemukan `"Area lainnya"` dan `"Surabaya & Sekitarnya"` di check constraint (`absensi_area_check`, `pengajuan_cuti_sakit_dinas_luar_check`), fungsi SQL (`rh_normalize_absensi_area`, `hris_incentive_calculate`, `hr_get_attendance_summary`, `hr_get_attendance_monitoring`, `submit_cuti`, `submit_dayoff_attendance_with_photo`, `hr_save_attendance_adjustment`), dan opsi dropdown/label frontend (`index.html`). Harus diseragamkan menjadi **`Area Lain`** dan **`Area Sekitar`** (tetap menerima alias lama `'Area lainnya'`, `'Surabaya & Sekitarnya'`, `'A5'`, `'AX'`, `'SBY'` saat membaca data lama).
   - **Kode Absensi & Aturan Persetujuan**:
     - `hr_get_attendance_summary` dan `hr_get_attendance_monitoring` sebelumnya hanya menyaring `<> 'DITOLAK_%'`, sehingga presensi `PENDING_ATASAN`/`PENDING_HR` masih bisa lolos sebagai `H` / `DL*`; wajib menyaratkan `status_approval IN ('VALID', 'DISETUJUI')` seperti `hris_incentive_calculate`.
     - Regex `[[RHATT=...]]` di `hris_incentive_calculate` baru menangkap `P*` & `SDL*` (melewatkan `PL`, `DL1..4`, `DLL`), dan area lain masih memakai string `'DL5'`.
   - **Rumus Insentif `Area Sekitar` & Jobcode `HYBRID` / `WFA`**:
     - `hris_incentive_calculate` sebelumnya masih mengecek `'Surabaya & Sekitarnya'` dan **belum mengecualikan `job_code IN ('HYBRID', 'WFA')` dari `meal_eligible` & `transport_eligible`** saat hadir di kantor maupun `Area Sekitar`. Frontend `rhComputeIncentiveRowTotals` dan rumus ekspor XLSX `Laporan Absensi` juga wajib menerapkan pengecualian yang sama.
   - **Pemisahan `Rekap Insentif` & `Audit Insentif`**:
     - `Rekap Insentif` (`#rkp-incentive-employee`) masih merender rincian audit harian `.rk-inc-audit-details` bersamaan sehingga berat; rincian audit dipindah ke menu baru **`Audit Insentif`** (`incentive-audit`) dengan filter segmen fleksibel dan dukungan kolom dinamis baru.
   - **Manajemen Data (`#rkp-manage`), Setting Formula (`#rkp-incentive-formula`), Role Matrix (`#rkp-roleaccess`), Karyawan Nonaktif (`#rkp-emp`), dan Lampiran Time Off**:
     - `Manajemen Data` masih mengunci filter karyawan lebih dulu alih-alih rentang tanggal dan belum memiliki tab/hapus `Checkpoint Sales`.
     - `Formula Insentif` belum menampilkan skema visual alur aturan (model node/alur ala n8n + tabel matriks tarif & pengecualian) dan masih memuat teks pengantar.
     - `Hak Akses & Menu Role` baru menampilkan satu role per tab; perlu matriks perbandingan role berdampingan yang mudah diaudit.
     - `public.karyawan` belum menyimpan `deactivated_at`, `deactivation_reason`, `deactivation_category`, `deactivation_note`, dan `Daftar Karyawan` belum memisahkan karyawan `NONAKTIF` ke tabel/submenu khusus `Karyawan Nonaktif`.
     - `submit_cuti` di backend belum memvalidasi aturan wajib lampiran Time Off yang dikonfigurasi di Settings.


### Sub-Segmen AA.1: Perbaikan & Penambahan Migrasi SQL (`20261204` & `20261205`)

1. **`/database/migrations/20261204_reports_admin_permissions_and_checkpoints.sql`**:
   - Mengganti pengecekan signature kaku 11-argumen pada `submit_dayoff_attendance_with_photo` dengan iterasi `pg_proc` (`FOR v_def IN SELECT pg_get_functiondef(...)`) agar definisi 10-argumen aktif ikut dibersihkan dari `"Surabaya & Sekitarnya"`.
   - Memperbaiki kolom nonexistent `k.atasan_id` menjadi `k.approval_line_id` di dalam `rh_get_sales_checkpoints`.
   - Memperbaiki pencatatan ledger `public.hris_feature_migrations` agar memakai kolom aktual `(migration_key, applied_at, notes)`.

2. **`/database/migrations/20261205_full_sync_formulas_areas_deactivation_and_manage.sql`**:
   - **Normalisasi Area & Constraint**: Memperbarui data historis `absensi.area` dan `pengajuan_cuti.area_sakit` ke `Area Lain` & `Area Sekitar`, memperketat `absensi_area_check` & `pengajuan_cuti_sakit_dinas_luar_check`, menghapus trigger duplikat `aaa_rh_normalize_absensi_area_trg`, dan memperbarui `rh_normalize_absensi_area`, `hris_validate_outside_location_attendance`, `hris_reholz_attendance_incentive_guard`, `submit_dayoff_attendance_with_photo`, serta `admin_get_attendance_history`.
   - **Validasi Server-Side Time Off Attachment**: `submit_cuti` membaca `rh_app_rules.rules->'timeoffAttachmentRules'` (`ALL_REQUIRED` / `ALL_OPTIONAL` / `CUSTOM` + fallback `master_cuti`) dan memblokir pengajuan tanpa lampiran saat wajib.
   - **Perbaikan `hr_save_attendance_adjustment`**: Memperbaiki validasi `p_date > v_today_wib` agar penyesuaian `INSERT` pada tanggal hari ini diperbolehkan dan langsung menyimpan area kanonik `Area Lain` / `Area Sekitar`.
   - **Sinkronisasi Laporan & Rumus Insentif**:
     - `hr_get_attendance_summary` & `hr_get_attendance_monitoring` menyaratkan `status_approval IN ('VALID','DISETUJUI')` secara konsisten untuk kode `H`, `DL1..DLL`, `SDL1..SDLL`, `P/P1..PL`, `SDR-DL1..SDR-DLL`.
     - `hris_incentive_calculate` menerima seluruh marker `[[RHATT=...]]`, memperlakukan `Area Sekitar` = kantor (`outside_flag = FALSE`), **mengecualikan `job_code IN ('HYBRID','WFA')` dari `meal_eligible` & `transport_eligible`**, memetakan `Area Lain` -> `'DLL'` / `'AREA LAIN'`, membaca tarif `extra_transport_pm_pasuruan` dan `family_trip_amount` dari `v_cfg`, serta menyederhanakan `hr_get_incentive_employee_recap` menjadi delegasi langsung tanpa loop N+1.
   - **Pelacakan Karyawan Nonaktif**: Menambah kolom `deactivated_at`, `deactivation_reason`, `deactivation_category`, `deactivation_note` pada `public.karyawan`, memperbarui `hr_deactivate_karyawan` (mendukung argumen opsional tanggal, alasan, kategori, keterangan), `hr_reactivate_karyawan`, `hr_get_employee_directory`, dan `hr_get_employee_directory_summary`.
   - **RPC Rentang Tanggal Manajemen Data & Hapus Checkpoint Sales**: Menambahkan `rh_admin_get_attendance_range`, `rh_admin_get_timeoff_range`, `rh_admin_get_reimbursement_range`, `rh_admin_delete_sales_checkpoint`, dan `rh_admin_delete_sales_checkpoints_range`.


### Sub-Segmen AA.2: Implementasi Sinkronisasi Frontend, Formula, Workbook & Modul UI (`/index.html`, `/sw.js`)

1. **Sinkronisasi Terminologi & Rumus Insentif (`index.html`, `sw.js`)**:
   - Memperbarui `RH_HTML_RELEASE` / `<meta name="reholz-release">` / `<meta name="app-release">` ke `v14.17.0-hris-full-sync` (`./sw.js?v=95`, `RH_SW_RELEASE = 'v95-hris-full-sync'`).
   - Mengganti sisa `<option value="Area lainnya">` pada `#ctSickArea`, `#outArea`, dan `#rkTorSickArea` menjadi `Area Lain`, serta menstandarkan `rhNormalizeAreaDisplay` / `rhNormalizeAbsensiAreaValue` ke `'Area Sekitar'` dan `'Area Lain'` (tetap membaca alias data lama untuk kompatibilitas mundur).
   - Memperbarui `rhComputeIncentiveRowTotals`: karyawan ber-`job_code` `'HYBRID'` dan `'WFA'` dipastikan mendapat `meal = 0`, `transport = 0`, `mealDays = 0`, dan `transportDays = 0` di seluruh lokasi termasuk `Area Sekitar`, sementara komponen lain tetap dihitung normal.

2. **Pemisahan `Rekap Insentif` (1 Tabel) & Menu Baru `Audit Insentif` (`incentive-audit`)**:
   - Menghapus daftar accordion `.rk-inc-audit-details` beserta listener-nya dari `loadIncentiveEmployeeRecap()` agar halaman `Rekap Insentif` hanya memuat **1 tabel ringkas** (`incentiveRecapTable`).
   - Menambahkan item navigasi sidebar & section `#rkp-incentive-audit` dengan `renderIncentiveAuditPage()`, `loadIncentiveAuditRecap()`, `paintIncentiveAuditPage()`, dan `exportIncentiveAuditXlsx()`.
   - Mengintegrasikan `rhDiscoverIncentiveAuditSegments`, `rhFormatAuditReason`, dan `rhBuildIncentiveAuditView` untuk audit per segmen fleksibel (Makan, Transport, Pulsa, Dinas Luar per Area 1–4 & Lain, Piket, Ekstra Transport, Kompensasi Pulang Keluarga, Reimbursement, Kurang Bayar) termasuk **deteksi otomatis kolom backend baru (`*_amount`/`*_bonus`/`*_allowance`/`*_subsidy`/`*_incentive`)**.

3. **Ekspor XLSX `Laporan Absensi` Tersinkronisasi 3 Sheet (`downloadXlsx`, `exportAttendanceSummaryXlsxV10`)**:
   - Memperluas `downloadXlsx` agar mendukung workbook multi-sheet (`[{ name, rows, columnWidths }]`) dan menghitung lebar kolom secara aman bagi objek rumus `{ f: '...' }`.
   - `exportAttendanceSummaryXlsxV10()` kini memperkaya `job_code` dari `empFind(nik)` dan menghasilkan 3 sheet Excel lewat `rhBuildSynchronizedAttendanceWorkbook`: `Laporan Absensi`, `Rekap Insentif (Rumus)` (rumus `COUNTIFS` + pengecualian `HYBRID`/`WFA` dinamis), dan `Tarif Formula`.

4. **Overhaul `Setting Insentif -> Formula` (Alur Visual Model n8n + Tabel Editable)**:
   - Menambahkan kanvas alur visual interaktif bergaya node n8n (`#rkFormulaN8nFlow`, 5 node terhubung dari input presensi sampai total akhir) yang tersinkronisasi *live* saat parameter diubah dan menyorot/menggulir ke tabel terkait saat node diklik.
   - Menyajikan seluruh aturan secara terstruktur dalam tabel informatif (Matriks Hak Jobcode & Area, Tabel Parameter Subsidi & Piket yang kini editable termasuk tarif/min/max jam piket, Aturan Kelayakan, Matriks Tarif Dinas Luar Area × Jobcode, serta Ekstra Transport Pasuruan & Kompensasi Pulang Keluarga yang terhubung langsung ke `formulaConfigFromForm()` dan `applyIncentiveFormula()`).

5. **Overhaul `Manajemen Data`, `Hak Akses & Menu Role`, `Karyawan Nonaktif`, dan Aturan Lampiran Time Off**:
   - **`Manajemen Data` (`#rkp-manage`)**: Memprioritaskan filter rentang tanggal (`startDate`–`endDate`, default 14 hari + pilihan `Semua Karyawan`), menggunakan RPC `rh_admin_get_attendance_range` / `rh_admin_get_timeoff_range` / `rh_admin_get_reimbursement_range` (dengan fallback RPC lama), memindahkan pemilih karyawan khusus ke sub-tab penyesuaian data, dan menambahkan tab **`Checkpoint Sales`** lengkap dengan hapus satuan/rentang tanggal (`SUPERADMIN`).
   - **`Hak Akses & Menu Role` (`#rkp-roleaccess`)**: Menyatukan tampilan menjadi matriks berdampingan 3 kolom (`Karyawan Biasa` | `Approver` | `Admin / HR`) yang mencakup seluruh menu termasuk `Audit Insentif`.
   - **`Daftar Karyawan` (`#rkp-emp`)**: Memisahkan tab **`Karyawan Aktif`** dan **`Karyawan Nonaktif`** dengan kolom khusus (`Nama`, `NIK`, `Organisasi`, `Jabatan`, `Cabang`, `Tanggal Nonaktif`, `Alasan`, `Keterangan`, `Aksi`).
   - **Pengaturan Lampiran Time Off**: Membersihkan teks penjelasan berlebih pada UI Settings (sekaligus dikawal validasi server-side `submit_cuti` pada `20261205`).

### Sub-Segmen AA.3: Hasil Pengujian, Audit Build & Verifikasi Akhir

1. **Unit Test (`/tests/pure-logic.test.mjs`)**: **7/7 PASS** (`node --test tests/pure-logic.test.mjs`) — memverifikasi sinkronisasi rilis `v14.17.0` ↔ `sw.js?v=95`, terminologi bebas `"Area lainnya"` / `"Surabaya & Sekitarnya"`, sinkronisasi kode absensi (`H`, `DL1..DLL`, `SDL1..SDLL`, `P..PL`, `SDR-DL1..SDR-DLL`, filter `DISETUJUI`/`VALID`), pengecualian `HYBRID`/`WFA` dari Uang Makan & Transport, penemuan segmen dinamis pada `Audit Insentif`, generasi 3 sheet rumus XLSX `Laporan Absensi`, serta kesesuaian patch SQL `20261204` dan `20261205`.
2. **Validasi Sintaks Script**: Seluruh **9 blok `<script>`** pada `/index.html` dan `/sw.js` lolos pengecekan `vm.Script` dengan **0 error**.
3. **Panduan Eksekusi Migrasi SQL di Supabase**:
   - Karena lingkungan lokal tidak terhubung ke kredensial admin database Supabase langsung, kedua file berikut **harus dijalankan berurutan di Supabase SQL Editor**:
     1. `/database/migrations/20261204_reports_admin_permissions_and_checkpoints.sql` (sudah diperbaiki bug `submit_dayoff_attendance_with_photo`, `k.approval_line_id`, dan `hris_feature_migrations`).
     2. `/database/migrations/20261205_full_sync_formulas_areas_deactivation_and_manage.sql` (migrasi baru sinkronisasi lengkap + perbaikan `hr_save_attendance_adjustment` hari ini).

### Sub-Segmen AA.4: Perbaikan Urutan Trigger Backfill Migrasi SQL (`ERROR 23514` pada `hris_validate_outside_location_attendance`)

- **Temuan Error saat Eksekusi SQL**:
  - `UPDATE public.absensi SET area = 'Area Lain' / 'Area Sekitar'` pada bagian awal `20261205_full_sync_formulas_areas_deactivation_and_manage.sql` memicu trigger `trg_hris_validate_outside_location` **sebelum** fungsi `hris_validate_outside_location_attendance()` dan `rh_normalize_absensi_area()` diperbarui. Akibatnya definisi trigger lama masih menolak nilai `'Area Lain'` / `'Area Sekitar'` dengan error `23514: Pilih Pengaturan Lokasi yang sesuai untuk presensi di luar kantor` di baris 79.
- **Perbaikan yang Diterapkan**:
  - **`/database/migrations/20261205_full_sync_formulas_areas_deactivation_and_manage.sql`**:
    1. Memindahkan pembaruan fungsi `rh_normalize_absensi_area`, `hris_validate_outside_location_attendance`, dan `hris_reholz_attendance_incentive_guard` ke bagian awal (tepat setelah drop constraint & trigger duplikat) **sebelum** menjalankan `UPDATE` backfill pada `absensi` dan `pengajuan_cuti`.
    2. Membungkus seluruh `UPDATE` backfill dalam blok `DO $$` yang menyetel `app.reholz_admin_adjustment = '1'` secara lokal (`set_config(..., true)`) lalu meresetnya kembali menjadi `''` sebelum memasang kembali `CHECK` constraint, sehingga baris historis (termasuk data lama yang mungkin kosong `catatan` atau cabang nonaktif) tidak ditolak oleh trigger validasi input live, sementara trigger normalisasi area tetap memakai fungsi terbaru.
    3. Menambahkan normalisasi fallback `area` / `area_sakit` untuk variasi spasi/huruf besar-kecil sebelum `ADD CONSTRAINT`.
  - **`/database/migrations/20261204_reports_admin_permissions_and_checkpoints.sql`**:
    - Membungkus `UPDATE public.absensi` dengan `set_config('app.reholz_admin_adjustment', '1', true)` -> reset `''` agar aman dari trigger validasi input live bila dijalankan sebelum `20261205`.
  - Memverifikasi keseimbangan seluruh dollar-quote (`$$`, `$_$`, `$fmt$`) dan kecocokan seluruh signature fungsi terhadap `schema.sql`.

### Sub-Segmen AA.5: Perbaikan Sinkronisasi Kolom `Kode Presensi` pada `Laporan Presensi` & Koneksi `Checkpoint Sales` ke `Dashboard`

- **Temuan Reading & Analisa Akar Masalah**:
  1. **Kolom `Kode Presensi` pada `Laporan Presensi` (`#rkp-rekap`) tidak nyambung / salah hampir di semua baris**:
     - **Akar Masalah Utama (SQL `hr_get_attendance_summary` pada `20261205`)**: Pada CTE `actual`, ekspresi `event_area` memanggil `rh_normalize_absensi_area(..., NULL, TRUE)` dengan argumen ke-4 (`p_outside_location`) bernilai **`TRUE` secara permanen (hardcoded)** meskipun tidak ada event luar kantor pada hari tersebut (`MAX(...) FILTER (... outside_location IS TRUE)` bernilai `NULL`). Akibatnya `rh_normalize_absensi_area(NULL, NULL, NULL, TRUE)` selalu mengembalikan **`'Area Lain'`** untuk hampir seluruh baris hadir di kantor, alpha, maupun day off, lalu frontend `rhResolveStandardAttendanceCode()` mengubah semuanya menjadi **`DLL`**.
     - **Akar Masalah Sekunder (Frontend `rhResolveStandardAttendanceCode` di `index.html`)**:
       - Tidak memvalidasi keberadaan `check_in`/`check_out`/`raw`/`marker` dan status `outside_location === false` sebelum menurunkan `DL1..DLL` dari kolom `area`.
       - Memeriksa `Area Sekitar` (`idx === -1`) sebelum kondisi `PIKET`, sehingga Piket di `Area Sekitar` tertimpa menjadi `H` alih-alih `P`.
       - Memasukkan `location_setting_name` (nama cabang kantor) ke dalam daftar kunci `areaKeys`.
  2. **`Checkpoint Sales` belum terhubung ke `Dashboard` & parameter RPC Checkpoint tidak cocok**:
     - **Belum terhubung ke Dashboard**: `paintDashboardPanels()` / `loadDashboardPanels()` dan `hr_get_dashboard_panels` hanya memuat `Pengeluaran Tim Hybrid`, `Insentif Dinas Luar`, dan `Karyawan Absen Hari Ini` tanpa panel/data `sales_checkpoints`.
     - **Mismatch Parameter RPC (penyebab submit/baca checkpoint gagal ke backend & jatuh ke lokal)**:
       - `submitCheckpoint` di `index.html` mengirim `p_latitude`, `p_longitude`, `p_arrived_coord`, `p_checkpoint_at`, padahal fungsi `rh_submit_checkpoint` di `20261204` menerima **`p_lat`, `p_lon`** (tanpa dua parameter tambahan tersebut).
       - `getMyCheckpoints` dan `getSalesCheckpoints` mengirim `p_date_from`/`p_date_to`, padahal backend menerima **`p_start_date`/`p_end_date`**.
       - `rhAdminDeleteSalesCheckpoint` mengirim `p_checkpoint_id`, padahal backend `rh_admin_delete_sales_checkpoint` di `20261205` menerima **`p_id`**.
     - Tab `Checkpoint Sales` pada `Manajemen Data` juga masih membaca field lama (`customerName`, `locationName`, `timeLabel`) alih-alih field normalisasi (`companyFirm`, `picClient`, `startFrom`, `arrivedCoord`, `tanggalDisplay`).

- **Perubahan yang Diterapkan**:
  1. **`/database/migrations/20261205_full_sync_formulas_areas_deactivation_and_manage.sql`**:
     - Membungkus `event_area` di `hr_get_attendance_summary` dalam `CASE WHEN BOOL_OR(COALESCE(a.outside_location,FALSE)) ... IS TRUE THEN ... ELSE NULL::text END`, menyelaraskan `COALESCE(first_in_area, event_area)` dan `(check_in IS NOT NULL OR check_out IS NOT NULL)`, serta hanya mengisi kolom `area` saat benar-benar berada di luar lokasi atau `Area Sekitar`.
     - Memperbarui `hr_get_dashboard_panels(p_token)` agar turut mengembalikan ringkasan `sales_checkpoints_today` (`date`, `total`, `sales_count`, `recent` hingga 6 titik terbaru sesuai hak akses role/atasan).
  2. **`/index.html`**:
     - Memperbaiki `rhResolveStandardAttendanceCode`: menghapus `location_setting_name` dari `areaKeys`, mengembalikan `'—'` bila tidak ada event/kode, mendahulukan `PIKET` agar Piket di `Area Sekitar` tetap `'P'`, dan mencegah nilai `outside_location: false` atau baris kosong berubah menjadi `DL*`/`DLL`. Memperluas styling badge `.rk-attendance-code` di `#rkp-rekap`.
     - Menyelaraskan parameter RPC pada `submitCheckpoint` (`p_lat`, `p_lon`), `getMyCheckpoints` / `getSalesCheckpoints` (`p_start_date`, `p_end_date`), dan `rhAdminDeleteSalesCheckpoint` (`p_id`).
     - Memperbaiki kolom tabel `Manajemen Data -> Checkpoint Sales` serta invalidasi cache dashboard saat checkpoint dibuat/dihapus.
     - Menghubungkan **Panel `Checkpoint Sales Hari Ini`** (`rk-dash-panel--checkpoint`) ke Dashboard (`#rkDashboardPanels`) lengkap dengan metrik `Total Titik Hari Ini`, `Sales Aktif`, daftar kunjungan terbaru, serta tombol langsung ke `Checkpoint Sales` (`sales`) & `Peta Rute` (`attmap`), dengan tata letak grid 2×2 yang seimbang.
  3. **`/tests/pure-logic.test.mjs`**: Menambahkan test suite #8 untuk memverifikasi resolusi `Kode Presensi`, guard SQL `hr_get_attendance_summary`, `hr_get_dashboard_panels`, kesesuaian parameter RPC checkpoint, dan integrasi panel Dashboard.

### Sub-Segmen AA.6: Audit Syarat `Checkpoint Sales`, Penyebab Tersimpan Lokal & Sinkronisasi Otomatis

- **Temuan Reading & Analisa (Frontend `index.html` & SQL `20261204` `rh_submit_checkpoint`)**:
  1. **Apakah wajib Clock In terlebih dahulu?**
     - **Tidak.** Baik `submitCheckpoint()` di `index.html` maupun `public.rh_submit_checkpoint()` di `database/migrations/20261204_reports_admin_permissions_and_checkpoints.sql` sama sekali tidak memeriksa tabel `public.absensi` atau status `Clock In`. Karyawan/Sales dapat melakukan Checkpoint langsung selama sesi aktif dan role memiliki izin `selfService.checkpoint`.
  2. **Syarat Checkpoint Sales**:
     - Role memiliki izin `selfService.checkpoint = true` (default aktif untuk semua role aktif) & sesi login valid (`p_token`).
     - Kolom **Start dari** (`p_start_from`) wajib diisi.
     - Koordinat GPS **Tiba di** (`p_lat`, `p_lon`) wajib valid (via tombol `Ambil GPS`, tidak null, bukan `0,0`).
     - Kolom **Remarks** wajib diisi di form UI (`submitCheckpoint`) & **Mode Transport** harus `'Mobil'`, `'Motor'`, atau `'Umum'`. (`Note`, `Firma`, `PIC Client`, dan `No. Telepon` opsional.)
  3. **Penyebab Sebelumnya Hanya Tersimpan Lokal (`"Checkpoint tersimpan lokal di perangkat."`)**:
     - `submitCheckpoint` masuk ke blok fallback `localStorage` (`rh_local_checkpoints_v1`) bila error dari Supabase mengandung `/PGRST202|does not exist|Could not find|network|fetch/i`:
       - Penyebab #1: Sebelum perbaikan `AA.5`, `submitCheckpoint` mengirim `p_latitude`/`p_longitude`/`p_arrived_coord`/`p_checkpoint_at` sehingga PostgREST mengembalikan `PGRST202`.
       - Penyebab #2: Apabila file SQL `20261204_reports_admin_permissions_and_checkpoints.sql` belum dijalankan di Supabase (atau browser masih memakai cache lama), fungsi `public.rh_submit_checkpoint` tidak ditemukan (`PGRST202`), lalu fallback lokal menelannya tanpa menjelaskan apakah error berasal dari RPC server belum siap atau koneksi.
     - Selain itu:
       - `RH_RPC_MUTATION` di `index.html` belum mencakup prefiks `rh_submit` / `rh_admin_`.
       - Baris yang sudah tersimpan lokal (`local_cp_*`) belum memiliki mekanisme auto-sync ke Supabase saat server/koneksi sudah siap, sedangkan baris yang sudah sukses ke server ikut ditulis ke `rh_local_checkpoints_v1` sehingga berisiko muncul kembali jika dihapus dari admin.
- **Perubahan yang Diterapkan**:
  1. **`/index.html`**:
     - Menambahkan `rh_submit|rh_process|rh_update|rh_create|rh_delete|rh_save|rh_upsert|rh_admin_` ke `RH_RPC_MUTATION`.
     - Menambahkan `rhSyncPendingLocalCheckpoints()` pada alur `loadTodayCheckpoints()` untuk otomatis menyinkronkan checkpoint `_localOnly` (`local_cp_*`) ke `rh_submit_checkpoint` saat online & RPC siap, lalu membersihkan item tersebut dari `rh_local_checkpoints_v1` setelah berhasil masuk ke database.
     - Menghentikan penyimpanan permanen baris yang sudah sukses dikirim ke server ke `rh_local_checkpoints_v1`, dan membedakan pesan toast serta log `console.warn` antara error RPC server (`PGRST202`/`Could not find`) vs offline/network.
  2. **`/tests/pure-logic.test.mjs`**: Memperbarui Test #8 untuk memastikan `rhSyncPendingLocalCheckpoints`, `rh_submit|`, dan penanganan `isRpcMissing` terpasang.

### Sub-Segmen AA.7: Centang Banyak Transaksi & Hapus Massal pada `Manajemen Data` (`#rkp-manage`)

- **Temuan Reading & Analisa**:
  - Sebelumnya `Manajemen Data` (`#rkp-manage` pada `/index.html`) hanya memiliki tombol `Hapus` satuan per baris dan penghapusan rentang khusus untuk `Checkpoint Sales`. Belum ada checkbox per baris maupun checkbox `Pilih Semua` untuk menghapus beberapa transaksi sekaligus pada `Presensi`, `Time Off`, `Reimbursement`, dan `Checkpoint Sales`.
- **Perubahan yang Diterapkan**:
  1. **`/index.html`**:
     - Menambahkan helper murni `rhUpdateManageSelection()` dan `rhComputeManageSelectionState()` (serta ekspor ke `window`) untuk menghitung jumlah terpilih, status `allSelected`, status `indeterminate`, dan pemangkasan ID yang tidak lagi terlihat.
     - Menambahkan kolom checkbox header (`data-rk-manage-select-all`) dan checkbox tiap baris (`data-rk-manage-check`, sorotan baris `.rk-manage-row-selected`) khusus `SUPERADMIN` pada keempat tab transaksi: **Presensi**, **Time Off**, **Reimbursement**, dan **Checkpoint Sales**.
     - Menambahkan tombol aksi massal **`Hapus Terpilih (N)`** (`#rkManageBulkDeleteBtn`) di header tabel yang aktif saat ≥ 1 transaksi dicentang, mengeksekusi penghapusan paralel secara aman (batch 4 transaksi per gelombang memakai RPC kanonik `adminDeleteRecord`, `adminDeleteTimeOff`, `adminDeleteReimbursement` termasuk pembersihan lampiran Storage, serta `rhAdminDeleteSalesCheckpoint` + pembersihan `rh_local_checkpoints_v1` dan invalidasi Dashboard).
     - Memperbarui guard klik baris `Time Off` agar klik pada checkbox (`input`, `label`, `.rk-manage-check-cell`) tidak membuka modal detail pengajuan.
  2. **`/tests/pure-logic.test.mjs`**: Menambahkan Test #9 untuk memverifikasi seleksi multi-baris, status `indeterminate`/`allSelected`, pemangkasan ID, serta binding DOM & modal guard.

### Sub-Segmen AA.8: Pin Merah Bentuk Jarum Clock In & Label Permanen Dua Baris pada `Persebaran Karyawan` (`#rkp-attmap`)

- **Temuan Reading & Analisa**:
  - Pada `paintAttLiveMap()` (`/index.html`), pin `Clock In` memakai jarum tetes air klasik Leaflet (`25x41` px) biru dengan tooltip permanen di atas pin, sedangkan pin `Checkpoint Sales` sebelumnya memakai lingkaran merah kecil (`.rh-red-pin` `28x28` px) tanpa tooltip permanen.
- **Perubahan yang Diterapkan**:
  1. **`/index.html`**:
     - Mengganti ikon marker Checkpoint pada peta `Persebaran Karyawan` menjadi jarum tetes air (`rhCheckpointMapPinHtml()`, `25x41` px, anchor `[12, 41]`) identik dengan bentuk jarum `Clock In`, berwarna merah (`#D92D20` / border `#991B1B`).
     - Mengubah tooltip marker Checkpoint menjadi permanen (`permanent: true`, `rk-checkpoint-map-label`) di atas jarum dengan format 2 baris: nama karyawan di atas (mis. `Citra Devi Afrinal`) dan `Checkpoint <urutan>` tepat di bawahnya (`Checkpoint 1`), serta melengkapi warna titik legenda biru/merah.
  2. **`/tests/pure-logic.test.mjs`**: Menambahkan Test #10 untuk memverifikasi SVG jarum merah `25x41` dan format label 2 baris `Nama` -> `Checkpoint 1`.

