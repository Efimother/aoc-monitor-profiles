<#
  Профили монитора — приложение в трее с окном редактора.
  Монитор: AOC Q27G3XMN (DDC/CI по DisplayPort). Профили и список настроек — profiles.json рядом.

  Запуск в трее:    powershell.exe -NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File MonitorProfiles.ps1
  Сразу с окном:    ... -File MonitorProfiles.ps1 -ShowEditor   (повторный запуск открывает окно у уже работающей копии)
  Разово:           ... -File MonitorProfiles.ps1 -Apply "Ночь"
  Текущие значения: ... -File MonitorProfiles.ps1 -Dump
  Стресс-тест:      ... -File MonitorProfiles.ps1 -Stress 20

  Работает только в Windows PowerShell 5.1 (WinForms + Add-Type C# 5). Файл обязан быть в UTF-8 с BOM.
#>
param([string]$Apply, [switch]$Dump, [int]$Stress, [switch]$ShowEditor)

$ErrorActionPreference = 'Stop'
$Dir = $PSScriptRoot
$ProfilesPath = Join-Path $Dir 'profiles.json'
$StatePath = Join-Path $Dir 'state.json'
$LogPath = Join-Path $Dir 'monitor-profiles.log'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
if (-not ('MonProf.Ddc' -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -Path (Join-Path $Dir 'nvi2c.cs'), (Join-Path $Dir 'ddc.cs')
}

# Настройки AOC Q27G3XMN. Каждая прошла проверку «запись → чтение → возврат» (2026-11-22).
# code: '0xNN' — стандартный VCP, 'aoc:0xNN' — фирменная страница AOC (нужен канал NVIDIA I2C), 'dcb' — DCB Mode (флажки AOC 0x21–0x25).
# Названия значений сверены с таблицами AOC G-Menu 3.34 (Zeasn.Equipment.Entity.Lib.dll).
# Порядок = порядок записи. Режимы идут первыми: они сами меняют яркость, Shadow Control, Game Color, Overdrive.
$ConfigVersion = 4
$GrpMode = 'Режимы (меняют другие настройки, пишутся первыми)'
$GrpLum = 'Luminance — яркость'
$GrpColor = 'Color Setup — цвет'
$GrpGame = 'Game Setting — игра'
$GrpSound = 'Звук'
function New-Choices($pairs) { @(for ($i = 0; $i -lt $pairs.Count; $i += 2) { [ordered]@{ value = $pairs[$i]; label = $pairs[$i + 1] } }) }
$DefaultControls = @(
    [ordered]@{ key = 'dcr'; name = 'DCR'; code = 'aoc:0x13'; type = 'choice'; group = $GrpMode; choices = (New-Choices @(0, 'Off', 1, 'On')) }
    [ordered]@{ key = 'eco'; name = 'Eco Mode'; code = 'aoc:0x11'; type = 'choice'; group = $GrpMode; choices = (New-Choices @(0, 'Standard', 1, 'Text', 2, 'Internet', 3, 'Game', 4, 'Movie', 5, 'Sports', 6, 'Reading', 7, 'Uniformity')) }
    [ordered]@{ key = 'hdrMode'; name = 'HDR Mode'; code = 'aoc:0x52'; type = 'choice'; group = $GrpMode; choices = (New-Choices @(0, 'Off', 1, 'HDR Picture', 2, 'HDR Movie', 3, 'HDR Game')) }
    [ordered]@{ key = 'gameMode'; name = 'Game Mode'; code = '0xDC'; type = 'choice'; group = $GrpMode; choices = (New-Choices @(0, 'Off', 11, 'FPS', 12, 'RTS', 13, 'Racing', 14, 'Gamer 1', 15, 'Gamer 2', 16, 'Gamer 3')) }
    [ordered]@{ key = 'lowBlue'; name = 'LowBlue Mode'; code = 'aoc:0x59'; type = 'choice'; group = $GrpMode; choices = (New-Choices @(0, 'Off', 1, 'Multimedia', 2, 'Internet', 3, 'Office', 4, 'Reading')) }
    [ordered]@{ key = 'colorPreset'; name = 'Color Temp.'; code = '0x14'; type = 'choice'; group = $GrpMode; choices = (New-Choices @(5, 'Warm', 6, 'Normal', 8, 'Cool', 11, 'User')) }
    [ordered]@{ key = 'brightness'; name = 'Brightness — яркость'; code = '0x10'; type = 'range'; min = 0; max = 100; group = $GrpLum }
    [ordered]@{ key = 'contrast'; name = 'Contrast — контраст'; code = '0x12'; type = 'range'; min = 0; max = 100; group = $GrpLum }
    [ordered]@{ key = 'gamma'; name = 'Gamma'; code = 'aoc:0x12'; type = 'choice'; group = $GrpLum; choices = (New-Choices @(0, 'Gamma1', 1, 'Gamma2', 2, 'Gamma3')) }
    [ordered]@{ key = 'red'; name = 'Red'; code = '0x16'; type = 'range'; min = 0; max = 100; group = $GrpColor }
    [ordered]@{ key = 'green'; name = 'Green'; code = '0x18'; type = 'range'; min = 0; max = 100; group = $GrpColor }
    [ordered]@{ key = 'blue'; name = 'Blue'; code = '0x1A'; type = 'range'; min = 0; max = 100; group = $GrpColor }
    [ordered]@{ key = 'dcbMode'; name = 'DCB Mode'; code = 'dcb'; type = 'choice'; group = $GrpColor; choices = (New-Choices @(0, 'Off', 1, 'Full Enhance', 2, 'Nature Skin', 3, 'Sky-blue', 4, 'Green Field', 5, 'AutoDetect')) }
    [ordered]@{ key = 'blackRed'; name = 'Red — уровень чёрного'; code = '0x6C'; type = 'range'; min = 0; max = 100; group = $GrpColor }
    [ordered]@{ key = 'blackGreen'; name = 'Green — уровень чёрного'; code = '0x6E'; type = 'range'; min = 0; max = 100; group = $GrpColor }
    [ordered]@{ key = 'blackBlue'; name = 'Blue — уровень чёрного'; code = '0x70'; type = 'range'; min = 0; max = 100; group = $GrpColor }
    [ordered]@{ key = 'shadow'; name = 'Shadow Control'; code = 'aoc:0x58'; type = 'range'; min = 0; max = 100; step = 10; group = $GrpGame }
    [ordered]@{ key = 'gameColor'; name = 'Game Color'; code = 'aoc:0x57'; type = 'range'; min = 0; max = 20; group = $GrpGame }
    [ordered]@{ key = 'overdrive'; name = 'Overdrive'; code = 'aoc:0x51'; type = 'choice'; group = $GrpGame; choices = (New-Choices @(0, 'Off', 1, 'Weak', 2, 'Medium', 3, 'Strong')) }
    [ordered]@{ key = 'lowInputLag'; name = 'Low Input Lag'; code = 'aoc:0x55'; type = 'choice'; group = $GrpGame; choices = (New-Choices @(0, 'Off', 1, 'On')) }
    [ordered]@{ key = 'frameCounter'; name = 'Frame Counter'; code = 'aoc:0x5B'; type = 'choice'; group = $GrpGame; choices = (New-Choices @(0, 'Off', 1, 'Top right', 2, 'Bottom right', 3, 'Bottom left', 4, 'Top left')) }
    [ordered]@{ key = 'volume'; name = 'Volume — громкость'; code = '0x62'; type = 'range'; min = 0; max = 100; group = $GrpSound }
    [ordered]@{ key = 'mute'; name = 'Звук'; code = '0x8D'; type = 'choice'; group = $GrpSound; choices = (New-Choices @(2, 'Включён', 1, 'Выключен')) }
)
# Что опрашивает мастер поиска настроек: осмысленные стандартные коды и реальные элементы страницы AOC (опрос 2026-11-22).
$DefaultScanCodes = @('0x0B', '0x10', '0x12', '0x14', '0x16', '0x18', '0x1A', '0x1E', '0x30', '0x60', '0x62', '0x68', '0x6C', '0x6E', '0x70', '0x86', '0x8D', '0xA8', '0xAA', '0xB4', '0xB6', '0xCA', '0xCC', '0xD6', '0xDA', '0xDC', '0xE6', '0xE9') +
    @(0x11, 0x12, 0x13) + @(0x20..0x2F) + @(0x51, 0x52, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5B) | ForEach-Object { if ($_ -is [int]) { 'aoc:0x{0:X2}' -f $_ } else { $_ } }
$HelpText = 'Профили удобнее править в окне приложения (клик по иконке в трее). settings — значения настроек по ключам из controls. Горячие клавиши: Ctrl/Alt/Shift + клавиша.'

# Строка кода из конфига -> числовой идентификатор (0x100 + N для страницы AOC) и обратно
function ConvertTo-CodeId([string]$code) { if ($code -eq 'dcb') { 0x200 } elseif ($code -like 'aoc:*') { 0x100 + [Convert]::ToInt32($code.Substring(4), 16) } else { [Convert]::ToInt32($code, 16) } }
function ConvertFrom-CodeId([int]$id) { if ($id -eq 0x200) { 'dcb' } elseif ($id -ge 0x100) { 'aoc:0x{0:X2}' -f ($id -band 0xFF) } else { '0x{0:X2}' -f $id } }

function Write-Log($msg) { try { Add-Content -Path $LogPath -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $msg) -Encoding UTF8 } catch {} }

function Save-Config($cfg) {
    $json = $cfg | ConvertTo-Json -Depth 8
    # PowerShell 5.1 пишет кириллицу как \uXXXX — возвращаем читаемый вид
    $json = [regex]::Replace($json, '\\u([0-9a-fA-F]{4})', { param($m) $c = [Convert]::ToInt32($m.Groups[1].Value, 16); if ($c -ge 0x80) { [string][char]$c } else { $m.Value } })
    Set-Content $ProfilesPath $json -Encoding UTF8
}

function Read-Config {
    $cfg = Get-Content $ProfilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $cfg.controls -or [int]$cfg.configVersion -lt $ConfigVersion) {
        # обновление формата: новый список настроек; найденные мастером (ключ vcp…/aoc…) сохраняем
        $custom = @($cfg.controls | Where-Object { $_ -and ($_.key -like 'vcp*' -or $_.key -like 'aoc*') })
        $out = [ordered]@{ _help = $HelpText; configVersion = $ConfigVersion; cycleHotkey = $cfg.cycleHotkey; profiles = @($cfg.profiles); controls = @($DefaultControls) + $custom; scanCodes = @($DefaultScanCodes) }
        Save-Config $out
        $cfg = Get-Content $ProfilesPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    return $cfg
}

# Профиль -> два массива (коды VCP, значения) в порядке списка настроек
function Get-ProfileVcp($p, $controls) {
    $codes = New-Object System.Collections.Generic.List[int]
    $vals = New-Object System.Collections.Generic.List[uint32]
    foreach ($c in @($controls)) {
        $v = $p.settings.($c.key)
        if ($null -ne $v) { $codes.Add((ConvertTo-CodeId $c.code)); $vals.Add([uint32]$v) }
    }
    return @{ Codes = $codes.ToArray(); Vals = $vals.ToArray() }
}

# Читает с монитора значения всех настроек из списка
function Read-MonitorSettings($controls) {
    $s = [ordered]@{}
    foreach ($c in @($controls)) {
        $v = [MonProf.Ddc]::GetRaw((ConvertTo-CodeId $c.code), 10)
        if ($v) { $s[$c.key] = [int]$v[0] }
    }
    return $s
}

# Названия настроек, которые монитор не принял (по отчёту вида "V10:w1 A58:FAIL6")
function Get-FailedNames([string]$detail, $controls) {
    $names = @()
    foreach ($m in [regex]::Matches($detail, '([AVD])([0-9A-F]{2}):FAIL')) {
        $id = [Convert]::ToInt32($m.Groups[2].Value, 16); if ($m.Groups[1].Value -eq 'A') { $id += 0x100 } elseif ($m.Groups[1].Value -eq 'D') { $id += 0x200 }
        $c = @($controls) | Where-Object { (ConvertTo-CodeId $_.code) -eq $id } | Select-Object -First 1
        $names += $(if ($c) { ($c.name -split ' — ')[0] } else { $m.Groups[1].Value + $m.Groups[2].Value })
    }
    return $names
}

# ---------- CLI-режимы ----------
if ($Dump) { "Канал: $([MonProf.Ddc]::Channel)"; Read-MonitorSettings (Read-Config).controls | ConvertTo-Json; return }
if ($Apply) {
    $cfg = Read-Config
    $p = $cfg.profiles | Where-Object name -eq $Apply | Select-Object -First 1
    if (-not $p) { Write-Error "Профиль '$Apply' не найден"; return }
    $v = Get-ProfileVcp $p $cfg.controls
    $r = [MonProf.Ddc]::ApplyVerified($v.Codes, $v.Vals)
    $q = [MonProf.Ddc]::Reconcile($v.Codes, $v.Vals)   # как в трее: досверка и в конце толчок Shadow Control
    "{0}: {1} за {2} мс [{3}]  досверка {4} мс [{5}]" -f $Apply, $(if ($r.Ok -and $q.Ok) { 'OK' } else { 'НЕ ПРИМЕНЁН' }), $r.Ms, $r.Detail, $q.Ms, $q.Detail
    return
}
if ($Stress -gt 0) {
    $cfg = Read-Config; $list = @($cfg.profiles); $bad = 0; $times = @()
    for ($i = 0; $i -lt $Stress; $i++) {
        $p = $list[$i % $list.Count]; $v = Get-ProfileVcp $p $cfg.controls
        $r = [MonProf.Ddc]::ApplyVerified($v.Codes, $v.Vals)
        $q = [MonProf.Ddc]::Reconcile($v.Codes, $v.Vals)   # в трее идёт в фоне, уже после плашки «применён»
        if (-not ($r.Ok -and $q.Ok)) { $bad++ }; $times += $r.Ms
        "{0,2}. {1,-8} {2} {3,5} мс [{4}]  досверка {5} мс [{6}]" -f ($i + 1), $p.name, $(if ($r.Ok) { 'OK  ' } else { 'FAIL' }), $r.Ms, $r.Detail, $q.Ms, $q.Detail
    }
    "ИТОГО: сбоев $bad из $Stress; среднее {0:N0} мс, максимум {1} мс" -f ($times | Measure-Object -Average).Average, ($times | Measure-Object -Maximum).Maximum
    return
}

# ---------- Трей ----------
$openSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\AocMonitorProfilesOpen')
$mutex = New-Object System.Threading.Mutex($false, 'Local\AocMonitorProfiles')
if (-not $mutex.WaitOne(0)) { [void]$openSignal.Set(); return }   # уже запущено — просим ту копию открыть окно

[void][MonProf.Ddc]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()

function New-TrayIcon([string]$letter) {
    $bmp = New-Object System.Drawing.Bitmap 32, 32
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(40, 120, 220))), 1, 3, 30, 21)
    $g.FillRectangle([System.Drawing.Brushes]::White, 12, 25, 8, 3)
    $g.FillRectangle([System.Drawing.Brushes]::White, 8, 28, 16, 3)
    $font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat; $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
    $g.DrawString($letter, $font, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF 1, 3, 30, 21), $sf)
    $g.Dispose()
    return [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}

