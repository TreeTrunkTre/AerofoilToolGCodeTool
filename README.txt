G-code Tools (Flip + Offset + Ordering + Plot)
=============================================

How to launch
- Double-click: Run G-code Tools.bat
- Or: Right-click gcode-tools-gui.ps1 -> Run with PowerShell

If Windows blocks scripts
- Right-click gcode-tools-gui.ps1 -> Properties -> Unblock
- Or run via the BAT which uses ExecutionPolicy Bypass for this launch only.

What it does
- Flip X/A and/or Y/Z (mirror about auto center or manual center)
- Add numeric offsets to X/A and Y/Z
- Reorder path Left→Right or Right→Left
- Preview with aligned columns (X, Y, A, Z) at 3 decimals
- Plot with 5-unit ticks and direction arrows; Save PNG

Optional CLI (for batch use)
- powershell -ExecutionPolicy Bypass -File "%~dp0mirror-gcode.ps1" -InFile "path\to\input.txt" -Axis X -Order LeftRight -PlotOut "path\to\preview.png"

Notes
- Works on Windows PowerShell 5.1 (built-in on Windows 10/11)
- Uses .NET WinForms; no extra installs required
