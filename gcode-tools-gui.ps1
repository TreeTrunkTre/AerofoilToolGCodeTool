Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Get-Extents([string]$text, [char]$axis) {
  $rx = New-Object System.Text.RegularExpressions.Regex ("$axis\s*([+-]?\d+(?:\.\d+)?)"), 'IgnoreCase'
  $ms = $rx.Matches($text)
  if ($ms.Count -eq 0) { return $null }
  $vals = foreach ($m in $ms) { [double]$m.Groups[1].Value }
  return [PSCustomObject]@{ Min = ($vals | Measure-Object -Minimum).Minimum; Max = ($vals | Measure-Object -Maximum).Maximum }
}

function Format-Fixed3([double]$value) {
  $s = ('{0:F3}') -f $value
  if ($s -match '^-?0\.000$') { return '0.000' }
  return $s
}

function Process-GCode {
  param(
    [string]$inputPath,
    [bool]$flipX,
    [bool]$flipY,
    [double]$offsetX,
    [double]$offsetY,
    [bool]$autoCenter,
    [Nullable[Double]]$centerX,
    [Nullable[Double]]$centerY
  )
  if (!(Test-Path -LiteralPath $inputPath)) { throw "Input not found: $inputPath" }
  $txt = Get-Content -Raw -Path $inputPath -Encoding UTF8

  $cx = $null; $cy = $null
  if ($flipX -or (-not $autoCenter -and $centerX.HasValue)) {
    if ($autoCenter) { $ex = Get-Extents -text $txt -axis 'X'; $cx = if ($ex) { ($ex.Min + $ex.Max) / 2.0 } else { 0.0 } }
    else { $cx = [double]$centerX }
  }
  if ($flipY -or (-not $autoCenter -and $centerY.HasValue)) {
    if ($autoCenter) { $ey = Get-Extents -text $txt -axis 'Y'; $cy = if ($ey) { ($ey.Min + $ey.Max) / 2.0 } else { 0.0 } }
    else { $cy = [double]$centerY }
  }

  $rxTokens = New-Object System.Text.RegularExpressions.Regex '([XYAZ])\s*([+-]?\d+(?:\.\d+)?)', 'IgnoreCase'
  $evaluator = [System.Text.RegularExpressions.MatchEvaluator]{ param($m)
    $axis = $m.Groups[1].Value; $numS = $m.Groups[2].Value; $v = [double]$numS
    $upper = $axis.ToUpperInvariant(); $isX = ($upper -eq 'X' -or $upper -eq 'A'); $isY = ($upper -eq 'Y' -or $upper -eq 'Z')
    $nv = $v
    if ($isX) { if ($flipX) { $nv = 2.0 * $cx - $nv }; if ($offsetX -ne 0) { $nv += $offsetX } }
    elseif ($isY) { if ($flipY) { $nv = 2.0 * $cy - $nv }; if ($offsetY -ne 0) { $nv += $offsetY } }
    else { return $m.Value }
    return $axis + (Format-Fixed3 $nv)
  }
  return $rxTokens.Replace($txt, $evaluator)
}

