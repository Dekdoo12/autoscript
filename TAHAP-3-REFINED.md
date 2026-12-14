# TAHAP 3 REFINED — HandlerService API dinamis Xray

Build testing, berdasarkan `autoscript-stage1-refined-stage2-stage3-stage4-github.zip`. Ruang lingkup: poin 12, 13, 15 dan kompatibilitas Xray Core. Tidak ada upgrade core: versi tetap 1.8.24. Branding, repository `Dekdoo12/autoscript`, branch `main`, menu pelanggan, protokol, port layanan pelanggan, format marker akun/UUID/password, worker kuota 60 detik, tahap 1/2/4 dan perintah GitHub dipertahankan. Tahap 5–8 tidak dikerjakan.

## 1. Apa yang berubah

Xray 1.8.24 memiliki RPC `HandlerService.AlterInbound` dengan `AddUserOperation` dan `RemoveUserOperation`, walaupun CLI bawaan belum memiliki `adu`/`rmu`. Backend mengirim protobuf sesuai skema 1.8.24 melalui Python gRPC (`python3-grpcio` dari APT), tanpa menjalankan daemon baru. Inbound WS/gRPC standar masing-masing diberi tag deterministik `kizaru-<protokol>-<transport>`; VMess, VLESS, Trojan, Shadowsocks AES-128-GCM didukung. Konfigurasi JSON dengan marker lama tidak di-serialize ulang; data pelanggan dan port 10001–10008 serta path/transport tidak diubah.

API administratif tidak diekspos pada TCP 127.0.0.1:10000 setelah aktivasi, karena pelanggan SSH dapat menggunakan forwarding ke localhost. `HandlerService` dan `StatsService` dipindah ke Unix socket `/run/kizaru-xray-api/api.sock`, mode 0600, directory 0700, dikelola systemd (owner user service Xray, default www-data; root tetap dapat mengakses). Tidak ada port baru yang dibuka. Rule API privat diprioritaskan sebelum block private IP; urutan relatif rule pelanggan tidak berubah. Backend quota menyesuaikan alamat query berdasarkan konfigurasi. Jangan memberi akses akun pelanggan ke user service Xray atau socket. Software eksternal yang memakai endpoint TCP stats lama harus diadaptasi; bot/API tertutup belum diuji, integrasi tahap 7 belum dilakukan.

| Operasi | Setelah API aktif, profil standar |
|---|---|
| Tambah akun baru | API dua inbound, konfigurasi/DB permanen, tanpa restart pada keberhasilan |
| Hapus/lock manual | API dua inbound, tanpa restart pada keberhasilan; sesi yang sudah authenticated dapat tetap berjalan |
| Unlock akun yang sama | API dua inbound, tanpa restart pada keberhasilan; counter dipertahankan |
| Renew/ubah limit | Tetap tanpa restart dari tahap 3 |
| Kuota/IP violation, auto expired/trial | Restart tervalidasi dan dibatch untuk memastikan sesi benar-benar ditutup |
| Username baru yang memakai ulang counter/tombstone pada generasi core yang sama | Restart tervalidasi untuk menghindari atribusi trafik salah |
| Profil custom/tidak kompatibel atau API mode OFF | Jalur restart tahap 3, pesan fallback |
| RPC gagal setelah transaksi dimulai | Restore file dan restart core menggunakan config lama; operasi dinyatakan gagal, bukan sukses |

Tidak ada jaminan seluruh sesi lama berhenti hanya dengan RemoveUser. Untuk penutupan segera gunakan `--strict` (restart seluruh core, memutus koneksi pelanggan lain). Auto-lock kuota/IP dan auto expired tetap menggunakan strict. Akun yang telah di-lock melalui API dan kemudian expired pada generation yang sama juga diproses strict. Jangan menggunakan API dinamis untuk menghindari penegakan kuota. Counter yang belum dicatat saat crash/restart masih dapat hilang, sama seperti tahap sebelumnya.