function ConvertTo-Hotkey([string]$text) {
    if (-not $text) { return $null }
    $mods = 0; $vk = $null
    try {
        foreach ($part in ($text -split '\+') | ForEach-Object { $_.Trim() }) {
            switch -Regex ($part) {
                '^(Ctrl|Control)$' { $mods = $mods -bor 2; continue }
                '^Alt$' { $mods = $mods -bor 1; continue }
                '^Shift$' { $mods = $mods -bor 4; continue }
                '^Win$' { $mods = $mods -bor 8; continue }
                '^\d$' { $vk = [int][System.Windows.Forms.Keys]"D$part"; continue }
                default { $vk = [int][System.Windows.Forms.Keys]$part }
            }
        }
    } catch { return $null }
    if ($null -eq $vk) { return $null }
    return @{ Mods = [uint32]$mods; Vk = [uint32]$vk }
}

$script:Config = $null
$script:Current = $null     # последний подтверждённый профиль
$script:Requested = $null   # последний запрошенный (может ещё применяться)
$script:Hotkeys = $null
$script:HotkeyMap = @{}
$script:Editor = $null
$tray = New-Object System.Windows.Forms.NotifyIcon
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$tray.ContextMenuStrip = $menu
$osd = New-Object MonProf.Osd
$applier = New-Object MonProf.Applier