function Resequence-ByX {
  param([string]$text, [ValidateSet('Keep','LeftRight','RightLeft')] [string]$mode)
  if ($mode -eq 'Keep') { return $text }
  $lines = $text -split "\r?\n"
  $g1Idx = @(); for ($i=0; $i -lt $lines.Length; $i++) { if ($lines[$i] -match '^\s*G0?1\b') { $g1Idx += $i } }
  if ($g1Idx.Count -lt 2) { return $text }
  $first = $g1Idx[0]; $last = $g1Idx[$g1Idx.Count-1]
  $block = $lines[$first..$last]
  $rxX = New-Object System.Text.RegularExpressions.Regex 'X\s*([+-]?\d+(?:\.\d+)?)','IgnoreCase'
  $selIdx = $null; $selVal = if ($mode -eq 'LeftRight') { [double]::PositiveInfinity } else { [double]::NegativeInfinity }
  for ($j=0; $j -lt $block.Count; $j++) { $m = $rxX.Match($block[$j]); if ($m.Success) { $x=[double]$m.Groups[1].Value; if ($mode -eq 'LeftRight') { if ($x -lt $selVal) { $selVal=$x; $selIdx=$j } } else { if ($x -gt $selVal) { $selVal=$x; $selIdx=$j } } } }
  if ($selIdx -eq $null) { return $text }
  $tail = $block[$selIdx..($block.Count-1)]; $head=@(); if ($selIdx -gt 0) { $head = $block[0..($selIdx-1)] }
  $reseq = @($tail + $head)
  $startLine = $reseq[0]; $mStartX = $rxX.Match($startLine); $startXStr = if ($mStartX.Success) { (Format-Fixed3 ([double]$mStartX.Groups[1].Value)) } else { $null }
  if ($startXStr) {
    $rxXA = New-Object System.Text.RegularExpressions.Regex '([XA])\s*([+-]?\d+(?:\.\d+)?)','IgnoreCase'
    $pre=@(); for ($i=0; $i -lt $first; $i++) { $pre += $lines[$i] }
    $g00Found=$false
    for ($i=$pre.Count-1; $i -ge 0; $i--) {
      if ($pre[$i] -match '^\s*G0\s*0\b') {
        $pre[$i] = $rxXA.Replace($pre[$i], [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $axis=$m.Groups[1].Value; if ($axis -match '^[xXaA]$') { return $axis + $startXStr } return $m.Value })
        $g00Found=$true; break
      }
    }
    if (-not $g00Found) {
      $y=''; $z=''; $mY=[regex]::Match($startLine,'Y\s*([+-]?\d+(?:\.\d+)?)','IgnoreCase'); $mZ=[regex]::Match($startLine,'Z\s*([+-]?\d+(?:\.\d+)?)','IgnoreCase')
      if ($mY.Success) { $y = ' Y' + (Format-Fixed3 ([double]$mY.Groups[1].Value)) }
      if ($mZ.Success) { $z = ' Z' + (Format-Fixed3 ([double]$mZ.Groups[1].Value)) }
      $pre += ('G00 X' + $startXStr + ' A' + $startXStr + $y + $z)
    }
    $post=@(); if ($last -lt ($lines.Count-1)) { $post = $lines[($last+1)..($lines.Count-1)] }
    $lines = @($pre + $reseq + $post)
  } else { $lines = @($lines[0..($first-1)] + $reseq + $lines[($last+1)..($lines.Count-1)]) }
  return ($lines -join [Environment]::NewLine)
}

