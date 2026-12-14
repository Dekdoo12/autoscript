# TAHAP 1 — Backup dan keamanan dasar (49, 50)

**Dokumen historis tahap pertama:** prosedur pin wajib, ACME dan cakupan backup diperbarui dalam `TAHAP-1-REFINED.md`. Gunakan dokumen terbaru untuk instalasi.

Basis kumulatif: `autoscript-main(2).zip` → `autoscript-stage4-github.zip` → paket ini. Repository tetap `Dekdoo12/autoscript`, branch `main`, branding KIZARU STORE VPN, installer `v5.sh`, updater `update.sh`. Cdy/menu.zip identik dengan tahap 4. Tidak mengubah algoritma kuota, interval polling, limit IP, cron, BBR, tuning jaringan, port, UUID, format akun, atau profil modul tahap 4. Perubahan pada batas kegagalan service kuota untuk memungkinkan rollback, bukan optimasi performa tahap 3.

## 49 — Verifikasi aset

- `Security/SHA256SUMS`: checksum SHA-256 file payload dari repository, termasuk arsip menu, binary lokal, dan entrypoint. Verifikasi dilakukan sebelum install/update; file yang berasal dari repository dipasang dari salinan rilis lokal terverifikasi, bukan diunduh ulang satu per satu dari branch main.
- Bootstrap menolak archive traversal, symlink/hardlink, special files, nama ganda, dan archive tanpa root tunggal. Unduhan via HTTPS. Memerlukan Python 3, tar dan sha256sum.
- `Security/verify.sh`: unduhan upstream ke file temporer mode privat, hash yang diharapkan wajib tersedia, validasi dilakukan sebelum mengganti file tujuan. Unduhan yang gagal tidak mengganti file lama. Tidak ada bypass otomatis, TOFU, atau hash dummy.
- Xray tetap versi 1.8.24; unduh langsung release ZIP yang dipin SHA-256, tidak lagi `curl | bash` installer main. Binary disalin ke `/usr/local/bin/xray`; service bawaan V5 masih dibuat dengan config `/etc/xray/config.json`; geodata diperoleh melalui hash yang dipin. ACME tidak langsung di-upgrade dari sumber tak dipin. Konfigurasi SSH kandidat diuji sebelum penggantian.
- Modul UDP Custom, API SellVPN, NoobzVPN: file eksternal wajib hash yang disetujui. Binary UDP/API tetap diperiksa ELF; config UDP juga diperiksa JSON. OpenVPN, bot dan binary modul bawaan menggunakan cache payload terverifikasi.
- Penghapusan lock/database dpkg dan chmod massal `/usr/bin/*` dari installer bot dicegah. Pengambilan KEY/CHATID instalasi tidak lagi menjalankan eval dari network; password tidak dikirim di notifikasi instalasi. Tidak mengubah format data akun.

### Menyiapkan pin upstream (wajib untuk instalasi baru)

ZIP asli tidak menyertakan checksum independen untuk unduhan pihak ketiga. File `Security/upstream.sha256` sengaja belum berisi nilai hash. Jangan memasukkan hash dari file yang belum dipercaya, dan jangan menghapus pemeriksaan. Dapatkan nilai SHA-256 resmi dari publisher atau sumber independen yang telah direview; jika upstream tidak menyediakannya, review artefak terlebih dahulu sebelum menyetujuinya. Lihat `Security/upstream.sha256.example` untuk label dan URL. File policy berformat satu baris `SHA256 LABEL` untuk setiap payload, tanpa duplikat.

Label wajib installer baru: `xray-release`, `acme` (jika ACME belum terpasang), `vnstat`, `wondershaper`, `geosite`, `geoip`. `gotop` opsional, dilewati jika belum memiliki pin. Label modul tambahan: `noobzvpn`, `udp-custom`, `udp-config`, `apisellvpn`. Semua payload wajib diunduh dan diperiksa sebelum installer melakukan perubahan OS; pin tidak cocok berarti batal. ACME yang sudah dipasang admin sebelumnya tidak diverifikasi ulang. URL HEAD/latest lama dapat berubah; pilih artefak/release tetap yang disetujui dan sesuaikan URL/pin sebagai satu perubahan yang direview. Jangan mengubah pin otomatis hanya untuk menghilangkan error.