function Set-TrayState {
    $name = if ($script:Current) { $script:Current } else { '—' }
    $text = "Монитор: $name"
    $tray.Text = $text.Substring(0, [Math]::Min(63, $text.Length))
    $old = $tray.Icon
    $tray.Icon = New-TrayIcon ($name.Substring(0, 1).ToUpper())
    if ($old) { $old.Dispose() }
    foreach ($item in $menu.Items) { if ($item.Tag -is [string] -and $item.Tag -ne '') { $item.Checked = ($item.Tag -eq $script:Current) } }
}

# Мгновенно показывает плашку и отдаёт работу фоновому потоку. Результат придёт в обработчик Finished.
function Switch-Profile($p) {
    $script:Requested = [string]$p.name
    $osd.ShowMessage("Применяю: $($p.name)…", 0, 0)
    $v = Get-ProfileVcp $p $script:Config.controls
    $applier.Request([string]$p.name, $v.Codes, $v.Vals)
}

$applier.add_Finished({
        param($name, $ok, $detail, $ms)
        if ($name -eq '__preview') {   # предпросмотр из окна редактора: без плашки
            if ($script:EdStatus) { $script:EdStatus.Text = if ($ok) { "На мониторе: применено за $ms мс" } else { 'Монитор не принял: ' + ((Get-FailedNames $detail $script:EdControls) -join ', ') + ' — мешает включённый режим' } }
            return
        }
        Write-Log ("Профиль '{0}': {1} за {2} мс [{3}]" -f $name, $(if ($ok) { 'OK' } else { 'СБОЙ' }), $ms, $detail)
        if ($ok) { $script:Current = $name }
        if ($name -ne $script:Requested) { return }   # уже запрошен другой профиль — плашку покажет он
        if ($ok) {
            try { @{ current = $name } | ConvertTo-Json | Set-Content $StatePath -Encoding UTF8 } catch {}
            Set-TrayState
            $osd.ShowMessage("$name — применён", 1, 1300)
        }
        else {
            $bad = @(Get-FailedNames $detail $script:Config.controls)
            $what = if ($bad.Count) { ($bad | Select-Object -First 3) -join ', ' } else { 'нет ответа' }
            $osd.ShowMessage("$name — частично. Не принято: $what", 2, 4500)
        }
    })
$applier.add_Reconciled({ param($name, $detail) if ($name -ne '__preview') { Write-Log "Досверка '$name': $detail" } })

function Switch-Next {
    $list = @($script:Config.profiles)
    if ($list.Count -eq 0) { return }
    $from = if ($script:Requested) { $script:Requested } else { $script:Current }
    $idx = -1
    for ($i = 0; $i -lt $list.Count; $i++) { if ($list[$i].name -eq $from) { $idx = $i } }
    Switch-Profile $list[($idx + 1) % $list.Count]
}

function Unregister-Hotkeys { if ($script:Hotkeys) { $script:Hotkeys.Dispose(); $script:Hotkeys = $null } }

function Register-Hotkeys {
    Unregister-Hotkeys
    $script:Hotkeys = New-Object MonProf.HotkeyWindow
    $script:HotkeyMap = @{}
    $failed = @()
    $id = 1
    foreach ($p in @($script:Config.profiles)) {
        if ($p.hotkey) {
            $hk = ConvertTo-Hotkey $p.hotkey
            if ($hk -and $script:Hotkeys.Register($id, $hk.Mods, $hk.Vk)) { $script:HotkeyMap[$id] = $p } else { $failed += $p.hotkey }
        }
        $id++
    }
    if ($script:Config.cycleHotkey) {
        $cyc = ConvertTo-Hotkey $script:Config.cycleHotkey
        if ($cyc -and $script:Hotkeys.Register(999, $cyc.Mods, $cyc.Vk)) { $script:HotkeyMap[999] = 'next' } else { $failed += $script:Config.cycleHotkey }
    }
    $script:Hotkeys.add_Pressed({
            param($hid)
            $target = $script:HotkeyMap[[int]$hid]
            if ($target -eq 'next') { Switch-Next } elseif ($target) { Switch-Profile $target }
        })
    return $failed
}

