# Audit akhir tahap 8 — 20 Desember 2026
Pasangan rilis: autoscript-main V1.9, API ServerSellVPN V1.6, Bot VPN V5.2.4.
Bot V4, AutoGoPay/QRIS, konfigurasi token, backup pengguna, link Github, menu fitur opsional lain, auto lock/unlock, jadwal reboot, health monitor dan recovery tidak diubah oleh tahap 8.

## Temuan dan koreksi
1. Express meneruskan HEAD ke handler GET bila tidak ada handler khusus; jalur mutasi lama bisa dijalankan melalui HEAD, termasuk ketika GET mutation dibatasi. HEAD pada endpoint akun kini 405 tanpa child process; GET lama (jika diizinkan) dan POST tetap kompatibel. Probe HEAD / bot tetap bukan mutasi.
2. Receipt API sekarang harus memiliki status/state konsisten. Jurnal menolak klaim sukses untuk create dengan username/prefix/suffix berbeda atau password SSH berbeda, dan trial dengan identitas/durasi keliru. Renew lama memverifikasi username. Receipt anomali tetap UNKNOWN; tidak mengulang mutasi.
3. Bot memvalidasi tanggal kalender dari receipt create/renew, pola trial, hasil lock/unlock, delta tambah IP dan cap. Purchase renew reguler memakai tanggal terstruktur dari receipt, bukan parsing pesan Telegram. Receipt untuk perintah admin rekonsiliasi dibandingkan dengan identitas order, action, protokol, user dan durasi jika relevan. Metadata IP/kuota rinci belum seluruhnya tersimpan di order lama; admin tetap harus memverifikasi akun.
4. Auto-remap akun yatim berdasarkan kesamaan username dapat salah memilih VPS (terutama jika VPS lain sedang offline). Dihapus. Daftar akun tidak memindahkan server_id, scan semua server, menghapus atau menyembunyikan record lokal akibat satu respons exists=false. Hapus eksplisit tetap tersedia untuk server asal yang terdaftar; bila asal hilang, admin harus memverifikasi identitas/migrasi secara independen. Pesan error API yang ambigu, termasuk "tidak ditemukan", tidak dianggap bukti bahwa akun sudah dihapus. Jangan menebak server berdasarkan nama.
5. Bot tidak mengklaim sukses/refund pembelian atau trial bila settlement lokal tidak benar-benar berhasil. Lock/unlock/add-IP/delete juga wajib memiliki hasil settlement success yang tercatat.
6. Installer API menolak direktori program tidak dikenal, symlink, dan sisa staging dari proses terputus sebelumnya. Tidak menimpa cadangan yang mungkin diperlukan untuk rollback. Tidak membuat proses pemulihan otomatis dari power loss. Bila ada sisa /opt/.serversellvpn-stage.*, audit unit, program dan previous, jangan hapus atau reinstall sembarangan.
7. Paket API dalam Optional/api-source.zip sekarang V1.6 dan hash di api.sh disinkronkan dengan Cdy/menu.zip. Runtime Node khusus API tetap dari tahap 7. Source API terpisah identik dengan program di bundle.

## Hasil uji lokal
- 253 tes Python autoscript lulus, termasuk mock lifecycle API dan penolakan staging sisa.
- Mock lifecycle 7 fitur lulus.
- 41 tes Python API + 16 tes Node API lulus.
- 78 tes Node bot lulus, termasuk regresi topup/QRIS mock dan integrasi baru.
- Total 388 tes otomatis dari tiga suite, plus 7 lifecycle mock terpisah. Uji integrasi 28 kombinasi create/trial/renew/lock/unlock/addip/delete x SSH/VMess/VLESS/Trojan menggunakan route API dan jurnal SQLite Python nyata, adapter HTTP dan executor akun tiruan; replay/conflict dan balasan hilang tidak menggandakan eksekusi. Tidak mengubah akun nyata.
- API Python syntax kompatibel dengan grammar 3.8; shell/JS syntax, ZIP dan persamaan byte source diperiksa. Grammar bukan jaminan runtime dependency/version.
- Tidak ada instalasi systemd VPS sungguhan, koneksi Xray/SSH nyata, Telegram, QRIS provider live, native sqlite3 npm, npm registry audit, benchmark CPU/RAM, atau rollback saat power loss yang bisa diverifikasi di lingkungan ini.

