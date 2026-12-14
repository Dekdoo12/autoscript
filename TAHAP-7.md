# KIZARU STORE VPN — Tahap 7: Integrasi menu, bot dan API

Basis: autoscript-stage1-refined-stage2-stage3-refined-stage4-stage5-stage6-github.zip. Ruang lingkup poin 45, 46, 51 dan 52 saja. Build testing; bukan release produksi.

## Poin 45–46: cache dan timeout
- `Modules/info.py`: cache IP publik IPv4 300 detik dan record izin 60 detik, sesuai IP; file privat di `/run/kizaru-info`, locking, negative cache 15 detik. IP tidak boleh private/loopback; tanggal izin diproses lokal; Lifetime tetap didukung. Record izin harus unik, dengan nama dan tanggal pada field 2 dan 3 sesuai kode legacy dan IP sebagai token utuh. Gagal unduh/verifikasi tidak mengizinkan tindakan yang membutuhkan lisensi. Tidak ada reboot otomatis dari pengecekan izin. Endpoint izin asli tetap sama; format dan respons jaringan asli belum diuji.
- `Modules/net-client.sh`: wrapper shell (bukan mengganti executable sistem), default curl connect 5s/max 30s, explicit timeout pada operasi tertentu dipertahankan; wget connect/read 10s, retry 2, batas luar 180s. Cache fetch HTTPS connect 3s/max 6s. Tidak menjamin semua proses eksternal atau binary tertutup bounded. Bootstrap dan verifikasi upstream tahap 1 mempunyai jalur sendiri.
- Menu dan bot shell yang terkait memakai helper. Instalasi baru memakai IP dan record izin cache setelah bootstrap. Branding/menu 1–13 tetap, 14 PERFORMANCE MONITOR ditambahkan. Updatebot memakai sinkronisasi lokal terverifikasi.

## Poin 51: adapter dan integrasi
- `Modules/account-api.py`: JSON stdin root-only (tanpa server HTTP/TCP); legacy wrappers CLI memakai transaksi Xray `Fls/xray-backend.py` yang sama. File export legacy dibuat bersama transaksi akun; link VMess/VLESS/Trojan/SS dan template mengikuti format sebelumnya; URL/path/port pelanggan tidak diganti. Public web export mode lama 0644 dipertahankan; audit akses web yang memuat kredensial sebelum produksi. `Fls/xray-backend.py` hanya ditambah cakupan export per akun pada transaksi add (allowlist), dan mode file web; bagian API dinamis/kuota/limit/expired tetap. User bisa menggunakan action lock/delete dengan strict=true apabila memerlukan penghentian koneksi lama; default lock API hanya mencegah autentikasi baru. Penegakan kuota/expired tetap strict.
- `Modules/bot-ssh.py`: adapter SSH menggunakan akun Linux dan format DB lama, guard pelanggan dari tahap 2, trial dengan UID/fingerprint password+expiry, tidak merestart daemon. Lock adapter SSH khusus operasi bot; integrasi atomik penuh dengan seluruh script SSH lama belum dijamin. Hindari mutasi SSH paralel dari menu saat operasi bot.
- `Bot/bot.zip` dan mirror `Bot/bot/bot`: adapter pengelolaan Xray, SSH dan monitoring; tidak mengubah binary add-ip-bot. `Bot/kyt.zip`: source Python menggunakan argv + stdin, tidak interpolasi input Telegram sebagai shell; gagal tidak dilaporkan sukses; callback protokol dan tampilan trial diperbaiki, renew ditambahkan, daftar admin lama dipertahankan. Cache bytecode lama di arsip tidak disertakan agar source baru tidak tercampur dengan cache usang. Encrypted dist/binary dipertahankan dan tidak diaudit internalnya. Konfigurasi var.txt harus berupa assignment literal biasa. Admin whitelist tidak diubah.
- `Modules/bot-sync.py`: verifikasi checksum/safe archive, overlay source/plaintext helper yang diizinkan, tidak menyentuh var.txt/admin DB/token/session/venv/unit; backup dan rollback perubahan file saat restart gagal; tidak mengganti binary add-ip-bot. Konfigurasi/source custom perlu review. Tidak otomatis menghidupkan bot yang OFF. Bot lama harus disinkronkan eksplisit setelah update (`kizaru-bot-sync status`, `kizaru-bot-sync apply`). Instalasi bot baru menggunakan arsip baru. Backup bot memanggil backup lokal/Telegram sesuai setting tahap 6; restore jarak jauh dari URL chat tidak dijalankan otomatis, gunakan restore terminal VPS dari backup terverifikasi. Tombol restart manual mengoperasikan layanan inti aktif, dapat memutus koneksi.
- API SellVPN dan bot reseller eksternal adalah binary tertutup. Tidak bisa memastikan atau memodifikasi kontrak HTTP/vendor/DB internalnya. Service manager tetap menyediakan modul opsional (checksum terpercaya tetap wajib), dengan peringatan eksplisit. Adapter lokal tersedia sebagai kontrak untuk integrasi vendor. Jangan memakai provisioning binary lama bersamaan dengan backend baru sebelum integrasi diverifikasi; updater tidak mematikan modul yang sudah aktif secara diam-diam. Tidak ada port administratif baru atau autentikasi HTTP tambahan.

