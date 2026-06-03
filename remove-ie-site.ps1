# Edge IE 模式永久站点移除脚本（命令行版 v1.1）
# 用法: .\remove-ie-site.ps1 "https://example.com"

param(
    [Parameter(Mandatory=$true, Position=0)]
    [string]$Url
)

$SiteListDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$SiteListPath = Join-Path $SiteListDir "sitelist.xml"

try { $uri = [System.Uri]$Url } catch {
    try { $uri = [System.Uri]("https://$Url") } catch {
        Write-Host "错误: 无法解析网址 '$Url'" -ForegroundColor Red
        exit 1
    }
}
$hostname = $uri.Host.ToLower()
Write-Host "目标域名: $hostname" -ForegroundColor Cyan

$changes = @()
$xmlEmpty = $false

# 1. 从 XML 移除
if (Test-Path $SiteListPath) {
    try {
        $xml = [xml](Get-Content $SiteListPath -Encoding UTF8)
        $siteNode = $xml.'site-list'.site | Where-Object { $_.url -eq $hostname }
        if ($siteNode) {
            $siteNode.ParentNode.RemoveChild($siteNode) | Out-Null
            $v = [int]$xml.'site-list'.GetAttribute("version")
            $xml.'site-list'.SetAttribute("version", ($v + 1).ToString())
            $xml.Save($SiteListPath)
            $changes += "XML 站点列表"
            Write-Host "XML：已移除 $hostname" -ForegroundColor Green
            
            $remaining = @($xml.'site-list'.site | Where-Object { $true })
            if ($remaining.Count -eq 0) {
                $xmlEmpty = $true
                Write-Host "XML：已无剩余站点" -ForegroundColor Cyan
            }
        } else {
            Write-Host "XML：未找到 $hostname" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "XML 操作失败: $($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Write-Host "XML 文件不存在，跳过。" -ForegroundColor Yellow
}

# 2. XML 为空时，写入空文件到新路径，强制 Edge 重新读取
if ($xmlEmpty) {
    $emptyPath = Join-Path $SiteListDir "sitelist-empty.xml"
    try {
        $xml.Save($emptyPath)
        Write-Host "已创建空站点列表文件: $emptyPath" -ForegroundColor Green
    } catch {
        Write-Host "创建空文件失败: $($_.Exception.Message)" -ForegroundColor Yellow
    }
    $policyPaths = @(
        "HKCU:\SOFTWARE\Policies\Microsoft\Edge",
        "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
    )
    foreach ($pp in $policyPaths) {
        if (Test-Path $pp) {
            try {
                Set-ItemProperty -Path $pp -Name "InternetExplorerIntegrationSiteList" -Value $emptyPath -Type String -Force
                Write-Host "已更新 Edge 策略指向空文件 ($pp)" -ForegroundColor Green
            } catch {
                Write-Host "更新策略失败 ($pp): $($_.Exception.Message)" -ForegroundColor Yellow
            }
        }
    }
    $changes += "站点列表已清空"

    # 清除 Edge Preferences 中的站点列表缓存
    try {
        $prefsFile = "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Preferences"
        if (Test-Path $prefsFile) {
            $prefs = Get-Content $prefsFile -Encoding UTF8 -Raw | ConvertFrom-Json
            if ($prefs.dual_engine) {
                $prefs.dual_engine.sitelist_has_enterprise_data = $false
                $prefs.dual_engine.sitelist_location = ""
                $prefs.dual_engine.sitelist_version = ""
                $prefs.dual_engine.sitelist_source = 0
                $prefs | ConvertTo-Json -Depth 32 | Set-Content $prefsFile -Encoding UTF8
                Write-Host "Edge 站点列表缓存：已清除" -ForegroundColor Green
            }
        }
    } catch {
        Write-Host "Edge 站点列表缓存清除失败: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# 3. Edge 弹出窗口
$popupPattern = "[*.]$hostname"
$popupLocations = @(
    "HKCU:\SOFTWARE\Policies\Microsoft\Edge",
    "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
)
foreach ($loc in $popupLocations) {
    if (Test-Path $loc) {
        try {
            $popupExisting = @()
            try {
                $popupExisting = @(Get-ItemProperty -Path $loc -Name "PopupsAllowedForUrls" -ErrorAction Stop).PopupsAllowedForUrls
            } catch { }
            
            if ($popupExisting -contains $popupPattern) {
                $popupNew = @($popupExisting | Where-Object { $_ -ne $popupPattern -and $_ -ne "" })
                if ($popupNew.Count -gt 0) {
                    Set-ItemProperty -Path $loc -Name "PopupsAllowedForUrls" -Value $popupNew -Type MultiString -Force
                } else {
                    Remove-ItemProperty -Path $loc -Name "PopupsAllowedForUrls" -Force -ErrorAction SilentlyContinue
                }
                Write-Host "Edge 弹出窗口：已移除 ($loc)" -ForegroundColor Green
                $changes += "Edge 弹出窗口"
            }
        } catch {
            Write-Host "Edge 弹出窗口移除失败 ($loc): $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

# 4. IE 弹出窗口阻止程序
try {
    $iePopupPath = "HKCU:\Software\Microsoft\Internet Explorer\New Windows"
    if (Test-Path $iePopupPath) {
        $allowBytes = [byte[]]@()
        try {
            $existing = (Get-ItemProperty -Path $iePopupPath -Name "Allow" -ErrorAction Stop).Allow
            if ($existing -is [byte[]]) { $allowBytes = $existing }
        } catch { }
        
        if ($allowBytes.Length -gt 0) {
            $remainingDomains = @()
            $pos = 0
            while ($pos + 4 -le $allowBytes.Length) {
                $size = [BitConverter]::ToUInt32($allowBytes, $pos)
                $pos += 4
                if ($size -gt 0 -and ($pos + $size) -le $allowBytes.Length) {
                    $strBytes = $allowBytes[$pos..($pos + $size - 1)]
                    $domain = [Text.Encoding]::Unicode.GetString($strBytes).TrimEnd("`0")
                    if ($domain.Length -gt 0 -and $domain -ne $hostname) {
                        $remainingDomains += $domain
                    }
                    $pos += $size
                } else { break }
            }
            
            if ($remainingDomains.Count -gt 0) {
                $ms = New-Object System.IO.MemoryStream
                foreach ($d in $remainingDomains) {
                    $db = [Text.Encoding]::Unicode.GetBytes("$d`0")
                    $sb = [BitConverter]::GetBytes([UInt32]$db.Length)
                    $ms.Write($sb, 0, $sb.Length)
                    $ms.Write($db, 0, $db.Length)
                }
                $newBytes = $ms.ToArray()
                $ms.Close()
                Set-ItemProperty -Path $iePopupPath -Name "Allow" -Value $newBytes -Type Binary -Force
            } else {
                Remove-ItemProperty -Path $iePopupPath -Name "Allow" -Force -ErrorAction SilentlyContinue
            }
            $changes += "IE 弹出窗口阻止程序"
            Write-Host "IE 弹出窗口阻止程序：已移除" -ForegroundColor Green
        }
    }
} catch {
    Write-Host "IE 弹出窗口移除失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# 5. 信任区
try {
    $TrustedZoneKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap\Domains\$hostname"
    if (Test-Path $TrustedZoneKey) {
        Remove-Item -Path $TrustedZoneKey -Recurse -Force -ErrorAction Stop
        $changes += "信任区"
        Write-Host "信任区：已移除" -ForegroundColor Green
    } else {
        Write-Host "信任区：未找到" -ForegroundColor Yellow
    }
} catch {
    Write-Host "信任区移除失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# 完成
Write-Host "`n===== 完成 =====" -ForegroundColor Green
if ($changes.Count -eq 0) {
    Write-Host "未找到与 '$hostname' 相关的配置。" -ForegroundColor Yellow
} else {
    $changes | ForEach-Object { Write-Host "  + $_" -ForegroundColor Green }
}
if ($xmlEmpty) {
    Write-Host "`n站点列表已清空，Edge 启动后不再使用 IE 模式打开此站点。" -ForegroundColor Cyan
}
Write-Host "`n重启 Edge 后生效。"
