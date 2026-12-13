### INSTALL SCRIPT — TAHAP 4 (MODULAR)

Upload **isi** folder `v5-main` ke root repository `Dekdoo12/autoscript`, branch `main` (bukan file ZIP atau folder pembungkus). File `v5.sh`, `update.sh`, `Modules/`, `Cdy/` dan folder lain harus berada di root repo. Periksa dan bersihkan kunci/kredensial bawaan sebelum publish; lihat `TAHAP-4.md`.

```bash
apt update -y && apt install -y wget curl jq at screen && wget -q -O v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && chmod +x v5.sh && screen -S install ./v5.sh
```

**Hanya untuk VPS baru/testing.** Installer otomatis mengunduh paket lengkap dari GitHub; tidak perlu mengekstrak ZIP manual di VPS. Installer lama menginisialisasi ulang database akun; jangan menjalankan `v5.sh` di VPS yang sudah berisi pelanggan. Branding dan endpoint repo asli tetap dipertahankan. Instalasi membutuhkan akses internet dan dependensi upstream.

Profil default: SSH + Xray (VMess, VLESS, Trojan). OpenVPN, NoobzVPN, SlowDNS, UDP Custom, UDP Mini, Shadowsocks, bot panel Telegram, dan API SellVPN tidak diaktifkan otomatis. Pilih menu utama **13 — OPTIONAL SERVICE MANAGER** atau ketik `service-manager`. Untuk melihat status: `service-manager list`.

### PERINTAH UPDATE

```bash
wget -q -O update.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/update.sh && chmod +x update.sh && ./update.sh
```

Updater otomatis mengambil paket terbaru dari GitHub, termasuk migrasi pertama dari versi lama. Pada tahap 4, menu 8 juga menjalankan updater yang mengambil paket terbaru. Backup/snapshot dan uji di VPS testing terlebih dahulu. Update tidak mematikan modul lama secara otomatis. Pemanggilan langsung dari checkout repository lengkap tetap mendukung pengujian lokal tanpa mengambil arsip baru.

Baca `TAHAP-4.md` sebelum instalasi atau migrasi. Paket ini merupakan build pengujian, bukan rilis produksi terverifikasi.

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
- SHADOWSOCKS WS 443 (opsional)
- SHADOWSOCKS GRPC 443 (opsional)
- VLESS WS 443
- VLESS GRPC 443
- VLESS NONTLS 80
- VMESS WS 443
- VMESS GRPC 443
- VMESS NONTLS 80
- SSH WS / TLS 443
- SSH NON TLS 8880
- OVPN SSL/TCP 1194 (opsional)
- SLOWDNS 5300 (opsional)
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