### Kontrak API lokal
Jalankan hanya sebagai administrator root melalui `kizaru-account-api json`, satu object JSON di stdin. `protocol`: vmess, vless, trojan, shadowsocks. `action`:
- add: user, days, quota (GiB), ip, optional secret.
- recover: user, days, quota, ip (credential dari data recovery lama).
- trial: minutes (1–1440, 1 GiB, 10 IP); job at menjadwalkan expiry, gagal menjadwalkan menyebabkan penghapusan akun trial.
- renew: user, days, optional quota dan ip bersama; mempertahankan kebijakan perpanjangan backend.
- lock/delete: user, optional strict boolean. unlock: user.
- set-limit: user, kind (ip atau quota), value.
- list/online: tanpa field tambahan; online mengukur IP yang terlihat dalam jendela log 60 detik, bukan jumlah perangkat pasti.
JSON sukses berisi ok=true dan data; gagal exit nonzero, stderr. Contoh baca saja: `printf '%s\n' '{"action":"list","protocol":"vmess"}' | kizaru-account-api json`. Jangan buka helper ini ke internet; integrasi eksternal perlu otorisasi ketat dan validasi vendor. Jalur restart tervalidasi lama tetap berlaku jika API dinamis belum diaktifkan. Tidak ada upgrade core.

## Poin 52: monitoring
Menu 14 atau `kizaru-info monitor [--json]`: CPU sample singkat, load, RAM available/used, swap, disk, uptime, socket TCP/UDP, counter jaringan kumulatif dan status service. Tanpa speedtest otomatis, request internet atau daemon baru. Data /proc adalah perspektif kernel VPS/container, bukan benchmark per-pelanggan. `bot-vps-info` memakai monitor sama.

## Perubahan file
`v5.sh`, `update.sh`, `Modules/deploy.sh`, `Modules/service-manager`, `Fls/xray-backend.py`, `Bot/kyt.sh`, `Bot/bot.zip`, `Bot/kyt.zip`, mirror `Bot/bot/bot`, `Cdy/menu.zip`, `Security/SHA256SUMS`, `Security/upstream.sha256.example`, `README.md`, `Tests/test_resource_stage6.py` (tes historis dibandingkan dengan artefak tahap 6, agar perubahan stage 7 tidak dianggap regresi; tes stage 7 memeriksa scope). Baru: `Modules/info.py`, `Modules/net-client.sh`, `Modules/account-api.py`, `Modules/account-templates.json`, `Modules/bot-ssh.py`, `Modules/bot-sync.py`, `Tests/test_integration_stage7.py`, dokumentasi dan hasil tes ini.

## Instalasi dan migrasi
Gunakan perintah GitHub yang tercantum README (Dekdoo12/autoscript main). Upload isi v5-main ke root repository; jangan reinstall VPS lama. Snapshot sebelum update. Pengaktifan API dinamis VPS lama masih mengikuti prosedur tahap 3; apply network/resource masih eksplisit sesuai tahap 5–6. Tidak ada perubahan port, template core config, kernel, nginx/haproxy, SSH daemon config atau unit quota pada tahap 7.

## Validasi dan batasan
146 tes lokal lulus (130 regresi + 16 baru), syntax Bash/Python file berubah lulus; simulasi gRPC/Xray/systemd, bukan real core. Tidak ada install/update langsung di VPS, pengujian Telegram/HTTP SellVPN, akses internet lisensi asli atau benchmark. Checksum beberapa upstream tertutup masih perlu pin. Audit dan rotasi kredensial/kunci bawaan sebelum publikasi. SHA-256 menguji integritas, bukan jaminan software bebas malware. Tahap 8 belum dikerjakan.
