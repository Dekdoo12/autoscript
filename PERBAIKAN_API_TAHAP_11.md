# Autoscript V1.9.1 — API V1.6.1 untuk Bot Tahap 11

Dasar: arsip autoscript-main(6).zip yang diberikan, API V1.6, helper SSH/Xray tepat sama dengan release yang diaudit. Nomor V1.9.1 / API 1.6.1 dipilih untuk membedakan patch kecil ini dari V1.9 / API 1.6.

## Isi perubahan
- Optional/api-source.zip: account_bridge.py, VERSION dan package.json versinya saja.
- Optional/api.sh: checksum SHA256 bundle baru dan komentar versi.
- Cdy/menu.zip: hanya anggota terenkripsi menu/optional-lib/api.sh, sehingga menu 8 maupun instal baru memakai checksum yang sama.
- tests/test_api_optional_stage7.py dan tests/test_api_tahap11.py: verifikasi rilis, klasifikasi, rollback, hash helper, dan jurnal nyata dengan mock operasi.
- README, riwayat dan panduan ini. Installer utama, update.sh, helper SSH/Xray, menu lainnya, dependency/runtime Node, konfigurasi, port, firewall dan rotasi log tidak berubah.

## Penanganan gagal
- Jika operasi ditolak sebelum perubahan dan alasan persis cocok dengan helper release yang diaudit (hash sebelum dan sesudah), API mengembalikan REJECTED. Bot Tahap 11 dapat menyelesaikan gagal dan refund debit create/renew, tanpa refund untuk delete gagal.
- Untuk SSH renew yang gagal setelah mulai, perubahan expiry/DB/limit/jadwal harus berhasil dipulihkan dan diperiksa ulang sebelum dianggap REJECTED.
- Timeout, error yang tidak dikenal, proses parsial, kegagalan rollback atau helper berbeda tetap UNKNOWN. Jangan menebak kegagalan, jangan auto-refund, jangan menghapus transaksi lama.
- Jurnal dan format receipt sebelumnya tetap kompatibel. Tidak ada proses rekonsiliasi atau migrasi akun baru di VPS. Tidak ada perintah delete, create, renew atau lock baru di installer.

## Cara upload ke GitHub
Ekstrak ZIP rilis. Upload/timpa seluruh isi folder autoscript-main ke root repo yang sama, bukan folder induk/ZIP luar. Jika ingin upload hanya file perubahan runtime, minimal tiga file harus dipasang bersama pada commit yang sama:
1. Optional/api-source.zip
2. Optional/api.sh
3. Cdy/menu.zip

Disarankan sertakan README, riwayat, panduan dan tes agar repo konsisten. Jangan menimpa branch tanpa backup Git/commit sebelumnya. URL instal/update yang lama tidak berubah.

## VPS existing
Pakailah satu VPS uji dahulu. Backup sistem, database akun, konfigurasi API dan journal. Tunggu transaksi berjalan selesai sebelum update API; jangan memutus operasi yang sedang aktif.
1. Menu 8 (Update Script) atau perintah update script pada README. Ini mengganti file menu/library program yang perlu saja. Tunggu berhasil.
2. Menu 13 (Optional Features), 7 (API), 5 (Update API). Konfirmasi bila siap. Updater membuat staging, memeriksa paket dan runtime, mempertahankan konfigurasi API/journal, mengembalikan program lama jika probe/konfigurasi gagal pada jalur rollback yang sudah ada.
3. Periksa versi di tampilan menu API atau:
       cat /opt/serversellvpn-autoscript/VERSION
   hasil 1.6.1. Jika API memang diaktifkan, periksa:
       systemctl is-active apisellvpn
   Coba transaksi kecil di akun uji, periksa saldo dan receipt bot. Bila API sebelumnya OFF, tetap OFF dan jangan hidupkan untuk sekadar tes status.
4. Ulangi setelah staging berhasil. Tidak perlu patch manual account_bridge.py, install ulang VPS atau reboot. VPS baru tetap menggunakan instalasi API opsional menu 13 → 7 → 1.

## Jika gagal
Jangan hapus /var/lib/serversellvpn/transactions atau /etc/apisellvpn/autoscript.env. Jangan memaksa reinstall; lihat log/service dan staging yang tersisa. Untuk rollback ke release lama, revert tiga file Git sebagai satu commit, update menu lalu update API melalui menu yang sama saat tidak ada request aktif. Jurnal yang sudah diselesaikan tidak boleh diubah. Data lama tetap dipertahankan; jika staging gagal atau service belum sehat, periksa manual.

## Pengujian
Tes offline menggunakan SQLite jurnal di direktori sementara, subprocess/helper mock, dan simulasi installer/systemd. Bot Tahap 11 juga diuji terhadap API route/journal dengan operasi akun mock. Tidak ada tes login VPN atau jaringan VPS produksi.

Hasil: 259 tes autoscript lulus (termasuk simulasi staging/rollback dan 6 tes baru), 127 tes BotVPN Tahap 11 lulus memakai API V1.6.1 sebagai sumber contract. Isi arsip dibandingkan byte demi byte: hanya tiga entry paket API (bridge/version/package metadata) dan satu entry menu terenkripsi berubah; semua helper serta konfigurasi asli identik.