## 2. Instalasi / update melalui GitHub

Upload **isi** `v5-main/` ke root `Dekdoo12/autoscript`, branch `main`, setelah audit/rotasi kredensial dan kunci bawaan. Tidak perlu unggah ZIP manual ke VPS. Gunakan VPS testing/snapshot.

Install VPS baru (jangan jalankan pada server berisi akun):

```bash
apt update -y && apt install -y wget curl jq at screen python3 && wget -q -O v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && chmod +x v5.sh && screen -S install ./v5.sh
```

Installer memasang `python3-grpcio` dari APT, menyiapkan config/tag/socket sebelum core dimulai, dan memeriksa StatsService privat setelah service start. Jika dependency/endpoint gagal, instalasi berhenti; tidak ada fallback ke HandlerService TCP terbuka. Jalur baru belum diuji langsung di VPS.

Update VPS lama:

```bash
wget -q -O update.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/update.sh && chmod +x update.sh && ./update.sh
```

Updater tetap tanpa restart core dan tidak mengganti config akun. API dinamis belum otomatis aktif pada VPS lama. Untuk aktivasi pertama, lakukan snapshot dan maintenance window, kemudian sebagai root:

```bash
apt-get update && apt-get install -y python3-grpcio
kizaru-xray dynamic-enable
kizaru-xray dynamic-status
kizaru-xray dynamic-check
```

Aktivasi menolak core selain 1.8.24, unit/format/tag custom yang tidak didukung, atau routing API tidak aman. Config kandidat divalidasi, kuota aktif di-checkpoint menggunakan endpoint lama, dan file config/settings/drop-in dicadangkan dalam jurnal transaksi. Ada **satu restart terencana** agar konfigurasi tag/socket masuk runtime. Jika stats endpoint lama gagal sebelum migrasi, migrasi dibatalkan tanpa menimpa file akun; jangan menghapus state kuota. Jika StatsService privat gagal setelah restart, rollback file dan restart konfigurasi lama. `dynamic-check` membuktikan respons StatsService, bukan konektivitas pelanggan atau sukses seluruh RPC HandlerService. Pengujian akun langsung tetap diperlukan.

Perintah tambahan (contoh username `alice`, sesuaikan dengan akun nyata):

```bash
kizaru-xray dynamic-status
kizaru-xray dynamic-check
kizaru-xray dynamic-disable
# Strict revoke hanya bila memang ingin putus semua sesi Xray sementara:
kizaru-xray lock vmess alice --strict
kizaru-xray delete vmess alice --strict
```

`dynamic-disable` hanya menonaktifkan jalur RPC untuk perubahan akun; tidak mengembalikan endpoint TCP yang tidak aman. Worker tetap memakai Unix socket. `dynamic-enable` kembali melakukan restart terencana ketika mode sebelumnya OFF. `prepare-config` adalah helper installer/repair offline; jangan menjalankan pada config live tanpa prosedur maintenance.

## 3. Konsistensi transaksi

`flock` lama tetap digunakan. Kandidat diperiksa oleh Xray `run -test`, perubahan dibandingkan untuk memastikan hanya client yang berubah, case-insensitive duplicate email/credential dan parameter custom tidak diproses oleh API. Sebelum RPC, state/disk lama dijurnal, kuota di-checkpoint, perubahan config & DB disimpan atomik, invocation ID core diperiksa sebelum dan setelah RPC. Timeout/partial failure mengembalikan file lama dan restart core lama untuk memulihkan kedua inbound sekaligus. Jika rollback gagal atau proses terhenti, jurnal `txn-*` tetap di `/var/backups/kizaru-xray/` dan backend memblokir transaksi selanjutnya. Jangan hapus jurnal tanpa memeriksa config, DB dan runtime. Tidak ada jaminan transaksi atomik lintas proses pada SIGKILL/power loss; snapshot VPS tetap diperlukan. Software lain yang tidak memakai lock (bot/API lama) dapat mengganggu konsistensi; jangan melakukan provisioning bersamaan sebelum integrasi tahap 7.

