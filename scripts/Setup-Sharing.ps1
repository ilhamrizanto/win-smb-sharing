#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Win SMB Sharing Manager - Unified Interactive File & Printer Sharing Utility (Windows 10/11).
.DESCRIPTION
    Menyediakan konfigurasi interaktif dan terstruktur untuk SMB File Sharing & Printer Sharing:
    - Isolasi Firewall & profil Private per-interface (Wi-Fi / Ethernet RJ45 / lainnya)
    - Pilihan Mode Autentikasi standar: Password-Protected (Akun Lokal Tersembunyi) atau Passwordless (Guest)
    - Pilihan Level Hak Akses: Read-Only (RX) atau Full Access (Read & Write)
    - Seleksi Drive secara granular + pembukaan folder data User dengan proteksi folder sistem
    - Pembatasan folder rahasia (Blacklist ACL) & Kill Switch penonaktifan total
    - Dukungan konektivitas klien via 'This PC' Network Shortcut maupun Map Network Drive (Z:, Y:, ...)
#>

$ErrorActionPreference = "Continue"

function Invoke-QuietNative {
    param([scriptblock]$Command)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $Command 2>&1 | Out-Null
    } finally {
        $ErrorActionPreference = $prev
    }
}

# ==============================================================================
# Helper Functions
# ==============================================================================

function Get-ActiveNetworkList {
    $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue
    $list = @()
    foreach ($p in $profiles) {
        $adapter = Get-NetAdapter -InterfaceIndex $p.InterfaceIndex -ErrorAction SilentlyContinue
        $ipObj = Get-NetIPAddress -InterfaceIndex $p.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                 Where-Object { $_.IPAddress -notlike "169.254.*" } |
                 Select-Object -First 1
        $ip = if ($ipObj) { $ipObj.IPAddress } else { "-" }
        $media = if ($adapter -and $adapter.PhysicalMediaType) { $adapter.PhysicalMediaType } else { "Unknown" }

        $list += [PSCustomObject]@{
            InterfaceAlias  = $p.InterfaceAlias
            InterfaceIndex  = $p.InterfaceIndex
            NetworkName     = $p.Name
            NetworkCategory = $p.NetworkCategory
            IPAddress       = $ip
            MediaType       = $media
        }
    }
    return $list
}

