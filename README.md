### KIZARU STORE VPN — V5 OPTIMIZED RC1 (TAHAP 8)

**Status: audit lokal selesai, belum stable/produksi.** Baca `TAHAP-8.md` dan `HASIL-TEST-TAHAP-8.txt` untuk temuan, batasan, dan langkah migrasi. API SellVPN refined di Google Drive ID `12JM5LGJi7vC_IV2lNK2aB1JIWrHzMPBy` tidak berubah; bot reseller eksternal tidak perlu diubah. Restore legacy langsung dan installer panel tak terverifikasi sengaja ditahan sampai prosedur aman diuji.

### INSTALL SCRIPT

Upload **isi** folder `v5-main` ke root repository `Dekdoo12/autoscript`, branch `main` (bukan file ZIP atau folder pembungkus). File `v5.sh`, `update.sh`, `Modules/`, `Cdy/` dan folder lain harus berada di root repo. Periksa dan bersihkan kunci/kredensial bawaan sebelum publish; lihat `TAHAP-4.md`.

```bash
apt update -y && apt install -y wget curl jq at screen python3 && wget -q -O v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && chmod +x v5.sh && screen -S install ./v5.sh
```

**Verifikasi upstream otomatis (build testing):** Xray v1.8.24 memakai checksum publisher `.dgst`; GeoIP/GeoSite memakai `.sha256sum` pada satu tag release; vnStat memakai paket APT bertanda tangan distro (tahap 6; pin 2.6 tetap di manifest upstream untuk referensi); ACME 3.1.6 memakai tanda tangan tag dan public key maintainer; WonderShaper memakai commit Git tetap. Tidak perlu mengisi hash manual untuk jalur inti tersebut. Akses GitHub/HTTPS, Git dan OpenSSH client dengan dukungan `ssh-keygen -Y verify` diperlukan; installer memasang tool jika belum tersedia. Binary tertutup UDP Custom serta installer NoobzVPN dan gotop tetap memerlukan pin tepercaya sebelum pemasangan. API SellVPN sekarang memakai ZIP source terverifikasi; lihat petunjuk tahap 7 refined di bawah. Lihat `TAHAP-1-REFINED.md`.

**Hanya untuk VPS baru/testing.** Installer otomatis mengunduh paket lengkap dari GitHub; tidak perlu mengekstrak ZIP manual di VPS. Installer lama menginisialisasi ulang database akun; jangan menjalankan `v5.sh` di VPS yang sudah berisi pelanggan. Branding dan endpoint repo asli tetap dipertahankan. Instalasi membutuhkan akses internet dan dependensi upstream.

Profil default: SSH + Xray (VMess, VLESS, Trojan). OpenVPN, NoobzVPN, SlowDNS, UDP Custom, UDP Mini, Shadowsocks, bot panel Telegram, dan API SellVPN tidak diaktifkan otomatis. Pilih menu utama **13 — OPTIONAL SERVICE MANAGER** atau ketik `service-manager`. Untuk melihat status: `service-manager list`.

### PERINTAH UPDATE

```bash
wget -q -O update.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/update.sh && chmod +x update.sh && ./update.sh
```

Updater otomatis mengambil paket terbaru dari GitHub, termasuk migrasi pertama dari versi lama. Pada tahap 4, menu 8 juga menjalankan updater yang mengambil paket terbaru. Backup/snapshot dan uji di VPS testing terlebih dahulu. Update tidak mematikan modul lama secara otomatis. Pemanggilan langsung dari checkout repository lengkap tetap mendukung pengujian lokal tanpa mengambil arsip baru.

Update VPS lama tidak memerlukan pin upstream baru. Updater memeriksa manifest, membuat backup file yang diubah, dan melakukan rollback file updater jika terjadi kegagalan. Pastikan Python 3 tersedia. Gunakan `kizaru-backup create manual`, `kizaru-backup list`, dan `kizaru-backup verify ID_BACKUP` setelah update.