function Initialize-App {
    $script:Config = Read-Config
    $failed = @(Register-Hotkeys)

    $menu.Items.Clear()
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem 'Настройки и профили…'; $mi.Font = New-Object System.Drawing.Font($mi.Font, [System.Drawing.FontStyle]::Bold)
    $mi.add_Click({ Show-Editor }); [void]$menu.Items.Add($mi)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    foreach ($p in @($script:Config.profiles)) {
        $label = if ($p.hotkey) { "$($p.name)`t$($p.hotkey)" } else { $p.name }
        $item = New-Object System.Windows.Forms.ToolStripMenuItem $label
        $item.Tag = [string]$p.name
        $item.add_Click({ param($s, $e) $pp = $script:Config.profiles | Where-Object name -eq $s.Tag | Select-Object -First 1; if ($pp) { Switch-Profile $pp } })
        [void]$menu.Items.Add($item)
    }
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem "Следующий профиль`t$($script:Config.cycleHotkey)"; $mi.add_Click({ Switch-Next }); [void]$menu.Items.Add($mi)
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem 'Выход'; $mi.add_Click({ [System.Windows.Forms.Application]::Exit() }); [void]$menu.Items.Add($mi)

    Set-TrayState
    if ($failed.Count) {
        $osd.ShowMessage("Клавиши заняты или заданы неверно: $($failed -join ', ')", 2, 5000)
        Write-Log "Не зарегистрированы: $($failed -join ', ')"
    }
}

# =====================================================================
#                          ОКНО РЕДАКТОРА
# =====================================================================
$script:EdControls = @()     # список настроек (из конфига)
$script:EdProfiles = $null   # редактируемые профили: @{ name; hotkey; settings = [ordered] }
$script:EdIndex = -1
$script:EdLoading = $false
$script:EdDirty = $false
$script:EdQuiet = $false
$script:EdRows = @{}
$script:EdStatus = $null
$script:EdUi = @{}

function New-Ui([string]$type, [System.Collections.IDictionary]$props) {
    $c = New-Object "System.Windows.Forms.$type"
    foreach ($k in $props.Keys) { $c.$k = $props[$k] }
    return $c
}
function P([int]$x, [int]$y) { New-Object System.Drawing.Point $x, $y }
function Z([int]$w, [int]$h) { New-Object System.Drawing.Size $w, $h }

function Ed-Selected { if ($script:EdIndex -ge 0 -and $script:EdIndex -lt $script:EdProfiles.Count) { $script:EdProfiles[$script:EdIndex] } }

# Значение настройки из строки окна
function Ed-RowValue($c) {
    $row = $script:EdRows[$c.key]
    if ($c.type -eq 'choice') { $i = [Math]::Max(0, $row.Combo.SelectedIndex); return [int]@($c.choices)[$i].value }
    return [int]$row.Track.Value
}

# Окно -> модель выбранного профиля
function Ed-Store {
    $p = Ed-Selected; if (-not $p) { return }
    $p.name = $script:EdUi.Name.Text.Trim()
    $p.hotkey = $script:EdUi.Hotkey.Text
    $s = [ordered]@{}
    foreach ($c in $script:EdControls) { if ($script:EdRows[$c.key].Check.Checked) { $s[$c.key] = Ed-RowValue $c } }
    $p.settings = $s
}

function Ed-SetRow($c, $value) {
    $row = $script:EdRows[$c.key]
    if ($c.type -eq 'choice') {
        $idx = 0; $list = @($c.choices)
        for ($i = 0; $i -lt $list.Count; $i++) { if ([int]$list[$i].value -eq [int]$value) { $idx = $i } }
        $row.Combo.SelectedIndex = $idx
    }
    else {
        $v = [Math]::Max([int]$c.min, [Math]::Min([int]$c.max, [int]$value))
        $row.Track.Value = $v; $row.Num.Value = $v
    }
}

function Ed-EnableRow($c) {
    $row = $script:EdRows[$c.key]; $on = $row.Check.Checked
    if ($row.Track) { $row.Track.Enabled = $on; $row.Num.Enabled = $on }
    if ($row.Combo) { $row.Combo.Enabled = $on }
}

# Модель -> окно
function Ed-Load([int]$i) {
    $script:EdLoading = $true
    try {
        $script:EdIndex = $i
        $p = Ed-Selected
        $script:EdUi.Name.Text = $p.name
        $script:EdUi.Hotkey.Text = $p.hotkey
        foreach ($c in $script:EdControls) {
            $row = $script:EdRows[$c.key]
            $has = $p.settings.Contains($c.key)
            $row.Check.Checked = $has
            if ($has) { Ed-SetRow $c $p.settings[$c.key] }
            Ed-EnableRow $c
        }
    }
    finally { $script:EdLoading = $false }
    Ed-Preview
}

function Ed-Preview {
    if ($script:EdLoading -or $script:EdQuiet -or -not $script:EdUi.Live.Checked) { return }
    $p = Ed-Selected; if (-not $p) { return }
    $v = Get-ProfileVcp $p $script:EdControls
    if ($v.Codes.Count -gt 0) { $script:EdStatus.Text = 'Отправляю на монитор…'; $applier.Request('__preview', $v.Codes, $v.Vals) }
}

# Любое изменение в правой части окна
function Ed-Changed {
    if ($script:EdLoading) { return }
    Ed-Store
    $script:EdDirty = $true
    $p = Ed-Selected
    if ($p -and $script:EdUi.List.Items[$script:EdIndex] -ne $p.name) {
        $script:EdLoading = $true
        try { $script:EdUi.List.Items[$script:EdIndex] = $(if ($p.name) { $p.name } else { '(без названия)' }) } finally { $script:EdLoading = $false }
    }
    Ed-Preview
}

function Ed-RefreshList([int]$select) {
    $script:EdLoading = $true
    try {
        $script:EdUi.List.Items.Clear()
        foreach ($p in $script:EdProfiles) { [void]$script:EdUi.List.Items.Add($p.name) }
        $script:EdUi.List.SelectedIndex = $select
    }
    finally { $script:EdLoading = $false }
    Ed-Load $select
}

function Ed-UniqueName([string]$base) {
    $name = $base; $n = 2
    while ($script:EdProfiles | Where-Object { $_.name -eq $name }) { $name = "$base $n"; $n++ }
    return $name
}