Cara sentral (disarankan untuk banyak VPS): maintainer isi `Security/upstream.sha256` pada repository, lalu jalankan `bash Security/make-manifest.sh` di checkout yang sudah diperiksa, commit manifest dan policy bersama source. Publish seluruh isi folder v5-main. Semua VPS akan menggunakan policy tersebut; tidak perlu upload ZIP per VPS. Alternatif override lokal: buat `/etc/kizaru-security/upstream.sha256` root:root mode 600, isi semua pin yang diperlukan. Policy lokal memiliki prioritas. Jangan menaruh token atau password di file hash.

**Perintah install tetap satu command dari GitHub, tetapi tidak bisa menyelesaikan instalasi baru sebelum pin wajib dilengkapi.** Perintah update VPS lama tidak memerlukan pin upstream tersebut karena tidak memasang core/binary upstream baru. Tes hanya simulasi; versi ini belum terbukti install pada VPS nyata.

### Batas verifikasi

Manifest rilis dan kode datang dari repo yang sama melalui HTTPS; ini pemeriksaan integritas, bukan signature independen yang melindungi dari kompromi akun GitHub. SHA-256 atas binary bundled tidak membuktikan binary tersebut aman; kode tertutup tidak direverse-engineer. Installer upstream seperti NoobzVPN/SlowDNS dan dependensi transitive (pip, gem, apt, ACME renewal, script legacy menu/bot) belum seluruhnya dipin/diaudit. APT mengikuti trust store sistem; pip/gem memiliki risiko sendiri. Menu legacy di Cdy/menu.zip tidak diubah tahap ini. Poin 49 belum dapat dinyatakan selesai end-to-end sampai pin upstream disediakan dan seluruh dependensi diuji.

**Jangan publish ke repo publik sebelum audit dan rotasi kredensial asli:** Cfg/rclone.conf, Fls/cf.sh, Vpn/vpn.zip, konfigurasi notifikasi/backup Telegram dan SMTP di v5.sh/menu/bot dapat berisi material kredensial atau key. File asli dipertahankan agar fitur lama tidak diam-diam rusak, sehingga versi ini BUKAN paket yang telah disanitasi untuk publik. Jangan membagikan backup kepada pihak lain.

## 50 — Backup dan rollback

Command setelah install/update: `kizaru-backup`.

```
kizaru-backup create manual
kizaru-backup list
kizaru-backup verify ID_BACKUP
```

Backup disimpan lokal `/var/backups/kizaru/<ID>`, direktori root-only 700, file 600. Arsip tar.gz menyimpan metadata permission/owner, ACL, xattrs, daftar path yang ada/belum ada, dan SHA-256. Backup manual/preinstall meliputi konfigurasi SSH, Xray, Nginx, HAProxy, Dropbear, PAM, sysctl, firewall/iptables, systemd, cron, database akun/protokol, file akun Linux dan modul. Dump firewall runtime dan sysctl disimpan sebagai referensi; tidak diaktifkan kembali secara otomatis. Ini bukan snapshot disk, bukan backup terenkripsi, bukan backup offsite, tidak menjamin konsistensi file yang berubah bersamaan. Gunakan jendela maintenance/backup provider untuk konsistensi penuh dan simpan salinan aman di tempat lain. Tidak ada cron backup baru, auto-delete, atau upload ke pihak luar; pantau ruang disk.

### Install baru

Guard menolak installer jika database/config V5/Xray lama terdeteksi. Backup preinstall dilakukan sebelum modifikasi paket, config, SSH, firewall, sysctl. Gagal backup/validasi payload membatalkan installer. Tidak ada rollback seluruh OS otomatis: installer mengubah package manager, firewall, kernel, filesystem, dan reboot; snapshot provider tetap diperlukan.

