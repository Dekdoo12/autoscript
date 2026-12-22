### INSTALL SCRIPT 
<pre><code>apt update -y; apt install -y wget curl jq at screen; wget -O v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && chmod +x v5.sh && { if command -v screen >/dev/null; then screen -S install bash ./v5.sh; else bash ./v5.sh; fi; }
</code></pre>

### PERINTAH UPDATE 
<pre><code>wget -q https://raw.githubusercontent.com/Dekdoo12/autoscript/main/update.sh && chmod +x update.sh && ./update.sh</code></pre>

### RILIS V1.9.1 — Integrasi API Bot Tahap 11
- API V1.6.1 kini sudah menyatu dalam `Optional/api-source.zip` dan menu update resmi. Tidak perlu mengunggah atau menyalin patch `vps-api-tahap11` secara manual ke setiap VPS.
- Upload isi arsip rilis ke **root repository GitHub autoscript yang sama**, termasuk `Optional/api-source.zip`, `Optional/api.sh` dan `Cdy/menu.zip`. Jangan upload ZIP luar saja.
- Pada VPS lama: backup dan hentikan transaksi aktif; jalankan **menu 8 (Update Script)** terlebih dahulu, kemudian **menu 13 (Optional Features) → 7 (API) → 5 (Update API)**. Tunggu hingga muncul API V1.6.1. Tidak perlu reinstall autoscript, reboot atau edit AUTH_KEY.
- API tetap opsional. Hanya update API secara eksplisit; API yang OFF tidak otomatis dinyalakan. Update API aktif menjeda service sementara dan menggunakan staging/rollback installer lama. Journal dan pengaturan API dipertahankan.
- API membedakan penolakan yang terbukti sebelum perubahan dari kegagalan yang belum pasti. Hasil yang tidak terverifikasi tetap UNKNOWN supaya Bot Tahap 11 tidak refund secara salah. Helper SSH/Xray, port, profil, database, domain, dan konfigurasi VPN tidak diganti oleh patch API.
- Panduan lengkap: `PERBAIKAN_API_TAHAP_11.md`. Uji pada satu VPS staging dahulu; pengujian lokal tidak membuktikan kompatibilitas VPS produksi.

### RILIS V1.9 — TAHAP 8
- Pasangan: API V1.6 (sudah ada di Optional/api-source.zip) dan Bot V5.2.4.
- Update VPS lama melalui menu 8, kemudian menu 13 -> 7 -> 5 untuk API terpasang. Tidak perlu reboot/reinstall.
- Ikuti AUDIT_TAHAP_8.md (panduan upgrade dan checklist staging) sebelum produksi. 388 tes lokal lulus; pengujian VPS langsung dan QRIS live belum dilakukan.
- API tetap opsional. Jika update API terputus dan meninggalkan staging, jangan hapus cadangan atau memaksa reinstall; periksa manual.

### FITUR TAMBAHAN
- Tambah Swap 1GiB
- Pemasangan yang dinamis
- Tuning profile pada server
- Xray Core
- Penambahan fail2ban
- Auto block sebagian ads indo by default
- Auto clear log per 3 menit
- Auto deler expired
- User Details Akun

### PORT INFO
```
- TROJAN WS 443
- TROJAN GRPC 443
- SHADOWSOCKS WS 443
- SHADOWSOCKS GRPC 443
- VLESS WS 443
- VLESS GRPC 443
- VLESS NONTLS 80
- VMESS WS 443
- VMESS GRPC 443
- VMESS NONTLS 80
- SSH WS / TLS 443
- SSH NON TLS 8880
- OVPN SSL/TCP 1194
- SLOWDNS 5300
```

### SETTING CLOUDFLARE
```
- SSL/TLS : FULL
- SSL/TLS Recommender : OFF
- GRPC : ON
- WEBSOCKET : ON
- Always Use HTTPS : OFF
- UNDER ATTACK MODE : OFF
```


