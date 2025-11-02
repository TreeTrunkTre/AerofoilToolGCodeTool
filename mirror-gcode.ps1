<#
.SYNOPSIS
  Mirror G-code across X (and A) and/or Y (and Z), optional ordering and plotting.

.DESCRIPTION
  - Auto-detects extents per axis from the file to compute the mirror center (or accept fixed centers).
  - Preserves original decimal precision up to a maximum of 3 decimals.
  - Replaces only X/A for X-mirror and Y/Z for Y-mirror.
  - Optional resequencing by X to start at min (Left→Right) or max (Right→Left).
  - Optional 2D plot (PNG) and/or quick preview window.

.PARAMETER InFile
  Path to input G-code text file.

.PARAMETER Output
  Optional output path. If omitted, a file with suffix _reversed[_x|_y|_xy][_lr|_rl] is created next to the input.

.PARAMETER Axis
  Which axis to mirror: X, Y, or XY. Default X.

.PARAMETER CenterX
  Optional fixed numeric center for X/A. If provided, overrides auto center for X.

.PARAMETER CenterY
  Optional fixed numeric center for Y/Z. If provided, overrides auto center for Y.

.PARAMETER Order
  Optional ordering (resequencing) along X: Keep (default), LeftRight (start at min X), RightLeft (start at max X).

.PARAMETER PlotOut
  Optional path to write a PNG plot of the processed XY path.

.PARAMETER ShowPlot
  If set, shows a quick window with the plotted path.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\mirror-gcode.ps1 -InFile .\TSAerofoilGcode2.txt -Axis X -Order LeftRight -PlotOut .\preview.png
#>
param(
  [Parameter(Mandatory=$true)] [string]$InFile,
  [string]$Output,
  [ValidateSet('X','Y','XY','YX','Both')] [string]$Axis = 'X',
  [double]$CenterX,
  [switch]$UseCenterX,
  [double]$CenterY,
  [switch]$UseCenterY,
  [ValidateSet('Keep','LeftRight','RightLeft')] [string]$Order = 'Keep',
  [string]$PlotOut,
  [switch]$ShowPlot
)

if (!(Test-Path -LiteralPath $InFile)) { throw "Input not found: $InFile" }
$txt = Get-Content -Raw -Path $InFile -Encoding UTF8

# Determine which axes to mirror
$doX = $false; $doY = $false
switch -Regex ($Axis.ToUpper()) {
  '^X$'   { $doX = $true }
  '^Y$'   { $doY = $true }
  '^(XY|YX|BOTH)$' { $doX = $true; $doY = $true }
}

function Get-Extents {
  param([string]$s, [char]$axis)
  $rx = New-Object System.Text.RegularExpressions.Regex ("$axis\s*([+-]?\d+(?:\.\d+)?)"), 'IgnoreCase'
  $ms = $rx.Matches($s)
  if ($ms.Count -eq 0) { return $null }
  $vals = foreach ($m in $ms) { [double]$m.Groups[1].Value }
  return [PSCustomObject]@{
    Min = ($vals | Measure-Object -Minimum).Minimum
    Max = ($vals | Measure-Object -Maximum).Maximum
  }
}

function Format-WithOriginalDecimalsMax3([double]$value, [string]$original) {
  $dec = 0
  if ($original -match '\.(\d+)') { $dec = [Math]::Min(3, $Matches[1].Length) }
  $fmt = ('{0:F' + $dec + '}') -f $value
  if ([math]::Abs($value) -lt 5e-7) {
    if ($dec -gt 0) { $fmt = '0.' + ('0' * $dec) } else { $fmt = '0' }
  }
  return $fmt
}

# Compute centers (auto or provided)
$cx = $null; $cy = $null
if ($doX) {
  if ($UseCenterX.IsPresent -or $PSBoundParameters.ContainsKey('CenterX')) {
    $cx = [double]$CenterX
  } else {
    $ex = Get-Extents -s $txt -axis 'X'
    if ($null -eq $ex) { Write-Warning 'No X values found; X-mirror skipped.'; $doX = $false }
    else { $cx = ($ex.Min + $ex.Max) / 2.0 }
  }
}
if ($doY) {
  if ($UseCenterY.IsPresent -or $PSBoundParameters.ContainsKey('CenterY')) {
    $cy = [double]$CenterY
  } else {
    $ey = Get-Extents -s $txt -axis 'Y'
    if ($null -eq $ey) { Write-Warning 'No Y values found; Y-mirror skipped.'; $doY = $false }
    else { $cy = ($ey.Min + $ey.Max) / 2.0 }
  }
}

if (-not $doX -and -not $doY) { throw 'Nothing to mirror: no axes selected or no coordinates found.' }