function Align-GCodeText { param([string]$text)
  $lines = $text -split "\r?\n"
  $items = @()
  $wCmd=0; $wX=0; $wY=0; $wA=0; $wZ=0
  foreach ($ln in $lines) {
    $code=$ln
    $comment=''
    if ($ln -match ';') {
      $parts=$ln.Split(';',2); $code=$parts[0]; $comment=';' + $parts[1]
    }
    $mCmd = [regex]::Match($code,'^\s*(G0?1)\b','IgnoreCase')
    if (-not $mCmd.Success) {
      $items += [PSCustomObject]@{ IsMotion=$false; Orig=$ln; Code=$code; Comment=$comment }
      continue
    }
    $cmd=$mCmd.Groups[1].Value.Trim().ToUpper()
    if ($cmd.Length -gt $wCmd) { $wCmd=$cmd.Length }
    $rxTok = [regex]'([A-Za-z])\s*([+-]?\d+(?:\.\d+)?)'
    $tokens = @{}
    foreach ($m in $rxTok.Matches($code)) {
      $k=$m.Groups[1].Value.ToUpper()
      $tokens[$k] = $k + (Format-Fixed3 ([double]$m.Groups[2].Value))
    }
    if ($tokens.ContainsKey('X')) { if ($tokens['X'].Length -gt $wX) { $wX=$tokens['X'].Length } }
    if ($tokens.ContainsKey('Y')) { if ($tokens['Y'].Length -gt $wY) { $wY=$tokens['Y'].Length } }
    if ($tokens.ContainsKey('A')) { if ($tokens['A'].Length -gt $wA) { $wA=$tokens['A'].Length } }
    if ($tokens.ContainsKey('Z')) { if ($tokens['Z'].Length -gt $wZ) { $wZ=$tokens['Z'].Length } }
    $rest = ($code -replace '^\s*G0?1\b','')
    $rest = ($rest -replace '([XYAZ])\s*([+-]?\d+(?:\.\d+)?)','').Trim()
    $items += [PSCustomObject]@{ IsMotion=$true; Cmd=$cmd; Toks=$tokens; Rest=$rest; Comment=$comment }
  }
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($it in $items) {
    if (-not $it.IsMotion) { $out.Add($it.Orig); continue }
    $cmdPad = $it.Cmd.PadRight($wCmd)

    $xCol = ''
    if ($it.Toks.ContainsKey('X')) { $xCol = $it.Toks['X'] }
    $xCol = $xCol.PadRight([Math]::Max(1,$wX)+2)

    $yCol = ''
    if ($it.Toks.ContainsKey('Y')) { $yCol = $it.Toks['Y'] }
    $yCol = $yCol.PadRight([Math]::Max(1,$wY)+2)

    $aCol = ''
    if ($it.Toks.ContainsKey('A')) { $aCol = $it.Toks['A'] }
    $aCol = $aCol.PadRight([Math]::Max(1,$wA)+2)

    $zCol = ''
    if ($it.Toks.ContainsKey('Z')) { $zCol = $it.Toks['Z'] }
    $zCol = $zCol.PadRight([Math]::Max(1,$wZ))

    $line = ($cmdPad + ' ' + $xCol + ' ' + $yCol + ' ' + $aCol + ' ' + $zCol).TrimEnd()
    if ($it.Rest) { $line += ('  ' + $it.Rest) }
    if ($it.Comment) { if (-not $line.EndsWith(' ')) { $line += ' ' }; $line += $it.Comment }
    $out.Add($line)
  }
  return ($out -join [Environment]::NewLine)
}

function Extract-XYPoints { param([string]$text)
  $lines = $text -split "\r?\n"; $rxX = [regex]'X\s*([+-]?\d+(?:\.\d+)?)'; $rxY = [regex]'Y\s*([+-]?\d+(?:\.\d+)?)'
  $pts = New-Object System.Collections.Generic.List[object]
  foreach ($ln in $lines) { if ($ln -match '^\s*G0?1\b') { $mx=$rxX.Match($ln); $my=$rxY.Match($ln); if ($mx.Success -and $my.Success) { $pts.Add([PSCustomObject]@{ X=[double]$mx.Groups[1].Value; Y=[double]$my.Groups[1].Value }) } } }
  return $pts
}