Baca `TAHAP-1-REFINED.md` (menggantikan prosedur pin lama), `TAHAP-1.md` dan `TAHAP-4.md` sebelum instalasi atau migrasi. Paket ini merupakan build pengujian, bukan rilis produksi terverifikasi.

### STABILITAS SSH — TAHAP 2

Setelah instalasi baru atau update profil root standar, login SSH root tidak membuka menu otomatis. Ketik `menu` untuk membuka menu seperti biasa. Profil root kustom tidak diubah. Jadwal auto-kill lama dipertahankan; cek nilai limit di menu AutoKill (jadwal 1 menit lama tanpa argumen masih memakai default 1).

- `tendang [maksimum]` menindak sesi SSH berlebih menurut batas yang lebih kecil dari limit global dan limit akun; `limitssh-ip` memakai limit akun. Keduanya tidak merestart SSH, Dropbear atau WS dan tidak mengunci password. Sesi dengan bukti autentikasi tidak lengkap tidak ditindak.
- `kizaru-ssh-sessions list` dan `kizaru-ssh-sessions counts` bersifat read-only. `cek-ssh`, `ceklim`, dan bagian SSH `cek-multilogin` memakai snapshot sesi yang sama. OpenVPN tetap ditampilkan terpisah oleh `cek-ssh`/`cek-multilogin`, tanpa ditindak oleh auto-kill SSH.
- Fix WS/ePro menggunakan binary repository yang sudah diverifikasi dari cache lokal, menyimpan konfigurasi custom, dan mencoba rollback jika repair gagal. Perbaikan eksplisit WS dapat memutus tunnel; tidak dijalankan otomatis pada update.
- Penghentian sesi menggunakan pidfd (Python >=3.9 dan kernel Linux yang mendukung), tanpa fallback kill PID mentah. Instalasi baru mempertahankan port/password/key login lama dan mengaktifkan perlindungan Fail2ban untuk port SSH langsung; update VPS lama tidak mengganti sshd_config atau jail yang sedang dipakai.

Lihat `TAHAP-2.md` untuk batasan, perubahan perilaku limit, uji VPS dan recovery. Catatan historis tahap 2; lihat TAHAP-7-REFINED.md dan TAHAP-8.md untuk status terbaru. Tetap build testing.

### BACKEND XRAY — TAHAP 3 (BUILD TESTING)

- Satu `xray-quota.service`, interval 60 detik + waktu proses. Batch statsquery tanpa reset counter. File kuota lama dipertahankan.
- Renew tanpa restart; API user dinamis tersedia (lihat bagian penyempurnaan tahap 3). Expired diproses sekaligus dengan penegakan strict. Xray v1.8.24 tetap dipakai.
- Backend dan updater memakai lock yang sama. Limit IP opsional membaca tail log aktif dan rotasi terbaru dalam batas total 8 MiB per siklus, bukan jumlah koneksi simultan. Kuota ambigu karena email sama lintas protokol dilewati.
- `kizaru-xray settings-status`, `kizaru-xray list`, `journalctl -u xray-quota -n 50 --no-pager` untuk pemeriksaan.
- Jangan menggunakan provisioning akun dari bot/API lama secara bersamaan atau restore/fix konfigurasi ketika worker aktif: jalur eksternal lama belum memakai backend bersama. Integrasi penuh adalah tahap 7.
- Baca `TAHAP-3.md` sebelum update. Uji VPS dengan snapshot; build ini belum diverifikasi pada Xray nyata.

### FITUR TAMBAHAN
- Swap adaptif berdasarkan RAM dan disk (tanpa menimpa swap lama)
- Pemasangan yang dinamis
- Tuning profile pada server
- Xray Core
- Penambahan fail2ban
- Auto block sebagian ads indo by default
- Logrotate dengan retensi, tanpa pengosongan log setiap menit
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

### PENYEMPURNAAN TAHAP 3 — API DINAMIS XRAY

