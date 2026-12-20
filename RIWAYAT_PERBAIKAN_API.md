# Riwayat perbaikan & roadmap — 20 Desember 2026

Versi kumulatif: API ServerSellVPN V1.5 + Bot VPN V5.2.3 + autoscript-main V1.8 (berdasarkan source autoscript-main(1) yang diaudit). Bot V4 tidak diubah.

## Tahap 1 — selesai implementasi (API V1.1, dipertahankan di V1.2)
- [x] Create SSH, VMess, VLESS, Trojan melalui helper autoscript.
- [x] Renew: expiry, database, sisa hari SSH dipertahankan; lock tidak otomatis dibuka.
- [x] Delete/Trial: helper yang sama, scheduler trial autoscript 30 menit.
- [x] Checkuser aktif/terkunci; data ambigu bukan dianggap hilang.
- [x] Password SSH API via stdin child; endpoint lama dipertahankan.
- [x] Status transaksi tidak pasti dibedakan dari penolakan preflight.
- [x] Tes simulasi tahap 1 sebelumnya 18/18.

## Tahap 2 — selesai implementasi (API V1.2 + Bot V5.2.1)
- [x] Lock/unlock SSH: ssh-monitor account, origin Bot panel.
- [x] Lock/unlock VMess/VLESS/Trojan: xray-account, origin Bot panel.
- [x] Tidak ada sed/passwd/restart langsung pada reseller_ctl.py.
- [x] Manual lock membatalkan jadwal auto unlock lama, termasuk saat akun sudah locked; memakai return-code 3 helper secara benar.
- [x] Manual unlock mengikuti expiry/kuota dan cooldown bawaan autoscript.
- [x] Notifikasi perubahan nyata memakai antrean notifikasi autoscript; konfigurasi bot/channel tetap.
- [x] Checkuser menambah status locked, expired, alasan lock, jadwal auto unlock yang valid; tidak mengirim hash/identitas/timer generation.
- [x] Bot membaca status VPS per halaman (8 akun, maksimal 2 request sejajar), bukan filter locked SQLite lama. Tidak ada daemon polling baru.
- [x] Tombol lock/unlock tetap sama; daftar menampilkan semua akun yang dimiliki agar auto-lock dari VPS tidak hilang. Status unknown berbeda dari aktif.
- [x] Bot memverifikasi endpoint status V1.2 sebelum lock/unlock, serta hasil operasi sebelum mencatat sukses. Mekanisme REVIEW/ownership/saldo tetap.
- [x] Tambah IP reseller ikut dipindahkan ke guard dan primitive transaksi autoscript agar tidak memakai jalur edit yang bentrok. Cap lama, format before/after, status lock, expiry dan kuota tetap; unlimited atau metadata tidak konsisten ditolak.
- [x] Tes kumulatif API 32/32 (23 Python, 9 Node); bot 47/47 (40 lama + 7 baru); tes helper asli offline SSH 11/11, Xray 8/8.

## Tahap 3 — selesai implementasi, uji live belum dilakukan (API V1.3 + autoscript V1.6)
- [x] Trial SSH baru: limit IP 1 (API, menu CLI dan bot internal autoscript), jadwal waktu tersimpan dengan UID dan expiry; trial API 30 menit. Trial lama marker 99 tetap dikenali; tidak dimigrasi otomatis.
- [x] Scheduler trial tetap memeriksa identitas/due dan menghapus melalui helper yang sama; nama mirip trial saja tidak cukup. Data jadwal/counter lama menghalangi pembuatan ulang akun yang berpotensi bentrok.
- [x] Add IP menolak trial berjalan, expired, unlimited IP dan database limit/credential/expiry/kuota yang tidak cocok. Status lock tidak diubah.
- [x] Checkuser menambahkan field limits_version, ip_limit (angka/null), ip_unlimited, quota_bytes dan used_bytes (string desimal/null), quota_unlimited, quota_exhausted. Nol eksplisit berbeda dari data hilang/rusak. API tetap kompatibel dengan field lama.
- [x] Xray unlock manual/otomatis tidak melewati alokasi kuota hilang/rusak; kuota 0 eksplisit unlimited. Worker mencatat alokasi invalid tanpa auto lock karena data tidak pasti.
- [x] Penggunaan kuota tidak di-reset oleh audit/sync/add IP. Renew tetap mengikuti kebijakan bawaan: pemakaian normal dipertahankan, kuota lock habis dipulihkan melalui renew eksplisit, lock tidak otomatis dibuka.
- [x] sync-limit-ip.sh: default audit; --apply hanya menyelaraskan metadata akun valid dengan file limit/kuota yang dipakai daemon. Berbagi guard helper, penulisan atomik, tanpa restart Xray atau perubahan usage.
- [x] backfill-ssh-db.sh: default audit; --apply hanya mengimpor record SSH legacy unik dengan identitas sistem pelanggan non-admin, expiry aktif cocok, password hash cocok, limit valid; tidak mengubah password/akun.
- [x] Data expired dan orphan terdeteksi dan dilaporkan; penghapusan akun sah/expired/trial tetap memakai lifecycle autoscript. Tidak menghapus file orphan yang identitasnya tidak pasti.
- [x] Bot VPN V5.2.1 dan V4 tidak diubah; API V1.3 kompatibel dengan bot V5.2.1. Instalasi optional API/Google Drive tetap untuk tahap 7.
- [x] Tes lokal kumulatif: 32 Python + 9 Node API, 240 Python autoscript (termasuk regresi trial baru, timer, kuota, update, lifecycle). Bot tetap hasil tes tahap 2.
 