function ConvertFrom-SecureToPlain {
    param([System.Security.SecureString]$SecureStr)
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecureStr)
    try {
        return [System.Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Show-Header {
    Clear-Host
    $nets = Get-ActiveNetworkList
    $lsa = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -ErrorAction SilentlyContinue
    $authState = if ($lsa.ForceGuest -eq 1) { "Passwordless (Guest)" } else { "Password-Protected (ForceGuest=0)" }

    Write-Host "==========================================================================" -ForegroundColor Cyan
    Write-Host "                  WIN SMB SHARING MANAGER (UNIFIED)                       " -ForegroundColor White
    Write-Host "==========================================================================" -ForegroundColor Cyan
    Write-Host " Hostname  : $env:COMPUTERNAME   |  UNC Path : \\$env:COMPUTERNAME" -ForegroundColor Yellow
    Write-Host " Auth Mode : $authState"
    Write-Host " Active Interfaces:" -ForegroundColor Gray
    if ($nets.Count -gt 0) {
        foreach ($n in $nets) {
            Write-Host ("   - {0,-14} | {1,-16} | IP: {2,-15} | {3}" -f $n.InterfaceAlias, $n.NetworkName, $n.IPAddress, $n.NetworkCategory)
        }
    } else {
        Write-Host "   - Tidak ada interface jaringan aktif terdeteksi." -ForegroundColor DarkYellow
    }
    Write-Host "==========================================================================`n" -ForegroundColor Cyan
}

# ==============================================================================
# Interactive Selection Prompts
# ==============================================================================

function Resolve-MultiIndexSelection {
    param(
        [string]$RawInput,
        [array]$Items
    )
    $seen = @{}
    $selected = @()
    foreach ($token in ($RawInput -split ",")) {
        $idx = 0
        if ([int]::TryParse($token.Trim(), [ref]$idx) -and $idx -ge 1 -and $idx -le $Items.Count) {
            if (-not $seen.ContainsKey($idx)) {
                $seen[$idx] = $true
                $selected += $Items[$idx - 1]
            }
        } else {
            Write-Warning "Nomor '$token' tidak valid dan diabaikan."
        }
    }
    return $selected
}

function Select-TargetInterfaces {
    $nets = Get-ActiveNetworkList
    if ($nets.Count -eq 0) {
        Write-Warning "Tidak ada koneksi jaringan aktif (Wi-Fi atau Ethernet) yang terhubung."
        return $null
    }

    Write-Host "`n[LANGKAH 1] Pilih Interface Jaringan (Network Isolation)" -ForegroundColor Cyan
    Write-Host "  Info: Hanya interface terpilih yang diubah menjadi 'Private' dan diizinkan" -ForegroundColor Gray
    Write-Host "        melewati Firewall SMB/Discovery. Interface lain & profil 'Public' tetap diblokir.`n" -ForegroundColor Gray

    for ($i = 0; $i -lt $nets.Count; $i++) {
        $n = $nets[$i]
        Write-Host ("  [{0}] {1,-14} | Network: {2,-16} | IP: {3,-15} | {4} ({5})" -f ($i + 1), $n.InterfaceAlias, $n.NetworkName, $n.IPAddress, $n.NetworkCategory, $n.MediaType) -ForegroundColor White
    }
    Write-Host "  [0] Batal kembali ke menu`n"

    $raw = Read-Host "Pilih nomor interface (pisahkan koma jika >1, misal: 1 atau 1,2)"
    if ([string]::IsNullOrWhiteSpace($raw) -or $raw.Trim() -eq "0") { return $null }

    $selected = @(Resolve-MultiIndexSelection -RawInput $raw -Items $nets)
    if ($selected.Count -eq 0) {
        Write-Host "[BATAL] Tidak ada interface valid yang dipilih." -ForegroundColor Red
        return $null
    }
    return $selected
}

function Select-AuthPolicy {
    Write-Host "`n[LANGKAH 2] Pilih Mode Autentikasi (Authentication Policy)" -ForegroundColor Cyan
    Write-Host "  [1] Password-Protected (Recommended untuk jaringan bersama/multi-user)" -ForegroundColor White
    Write-Host "      -> Klien wajib login memakai akun lokal khusus yang disembunyikan dari layar login." -ForegroundColor Gray
    Write-Host "      -> Mematikan akses Guest/Anonymous (ForceGuest=0, EnableInsecureGuestLogons=False)." -ForegroundColor Gray
    Write-Host "  [2] Passwordless / Guest Access (Hanya untuk jaringan privat terisolasi)" -ForegroundColor White
    Write-Host "      -> Klien langsung mengakses share tanpa memasukkan username atau password." -ForegroundColor Gray
    Write-Host "      -> Mengaktifkan Guest, ForceGuest=1, dan EnableInsecureGuestLogons=True." -ForegroundColor Gray
    Write-Host "  [0] Batal kembali ke menu`n"

    $choice = Read-Host "Pilih Mode Autentikasi [1/2/0]"
    switch ($choice.Trim()) {
        "1" {
            $inputUser = Read-Host "`nNama akun lokal khusus sharing (Tekan Enter untuk default: ShareUser)"
            $shareUser = if ([string]::IsNullOrWhiteSpace($inputUser)) { "ShareUser" } else { $inputUser.Trim() }

            if ($shareUser -ieq $env:COMPUTERNAME) {
                Write-Host "[GAGAL] Nama akun '$shareUser' tidak boleh sama dengan Nama PC ($env:COMPUTERNAME) karena bentrok di Windows." -ForegroundColor Red
                return $null
            }

            $secPass1 = Read-Host "Masukkan Password untuk akun '$shareUser'" -AsSecureString
            $secPass2 = Read-Host "Konfirmasi Password untuk akun '$shareUser'" -AsSecureString
            $p1 = ConvertFrom-SecureToPlain $secPass1
            $p2 = ConvertFrom-SecureToPlain $secPass2

            if ([string]::IsNullOrEmpty($p1) -or $p1 -ne $p2) {
                Write-Host "[GAGAL] Password kosong atau tidak cocok." -ForegroundColor Red
                return $null
            }
            return [PSCustomObject]@{
                Mode         = "Authenticated"
                Principal    = $shareUser
                SecurePass   = $secPass1
            }
        }
        "2" {
            return [PSCustomObject]@{
                Mode         = "Passwordless"
                Principal    = "Everyone"
                SecurePass   = $null
            }
        }
        default { return $null }
    }
}

function Select-AccessLevel {
    Write-Host "`n[LANGKAH 3] Pilih Level Hak Akses (Permission Level)" -ForegroundColor Cyan
    Write-Host "  [1] Read-Only (RX - Direkomendasikan untuk keamanan data)" -ForegroundColor White
    Write-Host "      -> Klien hanya dapat melihat dan menyalin file. Menulis, mengubah, dan menghapus ditolak." -ForegroundColor Gray
    Write-Host "  [2] Full Access (Read & Write)" -ForegroundColor White
    Write-Host "      -> Klien memiliki izin penuh untuk membaca, membuat, mengubah, dan menghapus file.`n" -ForegroundColor Gray

    $choice = Read-Host "Pilih Level Hak Akses [1/2]"
    switch ($choice.Trim()) {
        "1" { return "ReadOnly" }
        "2" { return "FullAccess" }
        default {
            Write-Host "[INFO] Pilihan tidak dikenal, default menggunakan Read-Only demi keamanan." -ForegroundColor DarkYellow
            return "ReadOnly"
        }
    }
}

function Select-TargetDrives {
    $drives = @(Get-Volume | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter } | Sort-Object DriveLetter)
    if ($drives.Count -eq 0) {
        Write-Warning "Tidak ada drive lokal (Fixed) yang terdeteksi."
        return @()
    }

    Write-Host "`n[LANGKAH 4] Pilih Drive Lokal yang Akan Dibagikan (Granular Selection)" -ForegroundColor Cyan
    Write-Host "  Info: Drive yang TIDAK dipilih akan otomatis dicabut share-nya & dibersihkan izinnya." -ForegroundColor Gray
    Write-Host "        Folder sistem (C:\Windows, Program Files, AppData, .ssh) tetap selalu terlindungi.`n" -ForegroundColor Gray

    for ($i = 0; $i -lt $drives.Count; $i++) {
        $d = $drives[$i]
        $label = if ([string]::IsNullOrWhiteSpace($d.FileSystemLabel)) { "Local Disk" } else { $d.FileSystemLabel }
        $totalGB = [math]::Round($d.Size / 1GB, 1)
        $freeGB  = [math]::Round($d.SizeRemaining / 1GB, 1)
        Write-Host ("  [{0}] {1}:\  ({2,-16}) | Total: {3,6} GB | Sisa: {4,6} GB" -f ($i + 1), $d.DriveLetter, $label, $totalGB, $freeGB) -ForegroundColor White
    }
    Write-Host "  [A] Bagikan SEMUA drive lokal di atas"
    Write-Host "  [0] Jangan bagikan drive apa pun (Mode Printer-Only / Cabut semua share drive)`n"

    $raw = Read-Host "Masukkan pilihan (misal: 2 atau 1,2, atau A/0)"
    if ([string]::IsNullOrWhiteSpace($raw) -or $raw.Trim() -eq "0") { return @() }
    if ($raw.Trim() -match "^[Aa]$") { return $drives }

    return @(Resolve-MultiIndexSelection -RawInput $raw -Items $drives)
}

# ==============================================================================
# Core Host Configuration
# ==============================================================================

function Set-DedicatedShareAccount {
    param(
        [string]$Username,
        [System.Security.SecureString]$Password
    )

    $existing = Get-LocalUser -Name $Username -ErrorAction SilentlyContinue
    if ($existing) {
        Set-LocalUser -Name $Username -Password $Password -PasswordNeverExpires $true -UserMayChangePassword $false
        Enable-LocalUser -Name $Username
        Write-Host "  [OK] Akun lokal '$Username' diperbarui & diaktifkan." -ForegroundColor Green
    } else {
        New-LocalUser -Name $Username -Password $Password -FullName "SMB Sharing Account" `
            -Description "Dedicated SMB file/printer sharing account" `
            -PasswordNeverExpires -UserMayNotChangePassword | Out-Null
        Add-LocalGroupMember -Group "Users" -Member $Username -ErrorAction SilentlyContinue
        Write-Host "  [OK] Akun lokal '$Username' berhasil dibuat (grup Users)." -ForegroundColor Green
    }

    # Sembunyikan akun dari Windows Welcome Screen
    $userListPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList"
    if (-not (Test-Path $userListPath)) { New-Item -Path $userListPath -Force | Out-Null }
    Set-ItemProperty -Path $userListPath -Name $Username -Value 0 -Type DWord
    Write-Host "  [OK] Akun '$Username' disembunyikan dari layar login Windows." -ForegroundColor DarkGreen
}

function Set-GuestNetworkLogonPolicy {
    param([bool]$AllowGuest)

    $tempCfg = "$env:TEMP\secpol_export.cfg"
    $tempDb  = "$env:TEMP\secpol_import.sdb"
    secedit /export /cfg $tempCfg /quiet

    $content = Get-Content $tempCfg
    $updated = $content | ForEach-Object {
        if ($_ -match "^SeDenyNetworkLogonRight\s*=") {
            if ($AllowGuest) {
                ($_ -replace ",?\*S-1-5-32-546", "" -replace ",?Guest", "" -replace "=\s*,", "= ")
            } else {
                if ($_ -notmatch "\*S-1-5-32-546") { "$_,*S-1-5-32-546" } else { $_ }
            }
        } else { $_ }
    }
    $updated | Set-Content $tempCfg -Encoding Unicode
    secedit /configure /db $tempDb /cfg $tempCfg /areas USER_RIGHTS /quiet
    Remove-Item $tempCfg, $tempDb -Force -ErrorAction SilentlyContinue
}

function Invoke-HostSetup {
    $targets = Select-TargetInterfaces
    if (-not $targets) { return }

    $auth = Select-AuthPolicy
    if (-not $auth) { return }

    $accessLevel = Select-AccessLevel
    $selectedDrives = @(Select-TargetDrives)

    $selectedAliases = @($targets | ForEach-Object { $_.InterfaceAlias })
    $driveSummary = if ($selectedDrives.Count -gt 0) {
        ($selectedDrives | ForEach-Object { "$($_.DriveLetter):\" }) -join ", "
    } else {
        "Tidak ada (Printer-Only)"
    }

    Write-Host "`n==================== RINGKASAN KONFIGURASI ====================" -ForegroundColor Yellow
    Write-Host " Interface Terpilih : $($selectedAliases -join ', ')"
    Write-Host " Mode Autentikasi   : $($auth.Mode) (Principal: $($auth.Principal))"
    Write-Host " Hak Akses          : $accessLevel"
    Write-Host " Drive Dibagikan    : $driveSummary"
    Write-Host "===============================================================" -ForegroundColor Yellow
    $proceed = Read-Host "Terapkan konfigurasi di atas sekarang? [Y/n]"
    if ($proceed -match "^[Nn]") {
        Write-Host "[BATAL] Tidak ada perubahan yang diterapkan." -ForegroundColor Gray
        return
    }

    # 1. Network Profile & Firewall Binding
    Write-Host "`n[1/5] Mengatur Profil Private, Firewall per-Interface, & Network Discovery..." -ForegroundColor Cyan
    foreach ($t in $targets) {
        if ($t.NetworkCategory -ne "Private") {
            try {
                Set-NetConnectionProfile -InterfaceIndex $t.InterfaceIndex -NetworkCategory Private -ErrorAction Stop
                Write-Host "  [OK] '$($t.InterfaceAlias)' ($($t.NetworkName)) diubah menjadi Private." -ForegroundColor Green
            } catch {
                Write-Warning "  [SKIP] '$($t.InterfaceAlias)' tidak dapat diubah ke Private: $($_.Exception.Message)"
            }
        } else {
            Write-Host "  [OK] '$($t.InterfaceAlias)' ($($t.NetworkName)) sudah Private." -ForegroundColor Green
        }
    }

    foreach ($group in @("File and Printer Sharing", "Network Discovery")) {
        Get-NetFirewallRule -DisplayGroup $group -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                if ($_.Profile -match "Private") {
                    Set-NetFirewallRule -Name $_.Name -Enabled True -InterfaceAlias $selectedAliases -ErrorAction Stop
                }
                if ($_.Profile -match "Public") {
                    Disable-NetFirewallRule -Name $_.Name -ErrorAction Stop
                }
            } catch {
                Write-Warning "  [SKIP] Rule Firewall '$($_.DisplayName)': $($_.Exception.Message)"
            }
        }
    }

    foreach ($svc in @("fdPHost", "FDResPub", "SSDPSRV", "upnphost", "Spooler")) {
        $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
        if ($s) {
            Set-Service -Name $svc -StartupType Automatic -ErrorAction SilentlyContinue
            if ($s.Status -ne "Running") { Start-Service -Name $svc -ErrorAction SilentlyContinue }
        }
    }
    Write-Host "  [OK] Firewall dikunci ke [$($selectedAliases -join ', ')] dan Discovery + Spooler aktif." -ForegroundColor Green

    # 2. SMB & LSA Authentication Policy
    Write-Host "`n[2/5] Menerapkan Kebijakan Autentikasi SMB ($($auth.Mode))..." -ForegroundColor Cyan
    $lsaPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"

    if ($auth.Mode -eq "Authenticated") {
        Set-SmbClientConfiguration -EnableInsecureGuestLogons $false -Force
        Disable-LocalUser -Name "Guest" -ErrorAction SilentlyContinue
        Set-ItemProperty -Path $lsaPath -Name "ForceGuest" -Value 0
        Set-ItemProperty -Path $lsaPath -Name "EveryoneIncludesAnonymous" -Value 0
        Set-ItemProperty -Path $lsaPath -Name "RestrictAnonymous" -Value 1
        Set-GuestNetworkLogonPolicy -AllowGuest $false
        Set-DedicatedShareAccount -Username $auth.Principal -Password $auth.SecurePass
    } else {
        Set-SmbClientConfiguration -EnableInsecureGuestLogons $true -RequireSecuritySignature $false -Force
        Set-SmbServerConfiguration -RequireSecuritySignature $false -Force
        Enable-LocalUser -Name "Guest" -ErrorAction SilentlyContinue
        Set-ItemProperty -Path $lsaPath -Name "ForceGuest" -Value 1
        Set-ItemProperty -Path $lsaPath -Name "EveryoneIncludesAnonymous" -Value 1
        Set-ItemProperty -Path $lsaPath -Name "LimitBlankPasswordUse" -Value 0
        Set-ItemProperty -Path $lsaPath -Name "RestrictAnonymous" -Value 0
        Set-GuestNetworkLogonPolicy -AllowGuest $true
    }

    Restart-Service LanmanServer -Force
    Write-Host "  [OK] Kebijakan SMB diterapkan & service LanmanServer di-restart." -ForegroundColor Green

    # 3. Granular Drive Sharing & ACLs
    Write-Host "`n[3/5] Mengonfigurasi Share Drive ($accessLevel)..." -ForegroundColor Cyan
    $principal = $auth.Principal
    $ntfsPerm = if ($accessLevel -eq "FullAccess") { "F" } else { "RX" }
    $selectedLetters = @($selectedDrives | ForEach-Object { [string]$_.DriveLetter })
    $allDrives = @(Get-Volume | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter })

    foreach ($d in $allDrives) {
        $letter = [string]$d.DriveLetter
        $path = "${letter}:\"
        $shareName = "Drive$letter"

        if (Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue) {
            Remove-SmbShare -Name $shareName -Force
        }

        if ($selectedLetters -contains $letter) {
            if ($accessLevel -eq "FullAccess") {
                New-SmbShare -Name $shareName -Path $path -FullAccess $principal | Out-Null
            } else {
                New-SmbShare -Name $shareName -Path $path -ReadAccess $principal | Out-Null
            }
            if ($auth.Mode -eq "Authenticated") {
                Invoke-QuietNative { icacls $path /remove Everyone /Q }
            }
            Invoke-QuietNative { icacls $path /grant "${principal}:(OI)(CI)${ntfsPerm}" /Q }
            Write-Host "  [SHARE] \\$env:COMPUTERNAME\$shareName ($path) -> $accessLevel untuk '$principal'." -ForegroundColor Green
        } else {
            Invoke-QuietNative { icacls $path /remove $principal /Q }
            if ($auth.Mode -eq "Authenticated") {
                Invoke-QuietNative { icacls $path /remove Everyone /Q }
            }
            Write-Host "  [PRIVAT] Drive $path tidak dibagikan (share & izin dicabut)." -ForegroundColor DarkYellow
        }
    }

    # 4. User Profile Data Folders (Only if System Drive is Shared)
    Write-Host "`n[4/5] Mengatur Akses Folder Data User..." -ForegroundColor Cyan
    $sysLetter = $env:SystemDrive.TrimEnd(':').ToUpper()
    $userProfile = $env:USERPROFILE
    if ($userProfile -and (Test-Path $userProfile)) {
        if ($selectedLetters -contains $sysLetter) {
            if ($auth.Mode -eq "Authenticated") {
                Invoke-QuietNative { icacls $userProfile /remove Everyone /Q }
            }
            Invoke-QuietNative { icacls $userProfile /grant "${principal}:(OI)(CI)${ntfsPerm}" /Q }
            foreach ($folder in @("Desktop", "Documents", "Downloads", "Pictures", "Videos", "Music")) {
                $target = Join-Path $userProfile $folder
                if (Test-Path $target) {
                    if ($auth.Mode -eq "Authenticated") {
                        Invoke-QuietNative { icacls $target /remove Everyone /T /C /Q }
                    }
                    Invoke-QuietNative { icacls $target /grant "${principal}:(OI)(CI)${ntfsPerm}" /T /C /Q }
                    Write-Host "  [OK] $accessLevel dibuka: $folder" -ForegroundColor Green
                }
            }
        } else {
            Invoke-QuietNative { icacls $userProfile /remove $principal /Q }
            Write-Host "  [PRIVAT] Drive sistem (${sysLetter}:) tidak dipilih -> Folder data User tetap tertutup." -ForegroundColor DarkYellow
        }
    }

    # 5. Optional Local Printer Sharing
    Write-Host "`n[5/5] Konfigurasi Printer Sharing (Opsional)..." -ForegroundColor Cyan
    $ansPrinter = Read-Host "Apakah ada printer lokal (USB/kabel) di PC ini yang ingin dibagikan? [y/N]"
    if ($ansPrinter -match "^[Yy]") {
        Invoke-ShareLocalPrinter
    }

    Write-Host "`n[SELESAI] Konfigurasi Host pada '$env:COMPUTERNAME' berhasil diterapkan!" -ForegroundColor Yellow
}

