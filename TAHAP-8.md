# Tahap 8 — Final Audit & Testing (RC1, belum produksi)

Basis: autoscript tahap 1–7 refined Drive Update. Branding KIZARU STORE VPN, repository Dekdoo12/autoscript main, 114 file menu, port pelanggan, Dynamic Xray API, Optional Service Manager, dan format akun terkelola dipertahankan. API SellVPN refined dan botvpnv4 eksternal tidak diubah. API tetap di Google Drive ID `12JM5LGJi7vC_IV2lNK2aB1JIWrHzMPBy`, port HTTP 5888 dan AUTH_KEY lama.

## Temuan dan perubahan

- `v5.sh`: cek kompatibilitas platform, lisensi dan domain lebih awal; kegagalan service lebih terlihat; instalasi menu terverifikasi tanpa eksekusi encryptor tertutup; hapus notifikasi eksternal bawaan, konfigurasi SMTP/rclone bersama dan pemanggilan penimpa firewall lama. Instalasi baru saja, bukan jalur update akun pelanggan.
- `Fls/xray-backend.py`, `Modules/config.py`: ganti kredensial contoh Xray yang sebelumnya sama pada seluruh VPS, hanya pada anchor template yang dikenali; akun pelanggan terkelola tetap utuh. Shadowsocks opsional kompatibel dengan anchor baru. Migrasi VPS lama secara eksplisit melalui `kizaru-xray secure-template` (restart tervalidasi jika ada perubahan). Akun tak terkelola yang memakai kredensial contoh harus dibuat ulang sebagai akun terkelola. Konfigurasi API privat tetap dipertahankan.
- `Cfg/nginx.conf`, `Modules/network.py`: nonaktifkan directory listing; URL file langsung tetap tersedia untuk kompatibilitas (ini bukan autentikasi file). Migrasi proxy lama melalui `kizaru-network plan` dan `kizaru-network apply-proxy`.
- `Cfg/backupbot.conf`, `Cfg/rclone.conf`: konfigurasi contoh tanpa token bersama; backup default lokal. Backup Telegram manual membutuhkan konfigurasi administrator sendiri dengan permission privat. Cabut/rotasi token atau kredensial lama di provider, VPS dan riwayat Git; menghapusnya dari versi baru tidak mencabut token lama.
- `Fls/cf.sh`, `Bot/bot/bot/bot-cf`, `Bot/bot.zip`: Cloudflare memakai token lokal milik administrator, bukan token bawaan. Bot reseller eksternal tidak disentuh. Bot panel Kyt internal berbeda dari bot reseller eksternal.
- `Vpn/vpn.zip`, `Vpn/openvpn`, `Fls/openvpn`, `Fls/openvpn.bak`: hapus material kunci bersama dan log dari arsip OpenVPN, buat CA/server key unik secara lokal untuk instalasi baru, verifikasi input arsip dan hindari overwrite konfigurasi yang ada. OpenVPN lama tidak otomatis diganti; rotasi PKI lama serta penerbitan ulang profil klien perlu maintenance dan pengujian. Periksa NAT/routing sesuai jaringan VPS.
- `Fls/ipserver`: delegasi ke firewall helper, bukan menimpa semua rule.
- `Cdy/menu.zip`: hanya 7 entri berubah (`del-tro`, `backup`, `restore`, `change-domain`, `fixcert`, `fixxray.sh`, `m-panel`); menu utama dan jumlah entri tidak berubah. Hapus restart tersembunyi pada hapus Trojan; perbaikan Xray mengambil binary terverifikasi, menyimpan backup dan mempertahankan konfigurasi serta drop-in; repair SSL tidak mengunduh installer tak terverifikasi. Repair eksplisit dapat memutus sesi dan perlu pemulihan manual jika gagal.
- `Security/legacy-zip.py`, `Modules/deploy.sh`, `update.sh`: helper ekstraksi privat untuk backup legacy, dengan penolakan traversal/symlink/duplicate/arsip berlebihan. Restore legacy langsung ke passwd/shadow dan konfigurasi aktif **sengaja ditahan**; menu hanya menyiapkan ekstraksi untuk pemeriksaan/pemulihan terencana, bukan restore aktif. Menu panel pihak ketiga dipertahankan tetapi eksekusi installer tanpa verifikasi **ditahan** sampai sumber terverifikasi. Ini adalah pembatasan fungsi yang disengaja, bukan jaminan semua fitur lama dapat dieksekusi.
- `Security/SHA256SUMS`: regenerasi manifest; `Tests/test_final_stage8.py`: 13 tes baru. Tes historis `test_resource_stage6.py`, `test_integration_stage7.py`, `test_sellvpn_refined.py`, `test_xray_dynamic.py` disesuaikan pada pemeriksaan identitas file untuk perubahan audit yang disengaja; pengujian fungsional sebelumnya tetap dijalankan.