# Replacement evaluator for tokens X/A/Y/Z only, with decimals capped to 3
$rxTokens = New-Object System.Text.RegularExpressions.Regex '([XYAZ])\s*([+-]?\d+(?:\.\d+)?)', 'IgnoreCase'
$evaluator = [System.Text.RegularExpressions.MatchEvaluator]{
  param($m)
  $axis = $m.Groups[1].Value  # preserves case
  $numS = $m.Groups[2].Value
  $v = [double]$numS

  $upper = $axis.ToUpperInvariant()
  $isXFamily = ($upper -eq 'X' -or $upper -eq 'A')
  $isYFamily = ($upper -eq 'Y' -or $upper -eq 'Z')

  if ($isXFamily -and $doX) {
    $v = 2.0 * $cx - $v
  } elseif ($isYFamily -and $doY) {
    $v = 2.0 * $cy - $v
  } else {
    return $m.Value
  }

  $fmt = Format-WithOriginalDecimalsMax3 -value $v -original $numS
  return $axis + $fmt
}

$processed = $rxTokens.Replace($txt, $evaluator)

function Resequence-ByX {
  param([string]$text, [ValidateSet('Keep','LeftRight','RightLeft')] [string]$mode)
  if ($mode -eq 'Keep') { return $text }
  $lines = $text -split "\r?\n"
  $g1Idx = @(); for ($i=0; $i -lt $lines.Length; $i++) { if ($lines[$i] -match '^\s*G0?1\b') { $g1Idx += $i } }
  if ($g1Idx.Count -lt 2) { return $text }
  $first = $g1Idx[0]; $last = $g1Idx[$g1Idx.Count-1]
  $block = $lines[$first..$last]
  $rxX = New-Object System.Text.RegularExpressions.Regex 'X\s*([+-]?\d+(?:\.\d+)?)', 'IgnoreCase'
  $selIdx = $null
  $selVal = if ($mode -eq 'LeftRight') { [double]::PositiveInfinity } else { [double]::NegativeInfinity }
  for ($j=0; $j -lt $block.Count; $j++) {
    $m = $rxX.Match($block[$j]); if ($m.Success) {
      $x = [double]$m.Groups[1].Value
      if ($mode -eq 'LeftRight') { if ($x -lt $selVal) { $selVal = $x; $selIdx = $j } }
      else { if ($x -gt $selVal) { $selVal = $x; $selIdx = $j } }
    }
  }
  if ($selIdx -eq $null) { return $text }
  $tail = $block[$selIdx..($block.Count-1)]; $head = @(); if ($selIdx -gt 0) { $head = $block[0..($selIdx-1)] }
  $reseq = @($tail + $head)

  # Adjust or insert a G00 to set X/A to the new start X
  $startLine = $reseq[0]
  $mStartX = $rxX.Match($startLine)
  $startXStr = if ($mStartX.Success) { $mStartX.Groups[1].Value } else { $null }
  if ($startXStr) {
    $rxXA = New-Object System.Text.RegularExpressions.Regex '([XA])\s*([+-]?\d+(?:\.\d+)?)', 'IgnoreCase'
    $pre = @(); for ($i=0; $i -lt $first; $i++) { $pre += $lines[$i] }
    $g00Found = $false
    for ($i=$pre.Count-1; $i -ge 0; $i--) {
      if ($pre[$i] -match '^\s*G0\s*0\b') {
        $pre[$i] = $rxXA.Replace($pre[$i], [System.Text.RegularExpressions.MatchEvaluator]{ param($m)
          $axis = $m.Groups[1].Value
          if ($axis -match '^[xXaA]$') { return $axis + (Format-WithOriginalDecimalsMax3 -value ([double]$startXStr) -original $m.Groups[2].Value) }
          return $m.Value
        })
        $g00Found = $true; break
      }
    }
    if (-not $g00Found) {
      $y = ''; $z = ''
      $mY = [regex]::Match($startLine, 'Y\s*([+-]?\d+(?:\.\d+)?)', 'IgnoreCase')
      $mZ = [regex]::Match($startLine, 'Z\s*([+-]?\d+(?:\.\d+)?)', 'IgnoreCase')
      if ($mY.Success) { $y = ' Y' + $mY.Groups[1].Value }
      if ($mZ.Success) { $z = ' Z' + $mZ.Groups[1].Value }
      $pre += ('G00 X' + $startXStr + ' A' + $startXStr + $y + $z)
    }
    $post = @(); if ($last -lt ($lines.Count-1)) { $post = $lines[($last+1)..($lines.Count-1)] }
    $lines = @($pre + $reseq + $post)
  } else {
    $lines = @($lines[0..($first-1)] + $reseq + $lines[($last+1)..($lines.Count-1)])
  }
  return ($lines -join [Environment]::NewLine)
}

$processed = Resequence-ByX -text $processed -mode $Order

# Determine default output path if not provided
if (-not $Output) {
  $dir = Split-Path -Parent $InFile
  $base = [System.IO.Path]::GetFileNameWithoutExtension($InFile)
  $ext = [System.IO.Path]::GetExtension($InFile)
  $suf = if ($doX -and $doY) { '_reversed_xy' } elseif ($doX) { '_reversed_x' } else { '_reversed_y' }
  if ($Order -eq 'LeftRight') { $suf += '_lr' } elseif ($Order -eq 'RightLeft') { $suf += '_rl' }
  $Output = Join-Path $dir ($base + $suf + $ext)
}

