# Edge IE 模式永久站点移除脚本（小白版 v1.1）
# 功能：移除IE模式 + 信任区 + Edge弹出窗口 + IE弹出窗口阻止程序
# 注意：XML清空后自动移除Edge IE模式策略

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$SiteListDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$SiteListPath = Join-Path $SiteListDir "sitelist.xml"

function Show-Msg($msg, $icon) {
    [System.Windows.Forms.MessageBox]::Show($msg, "IE 模式站点管理", [System.Windows.Forms.MessageBoxButtons]::OK, $icon)
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# ===== 非管理员：弹输入框、移除IE弹出窗口阻止程序、然后提权 =====
if (-not $isAdmin) {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "移除 IE 模式站点"
    $form.Size = New-Object System.Drawing.Size(460, 180)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false

    $label = New-Object System.Windows.Forms.Label
    $label.Text = "请输入需要移除 IE 模式的网址："
    $label.Location = New-Object System.Drawing.Point(20, 20)
    $label.AutoSize = $true
    $form.Controls.Add($label)

    $textBox = New-Object System.Windows.Forms.TextBox
    $textBox.Location = New-Object System.Drawing.Point(20, 50)
    $textBox.Size = New-Object System.Drawing.Size(400, 23)
    $form.Controls.Add($textBox)

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = "移除"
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

    # ===== 提权前：移除 IE 弹出窗口阻止程序 =====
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
            }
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

$changes = @()
$xmlEmpty = $false

# ===== 1. 从 XML 移除 =====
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
            
            # 检查是否还有剩余站点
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

# ===== 2. XML 为空时，写入空文件到新路径，强制 Edge 重新读取 =====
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

# ===== 3. Edge 弹出窗口允许列表移除 =====
try {
    $popupPattern = "[*.]$hostname"
    $popupLocations = @(
        "HKCU:\SOFTWARE\Policies\Microsoft\Edge",
        "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
    )
    foreach ($loc in $popupLocations) {
        if (Test-Path $loc) {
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
        }
    }
} catch {
    Write-Host "Edge 弹出窗口移除失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ===== 4. 信任区移除 =====
try {
    $TrustedZoneKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap\Domains\$hostname"
    if (Test-Path $TrustedZoneKey) {
        Remove-Item -Path $TrustedZoneKey -Recurse -Force -ErrorAction Stop
        $changes += "信任区"
        Write-Host "信任区：已移除 $hostname" -ForegroundColor Green
    } else {
        Write-Host "信任区：未找到 $hostname" -ForegroundColor Yellow
    }
} catch {
    Write-Host "信任区移除失败: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ===== 5. 强制关闭 Edge =====
try {
    Get-Process -Name "msedge" -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 1
    Get-Process -Name "msedge" -ErrorAction SilentlyContinue | Stop-Process -Force
    Write-Host "已关闭所有 Edge 进程" -ForegroundColor Cyan
} catch { }

# ===== 完成 =====
if ($changes.Count -eq 0) {
    Show-Msg "未找到与 `"$hostname`" 相关的配置，无需移除。" "Information"
} else {
    $changeText = $changes -join "`n+ "
    if ($xmlEmpty) {
        $changeText += "`n`n站点列表已清空，Edge 启动后不再使用 IE 模式打开此站点。"
    }
    Show-Msg "移除完成！`n`n已移除：`n+ $changeText`n`nEdge 已关闭，重新打开后不再使用 IE 模式。" "Information"
}
