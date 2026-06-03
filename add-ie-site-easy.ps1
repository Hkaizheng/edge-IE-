# Edge IE 模式永久站点添加脚本（小白版 v5.0）
# 功能：IE模式 + 信任区 + Edge弹出窗口 + IE弹出窗口阻止程序
# 策略写入 HKLM（机器策略，Edge 可靠读取），带自动提权

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$SiteListDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$SiteListPath = Join-Path $SiteListDir "sitelist.xml"

function Show-Msg($msg, $icon) {
    [System.Windows.Forms.MessageBox]::Show($msg, "IE 模式站点管理", [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# ===== 非管理员：弹输入框、写IE弹出窗口阻止程序、然后提权 =====
if (-not $isAdmin) {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "添加 IE 模式站点"
    $form.Size = New-Object System.Drawing.Size(460, 180)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false

    $label = New-Object System.Windows.Forms.Label
    $label.Text = "请输入需要永久使用 IE 模式打开的网址："
    $label.Location = New-Object System.Drawing.Point(20, 20)
    $label.AutoSize = $true
    $form.Controls.Add($label)

    $textBox = New-Object System.Windows.Forms.TextBox
    $textBox.Location = New-Object System.Drawing.Point(20, 50)
    $textBox.Size = New-Object System.Drawing.Size(400, 23)
    $textBox.Text = "https://"
    $form.Controls.Add($textBox)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = "添加"
    $btnOk.Location = New-Object System.Drawing.Point(260, 90)
    $btnOk.Size = New-Object System.Drawing.Size(75, 30)
    $btnOk.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Controls.Add($btnOk)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = "取消"
    $btnCancel.Location = New-Object System.Drawing.Point(345, 90)
    $btnCancel.Size = New-Object System.Drawing.Size(75, 30)
    $btnCancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($btnCancel)

    $form.AcceptButton = $btnOk
    $form.CancelButton = $btnCancel

    $result = $form.ShowDialog()
    if ($result -ne [System.Windows.Forms.DialogResult]::OK) { exit }

    $rawUrl = $textBox.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($rawUrl)) {
        Show-Msg "网址不能为空，请重新运行。" "Error"
        exit 1
    }

    try { $uri = [System.Uri]$rawUrl } catch {
        try { $uri = [System.Uri]("https://$rawUrl") } catch {
            Show-Msg "无法识别网址格式：`n`"$rawUrl`"" "Error"
            exit 1
        }
    }
    $hostname = $uri.Host.ToLower()

    # ===== 提权前：写入 IE 弹出窗口阻止程序允许列表 =====
    try {
        $iePopupPath = "HKCU:\Software\Microsoft\Internet Explorer\New Windows"
        if (-not (Test-Path $iePopupPath)) {
            New-Item -Path $iePopupPath -Force | Out-Null
        }
        
        $allowBytes = [byte[]]@()
        try {
            $existing = (Get-ItemProperty -Path $iePopupPath -Name "Allow" -ErrorAction Stop).Allow
            if ($existing -is [byte[]]) { $allowBytes = $existing }
        } catch { }
        
        $existingDomains = @()
        $pos = 0
        while ($pos + 4 -le $allowBytes.Length) {
            $size = [BitConverter]::ToUInt32($allowBytes, $pos)
            $pos += 4
            if ($size -gt 0 -and ($pos + $size) -le $allowBytes.Length) {
                $strBytes = $allowBytes[$pos..($pos + $size - 1)]
                $domain = [Text.Encoding]::Unicode.GetString($strBytes).TrimEnd("`0")
                if ($domain.Length -gt 0) { $existingDomains += $domain }
                $pos += $size
            } else { break }
        }
        
        if ($existingDomains -notcontains $hostname) {
            $newDomainBytes = [Text.Encoding]::Unicode.GetBytes("$hostname`0")
            $sizeBytes = [BitConverter]::GetBytes([UInt32]$newDomainBytes.Length)
            
            $ms = New-Object System.IO.MemoryStream
            if ($allowBytes.Length -gt 0) { $ms.Write($allowBytes, 0, $allowBytes.Length) }
            $ms.Write($sizeBytes, 0, $sizeBytes.Length)
            $ms.Write($newDomainBytes, 0, $newDomainBytes.Length)
            $newAllowBytes = $ms.ToArray()
            $ms.Close()
            
            Set-ItemProperty -Path $iePopupPath -Name "Allow" -Value $newAllowBytes -Type Binary -Force
        }
    } catch { }

    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($rawUrl))
    Start-Process powershell -Verb RunAs -ArgumentList "-ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`" -EncodedUrl $encoded"
    exit
}