Lihat `TAHAP-3-REFINED.md` sebagai rujukan terbaru, menggantikan keterangan restart pada `TAHAP-3.md`. Core tetap 1.8.24. Install baru menyiapkan HandlerService dan StatsService pada Unix socket privat; VPS lama tetap memakai config lama setelah update sampai `apt-get install -y python3-grpcio` dan `kizaru-xray dynamic-enable` dijalankan saat maintenance (satu restart). `kizaru-xray dynamic-status` melihat status konfigurasi, `kizaru-xray dynamic-check` memeriksa StatsService. API tambah/hapus/lock/unlock standar tidak membutuhkan restart pada jalur sukses, tetapi hapus/lock dinamis hanya mencegah autentikasi baru dan tidak menjamin sesi lama langsung terputus. Gunakan `--strict` untuk hapus/lock dengan restart. Penegakan kuota/IP dan expired tetap strict. `kizaru-xray dynamic-disable` kembali ke jalur restart tanpa membuka TCP API lama. API SellVPN source telah diadaptasi pada tahap 7 refined. Hindari provisioning melalui binary lama sebelum migrasi. Build testing, belum diuji dengan core nyata/VPS.


### OPTIMASI JARINGAN — TAHAP 5 (BUILD TESTING)

Instalasi baru menggunakan BBR standar dan fq jika kernel mendukung, syncookies aktif jika didukung serta tidak ada override admin, dan buffer/timeout Nginx yang lebih wajar. Tidak mematikan IPv6 atau memaksa ukuran buffer TCP/UDP, budget jaringan, maupun conntrack. Port dan jalur WS/gRPC serta API Xray tidak berubah.

Update tidak langsung mengubah jaringan VPS lama. Setelah snapshot, uji dari console provider dan jalankan satu per satu saat maintenance:

```bash
kizaru-network status
kizaru-network plan
kizaru-firewall status
kizaru-network apply-proxy
kizaru-network apply-kernel
```

`apply-proxy` hanya mengganti nilai legacy yang dikenal; validasi `nginx -t` dan `haproxy -c` sebelum reload service yang sebelumnya aktif, rollback jika gagal. `apply-kernel` mengomentari nilai agresif yang dikenal di `/etc/sysctl.conf`, mempertahankan konfigurasi custom dan routing/IPv6/forwarding VPS lama; runtime tuning yang dihapus kembali ke default kernel/distro setelah reboot maintenance yang terencana. Tidak ada reboot tambahan otomatis. `plan` tidak memuat modul kernel sehingga ketersediaan BBR dapat berbeda saat apply.

UFW/firewalld/nftables yang aktif tidak dihapus atau ditimpa. Tidak ada perubahan otomatis pada kebijakan INPUT/FORWARD existing; `kizaru-firewall status` menampilkan listener, rules dan duplikasi persis FORWARD untuk review. Pemasangan filter bawaan menjadi idempoten; penghapusan duplikasi dan allowlist port VPS lama memerlukan review manual. SlowDNS dengan firewall manager aktif membutuhkan pengaturan manual; UDP Xray tidak dimatikan. Baca `TAHAP-5.md` untuk detail, batasan, dan pemulihan.


### RESOURCE VPS — TAHAP 6 (BUILD TESTING)

Instalasi baru tidak memasang reboot harian atau cron truncate log. Reboot akhir instalasi bersifat opsional (y/N). Jadwal expired 00:01/02:00 tetap; cron backup 23:00 lokal, nice +10 dan I/O best effort rendah. Menu autoreboot/autobackup tetap menyediakan nomor lama; jadwal custom dipertahankan. Jangan mengaktifkan reboot rutin jika tidak diperlukan.

**VPS lama:** updater hanya memasang helper dan memperbarui unit worker kuota; jadwal aktif, fstab, konfigurasi jaringan, dan database akun tidak diubah otomatis. Setelah snapshot, lakukan pada maintenance:

```bash
apt-get install -y logrotate
kizaru-resource status
kizaru-resource plan
kizaru-resource apply
kizaru-resource swap-plan
```

