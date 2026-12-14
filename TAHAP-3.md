# KIZARU STORE VPN — Tahap 3 (backend Xray)

Basis: autoscript-stage1-refined-stage2-stage4-github.zip. Ruang lingkup: poin 9–19 dan 36. Distribusi GitHub dan perintah README tetap sama. Build pengujian, bukan stable release. Tidak ada instalasi root atau pengujian jaringan VPS dalam lingkungan build.

## Implementasi dan batasan per poin

| Poin | Hasil |
|---|---|
| 9 | Empat daemon kuota diganti satu xray-quota.service; wrapper lama tidak menjalankan polling tambahan. |
| 10 | Sleep 60 detik setelah siklus selesai; bukan deadline real-time. |
| 11 | Satu batch statsquery untuk seluruh akun terkelola per siklus, tanpa reset counter; downlink seperti semula. Checkpoint tambahan saat perubahan konfigurasi. |
| 12–13 | Tambah/hapus memakai transaksi, validasi, checkpoint dan satu restart jika konfigurasi efektif berubah. API user dinamis belum diimplementasikan. |
| 14 | Renew hanya memperbarui metadata expiry/limit, tanpa restart jika konfigurasi efektif sama. |
| 15 | Lock/unlock memakai transaksi; satu restart bila perlu. Kuota/IP dan data credential dipertahankan. Konfigurasi custom yang tidak bisa direkonstruksi ditolak. |
| 16 | Limit IP opsional menggunakan satu tail log maksimal 8 MiB dan jendela 60 detik, berdasarkan email tepat, IPv4/IPv6. Bukan penghitungan sesi simultan. |
| 17 | flock bersama pada backend, updater, dan pengelolaan modul Shadowsocks. Tidak mencakup semua script eksternal/legacy. |
| 18 | Validasi kandidat dengan xray run -test; penulisan atomik per file; journal transaksi, rollback pada kegagalan yang tertangkap. |
| 19 | Versi lama 1.8.24 tetap dipin; belum diuji kompatibilitas runtime. Tidak klaim versi terbaru. |
| 36 | Auto expired batch; nol restart jika tidak ada perubahan inbound, paling banyak satu untuk batch aktif. Akun terkunci expired juga dibersihkan. Jadwal cron tidak diubah. |

Xray v1.8.24 menyediakan statsquery, tetapi CLI rilis itu tidak menyediakan perintah add/remove user yang dibutuhkan. HandlerService pada tingkat protokol bukan berarti CLI atau konfigurasi asli mendukung migrasi dinamis siap pakai. Implementasi gRPC dan tag inbound yang konsisten memerlukan pengujian tersendiri; tidak memaksakan upgrade versi. Restart terencana masih dapat memutus koneksi pelanggan lain.

## Kuota dan migrasi

File legacy /etc/limit/<protocol>/<user> dan batas lama tetap dipakai. State baru /etc/xray/.kizaru-quota-state.json menyimpan fingerprint credential, InvocationID, raw counter dan total; write-ahead state disimpan sebelum mirror penggunaan. Tidak mereset statistik Xray. Counter yang hilang karena core crash/restart eksternal sebelum checkpoint tidak dapat dipulihkan. Trafik di antara checkpoint dan restart juga dapat tidak tercatat. Nama email yang sama pada protokol berbeda tidak bisa dipisah oleh StatsService; akun ambigu dilewati dan dilaporkan. Kuota tidak real-time: overshoot mungkin terjadi sampai siklus berikutnya. Batas 0 berarti unlimited. Jangan menghapus state atau mengedit counter manual tanpa memahami rekonsiliasi.

Konfigurasi /etc/xray/.kizaru-quota-settings.json mempertahankan status daemon lama sejauh terbaca dari systemd. Instalasi baru: kuota ON, IP OFF. Shadowsocks tetap opsional; tidak diaktifkan oleh migrasi. Worker tidak meng-query core jika tidak ada akun yang dikelola. Menu limit mengaktifkan/menonaktifkan kebijakan worker, bukan membuat daemon baru. Akun kena kuota/IP dikunci; data tidak dihapus. Naikkan batas sebelum unlock bila pemakaian masih melebihi batas. Legacy wrapper daemon tidak menjalankan pemeriksaan lagi; gunakan `kizaru-xray once` untuk menjalankan satu siklus (dapat menindak akun).

IP dari proxy loopback atau format log yang tidak cocok tidak dihitung. Xray log yang dikosongkan cron lama dapat mengurangi deteksi; rotasi log adalah tahap 6. Pemindaian dibatasi agar file besar tidak membebani server. IP berbeda bisa merupakan pergantian jaringan sah; fitur ini opt-in.

## Kompatibilitas dan recovery