# ===== 管理员模式 =====
$rawUrl = ""
for ($i = 0; $i -lt $args.Count; $i++) {
    if ($args[$i] -eq "-EncodedUrl" -and $i+1 -lt $args.Count) {
        $rawUrl = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($args[$i+1]))
        break
    }
}

if ([string]::IsNullOrWhiteSpace($rawUrl)) {
    Show-Msg "未收到网址参数，请重新运行。" "Error"
    exit 1
}

try { $uri = [System.Uri]$rawUrl } catch {
    try { $uri = [System.Uri]("https://$rawUrl") } catch {
        Show-Msg "无法识别网址格式：`n`"$rawUrl`"" "Error"
        exit 1
    }
}
$hostname = $uri.Host.ToLower()

$EdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"

# ===== 1. 维护 XML =====
[xml]$xml = $null
if (Test-Path $SiteListPath) {
    $xml = [xml](Get-Content $SiteListPath -Encoding UTF8)
} else {
    $xml = [xml]@"
<?xml version="1.0" encoding="UTF-8"?>
<site-list version="1">
  <created-by>
    <tool>EdgeIEModeScript</tool>
    <date-created>$(Get-Date -Format 'yyyy-MM-dd')</date-created>
  </created-by>
</site-list>
"@
}

$exists = $xml.'site-list'.site | Where-Object { $_.url -eq $hostname }
if ($exists) {
    Show-Msg "`"$hostname`" 已经在列表中，无需重复添加。" "Warning"
} else {
    try {
        $site = $xml.CreateElement("site")
        $site.SetAttribute("url", $hostname)
        $cm = $xml.CreateElement("compat-mode")
        $cm.InnerText = "Default"
        $oi = $xml.CreateElement("open-in")
        $oi.InnerText = "IE11"
        $site.AppendChild($cm) | Out-Null
        $site.AppendChild($oi) | Out-Null
        $xml.'site-list'.AppendChild($site) | Out-Null
        $v = [int]$xml.'site-list'.GetAttribute("version")
        $xml.'site-list'.SetAttribute("version", ($v + 1).ToString())
        $xml.Save($SiteListPath)
    } catch {
        Show-Msg "写入站点列表失败：`n$($_.Exception.Message)" "Error"
        exit 1
    }
}

# ===== 2. 写入 Edge IE 模式策略 (HKLM + HKCU) =====
try {
    # HKLM (machine policy)
    if (-not (Test-Path $EdgePolicyKey)) {
        New-Item -Path $EdgePolicyKey -Force | Out-Null
    }
    Set-ItemProperty -Path $EdgePolicyKey -Name "InternetExplorerIntegrationLevel" -Value 1 -Type DWord -Force
    Set-ItemProperty -Path $EdgePolicyKey -Name "InternetExplorerIntegrationSiteList" -Value $SiteListPath -Type String -Force
    Set-ItemProperty -Path $EdgePolicyKey -Name "InternetExplorerIntegrationSiteListRefreshFrequency" -Value 0 -Type DWord -Force
    Write-Host "已写入 HKLM Edge 策略" -ForegroundColor Green

    # HKCU (user policy - 优先级更高，确保 Edge 实际读取)
    $EdgePolicyKeyHKCU = "HKCU:\SOFTWARE\Policies\Microsoft\Edge"
    if (-not (Test-Path $EdgePolicyKeyHKCU)) {
        New-Item -Path $EdgePolicyKeyHKCU -Force | Out-Null
    }
    Set-ItemProperty -Path $EdgePolicyKeyHKCU -Name "InternetExplorerIntegrationLevel" -Value 1 -Type DWord -Force
    Set-ItemProperty -Path $EdgePolicyKeyHKCU -Name "InternetExplorerIntegrationSiteList" -Value $SiteListPath -Type String -Force
    Set-ItemProperty -Path $EdgePolicyKeyHKCU -Name "InternetExplorerIntegrationSiteListRefreshFrequency" -Value 0 -Type DWord -Force
    Write-Host "已写入 HKCU Edge 策略" -ForegroundColor Green
} catch {
    Show-Msg "Edge 策略写入失败：`n$($_.Exception.Message)`n`n请以管理员身份运行此脚本。" "Error"
    exit 1
}

# ===== 3. Edge 弹出窗口允许列表 =====
try {
    $popupPattern = "[*.]$hostname"
    $popupExisting = @()
    try {
        $popupExisting = @(Get-ItemProperty -Path $EdgePolicyKey -Name "PopupsAllowedForUrls" -ErrorAction Stop).PopupsAllowedForUrls
    } catch { }
    
    if ($popupExisting -contains $popupPattern) {
        Write-Host "Edge 弹出窗口：$popupPattern 已在允许列表中" -ForegroundColor Yellow
    } else {
        $popupNew = @($popupExisting + $popupPattern | Where-Object { $_ -ne "" })
        Set-ItemProperty -Path $EdgePolicyKey -Name "PopupsAllowedForUrls" -Value $popupNew -Type MultiString -Force
        Write-Host "Edge 弹出窗口：已允许 $popupPattern" -ForegroundColor Green
    }
} catch {
    Write-Host "Edge 弹出窗口策略写入失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ===== 4. 信任区 =====
try {
    $TrustedZoneKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap\Domains\$hostname"
    if (-not (Test-Path $TrustedZoneKey)) {
        New-Item -Path $TrustedZoneKey -Force | Out-Null
    }
    Set-ItemProperty -Path $TrustedZoneKey -Name "https" -Value 2 -Type DWord -Force
    Set-ItemProperty -Path $TrustedZoneKey -Name "http"  -Value 2 -Type DWord -Force
    Write-Host "信任区：已添加 $hostname" -ForegroundColor Green
} catch {
    Show-Msg "信任区添加失败：`n$($_.Exception.Message)" "Warning"
}

# ===== 5. 清理空文件 + 确保策略指向主文件 =====
$emptyPath = Join-Path $SiteListDir "sitelist-empty.xml"
if (Test-Path $emptyPath) {
    Remove-Item -Path $emptyPath -Force
    Write-Host "已清理空站点列表文件" -ForegroundColor Cyan
}
foreach ($kp in @($EdgePolicyKey, $EdgePolicyKeyHKCU)) {
    if (Test-Path $kp) {
        Set-ItemProperty -Path $kp -Name "InternetExplorerIntegrationSiteList" -Value $SiteListPath -Type String -Force
    }
}

# 更新 Edge Preferences 站点列表缓存（无需"强制刷新"即可生效）
try {
    $prefsFile = "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Preferences"
    if (Test-Path $prefsFile) {
        $prefs = Get-Content $prefsFile -Encoding UTF8 -Raw | ConvertFrom-Json
        if (-not $prefs.dual_engine) {
            $prefs | Add-Member -MemberType NoteProperty -Name "dual_engine" -Value ([PSCustomObject]@{})
        }
        $cv = [int]$xml.'site-list'.GetAttribute("version")
        $uri = "file:///$($SiteListPath -replace '\\', '/')"
        $prefs.dual_engine.sitelist_has_enterprise_data = $true
        $prefs.dual_engine.sitelist_location = $uri
        $prefs.dual_engine.sitelist_version = "$cv"
        $prefs.dual_engine.sitelist_source = 1
        $json = $prefs | ConvertTo-Json -Depth 32
        [System.IO.File]::WriteAllText($prefsFile, $json, [System.Text.UTF8Encoding]::new($false))
        Write-Host "Edge 站点列表缓存：已更新" -ForegroundColor Green
    }
} catch {
    Write-Host "Edge 站点列表缓存更新失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ===== 6. 强制关闭 Edge =====
try {
    # 强制终止所有 Edge 进程（包括后台进程）
    Get-Process -Name "msedge" -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 2
    Get-Process -Name "msedge" -ErrorAction SilentlyContinue | Stop-Process -Force
    Write-Host "已关闭所有 Edge 进程" -ForegroundColor Cyan
} catch {
    Write-Host "关闭 Edge 进程时出现问题" -ForegroundColor Yellow
}

# ===== 完成 =====
Show-Msg "配置完成！已完成以下操作：`n`n+ IE 模式站点：$hostname`n+ Edge 弹出窗口：已允许`n+ IE 弹出窗口阻止程序：已允许`n+ 信任区：已添加`n`nEdge 已关闭，重新打开后生效。`n访问 edge://policy 可确认策略已加载。" "Information"
