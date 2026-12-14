# autoscript-main v1.4 — perbaikan format konfigurasi Xray

Basis: autoscript-mainv1.3.zip. Bug yang dilaporkan di VPS Ubuntu 22.04: `Failed to get format of /etc/xray/.api-repair.IJSYjBs7` pada resume_xray. Kandidat sementara tidak berekstensi JSON dan Xray 1.8.24 menggunakan format auto secara default.

Perubahan terfokus:
- v5.sh: nama kandidat .api-repair.XXXXXXXX.json dan .install-config.XXXXXXXX.json; tes kandidat dan ExecStartPre memakai -format=json.
- Modules/xray-start.sh: tes konfigurasi sebagai www-data memakai -format=json.
- Fls/xray-backend.py: validasi konfigurasi transaksi memakai -format=json (file sementara sebelumnya sudah .json).
- Security/SHA256SUMS: dibuat ulang; menu, bot, port, konfigurasi proxy, API SellVPN, tahap 2–6 dan rollback tahap 1/7 tidak diubah.
- Tests/test_v14_config_format.py: empat tes tambahan; fungsi repair Bash dan transformasi Python nyata di direktori uji, binary Xray/runuser dan pengecekan versi/grpc disimulasikan. Tes memeriksa nama, flag, izin, backup, hash dan konfigurasi lama tetap sama bila validasi gagal.

Referensi flag: https://github.com/XTLS/Xray-core/blob/v1.8.24/main/run.go

## Melanjutkan VPS testing yang berhenti di resume_xray
Ambil snapshot jika tersedia. Publikasikan seluruh isi folder v5-main ke root Dekdoo12/autoscript branch main, tanpa mencampur file versi lain. Di terminal root interaktif (atau screen dengan shell interaktif), jalankan:

    wget -O /root/v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && bash /root/v5.sh --resume-xray

Tidak perlu menerbitkan SSL ulang, menghapus database, atau reinstall OS. Mode ini tetap memiliki guard konfigurasi/dataset fresh kosong, serta restart Xray untuk menerapkan API privat. Mode resume tidak menjamin tahap setelah Xray bebas kegagalan. Log /root/kizaru-install.*.log tetap tersedia. Jangan menjalankan update.sh untuk instalasi yang belum lengkap.

Validasi: 162 unit/regression tests lulus, termasuk 4 tes tambahan. Pengujian Xray asli/instalasi VPS tidak dilakukan: DNS github.com gagal pada lingkungan pengujian dan binary Xray tidak tersedia. Tidak ada jaminan instalasi penuh atau RPC asli. Jangan gunakan untuk produksi sebelum pengujian nyata. API SellVPN tahap 7 tetap rollback seperti v1.3; bot reseller tidak disentuh.