Tombstone per email/generation disimpan pada state kuota lama (`__revoked__`) untuk melindungi akun baru dari statistik/sesi terdahulu; unlock identitas sama menggunakan baseline lama. Jika RPC/rollback restart core, traffic kecil yang terjadi setelah checkpoint mungkin tidak tertangkap. Limit IP dan interval worker tidak diubah.

## 4. File yang diubah

- `Fls/xray-backend.py`: skema protobuf, RPC, tag, socket, migration, fallback, strict revoke, transaksi dan counter guard.
- `Fls/limit.sh`: flag API untuk instalasi baru; migrasi/setting lama tetap.
- `v5.sh`: APT grpcio, persiapan socket/tag, unit runtime directory, post-start stats check.
- `update.sh`: informasi aktivasi manual, tetap distribusi GitHub dan tidak restart core.
- `Modules/config.py`: toggle SS mempertahankan tag jika profil sudah dimigrasi; template original tetap.
- `Cdy/menu.zip`: hanya isi `menu/fixxray.sh` disesuaikan dengan runtime socket/lock/checkpoint. Tidak mengubah tampilan menu. Fitur repair lama masih memiliki jalur unduh binary eksternal yang belum diverifikasi pada seluruh skenario; ini keterbatasan bawaan, bukan jalur aktivasi API.
- `Tests/test_ssh_stage2.py`: pengecualian perbandingan byte `Modules/config.py` yang sah berubah di tahap ini; test toggle lama dan baru tetap mencakup fungsi modul. Tes lama lainnya dipertahankan.
- `Tests/test_xray_dynamic.py` (baru): migrasi tag/endpoint, wire protobuf empat protokol, operasi WS/gRPC, Unix gRPC mock, izin socket, rollback partial failure, reuse username, strict quota/expiry, SS toggle, repair.
- `Security/SHA256SUMS`: manifest diperbarui.
- `README.md`, `TAHAP-3-REFINED.md`, `HASIL-TEST-TAHAP-3-REFINED.txt`: dokumentasi.

## 5. Referensi skema resmi versi yang dipertahankan

- https://github.com/XTLS/Xray-core/blob/v1.8.24/app/proxyman/command/command.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/app/proxyman/command/command.go
- https://github.com/XTLS/Xray-core/blob/v1.8.24/common/protocol/user.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/common/serial/typed_message.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/common/protocol/headers.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/proxy/vmess/account.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/proxy/vless/account.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/proxy/trojan/config.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/proxy/shadowsocks/config.proto
- https://github.com/XTLS/Xray-core/blob/v1.8.24/proxy/shadowsocks/server.go
- https://github.com/XTLS/Xray-core/blob/v1.8.24/infra/conf/xray.go
- https://github.com/XTLS/Xray-core/blob/v1.8.24/transport/internet/system_listener.go
- https://github.com/XTLS/Xray-core/blob/v1.8.24/main/commands/all/api/shared.go

## 6. Batasan dan pengujian

Test lokal memakai config fixture, mock Xray/systemd dan gRPC sungguhan terhadap server mock Unix (bukan Xray). DNS/network container tidak mengizinkan mengunduh binary Xray rilis asli, dan tidak ada VPS/systemd produksi. Core version tetap versi asli, bukan klaim versi terbaru atau bebas kerentanan. Uji wajib: install Debian/Ubuntu yang didukung, migrasi snapshot, login empat protokol WS/gRPC, tambah/hapus/lock/unlock, koneksi lain tetap aktif, strict revoke, quota, reboot socket, rollback, SS toggle, Fix Xray, kompatibilitas tool eksternal. Jangan deploy massal sebelum lulus. Pin binary pihak ketiga dan audit kredensial lama masih diperlukan.
