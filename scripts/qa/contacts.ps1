# PowerShell 7 / Windows · Render a labeled QA review board from previously captured UI.
param([Parameter(Mandatory)][string]$InputDir, [Parameter(Mandatory)][string]$OutputDir,
 [int]$Across=4, [int]$Rows=2, [int]$Width=310, [int]$Height=670,
 [int]$From=0,[int]$Count=10000, [string]$Pattern='.*', [string]$Label='sheet', [switch]$Compact)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
$items = @(Get-ChildItem -LiteralPath $InputDir -File | Where-Object { $_.Extension -match '^\.(jpe?g|png)$' -and $_.BaseName -match $Pattern } | Sort-Object Name | Select-Object -Skip $From -First $Count)
if(!$items.Count) {throw 'No rendered frames in directory'}
$out=New-Item -ItemType Directory -Force -Path $OutputDir
$font=New-Object System.Drawing.Font('Segoe UI',9)
$per=$Across*$Rows
for($n=0; $n -lt $items.Count; $n+=$per) {
 $max=[Math]::Min($n+$per,$items.Count)
 $h=[int]([Math]::Ceiling(($max-$n)/$Across)*($Height+30))
 $pic=[System.Drawing.Bitmap]::new([int](($Width+6)*$Across),$h)
 $g=[System.Drawing.Graphics]::FromImage($pic)
 $g.Clear([System.Drawing.Color]::FromArgb(40,46,55))
 $g.InterpolationMode=[System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
 for($j=$n;$j -lt $max;$j++){
   $frame=[Drawing.Image]::FromFile($items[$j].FullName)
   try {
    $k=[Math]::Min($Width/$frame.Width,$Height/$frame.Height)
    $w=[int]($frame.Width*$k); $z=[int]($frame.Height*$k)
    $left=[int]((($j-$n)%$Across)*($Width+6)+3); $top=[int]([Math]::Floor(($j-$n)/$Across)*($Height+30))
    $g.DrawImage($frame,[int]($left+($Width-$w)/2),[int]($top+26),$w,$z)
    $caption=$items[$j].BaseName
    if ($Compact -and $caption -match '^(\d+)ms-f(\d+)$') { $caption=([int]$Matches[1]).ToString()+' f'+([int]$Matches[2]).ToString() }
    $g.DrawString($caption,$font,[Drawing.Brushes]::White,[single]$left,[single]($top+3))
   } finally {$frame.Dispose()}
 }
 $file=Join-Path $out.FullName ('{0}-{1:D3}.png' -f $Label, [int]($n/$per+1))
 $pic.Save($file,[Drawing.Imaging.ImageFormat]::Png);$g.Dispose();$pic.Dispose()
 Write-Output ($file + ' ' + [string]($max-$n))
}
$font.Dispose()
