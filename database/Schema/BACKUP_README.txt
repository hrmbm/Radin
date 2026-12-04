SUPABASE PROJECT BACKUP
=======================

Project reference: qfnlnaaamgbdfpapalvc
Backup timestamp (UTC): 20261204_010649_UTC
Project URL: https://qfnlnaaamgbdfpapalvc.supabase.co

DATABASE
--------
- full_project.dump: custom-format full database archive jika tersedia.
- schema.sql: schema-only extract dari archive yang sama.
- data.sql: data-only extract dari archive yang sama bila BACKUP_DATABASE_DATA=True.
- inventory/: metadata schema, tabel, kolom, relasi, routine, trigger, policy, index, role, extension, dependency, dan TOC restore.
- roles.sql: custom roles tanpa password/hash.

EDGE FUNCTIONS
---------------
Source diunduh menggunakan Supabase CLI. Daftar secret hanya berisi nama/metadata, bukan nilai secret.

STORAGE
-------
- buckets.json: konfigurasi bucket.
- folders.json: daftar struktur folder virtual per bucket.
- folder_tree.txt: tampilan struktur folder.
- Tidak ada nama file, metadata object, atau file fisik yang diunduh.

PROJECT CONFIGURATION
---------------------
Metadata/config diambil melalui Management API jika token memiliki permission yang dibutuhkan.

KEAMANAN DAN BATASAN
--------------------
- PAT, Service Role Key, database password dan nilai secret tidak ditulis ke file/log.
- data.sql dan full_project.dump berisi data database, termasuk tabel Auth/Storage yang dapat dibaca role database. Simpan backup secara privat.
- File fisik Storage (foto, PDF, video, dokumen, dan lainnya) sengaja tidak diunduh. Hanya struktur folder virtual yang dicatat.
- Role password/hash tidak diekspor; LOGIN role perlu diberi password ulang saat restore.
- Global database roles dan konfigurasi platform tertentu tidak sepenuhnya dapat dipulihkan hanya dari dump database.
- Extension yang tercatat harus tersedia/diizinkan pada project tujuan.
- Beberapa API konfigurasi bersifat experimental atau memerlukan permission PAT terpisah.
- Ini adalah backup ekspor project, bukan pengganti backup/PITR fisik dari Supabase.
