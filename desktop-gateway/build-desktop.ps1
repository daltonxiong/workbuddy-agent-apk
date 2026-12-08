<#
.SYNOPSIS
  用「上游 73a7560 + 本目录补丁」编译桌面版 workbuddy2api 网关。

.DESCRIPTION
  手机端的网关是 workbuddy2api-panel 的 Go 源码交叉编译成 libwb2api.so（Android ELF），
  不能直接跑在桌面系统上。本脚本取一份**干净的**上游基线源码（默认工作区同级
  ..\workbuddy2api-panel），校验它停在 73a7560，复制到工作目录、按序打上 patches\*.patch，
  再 go build 出单文件 exe。

  全过程不改动 -SourceRoot 指向的仓库：所有改动都发生在 <OutDir>\src 的副本里。

.PARAMETER SourceRoot
  上游 workbuddy2api-panel 源码根（含 go.mod / cmd/server）。

.PARAMETER OutDir
  产物目录，默认 .\dist（exe + src 副本 + 构建日志）。

.PARAMETER ExpectedRev
  期望的基线提交前缀，默认 73a7560。基线不符时默认拒绝（-Force 可跳过校验，
  但补丁可能打不上或行为漂移）。

.EXAMPLE
  pwsh .\build-desktop.ps1

.EXAMPLE
  pwsh .\build-desktop.ps1 -SourceRoot D:\src\workbuddy2api-panel -OutDir .\dist -SkipTest
#>
[CmdletBinding()]
param(
    [string]$SourceRoot = "",
    [string]$OutDir = (Join-Path $PSScriptRoot 'dist'),
    [string]$ExpectedRev = '73a7560',
    [switch]$SkipTest,
    [switch]$Force,
    [string]$Goproxy = 'https://goproxy.cn,direct'
)

$ErrorActionPreference = 'Stop'
$patchDir = Join-Path $PSScriptRoot 'patches'

# ---- 1. 定位基线源码 ---------------------------------------------------------
if (-not $SourceRoot) {
    $candidates = @(
        (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'workbuddy2api-panel'), # 工作区同级仓库
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'workbuddy2api-panel')                       # 本仓库内放一份的兜底
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path (Join-Path $c 'cmd\server'))) { $SourceRoot = $c; break }
    }
}
if (-not $SourceRoot -or -not (Test-Path (Join-Path $SourceRoot 'cmd\server'))) {
    throw "没找到上游源码（缺 cmd/server）。请用 -SourceRoot <panel 仓库根> 指定，例如：pwsh .\build-desktop.ps1 -SourceRoot ..\..\workbuddy2api-panel"
}
$SourceRoot = (Resolve-Path $SourceRoot).Path

# ---- 2. 校验基线版本 ---------------------------------------------------------
$rev = ''
try { $rev = (& git -C $SourceRoot rev-parse --short HEAD 2>$null) } catch { }
if (-not $rev) {
    if (-not $Force) { throw "$SourceRoot 不是 git 仓库或拿不到 HEAD；无法校验基线。确认无误可加 -Force。" }
    Write-Warning '拿不到基线提交号（非 git 仓库），按 -Force 继续。'
}
elseif (-not $rev.StartsWith($ExpectedRev)) {
    if (-not $Force) {
        throw "基线是 $rev，期望 $ExpectedRev。补丁是针对 $ExpectedRev 写的，换基线可能打不上或行为漂移；确认无误可加 -Force。"
    }
    Write-Warning "基线 $rev != 期望 $ExpectedRev（-Force 继续）。"
}
else {
    Write-Host "基线校验通过：$SourceRoot @ $rev" -ForegroundColor Green
}
# 脏工作区提醒：补丁会套在"当前内容"上，未提交改动会让结果不可复现。
try {
    $dirty = (& git -C $SourceRoot status --porcelain 2>$null)
    if ($dirty -and -not $Force) {
        throw "$SourceRoot 有未提交改动，无法复现构建；先 stash/提交，或加 -Force 自行承担。"
    }
} catch { }

# ---- 3. 复制到工作目录并打补丁 ----------------------------------------------
$srcCopy = Join-Path $OutDir 'src'
if (Test-Path $srcCopy) { Remove-Item $srcCopy -Recurse -Force }
New-Item -ItemType Directory -Force $OutDir | Out-Null
Write-Host "复制基线到 $srcCopy …" -ForegroundColor Cyan
robocopy $SourceRoot $srcCopy /E /XD .git /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -gt 7) { throw "robocopy 失败（exit=$LASTEXITCODE）" }

