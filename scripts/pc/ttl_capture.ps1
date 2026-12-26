param(
  [string]$Port = "COM3",
  [int]$Baud = 115200,
  [int]$Minutes = 15,
  [string]$Log = "C:\temp\ttl.log",
  [string]$CmdFile = "C:\temp\ttl_cmd.txt"
)

$sp = New-Object System.IO.Ports.SerialPort($Port, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 300
$sp.WriteTimeout = 500
$sp.DtrEnable = $false
$sp.RtsEnable = $false
try { $sp.Open() } catch { "OPEN FAILED: $($_.Exception.Message)" | Tee-Object -FilePath $Log -Append; exit 1 }
"=== capture start $(Get-Date -Format 'HH:mm:ss') on $Port @ $Baud ===" | Out-File -FilePath $Log -Append -Encoding utf8

$deadline = (Get-Date).AddMinutes($Minutes)
$buf = New-Object System.Text.StringBuilder
while ((Get-Date) -lt $deadline) {
  # 允许外部注入命令
  if (Test-Path -LiteralPath $CmdFile) {
    $cmd = Get-Content -LiteralPath $CmdFile -Raw -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $CmdFile -Force -ErrorAction SilentlyContinue
    if ($cmd) {
      $sp.Write($cmd)
      ">>> TX: $($cmd -replace "`r","\r" -replace "`n","\n")" | Out-File -FilePath $Log -Append -Encoding utf8
    }
  }
  try {
    $n = $sp.BytesToRead
    if ($n -gt 0) {
      $bytes = New-Object byte[] $n
      $read = $sp.Read($bytes, 0, $n)
      $text = [System.Text.Encoding]::UTF8.GetString($bytes, 0, $read)
      [void]$buf.Append($text)
      if ($buf.Length -gt 0) {
        $buf.ToString() | Out-File -FilePath $Log -Append -Encoding utf8 -NoNewline
        [void]$buf.Clear()
      }
    } else {
      Start-Sleep -Milliseconds 60
    }
  } catch [System.TimeoutException] {
    Start-Sleep -Milliseconds 30
  } catch {
    "!!! read error: $($_.Exception.Message)" | Out-File -FilePath $Log -Append -Encoding utf8
    Start-Sleep -Milliseconds 200
  }
}
$sp.Close()
"=== capture end $(Get-Date -Format 'HH:mm:ss') ===" | Out-File -FilePath $Log -Append -Encoding utf8
