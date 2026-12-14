# TAHAP 1 refined — verifikasi upstream, backup dan rollback

Basis: autoscript-stage1-stage4-github.zip. Poin 49 dan 50 saja. Tahap 4, branding KIZARU STORE VPN, perintah install/update GitHub, port, format akun, menu ZIP dan worker kuota tetap dipertahankan. Tidak ada optimasi jaringan/SSH/Xray baru. Ini build testing, bukan rilis produksi.

## Install dan update

Upload isi v5-main (bukan folder pembungkus) ke root Dekdoo12/autoscript branch main **setelah audit/rotasi kredensial bawaan**. Perintah tetap seperti README.md. Tidak perlu copy ZIP ke VPS. Gunakan v5.sh hanya di VPS baru. Updater tidak memasang ulang Xray, tidak perlu verifikasi upstream baru, dan tidak menimpa database akun. Ambil snapshot provider sebelum pengujian.

## Jalur kepercayaan

| Aset | Metode |
|---|---|
| Repo sendiri | manifest SHA256, HTTPS; bukan signature independen |
| Xray 1.8.24 | checksum `.dgst` dari release publisher (SHA256 saja), atau pin maintainer |
| GeoIP/GeoSite | tag latest diambil sekali dari API resmi, kedua file dan checksum diambil dari tag yang sama |
| vnStat 2.6 | pin SHA256 dari Buildroot 2021.02 package/vnstat/vnstat.hash untuk URL humdi.net yang sama |
| ACME | tag 3.1.6, tanda tangan SSH diverifikasi terhadap public key maintainer yang dibundel; Git archive dari objek terverifikasi, bukan installer Netlify |
| WonderShaper | commit 98792b55c2ebf4ab4cafffb0780e0c4185fdc03d dari upstream, objek Git dicek; bukan SHA256/signature publisher |
| UDP Custom, UDP config, API SellVPN, NoobzVPN, gotop | tetap membutuhkan pin independen yang disetujui maintainer; tidak ada hash dummy atau TOFU |

Rujukan yang diperiksa: https://github.com/XTLS/Xray-install/blob/main/install-release.sh ; https://github.com/XTLS/Xray-core/releases/tag/v1.8.24 ; https://github.com/Loyalsoldier/v2ray-rules-dat ; https://raw.githubusercontent.com/buildroot/buildroot/2021.02/package/vnstat/vnstat.hash ; https://raw.githubusercontent.com/buildroot/buildroot/2021.02/package/vnstat/vnstat.mk ; https://github.com/acmesh-official/acme.sh/releases/tag/3.1.6 ; https://github.com/acmesh-official/acme.sh/blob/master/allowed_signers ; https://github.com/magnific0/wondershaper/commit/98792b5.patch .

Checksum publisher melalui HTTPS memverifikasi kesesuaian terhadap checksum publisher, tidak melindungi dari kompromi publisher. Buildroot adalah sumber sekunder independen, bukan signature publisher vnstat. WonderShaper memakai identitas commit SHA-1 Git, bukan verifikasi SHA-256 file atau signature. ACME yang telah terpasang sebelumnya tidak ditimpa. Versi ACME dipilih karena rilis dengan signature terdokumentasi. WonderShaper tidak lagi mengikuti HEAD agar versi tetap. Versi Xray lama tidak dinaikkan dalam tahap ini; audit CVE/upgrade core masih diperlukan. Tool Git/OpenSSH dapat dipasang melalui APT setelah backup sebelum pengambilan payload; APT memverifikasi repository distro. Installer hanya menggunakan payload yang telah diperiksa dalam tempdir privat, tanpa unduh ulang setelah preflight. Jika sumber tidak tersedia, checksum salah, atau signature gagal, instalasi berhenti. Tidak ada jaminan bahwa versi lama kompatibel dengan semua distro. OpenSSH client harus mendukung `ssh-keygen -Y verify`.

