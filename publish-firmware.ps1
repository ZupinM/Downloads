# Shared step for the firmware repos (called from their publish.ps1 after the build):
# runs <BuildDir>\generator.bat, copies the generated <Name>.bin + <Name>.ini to the St1 share folders
# (live copy + backup\v<version>), then into <Folder> here and publishes.
#   publish-firmware.ps1 -BuildDir <dir with generator.bat> -Name micro_fw -Folder Micro -Project 'Micro firmware' -SourceRepo <repo> -ShareFolders LORAFW,RS485
param(
    [Parameter(Mandatory)][string]$BuildDir,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$Folder,
    [Parameter(Mandatory)][string]$Project,
    [Parameter(Mandatory)][string]$SourceRepo,
    [string[]]$ShareFolders = @(),     # subfolders of \\St1\hfs\SIG_FW\SIG_TRA that ship this firmware
    [string]$Generator = 'generator.bat',   # generator script name inside BuildDir
    [string]$BackupPrefix = 'v',       # backup folder name prefix: v<version> firmware, b<version> bootloader
    [string]$Version                   # override when the generated .ini does not carry the real version
)
$ErrorActionPreference = 'Stop'
$downloads = $PSScriptRoot
$share = '\\St1\hfs\SIG_FW\SIG_TRA'

Push-Location $BuildDir
try {
    # run generator.bat as is, except the bare "checksum_generator.jar" call gets "java -jar" in front:
    # from a script cmd can't start a .jar by name (and the file association would use javaw without waiting)
    (Get-Content $Generator) -replace '^checksum_generator\.jar', 'java -jar checksum_generator.jar' | Set-Content generator_publish.bat
    Remove-Item "$Name.bin", "$Name.ini" -ErrorAction SilentlyContinue
    & cmd /c "$BuildDir\generator_publish.bat"
    if ($LASTEXITCODE -or -not (Test-Path "$Name.ini")) { throw "$Generator failed in $BuildDir" }
} finally { Pop-Location }

$version = if ($Version) { $Version } else { [regex]::Match((Get-Content "$BuildDir\$Name.ini" -Raw), 'version=(\d+)').Groups[1].Value }
if (-not $version) { throw "version not found in $Name.ini" }
# the published .ini carries the version the release is filed under (Helios compares it with the device)
if ($Version) {
    $ini = Get-Content "$BuildDir\$Name.ini" -Raw
    if ($ini -notmatch "(?m)^version=$Version\s*$") {
        Set-Content "$BuildDir\$Name.ini" ($ini -replace '(?m)^version=\d+', "version=$Version") -NoNewline
    }
}

# One version number = one binary: devices and Helios only load a higher version, so a changed build under a
# published number would reach nobody. Checked against the St1 share and the copy in this repo.
& "$downloads\push-binary.ps1" sync
$new = (Get-FileHash "$BuildDir\$Name.bin").Hash
$todo = 0
foreach ($dir in @($ShareFolders | ForEach-Object { "$share\$_" }) + (Join-Path $downloads $Folder)) {
    $old = if (Test-Path "$dir\$Name.ini") { [regex]::Match((Get-Content "$dir\$Name.ini" -Raw), 'version=(\d+)').Groups[1].Value }
    if ($old -and (Test-Path "$dir\$Name.bin")) {
        if ([int]$old -ge [int]$version -and (Get-FileHash "$dir\$Name.bin").Hash -ne $new) {
            throw "$Name ${version}: $dir already holds version $old with a different binary. NOT published - raise the version first."
        }
        if ([int]$old -eq [int]$version) { continue }   # this build is there already
    }
    $todo++
}
if (-not $todo) { Write-Host "publish-firmware: $Name $version is already published, nothing to do"; return }

# St1 share: live copy in the folder, archived copy in backup\v<version>
foreach ($f in $ShareFolders) {
    foreach ($dest in "$share\$f", "$share\$f\backup\$BackupPrefix$version") {
        New-Item -ItemType Directory -Force $dest | Out-Null
        Copy-Item "$BuildDir\$Name.bin", "$BuildDir\$Name.ini" $dest -Force
    }
    Write-Host "publish-firmware: copied $Name to $share\$f and backup\$BackupPrefix$version"
}

New-Item -ItemType Directory -Force (Join-Path $downloads $Folder) | Out-Null
Copy-Item "$BuildDir\$Name.bin", "$BuildDir\$Name.ini" (Join-Path $downloads $Folder) -Force
& "$downloads\push-binary.ps1" publish -Project $Project -File "$Folder/$Name.bin" -Version $version -SourceRepo $SourceRepo