function Render-XYPlotBitmap { param([string]$text)
  Add-Type -AssemblyName System.Drawing
  $pts = Extract-XYPoints -text $text; if ($pts.Count -lt 2) { return $null }
  $minX = ($pts | Measure-Object -Property X -Minimum).Minimum; $maxX = ($pts | Measure-Object -Property X -Maximum).Maximum
  $minY = ($pts | Measure-Object -Property Y -Minimum).Minimum; $maxY = ($pts | Measure-Object -Property Y -Maximum).Maximum
  $w = 900; $h = 600; $pad = 50; $tick = 5; $tickPix = 6
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'HighQuality'; $g.Clear([System.Drawing.Color]::White)
  $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(32,32,32)), 1.6
  $axisPen = New-Object System.Drawing.Pen ([System.Drawing.Color]::LightGray), 1
  $tickPen = New-Object System.Drawing.Pen ([System.Drawing.Color]::Gray), 1
  $arrowPen = New-Object System.Drawing.Pen ([System.Drawing.Color]::DarkSlateGray), 1.2
  $font = New-Object System.Drawing.Font('Segoe UI', 8)
  $sx = if ($maxX -ne $minX) { ($w - 2*$pad) / ($maxX - $minX) } else { 1.0 }
  $sy = if ($maxY -ne $minY) { ($h - 2*$pad) / ($maxY - $minY) } else { 1.0 }
  function MapPoint([double]$x, [double]$y) { $px = $pad + ($x - $minX) * $sx; $py = $h - ($pad + ($y - $minY) * $sy); return (New-Object System.Drawing.Point -ArgumentList ([int][Math]::Round($px)), ([int][Math]::Round($py))) }
  function DrawArrowHead([double]$x0,[double]$y0,[double]$x1,[double]$y1,[double]$size) {
    $dx=$x1-$x0; $dy=$y1-$y0; $len=[math]::Sqrt($dx*$dx + $dy*$dy); if ($len -lt 0.1) { return }
    $ux=$dx/$len; $uy=$dy/$len
    $tipX=$x1; $tipY=$y1
    $baseX=$tipX - $ux*$size; $baseY=$tipY - $uy*$size
    $px=-$uy; $py=$ux; $wing=$size*0.6
    $lx=$baseX + $px*$wing; $ly=$baseY + $py*$wing
    $rx=$baseX - $px*$wing; $ry=$baseY - $py*$wing
    $pTip = New-Object System.Drawing.Point ([int][math]::Round($tipX)),([int][math]::Round($tipY))
    $pL   = New-Object System.Drawing.Point ([int][math]::Round($lx)),([int][math]::Round($ly))
    $pR   = New-Object System.Drawing.Point ([int][math]::Round($rx)),([int][math]::Round($ry))
    $g.DrawLine($arrowPen, $pTip, $pL)
    $g.DrawLine($arrowPen, $pTip, $pR)
  }

  # Axes
  $hasX0 = ($minY -le 0 -and $maxY -ge 0); $hasY0 = ($minX -le 0 -and $maxX -ge 0)
  if ($hasX0) { $p1 = MapPoint $minX 0; $p2 = MapPoint $maxX 0; $g.DrawLine($axisPen, $p1, $p2) } else { $p1 = MapPoint $minX $minY; $p2 = MapPoint $maxX $minY; $g.DrawLine($axisPen, $p1, $p2) }
  if ($hasY0) { $p1 = MapPoint 0 $minY; $p2 = MapPoint 0 $maxY; $g.DrawLine($axisPen, $p1, $p2) } else { $p1 = MapPoint $minX $minY; $p2 = MapPoint $minX $maxY; $g.DrawLine($axisPen, $p1, $p2) }
  # Ticks every 5 units
  $xStart = [math]::Floor($minX / $tick) * $tick; $xEnd = [math]::Ceiling($maxX / $tick) * $tick
  $yStart = [math]::Floor($minY / $tick) * $tick; $yEnd = [math]::Ceiling($maxY / $tick) * $tick
  $yAxisVal = if ($hasX0) { 0 } else { $minY }
  for ($xv = $xStart; $xv -le $xEnd; $xv += $tick) { $p = MapPoint $xv $yAxisVal; $pTop = New-Object System.Drawing.Point ($p.X, [Math]::Max(0, $p.Y - [int]($tickPix/2))); $pBot = New-Object System.Drawing.Point ($p.X, [Math]::Min($h-1, $p.Y + [int]($tickPix/2))); $g.DrawLine($tickPen, $pTop, $pBot) }
  $xAxisVal = if ($hasY0) { 0 } else { $minX }
  for ($yv = $yStart; $yv -le $yEnd; $yv += $tick) { $p = MapPoint $xAxisVal $yv; $pL = New-Object System.Drawing.Point ([Math]::Max(0, $p.X - [int]($tickPix/2)), $p.Y); $pR = New-Object System.Drawing.Point ([Math]::Min($w-1, $p.X + [int]($tickPix/2)), $p.Y); $g.DrawLine($tickPen, $pL, $pR) }

  # Polyline and arrowheads along the path
  $screenPts = New-Object System.Collections.Generic.List[System.Drawing.Point]
  for ($i=0; $i -lt $pts.Count; $i++) { $screenPts.Add((MapPoint $pts[$i].X $pts[$i].Y)) }
  for ($i=1; $i -lt $screenPts.Count; $i++) { $g.DrawLine($pen, $screenPts[$i-1], $screenPts[$i]) }
  $spacingPx = 60.0; $acc = 0.0; $nextAt = $spacingPx
  for ($i=1; $i -lt $screenPts.Count; $i++) {
    $p0 = $screenPts[$i-1]; $p1 = $screenPts[$i]
    $dx = [double]($p1.X - $p0.X); $dy = [double]($p1.Y - $p0.Y); $seg = [math]::Sqrt($dx*$dx + $dy*$dy)
    if ($seg -le 0) { continue }
    while ($acc + $seg -ge $nextAt) {
      $t = ($nextAt - $acc) / $seg; if ($t -lt 0) { $t = 0 } elseif ($t -gt 1) { $t = 1 }
      $ax = $p0.X + $dx*$t; $ay = $p0.Y + $dy*$t
      $bx = $p0.X + $dx*([math]::Min(1.0, $t + 0.01)); $by = $p0.Y + $dy*([math]::Min(1.0, $t + 0.01))
      DrawArrowHead $ax $ay $bx $by 8.0
      $nextAt += $spacingPx
    }
    $acc += $seg
  }

  $g.DrawString(("X: {0} .. {1}" -f $minX, $maxX), $font, [System.Drawing.Brushes]::Black, 5, 5)
  $g.DrawString(("Y: {0} .. {1}" -f $minY, $maxY), $font, [System.Drawing.Brushes]::Black, 5, 20)
  return $bmp
}

