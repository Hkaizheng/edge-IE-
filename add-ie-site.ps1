# Edge IE 模式永久站点添加脚本
# 用法: .\add-ie-site.ps1 "https://example.com"

param(
    [Parameter(Mandatory=$true, Position=0)]
    [string]$Url
)

$SiteListDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$SiteListPath = Join-Path $SiteListDir "sitelist.xml"
$EdgePolicyKey = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"

# 解析域名
try {
    $uri = [System.Uri]$Url
} catch {
    try { $uri = [System.Uri]("https://$Url") } catch {
        Write-Host "错误: 无法解析网址 '$Url'" -ForegroundColor Red
        exit 1
    }
}
$hostname = $uri.Host.ToLower()
Write-Host "目标域名: $hostname" -ForegroundColor Cyan

# 1. 维护站点列表 XML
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
    Write-Host "站点 '$hostname' 已在列表中，跳过。" -ForegroundColor Yellow
} else {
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
    Write-Host "已将 '$hostname' 添加到站点列表" -ForegroundColor Green
}

# 2. 配置 Edge 企业模式策略
if (-not (Test-Path $EdgePolicyKey)) {
    New-Item -Path $EdgePolicyKey -Force | Out-Null
}
Set-ItemProperty -Path $EdgePolicyKey -Name "InternetExplorerIntegrationLevel" -Value 1 -Type DWord
Set-ItemProperty -Path $EdgePolicyKey -Name "InternetExplorerIntegrationSiteList" -Value $SiteListPath -Type String
Set-ItemProperty -Path $EdgePolicyKey -Name "InternetExplorerIntegrationSiteListRefreshFrequency" -Value 0 -Type DWord
Write-Host "Edge 策略已指向: $SiteListPath" -ForegroundColor Green

# 同时写入 HKCU（用户策略优先级高，确保生效）
$EdgePolicyKeyHKCU = "HKCU:\SOFTWARE\Policies\Microsoft\Edge"
if (-not (Test-Path $EdgePolicyKeyHKCU)) {
    New-Item -Path $EdgePolicyKeyHKCU -Force | Out-Null
}
Set-ItemProperty -Path $EdgePolicyKeyHKCU -Name "InternetExplorerIntegrationLevel" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $EdgePolicyKeyHKCU -Name "InternetExplorerIntegrationSiteList" -Value $SiteListPath -Type String -Force
Set-ItemProperty -Path $EdgePolicyKeyHKCU -Name "InternetExplorerIntegrationSiteListRefreshFrequency" -Value 0 -Type DWord -Force
Write-Host "已写入 HKCU Edge 策略" -ForegroundColor Green

# 3. Edge 弹出窗口允许列表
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

# 4. IE 弹出窗口阻止程序允许列表（Internet 属性 -> 隐私 -> 弹出窗口阻止程序）
try {
    $ieRegKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey(
        "Software\Microsoft\Internet Explorer\New Windows", $true
    )
    if ($null -eq $ieRegKey) {
        $ieRegKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey(
            "Software\Microsoft\Internet Explorer\New Windows"
        )
    }
    
    $allowBytes = [byte[]]@()
    $rawValue = $ieRegKey.GetValue("Allow")
    if ($rawValue -ne $null -and $rawValue -is [byte[]]) {
        $allowBytes = $rawValue
    }
    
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
        } else {
            break
        }
    }
    
    if ($existingDomains -contains $hostname) {
        Write-Host "IE 弹出窗口阻止程序：$hostname 已在允许列表中" -ForegroundColor Yellow
    } else {
        $newDomainBytes = [Text.Encoding]::Unicode.GetBytes("$hostname`0")
        $sizeBytes = [BitConverter]::GetBytes([UInt32]$newDomainBytes.Length)
        
        $ms = New-Object System.IO.MemoryStream
        if ($allowBytes.Length -gt 0) {
            $ms.Write($allowBytes, 0, $allowBytes.Length)
        }
        $ms.Write($sizeBytes, 0, $sizeBytes.Length)
        $ms.Write($newDomainBytes, 0, $newDomainBytes.Length)
        $newAllowBytes = $ms.ToArray()
        $ms.Close()
        
        $ieRegKey.SetValue("Allow", $newAllowBytes, [Microsoft.Win32.RegistryValueKind]::Binary)
        Write-Host "IE 弹出窗口阻止程序：已允许 $hostname" -ForegroundColor Green
    }
    
    $ieRegKey.Close()
} catch {
    Write-Host "IE 弹出窗口阻止程序写入失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# 5. 添加信任区 (2 = Trusted Sites)
$TrustedZoneKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap\Domains\$hostname"
if (-not (Test-Path $TrustedZoneKey)) {
    New-Item -Path $TrustedZoneKey -Force | Out-Null
}
Set-ItemProperty -Path $TrustedZoneKey -Name "https" -Value 2 -Type DWord
Set-ItemProperty -Path $TrustedZoneKey -Name "http"  -Value 2 -Type DWord
Write-Host "已将 '$hostname' 添加到信任区" -ForegroundColor Green

# 6. 清理空文件，确保策略指向主文件
$emptyPath = Join-Path $SiteListDir "sitelist-empty.xml"
if (Test-Path $emptyPath) {
    Remove-Item -Path $emptyPath -Force
    Write-Host "已清理空站点列表文件" -ForegroundColor Cyan
}
$EdgePolicyKeyHKCU = "HKCU:\SOFTWARE\Policies\Microsoft\Edge"
foreach ($kp in @($EdgePolicyKey, $EdgePolicyKeyHKCU)) {
    if (Test-Path $kp) {
        Set-ItemProperty -Path $kp -Name "InternetExplorerIntegrationSiteList" -Value $SiteListPath -Type String -Force
    }
}

# 7. 更新 Edge Preferences 站点列表缓存（无需"强制刷新"即可生效）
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

# 完成
Write-Host "`n===== 完成 =====" -ForegroundColor Green
Write-Host "当前站点列表:"
$xml.'site-list'.site | ForEach-Object { Write-Host "  - $($_.url)  [IE 模式]" }
Write-Host "`n重启 Edge 后生效。访问 edge://compat/enterprise 确认。"

