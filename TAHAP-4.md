# KIZARU STORE VPN — Tahap 4: Modularisasi service

Sumber: `autoscript-main(2).zip` (folder internal asli `v5-main`).
Lingkup: poin 1–8, 47, 48 dari roadmap. Tidak mengubah algoritme kuota, limit IP, auto-kill, BBR/sysctl, interval cron atau reboot, tuning timeout/buffer, versi Xray, UUID, branding, maupun transport inti. Perubahan pada script perbaikan/update/restore dibatasi pada ketergantungan modul. Status: build pengujian, belum diuji end-to-end pada VPS.

## Profil instalasi baru

| Modul | Default | Cara pengelolaan |
|---|---|---|
| OpenSSH / Dropbear / SSH WS | Aktif | Bawaan installer |
| Xray: VMess / VLESS / Trojan | Aktif | Bawaan installer |
| Nginx / HAProxy | Aktif | Bawaan installer |
| Limit VMess/VLESS/Trojan | Aktif | Daemon lama, terpisah dari UDP Mini |
| OpenVPN | OFF | Service Manager 1; TCP/UDP dan konfigurasi WS lama |
| NoobzVPN | OFF | Service Manager 2 |
| SlowDNS | OFF | Service Manager 3; redirect UDP 53/5300 hanya saat diaktifkan |
| UDP Custom | OFF | Service Manager 4 |
| UDP Mini | OFF | Service Manager 5; pilih 1–3 instance, default 1 ketika dinyalakan |
| Shadowsocks | OFF | Service Manager 6; inbound WS/gRPC dan daemon kuota SS dinonaktifkan |
| Telegram (panel kyt/sellvpn) | OFF | Service Manager 7; pemasangan kyt meminta token/ID, reseller tetap di submenu bot |
| API SellVPN | OFF | Service Manager 8; tidak lagi dipasang otomatis ketika membuka menu |

Aset dan installer tambahan tetap dalam ZIP (sebagian disalin sebagai cache di `/opt/kizaru-modules`); OFF berarti tidak berjalan, bukan semua file modul dibuang. Modul opsional tidak mematikan UDP internal Xray. Port publik utama, path WS/gRPC, dan format akun lama tetap dipertahankan. Nginx tidak membuka listener khusus OVPN 1012 saat OFF; proxy WS OVPN 10012 juga dinonaktifkan. Rute SS yang tidak aktif diberi respons 503. Port unduhan 81 tetap karena dipakai akun SSH/Xray.

## Cara menggunakan

1. Gunakan VPS Debian/Ubuntu x86_64 testing dengan akses konsol provider dan snapshot. Jangan jalankan `v5.sh` pada server pelanggan (installer asli menginisialisasi ulang akun).
2. Ekstrak ZIP penuh ke folder tersendiri, masuk `v5-main`, jalankan `bash v5.sh` sebagai root. Jawab N pada pilihan layanan opsional untuk profil SSH + Xray saja. Instalasi masih memakai dependensi/upstream asli dan membutuhkan internet/domain/izin sebagaimana installer lama.
3. Setelah instalasi, jalankan `menu`, pilih 13, atau jalankan `service-manager`. Pilih modul, lalu instal/aktifkan atau nonaktifkan. Konfirmasi tambahan diberikan sebelum operasi berdampak pada koneksi atau menjalankan installer pihak ketiga. Contoh CLI:

```bash
service-manager list
service-manager status udp-mini
service-manager enable udp-mini 1
service-manager disable udp-mini
```

4. Pada server lama, jangan reinstall. Uji `bash update.sh` dari ZIP penuh setelah snapshot; update menyalin menu tanpa menghapus seluruh `/usr/local/sbin`, mempertahankan service aktif, dan tidak memasang SlowDNS otomatis. Modul lama tidak otomatis dimatikan. Untuk migrasi SlowDNS, gunakan `service-manager disable slowdns` jika tidak dipakai; tindakan tersebut menghapus rule redirect asli dan baris terkait di rc.local. Jangan matikan modul yang masih digunakan pelanggan.
5. Menonaktifkan modul menghentikan dan menonaktifkan unit systemd tanpa menghapus database, akun, sertifikat, atau binary. **Uninstall/purge permanen sengaja belum diterapkan** karena beberapa modul menggunakan installer tertutup dan belum ada inventaris file lengkap. Jangan hapus direktori modul manual tanpa backup.
6. Toggle SS mengubah konfigurasi dengan menjaga komentar penanda akun protokol lain. Bila ada akun SS, kredensial custom, atau database SS yang terdeteksi, penonaktifan ditolak agar data tidak hilang. Toggle SS dapat memutus semua koneksi Xray karena masih menggunakan restart core. Toggle OVPN WS dapat memutus koneksi WS karena restart proxy. Validasi konfigurasi dan rollback file untuk perubahan ini tersedia; bukan rollback seluruh installer upstream. Lakukan saat maintenance tanpa perubahan akun paralel.

## File yang diubah

