# Win SMB Sharing (`win-smb-sharing`)

Utilitas PowerShell interaktif 1-klik untuk mengonfigurasi **Windows SMB File Sharing** dan **Printer Sharing** secara granular pada jaringan lokal (`Wi-Fi` maupun `Ethernet` RJ45), mendukung mode **Password-Protected** maupun **Passwordless (Guest)** dengan isolasi Firewall per-*interface*.

---

## Fitur Utama

- **1-Klik Auto-Elevation:** [`Start-Sharing.bat`](Start-Sharing.bat) otomatis meminta izin UAC Administrator tanpa perlu mengetik perintah manual.
- **Isolasi Interface Spesifik (`-InterfaceAlias`):** Memilih adapter aktif (`Wi-Fi`, `Ethernet`, dll.) untuk dijadikan `Private` dan mengunci aturan Firewall `File and Printer Sharing` serta `Network Discovery` khusus pada adapter tersebut. Profil `Public` selalu diblokir.
- **Kebijakan Autentikasi Fleksibel:**
  - **Password-Protected (Recommended untuk jaringan bersama):** Mematikan `Guest`, menyetel `ForceGuest=0` & `EnableInsecureGuestLogons=False`, serta membuat akun lokal khusus (default: `ShareUser`) yang disembunyikan dari layar login Windows.
  - **Passwordless / Guest Access (Untuk LAN privat terisolasi):** Mengaktifkan `Guest`, `ForceGuest=1`, `EnableInsecureGuestLogons=True`, dan membuka `SeDenyNetworkLogonRight` untuk `Guest`.
- **Level Hak Akses Granular:** Pilih **Read-Only (`RX`)** untuk mencegah modifikasi/penghapusan file serta penyebaran *ransomware* lintas SMB, atau **Full Access (`Read & Write`)** untuk kontrol penuh.
- **Seleksi Drive & Proteksi Sistem:** Pilih drive mana saja yang boleh dibagikan (atau mode *Printer-Only*). Drive yang tidak dipilih otomatis dicabut share-nya; `C:\Windows`, `Program Files`, `AppData`, `.ssh`, dan `.aws` tetap selalu terlindungi.
- **Blacklist Folder Sensitif:** Kunci folder tertentu di dalam drive yang dibagikan agar hanya bisa dibuka secara lokal oleh pemilik PC.
- **Printer Sharing Antar-PC:** Bagikan printer lokal (USB/kabel) dari satu PC agar PC lain di jaringan dapat mencetak langsung.
- **2 Mode Koneksi Klien:** Hubungkan PC lain sebagai **Network Shortcut di This PC** (tanpa menghabiskan huruf drive `A:`–`Z:`) atau **Map Network Drive** (`Z:`, `Y:`, dll.), dilengkapi penyimpanan kredensial otomatis (`cmdkey`).
- **Kill Switch & Cache Cleaner:** Matikan semua share file/printer dalam satu langkah atau bersihkan cache koneksi/kredensial SMB lama.

---

## Struktur Direktori

```text
win-smb-sharing/
├── Start-Sharing.bat               # Launcher 1-klik (auto-elevate UAC Admin)
├── scripts/
│   └── Setup-Sharing.ps1           # Skrip utama menu interaktif PowerShell
├── README.md                       # Dokumentasi proyek
├── HANDOVER.md                     # Dokumen handover teknis untuk developer/agent
└── .gitignore
```

---

## Cara Penggunaan

1. Letakkan atau sinkronkan folder proyek di `C:\Projects\win-smb-sharing`.
2. **Klik ganda** [`Start-Sharing.bat`](Start-Sharing.bat) lalu pilih **Yes** pada prompt UAC.
3. Ikuti panduan interaktif pada menu:
   - **`[1]` Konfigurasi Host:** Mengatur *interface* → Mode Autentikasi (`Password-Protected` / `Passwordless`) → Hak Akses (`Read-Only` / `Full Access`) → Drive terpilih → opsional *Printer Sharing*.
   - **`[2]` Network Shortcut di This PC:** Menambahkan PC tujuan ke bagian *Network locations* di **This PC** + menyimpan kredensial (`cmdkey`) bila memakai password.
   - **`[3]` Map Network Drive:** Memasang share tertentu sebagai huruf drive lokal (`Z:`, `Y:`, dst.).
   - **`[4]` & `[5]` Printer Sharing:** Membagikan printer USB lokal atau memasang printer jaringan dari PC lain.
   - **`[6]` Blacklist Folder:** Memblokir/membuka folder rahasia tertentu dari akses jaringan.
   - **`[7]` Kill Switch:** Mencabut seluruh share file & printer dan menutup Firewall SMB.
   - **`[8]` & `[9]` Pemeliharaan:** Bersihkan cache koneksi (`net use /delete`, DNS, NetBIOS, `cmdkey`) dan inspeksi status aktif.
   - **`[10]` Tambah Akun Tambahan (*Role-Based Access*):** Menambahkan akun lokal kedua dengan hak akses berbeda pada share yang sudah aktif (contoh: akun utama `Full Access` untuk PC pribadi, akun tambahan `Read-Only` untuk dibagikan ke rekan jaringan bersama).

---

## Matriks Keamanan Bawaan

| Lokasi / Komponen | Perilaku Saat Setup | Keterangan |
| :--- | :--- | :--- |
| Drive yang tidak dipilih | **Diblokir / Dicabut** | `Remove-SmbShare` + `icacls /remove` pada principal sharing. |
| `C:\Windows`, `Program Files`, `ProgramData` | **Tetap Terlindungi** | `icacls` di root drive tidak pernah memakai `/T`. |
| `AppData`, `.ssh`, `.aws`, `NTUSER.DAT` | **Tetap Terlindungi** | Hanya `Desktop`, `Documents`, `Downloads`, `Pictures`, `Videos`, `Music` yang dibuka (dan hanya jika drive sistem dipilih). |
| Profil Jaringan `Public` | **Diblokir Total** | Seluruh rule *File and Printer Sharing* & *Discovery* profil `Public` dimatikan. |

---

## Troubleshooting Ringkas

- **Masih diminta login / error akses setelah ubah mode autentikasi:** Jalankan menu **`[8]`** di PC klien (`net use * /delete /y`), lalu pastikan menu **`[1]`** sudah dijalankan ulang di PC host hingga selesai (`LanmanServer` ter-restart).
- **Error `0x00000bcb` saat memasang printer jaringan di Windows 11:** Jalankan pemasangan melalui menu **`[5]`** lewat `Start-Sharing.bat` karena sesi skrip sudah berjalan dengan hak *Administrator* untuk instalasi driver *Point and Print*.
- **Tidak bisa diakses lewat `\\NamaPC`:** Pastikan kedua PC berada di segmen jaringan yang sama dan *interface*-nya sudah diset `Private` lewat menu `[1]`. Sebagai alternatif instan, panggil menggunakan IP lokal atau atur *DHCP Reservation* di router.
