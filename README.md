### INSTALL SCRIPT — TAHAP 4 (MODULAR)

Ekstrak ZIP lengkap ke direktori tersendiri, masuk ke folder `v5-main`, lalu:

```bash
chmod +x v5.sh
bash v5.sh
```

**Hanya untuk VPS baru/testing.** Installer lama menginisialisasi ulang database akun; jangan menjalankan `v5.sh` di VPS yang sudah berisi pelanggan. Branding dan endpoint repo asli tetap dipertahankan. Instalasi membutuhkan akses internet dan dependensi upstream.

Profil default: SSH + Xray (VMess, VLESS, Trojan). OpenVPN, NoobzVPN, SlowDNS, UDP Custom, UDP Mini, Shadowsocks, bot panel Telegram, dan API SellVPN tidak diaktifkan otomatis. Pilih menu utama **13 — OPTIONAL SERVICE MANAGER** atau ketik `service-manager`. Untuk melihat status: `service-manager list`.

### PERINTAH UPDATE

Untuk VPS yang sudah menggunakan paket tahap 4, gunakan menu 8 (paket lokal) atau `bash /opt/kizaru-modules/update.sh`. Untuk migrasi dari versi lama, gunakan `bash update.sh` dari folder ZIP lengkap setelah backup dan pengujian. Update tidak mematikan modul lama secara otomatis. Jangan gunakan URL installer/update standalone lama untuk versi modular karena dapat mengambil kode original.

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
