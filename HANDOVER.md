# Technical Handover — `win-smb-sharing`

Dokumen referensi teknis untuk developer dan AI agent berikutnya dalam memelihara maupun mengembangkan **`win-smb-sharing`** (hasil penggabungan resmi dari `win-smb-home-sharing` dan `win-smb-office-sharing`).

---

## 1. Ringkasan Arsitektur

`win-smb-sharing` menyatukan skenario *Passwordless Open LAN* dan *Authenticated Read-Only/Full-Access Sharing* ke dalam satu skrip PowerShell modular berbasis pilihan kebijakan (*Policy-Driven Setup*):

1. **Network & Firewall Binding (`Select-TargetInterfaces`):**
   - Menggunakan `Get-NetConnectionProfile` + `Get-NetAdapter` untuk menampilkan *interface* aktif beserta `MediaType` dan IPv4.
   - Mengubah *interface* terpilih menjadi `Private` dan mengikat seluruh rule Firewall `Private` pada grup `File and Printer Sharing` dan `Network Discovery` melalui `Set-NetFirewallRule -InterfaceAlias $selectedAliases` (mencegah kebocoran ke adapter VPN/virtual seperti `Tailscale` yang juga berstatus `Private`).
   - Seluruh rule berprofil `Public` dimatikan (`Disable-NetFirewallRule`).
2. **Authentication Policy Engine (`Select-AuthPolicy`):**
   - **Mode `Authenticated` (`Password-Protected`):**
     - `ForceGuest = 0`, `EveryoneIncludesAnonymous = 0`, `RestrictAnonymous = 1`.
     - `Set-SmbClientConfiguration -EnableInsecureGuestLogons $false`, `Disable-LocalUser Guest`, serta memblokir `*S-1-5-32-546` (Guests) pada `SeDenyNetworkLogonRight` via `secedit`.
     - Membuat/memperbarui akun lokal tersembunyi (`ShareUser` atau custom) di grup `Users` dan menyembunyikannya dari Welcome Screen via `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList`.
   - **Mode `Passwordless` (`Guest`):**
     - `ForceGuest = 1`, `EveryoneIncludesAnonymous = 1`, `LimitBlankPasswordUse = 0`, `RestrictAnonymous = 0`.
     - `Set-SmbClientConfiguration -EnableInsecureGuestLogons $true -RequireSecuritySignature $false`.
     - Mengaktifkan `Guest` dan menghapus `*S-1-5-32-546` / `Guest` dari `SeDenyNetworkLogonRight` via `secedit`.
   - Service `LanmanServer` di-restart agar perubahan registry LSA langsung aktif tanpa reboot.
3. **Granular Drive & Safe NTFS ACLs (`Select-TargetDrives`):**
   - Drive terpilih dibagikan sebagai `Drive<Letter>` dengan `ReadAccess` (`Read-Only` + NTFS `RX`) atau `FullAccess` (`Full` + NTFS `F`).
   - Drive yang tidak dipilih otomatis dicabut share-nya (`Remove-SmbShare`) dan dibersihkan izin principal-nya (`icacls /remove`).
   - Saat berpindah dari mode `Passwordless` ke `Authenticated`, ACE `Everyone` dibersihkan dari root drive dan folder user agar tidak ada sisa akses anonim.
   - Root drive (`C:\`, `D:\`, ...) dan `$env:USERPROFILE` tidak pernah diberi flag `/T` sehingga `C:\Windows`, `Program Files`, `AppData`, `.ssh`, dan `.aws` tetap terlindungi. Folder data user (`Desktop`, `Documents`, `Downloads`, `Pictures`, `Videos`, `Music`) hanya dibuka jika drive sistem (`$env:SystemDrive`) termasuk dalam drive terpilih.
4. **Client Connectivity Modes:**
   - **This PC Network Shortcut (`Add-ThisPCNetworkShortcut`):** Membuat struktur resmi Windows Network Location (`desktop.ini` dengan `CLSID2={0AFACED1-E828-11D1-9187-B532F1E9575D}`, `Flags=2`, `+h +s` + `target.lnk` ke `\\<Host>`) di `%APPDATA%\Microsoft\Windows\Network Shortcuts\`. Menghindari limit 26 huruf drive saat menghubungkan banyak PC.
   - **Map Network Drive (`Add-MappedNetworkDrive`):** Memasang share spesifik ke huruf drive lokal (`/persistent:yes`).
   - Keduanya memakai `Save-HostCredentialIfNeeded` (`cmdkey /add`) untuk menyimpan kredensial permanen di Windows Credential Manager.
5. **Printer Sharing, Folder Blacklist, & Kill Switch:**
   - Mengaktifkan service `Spooler` dan memakai `Set-Printer -Shared $true` serta `Add-Printer -ConnectionName` (berjalan elevated untuk menghindari error instalasi driver *Point and Print*).
   - `Manage-RestrictedFolders` memakai `icacls /deny "${principal}:(OI)(CI)F"` (dan `/remove:d` untuk membuka kembali).
   - `Disable-AllSharing` mencabut seluruh `Drive*` share, mematikan share printer, dan menonaktifkan rule Firewall `File and Printer Sharing`.

---

## 2. Known Caveats

1. **UAC Elevation pada Akun Non-Admin:** Jika `Start-Sharing.bat` dijalankan dari akun Windows standar (non-admin) lalu memasukkan kredensial Admin lain saat UAC, `$env:APPDATA` (lokasi *Network Shortcuts*) dan `$env:USERPROFILE` akan merujuk ke akun Admin tersebut, bukan akun desktop yang sedang aktif.
2. **OneDrive Redirection:** Subfolder `OneDrive` di dalam profil user sengaja tidak diberi izin rekursif `/T` agar tidak memicu pengunduhan massal file *Files On-Demand*.
3. **Printer Error `0x0000011b` pada Build Windows Campuran:** Jika terjadi pada PC dengan selisih patch keamanan Windows Update yang jauh, samakan patch Windows Update terlebih dahulu sebelum mengubah kebijakan RPC printing.

---

## 3. Riwayat Penggabungan

- Menggabungkan `win-smb-home-sharing` dan `win-smb-office-sharing` menjadi satu repositori tunggal (`win-smb-sharing`) di `C:\Projects\win-smb-sharing`.
- Kedua folder lokal dan repositori GitHub lama dihapus bersih setelah migrasi dan verifikasi selesai.