## Tahap 4 — selesai implementasi, benchmark VPS belum (API V1.4 + autoscript V1.7)
- [x] Tiga service kuota VMess/VLESS/Trojan tetap terpisah dan mengikuti status masing-masing, tetapi berbagi satu siklus kuota dengan flock nonblocking dan jarak minimum 4 detik antar-start; loop service tetap sleep 5 detik.
- [x] Statistik downlink Xray menggunakan batch statsquery tanpa reset dan validasi nama/nilai serta generasi proses. Counter hilang/invalid tidak ditafsirkan 0, usage lama dipertahankan. Aturan kuota 0 dan expired/lock dari tahap 3 tetap.
- [x] Jika format/command batch tidak tersedia, fallback stats per akun dengan batas 15 detik pemeriksaan per putaran, timeout query maksimal 2 detik dan cursor bergilir agar tidak selalu mengulang akun awal. Perubahan konfigurasi memicu pembacaan ulang; akses disk dan subprocess masih dapat memperpanjang durasi.
- [x] Akun over-kuota beberapa protokol diproses dalam satu commit/restart. Sebelum restart yang diperlukan, statistik batch dicoba dalam anggaran waktu bounded; fallback tetap tersedia. Tidak memakai reset counter.
- [x] Trial Xray yang jatuh tempo bersamaan diproses dalam satu commit; identitas, hash, expiry, due record diperiksa ulang di bawah lock. Trial baru/renewed tidak ikut terhapus. Xray restart hanya jika config berubah.
- [x] Worker IP bersama tidak membaca access.log jika tidak ada akun unik dengan limit positif; report manual tetap menampilkan akun unlimited/unknown. Confirmasi overlap dan sumber proxy tetap dipakai.
- [x] SSH scan memakai snapshot registry dan UID counts sekali untuk penyaringan kandidat; pemeriksaan aktual sebelum perubahan status/signal tetap segar. Cache autentikasi dan batas scan lama tetap.
- [x] API membatasi helper berjalan per instance: maksimal dua cek status, satu operasi tulis SSH dan satu operasi tulis Xray. BUSY merupakan penolakan sebelum eksekusi, tidak antre atau menulis data. Request lain tetap memakai kontrak JSON lama; transaksi yang statusnya tidak pasti tetap unknown.
- [x] Peringatan statistik kuota diagregasi, dibatasi normalnya satu per menit agar tidak membanjiri log.
- [x] Uji fixture 294 akun: 1 batch query, 0 query per-akun, 294 sampel; 3 akun over-quota lintas protokol = 1 restart; 3 trial jatuh tempo lintas protokol = 1 restart. Tes kumulatif 250 Python autoscript + 32 Python API + 11 Node API, seluruhnya lulus.
- [x] Bot V5.2.1 tetap, tidak ada perubahan setting Health Monitor/Recovery, Telegram, jadwal reboot, backup, fitur opsional maupun link install/update.

## Tahap berikutnya (belum dikerjakan penuh)
| Tahap | Target | Status |
|---|---|---|
| 3 | Limit IP, kuota, expired, trial, audit/sync/backfill | Implementasi selesai; uji live belum |
| 4 | Optimasi performa: restart Xray, batch, beban CPU, maintenance | Implementasi selesai; pengukuran live belum |
| 5 | Idempotency API lintas instance pada VPS sama, transaction ID, rekonsiliasi timeout, POST bearer + TLS opsional | Implementasi selesai; uji live belum |
| 6 | Audit startup bot, AutoGoPay/QRIS, dependency, monitoring dan performa | Implementasi selesai; uji live/dependency belum |
| 7 | Integrasi source installer/update Optional API melalui GitHub autoscript; installer Google Drive lama dialihkan | Implementasi selesai; uji live belum |
| 8 | Audit akhir, staging Ubuntu 20/22/24 dan Debian 11/12, uji koneksi pelanggan, upgrade/rollback | Prioritas berikutnya |

