# TAHAP 6 — Optimasi resource VPS

Basis: autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-github.zip. Build testing KIZARU STORE VPN; repo Dekdoo12/autoscript/main dan perintah install/update tetap. Ruang lingkup poin 35, 37–44, tidak mengerjakan tahap 7/8.

## Implementasi

| Poin | Perubahan |
|---|---|
|35|Tidak ada cron reboot harian default; prompt akhir instalasi y/N. Jadwal autoreboot eksplisit melalui menu tetap. Jadwal bawaan stock 03:00 dilepas saat migrasi, custom tidak ditimpa.|
|37|Cron pengosongan log stock dilepas. Logrotate Nginx/syslog distro dipertahankan. Xray memakai konfigurasi terpisah dengan state sendiri, dicek tiap jam (menit 17), daily/maxsize 32 MiB, 7 rotasi, delaycompress, copytruncate. Tidak menambah rule ganda bila distro/admin sudah mengelola log Xray.|
|38|Loglevel warning existing dipertahankan; access log tetap aktif untuk limit IP. Fresh log files mode 0640 dan owner www-data:www-data (identitas service). Pembacaan current + .1 baru dibatasi total 8 MiB, timestamp 60 detik, symlink/nonregular diabaikan.|
|39|Backup otomatis nice +10, ionice best effort 7 bila didukung; lock, timeout, guard disk, verifikasi, retensi 7 backup lokal scheduled lengkap. Pilihan Telegram opt-in dengan config lokal. Backup manual legacy tetap ZIP kompatibel restore, workspace privat, lock dan prioritas.|
|40|Swap adaptif 512 MiB RAM <=768 MiB; 1 GiB untuk >768–2048 MiB; 512 MiB untuk >2048–<4096 MiB; >=4096 MiB tidak dibuat otomatis. Sisakan minimal 1 GiB atau 10% disk (yang lebih besar). Skip existing active swap/zram/fstab/file, ext4/XFS saja untuk auto-create. mkswap hanya pada file baru O_EXCL mode 0600. Fstab ditulis setelah swapon sukses. Tuning VM stock 1/1 dikenali melalui signature V5 lama dan dikomentari hanya pada migrasi eksplisit; nilai runtime tidak dipaksa.|
|41|Jadwal xp_sc 00:01 dan xp_all 02:00 dipertahankan, wrapper job memakai lock terpisah dan timeout; backup terjadwal stock/custom yang dikenali disatukan (pilihan pengguna lebih tinggi dari default). Custom cron dan root crontab/timer tidak ditimpa.|
|42|Worker kuota Nice=5, CPUWeight=50, IOWeight=50, IOSchedulingClass=best-effort priority 6, RestartSec=15s; tidak menambah hard cap. Fresh Xray dan unit opsional tertentu menambah jeda restart 5s; tidak mengganti unit jaringan/auth aktif VPS lama. Cron/vnstat tidak direstart berulang untuk setup.|
|43|vnStat dari APT distro bertanda tangan, tanpa compile/overwrite paket; gunakan --dbiflist dan --add untuk interface default jika perlu, satu restart hanya jika ditambahkan. Database lama tidak dimigrasi/dihapus oleh update.|
|44|chrony enable --now untuk fresh; hilangkan ntpdate pool dan chronyd -q paksa saat instalasi; tidak ubah NTP existing saat update.|

## Cara pakai

Upload isi `v5-main` ke root repo GitHub. Perintah original di README tetap sama.

VPS baru: installer `v5.sh` otomatis menggunakan profil resource baru. VPS lama: updater `update.sh` hanya memasang helper dan memperbarui unit worker kuota serta menu. Jadwal lama, termasuk reboot stock, tetap berlaku sampai migrasi berikut dilakukan secara eksplisit. Jangan jalankan fresh installer di VPS pelanggan.

1. Snapshot provider dan backup `kizaru-backup create manual`.
2. `apt-get install -y logrotate` jika belum ada; pastikan rotasi distro valid (`logrotate -d /etc/logrotate.conf`).
3. `kizaru-resource status` dan `kizaru-resource plan`. Jika custom/ownership/rule konflik, tidak otomatis ditimpa; review manual.
4. `kizaru-resource apply` saat maintenance. Backup scoped label resource-config otomatis, penulisan file atomik dan rollback file jika exception/SIGTERM. Tidak restart SSH/Xray/proxy, tidak reboot, tidak menjalankan sysctl --system. Jika proses terputus paksa/SIGKILL/power loss, gunakan backup untuk recovery manual. Jangan menjalankan bersamaan dengan perubahan sysctl stage5 atau perubahan cron administrator.
5. Opsional `kizaru-resource swap-plan` dan `kizaru-resource swap-ensure` jika perlu. Existing swap tidak diubah, gagal swapon menghapus file baru dan mempertahankan fstab. Jika swapon sukses namun penulisan fstab gagal, swap aktif dibiarkan dan persistensi perlu diselesaikan manual (tidak swapoff berisiko OOM).
6. `kizaru-resource schedule reboot 0` untuk mematikan kedua jadwal reboot stock/pilihan yang dikenal. Opsi menu 1–6 tetap; jadwal mingguan lama mempertahankan ekspresi cron lama (*/7 hari dalam bulan, bukan interval tepat 7 hari). Jadwal custom harus diubah sendiri. Jika backup sedang berjalan, reboot terjadwal melalui helper ditolak saat lock sibuk.

### Logrotate