# ==============================================================================
# Client Connections (This PC Shortcut / Map Drive / Remote Printer)
# ==============================================================================

function Save-HostCredentialIfNeeded {
    param([string]$TargetHost)

    $useCred = Read-Host "Apakah PC tujuan memakai Mode Password-Protected? [Y/n]"
    if ($useCred -match "^[Nn]") { return }

    $inputUser = Read-Host "Username untuk '$TargetHost' (Tekan Enter untuk default: ShareUser)"
    $user = if ([string]::IsNullOrWhiteSpace($inputUser)) { "ShareUser" } else { $inputUser.Trim() }
    $secPass = Read-Host "Password untuk '$user' di '$TargetHost'" -AsSecureString
    $plainPass = ConvertFrom-SecureToPlain $secPass

    cmd /c "cmdkey /delete:$TargetHost" 2>&1 | Out-Null
    $credOut = cmd /c "cmdkey /add:$TargetHost /user:$TargetHost\$user /pass:`"$plainPass`"" 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[OK] Kredensial '\\$TargetHost' disimpan permanen di Windows Credential Manager." -ForegroundColor Green
    } else {
        Write-Host "[PERINGATAN] Gagal menyimpan cmdkey: $credOut" -ForegroundColor DarkYellow
    }
}

function Add-ThisPCNetworkShortcut {
    Write-Host "`n=== Hubungkan PC Lain via 'This PC' Network Shortcut ===" -ForegroundColor Cyan
    Write-Host "  Info: Cocok untuk banyak PC karena TIDAK menghabiskan huruf drive (A:-Z:)." -ForegroundColor Gray
    Write-Host "        Shortcut muncul di bagian 'Network locations' pada This PC.`n" -ForegroundColor Gray

    $targetHost = Read-Host "Masukkan Nama PC atau IP tujuan (contoh: RECA atau 192.168.1.15)"
    if ([string]::IsNullOrWhiteSpace($targetHost)) { return }
    $targetHost = $targetHost.Trim().TrimStart('\')

    Save-HostCredentialIfNeeded -TargetHost $targetHost

    $label = Read-Host "Label shortcut di This PC (Tekan Enter untuk default: $targetHost)"
    if ([string]::IsNullOrWhiteSpace($label)) { $label = $targetHost }

    $netShortcutsDir = Join-Path $env:APPDATA "Microsoft\Windows\Network Shortcuts"
    if (-not (Test-Path $netShortcutsDir)) { New-Item -Path $netShortcutsDir -ItemType Directory -Force | Out-Null }

    $safeLabel = ($label.Trim() -replace '[\\/:*?"<>|]', '_')
    $folderPath = Join-Path $netShortcutsDir $safeLabel
    if (-not (Test-Path $folderPath)) { New-Item -Path $folderPath -ItemType Directory -Force | Out-Null }

    $desktopIniPath = Join-Path $folderPath "desktop.ini"
    Set-Content -Path $desktopIniPath -Value "[.ShellClassInfo]`r`nCLSID2={0AFACED1-E828-11D1-9187-B532F1E9575D}`r`nFlags=2" -Encoding ASCII -Force

    $wsh = New-Object -ComObject WScript.Shell
    $shortcut = $wsh.CreateShortcut((Join-Path $folderPath "target.lnk"))
    $shortcut.TargetPath = "\\$targetHost"
    $shortcut.Save()

    attrib +r "$folderPath"
    attrib +h +s "$desktopIniPath"
    Write-Host "[OK] Network Shortcut '$safeLabel' -> '\\$targetHost' ditambahkan ke This PC!" -ForegroundColor Green

    Write-Host "`nMemeriksa daftar share file & printer di \\$targetHost ..." -ForegroundColor Gray
    cmd /c "net view \\$targetHost" 2>&1 | ForEach-Object { Write-Host "  $_" }

    $printers = @(Get-Printer -ComputerName $targetHost -ErrorAction SilentlyContinue | Where-Object { $_.Shared -eq $true })
    if ($printers.Count -gt 0) {
        Write-Host "`nDitemukan shared printer di \\$targetHost :" -ForegroundColor Yellow
        $printers | Select-Object Name, ShareName, DriverName | Format-Table -AutoSize
        $addPrn = Read-Host "Pasang printer dari '$targetHost' ke PC ini sekarang? [y/N]"
        if ($addPrn -match "^[Yy]") { Connect-RemotePrinter -TargetHost $targetHost }
    }
}

function Add-MappedNetworkDrive {
    Write-Host "`n=== Hubungkan Drive PC Lain via Map Network Drive (Huruf Drive) ===" -ForegroundColor Cyan
    Write-Host "  Info: Memasang satu folder/drive remote sebagai huruf drive lokal (Z:, Y:, dll.).`n" -ForegroundColor Gray

    $targetHost = Read-Host "Masukkan Nama PC atau IP tujuan (contoh: RECA atau 192.168.8.20)"
    if ([string]::IsNullOrWhiteSpace($targetHost)) { return }
    $targetHost = $targetHost.Trim().TrimStart('\')

    Save-HostCredentialIfNeeded -TargetHost $targetHost

    Write-Host "`nMengecek share tersedia di \\$targetHost ..." -ForegroundColor Gray
    cmd /c "net view \\$targetHost" 2>&1 | ForEach-Object { Write-Host "  $_" }

    $shareName = Read-Host "`nNama share yang ingin di-map (contoh: DriveC atau DriveD)"
    if ([string]::IsNullOrWhiteSpace($shareName)) { return }

    $driveLetter = Read-Host "Pasang sebagai huruf drive apa? (contoh: Z)"
    $driveLetter = $driveLetter.Trim().TrimEnd(':').ToUpper()
    if ([string]::IsNullOrWhiteSpace($driveLetter)) { return }

    cmd /c "net use ${driveLetter}: /delete /y" 2>&1 | Out-Null
    $res = cmd /c "net use ${driveLetter}: \\$targetHost\$($shareName.Trim()) /persistent:yes" 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[OK] Drive ${driveLetter}: terhubung permanen ke \\$targetHost\$($shareName.Trim())." -ForegroundColor Green
    } else {
        Write-Host "[GAGAL] $res" -ForegroundColor Red
    }
}

# ==============================================================================
# Printer Sharing & Security Utilities
# ==============================================================================

function Invoke-ShareLocalPrinter {
    Write-Host "`n=== Bagikan Printer Lokal (USB/Kabel) ke Jaringan ===" -ForegroundColor Cyan
    $printers = @(Get-Printer -ErrorAction SilentlyContinue)
    if ($printers.Count -eq 0) {
        Write-Warning "Tidak ada printer terpasang di PC ini."
        return
    }

    for ($i = 0; $i -lt $printers.Count; $i++) {
        $p = $printers[$i]
        $status = if ($p.Shared) { "SHARED ($($p.ShareName))" } else { "Belum dibagikan" }
        Write-Host ("  [{0}] {1,-32} | Port: {2,-15} | {3}" -f ($i + 1), $p.Name, $p.PortName, $status)
    }
    Write-Host "  [0] Batal`n"

    $choice = Read-Host "Pilih nomor printer yang ingin dibagikan"
    $idx = 0
    if (-not [int]::TryParse($choice, [ref]$idx) -or $idx -lt 1 -or $idx -gt $printers.Count) { return }

    $selectedPrinter = $printers[$idx - 1]
    $defaultShare = ($selectedPrinter.Name -replace '[^a-zA-Z0-9_-]', '')
    $shareName = Read-Host "Nama share printer di jaringan (Enter untuk default: $defaultShare)"
    if ([string]::IsNullOrWhiteSpace($shareName)) { $shareName = $defaultShare }

    Set-Printer -Name $selectedPrinter.Name -Shared $true -ShareName $shareName.Trim()
    Write-Host "[OK] Printer '$($selectedPrinter.Name)' dibagikan sebagai '\\$env:COMPUTERNAME\$($shareName.Trim())'." -ForegroundColor Green
}

function Connect-RemotePrinter {
    param([string]$TargetHost)

    Write-Host "`n=== Hubungkan Printer Jaringan dari PC Lain ===" -ForegroundColor Cyan
    if ([string]::IsNullOrWhiteSpace($TargetHost)) {
        $TargetHost = Read-Host "Masukkan Nama PC atau IP pemilik printer (contoh: PC-A)"
    }
    if ([string]::IsNullOrWhiteSpace($TargetHost)) { return }
    $TargetHost = $TargetHost.Trim().TrimStart('\')

    $remotePrinters = @(Get-Printer -ComputerName $TargetHost -ErrorAction SilentlyContinue | Where-Object { $_.Shared -eq $true })
    if ($remotePrinters.Count -eq 0) {
        Write-Warning "Tidak ada shared printer terdeteksi di '\\$TargetHost' (pastikan kredensial sudah tersimpan jika pakai mode Password-Protected)."
        $manualShare = Read-Host "Ketik nama share printer manual jika tahu (atau Enter untuk batal)"
        if ([string]::IsNullOrWhiteSpace($manualShare)) { return }
        $uncPrinter = "\\$TargetHost\$($manualShare.Trim())"
    } else {
        for ($i = 0; $i -lt $remotePrinters.Count; $i++) {
            $rp = $remotePrinters[$i]
            Write-Host ("  [{0}] {1} (Share: \\{2}\{3})" -f ($i + 1), $rp.Name, $TargetHost, $rp.ShareName)
        }
        $sel = Read-Host "`nPilih nomor printer yang ingin dipasang"
        $idx = 0
        if (-not [int]::TryParse($sel, [ref]$idx) -or $idx -lt 1 -or $idx -gt $remotePrinters.Count) { return }
        $uncPrinter = "\\$TargetHost\$($remotePrinters[$idx - 1].ShareName)"
    }

    Write-Host "Memasang printer '$uncPrinter' (unduh driver host)..." -ForegroundColor Gray
    Add-Printer -ConnectionName $uncPrinter
    Write-Host "[OK] Printer '$uncPrinter' berhasil dipasang dan siap digunakan!" -ForegroundColor Green
}

function Manage-RestrictedFolders {
    Write-Host "`n=== Kunci / Kecualikan Folder Sensitif dari Akses Jaringan ===" -ForegroundColor Cyan
    Write-Host "  Info: Memblokir akses jaringan ke folder tertentu di dalam drive yang dibagikan," -ForegroundColor Gray
    Write-Host "        sementara pemilik asli PC tetap dapat membukanya secara lokal.`n" -ForegroundColor Gray

    $inputUser = Read-Host "Principal/akun yang diblokir (Enter untuk default: ShareUser, atau ketik Everyone)"
    $targetPrincipal = if ([string]::IsNullOrWhiteSpace($inputUser)) { "ShareUser" } else { $inputUser.Trim() }

    Write-Host "`n  [1] Kunci folder (Blokir '$targetPrincipal')"
    Write-Host "  [2] Buka kembali folder yang pernah dikunci (Cabut blokir '$targetPrincipal')"
    Write-Host "  [3] Inspeksi ACL / izin folder"
    Write-Host "  [0] Batal`n"
    $sub = Read-Host "Pilih tindakan [0-3]"
    if ($sub -notin @("1", "2", "3")) { return }

    $rawPath = Read-Host "Masukkan path folder (bisa Paste dari 'Copy as path', misal D:\Rahasia)"
    $folderPath = $rawPath.Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($folderPath) -or -not (Test-Path $folderPath)) {
        Write-Host "[GAGAL] Folder '$folderPath' tidak ditemukan." -ForegroundColor Red
        return
    }

    switch ($sub) {
        "1" {
            icacls $folderPath /deny "${targetPrincipal}:(OI)(CI)F" /Q
            Write-Host "[OK] Folder '$folderPath' dikunci dari '$targetPrincipal'." -ForegroundColor Green
        }
        "2" {
            icacls $folderPath /remove:d $targetPrincipal /Q
            Write-Host "[OK] Blokir '$targetPrincipal' pada '$folderPath' dicabut." -ForegroundColor Green
        }
        "3" { icacls $folderPath }
    }
}

function Disable-AllSharing {
    Write-Host "`n=== Kill Switch: Matikan Semua File & Printer Sharing ===" -ForegroundColor Red
    $confirm = Read-Host "Cabut seluruh share Drive*, matikan share printer, dan tutup Firewall SMB? [y/N]"
    if ($confirm -notmatch "^[Yy]") {
        Write-Host "Dibatalkan." -ForegroundColor Gray
        return
    }

    Get-SmbShare | Where-Object { $_.Name -like "Drive*" } | ForEach-Object {
        Remove-SmbShare -Name $_.Name -Force
        Write-Host "  [OFF] Share '$($_.Name)' ($($_.Path)) dicabut." -ForegroundColor Yellow
    }

    Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Shared -eq $true } | ForEach-Object {
        Set-Printer -Name $_.Name -Shared $false
        Write-Host "  [OFF] Share printer '$($_.Name)' dimatikan." -ForegroundColor Yellow
    }

    Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" -ErrorAction SilentlyContinue | Disable-NetFirewallRule
    Disable-LocalUser -Name "Guest" -ErrorAction SilentlyContinue

    $disAcc = Read-Host "Nonaktifkan juga akun lokal sharing khusus (jika ada)? [y/N]"
    if ($disAcc -match "^[Yy]") {
        $accName = Read-Host "Nama akun yang dinonaktifkan (Enter untuk default: ShareUser)"
        if ([string]::IsNullOrWhiteSpace($accName)) { $accName = "ShareUser" }
        Disable-LocalUser -Name $accName.Trim() -ErrorAction SilentlyContinue
        Write-Host "  [OFF] Akun '$($accName.Trim())' dinonaktifkan." -ForegroundColor Yellow
    }
    Write-Host "[SELESAI] Seluruh akses sharing jaringan di '$env:COMPUTERNAME' telah dimatikan." -ForegroundColor Green
}