# UI
$form = New-Object System.Windows.Forms.Form
$form.Text = 'G-code Tools (Flip + Offset + Ordering + Plot)'
$form.Size = New-Object System.Drawing.Size(780, 600)
$form.StartPosition = 'CenterScreen'

$lblFile = New-Object System.Windows.Forms.Label; $lblFile.Text='Input file:'; $lblFile.Location=New-Object System.Drawing.Point(12,15); $lblFile.AutoSize=$true; $form.Controls.Add($lblFile)
$txtFile = New-Object System.Windows.Forms.TextBox; $txtFile.Location=New-Object System.Drawing.Point(90,12); $txtFile.Size=New-Object System.Drawing.Size(560,22); $form.Controls.Add($txtFile)
$btnBrowse = New-Object System.Windows.Forms.Button; $btnBrowse.Text='Browse...'; $btnBrowse.Location=New-Object System.Drawing.Point(660,10)
$btnBrowse.Add_Click({
  $ofd = New-Object System.Windows.Forms.OpenFileDialog
  $ofd.Filter = 'G-code/Text (*.gcode;*.nc;*.txt)|*.gcode;*.nc;*.txt|All files (*.*)|*.*'
  if ($ofd.ShowDialog() -eq 'OK') {
    $txtFile.Text = $ofd.FileName
    try {
      $raw = Get-Content -Raw -Path $ofd.FileName -Encoding UTF8
      $ex = Get-Extents -text $raw -axis 'X'
      $ey = Get-Extents -text $raw -axis 'Y'
      $cxStr = 'n/a'
      if ($ex) { $cxStr = [string](([double]$ex.Min + [double]$ex.Max)/2.0) }
      $cyStr = 'n/a'
      if ($ey) { $cyStr = [string](([double]$ey.Min + [double]$ey.Max)/2.0) }
      $exRange = 'n/a'
      if ($ex) { $exRange = "$($ex.Min) .. $($ex.Max)" }
      $eyRange = 'n/a'
      if ($ey) { $eyRange = "$($ey.Min) .. $($ey.Max)" }
      $lblInfo.Text = "Extents  X: $exRange   Y: $eyRange   Auto centers  CX=$cxStr  CY=$cyStr"
    } catch {
      $lblInfo.Text = 'Could not read file extents.'
    }
  }
});
$form.Controls.Add($btnBrowse)

