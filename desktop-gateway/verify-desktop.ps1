<#
.SYNOPSIS
  拿仍在运行的手机端网关当 oracle，比对桌面版（本补丁集构建）的接口契约。

.DESCRIPTION
  只做只读比对：不看凭证内容、不落盘导出文件，只比较
    - /healthz 的字段集合
    - 批量导出：状态码、Content-Disposition 文件名格式、X-Exported-Count / X-Skipped-Count、JSON 结构与键集合
    - 单账号导出：未知 uid 的 404 行为、已知 uid 的文件名格式与键集合
    - 面板前端：导出入口是否随静态资源下发
  任何一项不一致都会列出来并以 exit 1 结束，方便放进 CI 或本地回归。

.PARAMETER LocalUrl / LocalKey
  桌面版网关地址与 api_key（未设 api_key 时 LocalKey 留空）。

.PARAMETER PhoneUrl / PhoneKey
  手机端网关地址与 api_key（http://192.168.1.4:7863 这种）。

.EXAMPLE
  pwsh .\verify-desktop.ps1 -LocalUrl http://127.0.0.1:7863 -LocalKey abc `
                            -PhoneUrl http://192.168.1.4:7863 -PhoneKey def
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$LocalUrl,
    [string]$LocalKey = '',
    [Parameter(Mandatory = $true)][string]$PhoneUrl,
    [string]$PhoneKey = ''
)

$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.Generic.List[object]

function Add-Result([string]$name, $local, $phone) {
    $ok = ($local -ne $null -and $phone -ne $null -and "$local" -eq "$phone")
    $results.Add([pscustomobject]@{ Check = $name; Desktop = "$local"; Phone = "$phone"; Match = $(if ($ok) { 'OK' } else { 'DIFF' }) })
}

function Get-Json($url, $key, $path) {
    $h = @{}
    if ($key) { $h['Authorization'] = "Bearer $key" }
    $r = Invoke-WebRequest -Uri ($url.TrimEnd('/') + $path) -Headers $h -UseBasicParsing -TimeoutSec 20
    return @{ Raw = $r; Json = ($r.Content | ConvertFrom-Json) }
}

function Get-Status($url, $key, $path) {
    $h = @{}
    if ($key) { $h['Authorization'] = "Bearer $key" }
    try {
        $r = Invoke-WebRequest -Uri ($url.TrimEnd('/') + $path) -Headers $h -UseBasicParsing -TimeoutSec 20
        return @{ Status = [int]$r.StatusCode; Raw = $r }
    }
    catch {
        return @{ Status = [int]$_.Exception.Response.StatusCode.value__; Raw = $null }
    }
}

Write-Host "桌面版：$LocalUrl`n手机端：$PhoneUrl`n" -ForegroundColor Cyan

# ---- 1. /healthz 结构 ---------------------------------------------------------
$lh = Get-Json $LocalUrl $LocalKey '/healthz'
$ph = Get-Json $PhoneUrl $PhoneKey '/healthz'
Add-Result 'healthz 字段集合' (($lh.Json.PSObject.Properties.Name | Sort-Object) -join ',') (($ph.Json.PSObject.Properties.Name | Sort-Object) -join ',')
Add-Result 'healthz service 串' $lh.Json.service $ph.Json.service

# ---- 2. 批量导出契约 ---------------------------------------------------------
$le = Get-Status $LocalUrl $LocalKey '/panel/api/accounts/export'
$pe = Get-Status $PhoneUrl $PhoneKey '/panel/api/accounts/export'
Add-Result '批量导出 status' $le.Status $pe.Status

$lcd = [string]$le.Raw.Headers['Content-Disposition']
$pcd = [string]$pe.Raw.Headers['Content-Disposition']
$reName = 'filename="?workbuddy-accounts-\d{8}-\d{6}\.json"?'
Add-Result '批量导出文件名格式' ([bool]($lcd -match $reName)) ([bool]($pcd -match $reName))
Add-Result '批量导出有 X-Exported-Count' ([bool]$le.Raw.Headers['X-Exported-Count']) ([bool]$pe.Raw.Headers['X-Exported-Count'])
Add-Result '批量导出有 X-Skipped-Count' ([bool]$le.Raw.Headers['X-Skipped-Count']) ([bool]$pe.Raw.Headers['X-Skipped-Count'])