Pin lokal mode root-only 600 dapat mengoverride satu label. Pin invalid/duplikat ditolak tanpa fallback. Untuk pin opsional, dapatkan checksum dari publisher melalui saluran tepercaya atau audit artefak; isi Security/upstream.sha256 di checkout maintainer lalu jalankan `bash Security/make-manifest.sh`, commit kedua file. Tidak perlu set per VPS. Jangan gunakan SHA256 hasil unduhan sendiri sebagai bukti keaslian. Modul yang sudah terpasang dapat diaktifkan kembali tanpa mengunduh binary baru; instalasi pertama tetap tunduk pada verifikasi. gotop tetap dilewati jika pin tidak ada. NoobzVPN HEAD dapat berubah: pin harus cocok dengan arsip yang diperiksa. Installer dan dependensi transitive tertutup/menu lama belum diaudit penuh. Jangan publish kredensial bawaan. Aset legacy tetap ada agar kompatibilitas tidak diubah diam-diam.

## Backup dan rollback

Backup konfigurasi preinstall diperluas (fstab, hostname/hosts, SSL, firewall config, vnstat, bin lokal, data web, dll). Aset sensitif disimpan lokal dengan mode privat; bukan backup terenkripsi/offsite/snapshot disk. Jangan upload direktori backup ke GitHub. Tidak ada cron baru. Monitor ruang disk. Backup bisa gagal jika file berubah selama tar; lakukan pada jendela maintenance.

Updater menggunakan penggantian file menu via temp file pada filesystem yang sama, menyimpan status unit kuota dalam `unit-state` di backup, memverifikasi manifest dan membatasi arsip rollback pada path yang dicatat. Jika stop daemon gagal, rollback tidak menimpa file service yang mungkin masih digunakan; operator diberi pesan pemulihan belum lengkap. Rollback normal tetap hanya mengembalikan file updater, bukan akun/kuota atau seluruh OS. Perubahan route Shadowsocks dan OpenVPN membuat backup lokal persisten sebelum perubahan config, selain rollback config temporer yang telah ada. Installer tertutup dapat mengubah path tidak dikenal, maka tidak dijanjikan rollback otomatis semua modul. Snapshot tetap diperlukan.

Perintah:
```
kizaru-backup create manual
kizaru-backup list
kizaru-backup verify ID_BACKUP
kizaru-backup unit-state ID_BACKUP
install -d -m 700 /root/kizaru-recovery
kizaru-backup extract ID_BACKUP /root/kizaru-recovery
```

`unit-state` hanya ada pada backup updater terbaru. Recovery manual setelah mati listrik/SIGKILL: masuk melalui console, periksa backup dan status yang tercatat, ekstrak ke folder kosong, bandingkan dan pulihkan file terpilih dalam maintenance window. Jangan restore akun dari backup lama tanpa memeriksa perubahan baru. Tidak ada auto recovery saat boot. Untuk pemulihan seluruh OS, gunakan snapshot provider. `restore-update` merupakan operasi internal updater, bukan perintah rutin untuk pengguna.

## Perubahan file

- v5.sh, update.sh: jalur bootstrap, preflight, rollback, backup unit-state, update menu atomik.
- Security/verify.sh, upstream-auto.sh, acme.allowed_signers, upstream.sha256(.example), SHA256SUMS: metode trust/pin, checksum, tanda tangan; manifest dibangun ulang.
- Security/backup-manager: verifikasi manifest dan arsip, cakupan backup, status unit persisten.
- Modules/deploy.sh, Modules/service-manager: cache helper, backup config sebelum toggle, verifikasi upstream.
- Tests/test_security_refined.py: tes checksum resmi, pin invalid, unduhan gagal, manifest kurang, kegagalan Git.
- README.md, TAHAP-1.md, dokumen ini, HASIL-TEST-TAHAP-1-REFINED.txt: dokumentasi.

## Batas pengujian

Tes lokal memakai fixture, tidak menginstal service/menjalankan installer root di VPS. Jaringan runtime lingkungan audit tidak dapat resolve GitHub, sehingga byte release, signature live, dan proses instalasi/migrasi pada distro nyata belum teruji. Harus diuji di VPS disposable; belum siap produksi. Aset kredensial dan binary tertutup lama tetap menjadi risiko dan perlu audit/rotasi sebelum publish.