## Batasan dan catatan keputusan
- Bukan hasil sertifikasi produksi. Tes lokal mock/fixture; tidak mengubah server atau akun sungguhan. Bot V5.2.1 belum startup lengkap dengan dependency asli, QRIS, Telegram, database produksi.
- Auto lock dan auto unlock tetap dijalankan autoscript sesuai pengaturan ON/OFF, limit, timer, cron dan sumber IP yang valid. API/bot tidak mengaktifkan setting atau menghidupkan worker sendiri. Timer yang tampil adalah jadwal sah, bukan jaminan eksekusi tepat waktu; expired, kuota atau maintenance dapat mencegah unlock.
- Lock manual SSH mengunci password sesuai helper; sesi lama tidak dijamin terputus (berbeda dari pkill langsung API lama). Tidak menambahkan pemutusan paksa. Xray validator/restart/rollback mengikuti helper.
- Akun Xray yang dulu terkunci oleh skrip lama tanpa snapshot dapat memakai fallback restore bawaan autoscript; format lama tidak menjamin rekonstruksi atribut asli. Tidak mengarang jadwal timer lama.
- Notifikasi manual hanya ketika perubahan nyata, sesuai setting notifikasi Telegram autoscript; rc=3 bukan perubahan baru sehingga tidak membuat notifikasi duplikat.
- Status bot adalah snapshot saat halaman dibuka; jika status berubah, buka ulang menu. Akun tidak hilang dari daftar berdasarkan status cache. API lebih baru wajib untuk Lock/Unlock bot.
- Kuota API masih bilangan bulat GiB (1 GB pada format lama = 1073741824 byte); kuota 0 berarti unlimited. Save Account URL dan auth HTTP lama tetap untuk tahap 5. Status usage adalah nilai tersimpan worker, bukan statistik live.
- Limit 1 adalah satu IP terdeteksi, bukan jaminan satu HP; NAT dan perubahan IP dapat mempengaruhi hitungan. Auto lock harus diaktifkan dan sumber IP harus valid. Trial lama 99 tidak diturunkan otomatis.
- Perhatian migrasi: Xray dengan file kuota hilang/kosong akan ditunda unlock sampai data direkonsiliasi/renew secara eksplisit. Jangan mengubah semua akun menjadi unlimited. Jalankan audit pada VPS uji sebelum memakai pada pelanggan.
- Tidak ada perubahan token, database pelanggan sungguhan, alur pembayaran atau instalasi otomatis. Tahap 4 mengubah dua entry menu.zip, tiga wrapper Fls, dokumentasi dan tes. Tahap 3 sebelumnya mengubah empat entry menu.zip. Tidak ada push GitHub/deploy otomatis.

- Keputusan tahap 4: batas proses API bersifat per-instance, bukan limit global atau idempotency. BUSY aman untuk dicoba lagi karena helper belum dimulai; status unknown berbeda. Batas ini dapat menyebabkan penolakan saat lonjakan request; jangan melakukan retry otomatis pada unknown.
- Mode batch bergantung pada Xray yang terpasang; bentuk CLI ditinjau dari source XTLS, tetapi Xray 1.8.24 pada VPS pengguna belum dibuktikan melalui test live. Jika batch tidak tersedia, fallback lebih lambat dan satu putaran mungkin belum mencakup semua akun.
- Pengurangan proses query adalah hasil fixture, bukan pengukuran CPU/RAM aktual. Statistik sebelum restart masih best-effort; restart yang benar-benar dibutuhkan tetap dapat memutus koneksi sementara dan counter terakhir mungkin tidak seluruhnya terkumpul pada kondisi API/disk lambat. Tidak menjanjikan nol downtime atau nol kehilangan statistik.
- Tidak ada perubahan interval auto lock SSH ataupun IP Xray (termasuk konfirmasi). Tidak menonaktifkan limit atau recovery otomatis. Tidak memasang daemon baru.

## Tahap 5 — API V1.5 dan Bot V5.2.2
- [x] Journal receipt SQLite persisten, claim sebelum mutasi, replay/konflik/crash aman untuk ID sama.
- [x] POST Bearer dan ID transaksi untuk 28 endpoint mutasi reguler, lookup read-only; legacy GET dipertahankan, strict POST opsional.
- [x] Bot mengirim ID saldo/order yang sudah ada, lookup satu kali saat timeout, tidak mengulang mutasi, admin /v5checktx.
- [x] Perbaiki pencatatan username hasil generate API, verifikasi receipt sebelum settlement.
- [x] TLS langsung opsional; HTTP default tetap kompatibel, tidak mengubah token/backup.
- [x] Tes lokal 39 Python + 13 Node API; bot 53/53.
- Batasan: receipt menyimpan detail akun di direktori privat; mustahil memastikan hasil setelah crash tanpa receipt final. Tidak ada auto-refund untuk unknown. Tidak mencakup GET lama, lintas VPS berbeda atau Nadia/CloudFort. Uji live tahap 8.