Set-Content -Path $Output -Value $processed -Encoding UTF8

# Optional plotting
function Extract-XYPoints { param([string]$text)
  $lines = $text -split "\r?\n"
  $rxX = [regex]'X\s*([+-]?\d+(?:\.\d+)?)'
  $rxY = [regex]'Y\s*([+-]?\d+(?:\.\d+)?)'
  $pts = New-Object System.Collections.Generic.List[object]
  foreach ($ln in $lines) {
    if ($ln -match '^\s*G0?1\b') {
      $mx = $rxX.Match($ln); $my = $rxY.Match($ln)
      if ($mx.Success -and $my.Success) {
        $pts.Add([PSCustomObject]@{ X = [double]$mx.Groups[1].Value; Y = [double]$my.Groups[1].Value })
      }
    }
  }
  return $pts
}

if ($PlotOut -or $ShowPlot) {
  Add-Type -AssemblyName System.Drawing
  if ($ShowPlot) { Add-Type -AssemblyName System.Windows.Forms }
  $pts = Extract-XYPoints -text $processed
  if ($pts.Count -gt 1) {
    $minX = ($pts | Measure-Object -Property X -Minimum).Minimum
    $maxX = ($pts | Measure-Object -Property X -Maximum).Maximum
    $minY = ($pts | Measure-Object -Property Y -Minimum).Minimum
    $maxY = ($pts | Measure-Object -Property Y -Maximum).Maximum
    $w = 900; $h = 600; $pad = 50
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'HighQuality'
    $g.Clear([System.Drawing.Color]::White)
    $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(32,32,32)), 1.6
    $axisPen = New-Object System.Drawing.Pen ([System.Drawing.Color]::LightGray), 1
    $font = New-Object System.Drawing.Font('Segoe UI', 8)

    $sx = if ($maxX -ne $minX) { ($w - 2*$pad) / ($maxX - $minX) } else { 1.0 }
    $sy = if ($maxY -ne $minY) { ($h - 2*$pad) / ($maxY - $minY) } else { 1.0 }
    function MapPoint([double]$x, [double]$y) {
  $px = $pad + ($x - $minX) * $sx
  $py = $h - ($pad + ($y - $minY) * $sy)
  $ix = [int][Math]::Round($px)
  $iy = [int][Math]::Round($py)
  return (New-Object System.Drawing.Point -ArgumentList $ix, $iy)
}

    # Axes at 0 if within range
    if ($minY -le 0 -and $maxY -ge 0) {
      $p1 = MapPoint $minX 0; $p2 = MapPoint $maxX 0
      $g.DrawLine($axisPen, $p1, $p2)
    }
    if ($minX -le 0 -and $maxX -ge 0) {
      $p1 = MapPoint 0 $minY; $p2 = MapPoint 0 $maxY
      $g.DrawLine($axisPen, $p1, $p2)
    }

    # Draw polyline
    for ($i=1; $i -lt $pts.Count; $i++) {
      $a = MapPoint $pts[$i-1].X $pts[$i-1].Y
      $b = MapPoint $pts[$i].X   $pts[$i].Y
      $g.DrawLine($pen, $a, $b)
    }

    # Labels
    $g.DrawString(("X: {0} .. {1}" -f $minX, $maxX), $font, [System.Drawing.Brushes]::Black, 5, 5)
    $g.DrawString(("Y: {0} .. {1}" -f $minY, $maxY), $font, [System.Drawing.Brushes]::Black, 5, 20)

    if ($PlotOut) {
      $dirPO = Split-Path -Parent $PlotOut
      if ($dirPO -and -not (Test-Path -LiteralPath $dirPO)) { New-Item -ItemType Directory -Path $dirPO | Out-Null }
      $bmp.Save($PlotOut, [System.Drawing.Imaging.ImageFormat]::Png)
    }

    if ($ShowPlot) {
      $form = New-Object System.Windows.Forms.Form
      $form.Text = 'XY Plot Preview'
      $form.Size = New-Object System.Drawing.Size(($w+16), ($h+39))
      $pb = New-Object System.Windows.Forms.PictureBox
      $pb.Dock = 'Fill'
      $pb.Image = $bmp
      $pb.SizeMode = 'Zoom'
      $form.Controls.Add($pb)
      [void]$form.ShowDialog()
    } else {
      $g.Dispose() # if not shown, dispose graphics now
    }
  }
}

# Final status
$axesLabel = if ($doX -and $doY) { 'XY' } elseif ($doX) { 'X' } else { 'Y' }
$cxMsg = if ($doX) { " CX=$cx" } else { '' }
$cyMsg = if ($doY) { " CY=$cy" } else { '' }
$ordMsg = if ($Order -ne 'Keep') { " Order=$Order" } else { '' }
Write-Output ("Mirrored axis: {0}{1}{2}{3} -> {4}" -f $axesLabel, $cxMsg, $cyMsg, $ordMsg, $Output)