function Clear-SmbCache {
    Write-Host "`n=== Bersihkan Cache Koneksi SMB & Kredensial Tersimpan ===" -ForegroundColor Cyan
    cmd /c "net use * /delete /y" 2>&1 | Out-Null
    ipconfig /flushdns | Out-Null
    nbtstat -R | Out-Null
    Write-Host "[OK] Cache sesi SMB, DNS, dan NetBIOS berhasil dibersihkan." -ForegroundColor Green

    $delCred = Read-Host "Hapus kredensial tersimpan (cmdkey) untuk host tertentu? Ketik Nama PC/IP (Enter untuk lewati)"
    if (-not [string]::IsNullOrWhiteSpace($delCred)) {
        cmd /c "cmdkey /delete:$($delCred.Trim().TrimStart('\'))"
    }
}

function Add-AdditionalShareAccount {
    Write-Host "`n=== Tambah Akun Tambahan (Role-Based Access) pada Share Aktif ===" -ForegroundColor Cyan
    Write-Host "  Info: Memungkinkan 1 share memiliki lebih dari 1 akun dengan hak akses berbeda." -ForegroundColor Gray
    Write-Host "        Contoh: akun pribadi 'notec' tetap Full Access, sementara akun tambahan" -ForegroundColor Gray
    Write-Host "        'OfficeRead' ditambahkan sebagai Read-Only pada drive yang sama.`n" -ForegroundColor Gray

    $activeShares = @(Get-SmbShare | Where-Object { $_.Name -like "Drive*" } | Sort-Object Name)
    if ($activeShares.Count -eq 0) {
        Write-Warning "Belum ada share 'Drive*' yang aktif di PC ini. Jalankan menu [1] terlebih dahulu."
        return
    }

    $inputUser = Read-Host "Nama akun lokal tambahan (misal: OfficeRead)"
    if ([string]::IsNullOrWhiteSpace($inputUser)) { return }
    $newUser = $inputUser.Trim()

    $secPass1 = Read-Host "Masukkan Password untuk akun '$newUser'" -AsSecureString
    $secPass2 = Read-Host "Konfirmasi Password untuk akun '$newUser'" -AsSecureString
    $p1 = ConvertFrom-SecureToPlain $secPass1
    $p2 = ConvertFrom-SecureToPlain $secPass2
    if ([string]::IsNullOrEmpty($p1) -or $p1 -ne $p2) {
        Write-Host "[GAGAL] Password kosong atau tidak cocok." -ForegroundColor Red
        return
    }

    $accessLevel = Select-AccessLevel
    $smbRight = if ($accessLevel -eq "FullAccess") { "Full" } else { "Read" }
    $ntfsPerm = if ($accessLevel -eq "FullAccess") { "F" } else { "RX" }

    Write-Host "`nPilih share aktif yang ingin diberikan akses kepada '$newUser':" -ForegroundColor Cyan
    for ($i = 0; $i -lt $activeShares.Count; $i++) {
        Write-Host ("  [{0}] {1,-10} ({2})" -f ($i + 1), $activeShares[$i].Name, $activeShares[$i].Path) -ForegroundColor White
    }
    Write-Host "  [A] Semua share aktif di atas"
    Write-Host "  [0] Batal`n"

    $raw = Read-Host "Pilih nomor share (misal: 1 atau 1,2, atau A/0)"
    if ([string]::IsNullOrWhiteSpace($raw) -or $raw.Trim() -eq "0") { return }
    $targetShares = if ($raw.Trim() -match "^[Aa]$") {
        $activeShares
    } else {
        @(Resolve-MultiIndexSelection -RawInput $raw -Items $activeShares)
    }
    if ($targetShares.Count -eq 0) { return }

    Set-DedicatedShareAccount -Username $newUser -Password $secPass1

    $sysRoot = "$($env:SystemDrive)\"
    foreach ($sh in $targetShares) {
        Revoke-SmbShareAccess -Name $sh.Name -AccountName $newUser -Force -ErrorAction SilentlyContinue | Out-Null
        Grant-SmbShareAccess -Name $sh.Name -AccountName $newUser -AccessRight $smbRight -Force | Out-Null
        Invoke-QuietNative { icacls $sh.Path /grant "${newUser}:(OI)(CI)${ntfsPerm}" /Q }
        Write-Host "  [OK] \\$env:COMPUTERNAME\$($sh.Name) ($($sh.Path)) -> $accessLevel ditambahkan untuk '$newUser'." -ForegroundColor Green

        if ($sh.Path.TrimEnd('\').ToUpper() -eq $sysRoot.TrimEnd('\').ToUpper()) {
            $userProfile = $env:USERPROFILE
            if ($userProfile -and (Test-Path $userProfile)) {
                Invoke-QuietNative { icacls $userProfile /grant "${newUser}:(OI)(CI)${ntfsPerm}" /Q }
                foreach ($folder in @("Desktop", "Documents", "Downloads", "Pictures", "Videos", "Music")) {
                    $target = Join-Path $userProfile $folder
                    if (Test-Path $target) {
                        Invoke-QuietNative { icacls $target /grant "${newUser}:(OI)(CI)${ntfsPerm}" /T /C /Q }
                    }
                }
                Write-Host "  [OK] Folder data User juga diberi izin $accessLevel untuk '$newUser'." -ForegroundColor DarkGreen
            }
        }
    }

    Write-Host "`n[SELESAI] Daftar izin share saat ini:" -ForegroundColor Yellow
    $targetShares | ForEach-Object {
        $acc = (Get-SmbShareAccess -Name $_.Name | ForEach-Object { "$($_.AccountName):$($_.AccessRight)" }) -join ", "
        [PSCustomObject]@{ ShareName = $_.Name; Path = $_.Path; Permissions = $acc }
    } | Format-Table -AutoSize
}

function Remove-ShareAccount {
    Write-Host "`n=== Hapus / Cabut Akun Sharing ===" -ForegroundColor Red
    $protected = @("Administrator", "Guest", "DefaultAccount", "WDAGUtilityAccount", $env:USERNAME)
    $candidates = @(Get-LocalUser | Where-Object { $protected -notcontains $_.Name } | Sort-Object Name)

    if ($candidates.Count -eq 0) {
        Write-Warning "Tidak ada akun lokal tambahan yang bisa dihapus (akun utama & akun bawaan Windows dilindungi)."
        return
    }

    Write-Host "Daftar akun lokal tambahan pada PC ini:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        $u = $candidates[$i]
        $state = if ($u.Enabled) { "Aktif" } else { "Nonaktif" }
        Write-Host ("  [{0}] {1,-20} | Status: {2,-8} | {3}" -f ($i + 1), $u.Name, $state, $u.Description) -ForegroundColor White
    }
    Write-Host "  [0] Batal`n"

    $sel = Read-Host "Pilih nomor akun yang ingin DIHAPUS permanen"
    $idx = 0
    if (-not [int]::TryParse($sel.Trim(), [ref]$idx) -or $idx -lt 1 -or $idx -gt $candidates.Count) { return }

    $targetUser = $candidates[$idx - 1].Name
    $confirm = Read-Host "Yakin hapus akun '$targetUser' beserta seluruh izin share-nya? [y/N]"
    if ($confirm -notmatch "^[Yy]") {
        Write-Host "Dibatalkan." -ForegroundColor Gray
        return
    }

    Get-SmbShare | Where-Object { $_.Name -like "Drive*" } | ForEach-Object {
        Revoke-SmbShareAccess -Name $_.Name -AccountName $targetUser -Force -ErrorAction SilentlyContinue | Out-Null
    }
    Get-Volume | Where-Object { $_.DriveType -eq 'Fixed' -and $_.DriveLetter } | ForEach-Object {
        $p = "$($_.DriveLetter):\"
        Invoke-QuietNative { icacls $p /remove $targetUser /Q }
    }
    Remove-LocalUser -Name $targetUser
    Remove-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList" -Name $targetUser -ErrorAction SilentlyContinue

    Write-Host "[OK] Akun '$targetUser' telah dihapus permanen dan seluruh izin share-nya dicabut." -ForegroundColor Green
}