`/etc/kizaru-resource/xray.logrotate` (standalone) dan `/etc/cron.d/kizaru_xray_log`; state `/var/lib/logrotate/kizaru-xray.status`. `kizaru-resource rotate-logs` menjalankan rotasi jika diperlukan, tanpa force. Menu Clear Logs kini memeriksa rotasi Xray dan distro, bukan menimpa semua syslog/auth/btmp. Menu Clear Cache tetap tersedia setelah konfirmasi; bukan pekerjaan rutin. Cache Linux dapat direclaim, menghapus cache dapat sementara menurunkan performa.

Jangan gunakan dua logrotate rules yang sama. Jika distro sudah menangani salah satu log Xray, helper tidak menambahkan rule duplikat; pastikan kedua log tercakup. Bila log masih dimiliki root pada VPS lama atau service menggunakan identitas khusus, `plan` dapat berhenti untuk review. Periksa identitas `systemctl show -p User xray`, `stat` file log dan hak akses; jangan memperbaiki ownership membabi buta. Nginx harus memiliki rule distro valid sebelum migrasi, syslog/journald mengikuti konfigurasi OS. Maxsize dicek tiap jam, bukan hard cap dan log bisa melebihi 32 MiB antara pemeriksaan. `copytruncate` tidak restart Xray tetapi terdapat jendela kecil kehilangan baris; membaca .1 (jika masih baru) mengurangi blind spot limit IP, tidak menjamin ketepatan jumlah perangkat aktif. Custom rotation naming dapat berbeda.

### Backup

- Default lokal pukul 23:00 untuk fresh; `kizaru-resource backup-run` membuat backup lokal sekarang. `/var/backups/kizaru/ID` root:700. Jadwal stock lama dimigrasi ke lokal; jika dahulu memakai Telegram, aktifkan mode Telegram dengan sengaja. `kizaru-backup list`, `verify ID`, `extract ID DEST` tetap berlaku. Format lokal tar.gz **berbeda** dari ZIP legacy Telegram. Restore lokal dilakukan manual sesuai tahap 1; jangan extract langsung ke sistem aktif.
- Retensi hanya label scheduled, setelah backup baru terverifikasi, simpan 7 backup lengkap terbaru. Manual/update/resource-config/rollback dan incomplete tidak dipangkas. Tidak ada hard disk cap. Backup dilewati jika free <512 MiB atau <10%; periksa disk dan hapus arsip sendiri jika perlu. Backup dapat berisi data sensitif; jangan publish. Backup live tidak menjamin konsistensi semua DB; snapshot provider lebih kuat.
- Mode Telegram opsional: simpan token dan chat ID milik sendiri dalam `/etc/bot/backupbot.conf` root:root 0600, satu baris `BOT_TOKEN=...` dan `CHAT_ID=...`; jalankan `kizaru-resource backup-mode telegram`. Mode otomatis membaca **lokal** saja dan tidak mengunduh tujuan Telegram repo. Tetap buat backup lokal dulu, kemudian ZIP legacy melalui `backer`. `kizaru-resource backup-mode local` kembali lokal. ZIP legacy layout tidak berubah; workspace privat `/var/backups/kizaru-legacy/run.*` menggantikan `/root/backup`, arsip gagal kirim tetap lokal dan perlu dikelola manual. Backup manual legacy masih memiliki mekanisme tujuan lama, periksa sebelum menggunakan. Integrasi bot/API tahap 7 belum dilakukan.
- Log status backup/reboot tetap `/root/log-backup.txt` dan `/root/log-reboot.txt`. Keberhasilan backup lokal dicatat setelah verifikasi. Bila Telegram mode gagal, status parsial dicatat, lokal tidak hilang. Log permintaan reboot bukan bukti reboot sukses.

## File yang berubah

- `v5.sh`, `update.sh`, `Modules/deploy.sh`: distribusi GitHub, helper dan backup updater, installer resource.
- Baru `Modules/resource.py`: plan/apply/status, cron/swap/backup/rotasi dan locking.
- `Fls/xray-backend.py`: hanya pembacaan log akses lintas rotasi (API dinamis, konfigurasi akun, quota math tidak diubah).
- `Fls/xray-quota.service`, `Fls/runn.service`, `Fls/socks.service`, `Fls/udp-mini-{1,2,3}.service`, `Modules/service-manager`: jeda restart/weight worker. Unit existing opsional tidak diubah live oleh update.
- `Security/backup-manager`: backup konfigurasi resource/logrotate dan scoped backup tanpa dump firewall untuk label resource-config; `Security/SHA256SUMS` diperbarui.
- `Cdy/menu.zip`: hanya `autoreboot`, `autobackup`, `clearlog`, `clearcache`, `backup`; nomor menu dan 114 entri tetap, format ZIP legacy backup tetap. Tidak mengubah branding atau menu utama.
- `Tests/test_network_stage5.py`: assertion historis stage5 dilakukan terhadap ZIP tahap5, stage6 punya tes scope baru. Baru `Tests/test_resource_stage6.py`.
- `README.md`, `TAHAP-6.md`, `HASIL-TEST-TAHAP-6.txt`.

## Validasi / keterbatasan

Tes lokal menggunakan fixture sementara dan mocks untuk root cron/swap/service; logrotate asli dipakai hanya terhadap file fixture. Tidak menjalankan installer, update, reboot, swapon, atau modifikasi cron nyata. Belum menguji resource pada VPS, Xray/HAProxy nyata, koneksi pelanggan, backup Telegram nyata, OS/kernel/provider yang berbeda, atau benchmark CPU/RAM/ping. Tidak ada persentase penghematan yang diklaim. Weight CPU/I/O bergantung dukungan kernel/systemd/cgroup; bukan jaminan performa. Pin binary tertutup, kredensial/kunci bawaan, dan integrasi bot/API masih merupakan batasan tahap sebelumnya. Gunakan VPS testing dan snapshot sebelum produksi.