### Perbaikan API Tahap 3 — V1.6
- Trial SSH baru limit 1 IP dengan scheduler identitas/expiry; trial lama 99 tetap dikenali. API V1.3 memerlukan helper trial ini.
- Kuota Xray 0 eksplisit unlimited; file kuota hilang/kosong tidak lagi dianggap unlimited saat unlock. Audit data lama dahulu pada VPS uji. Update menu tidak otomatis mengganti limit pelanggan.
- Tidak mengubah perintah instalasi/update, token, backup, setting monitor atau fitur opsional. Lihat RIWAYAT_PERBAIKAN_API.md.

### Perbaikan API Tahap 4 — V1.7
- Worker kuota VMess/VLESS/Trojan berbagi satu query statistik non-reset; fallback per akun dengan batas waktu dan cursor. Status service tetap independen.
- Over-quota lintas protokol dan trial jatuh tempo bersama diproses dalam satu transaksi/restart jika perlu.
- Optimasi scan SSH dan access.log IP Xray; tidak mengubah nilai limit, kebijakan lock/unlock, pengaturan monitor atau jadwal reboot.
- Setelah upload source lengkap ke GitHub, gunakan Update Script menu 8 pada VPS uji agar menu.zip dan wrapper Fls terpasang bersama. Tidak perlu menjalankan installer fresh. Update dapat menjeda/restart worker, bukan jaminan tanpa gangguan. Lihat RIWAYAT_PERBAIKAN_API.md.

### Perbaikan API Tahap 7 — V1.8
Upload seluruh isi `autoscript-main` ke repo GitHub yang sama (termasuk `Optional/api-source.zip` dan `Cdy/menu.zip`). Perintah instal/update di atas tetap.

- VPS lama: jalankan Update Script menu 8 terlebih dahulu, kemudian menu 13 (Optional Features) -> 7 (API) -> 5 (Update API). Jangan reinstall VPS.
- VPS baru: setelah instal autoscript, API tidak otomatis dipasang. Menu 13 -> 7 -> 1 (Instal); masukkan AUTH_KEY API yang dipakai bot. API memakai port 5888 yang sama.
- API lama hanya dimigrasikan otomatis jika `apisellvpn.service` aktif, unit standar root dan AUTH_KEY dapat diverifikasi. Program baru dipasang melalui drop-in tanpa mengganti unit asal. Jika unit custom, tidak aktif atau konfigurasi tidak bisa divalidasi, migrasi dibatalkan; jangan hapus API lama untuk memaksa update. API baru yang dinonaktifkan dapat diupdate tanpa dihidupkan.
- API baru memakai Node 22.24.0 Linux x86_64 dengan runtime sendiri dan SHA256 resmi; npm memasang Express 4.x secara lokal. VPS perlu akses HTTPS ke GitHub, nodejs.org dan registry.npmjs.org, serta python3/curl/tar/xz/sha256sum/timeout. Tidak mengubah Node sistem/bot. Tidak ada download runtime saat instal/update autoscript biasa.
- Update API aktif menjeda API; selesaikan transaksi bot terlebih dahulu (terutama status RUNNING/UNKNOWN). Update mempertahankan key, konfigurasi service, journal `/var/lib/serversellvpn/transactions`, dan akun pelanggan. Challenge HTTP(S) loopback bukan verifikasi koneksi dari bot luar VPS. Buka port 5888 hanya untuk sumber yang dipercaya melalui firewall/provider bila perlu; HTTP lama tidak terenkripsi, TLS mengikuti konfigurasi API tahap 5. Tidak perlu reboot.
- Pilihan 3 = disable dan simpan data; 2 = aktifkan + startup saat reboot; 4 = hapus permanen termasuk jurnal transaksi API (konfirmasi HAPUS). Jangan hapus ketika ada transaksi bot belum selesai. Path legacy tidak dikenal tidak dapat dijamin bersih.
- Lihat RIWAYAT_PERBAIKAN_API.md. Pengujian offline saja; tahap 8 pengujian VPS dan audit akhir.