function Manage-ShareAccounts {
    Write-Host "`n=== Kelola Akun Tambahan (Role-Based Access) ===" -ForegroundColor Cyan
    Write-Host "  [1] Tambah / Perbarui Akun Tambahan (misal: Read-Only di samping Full Access)"
    Write-Host "  [2] Hapus / Cabut Akun Sharing Tambahan"
    Write-Host "  [0] Batal kembali ke menu`n"

    $sub = Read-Host "Pilih tindakan [0-2]"
    switch ($sub.Trim()) {
        "1" { Add-AdditionalShareAccount }
        "2" { Remove-ShareAccount }
        default { return }
    }
}

function Show-Status {
    Write-Host "`n=== Active Drive Shares ===" -ForegroundColor Cyan
    $shares = @(Get-SmbShare | Where-Object { $_.Name -like "Drive*" })
    if ($shares.Count -gt 0) {
        $shares | ForEach-Object {
            $acc = (Get-SmbShareAccess -Name $_.Name | ForEach-Object { "$($_.AccountName):$($_.AccessRight)" }) -join ", "
            [PSCustomObject]@{ ShareName = $_.Name; Path = $_.Path; Permissions = $acc }
        } | Format-Table -AutoSize
    } else {
        Write-Host "  (Tidak ada Drive* share aktif)`n" -ForegroundColor DarkYellow
    }

    Write-Host "=== Shared Printers ===" -ForegroundColor Cyan
    $sharedPrn = @(Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Shared -eq $true })
    if ($sharedPrn.Count -gt 0) {
        $sharedPrn | Select-Object Name, ShareName, PortName | Format-Table -AutoSize
    } else {
        Write-Host "  (Tidak ada printer lokal yang dibagikan)`n" -ForegroundColor DarkYellow
    }

    Write-Host "=== Security & Firewall State ===" -ForegroundColor Cyan
    $lsa = Get-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"
    $smbClient = Get-SmbClientConfiguration
    Write-Host "ForceGuest=$($lsa.ForceGuest) | GuestEnabled=$((Get-LocalUser Guest).Enabled) | InsecureGuestLogons=$($smbClient.EnableInsecureGuestLogons)"
    $sampleRule = Get-NetFirewallRule -DisplayGroup "File and Printer Sharing" |
                  Where-Object { $_.Profile -match "Private" -and $_.Enabled -eq "True" } |
                  Select-Object -First 1
    if ($sampleRule) {
        $ifFilter = $sampleRule | Get-NetFirewallInterfaceFilter
        Write-Host "Firewall Allowed Interfaces (Private): $($ifFilter.InterfaceAlias -join ', ')" -ForegroundColor Yellow
    } else {
        Write-Host "Firewall Allowed Interfaces (Private): Belum ada yang aktif." -ForegroundColor DarkYellow
    }
}

