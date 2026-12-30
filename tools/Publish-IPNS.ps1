<#
Cold Storage Wallet independent IPNS publisher for Windows
Run .\Publish-IPNS.ps1 -Install as the logged-in Kubo user with the daemon online.
Specify -Kubo C:\path\to\ipfs.exe if needed. No administrator or API token required.
On installation and every 15 minutes while logged in, use only the latest successful
main IPFS workflow. Failed or pending runs stop publication. Pin the wrapped index
locally and sign with a dedicated key. Refresh after 12 hours. Retain all old pins.
Only the public name, release metadata, Kubo path, script and status are stored
in %LOCALAPPDATA%\ColdStorageWallet-IPNS. No site scripts are run by this task.
Keep Kubo's keystore backed up privately. Losing the key can lose this IPNS name.
The name is public and publication can associate this node with the site.
The gateway in address.txt is a candidate until checked from another network.
Neither this task nor its uninstaller modifies the Unstoppable Domains record.
Run with -Status to inspect the last result or -RemoveTask to stop future checks.
A workflow edit or change in directory layout needs a reviewed script update.
#>
# Windows PowerShell 5.1+. Run as the same user who runs Kubo.
[CmdletBinding()]
param([switch]$Install, [switch]$Status, [switch]$RemoveTask, [string]$Kubo)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:LOCALAPPDATA 'ColdStorageWallet-IPNS'
$task = 'ColdStorageWallet-IPNS'
$scriptFile = Join-Path $root 'Publish-IPNS.ps1'
$key = 'coldstoragewallet-site'
$repo = 'bradmt/unstoppable'
$workflow = '451847435'
$first = 'bafybeihvaza6rmnjokin3agnvmzmzer6mkltn4gwhigobv6a3g3rdw6vcy'
$wfDigest = 'a7bf4860a6624fa51906a3a689ba3639bb48da5bbb26b76b1f115592e16769e3'
$state = Join-Path $root 'published.json'
$identityFile = Join-Path $root 'public-name.txt'
$log = Join-Path $root 'last-check.txt'
$address = Join-Path $root 'address.txt'
if ($Status) {
    foreach ($file in @($log,$state,$address)) { if (Test-Path $file) { Get-Content $file } }
    Get-ScheduledTaskInfo -TaskName $task
    return
}
if ($RemoveTask) {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false
    Write-Host 'Stopped GitHub checks. Kubo keeps its key, pins and existing IPNS record.'
    return
}
[void][IO.Directory]::CreateDirectory($root)
function Save-Text($File,$Value) {
    $tmp = "$File.new"
    [IO.File]::WriteAllText($tmp,[string]$Value)
    if ([IO.File]::Exists($File)) { [IO.File]::Replace($tmp,$File,"$File.bak") }
    else { [IO.File]::Move($tmp,$File) }
}
function Report($Message) {
    $line = "$(Get-Date -Format o) $Message"
    Save-Text $log $line
    Write-Host $line
}
function Invoke-Kubo {
    $output = & $Kubo "--api=$api" '--timeout=180s' @args
    if ($LASTEXITCODE -ne 0) { throw "Kubo $($args[0]) failed ($LASTEXITCODE). Check the local daemon and network." }
    return ($output -join [Environment]::NewLine).Trim()
}
function Latest {
    $url = "https://api.github.com/repos/$repo/actions/workflows/$workflow/runs?branch=main&per_page=1"
    $runs = Invoke-RestMethod -Uri $url -Headers @{Accept='application/vnd.github+json';'User-Agent'='CSW-IPNS'} -TimeoutSec 45
    $r = $runs.workflow_runs[0]
    if (!$r -or $r.workflow_id -ne $workflow -or $r.path -ne '.github/workflows/ipfs.yml' -or
        $r.head_branch -ne 'main' -or $r.head_repository.full_name -ne $repo -or
        $r.repository.full_name -ne $repo -or $r.event -notin @('push','workflow_dispatch') -or
        $r.head_sha -cnotmatch '^[0-9a-f]{40}$' -or [long]$r.run_number -lt 16 -or
        $r.status -ne 'completed' -or $r.conclusion -ne 'success') {
        throw 'No eligible successful main release. Keeping the current name unchanged.'
    }
    return $r
}
function Publish-Site {
    $r = Latest
    $n = [long]$r.run_number
    $sha = $r.head_sha
    $old = $null
    if (Test-Path $state) {
        $old = Get-Content $state -Raw | ConvertFrom-Json
        if ($n -lt $old.run -or ($n -eq $old.run -and $sha -ne $old.commit)) { throw 'Refusing stale or conflicting release.' }
    }
    $names = Invoke-Kubo key list -l --ipns-base=base36
    $id = ''
    if ($names -cmatch "(?m)^(k[0-9a-z]{40,62}) +$key *\r?$") { $id = $Matches[1] }
    if (Test-Path $identityFile) {
        if (!$id -or $id -cne [IO.File]::ReadAllText($identityFile)) { throw 'IPNS key missing or changed. Restore the original Kubo key.' }
    } elseif (!$Install -or $old -or $id) { throw 'Missing identity file or existing key collision. Inspect the Kubo repository before continuing.' }
    if ($old -and $old.name -cne $id) { throw 'Stored identity mismatch.' }
    if ($old -and $n -eq $old.run -and !$Install -and
        ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$old.time) -lt 43200) {
        Report "Already published run $n. $($old.cid)"
        return
    }
    $source = "https://raw.githubusercontent.com/$repo/$sha"
    $wf = Join-Path $work 'workflow.yml'
    $html = Join-Path $work 'index.html'
    Invoke-WebRequest -Uri "$source/.github/workflows/ipfs.yml" -UseBasicParsing -OutFile $wf -TimeoutSec 45
    if ((Get-FileHash $wf -Algorithm SHA256).Hash -ne $wfDigest) { throw 'Release workflow changed. Review the publisher before updating.' }
    Invoke-WebRequest -Uri "$source/index.html" -UseBasicParsing -OutFile $html -TimeoutSec 60
    if ((Get-Item $html).Length -lt 1) { throw 'Empty homepage.' }
    if ((Get-Item $html).Length -gt 262144) { throw 'Review importer settings before publishing a multi-block homepage.' }
    $cid = Invoke-Kubo add --only-hash --cid-version=1 --raw-leaves=true -w -Q $html
    if ($cid -cnotmatch '^bafybei[a-z2-7]{52}$' -or ($n -eq 16 -and $cid -cne $first) -or
        ($old -and $n -eq $old.run -and $old.cid -cne $cid)) { throw 'Unexpected homepage CID.' }
    $actual = Invoke-Kubo add --pin=true --cid-version=1 --raw-leaves=true -w -Q $html
    if ($actual -cne $cid) { throw 'Local directory mismatch.' }
    $null = Invoke-Kubo pin ls --type=recursive $cid
    $again = Latest
    if ($again.id -ne $r.id -or $again.head_sha -ne $sha) { throw 'Release changed during the check. Retry later.' }
    if (!$id) {
        $id = Invoke-Kubo key gen --type=ed25519 --ipns-base=base36 $key
        if ($id -cnotmatch '^k[0-9a-z]{40,62}$') { throw 'Unexpected IPNS name.' }
        Save-Text $identityFile $id
    }
    $answer = Invoke-Kubo name publish "--key=$key" --ipns-base=base36 --lifetime=168h --ttl=5m -Q "/ipfs/$cid"
    if ($answer -cne $id) { throw 'Unexpected publisher identity.' }
    $target = Invoke-Kubo name resolve --nocache "/ipns/$id"
    if ($target -cne "/ipfs/$cid") { throw 'Local resolution did not confirm publication. Check again before sharing.' }
    $info = @{run=$n;commit=$sha;cid=$cid;name=$id;time=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
    Save-Text $state ($info | ConvertTo-Json)
    Save-Text $address "https://$id.ipns.dweb.link/`r`n/ipns/$id`r`n"
    Report "Kubo confirmed run $n at /ipfs/$cid. Public gateway check still required."
    Get-Content $address
}
$lock = [IO.File]::Open((Join-Path $root 'publisher.lock'),'OpenOrCreate','ReadWrite','None')
$work = Join-Path $root ([guid]::NewGuid().ToString())
try {
    [void][IO.Directory]::CreateDirectory($work)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $config = Join-Path $root 'kubo.txt'
    if (!$Kubo -and (Test-Path $config)) { $Kubo = [IO.File]::ReadAllText($config) }
    if (!$Kubo) { $Kubo = Join-Path $HOME 'Downloads\kubo_v0.43.2_windows-amd64\kubo\ipfs.exe' }
    if (!(Test-Path -LiteralPath $Kubo -PathType Leaf)) { throw 'Kubo not found. Supply -Kubo with the full path to your ipfs.exe.' }
    $Kubo = (Get-Item -LiteralPath $Kubo).FullName
    $ipfsHome = if ($env:IPFS_PATH) { $env:IPFS_PATH } else { Join-Path $HOME '.ipfs' }
    $api = [IO.File]::ReadAllText((Join-Path $ipfsHome 'api')).Trim()
    if ($api -notmatch '^/(ip4/127\.0\.0\.1|ip6/::1)/tcp/[0-9]{1,5}$') { throw 'Expected local Kubo API only.' }
    $null = Invoke-Kubo id '-f=<id>'
    if ($Install) {
        if ($PSCommandPath -ne $scriptFile) { Copy-Item -LiteralPath $PSCommandPath -Destination $scriptFile -Force }
        Save-Text $config $Kubo
        $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $action = New-ScheduledTaskAction -Execute $exe -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -File "' + $scriptFile + '"')
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(15) -RepetitionInterval (New-TimeSpan -Minutes 15)
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 12)
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        Write-Host "Registered $task for $user. Status files: $root"
    }
    Publish-Site
} catch {
    Report "ERROR: $($_.Exception.Message)"
    throw
} finally {
    if (Test-Path $work) { Remove-Item -LiteralPath $work -Recurse -Force }
    $lock.Dispose()
}