$grpOps = New-Object System.Windows.Forms.GroupBox; $grpOps.Text='Operations'; $grpOps.Location=New-Object System.Drawing.Point(12,50); $grpOps.Size=New-Object System.Drawing.Size(360,160); $form.Controls.Add($grpOps)
$chkFlipX = New-Object System.Windows.Forms.CheckBox; $chkFlipX.Text='Flip X and A'; $chkFlipX.Location=New-Object System.Drawing.Point(16,28); $chkFlipX.Checked=$true; $grpOps.Controls.Add($chkFlipX)
$chkFlipY = New-Object System.Windows.Forms.CheckBox; $chkFlipY.Text='Flip Y and Z'; $chkFlipY.Location=New-Object System.Drawing.Point(16,56); $grpOps.Controls.Add($chkFlipY)
$lblOffX = New-Object System.Windows.Forms.Label; $lblOffX.Text='Offset X/A:'; $lblOffX.Location=New-Object System.Drawing.Point(16,90); $lblOffX.AutoSize=$true; $grpOps.Controls.Add($lblOffX)
$numOffX = New-Object System.Windows.Forms.NumericUpDown; $numOffX.Location=New-Object System.Drawing.Point(100,88); $numOffX.DecimalPlaces=3; $numOffX.Increment=0.100; $numOffX.Minimum=-100000; $numOffX.Maximum=100000; $grpOps.Controls.Add($numOffX)
$lblOffY = New-Object System.Windows.Forms.Label; $lblOffY.Text='Offset Y/Z:'; $lblOffY.Location=New-Object System.Drawing.Point(16,120); $lblOffY.AutoSize=$true; $grpOps.Controls.Add($lblOffY)
$numOffY = New-Object System.Windows.Forms.NumericUpDown; $numOffY.Location=New-Object System.Drawing.Point(100,118); $numOffY.DecimalPlaces=3; $numOffY.Increment=0.100; $numOffY.Minimum=-100000; $numOffY.Maximum=100000; $grpOps.Controls.Add($numOffY)

$grpCenter = New-Object System.Windows.Forms.GroupBox; $grpCenter.Text='Mirror Center'; $grpCenter.Location=New-Object System.Drawing.Point(390,50); $grpCenter.Size=New-Object System.Drawing.Size(360,160); $form.Controls.Add($grpCenter)
$chkAutoCenter = New-Object System.Windows.Forms.CheckBox; $chkAutoCenter.Text='Auto from extents'; $chkAutoCenter.Location=New-Object System.Drawing.Point(16,28); $chkAutoCenter.Checked=$true; $grpCenter.Controls.Add($chkAutoCenter)
$lblCX = New-Object System.Windows.Forms.Label; $lblCX.Text='Center X:'; $lblCX.Location=New-Object System.Drawing.Point(16,60); $lblCX.AutoSize=$true; $grpCenter.Controls.Add($lblCX)
$numCX = New-Object System.Windows.Forms.NumericUpDown; $numCX.Location=New-Object System.Drawing.Point(100,58); $numCX.DecimalPlaces=3; $numCX.Increment=0.100; $numCX.Minimum=-100000; $numCX.Maximum=100000; $numCX.Enabled=$false; $grpCenter.Controls.Add($numCX)
$lblCY = New-Object System.Windows.Forms.Label; $lblCY.Text='Center Y:'; $lblCY.Location=New-Object System.Drawing.Point(16,90); $lblCY.AutoSize=$true; $grpCenter.Controls.Add($lblCY)
$numCY = New-Object System.Windows.Forms.NumericUpDown; $numCY.Location=New-Object System.Drawing.Point(100,88); $numCY.DecimalPlaces=3; $numCY.Increment=0.100; $numCY.Minimum=-100000; $numCY.Maximum=100000; $numCY.Enabled=$false; $grpCenter.Controls.Add($numCY)
$chkAutoCenter.Add_CheckedChanged({ $enable = -not $chkAutoCenter.Checked; $numCX.Enabled=$enable; $numCY.Enabled=$enable })

