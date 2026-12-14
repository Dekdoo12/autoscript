# Tahap 5 — Optimasi jaringan KIZARU STORE VPN (build testing)

Basis: autoscript-stage1-refined-stage2-stage3-refined-stage4-github.zip. Hanya poin 26–34 dan integrasi langsung install/update, backup, menu repair serta firewall. Tidak ada perubahan core v1.8.24, konfigurasi akun Xray, worker kuota, Dynamic API, SSH auto-kill, port/path, branding, format akun, jadwal cron/reboot lama atau manajemen resource tahap 6. Repository Dekdoo12/autoscript, main, tetap sama.

## Perubahan

| Poin | Implementasi | Batasan |
|---|---|---|
| 26 | BBR standar kernel + fq jika tersedia/writable; fallback tidak memaksa modul/kernel baru | Tidak memaksa override admin; tidak mengganti qdisc interface yang sudah ada secara langsung |
| 27 | Fresh install tidak memaksa buffer socket default/max 64 MiB; migrasi menonaktifkan nilai legacy tertentu dalam sysctl.conf | Runtime lama tetap sampai reboot maintenance; default distro/hardware bervariasi |
| 28 | Tidak memaksa TCP/UDP/conntrack/port range secara agresif; IPv6 tidak dipaksa OFF pada instalasi baru | Routing, forwarding, IPv6 serta konfigurasi custom VPS lama tidak ditimpa; tuning nonjaringan VM/PID lama di luar tahap |
| 29 | syncookies 1 jika writable dan tidak konflik dengan override admin; koreksi legacy 0 di sysctl.conf saat migrasi | Tidak mengklaim perlindungan DDoS menyeluruh |
| 30 | Nginx header 2k/4x8k, FastCGI 16k/8x16k, FastCGI read timeout 60s | Batas aplikasi custom dapat memerlukan penyesuaian |
| 31 | HTTP header 30s, keepalive 65s; WS/gRPC backend connect 10s, read/send idle 3600s | Bukan durasi maksimum sesi; koneksi idle dapat putus. CDN/client dapat memiliki timeout lebih pendek |
| 32 | HAProxy window H2 2147483647 dihapus (default versi), connect 10s, client/server 3600s, stats timeout 30s, health check 5s | Port, routing TCP, ACL, TLS dan ALPN tetap; belum diuji dengan binary HAProxy nyata |
| 33 | Tidak purge UFW/firewalld; deteksi UFW/firewalld/nftables aktif; filter FORWARD bawaan idempoten; tidak flush/reload rules aktif; status audit | Tidak mengubah default policy atau menutup port aktif secara otomatis. Deduplikasi existing/allowlist perlu review manual. SlowDNS auto-management ditolak jika firewall manager aktif |
| 34 | Cfg/config.json byte-identik; UDP Xray, port dan transport tetap; OpenVPN menerapkan forwarding bila dipasang | UDP end-to-end dan binary tertutup belum diuji; IPv4 forwarding tidak otomatis dimatikan ketika OpenVPN OFF agar routing lain tidak terganggu |

Nginx 1010/1013 dan listener lain dipertahankan untuk kompatibilitas. Port 81 diperlukan oleh link file akun. Jangan menutup port secara membabi buta. Audit `ss -lntu`, iptables, nftables dan firewall provider; port internal boleh dibatasi setelah memastikan tidak ada klien yang menggunakan langsung. Legacy filter string FORWARD tidak menjamin blokir torrent (tidak memeriksa tunnel terenkripsi atau jalur OUTPUT); jangan menganggapnya sebagai firewall lengkap. Jika firewall manager sudah aktif, atur port layanan di manager tersebut. SlowDNS installer tertutup; jangan menjalankannya otomatis melalui service-manager ketika firewall manager aktif. Backup dan atur redirect UDP 53/5300 secara manual bersama admin firewall. Tidak ada jaminan kompatibilitas rule khusus provider; cek akses console.

## Install/update

Perintah GitHub asli tetap seperti README. Upload isi folder v5-main ke root repo, setelah audit/rotasi kredensial dan kunci bawaan. Fresh install menggunakan template baru. Update pada VPS lama memasang command/helper dan cache terverifikasi, tanpa mengubah konfigurasi jaringan aktif. Setelah snapshot provider dan testing:

1. `kizaru-network status`, `kizaru-network plan`, `kizaru-firewall status` (read-only terhadap jaringan).
2. `kizaru-network apply-proxy`: deteksi nilai persis dari template lama, tolak konflik timeout custom, backup file yang berubah, validasi konfigurasi sebelum dan setelah perubahan, reload hanya service yang aktif dan terkena perubahan. Jika gagal, file lama dipulihkan dan dicoba reload/start unit yang sebelumnya aktif. Tidak restart SSH/Xray. Reload proxy masih bisa memengaruhi koneksi, terutama worker lama/idle.
3. `kizaru-network apply-kernel`: profil /etc/sysctl.d/90-kizaru-network.conf. Hanya key BBR/fq/syncookies diterapkan langsung jika tersedia dan tidak ada override admin yang bertentangan. Baris tuning lama yang cocok persis dikomentari agar kembali ke default kernel/distro setelah reboot terencana. Nilai berbeda dan definisi konflik pada sysctl.conf dipertahankan; konfigurasi /etc/sysctl.d lain tidak dihapus. Review override boot sebelum restart; kernel provider dapat membatasi sysctl. Tidak menjalankan sysctl --system atau memaksa reboot. Kebijakan IPv6/routing/forwarding lama tetap berlaku; file sysctl.conf symlink ditolak secara konservatif.
4. Uji SSH 22/2222/2223, Dropbear 109/143, SSH WS/TLS dan port non-TLS, VMess/VLESS/Trojan WS & gRPC TLS, OpenClash link 81, Shadowsocks jika aktif, UDP DNS/gaming pada client Xray, upload/download, idle >5 menit, ping/jitter/loss, serta API privat dan kuota. Pastikan firewall provider mengizinkan layanan yang dipakai. Uji modul opsional dan reboot terencana.
5. Jika custom proxy rusak, menu FixHAP tetap ada, meminta domain yang sudah terpasang dan konfirmasi eksplisit reset template. Alternatif `kizaru-network repair-proxy --domain DOMAIN` (jangan gunakan untuk migrasi rutin). Template berasal dari cache yang manifest-nya diverifikasi. Tidak mengganti domain, cert Xray, akun atau core; PEM HAProxy disusun dari cert/key existing, lalu validasi dan reload. Jika service sebelumnya OFF tetap OFF; setelah repair yang berhasil admin dapat menyalakan service secara manual. Custom proxy dapat diganti hanya oleh repair eksplisit ini.

## Recovery

Backup transaksi menggunakan kizaru-backup (/var/backups/kizaru/), label network-proxy atau network-kernel. `kizaru-backup verify ID` lalu `kizaru-backup extract ID /root/DIR_BARU` (directory root:root mode 700 kosong). Restore file terkait secara manual via console jika rollback otomatis tidak lengkap; validasi nginx/haproxy sebelum reload. Kernel backup menyertakan runtime sysctl; pulihkan nilai spesifik yang berubah, jangan menerapkan semua sysctl-runtime.txt mentah. Jika profile baru sebelumnya tidak ada, hapus hanya profile tersebut setelah verifikasi backup. Jika listrik/proses terhenti paksa, gunakan snapshot/recovery manual; tidak ada rollback OS atau firewall live menyeluruh. Tidak memulihkan database akun pelanggan. Gunakan snapshot provider sebagai perlindungan utama.

## File diubah

- `Cfg/nginx.conf`, `Cfg/xray.conf`, `Cfg/haproxy.cfg`, `Fls/bbr.sh`: profil jaringan.
- `Modules/network.py`, `Modules/firewall.sh` (baru): plan, status, migrasi aman, backup/rollback proxy, filter idempoten.
- `v5.sh`, `update.sh`, `Modules/deploy.sh`: integrasi GitHub, cache terverifikasi, instalasi command, daftar backup updater.
- `Modules/service-manager`: lock-wait iptables dan guard SlowDNS untuk firewall manager; `Vpn/openvpn`: forwarding IPv4 saat modul dipasang.
- `Security/backup-manager`: backup proxy tidak membaca seluruh firewall/runtime sysctl; `Security/SHA256SUMS` diperbarui.
- `Cdy/menu.zip`: hanya `fixhap` dan `reset` berubah. Reset tidak reload firewall. Tampilan/nomor menu utama tidak diubah.
- `Tests/test_ssh_stage2.py`: invariant sebelumnya melarang perubahan tahap 5; tetap mengecek Xray dan WS binary. `Tests/test_network_stage5.py`: 16 tes tahap 5 termasuk Nginx asli pada fixture.
- `README.md`, `TAHAP-5.md`, `HASIL-TEST-TAHAP-5.txt`.

## Rujukan teknis

- https://docs.kernel.org/networking/ip-sysctl.html
- https://nginx.org/en/docs/http/ngx_http_proxy_module.html
- https://nginx.org/en/docs/http/ngx_http_grpc_module.html
- https://www.haproxy.com/documentation/haproxy-configuration-manual/latest/

Nilai timeout merupakan baseline engineering konservatif, bukan hasil benchmark. Tidak ada persentase peningkatan CPU, throughput, ping atau RAM yang diklaim. HAProxy binary tidak tersedia di lingkungan tes, sehingga validasi syntax nyata HAProxy dan jaringan produksi tetap wajib. Batasan tahap sebelumnya (pin binary tertutup, bot/API eksternal belum terintegrasi, material kunci bawaan, Xray asli belum diuji) tetap berlaku.