## Tahap 6 — Bot V5.2.3 (API V1.5 dan autoscript V1.7 tidak diubah)
- [x] Receipt generate dan release guard atomik; request UUID/nominal persisten, tidak replay setelah timeout, reuse QR lama.
- [x] Webhook HMAC menyimpan sinyal sebelum ACK; verifikasi provider independen sebelum kredit.
- [x] Saldo, is_credited, bonus, mutasi wallet dan upgrade member ke reseller atomik, admin tidak tertimpa.
- [x] Order ID duplikat historis tidak dikreditkan, order ID duplikat baru ditolak; data historis tidak dihapus.
- [x] Pending/expire/cancel dan pemulihan restart, admin topupreview/topupverify/topupattach/topuprelease dengan verifikasi dan audit.
- [x] Satu scheduler terbatas (16 baris/batch, 4 request paralel, 24 antrean), coalesce status ID sama; capacity sync redundan dihapus.
- [x] Startup migration di-await, lock lokal, validasi runtime, cek Telegram, shutdown timer.
- [x] Tes lokal 73/73 (53 regresi dan 20 baru), cek sintaks JS.
- Batasan: dependency nyata belum tersedia, npm registry audit dan startup penuh/live QRIS/Telegram belum diuji. Tidak ada benchmark CPU/RAM. Recovery orphan perlu identitas provider yang eksplisit dan verifikasi pemilik. Notifikasi setelah commit best-effort. Tidak ada perubahan token, backup, pengaturan pelanggan, installer atau V4. Tidak ada push/deploy otomatis.


## Tahap 7 — autoscript V1.8, API V1.5 dan Bot V5.2.3 tetap
- [x] Installer optional API memakai paket source V1.5 di Optional/api-source.zip melalui repo GitHub autoscript yang dikonfigurasi, bukan Google Drive. Paket diverifikasi SHA256 dan daftar file; syntax Python, Bash dan Node divalidasi.
- [x] Runtime Node 22.24.0 Linux x86_64 khusus API, unduhan resmi dengan SHA256 yang dipublikasikan Node.js; tidak mengganti Node sistem atau menginstal package global. Express 4.x dipasang secara lokal tanpa lifecycle scripts. Download Node/npm memerlukan internet; dependency transitif belum dipin dengan lockfile rilis.
- [x] API tetap optional; menu nomor 8 dan installer fresh tidak mengunduh source API, Node atau dependencies API. Menu 13 -> 7 -> 5 memperbarui API terpasang; menu 13 -> 7 -> 1 memasang API baru.
- [x] Program terpisah dari konfigurasi/jurnal; update aktif menyiapkan kandidat sebelum stop API, memeriksa PID/runtime dan challenge HTTP(S) loopback, membandingkan fingerprint AUTH_KEY dan pengaturan API; kegagalan memulihkan program dan service lama. Update API nonaktif mempertahankan keadaan nonaktif (validasi statis; tes live saat Aktifkan).
- [x] Migrasi legacy standar yang aktif dan berjalan sebagai root mempertahankan unit asli dan environment dengan drop-in ExecStart/WorkingDirectory; konfigurasi nonstandar, hook atau AUTH_KEY tidak dapat diverifikasi dibatalkan. Tidak mengubah unit legacy lain atau data SSH/Xray. Hapus permanen dengan konfirmasi HAPUS membuang program, konfigurasi, jurnal API dan path legacy dikenal; tidak menghapus Node sistem, akun pelanggan, bot atau data bersama. Lokasi legacy custom belum diketahui.
- [x] Status menu mengikuti systemd; service baru enabled saat instal, disable --now menyimpan data dan menonaktifkan startup, enable --now mengaktifkan kembali. Tidak ada health daemon tambahan.
- [x] Tidak ada perubahan source API V1.5 dan Bot V5.2.3; tidak mengubah konfigurasi token Telegram, backup, auto reboot, health monitor atau link README installer.
- [ ] Uji VPS fresh, migrasi legacy cloud nyata, akses port 5888 dari bot, transaksi real, rollback saat listrik mati/kill -9, performa dan kompatibilitas semua OS: tahap 8. Tidak menjanjikan nol downtime. Update dilakukan saat tidak ada transaksi bot pending. Tidak ada push GitHub otomatis.

- [x] Pengujian kumulatif autoscript: 253 tes Python (termasuk skenario deployment shell), lifecycle mock 7 fitur, pemeriksaan ZIP serta syntax.
