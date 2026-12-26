param([string]$Cmd = "printenv", [int]$Wait = 8, [string]$Log = "C:\temp\uboot.log")
$sp = New-Object System.IO.Ports.SerialPort("COM3", 115200, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 200
$sp.DtrEnable = $false
$sp.RtsEnable = $false
try { $sp.Open() } catch { "OPEN FAILED: $($_.Exception.Message)"; exit 1 }
Start-Sleep -Milliseconds 300
$sp.Write("`r")
Start-Sleep -Milliseconds 300
$sp.DiscardInBuffer()
[System.IO.File]::AppendAllText($Log, "`r`n>>> TX: $Cmd`r`n")
$sp.Write("$Cmd`r")
$deadline = (Get-Date).AddSeconds($Wait)
$out = New-Object System.Text.StringBuilder
while ((Get-Date) -lt $deadline) {
  try {
    $n = $sp.BytesToRead
    if ($n -gt 0) {
      $tmp = New-Object byte[] $n
      $sp.Read($tmp,0,$n) | Out-Null
      $s = [System.Text.Encoding]::ASCII.GetString($tmp)
      [void]$out.Append($s)
      [System.IO.File]::AppendAllText($Log, $s)
    }
  } catch { }
  Start-Sleep -Milliseconds 100
}
$sp.Close()
$out.ToString()