- `v5.sh`: profil minimal, penghapusan pemasangan otomatis modul opsional, pemisahan kuota dari UDP Mini, konfigurasi SS/OVPN OFF, tanpa rule SlowDNS bawaan, pemasangan manager lokal.
- `update.sh`: paket lokal, menyalin menu tanpa menghapus direktori sbin, cek SlowDNS tanpa memasang, update kuota dari paket lokal.
- `Fls/limit.sh`: memakai file lokal jika tersedia; kuota SS tidak dijalankan jika inbound SS tidak ada. Algoritme dan interval worker lama tidak diubah.
- `Vpn/openvpn`: membaca domain aktif dan menggunakan arsip lokal ketika dipasang setelah instalasi utama.
- `Bot/kyt.sh`: akses data SlowDNS yang tidak wajib, memakai arsip bot lokal bila tersedia. Installer bot lama tetap memerlukan audit keamanan terpisah.
- `Cdy/menu.zip`: 29 script menu diubah; folder dan password arsip asli dipertahankan. Daftar di bawah.
- `Modules/service-manager` (baru): status aktual, enable/disable, installer terpisah, pilihan jumlah UDP Mini, konfirmasi, lock antaroperasi modul, aturan SlowDNS, validasi/rollback perubahan SS dan WS OVPN.
- `Modules/config.py` (baru): perubahan konfigurasi Xray/Nginx/tun yang menjaga marker akun; penolakan jika perubahan berisiko kehilangan akun SS.
- `Modules/deploy.sh` (baru): menyimpan aset modul lokal sehingga menu/update tidak menimpa paket dengan versi lama.
- `Modules/account-status.sh` (baru): informasi modul pada output akun SSH di menu utama.
- `Tests/test_modules.py` (baru): 8 uji lokal tanpa akses VPS produksi.
- `README.md`, `TAHAP-4.md` (dokumentasi), `HASIL-TEST.txt` (hasil pemeriksaan).

Script di dalam `Cdy/menu.zip`: `menu`, `m-ftr`, `m-ssh`, `m-bot`, `m-ssr`, `sd`, `add-nob`, `trial-nob`, `renew-nob`, `del-nob`, `add-ssr`, `trial-ssr`, `renew-ssr`, `del-ssr`, `cek-ssr`, `member-ssr`, `cekudp`, `add-ssh`, `trial-ssh`, `user-ssh`, `reset`, `run`, `restore`, `prot`, `fixws-epro`, `fixxray.sh`, `fixhap`, `hapus-bot`, `updatebot`.

`renew-nob` juga memiliki kesalahan syntax `fi` tanpa pasangan dan perbedaan variabel `User/user` pada sumber asli; diperbaiki karena berhubungan langsung dengan modul NoobzVPN. Menu lama dan opsi utama 1–12 tetap ada, opsi 13 ditambahkan. Output akun SSH dari menu menandai field modul yang OFF. Output bot pihak ketiga/arsip kyt dan API tertutup belum seluruhnya diselaraskan; fitur ini perlu pengujian terpisah sebelum diaktifkan.

## Validasi yang dilakukan

- `bash -n`: file shell baru/yang diubah dan 29 script menu yang berubah lulus.
- `python3 -B Tests/test_modules.py`: 8/8 lulus. Meliputi inbound 9→7→9 dengan kesetaraan JSON (menjaga marker), akun VMess tidak hilang, menolak SS yang berisi akun/custom config, konfigurasi tun reversibel, rute Nginx reversibel, status service mock.
- `nginx -t`: konfigurasi virtual host asli dan profil OFF lulus di sandbox dengan sertifikat dummy. Peringatan `listen ... http2` deprecated berasal dari konfigurasi lama dan dibiarkan karena di luar scope.
- `unzip -t`: arsip menu dan ZIP hasil diuji integritasnya.
- Tidak menjalankan installer, external binary, service systemd nyata, iptables, apt, reboot, atau SSH/Xray di VPS. Tidak ada hasil benchmark CPU/RAM/ping. Xray CLI/Haproxy tidak tersedia untuk uji live; validasi config Xray di atas hanya unit test parser. Uji instalasi, protokol, enable/disable, reboot persistence, backup/restore, bot dan API tetap diperlukan.

## Batasan dan temuan keamanan bawaan (belum diperbaiki)

- Binary/installer eksternal SlowDNS, UDP Custom, NoobzVPN dan API SellVPN belum diaudit; unduhan Google Drive dapat gagal/berubah. Pemeriksaan bentuk file tidak sama dengan verifikasi checksum/sumber. Jangan aktifkan sebelum verifikasi. NoobzVPN mengambil installer upstream asli; hasilnya belum dapat dijamin.
- Installer OpenVPN bawaan membawa material kunci/sertifikat dalam `Vpn/vpn.zip` dan belum ada prosedur rotasi kunci per VPS di tahap ini. Jangan mengaktifkan OpenVPN produksi sebelum memperbaiki hal ini.
- Installer panel bot bawaan menghapus file status/lock dpkg dan melakukan operasi global apt. Jangan aktifkan panel produksi sebelum audit/perbaikan. Notifikasi instalasi/backup lama berbeda dari panel bot dan masih dapat mengirim data ke Telegram sesuai kode asli; terdapat referensi kredensial/password dan tujuan eksternal. Periksa dan hapus/rotasi kredensial yang tidak diperlukan serta verifikasi tujuan backup sebelum menjalankan installer. Jangan publikasikan ZIP tanpa memeriksa rahasia bawaan. Tidak ada rahasia baru yang dibuat.
- Manager tidak mengubah binary tertutup atau semua kemungkinan unit/rule firewall yang dibuat pihak ketiga. Nonaktifkan modul dengan manager dan periksa `systemctl`, `ss -lntup`, serta firewall untuk memastikan tidak ada sisa. Uninstall permanen tidak tersedia. Integrasi bot/API penuh tetap termasuk tahap integrasi berikutnya.
- Masalah polling kuota, restart SSH/Xray saat CRUD akun, sysctl, cron/reboot dan logging dari audit sebelumnya masih ada. Jangan menganggap tahap 4 telah mengoptimalkan semua 52 poin.