$grpOrder = New-Object System.Windows.Forms.GroupBox; $grpOrder.Text='Ordering (X axis)'; $grpOrder.Location=New-Object System.Drawing.Point(12,220); $grpOrder.Size=New-Object System.Drawing.Size(360,70); $form.Controls.Add($grpOrder)
$rbKeep = New-Object System.Windows.Forms.RadioButton; $rbKeep.Text='Keep original'; $rbKeep.Location=New-Object System.Drawing.Point(16,28); $rbKeep.Checked=$true; $grpOrder.Controls.Add($rbKeep)
$rbLR = New-Object System.Windows.Forms.RadioButton; $rbLR.Text='Left → Right'; $rbLR.Location=New-Object System.Drawing.Point(140,28); $grpOrder.Controls.Add($rbLR)
$rbRL = New-Object System.Windows.Forms.RadioButton; $rbRL.Text='Right → Left'; $rbRL.Location=New-Object System.Drawing.Point(250,28); $grpOrder.Controls.Add($rbRL)

$lblInfo = New-Object System.Windows.Forms.Label; $lblInfo.Text='Load a file to see extents.'; $lblInfo.Location=New-Object System.Drawing.Point(390,220); $lblInfo.Size=New-Object System.Drawing.Size(360,70); $form.Controls.Add($lblInfo)

$txtPreview = New-Object System.Windows.Forms.TextBox; $txtPreview.Multiline=$true; $txtPreview.ScrollBars='Vertical'; $txtPreview.Location=New-Object System.Drawing.Point(12,300); $txtPreview.Size=New-Object System.Drawing.Size(738,200); $txtPreview.Font=New-Object System.Drawing.Font('Consolas',9); $form.Controls.Add($txtPreview)

function Get-OrderMode() { if ($rbLR.Checked) { 'LeftRight' } elseif ($rbRL.Checked) { 'RightLeft' } else { 'Keep' } }

$btnPreview = New-Object System.Windows.Forms.Button; $btnPreview.Text='Preview'; $btnPreview.Location=New-Object System.Drawing.Point(12,510)
$btnPreview.Add_Click({ try { if (-not (Test-Path -LiteralPath $txtFile.Text)) { [System.Windows.Forms.MessageBox]::Show('Select an input file.') | Out-Null; return }
  $outTxt = Process-GCode -inputPath $txtFile.Text -flipX $chkFlipX.Checked -flipY $chkFlipY.Checked -offsetX ([double]$numOffX.Value) -offsetY ([double]$numOffY.Value) -autoCenter $chkAutoCenter.Checked -centerX ([Nullable[Double]]$numCX.Value) -centerY ([Nullable[Double]]$numCY.Value)
  $outTxt = Resequence-ByX -text $outTxt -mode (Get-OrderMode)
  $outTxt = Align-GCodeText $outTxt
  $lines = $outTxt -split "\r?\n"; $preview = ($lines | Select-Object -First 200) -join [Environment]::NewLine; $txtPreview.Text = $preview
} catch { [System.Windows.Forms.MessageBox]::Show('Error: ' + $_.Exception.Message) | Out-Null } }); $form.Controls.Add($btnPreview)