## Upgrade (tanpa reinstall)
1. Pada VPS demo, simpan snapshot yang dapat dipulihkan dan pastikan tidak ada transaksi pending/RUNNING/UNKNOWN di bot. Pertahankan database, konfigurasi, AUTH_KEY, token dan jurnal transaksi API.
2. Upload seluruh isi autoscript-main V1.9 ke repo GitHub yang sudah dipakai, **termasuk Cdy/menu.zip dan Optional/api-source.zip**. Jangan upload file ZIP luar saja. Link README tidak berubah.
3. Jalankan menu 8 (UPDATE SCRIPT). Jika API sudah dipasang, menu 13 -> 7 -> 5 (Update API). Jika API belum dipasang, biarkan tidak terinstal atau pilih 1. Jangan gunakan Hapus untuk upgrade.
4. Verifikasi API V1.6 pada semua VPS regular sebelum mengganti bot. Gunakan menu 7/5 API sesuai status; `systemctl is-active apisellvpn` dan `autoscript-check-os --core` untuk VPS yang memiliki command itu. Jika API sengaja OFF, jangan hidupkan tanpa kebutuhan. Test dari host bot, bukan hanya service active.
5. Stop bot lama; upload isi source bot V5.2.4 ke deployment yang sama, pertahankan .env, sellvpn.db, account_details.db, konfigurasi layanan dan lock. Jangan start dua versi sekaligus. Verifikasi Node/dependency/syntax dan startup di staging; start service bot. Tidak perlu reboot hanya untuk upgrade script.
6. Jika perlu rollback, koordinasikan versi program ketiganya dan jangan reset journal/restore database historis ketika transaksi baru sudah berlangsung. Review pending order satu per satu. Tidak ada jaminan zero downtime.
7. Source API ZIP terpisah untuk repo/deployment API manual atau audit; bila menggunakan API optional autoscript, sudah disertakan di V1.9 sehingga tidak perlu upload API terpisah.

## Checklist staging wajib sebelum produksi
| OS x86_64 | Status audit source | Status pemasangan live |
|---|---|---|
| Ubuntu 20.04 | target; grammar Python 3.8 | belum |
| Ubuntu 22.04 | target | belum |
| Ubuntu 24.04 | target | belum |
| Debian 11 | target | belum |
| Debian 12 | target | belum |

Jalankan pada instance demo yang dapat di-reset, bukan pelanggan aktif:
- Fresh install dari link README dan ringkasan akhir tanpa kegagalan; verifikasi SSH, Dropbear, WS, Xray, HAProxy, Nginx, cron, quota; reboot lalu tes koneksi dari klien eksternal. Verifikasi API tidak terpasang otomatis.
- Uji API optional install, enable, disable, reboot ketika OFF/ON, update saat ON/OFF, gagal download, berhasil rollback, uninstall hanya pada demo. Cek konfigurasi key dan jurnal bertahan saat update.
- Uji empat protokol: create, trial, renew, delete, lock/unlock, add IP, cek user, kuota 0/unlimited dan expired. Uji limit/timer auto-unlock, notifikasi ON/OFF, reboot dan koneksi pelanggan sesudah reboot. Jangan uji lock akun produksi.
- Uji transaksi ID sama, timeout setelah server commit, status UNKNOWN, admin review, duplicate click, concurrent create; tidak ada debit/refund ganda. Monitor resource dan iowait/steal saat beban nyata, perbandingan sebelum/sesudah.
- QRIS: gunakan lingkungan/provider test jika tersedia; verifikasi generate, pending, paid, duplicate webhook, cancellation, mismatch proof, reconciliation dan balance. Jangan melakukan pembayaran nyata hanya untuk tes tanpa keputusan operator.
- Verifikasi dependency dan dependency audit di staging (npm install sesuai README, npm ls, npm audit), runtime Node, Python, paket OS dan TLS; hindari update mayor dependency otomatis ke produksi.
- V4 lama tidak dijadikan pasangan produksi rilis ini; belum dites dengan kontrak POST baru. Komunikasi HTTP bawaan/API GET legacy tidak terenkripsi; TLS atau jalur privat perlu konfigurasi operator. Jangan aktifkan VPN_API_REQUIRE_TX=1 sebelum memverifikasi semua client reguler kompatibel.
- Jika semua tes live lulus, dokumentasikan OS, versi runtime, hasil dan tanggal. Rilis ini adalah kandidat akhir yang lulus tes lokal, bukan sertifikasi produksi 100%.
