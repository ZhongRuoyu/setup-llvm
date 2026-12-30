#!/usr/bin/env pwsh

$ErrorActionPreference = "Stop"

$global:LLVM_PATH = ""

function Get-FromGitHubAPI {
  param(
    [string]$endpoint
  )

  $headers = @{}
  if (Test-Path env:SETUP_LLVM_GITHUB_TOKEN) {
    $headers["Authorization"] = "Bearer $env:SETUP_LLVM_GITHUB_TOKEN"
  }
  return Invoke-RestMethod "https://api.github.com/$endpoint" -Headers $headers
}

function Get-LLVMAvailableReleases {
  $arch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") {
    "aarch64"
  } else {
    "x86_64"
  }

  Write-Host "Fetching LLVM release list from GitHub..."
  $releases = for ($page = 1; $true; ++$page) {
    $endpoint = "repos/llvm/llvm-project/releases?page=$page&per_page=100"
    $releases_on_page = Get-FromGitHubAPI $endpoint
    if ($releases_on_page.Count -eq 0) {
      break
    }
    foreach ($release in $releases_on_page) {
      if ($release.draft -or $release.prerelease) {
        continue
      }
      if ($release.tag_name -notmatch "^llvmorg-(\d+\.\d+\.\d+)$") {
        continue
      }

      # Windows archives can appear at different times for each architecture.
      $version = $Matches[1]
      $basename = "clang+llvm-$version-$arch-pc-windows-msvc"
      $asset = $release.assets | Where-Object {
        $_.name -ceq "$basename.tar.xz" -and $_.state -eq "uploaded"
      }
      if ($asset) {
        [PSCustomObject]@{
          Version = [version]$version
          ArchiveBaseName = $basename
          Url = $asset.browser_download_url
        }
      }
    }
  }
  Write-Host "Found $($releases.Count) stable LLVM releases for Windows $arch."
  return $releases | Sort-Object -Property Version -Descending
}

function Install-LLVM {
  param(
    [PSCustomObject]$release
  )

  $version_full = $release.Version
  $target = "$env:LOCALAPPDATA\Programs\llvm-$version_full"
  Write-Host "Installing LLVM $version_full to $target"
  New-Item -ItemType Directory -Force -Path $target | Out-Null
  Set-Location $target

  $archive_basename = $release.ArchiveBaseName
  $archive_tar = "$archive_basename.tar"
  $archive = "$archive_tar.xz"
  try {
    Write-Host "Downloading $archive from GitHub release..."
    Invoke-WebRequest $release.Url -OutFile $archive
  }
  catch {
    Write-Warning "Failed to download LLVM $version_full from GitHub release."
    return $false
  }

  # tar on Windows hangs while extracting .tar.xz archives, so we process the
  # archive in two steps instead.
  # https://github.com/libarchive/libarchive/issues/1419

  Write-Host "Decompressing $archive"
  unxz $archive
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Failed to decompress $archive"
    return $false
  }

  Write-Host "Extracting $archive_tar"
  tar -xf $archive_tar
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Failed to extract $archive_tar"
    return $false
  }

  Remove-Item -Force $archive_tar
  Get-ChildItem -Force $archive_basename | Move-Item -Force -Destination $target

  $(
    Write-Output "$target\bin"
    Get-Content $env:GITHUB_PATH -Raw
  ) | Set-Content $env:GITHUB_PATH
  $env:PATH = "$target\bin;$env:PATH"

  $global:LLVM_PATH = $target
  Write-Host "Added $target\bin to PATH."
  return $true
}

function Install-LLVMFromChocolatey {
  param(
    [string]$version
  )

  Write-Host "Trying LLVM $version from Chocolatey..."
  $incremented_version = [int]$version + 1
  $url = "https://community.chocolatey.org/api/v2/Packages()?`$filter=(Id eq 'llvm') and (IsPrerelease eq false) and (Version ge '$version') and (Version lt '$incremented_version')"
  $versions = while ($url) {
    $feed = ([xml](Invoke-WebRequest $url).Content).feed
    $feed.entry.properties.Version
    $url = ($feed.link | Where-Object { $_.rel -eq "next" }).href
  }
  $version_full = $versions |
  Sort-Object -Descending { [version] $_ } |
  Select-Object -First 1
  if (!$version_full) {
    Write-Warning "No LLVM $version package was found on Chocolatey."
    return $false
  }

  Write-Host "Installing Chocolatey package llvm $version_full"
  choco install llvm `
    --allow-downgrade `
    --no-progress `
    --yes `
    --version="$version_full"
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Chocolatey failed to install LLVM $version_full"
    return $false
  }

  $target = "$env:PROGRAMFILES\LLVM"
  $(
    Write-Output "$target\bin"
    Get-Content $env:GITHUB_PATH -Raw
  ) | Set-Content $env:GITHUB_PATH
  $env:PATH = "$target\bin;$env:PATH"

  $global:LLVM_PATH = $target
  Write-Host "Added $target\bin to PATH."
  return $true
}

function Test-Sanity {
  param(
    [string]$version
  )

  Write-Host "Verifying clang resolves to LLVM major version $version"
  $version_full = (
    clang --version |
    Select-Object -First 1 |
    Select-String -Pattern "\d+(\.\d+)*"
  ).Matches.Value
  if ($version_full.split(".")[0] -ne $version) {
    Write-Error "Expected LLVM major version $version, got $version_full"
    exit 1
  }
}

$LLVM_VERSION = $env:LLVM_VERSION
$release = Get-LLVMAvailableReleases |
Where-Object { !$LLVM_VERSION -or $LLVM_VERSION -eq $_.Version.Major } |
Select-Object -First 1
if (!$LLVM_VERSION) {
  if (!$release) {
    Write-Error "No stable LLVM release with a Windows archive was found."
  }
  Write-Host "No LLVM version requested; using the latest available release."
  $LLVM_VERSION = $release.Version.Major
} elseif (!$release) {
  Write-Warning "No Windows archive for LLVM $LLVM_VERSION was found on GitHub."
}
Write-Host "Installing LLVM version: $LLVM_VERSION"
if ($release -and (Install-LLVM -release $release)) {
  Write-Host "Installed LLVM $LLVM_VERSION from GitHub release archive."
} elseif (Install-LLVMFromChocolatey -version $LLVM_VERSION) {
  Write-Host "Installed LLVM $LLVM_VERSION from Chocolatey."
} else {
  Write-Error "Failed to install LLVM $LLVM_VERSION"
  exit 1
}
Test-Sanity -version $LLVM_VERSION

Write-Output "LLVM $LLVM_VERSION has been installed to $global:LLVM_PATH"
Write-Output "LLVM_PATH=$global:LLVM_PATH" | Set-Content "$env:GITHUB_ENV"
