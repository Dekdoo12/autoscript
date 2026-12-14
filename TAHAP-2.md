# Tahap 2 — Stabilitas SSH (poin 20–25)

Basis: `autoscript-stage1-refined-stage4-github.zip`. Repository `Dekdoo12/autoscript`, branch `main`, branding KIZARU STORE VPN, port, database akun, modul opsional, perintah GitHub dan tahap 1/4 dipertahankan. File original tidak ditimpa. Build testing; belum dijalankan di VPS asli.

## Implementasi

| Poin | Perubahan |
|---|---|
| 20 | `tendang` tidak lagi restart SSH sebelum/selesai pemeriksaan. Hanya surplus sesi pelanggan terverifikasi dikirimi SIGTERM. |
| 21 | Tidak restart Dropbear, tidak restart WS dari `limitssh-ip`, tidak mengunci password pelanggan. |
| 22 | Satu snapshot `/proc`, pemindaian tiap file auth log maksimal sekali (tail 16 MiB per file), fallback journal maksimal 20.000 event autentikasi/10 detik. Hasil dideduplikasi per PID, divalidasi terhadap UID, waktu start dan executable. `flock` mencegah enforcement tumpang tindih. |
| 23 | WS start/enable satu kali di installer, `RestartSec=3s` di unit baru; fix WS memakai file cache terverifikasi, mempertahankan config/unit lama jika ada, backup sebelum perubahan, rollback saat kegagalan yang terdeteksi. Tidak mengganti binary WS dengan implementasi baru. |
| 24 | Menu tidak dijalankan otomatis saat login root. Migrasi hanya profil standar V5 (termasuk variasi heredoc `$BASH` yang sebelumnya diperluas), backup dan rollback updater mencakup profil tersebut. Menu tetap bisa dibuka dengan `menu`; profil kustom/symlink tidak ditimpa. |
| 25 | Instalasi baru mempertahankan autentikasi password/key, port 22/2222/2223 dan Dropbear 109/143, PAM, TCP forwarding dan root policy. `StrictModes yes`, `PermitEmptyPasswords no`, `UseDNS no` eksplisit; validasi sshd sebelum penggantian dan reload jika aktif. Fail2ban jail SSH langsung mencakup port terkait; jail Dropbear ditambah jika filter dan log tersedia; loopback dikecualikan agar WS tidak ikut terblokir. Update tidak menulis konfigurasi SSH/jail VPS lama. |

### Kebijakan auto-kill baru

- Per-account limit di `/etc/kyt/limit/ssh/ip/<username>` tetap digunakan, default 2 jika tidak ada. Jika file limit invalid atau symlink: tidak ditindak, bukan dipaksa menjadi nol atau diparsing sebagai shell.
- `tendang N` menggabungkan batas global dan per-user, memakai min(N, limit akun). `tendang` tanpa argumen mempertahankan default global lama 1. `limitssh-ip` dan `mullog` memakai limit akun. Pilihan menu 1 menit sekarang menyimpan `iplimit` yang dimasukkan (bug sebelumnya `$max`). Interval dan jadwal cron yang sudah ada tidak diubah oleh update; menulis jadwal baru secara atomik. Cek ulang limit global di menu setelah migrasi, terutama cron 1 menit yang lama tanpa argumen.
- Hitung sesi SSH TCP terautentikasi, bukan IP unik atau jumlah channel forwarding. SSH-WS lazim terlihat sebagai loopback; tidak mencoba menebak IP asli. Pertahankan sesi tertua sampai batas; targetkan surplus mulai dari yang terbaru. Akun root, akun sistem, admin interaktif dan anggota/grup primer admin lokal dikecualikan. Akun yang diproses harus tercatat di DB SSH atau file limit, UID 1000–65533, shell false/nologin. Akun lama yang tidak tercatat atau memakai shell interaktif tetap dapat login namun tidak ditindak otomatis.
- Monitor OpenSSH harus mempunyai child UID akun pelanggan; root-owned Dropbear perlu bukti journal dengan metadata `_PID`/`_EXE` yang dipercaya, bukan hanya tag syslog; child Dropbear dengan UID akun dapat memakai log file. PID dan proses diverifikasi kembali sebelum SIGTERM melalui pidfd, tidak menggunakan `killall`, `pkill`, restart daemon atau password lock. Kernel/Python tanpa pidfd: gagal aman, tidak ada fallback kill PID mentah. Tidak memutus session admin atau daemon induk berdasarkan rancangan/fixture; harus diuji di sistem nyata.
- Notifikasi Telegram tetap memakai konfigurasi pemilik yang sudah ada (`/etc/bot/.bot.db`), maksimal satu request agregat per siklus jika ada tindakan; tidak mengirim password/token dalam isi notifikasi. Log `/root/log-limit.txt` menyatakan SIGTERM dikirim, bukan jaminan sesi sudah terputus.
- OpenVPN tetap terpantau melalui `cek-ssh` dan `cek-multilogin` jika unit aktif. Tidak dicampurkan dengan enforcement SSH. `m-ssh` Check User Login sekarang read-only, tidak menjalankan tindakan limit tersembunyi. Akun yang sebelumnya sudah terkunci tidak dibuka otomatis, gunakan menu Unlock sesuai kondisi akun.
- Jurnal/log tidak lengkap, log sudah terhapus, layout executable kustom, PID berubah, atau waktu sistem tidak konsisten dapat menyebabkan sesi tidak terhitung. Jangan menyamakan hasil ini dengan jumlah pengguna pasti. Jika banyak sesi tidak terdeteksi, periksa log dan konfigurasi sebelum mengaktifkan auto-kill. Pembatasan log mengutamakan beban rendah dan menghindari salah kill; tidak ada daemon SSH background baru.