# Строит строки настроек в прокручиваемой панели
function Ed-BuildRows {
    $panel = $script:EdUi.Rows
    $wheel = {
        param($s, $e)
        ([System.Windows.Forms.HandledMouseEventArgs]$e).Handled = $true
        $pnl = $script:EdUi.Rows; $pos = $pnl.AutoScrollPosition
        $pnl.AutoScrollPosition = (P 0 (- $pos.Y - [Math]::Sign($e.Delta) * 72))
    }
    $panel.SuspendLayout()
    $panel.AutoScrollPosition = (P 0 0)
    $panel.Controls.Clear(); $script:EdRows = @{}
    $y = 2; $lastGroup = $null
    foreach ($c in $script:EdControls) {
        $grp = [string]$c.group
        if (-not $grp) { $grp = 'Найденные настройки' }
        if ($grp -ne $lastGroup) {
            $panel.Controls.Add((New-Ui Label @{ Text = $grp; Location = (P 6 ($y + 8)); Size = (Z 510 20); Font = (New-Object System.Drawing.Font('Segoe UI Semibold', 9)); ForeColor = [System.Drawing.Color]::FromArgb(30, 100, 200) }))
            $y += 30; $lastGroup = $grp
        }
        $row = @{ Step = $(if ($c.step) { [int]$c.step } else { 1 }) }
        $row.Check = New-Ui CheckBox @{ Text = [string]$c.name; Location = (P 14 ($y + 6)); Size = (Z 218 22); Tag = [string]$c.key }
        $row.Check.add_CheckedChanged({ param($s, $e) $cc = $script:EdControls | Where-Object { $_.key -eq $s.Tag } | Select-Object -First 1; Ed-EnableRow $cc; Ed-Changed })
        $panel.Controls.Add($row.Check)
        if ($c.type -eq 'choice') {
            $row.Combo = New-Ui ComboBox @{ DropDownStyle = 'DropDownList'; Location = (P 242 ($y + 5)); Size = (Z 278 23); Tag = [string]$c.key }
            foreach ($ch in @($c.choices)) { [void]$row.Combo.Items.Add([string]$ch.label) }
            $row.Combo.SelectedIndex = 0
            $row.Combo.add_SelectedIndexChanged({ Ed-Changed })
            $row.Combo.add_MouseWheel($wheel)
            $panel.Controls.Add($row.Combo)
        }
        else {
            $row.Track = New-Ui TrackBar ([ordered]@{ AutoSize = $false; TickStyle = 'None'; Minimum = [int]$c.min; Maximum = [int]$c.max; SmallChange = $row.Step; LargeChange = [Math]::Max(5, $row.Step); Location = (P 236 ($y + 2)); Size = (Z 222 32); Tag = [string]$c.key })
            $row.Num = New-Ui NumericUpDown @{ Minimum = [int]$c.min; Maximum = [int]$c.max; Increment = $row.Step; Location = (P 464 ($y + 5)); Size = (Z 56 23); Tag = [string]$c.key }
            $mid = [int]([Math]::Round(([int]$c.min + [int]$c.max) / 2 / $row.Step) * $row.Step)
            $row.Track.Value = $mid; $row.Num.Value = $mid
            $row.Track.add_ValueChanged({
                    param($s, $e)
                    $r = $script:EdRows[$s.Tag]
                    $snap = [int]([Math]::Round($s.Value / $r.Step) * $r.Step)      # монитор принимает только кратные шагу значения
                    if ($snap -ne $s.Value) { $s.Value = $snap; return }
                    if ($r.Num.Value -ne $s.Value) { $r.Num.Value = $s.Value }
                    Ed-Changed
                })
            $row.Num.add_ValueChanged({
                    param($s, $e)
                    $r = $script:EdRows[$s.Tag]
                    $snap = [int]([Math]::Round([int]$s.Value / $r.Step) * $r.Step)
                    if ($r.Track.Value -ne $snap) { $r.Track.Value = $snap }
                })
            $row.Track.add_MouseWheel($wheel); $row.Num.add_MouseWheel($wheel)
            $panel.Controls.Add($row.Track); $panel.Controls.Add($row.Num)
        }
        $script:EdRows[$c.key] = $row
        $y += 36
    }
    $panel.ResumeLayout()
}

# Перехват сочетания клавиш в поле ввода
function Ed-HotkeyKeyDown($sender, $e) {
    $e.SuppressKeyPress = $true; $e.Handled = $true
    $code = $e.KeyCode
    if ($code -in 'ControlKey', 'ShiftKey', 'Menu', 'LWin', 'RWin') { return }
    if (-not ($e.Control -or $e.Alt -or $e.Shift)) {
        if ($code -in 'Back', 'Delete') { $sender.Text = '' } else { $script:EdStatus.Text = 'Сочетание должно включать Ctrl, Alt или Shift'; return }
    }
    else {
        $parts = @(); if ($e.Control) { $parts += 'Ctrl' }; if ($e.Alt) { $parts += 'Alt' }; if ($e.Shift) { $parts += 'Shift' }
        $key = [string]$code; if ($key -match '^D(\d)$') { $key = $Matches[1] }
        $sender.Text = ($parts + $key) -join '+'
    }
    $script:EdDirty = $true
    if ($sender -eq $script:EdUi.Hotkey) { Ed-Changed }
}

function Ed-Save {
    Ed-Store
    $names = @($script:EdProfiles | ForEach-Object { $_.name })
    if ($names | Where-Object { -not $_ }) { [System.Windows.Forms.MessageBox]::Show('У каждого профиля должно быть название.', 'Профили монитора') | Out-Null; return $false }
    if (($names | Select-Object -Unique).Count -ne $names.Count) { [System.Windows.Forms.MessageBox]::Show('Названия профилей не должны повторяться.', 'Профили монитора') | Out-Null; return $false }
    $keys = @($script:EdProfiles | ForEach-Object { $_.hotkey }) + $script:EdUi.Cycle.Text | Where-Object { $_ }
    if (($keys | Select-Object -Unique).Count -ne @($keys).Count) { [System.Windows.Forms.MessageBox]::Show('Одна и та же горячая клавиша назначена дважды.', 'Профили монитора') | Out-Null; return $false }
    $old = Read-Config
    $out = [ordered]@{
        _help       = $HelpText
        configVersion = $ConfigVersion
        cycleHotkey = $script:EdUi.Cycle.Text
        profiles    = @($script:EdProfiles | ForEach-Object { [ordered]@{ name = $_.name; hotkey = $_.hotkey; settings = $_.settings } })
        controls    = @($script:EdControls)
        scanCodes   = @($old.scanCodes)
    }
    Save-Config $out
    $sel = Ed-Selected
    Initialize-App
    # при включённом предпросмотре на мониторе уже стоит выбранный профиль
    if ($sel -and $script:EdUi.Live.Checked) { $script:Current = $sel.name; $script:Requested = $sel.name; Set-TrayState }
    $script:EdDirty = $false
    $script:EdStatus.Text = 'Сохранено'
    Write-Log 'Профили сохранены из редактора'
    return $true
}

