# Catatan kompatibilitas autoscript Kizaru
Target x86_64: Ubuntu 20.04 (acuan perilaku), Ubuntu 22.04, Debian 12, Ubuntu 24.04.
Target ini belum merupakan sertifikasi atau pengujian pemasangan VPS langsung.

## Perubahan
- Satu pembaca sesi SSH untuk OpenSSH/Dropbear, menu, multilogi​n, limit, autokill dan perintah bot. Menerima log journalctl, auth.log (termasuk rotasi) dan secure, waktu ISO atau syslog lama, autentikasi password/public key, IPv4/IPv6; mencocokkan PID hidup dan waktu proses. Log yang sudah hilang tidak bisa direkonstruksi. OpenVPN membaca status v1/v2/v3 dan hanya status unit yang aktif.
- Limit hanya akun VPN non-login-shell yang mempunyai file limit eksplisit; tidak otomatis menambahkan file limit untuk semua pengguna sistem. Akun yang melampaui limit dapat mengalami penguncian password sampai dibuka manual oleh admin (tidak ada durasi 2 jam otomatis). Autokill memutus sesi berlebih saja, bukan me-restart semua SSH. OpenVPN tidak diputus oleh autokill SSH.
- Deteksi service melalui systemctl is-active; vnStat memakai paket distro dan antarmuka default, ringkasan dari JSON.
- Instalasi inti memeriksa root/arsitektur lebih awal dan kegagalan paket/layanan utama; tidak melakukan apt upgrade penuh, paket tambahan yang tidak tersedia dilewati dengan pesan. SSH config divalidasi sebelum diterapkan, dengan pemulihan jika restart gagal; socket SSH dipindah ke service hanya saat install baru agar port custom tersedia. Jalur update menu tidak mengubah konfigurasi SSH.
- Bot baru memakai venv di semua OS; tidak menghapus file dpkg, session, atau mengubah izin semua /usr/bin. Update Bot memutakhirkan perintah shell tanpa mengganti runtime Python yang terlindungi/terenkripsi. Dependensi bot lama dan binary eksternal masih perlu diuji terhadap versi Python dan OS asli.
- Fitur opsional tetap tidak dipasang oleh instalasi inti atau update. README.md dipertahankan identik.
- Jalankan `python3 tests/test_ssh_compat.py`, `python3 tests/test_optional.py`, `bash tests/test_lifecycle.sh` untuk uji offline (mock lifecycle; tidak memodifikasi service nyata).
- Checklist sebelum produksi: gunakan VPS x86_64 baru tiap OS; pastikan instalasi inti berhasil; login SSH via password dan public key, Dropbear dan SSH WS; bandingkan cek login dengan sesi nyata; uji batas dan autokill akun tes; periksa service, penggunaan bandwidth, expiry, kuota, TLS, bot; untuk tujuh fitur opsional pasang satu per satu, uji status, disable, enable, uninstall serta data akun. Snapshot sebelum upgrade atau menguji konfigurasi SSH. Jangan jalankan installer fresh pada VPS produksi berisi akun.

## Perbaikan timeout cek SSH (revisi 2)
- Cek login memilih proses sesi hidup tanpa listener Dropbear, mencari PID relevan pada journal (anggaran 2 detik), lalu mencari record sukses pada log/rotasi dengan anggaran maksimum 48 MiB dan target waktu scan 5 detik.
- Jika sebagian sesi tidak dapat diverifikasi dari log, hasil yang terverifikasi dapat ditampilkan dengan peringatan. Limit dan autokill dilewati jika pemeriksaan belum lengkap. Ctrl+C menghentikan pemeriksaan tanpa traceback.
- Uji offline mencakup file besar, rotasi .gz, batas blok, journal dengan filter PID dan tindakan limit saat hasil tidak lengkap. Belum diuji langsung pada VPS Debian 12 pengguna.

## Notifikasi Telegram SSH opsional
- Akses Menu utama → 7 BOT TELEGRAM → 9 Notifikasi Telegram SSH; atau `ssh-monitor` sebagai root. OFF sampai admin mengaktifkan sendiri. Atur Bot Token (input tersembunyi) & Channel/Chat ID, tes kirim, lalu aktifkan. Mengubah token/tujuan mematikan pengiriman sampai diaktifkan kembali.
- Konfigurasi independen: /etc/autoscript-ssh-monitor/settings.json (0600; direktori 0700). Tidak menggunakan atau mengubah /etc/bot/.bot.db. Auto Lock lama tidak lagi mengirim ke bot panel; admin harus mengonfigurasi monitor untuk menerima peristiwa baru.
- Lock/Unlock CLI dan bot panel hanya akun VPN bershell false/nologin (UID 1000–65533), status password diverifikasi sebelum dan sesudah. Notifikasi Auto Lock hanya untuk perubahan P→L, Unlock L→P, Auto Kill hanya sesi yang terkonfirmasi berhenti, dan tidak me-restart service. Unlock tetap manual; tidak ada timer auto-unlock. Perubahan lewat perintah passwd langsung atau renew di luar jalur monitor tidak dijamin tercatat. Pengaturan cron lama Limit/Auto Kill tidak dipisah.
- Peristiwa dicatat lokal di /var/log/autoscript-ssh-monitor/events.jsonl (rotasi sekitar 5 MiB, satu cadangan). Worker sementara mengelompokkan pesan di background dengan timeout curl dan tidak memblokir pelayanan VPN. Pesan gagal dikirim tetap tercatat lokal, tidak diulang otomatis agar tidak duplikat. Token tidak ditulis ke audit atau dikirim lewat argv. Gunakan channel privat; pesan berisi hostname dan username, tanpa password, token atau IP.
- Uji baru: `python3 tests/test_ssh_monitor.py`. Test mock tidak menghubungi Telegram atau mengubah akun VPS. Perizinan bot/channel dan integrasi live perlu diuji melalui opsi 5.