## File berubah

- `v5.sh`: instalasi SSH/WS, jail Fail2ban dan profil login standar.
- `update.sh`: deploy helper sebelum menu, backup jalur helper dan profil standar, migrasi profil; tidak merestart SSH/Dropbear/WS saat update. Mekanisme kuota lama tetap ada, updater masih menghentikan dan memulai daemon kuota sesuai tahap 1/4.
- `Fls/sshd`, `Fls/ws.service`: pengaturan baru hanya fresh install/repair unit yang hilang; unit/config custom lama tidak ditimpa updater.
- `Modules/deploy.sh`: cache asset WS dan helper tahap 2; tidak mengubah logic optional manager.
- `Security/backup-manager`: izinkan rollback `/root/.profile` khusus update, backup WS repair terbatas file tanpa snapshot firewall yang tidak dibutuhkan.
- `Security/SHA256SUMS`: manifest diperbarui; `README.md`: petunjuk baru, perintah lama tetap sama.
- `Cdy/menu.zip` (tetap password-protected): 10 member `tendang`, `limitssh-ip`, `mullog`, `cek-ssh`, `ceklim`, `cek-multilogin` (bagian SSH saja), `m-ssh` (cek read-only), `auto-kill`, `Lt-on-off`, `fixws-epro`. Layout, branding, nomor menu dan member lainnya dipertahankan, tanpa mengubah kode Xray.
- Baru: `Fls/ssh-sessions.py`, `Fls/ssh-profile.py`, `Fls/ssh-ws-repair`, `Tests/test_ssh_stage2.py`, dokumen ini dan `HASIL-TEST-TAHAP-2.txt`.

## Instalasi / update GitHub

Upload isi folder `v5-main` (bukan folder pembungkus) ke root repo; audit dan rotasi kredensial/sertifikat bawaan sebelum publikasi. Install baru:

```bash
apt update -y && apt install -y wget curl jq at screen python3 && wget -q -O v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && chmod +x v5.sh && screen -S install ./v5.sh
```

Update VPS lama:

```bash
wget -q -O update.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/update.sh && chmod +x update.sh && ./update.sh
```

Sebelum update, buat snapshot provider dan pertahankan console out-of-band serta SSH kedua. Pertimbangkan mematikan auto-kill lama melalui menu saat maintenance agar cron lama tidak merestart layanan sebelum wrapper diganti, lalu aktifkan kembali setelah cek read-only. Jangan menjalankan `v5.sh` pada VPS yang sudah berisi pelanggan. Jalankan `menu` manual setelah login. Perintah diagnostik read-only:

```bash
kizaru-ssh-sessions list
kizaru-ssh-sessions counts
systemctl status ssh dropbear ws fail2ban --no-pager
journalctl -u ssh -u dropbear -u ws --since '30 minutes ago' --no-pager
```

Repair WS hanya jika perlu: menu Fix WS/ePro (konfirmasi y) atau sebagai root `kizaru-ssh-ws-repair`. Bisa memutus SSH-WS; gunakan console atau SSH langsung. Repair mempertahankan konfigurasi serta status enable saat boot, dan hanya memulai/restart bila diperlukan. Binary tertutup tetap tidak diaudit internalnya; verifikasi checksum menjamin kesesuaian dengan rilis, bukan bebas malware. Backup WS ada di `/var/backups/kizaru/`, recovery manual melalui `kizaru-backup verify ID` dan `kizaru-backup extract ID /root/kizaru-recovery` (direktori baru kosong mode 700). Rollback repair yang gagal hanya file WS; jika gagal pulih gunakan console/snapshot.

## Uji VPS sebelum produksi

1. Install dan update di VPS Debian/Ubuntu yang didukung V5; pastikan port/auth/ban config, console, menu, modul opsional dan data akun tetap berfungsi. Jalankan `sshd -t`, `fail2ban-client -t`, cek log dan status service. Pada VPS lama jangan paksa mengganti konfigurasi autentikasi atau unit custom.
2. Buat akun testing lewat menu, koneksikan SSH TCP, Dropbear, SSH WS/TLS, password dan publickey jika dikonfigurasi; pastikan list/count benar untuk sesi aktif dan kosong setelah disconnect.
3. Pakai akun test dengan limit 2 dan tiga sesi, satu sesi akun lain dan admin root. Jalankan autokill terkontrol; hanya sesi surplus yang boleh terputus. Verifikasi tidak ada restart daemon; uji journal-only, auth log rotation, koneksi lama, reconnect, invalid limit, reboot. Bila sesi tidak terdeteksi, jangan aktifkan enforcement produksi.
4. Uji akun trial, renew, lock/unlock manual, bot notifikasi, OpenVPN opsional, service-manager, backup/restore. Uji repair WS yang memang diperlukan dan rollback. Pantau CPU/RAM/login/ping sebelum/sesudah; tidak ada angka penghematan yang diklaim tanpa benchmark.

Tahap 3 (algoritma kuota dan restart Xray), 5 (BBR/sysctl/Nginx/HAProxy/firewall), 6 (cron/reboot/backup rutin), 7 (cache IP, timeout menu, integrasi bot/API), 8 (pengujian keseluruhan) tidak dikerjakan. Menu manual masih dapat menunggu request internet; cache/timeout merupakan tahap 7. Hash pihak ketiga dari tahap 1 masih memerlukan pin tepercaya untuk beberapa modul; material kunci/kredensial bawaan masih harus diaudit/dirotasi sebelum upload. Tidak ada klaim pengujian live, tidak ada eksekusi installer di lingkungan kerja.