function Show-Editor {
    if ($script:Editor -and -not $script:Editor.IsDisposed) {
        if ($script:Editor.WindowState -eq 'Minimized') { $script:Editor.WindowState = 'Normal' }
        $script:Editor.Activate(); return
    }
    $cfg = Read-Config
    $script:EdControls = @($cfg.controls)
    $script:EdProfiles = New-Object System.Collections.ArrayList
    foreach ($p in @($cfg.profiles)) {
        $s = [ordered]@{}
        foreach ($c in $script:EdControls) { $v = $p.settings.($c.key); if ($null -ne $v) { $s[$c.key] = [int]$v } }
        [void]$script:EdProfiles.Add(@{ name = [string]$p.name; hotkey = [string]$p.hotkey; settings = $s })
    }
    $script:EdDirty = $false

    $f = New-Ui Form ([ordered]@{ AutoScaleMode = 'None'; Font = (New-Object System.Drawing.Font('Segoe UI', 9)); Text = 'Профили монитора — AOC Q27G3XMN'; StartPosition = 'CenterScreen'
            FormBorderStyle = 'FixedSingle'; MaximizeBox = $false; ClientSize = (Z 820 636); Icon = $tray.Icon; KeyPreview = $true })
    $script:Editor = $f
    $ui = @{}; $script:EdUi = $ui

    # --- слева: список профилей
    $f.Controls.Add((New-Ui Label @{ Text = 'Профили'; Location = (P 14 12); Size = (Z 200 18); Font = (New-Object System.Drawing.Font('Segoe UI Semibold', 9.5)) }))
    $ui.List = New-Ui ListBox @{ Location = (P 14 36); Size = (Z 216 438); IntegralHeight = $false; ItemHeight = 22; DrawMode = 'Normal' }
    $f.Controls.Add($ui.List)
    $ui.New = New-Ui Button @{ Text = 'Новый (с монитора)'; Location = (P 14 482); Size = (Z 216 28) }
    $ui.Copy = New-Ui Button @{ Text = 'Копия'; Location = (P 14 514); Size = (Z 68 28) }
    $ui.Del = New-Ui Button @{ Text = 'Удалить'; Location = (P 86 514); Size = (Z 72 28) }
    $ui.Up = New-Ui Button @{ Text = '▲'; Location = (P 162 514); Size = (Z 32 28) }
    $ui.Down = New-Ui Button @{ Text = '▼'; Location = (P 198 514); Size = (Z 32 28) }
    $f.Controls.AddRange(@($ui.New, $ui.Copy, $ui.Del, $ui.Up, $ui.Down))

    # --- справа: параметры профиля
    $f.Controls.Add((New-Ui Label @{ Text = 'Название'; Location = (P 248 14); Size = (Z 70 18) }))
    $ui.Name = New-Ui TextBox @{ Location = (P 322 11); Size = (Z 190 23) }
    $f.Controls.Add((New-Ui Label @{ Text = 'Клавиша'; Location = (P 530 14); Size = (Z 64 18) }))
    $ui.Hotkey = New-Ui TextBox @{ Location = (P 596 11); Size = (Z 176 23); ReadOnly = $true; BackColor = [System.Drawing.Color]::White; ShortcutsEnabled = $false }
    $ui.HotkeyClear = New-Ui Button @{ Text = '✕'; Location = (P 778 10); Size = (Z 28 25) }
    $f.Controls.AddRange(@($ui.Name, $ui.Hotkey, $ui.HotkeyClear))
    $f.Controls.Add((New-Ui Label @{ Text = 'Галочка — настройка входит в профиль. Режимы сами меняют яркость и игровые настройки.'; Location = (P 248 44); Size = (Z 560 18); ForeColor = [System.Drawing.Color]::DimGray }))
    $ui.Rows = New-Ui Panel @{ Location = (P 248 66); Size = (Z 558 408); AutoScroll = $true; BorderStyle = 'FixedSingle' }
    $f.Controls.Add($ui.Rows)
    $ui.Live = New-Ui CheckBox @{ Text = 'Сразу показывать на мониторе'; Location = (P 250 485); Size = (Z 260 22); Checked = $true }
    $ui.ReadMon = New-Ui Button @{ Text = 'Считать с монитора'; Location = (P 520 482); Size = (Z 150 28) }
    $ui.Find = New-Ui Button @{ Text = 'Найти ещё…'; Location = (P 676 482); Size = (Z 130 28) }
    $f.Controls.AddRange(@($ui.Live, $ui.ReadMon, $ui.Find))

    # --- низ
    $f.Controls.Add((New-Ui Label @{ Location = (P 0 556); Size = (Z 820 1); BorderStyle = 'Fixed3D' }))
    $f.Controls.Add((New-Ui Label @{ Text = 'Клавиша «следующий профиль»'; Location = (P 14 572); Size = (Z 230 18) }))
    $ui.Cycle = New-Ui TextBox @{ Location = (P 248 569); Size = (Z 140 23); ReadOnly = $true; BackColor = [System.Drawing.Color]::White; ShortcutsEnabled = $false; Text = [string]$cfg.cycleHotkey }
    $ui.Save = New-Ui Button @{ Text = 'Сохранить'; Location = (P 584 566); Size = (Z 110 30) }
    $ui.Close = New-Ui Button @{ Text = 'Закрыть'; Location = (P 700 566); Size = (Z 106 30) }
    $f.Controls.AddRange(@($ui.Cycle, $ui.Save, $ui.Close))
    $script:EdStatus = New-Ui Label @{ Text = 'Поля клавиш: щёлкни в поле и нажми сочетание. Backspace — убрать.'; Location = (P 14 608); Size = (Z 792 18); ForeColor = [System.Drawing.Color]::DimGray }
    $f.Controls.Add($script:EdStatus)

    Ed-BuildRows

    # --- события
    $ui.List.add_SelectedIndexChanged({
            if ($script:EdLoading) { return }
            $i = $script:EdUi.List.SelectedIndex
            if ($i -lt 0 -or $i -eq $script:EdIndex) { return }
            Ed-Store; Ed-Load $i
        })
    $ui.Name.add_TextChanged({ Ed-Changed })
    foreach ($tb in @($ui.Hotkey, $ui.Cycle)) {
        $tb.add_KeyDown({ param($s, $e) Ed-HotkeyKeyDown $s $e })
        $tb.add_GotFocus({ Unregister-Hotkeys; $script:EdStatus.Text = 'Нажми сочетание клавиш (например Ctrl+Alt+6). Backspace — убрать.' })   # иначе занятое сочетание сработает, а не запишется
        $tb.add_LostFocus({ [void](Register-Hotkeys) })
    }
    $ui.HotkeyClear.add_Click({ $script:EdUi.Hotkey.Text = ''; Ed-Changed })
    $ui.Live.add_CheckedChanged({ Ed-Preview })

    $ui.New.add_Click({
            Ed-Store
            $script:Editor.Cursor = 'WaitCursor'; $script:EdStatus.Text = 'Читаю настройки с монитора…'; $script:Editor.Refresh()
            $s = Read-MonitorSettings $script:EdControls
            $script:Editor.Cursor = 'Default'; $script:EdStatus.Text = "Считано настроек: $($s.Count) из $($script:EdControls.Count)"
            [void]$script:EdProfiles.Add(@{ name = (Ed-UniqueName 'Новый профиль'); hotkey = ''; settings = $s })
            $script:EdDirty = $true
            Ed-RefreshList ($script:EdProfiles.Count - 1)
            $script:EdUi.Name.Focus(); $script:EdUi.Name.SelectAll()
        })
    $ui.Copy.add_Click({
            Ed-Store; $p = Ed-Selected; if (-not $p) { return }
            $s = [ordered]@{}; foreach ($k in $p.settings.Keys) { $s[$k] = $p.settings[$k] }
            $script:EdProfiles.Insert($script:EdIndex + 1, @{ name = (Ed-UniqueName "$($p.name) — копия"); hotkey = ''; settings = $s })
            $script:EdDirty = $true
            Ed-RefreshList ($script:EdIndex + 1)
        })
    $ui.Del.add_Click({
            if ($script:EdProfiles.Count -le 1) { $script:EdStatus.Text = 'Последний профиль удалить нельзя'; return }
            $p = Ed-Selected
            if ([System.Windows.Forms.MessageBox]::Show("Удалить профиль «$($p.name)»?", 'Профили монитора', 'YesNo', 'Question') -ne 'Yes') { return }
            $script:EdProfiles.RemoveAt($script:EdIndex); $script:EdDirty = $true
            Ed-RefreshList ([Math]::Min($script:EdIndex, $script:EdProfiles.Count - 1))
        })
    $move = {
        param($delta)
        Ed-Store; $i = $script:EdIndex; $j = $i + $delta
        if ($j -lt 0 -or $j -ge $script:EdProfiles.Count) { return }
        $tmp = $script:EdProfiles[$i]; $script:EdProfiles[$i] = $script:EdProfiles[$j]; $script:EdProfiles[$j] = $tmp
        $script:EdDirty = $true
        $script:EdQuiet = $true   # порядок меняется, монитор трогать незачем
        try { Ed-RefreshList $j } finally { $script:EdQuiet = $false }
    }
    $script:EdMove = $move
    $ui.Up.add_Click({ & $script:EdMove -1 })
    $ui.Down.add_Click({ & $script:EdMove 1 })

    $ui.ReadMon.add_Click({
            $script:Editor.Cursor = 'WaitCursor'; $script:EdStatus.Text = 'Читаю настройки с монитора…'; $script:Editor.Refresh()
            $s = Read-MonitorSettings $script:EdControls
            $script:Editor.Cursor = 'Default'
            $script:EdLoading = $true
            try { foreach ($c in $script:EdControls) { if ($s.Contains($c.key)) { $script:EdRows[$c.key].Check.Checked = $true; Ed-SetRow $c $s[$c.key]; Ed-EnableRow $c } } } finally { $script:EdLoading = $false }
            Ed-Store; $script:EdDirty = $true
            $script:EdStatus.Text = "Считано с монитора: $($s.Count) из $($script:EdControls.Count). Не забудь сохранить."
        })
    $ui.Find.add_Click({ Show-Discovery })
    $ui.Save.add_Click({ [void](Ed-Save) })
    $ui.Close.add_Click({ $script:Editor.Close() })
    $f.add_KeyDown({ param($s, $e) if ($e.Control -and $e.KeyCode -eq 'S') { $e.SuppressKeyPress = $true; [void](Ed-Save) } })
    $f.add_FormClosing({
            param($s, $e)
            if ($script:EdDirty) {
                $r = [System.Windows.Forms.MessageBox]::Show('Сохранить изменения в профилях?', 'Профили монитора', 'YesNoCancel', 'Question')
                if ($r -eq 'Cancel') { $e.Cancel = $true; return }
                if ($r -eq 'Yes' -and -not (Ed-Save)) { $e.Cancel = $true; return }
            }
        })
    $f.add_FormClosed({
            $script:EdStatus = $null; $script:Editor = $null
            [void](Register-Hotkeys)
            # после предпросмотра возвращаем монитору сохранённый текущий профиль
            $cur = $script:Config.profiles | Where-Object name -eq $script:Current | Select-Object -First 1
            if ($cur) { Switch-Profile $cur }
        })

    $start = 0
    for ($i = 0; $i -lt $script:EdProfiles.Count; $i++) { if ($script:EdProfiles[$i].name -eq $script:Current) { $start = $i } }
    $script:EdQuiet = $true             # при открытии окна монитор не трогаем
    try { Ed-RefreshList $start } finally { $script:EdQuiet = $false }
    $f.Show(); $f.Activate()
}