## Hasil audit lokal

162 tes baseline lulus, 175 tes sesudah perubahan lulus (13 tambahan, tidak ada skip). Lihat HASIL-TEST-TAHAP-8.txt. Nginx, logrotate, OpenSSL, Node HTTP lokal benar-benar diuji; Xray RPC, transaksi akun dan systemd memakai simulasi/fixture. Pemeriksaan source shell lepas: 87 lulus. Source Python lepas: 25 lulus kompilasi Python 3, satu file legacy `Fls/ws.py` masih Python 2 dan tidak digunakan pada jalur default baru (unit legacy `socks.service` tidak dipasang oleh installer modular). Jangan mengaktifkan unit legacy tersebut tanpa porting/pengujian. Source shell dan Python dalam menu/bot diuji melalui suite.

## Migrasi VPS lama (testing/maintenance)

1. Cadangkan dan snapshot dari provider. Simpan akses console dan satu sesi SSH admin. Jeda transaksi bot menuju VPS ini. Jangan jalankan `v5.sh` pada VPS berisi akun.
2. Upload isi folder `v5-main` ke root repo setelah audit secret/publish; jalankan perintah update di README. Periksa status service. Backup lokal `kizaru-backup create manual` / `kizaru-backup list`.
3. Periksa `kizaru-xray dynamic-status`; jika OFF, pasang python3-grpcio melalui APT dan jalankan `kizaru-xray dynamic-enable` saat maintenance. Ini memerlukan restart terencana. Kemudian `kizaru-xray dynamic-check`. Pada VPS lama gunakan `kizaru-xray secure-template` setelah backup untuk mengganti anchor contoh jika masih ada (restart apabila berubah). Uji akun terkelola yang sudah ada.
4. Tinjau `kizaru-network status`, `kizaru-network plan`, `kizaru-firewall status`; jalankan `kizaru-network apply-proxy` dan `kizaru-network apply-kernel` hanya setelah review. Tinjau `kizaru-resource plan` lalu `kizaru-resource apply`. Tidak otomatis menimpa jaringan/cron custom.
5. Bila API masih versi lama, `service-manager update api`. Bila sudah refined, tidak perlu mengganti ZIP API atau mengubah AUTH_KEY. Uji status `systemctl status apisellvpn --no-pager` dan transaksi test dari bot. Jika gagal, rollback sesuai `TAHAP-7-REFINED.md`.
6. Uji SSH, WS, VMess/VLESS/Trojan (TLS/non-TLS, WS/gRPC), SS opsional, kuota/expired/lock, reboot, DNS/SSL, firewall, backup/restore di VPS disposable, trafik 24–72 jam, dan CPU/RAM/jitter sebelum update massal.

## Blocker sebelum stable release

- Google Drive live tidak terverifikasi: curl gagal resolusi DNS. ID dan checksum lokal benar. API ZIP tidak diubah, SHA-256 `d385743580782d0b9025803363e9b2d6879d5e70cf28a1d0b70950bd7b5b6024`. Pastikan file dapat diunduh publik dan byte identik. Bot reseller SHA-256 tetap `ef58f768b86e6f1a22ad4ad47ecf88eb39e5f1f1640ee9f4fb6de2721ce84295`.
- Tidak ada pengujian instalasi/migrasi root di VPS nyata, Xray dan HAProxy asli, autentikasi SSH, pembayaran QRIS nyata, throughput, penggunaan resource atau 24–72 jam. Xray v1.8.24 dipertahankan untuk kompatibilitas, bukan klaim versi terbaru/bebas kerentanan.
- HTTP 5888 tetap plaintext agar bot original kompatibel. Batasi akses dengan IP VPS bot melalui firewall/provider atau gunakan jaringan privat; allowlist tidak mengenkripsi trafik. Jangan mengganti AUTH_KEY tanpa koordinasi bot.
- Pin tepercaya untuk beberapa binary tertutup masih belum tersedia (UDP Custom, NoobzVPN, gotop). Manifest bukan bukti bahwa binary bebas malware, dan manifest yang dikirim bersama paket bukan tanda tangan release independen. Opaque binary dan riwayat Git belum diaudit sepenuhnya.
- Backup aktif multi-file belum merupakan snapshot konsisten; restore legacy live dan installer panel yang tidak terverifikasi ditahan. Cadangan manual dan snapshot provider masih dibutuhkan. Jangan menganggap rollback installer sebagai rollback seluruh sistem.

Status: RC1, audit kode dan pengujian lokal selesai, persetujuan produksi tertunda sampai blocker dan pengujian VPS ditangani.