`apply` memigrasikan cron bawaan yang dikenali dan konfigurasi rotasi; backup konfigurasi sebelum perubahan dan rollback file bila transaksi gagal. Cron custom/root crontab/timer tidak ditimpa; auto-reboot pilihan pengguna tetap sampai dinonaktifkan. Untuk OFF gunakan menu autoreboot nomor 7 atau `kizaru-resource schedule reboot 0`. Jika ingin menyiapkan swap baru sesudah review, gunakan `kizaru-resource swap-ensure`; tidak melakukan swapoff/mkswap pada swap yang telah ada. Penghapusan tuning VM legacy dari file sysctl tidak mengubah runtime sampai reboot maintenance; drop-in admin tidak diubah.

Xray access/error log: logrotate terpisah diperiksa tiap jam pada menit 17, daily atau maxsize 32 MiB (bukan hard cap), 7 generasi, delaycompress, copytruncate tanpa restart Xray. Nginx/syslog memakai rotasi distro. Jika Xray telah memiliki rule logrotate admin, rule baru tidak ditambahkan. Bila plan gagal karena logrotate custom/ownership, periksa `logrotate -d /etc/logrotate.conf`, `stat /var/log/xray/{access,error}.log` dan `systemctl show -p User xray`; jangan menimpa config atau permission sembarangan. Jendela kecil copytruncate dapat kehilangan baris; limit IP tetap estimasi dari log.

Backup otomatis lokal tersimpan di `/var/backups/kizaru/`, label `scheduled`, tujuh backup terjadwal lengkap terbaru setelah backup baru lolos verifikasi. Backup manual/update/rollback tidak dihapus otomatis. `kizaru-resource backup-run` memulai backup lokal; `kizaru-backup list`/`verify`/`extract` tetap tersedia. Disk guard bukan batas ukuran; jika disk terlalu penuh backup dilewati. ZIP legacy manual tetap kompatibel dengan `restore`, workspace baru `/var/backups/kizaru-legacy/` mode 700. Pengiriman Telegram otomatis **tidak aktif secara default**; untuk opt-in gunakan konfigurasi milik sendiri di `/etc/bot/backupbot.conf` root:root 0600 berisi `BOT_TOKEN=...` dan `CHAT_ID=...` (jangan publish kredensial), lalu `kizaru-resource backup-mode telegram`. Mode ini juga membuat backup lokal dan menggunakan legacy ZIP untuk Telegram. Kembali lokal: `kizaru-resource backup-mode local`. Backup manual legacy tetap memiliki mekanisme sumber bot lama; audit sebelum menggunakannya. Riwayat auto-backup bukan jaminan snapshot konsisten ketika akun sedang berubah; lakukan snapshot provider.

vnStat dan chrony tetap aktif pada instalasi baru. Tidak ada kompilasi vnStat dari source atau sinkronisasi waktu paksa saat layanan chrony sudah berjalan; updater lama tidak mengubah database vnStat atau pengaturan waktu. Worker kuota tetap 60 detik, diberi bobot CPU/I/O rendah dan jeda restart 15 detik (tanpa hard CPU/RAM cap). Lihat `TAHAP-6.md` dan `HASIL-TEST-TAHAP-6.txt`. Tahap 7 dan audit lokal tahap 8 telah diimplementasikan.

## Tahap 7 — integrasi menu, bot dan API lokal (build testing)

Menu utama mempertahankan pilihan 1–13 dan menambah 14 PERFORMANCE MONITOR. `kizaru-info monitor` atau `kizaru-info monitor --json` membaca resource lokal saat diminta; tidak ada daemon/timer baru. IP publik cache 300 detik, izin script 60 detik, retry setelah gagal 15 detik, cache privat di `/run/kizaru-info`. Kegagalan server izin tidak mengaktifkan izin; operasi yang membutuhkan izin ditolak. Timeout curl/wget diterapkan pada jalur menu/bot yang dimigrasikan dan installer setelah bootstrap. Jalur verifikasi upstream tahap 1 tetap tersedia.

Setelah update dari GitHub, bot Kyt plaintext yang sudah terpasang memerlukan migrasi eksplisit:

