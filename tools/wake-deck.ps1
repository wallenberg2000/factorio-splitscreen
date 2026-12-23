# Wakes the sleeping Steam Deck through the network cable in its dock (#30).
#   wake-deck.ps1          send the wake signal and wait until the Deck answers
#   wake-deck.ps1 -Setup   switch it on (asks for the password of the Deck), then test it once
# Wi-Fi is not used: with Wi-Fi wake-up on, the Deck froze during a night asleep (2026-12-22).
# The address of the dock's network port is in tools/deck.local (git-ignored: this repo is mirrored to a public one).
param([switch]$Setup)
$deck = 'deck@steamdeck'
$key = "$HOME\.ssh\pi_key"
$mac = (Get-Content "$PSScriptRoot\deck.local" -TotalCount 1).Trim()

# Looking up the name alone takes almost 3 s.
function Test-Deck {
    $c = New-Object Net.Sockets.TcpClient
    try { return ($c.ConnectAsync('steamdeck', 22).Wait(6000) -and $c.Connected) }
    catch { return $false } finally { $c.Close() }
}

function Send-Wake {
    $bytes = [byte[]]($mac -split ':' | ForEach-Object { [Convert]::ToByte($_, 16) })
    $packet = [byte[]](,0xFF * 6) + $bytes * 16
    # Out of every network card, so it also leaves by the right one next to a VPN.
    Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' } | ForEach-Object {
        $u = $null
        try {
            $u = New-Object Net.Sockets.UdpClient (New-Object Net.IPEndPoint ([Net.IPAddress]$_.IPAddress), 0)
            $u.EnableBroadcast = $true
            [void]$u.Send($packet, $packet.Length, '255.255.255.255', 9)
        } catch { } finally { if ($u) { $u.Close() } }
    }
}

function Wait-Awake([int]$Seconds) {
    $t = [Diagnostics.Stopwatch]::StartNew()
    while ($t.Elapsed.TotalSeconds -lt $Seconds) {
        Send-Wake
        if (Test-Deck) { Write-Host "The Deck is awake (after $([int]$t.Elapsed.TotalSeconds) s)."; return $true }
        Start-Sleep 2
    }
    return $false
}

if ($Setup) {
    if (-not (Test-Deck)) { Write-Host 'The Deck is asleep or off. Wake it with its power button and run this again.'; exit 1 }
    scp -q -i $key "$PSScriptRoot\deck-wake-setup.sh" "${deck}:deck-wake-setup.sh"
    Write-Host 'Type the password of the Deck (nothing shows while you type):'
    ssh -t -i $key $deck 'sudo bash deck-wake-setup.sh'
    if ($LASTEXITCODE -eq 3) { exit 3 }
    if ($LASTEXITCODE -ne 0) { Write-Host 'Setup did not finish.'; exit 1 }
    Write-Host 'Testing, takes about 2 minutes...'
    Start-Sleep 40
    $asleep = $false
    foreach ($i in 1..15) { if (-not (Test-Deck)) { $asleep = $true; break }; Start-Sleep 2 }
    if (-not $asleep) { Write-Host 'The Deck did not go to sleep, so the test says nothing.'; exit 1 }
    Start-Sleep 40
    if (Test-Deck) { Write-Host 'The Deck woke before the signal was sent, so the test says nothing.'; exit 1 }
    if (Wait-Awake 70) { Write-Host 'IT WORKS.'; exit 0 }
    Write-Host 'The signal did NOT wake it. The Deck wakes by itself within 2 minutes.'
    exit 1
}
if (Wait-Awake 60) { exit 0 }
Write-Host 'No answer. It only works from sleep, on the dock with a network cable in it, not when the Deck is switched off.'
exit 1