### Update VPS lama

1. Manifest dan menu diperiksa sebelum menghentikan daemon kuota.
2. Updater membuat snapshot file yang akan ditimpa (entry menu, binary helper, cache /opt/kizaru-modules, script/unit limit) dan mencatat active/enabled status unit kuota di memori.
3. Lock bersama Service Manager mencegah dua update/modul berjalan bersamaan. Jika backup gagal, updater tidak menyentuh file aplikasi.
4. Gagal ekstrak/pasang menu/limit atau daemon tidak aktif menghasilkan exit nonzero. Jika telah mulai mengubah file, updater menghentikan daemon kuota, mengembalikan file lama dan menghapus file baru yang tercatat, reload unit, memulihkan status daemon sebelumnya sebisa mungkin.
5. Update tidak secara otomatis merestart SSH, Xray Core atau firewall. Daemon kuota masih dihentikan/dinyalakan kembali sesuai proses updater bawaan. Database akun, UUID, config.json, domain, sertifikat dan kuota tidak ditimpa oleh rollback file updater. Data trafik yang berjalan bersamaan atau perubahan oleh proses lain tidak bisa dijamin atomik.

Rollback otomatis tidak menjamin recovery jika VPS mati mendadak, SIGKILL, disk gagal, atau proses luar mengubah akun/config pada waktu bersamaan. Jika rollback gagal akan muncul peringatan; gunakan console dan snapshot provider. Tidak ada auto-restore database akun lama.

### Recovery konfigurasi manual (console VPS, bukan hanya SSH)

```
kizaru-backup list
kizaru-backup verify ID_BACKUP
install -d -m 700 /root/kizaru-recovery
kizaru-backup extract ID_BACKUP /root/kizaru-recovery
```

`extract` hanya mengekstrak ke direktori absolut baru/kosong mode 700 milik root, bukan mengganti konfigurasi aktif. Bandingkan file dan pulihkan selektif setelah backup kondisi sekarang. Validasi `sshd -t` (dapat juga dengan `-f` kandidat), `nginx -t`, `haproxy -c -f /etc/haproxy/haproxy.cfg`, dan `xray run -test -config /etc/xray/config.json` sesuai versi. Untuk firewall/sysctl review dump dahulu; jangan restore buta melalui satu-satunya sesi SSH. Restore database akun secara offline dengan memperhatikan perubahan setelah backup. Untuk pemulihan penuh OS gunakan snapshot provider.

## Perubahan file

- `v5.sh`, `update.sh`: verifikasi bootstrap/payload, guard instalasi lama, backup preinstall, transaksi update, penanganan kegagalan.
- `Modules/deploy.sh`, `Modules/service-manager`: cache hash dan install helper keamanan, pin upstream, verifikasi modul.
- `Fls/limit.sh`: gunakan payload lokal, error tidak disembunyikan agar rollback berjalan.
- `Bot/kyt.sh`, `Vpn/openvpn`: gunakan arsip cache, hilangkan fallback tak terverifikasi; perbaikan bahaya dpkg/chmod di bot.
- `Security/`: verify.sh, SHA256SUMS, make-manifest.sh, safe-archive.py, backup-manager, policy template dan policy kosong.
- `Tests/test_github_bootstrap.py`, `Tests/test_security.py`: fixture untuk integritas, backup, dan rollback; tahap 4 test tetap dipertahankan.
- `README.md`, `TAHAP-1.md`, `HASIL-TEST-TAHAP-1.txt`: dokumentasi.

Tidak mengubah Cdy/menu.zip. Tidak menjalankan installer, mengaktifkan layanan, atau menyentuh konfigurasi VPS nyata. Build testing; tahap 2, 3, 5, 6, 7, 8 belum dikerjakan.