```bash
kizaru-bot-sync status
kizaru-bot-sync apply
```

Lakukan snapshot sebelum migrasi; service `kyt` yang aktif dihentikan sementara, source lama dibackup ke `/var/backups/kizaru-bot/`, token, var.txt, admin DB, session, venv dan unit tidak ditimpa. Bot lama dengan source custom perlu review. Bot yang belum terpasang tetap opsional via `service-manager enable telegram`. Backup Telegram mengikuti pengaturan `kizaru-resource` (default lokal); restore dari link chat tidak dijalankan, gunakan menu restore VPS dan backup terverifikasi.

Adapter lokal root-only, tanpa listener HTTP/TCP baru:

```bash
printf '%s\n' '{"action":"list","protocol":"vmess"}' | kizaru-account-api json
```

Adapter dan helper bot Xray menggunakan lock/transaksi/kuota/Dynamic API tahap 3; kebijakan strict untuk expired, kuota dan limit IP tetap. API SellVPN source baru telah terintegrasi melalui penyempurnaan tahap 7 (lihat di bawah); binary legacy tetap tidak terverifikasi dan tidak boleh digunakan bersamaan dengan backend baru. Bot reseller terpisah tidak diubah. Instalasi/aktivasi modul tetap opsional dan checksum upstream terpercaya tetap wajib. Lihat `TAHAP-7.md` untuk skema dan batasan. Perintah install/update GitHub tetap sama. Tidak ada pengujian langsung VPS atau Telegram.


## Tahap 7 refined — API SellVPN dari Google Drive (build testing)

Pasangan wajib: `api-serversellvpn-refined.zip` dan autoscript tahap 7 refined. Upload **ZIP API persis seperti diberikan**, tanpa ekstrak/repack, ke Google Drive; pertahankan file ID lama jika memungkinkan (kelola versi file). Jika ID baru, ubah hanya baris ID di `Security/sellvpn-drive.conf` pada repository autoscript, jalankan `bash Security/make-manifest.sh` dari salinan repo, lalu publish. ZIP API tidak disalin ke repo GitHub atau diunggah manual ke VPS. Pin `apisellvpn-zip` sudah dimasukkan ke `Security/upstream.sha256`; URL lama yang masih mengembalikan binary ELF akan ditolak. Tidak perlu mengubah bot reseller. Gunakan AUTH_KEY yang sama, bukan membuat key baru.

VPS baru: setelah install autoscript dan konfigurasi domain, jalankan `service-manager enable api`. VPS lama: snapshot, jeda transaksi bot, jalankan update GitHub, cek `kizaru-xray dynamic-status` dan lakukan migrasi API dinamis sekali bila belum aktif sesuai instruksi tahap 3 refined, kemudian `service-manager update api`. Modul API tetap opsional; hanya service `apisellvpn` berhenti sementara selama update/migrasi. Jika AUTH_KEY lama tidak dapat dideteksi, installer meminta key yang sama melalui terminal tanpa echo. Unit drop-in custom ditolak agar tidak tertimpa. Node.js >=16 diperlukan. Port HTTP 5888 dan parameter/format respons API lama dipertahankan. Batasi akses port 5888 ke IP VPS bot pada firewall milik admin/provider; tidak mengubah firewall otomatis dan tidak memaksa HTTPS agar bot lama tetap kompatibel.

`service-manager backups api` menampilkan backup API; `service-manager rollback api ID_BACKUP` memulihkan versi API dan unit yang dicadangkan (tidak menimpa database pelanggan). Rollback binary lama kembali memakai metode lama; jangan resume provisioning sampai kompatibilitas dan kondisi akun diperiksa. Health check startup menggunakan AUTH_KEY via header loopback. `systemctl status apisellvpn --no-pager` untuk cek service.

Lihat `TAHAP-7-REFINED.md` dan `HASIL-TEST-TAHAP-7-REFINED.txt`. Belum ada pengujian Google Drive live, core Xray nyata, VPS produksi atau pembayaran. Lihat TAHAP-8.md untuk audit lokal tahap 8.