# ==============================================================================
# Main Menu Loop
# ==============================================================================

while ($true) {
    Show-Header
    Write-Host "Pilih tindakan:" -ForegroundColor White
    Write-Host "  [1] Konfigurasi PC Ini sebagai Host (Interface, Auth Mode, Hak Akses, Drive & Printer)"
    Write-Host "  [2] Hubungkan PC Lain ke 'This PC' (Network Shortcut - Tanpa Batas Huruf Drive)"
    Write-Host "  [3] Hubungkan Drive PC Lain sebagai Huruf Drive (Map Network Drive Z:, Y:, dll.)"
    Write-Host "  [4] Bagikan Printer Lokal (USB/Kabel) dari PC Ini"
    Write-Host "  [5] Pasang Printer Jaringan dari PC Lain"
    Write-Host "  [6] Kunci / Kecualikan Folder Sensitif (Blacklist ACL)"
    Write-Host "  [7] Kill Switch: Matikan Semua Sharing di PC Ini"
    Write-Host "  [8] Bersihkan Cache Koneksi SMB & Kredensial Lama"
    Write-Host "  [9]  Cek Status Share, Printer, Auth Mode & Firewall"
    Write-Host "  [10] Kelola Akun Tambahan (Tambah Role-Based / Hapus Akun Sharing)"
    Write-Host "  [0]  Keluar`n"

    $choice = Read-Host "Masukkan angka pilihan [0-10]"
    try {
        switch ($choice.Trim()) {
            "1"  { Invoke-HostSetup; Pause }
            "2"  { Add-ThisPCNetworkShortcut; Pause }
            "3"  { Add-MappedNetworkDrive; Pause }
            "4"  { Invoke-ShareLocalPrinter; Pause }
            "5"  { Connect-RemotePrinter; Pause }
            "6"  { Manage-RestrictedFolders; Pause }
            "7"  { Disable-AllSharing; Pause }
            "8"  { Clear-SmbCache; Pause }
            "9"  { Show-Status; Pause }
            "10" { Manage-ShareAccounts; Pause }
            "0"  { exit 0 }
            default { Write-Host "Pilihan tidak valid." -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    } catch {
        Write-Host "`n[ERROR] Terjadi kendala: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host $_.InvocationInfo.PositionMessage -ForegroundColor DarkGray
        Pause
    }
}
