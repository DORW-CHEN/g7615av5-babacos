param([int]$Seconds = 120)
$log = "C:\temp\uboot.log"
$sp = New-Object System.IO.Ports.SerialPort("COM3", 115200, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 200
$sp.WriteTimeout = 500
$sp.DtrEnable = $false
$sp.RtsEnable = $false
try { $sp.Open() } catch { "OPEN FAILED: $($_.Exception.Message)"; exit 1 }
"=== uboot interrupt $(Get-Date -Format 'HH:mm:ss') ===" | Out-File -FilePath $log -Encoding utf8
$buf = New-Object System.Text.StringBuilder
$deadline = (Get-Date).AddSeconds($Seconds)
$got = $false
$lastWrite = Get-Date
while ((Get-Date) -lt $deadline -and -not $got) {
  try {
    $n = $sp.BytesToRead
    if ($n -gt 0) {
      $tmp = New-Object byte[] $n
      $sp.Read($tmp, 0, $n) | Out-Null
      $s = [System.Text.Encoding]::ASCII.GetString($tmp)
      [void]$buf.Append($s)
      [System.IO.File]::AppendAllText($log, $s)
    }
  } catch { }
  $t = $buf.ToString()
  if ($t -match "U-Boot>|=>\s*$") { $got = $true; break }
  if (((Get-Date) - $lastWrite).TotalMilliseconds -gt 400) {
    try { $sp.Write("`r") } catch { }
    $lastWrite = Get-Date
  }
}
Start-Sleep -Milliseconds 300
try { $sp.Write("`r") } catch { }
Start-Sleep -Milliseconds 500
try {
  $n = $sp.BytesToRead
  if ($n -gt 0) { $tmp = New-Object byte[] $n; $sp.Read($tmp,0,$n) | Out-Null; [System.IO.File]::AppendAllText($log, [System.Text.Encoding]::ASCII.GetString($tmp)) }
} catch { }
$sp.Close()
"GOT_PROMPT=$got" | Out-File -FilePath $log -Append -Encoding utf8
"GOT_PROMPT=$got"