Backend menyimpan marker dan format akun legacy, port, UUID, password dan expiry. Renew tidak mengganti credential. Penghapusan file batas IP sekarang hanya milik akun yang dipilih. At job trial baru mengandung tanggal dan credential untuk mencegah job lama menghapus akun yang dibuat ulang. Job lama hanya memiliki tanggal atau tidak ada tanggal; job tanpa tanggal ditolak dan perlu penanganan lewat menu trial. Tidak ada perubahan struktur menu utama; hanya aksi menu akun/limit yang diganti. Bot/API pihak ketiga, restore manual, fixxray dan perubahan domain/cert belum seluruhnya memakai lock atau checkpoint. Jangan menjalankan provisioning bot/API lama atau restore bersamaan dengan worker/operasi akun; selesaikan integrasi tahap 7 sebelum penggunaan produksi. Tidak ada perubahan pada SSH, tuning jaringan, jadwal reboot atau backup rutin selain integrasi jalur backup yang diperlukan.

Jika transaksi gagal, backup journal ada di /var/backups/kizaru-xray/txn-*. manifest.json mencatat path relatif, backup konten dan metadata file. Jika rollback gagal atau proses mati mendadak, transaksi berikutnya ditolak. Gunakan console VPS/snapshot, hentikan worker, periksa isi journal dan konfigurasi, lakukan pemulihan terkontrol oleh admin, validasi core dan data akun; jangan menghapus journal sebelum pemulihan benar-benar diverifikasi. Tidak ada rollback otomatis seluruh OS. Update menggunakan backup tahap 1; tidak mengganti database akun dengan snapshot lama secara otomatis. Ambil snapshot provider sebelum mencoba migrasi.

## Checklist uji VPS (belum dilakukan)

1. Instalasi baru dengan SSH, VMess, VLESS, Trojan; uji WS/gRPC/TLS/non-TLS dan koneksi nyata. Aktifkan Shadowsocks dari Service Manager bila diperlukan.
2. Snapshot VPS lama, simpan jumlah akun/UUID/expiry/limit/usage. Update dari GitHub. Bandingkan sebelum/sesudah, cek satu worker aktif dan legacy unit mati.
3. Kirim trafik terukur untuk tiap protokol, verifikasi counter dan file usage; coba restart worker tanpa restart core, uji restart core terencana. Uji limit dan akun dengan email duplikat.
4. Uji add/renew/delete/lock/unlock/trial; pastikan renew tidak mengubah InvocationID; uji beberapa expired sekaligus. Uji custom config dan rollback pada VPS testing.
5. Uji IP IPv4/IPv6, loopback/proxy, log rotation dan batas. Uji kestabilan SSH dan modul opsional sebelumnya.
6. Uji minimal 24–72 jam dan bandingkan CPU, RAM, I/O, jitter, error log, jumlah restart. Tidak ada angka penghematan aktual dari build lokal.

## File perubahan

- Fls/xray-backend.py, Fls/xray-quota.service (baru)
- Fls/limit.sh, Fls/limit-ip, Fls/quota, Fls/vmess, Fls/vless, Fls/trojan, Fls/shadowsocks
- v5.sh, update.sh, Modules/deploy.sh, Modules/service-manager, Security/backup-manager, Security/SHA256SUMS
- Cdy/menu.zip (39 script; daftar di bawah), README.md
- Tests/test_xray_stage3.py (baru), Tests/test_ssh_stage2.py (batas invariant disesuaikan untuk perubahan Xray yang diotorisasi)
- TAHAP-3.md, HASIL-TEST-TAHAP-3.txt

### File menu diubah
- `menu/add-ssr`
- `menu/add-tro`
- `menu/add-vle`
- `menu/add-vme`
- `menu/change-vless-qouta`
- `menu/change-vmess-qouta`
- `menu/del-ssr`
- `menu/del-tro`
- `menu/del-vle`
- `menu/del-vme`
- `menu/expire-trial`
- `menu/fixxray.sh`
- `menu/ganti-ip-trojan`
- `menu/ganti-ip-vless`
- `menu/ganti-ip-vmess`
- `menu/hapus-expired`
- `menu/hapus-trial`
- `menu/killtrial`
- `menu/limit-on-off`
- `menu/lock-tr`
- `menu/lock-vl`
- `menu/lock-vm`
- `menu/recover-tr`
- `menu/recover-vl`
- `menu/recover-vm`
- `menu/renew-ssr`
- `menu/renew-tro`
- `menu/renew-vle`
- `menu/renew-vme`
- `menu/reset`
- `menu/trial-ssr`
- `menu/trial-tro`
- `menu/trial-vle`
- `menu/trial-vme`
- `menu/trojan-qouta`
- `menu/unlock-tr`
- `menu/unlock-vl`
- `menu/unlock-vm`
- `menu/xp`