$la = @($le.Raw.Content | ConvertFrom-Json)
$pa = @($pe.Raw.Content | ConvertFrom-Json)
$lTop = (@($la[0].PSObject.Properties.Name) | Where-Object { $_ -ne 'device_token' } | Sort-Object) -join ','
$pTop = (@($pa[0].PSObject.Properties.Name) | Where-Object { $_ -ne 'device_token' } | Sort-Object) -join ','
Add-Result '批量导出元素顶层键（忽略可选 device_token）' $lTop $pTop
Add-Result '批量导出 auth 键' (($la[0].auth.PSObject.Properties.Name | Sort-Object) -join ',') (($pa[0].auth.PSObject.Properties.Name | Sort-Object) -join ',')
Add-Result '批量导出 account 键' (($la[0].account.PSObject.Properties.Name | Sort-Object) -join ',') (($pa[0].account.PSObject.Properties.Name | Sort-Object) -join ',')

# ---- 3. 单账号导出 -----------------------------------------------------------
$lu = @($la)[0].account.uid
$pu = @($pa)[0].account.uid
if ($lu -and $pu) {
    $ls = Get-Status $LocalUrl $LocalKey ("/panel/api/accounts/" + [uri]::EscapeDataString($lu) + '/export')
    $ps = Get-Status $PhoneUrl $PhoneKey ("/panel/api/accounts/" + [uri]::EscapeDataString($pu) + '/export')
    Add-Result '单账号导出 status' $ls.Status $ps.Status
    Add-Result '单账号文件名格式' `
        ([bool]([string]$ls.Raw.Headers['Content-Disposition'] -match 'filename="?workbuddy-[^"]+\.json"?')) `
        ([bool]([string]$ps.Raw.Headers['Content-Disposition'] -match 'filename="?workbuddy-[^"]+\.json"?'))
    $lo = $ls.Raw.Content | ConvertFrom-Json
    $po = $ps.Raw.Content | ConvertFrom-Json
    $loTop = (@($lo.PSObject.Properties.Name) | Where-Object { $_ -ne 'device_token' } | Sort-Object) -join ','
    $poTop = (@($po.PSObject.Properties.Name) | Where-Object { $_ -ne 'device_token' } | Sort-Object) -join ','
    Add-Result '单账号顶层键（忽略可选 device_token）' $loTop $poTop
}

# ---- 4. 未知 uid 的 404 行为 ---------------------------------------------------
$l404 = Get-Status $LocalUrl $LocalKey '/panel/api/accounts/__nope__/export'
$p404 = Get-Status $PhoneUrl $PhoneKey '/panel/api/accounts/__nope__/export'
Add-Result '未知 uid 导出 status' $l404.Status $p404.Status

# ---- 5. 前端入口 --------------------------------------------------------------
$lh2 = @{}
if ($LocalKey) { $lh2['Authorization'] = "Bearer $LocalKey" }
$lpage = (Invoke-WebRequest -Uri ($LocalUrl.TrimEnd('/') + '/panel/') -Headers $lh2 -UseBasicParsing -TimeoutSec 20).Content
$ljs = (Invoke-WebRequest -Uri ($LocalUrl.TrimEnd('/') + '/panel/app.js') -Headers $lh2 -UseBasicParsing -TimeoutSec 20).Content
Add-Result '桌面版面板有导出全部按钮' ([bool]($lpage -match 'btnExportAll')) $true
Add-Result '桌面版 app.js 有 download()' ([bool]($ljs -match 'async function download\(')) $true

# ---- 输出 --------------------------------------------------------------------
$results | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
$diff = @($results | Where-Object { $_.Match -ne 'OK' })
if ($diff.Count -eq 0) {
    Write-Host "全部 $($results.Count) 项一致 ✅" -ForegroundColor Green
    exit 0
}
Write-Host "$($diff.Count)/$($results.Count) 项不一致 ❌" -ForegroundColor Red
$diff | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
exit 1
