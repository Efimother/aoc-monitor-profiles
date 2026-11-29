# AOC Monitor Profiles

Tray app for Windows that switches whole sets of monitor settings (brightness, colour, gamma, game mode, overdrive and more) with a hotkey. It talks to the monitor over DDC/CI, including AOC's own command page, so it can change most of the things you would otherwise change with the buttons on the back of the monitor.

Built and tested on an **AOC Q27G3XMN** (27" 1440p 180 Hz Mini LED) with an **NVIDIA** graphics card on Windows 11.

[Русская версия ниже](#по-русски)

## What it does

- Profiles you switch with **Ctrl+Alt+1…4** (and **Ctrl+Alt+0** for the next profile). A small on-screen badge confirms when the monitor has actually accepted the settings.
- Editor window with sliders and drop-downs for every supported setting, live preview on the monitor, and "New profile from current monitor settings".
- Every write is read back from the monitor and retried until it sticks. The Q27G3XMN silently drops about one write in five, so without this, switching a profile is hit-and-miss.
- A "Find more…" wizard that discovers settings the app does not know yet: you change one setting with the monitor buttons and it shows which code changed.
- No installation and no dependencies: one PowerShell script plus two C# files compiled on the fly by Windows PowerShell 5.1.

## Supported settings (AOC Q27G3XMN)

| Menu page | Setting |
|---|---|
| Luminance | Contrast, Brightness, Eco Mode, Gamma, DCR, HDR Mode |
| Color Setup | LowBlue Mode, Color Temp (Warm / Normal / Cool / User), Red / Green / Blue gain, DCB Mode, black level R/G/B |
| Game Setting | Game Mode, Shadow Control, Game Color, Overdrive, Low Input Lag, Frame Counter, Volume, Mute |

**Not available over the cable on this model:** Local Dimming, Color Gamut, Adaptive-Sync/FreeSync, DCB Demo and the sRGB colour preset. The firmware does not accept these commands, so they can only be changed with the monitor buttons. (AOC's G-Menu uses a separate command page, `E2 A0`, for Local Dimming, which this monitor's firmware reports as unsupported.)

Other AOC models with the same command set will probably work for most settings, but have not been tested.

## Requirements

- Windows 10 or 11 with Windows PowerShell 5.1 (built in).
- DDC/CI enabled in the monitor menu (it is on by default).
- **NVIDIA GPU** for the AOC-specific settings. The app sends raw DDC/CI packets through the NVIDIA driver (`nvapi64.dll`). On other GPUs it falls back to the standard Windows DDC/CI API, which only covers brightness, contrast, colour gains and other standard codes.

## Getting started

1. Download the repository (Code → Download ZIP) and unpack it anywhere, for example `C:\Tools\aoc-monitor-profiles`.
2. Double-click `start-hidden.vbs`. A monitor icon appears in the system tray.
3. Left-click the tray icon to open the editor; right-click for the menu.

Run with the editor open straight away:

```powershell
wscript.exe "C:\Tools\aoc-monitor-profiles\start-hidden.vbs" editor
```

Start with Windows: press Win+R, type `shell:startup`, and put a shortcut to `start-hidden.vbs` in that folder.

Command-line modes (handy for scripts and testing):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File MonitorProfiles.ps1 -Dump           # current monitor values
powershell.exe -NoProfile -ExecutionPolicy Bypass -File MonitorProfiles.ps1 -Apply "Игры"   # apply one profile
powershell.exe -NoProfile -ExecutionPolicy Bypass -File MonitorProfiles.ps1 -Stress 20      # reliability test
```

## Default profiles

The four bundled profiles follow published measurements (TFTCentral, RTINGS) and owners' experience. Profile names are in Russian; rename them in the editor.

| Hotkey | Profile | Brightness | Notes |
|---|---|---|---|
| Ctrl+Alt+1 | Работа (work) | 35 | |
| Ctrl+Alt+2 | Вечер (evening) | 15 | LowBlue Office |
| Ctrl+Alt+3 | Игры (games) | 65 | Low Input Lag On |
| Ctrl+Alt+4 | Кино (movies) | 40 | |

All four: Color Temp Warm with R/G/B 50/50/50 (the factory white point, about 6000 K), Gamma1 (about 2.2), Contrast 50, Overdrive Medium, Shadow Control 50, Game Color 10, and Game Mode, Eco, DCR, HDR Mode and DCB off. For games and movies, turn Local Dimming on with the monitor buttons (Medium or Strong).

Measured facts behind these choices:

- The most accurate mode is Color Temp = sRGB (dE 1.9), but it can only be selected with the buttons and locks every setting except brightness.
- Overdrive Strong is fine at a locked 180 Hz; with VRR or lower refresh rates it overshoots, so Medium is the safe choice.
- SDR Local Dimming raises full-screen contrast from about 3,500:1 (Off) to 13,000:1 (Low), 44,000:1 (Medium) and 125,000:1 (Strong).

## Monitor quirks the app works around

- **Lost writes.** About 15–20 % of writes and 30–70 % of reads fail silently. Every value is checked by reading it back.
- **Mode settings rewrite other settings.** Game Mode, Eco Mode, HDR Mode and Color Temp change brightness, Shadow Control, Game Color and overdrive, so the app writes them first. While Game Mode or a non-Standard Eco Mode is on, the monitor locks brightness.
- **Shadow Control "sticks".** After other settings change, the register can show the new value while the picture still uses the old one. The app re-applies Shadow Control last and slowly (one step away and back).
- Shadow Control only takes multiples of 10.

## How it works

- `nvi2c.cs`: raw DDC/CI over the NVIDIA I2C API. Standard VCP codes and AOC's extended page (`F8 E1`): read `01 F8 E1 <item>`, write `03 F8 E1 <item> <hi> <lo>`.
- `ddc.cs`: verified apply (write, read back, retry), background apply queue, on-screen badge, global hotkeys.
- `MonitorProfiles.ps1`: tray icon, editor window, profiles, command-line modes.
- `profiles.json`: your profiles and the list of settings with their codes. The editor writes this file.

The AOC extended-page format comes from the open-source Linux tool [aocctl](https://github.com/ManishModak/aocctl). The code tables were cross-checked against the value tables shipped with AOC G-Menu 3.34.

## Disclaimer

This is an unofficial tool, not made or endorsed by AOC. It only sends documented-style DDC/CI setting commands and never touches firmware, but you use it at your own risk.

## License

MIT, see [LICENSE](LICENSE).

---

## По-русски

Приложение в трее Windows, которое переключает наборы настроек монитора (яркость, цвет, гамма, игровой режим, разгон матрицы и другое) горячими клавишами. Работает через DDC/CI, включая фирменную страницу команд AOC, поэтому меняет почти всё, что обычно меняют кнопками на мониторе.

Сделано и проверено на **AOC Q27G3XMN** с видеокартой **NVIDIA** в Windows 11.

**Возможности**
- Профили по **Ctrl+Alt+1…4**, **Ctrl+Alt+0** — следующий профиль. Плашка на экране подтверждает, что монитор действительно принял настройки.
- Окно редактора: ползунки и списки для всех настроек, живой предпросмотр, «Новый профиль с текущих настроек монитора».
- Каждая запись проверяется обратным чтением: этот монитор молча теряет примерно каждую пятую команду.
- Мастер «Найти ещё…» для настроек, которых приложение не знает.
- Без установки и зависимостей.

**Что недоступно по кабелю на этой модели:** Local Dimming, Color Gamut, FreeSync, DCB Demo и пресет sRGB. Их прошивка монитора не принимает, только кнопки.

**Требования:** Windows 10/11, включённый DDC/CI в меню монитора, видеокарта NVIDIA для фирменных настроек AOC (на других видеокартах доступны только стандартные: яркость, контраст, RGB).

**Запуск:** скачать (Code → Download ZIP), распаковать, дважды щёлкнуть `start-hidden.vbs`. Левый клик по иконке в трее открывает редактор, правый — меню. Для автозапуска положить ярлык на `start-hidden.vbs` в папку `shell:startup`.

**Профили по умолчанию** (Работа, Вечер, Игры, Кино) собраны по измерениям TFTCentral и RTINGS; подробности — в таблице выше. Local Dimming для игр и кино включайте кнопками монитора.

Неофициальный инструмент, AOC к нему отношения не имеет. Прошивку не трогает, но используете на свой риск. Лицензия MIT.