# ---------- Мастер поиска настроек, которых нет в списке ----------
function Read-ScanStable($codes) {
    # два прохода подряд; берём только совпавшие значения — так отсекаются «битые» ответы монитора
    $a = [MonProf.Ddc]::Scan($codes, 8); $b = [MonProf.Ddc]::Scan($codes, 8)
    $r = @{}
    foreach ($k in $a.Keys) { if ($b.ContainsKey($k) -and $a[$k][0] -eq $b[$k][0]) { $r[[int]$k] = $a[$k] } }
    return $r
}

function Show-Discovery {
    $cfg = Read-Config
    $script:DiCodes = [int[]]@($cfg.scanCodes | ForEach-Object { ConvertTo-CodeId $_ })
    $script:DiBefore = $null; $script:DiFound = @()
    $d = New-Ui Form ([ordered]@{ AutoScaleMode = 'None'; Font = (New-Object System.Drawing.Font('Segoe UI', 9)); Text = 'Поиск настроек монитора'; StartPosition = 'CenterParent'
            FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; MinimizeBox = $false; ClientSize = (Z 540 424) })
    $script:DiForm = $d
    $d.Controls.Add((New-Ui Label @{ Location = (P 14 12); Size = (Z 512 96); Text = "Так можно найти настройку из меню монитора, которой нет в списке.`r`n1. Нажми «Запомнить состояние».`r`n2. Кнопками на мониторе поменяй ОДНУ настройку (например, Gamma или Local Dimming).`r`n3. Нажми «Сравнить» — покажу, какие параметры изменились." }))
    $script:DiSnap = New-Ui Button @{ Text = '1. Запомнить состояние'; Location = (P 14 114); Size = (Z 200 30) }
    $script:DiCmp = New-Ui Button @{ Text = '3. Сравнить'; Location = (P 222 114); Size = (Z 140 30); Enabled = $false }
    $script:DiList = New-Ui ListBox @{ Location = (P 14 154); Size = (Z 512 150); IntegralHeight = $false }
    $d.Controls.Add((New-Ui Label @{ Text = 'Название новой настройки'; Location = (P 14 318); Size = (Z 170 18) }))
    $script:DiName = New-Ui TextBox @{ Location = (P 188 315); Size = (Z 190 23) }
    $script:DiAdd = New-Ui Button @{ Text = 'Добавить в список'; Location = (P 386 312); Size = (Z 140 28); Enabled = $false }
    $script:DiInfo = New-Ui Label @{ Location = (P 14 352); Size = (Z 512 62); ForeColor = [System.Drawing.Color]::DimGray; Text = 'Опрос занимает 15–20 секунд, окно в это время не отвечает.' }
    $d.Controls.AddRange(@($script:DiSnap, $script:DiCmp, $script:DiList, $script:DiName, $script:DiAdd, $script:DiInfo))

    $script:DiSnap.add_Click({
            $script:DiForm.Cursor = 'WaitCursor'; $script:DiInfo.Text = 'Опрашиваю монитор…'; $script:DiForm.Refresh()
            $script:DiBefore = Read-ScanStable $script:DiCodes
            $script:DiForm.Cursor = 'Default'; $script:DiCmp.Enabled = $true; $script:DiList.Items.Clear()
            $script:DiInfo.Text = "Запомнил параметров: $($script:DiBefore.Count). Теперь поменяй одну настройку кнопками монитора и нажми «Сравнить»."
        })
    $script:DiCmp.add_Click({
            $script:DiForm.Cursor = 'WaitCursor'; $script:DiInfo.Text = 'Опрашиваю монитор…'; $script:DiForm.Refresh()
            $after = Read-ScanStable $script:DiCodes
            $script:DiForm.Cursor = 'Default'; $script:DiList.Items.Clear(); $script:DiFound = @()
            foreach ($k in ($script:DiBefore.Keys | Sort-Object)) {
                if ($after.ContainsKey($k) -and $after[$k][0] -ne $script:DiBefore[$k][0]) {
                    $known = $script:EdControls | Where-Object { (ConvertTo-CodeId $_.code) -eq $k } | Select-Object -First 1
                    $script:DiFound += @{ Code = $k; Was = $script:DiBefore[$k][0]; Now = $after[$k][0]; Max = $after[$k][1]; Known = $known }
                    $tail = if ($known) { " — уже в списке: $($known.name)" } else { '' }
                    [void]$script:DiList.Items.Add(('{0}: было {1}, стало {2} (максимум {3}){4}' -f (ConvertFrom-CodeId $k), $script:DiBefore[$k][0], $after[$k][0], $after[$k][1], $tail))
                }
            }
            $script:DiBefore = $after
            $script:DiInfo.Text = if ($script:DiFound.Count) { 'Выбери строку, дай название и нажми «Добавить в список». Проверю, принимает ли монитор запись.' }
            else { 'Ничего не изменилось: эту настройку монитор по кабелю не показывает, управлять ею из приложения нельзя.' }
        })
    $script:DiList.add_SelectedIndexChanged({
            $i = $script:DiList.SelectedIndex
            $script:DiAdd.Enabled = ($i -ge 0 -and -not $script:DiFound[$i].Known)
        })
    $script:DiAdd.add_Click({
            $i = $script:DiList.SelectedIndex; if ($i -lt 0) { return }
            $x = $script:DiFound[$i]; $name = $script:DiName.Text.Trim()
            if (-not $name) { $script:DiInfo.Text = 'Сначала впиши название настройки.'; return }
            $script:DiForm.Cursor = 'WaitCursor'; $script:DiInfo.Text = 'Проверяю запись…'; $script:DiForm.Refresh()
            $back = [MonProf.Ddc]::SetVerified([int]$x.Code, [uint32]$x.Was)      # пробуем вернуть прежнее значение
            $ok = ($back -eq $x.Was)
            if ($ok) { [void][MonProf.Ddc]::SetVerified([int]$x.Code, [uint32]$x.Now) }
            $script:DiForm.Cursor = 'Default'
            if (-not $ok) { $script:DiInfo.Text = ('Параметр {0} монитор показывает, но менять по кабелю не даёт. Добавить нельзя.' -f (ConvertFrom-CodeId $x.Code)); return }
            $max = [int]$x.Max; if ($max -le 0 -or $max -gt 255) { $max = [Math]::Max(100, [Math]::Max($x.Was, $x.Now)) }
            $codeText = ConvertFrom-CodeId $x.Code
            $key = $(if ($x.Code -ge 0x100) { 'aoc{0:X2}' -f ($x.Code -band 0xFF) } else { 'vcp{0:X2}' -f $x.Code })
            if ($max -le 10) { $ctl = [ordered]@{ key = $key; name = $name; code = $codeText; type = 'choice'; choices = @(0..$max | ForEach-Object { [ordered]@{ value = $_; label = "Значение $_" } }) } }
            else { $ctl = [ordered]@{ key = $key; name = $name; code = $codeText; type = 'range'; min = 0; max = $max } }
            Ed-Store
            $script:EdControls = @($script:EdControls) + [pscustomobject]$ctl
            Ed-BuildRows; Ed-Load $script:EdIndex
            $script:EdDirty = $true
            $x.Known = $ctl; $script:DiAdd.Enabled = $false
            $script:DiInfo.Text = "Добавил «$name» в список настроек. Подписи значений можно поправить в profiles.json. Не забудь сохранить."
        })
    [void]$d.ShowDialog($script:Editor)
    $d.Dispose()
}

# =====================================================================
try {
    if (Test-Path $StatePath) { $script:Current = (Get-Content $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json).current }
} catch {}

$tray.add_MouseClick({ param($s, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Editor } })
$signalTimer = New-Object System.Windows.Forms.Timer
$signalTimer.Interval = 400
$signalTimer.add_Tick({ if ($openSignal.WaitOne(0)) { Show-Editor } })   # повторный запуск приложения = открыть окно
$tray.Visible = $true
try {
    Initialize-App
    Write-Log 'Запущено'
    $signalTimer.Start()
    if ($ShowEditor) { Show-Editor }
    [System.Windows.Forms.Application]::Run()
}
catch { Write-Log "Падение: $_ $($_.ScriptStackTrace)"; [System.Windows.Forms.MessageBox]::Show("Профили монитора упали:`n$_", 'Профили монитора') | Out-Null }
finally {
    Unregister-Hotkeys
    $tray.Visible = $false; $tray.Dispose()
    $mutex.ReleaseMutex()
}
