# Autoscript v1.3 — perbaikan endpoint Unix Xray dan resume instalasi
Basis: autoscript-v5-installer-xray-recovery.zip (v1.2).

## Temuan VPS 14 Desember 2026
Xray 1.8.24 aktif, listener 10001–10003 dan 10005–10007 tersedia; API Unix tidak terbentuk. Shadow OFF memang tidak membuka 10004 dan 10008. Sumber versi yang digunakan: https://github.com/XTLS/Xray-core/blob/v1.8.24/infra/conf/common.go dan https://github.com/XTLS/Xray-core/blob/v1.8.24/app/proxyman/inbound/always.go. NetworkList default TCP; inbound tanpa PortList hanya membuat worker Unix apabila Network_UNIX tersedia. `settings.network: unix` diperlukan untuk dokodemo-door. Ini memperbaiki masalah yang sebelumnya hanya diuji dengan mock. RPC aktual belum diuji menggunakan Xray asli di lingkungan ini (unduhan gagal DNS).

## Perubahan
- Fls/xray-backend.py: tambahkan network unix saat migrasi stock API; validator menolak network lain dan endpoint publik; format akun dan listener VPN dipertahankan.
- Modules/install-recovery.py: normalisasi konfigurasi kosong v1.2 sebelum perbandingan ketat.
- Modules/xray-start.sh: log penyebab listener/socket/StatsService yang spesifik.
- v5.sh: `--resume-xray` untuk instalasi parsial yang sudah mencapai konfigurasi Xray (state in-progress, checksum config, database header-only, tanpa menu). Gunakan paket, core, GeoData dan SSL yang sudah terpasang; validasi SSL, proxy, config sebagai www-data, simpan backup config, restart Xray sekali dan periksa listener/API; lanjut ke SSH dan seterusnya. Tidak mengulang APT utama, pemilihan domain, unduhan core/GeoData atau penerbitan SSL. Tahap berikutnya masih dapat melakukan pemasangan paket sendiri. Bukan resume umum dari sembarang tahap. Bila config diperbaiki tapi startup gagal, perubahan dan backup tetap tersedia; tidak mengklaim sukses. Instalasi lengkap dan data pelanggan tidak ditimpa.
- Tests: 6 tes khusus Unix dan resume; satu pemeriksaan byte-identik backend lama disesuaikan karena perubahan ini memang diperlukan. Tes lainnya tetap ada.

## Penggunaan VPS testing dari kegagalan install_xray v1.2
Upload seluruh isi v5-main ke root Dekdoo12/autoscript main, snapshot VPS, buka terminal screen interaktif (`screen -S install bash -i`). Di dalamnya:
```
wget -O /root/v5.sh https://raw.githubusercontent.com/Dekdoo12/autoscript/main/v5.sh && bash /root/v5.sh --resume-xray
```
Screen shell tetap hidup setelah installer berhenti. Jangan gunakan updater pada instalasi belum lengkap. Jangan hapus config/SSL. Log `/root/kizaru-install.*.log` tetap ada. Mode fresh dan `--recover-partial` juga mendapat perbaikan config. Bot reseller, API SellVPN dan menu tidak diubah; batasan rollback tahap 7 tetap berlaku. Perintah instalasi fresh original tetap sama.