# git apply 需要一个仓库上下文（补丁是 format-patch 生成的 a/ b/ 前缀格式）。
Push-Location $srcCopy
try {
    git init -q 2>&1 | Out-Null
    git add -A 2>&1 | Out-Null
    git -c user.email=build@local -c user.name=build commit -q -m "base $rev" 2>&1 | Out-Null

    $patches = Get-ChildItem $patchDir -Filter '*.patch' | Sort-Object Name
    if (-not $patches) { throw "patches 目录为空：$patchDir" }
    foreach ($p in $patches) {
        Write-Host "打补丁 $($p.Name)" -ForegroundColor Cyan
        $check = git apply --check $p.FullName 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "补丁打不上：$($p.Name)`n$check`n（基线不符或源码已被改动）"
        }
        git apply $p.FullName
        git add -A 2>&1 | Out-Null
        git -c user.email=build@local -c user.name=build commit -q -m "apply $($p.Name)" 2>&1 | Out-Null
    }

    # ---- 4. 测试 + 构建 ------------------------------------------------------
    $env:CGO_ENABLED = '0'
    if ($Goproxy) { $env:GOPROXY = $Goproxy }

    if (-not $SkipTest) {
        Write-Host 'go test ./...' -ForegroundColor Cyan
        go test ./... 2>&1 | Tee-Object -FilePath (Join-Path $OutDir 'test.log') | Select-String -Pattern '^(ok|FAIL|---)' | ForEach-Object { $_.Line }
        if ($LASTEXITCODE -ne 0) { throw "测试失败，详见 $(Join-Path $OutDir 'test.log')" }
    }

    # 两个产物：控制台版（脚本/服务托管用）+ 图形外壳版（双击即用，无黑窗口）。
    $exe = Join-Path $OutDir 'wb2api-panel.exe'
    Write-Host "构建 $exe（控制台模式）" -ForegroundColor Cyan
    go build -trimpath -o $exe ./cmd/server
    if ($LASTEXITCODE -ne 0) { throw 'go build（控制台版）失败' }

    $uiExe = Join-Path $OutDir 'wb2api-ui.exe'
    if ($IsWindows -or $env:OS -eq 'Windows_NT') {
        # exe 的**文件图标**需要资源对象（.syso）；窗口/托盘图标来自 go:embed 的 icon.ico，
        # 没有 rsrc 也能编，只是资源管理器里显示默认图标。
        $ico = Join-Path $srcCopy 'cmd\server\icon.ico'
        $syso = Join-Path $srcCopy 'cmd\server\rsrc_windows_amd64.syso'
        $rsrc = $null
        if (Get-Command rsrc -ErrorAction SilentlyContinue) {
            $rsrc = (Get-Command rsrc).Source
        } else {
            $oldBin = $env:GOBIN
            try {
                $env:GOBIN = Join-Path $OutDir 'tools'
                New-Item -ItemType Directory -Force $env:GOBIN | Out-Null
                go install github.com/akavel/rsrc@latest 2>$null | Out-Null
                $cand = Join-Path $env:GOBIN 'rsrc.exe'
                if (Test-Path $cand) { $rsrc = $cand }
            } catch { } finally { $env:GOBIN = $oldBin }
        }
        if ($rsrc -and (Test-Path $ico)) {
            Write-Host "生成图标资源：$syso" -ForegroundColor Cyan
            & $rsrc -ico $ico -o $syso
        } elseif (-not (Test-Path $ico)) {
            Write-Warning '缺少 cmd\server\icon.ico，跳过图标资源'
        } else {
            Write-Warning '没找到/装不上 rsrc：exe 文件图标用系统默认（窗口与托盘图标不受影响）'
        }

        Write-Host "构建 $uiExe（图形外壳：无控制台窗口）" -ForegroundColor Cyan
        # -H windowsgui：双击不出黑窗口；关窗只是收进托盘，网关子进程继续跑。
        go build -trimpath -ldflags '-H windowsgui' -o $uiExe ./cmd/server
        $uiOK = $LASTEXITCODE -eq 0
        # .syso 会参与该包所有平台的构建，用完即删，避免影响 GOOS=linux 交叉编译。
        if (Test-Path $syso) { Remove-Item $syso -Force }
        if (-not $uiOK) { throw 'go build（图形外壳版）失败' }
    }

    # 溯源：把基线提交 + 补丁清单记进构建产物说明（exe 内嵌 buildinfo 无 VCS 时不带这些）。
    $manifest = @(
        "baseline : $(if ($rev) { "$SourceRoot @ $rev" } else { $SourceRoot })"
        "patched  : $($patches.Name -join ', ')"
        "built_at : $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
        "go       : $(& go version)"
        "binary   : wb2api-panel.exe ($([math]::Round((Get-Item $exe).Length / 1MB, 1)) MB)"
        if (Test-Path $uiExe) { "ui       : wb2api-ui.exe ($([math]::Round((Get-Item $uiExe).Length / 1MB, 1)) MB)" }
    )
    $manifest | Set-Content -LiteralPath (Join-Path $OutDir 'BUILD-INFO.txt') -Encoding utf8
    $manifest | ForEach-Object { Write-Host "  $_" }
    Write-Host "完成：$exe" -ForegroundColor Green
    Write-Host "双击 $uiExe 即图形界面；或 pwsh .\verify-desktop.ps1 -LocalUrl ... -PhoneUrl ... 做契约比对" -ForegroundColor Green
}
finally {
    Pop-Location
}