$btnPlot = New-Object System.Windows.Forms.Button; $btnPlot.Text='Plot Preview'; $btnPlot.Location=New-Object System.Drawing.Point(100,510)
$btnPlot.Add_Click({ try { if (-not (Test-Path -LiteralPath $txtFile.Text)) { [System.Windows.Forms.MessageBox]::Show('Select an input file.') | Out-Null; return }
  $outTxt = Process-GCode -inputPath $txtFile.Text -flipX $chkFlipX.Checked -flipY $chkFlipY.Checked -offsetX ([double]$numOffX.Value) -offsetY ([double]$numOffY.Value) -autoCenter $chkAutoCenter.Checked -centerX ([Nullable[Double]]$numCX.Value) -centerY ([Nullable[Double]]$numCY.Value)
  $outTxt = Resequence-ByX -text $outTxt -mode (Get-OrderMode)
  $bmp = Render-XYPlotBitmap -text $outTxt
  if ($bmp -eq $null) { [System.Windows.Forms.MessageBox]::Show('No XY data to plot.') | Out-Null; return }
  $dlg = New-Object System.Windows.Forms.Form; $dlg.Text='XY Plot Preview'; $dlg.Size=New-Object System.Drawing.Size(940,680)
  $pb = New-Object System.Windows.Forms.PictureBox; $pb.Dock='Fill'; $pb.Image=$bmp; $pb.SizeMode='Zoom'; $dlg.Controls.Add($pb)
  $btnSavePng = New-Object System.Windows.Forms.Button; $btnSavePng.Text='Save PNG'; $btnSavePng.Size=New-Object System.Drawing.Size(90,28); $btnSavePng.Location=New-Object System.Drawing.Point(10,10)
  $btnSavePng.Add_Click({ $sfd=New-Object System.Windows.Forms.SaveFileDialog; $sfd.Filter='PNG Image (*.png)|*.png'; $sfd.FileName = ([System.IO.Path]::GetFileNameWithoutExtension($txtFile.Text) + '_plot.png'); if ($sfd.ShowDialog() -eq 'OK') { $bmp.Save($sfd.FileName, [System.Drawing.Imaging.ImageFormat]::Png) } })
  $dlg.Controls.Add($btnSavePng); [void]$dlg.ShowDialog()
} catch { [System.Windows.Forms.MessageBox]::Show('Error: ' + $_.Exception.Message) | Out-Null } }); $form.Controls.Add($btnPlot)

$btnSave = New-Object System.Windows.Forms.Button; $btnSave.Text='Process && Save As...'; $btnSave.Location=New-Object System.Drawing.Point(220,510)
$btnSave.Add_Click({ try { if (-not (Test-Path -LiteralPath $txtFile.Text)) { [System.Windows.Forms.MessageBox]::Show('Select an input file.') | Out-Null; return }
  $outTxt = Process-GCode -inputPath $txtFile.Text -flipX $chkFlipX.Checked -flipY $chkFlipY.Checked -offsetX ([double]$numOffX.Value) -offsetY ([double]$numOffY.Value) -autoCenter $chkAutoCenter.Checked -centerX ([Nullable[Double]]$numCX.Value) -centerY ([Nullable[Double]]$numCY.Value)
  $outTxt = Resequence-ByX -text $outTxt -mode (Get-OrderMode)
  $outTxt = Align-GCodeText $outTxt
  $sfd = New-Object System.Windows.Forms.SaveFileDialog; $baseName=[System.IO.Path]::GetFileNameWithoutExtension($txtFile.Text); $ext=[System.IO.Path]::GetExtension($txtFile.Text)
  $suffix=''; if ($chkFlipX.Checked -and $chkFlipY.Checked) { $suffix='_xy' } elseif ($chkFlipX.Checked) { $suffix='_x' } elseif ($chkFlipY.Checked) { $suffix='_y' }; if ($rbLR.Checked) { $suffix += '_lr' } elseif ($rbRL.Checked) { $suffix += '_rl' }
  $sfd.FileName = "$baseName`_out$suffix$ext"; $sfd.Filter='G-code/Text (*.gcode;*.nc;*.txt)|*.gcode;*.nc;*.txt|All files (*.*)|*.*'
  if ($sfd.ShowDialog() -eq 'OK') { Set-Content -LiteralPath $sfd.FileName -Value $outTxt -Encoding UTF8; [System.Windows.Forms.MessageBox]::Show('Saved: ' + $sfd.FileName) | Out-Null }
} catch { [System.Windows.Forms.MessageBox]::Show('Error: ' + $_.Exception.Message) | Out-Null } }); $form.Controls.Add($btnSave)

$btnClose = New-Object System.Windows.Forms.Button; $btnClose.Text='Close'; $btnClose.Location=New-Object System.Drawing.Point(680,510); $btnClose.Add_Click({ $form.Close() }); $form.Controls.Add($btnClose)

[void]$form.ShowDialog()


