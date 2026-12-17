# PSWorkbench:Title=Список имён папок
# PSWorkbench:Target=Folder
<#
.SYNOPSIS
    Собирает имена папок и упорядочивает их по путям в другом каталоге.
.DESCRIPTION
    Поддерживает файловую систему и папки MTP-устройств, доступных через
    «Этот компьютер» в Проводнике Windows. Сопоставление имён выполняется
    без учёта регистра. При совпадении имён в SortPath выбирается первый
    найденный путь; порядок обхода может зависеть от источника.
    Не найденные в SortPath имена сортируются по собственному имени.
.PARAMETER SourcePath
    Каталог, из которого собираются имена папок.
.PARAMETER SortPath
    Каталог, в котором рекурсивно ищутся соответствующие имена.
.PARAMETER OutputFile
    Файл для списка имён в кодировке UTF-8 с BOM.
.PARAMETER Recurse
    Собирать имена из всех вложенных папок.
.PARAMETER LeafOnly
    Собирать только конечные папки. Подразумевает -Recurse.
.PARAMETER Unique
    Оставлять по одному вхождению каждого имени после сортировки.
.PARAMETER IncludeRootIfLeaf
    Включить имя SourcePath, если в источнике нет вложенных папок.
.PARAMETER Force
    Разрешить перезапись существующего файла результата.
.EXAMPLE
    .\GetFolderNames.ps1 -SourcePath 'Этот компьютер\Телефон\Внутренняя память\Music' -SortPath 'D:\Backup\Music' -OutputFile '.\sorted.txt' -LeafOnly -Unique
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory, Position = 0)][ValidateNotNullOrEmpty()][string]$SourcePath,
    [Parameter(Mandatory, Position = 1)][ValidateNotNullOrEmpty()][string]$SortPath,
    [Parameter(Mandatory, Position = 2)][ValidateNotNullOrEmpty()][string]$OutputFile,
    [switch]$Recurse,
    [switch]$LeafOnly,
    [switch]$Unique,
    [switch]$IncludeRootIfLeaf,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Get-SourceKind {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Container) { return 'FS' }
    if ([System.IO.Path]::IsPathRooted($Path) -or $Path.StartsWith('.')) {
        throw "Каталог файловой системы не найден: $Path"
    }
    $normalized = $Path.Trim().Replace('/', '\')
    if ($normalized -match '^(Этот компьютер|This PC)\\') { return 'MTP' }
    throw "Путь не найден. Для MTP укажите путь вида 'Этот компьютер\Устройство\Папка': $Path"
}

function Get-OrderKey {
    param([string]$Value)
    $builder = [System.Text.StringBuilder]::new()
    foreach ($character in $Value.ToCharArray()) {
        $code = [int][char]::ToUpperInvariant($character)
        if ($code -ge 0x0410 -and $code -le 0x042F) {
            $group = 3; $weight = ($code - 0x0410) * 2
            if ($code -gt 0x0415) { $weight++ }
        } elseif ($code -eq 0x0401) {
            $group = 3; $weight = 11
        } elseif ($code -ge 65 -and $code -le 90) {
            $group = 2; $weight = $code - 65
        } elseif ($code -ge 48 -and $code -le 57) {
            $group = 1; $weight = $code - 48
        } else {
            $group = 0; $weight = $code
        }
        [void]$builder.AppendFormat([System.Globalization.CultureInfo]::InvariantCulture, '{0}{1:D6}', $group, $weight)
    }
    return $builder.ToString()
}

function Open-MtpFolder {
    param([string]$Path)
    if (-not $IsWindows -and $PSVersionTable.PSVersion.Major -ge 6) {
        throw 'MTP через Windows Shell поддерживается только в Windows.'
    }
    $segments = @($Path.Trim().Replace('/', '\').Split('\') | Where-Object { $_ })
    if ($segments.Count -gt 0 -and $segments[0] -in @('Этот компьютер', 'This PC')) {
        $segments = @($segments | Select-Object -Skip 1)
    }
    if ($segments.Count -eq 0) { throw "Не указано имя MTP-устройства: $Path" }
    $shell = $null
    try {
        $shell = New-Object -ComObject Shell.Application
        $computer = $shell.NameSpace(17)
        if ($null -eq $computer) { throw 'Не удалось открыть «Этот компьютер» через Windows Shell.' }
        $device = @($computer.Items() | Where-Object { $_.IsFolder -and $_.Name -eq $segments[0] } | Select-Object -First 1)
        if ($device.Count -eq 0) { throw "MTP-устройство не найдено: $($segments[0])" }
        $folder = $device[0].GetFolder
        foreach ($segment in @($segments | Select-Object -Skip 1)) {
            $child = @($folder.Items() | Where-Object { $_.IsFolder -and $_.Name -eq $segment } | Select-Object -First 1)
            if ($child.Count -eq 0) { throw "Папка MTP не найдена: $segment ($Path)" }
            $folder = $child[0].GetFolder
        }
        return @{ Shell = $shell; Folder = $folder; RootName = $segments[-1] }
    } catch {
        if ($null -ne $shell) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
        throw
    }
}

function Get-MtpFolders {
    param($Folder, [string]$BasePath, [switch]$Recursive)
    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push(@{ Folder = $Folder; Path = $BasePath })
    while ($pending.Count -gt 0) {
        $entry = $pending.Pop()
        $children = @($entry.Folder.Items() | Where-Object { $_.IsFolder })
        foreach ($child in $children) {
            $childPath = $entry.Path.TrimEnd('\') + '\' + $child.Name
            $childFolder = $child.GetFolder
            $hasChildren = $false
            if ($Recursive) {
                $hasChildren = @($childFolder.Items() | Where-Object { $_.IsFolder } | Select-Object -First 1).Count -gt 0
            }
            [pscustomobject]@{ Name = $child.Name; FullName = $childPath; IsLeaf = -not $hasChildren }
            if ($Recursive) { $pending.Push(@{ Folder = $childFolder; Path = $childPath }) }
        }
    }
}

function Get-DirectoryEntries {
    param([string]$Path, [string]$Kind, [switch]$Recursive)
    if ($Kind -eq 'FS') {
        $options = @{ LiteralPath = $Path; Directory = $true; Force = $true; ErrorAction = 'Stop' }
        if ($Recursive) { $options.Recurse = $true }
        foreach ($directory in Get-ChildItem @options) {
            $leaf = $true
            if ($Recursive) {
                $leaf = $null -eq (Get-ChildItem -LiteralPath $directory.FullName -Directory -Force -ErrorAction Stop | Select-Object -First 1)
            }
            [pscustomobject]@{ Name = $directory.Name; FullName = $directory.FullName; IsLeaf = $leaf }
        }
    } else {
        $mtp = $null
        try {
            $mtp = Open-MtpFolder $Path
            Get-MtpFolders -Folder $mtp.Folder -BasePath $Path -Recursive:$Recursive
        } finally {
            if ($null -ne $mtp) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($mtp.Shell) }
        }
    }
}

$sourceKind = Get-SourceKind $SourcePath
$sortKind = Get-SourceKind $SortPath
$recursive = [bool]($Recurse -or $LeafOnly)
$sourceEntries = @(Get-DirectoryEntries -Path $SourcePath -Kind $sourceKind -Recursive:$recursive)
if ($LeafOnly) { $sourceEntries = @($sourceEntries | Where-Object { $_.IsLeaf }) }
$names = [System.Collections.Generic.List[string]]::new()
foreach ($entry in $sourceEntries) { $names.Add($entry.Name) }
if ($names.Count -eq 0 -and $IncludeRootIfLeaf) {
    $rootName = if ($sourceKind -eq 'FS') { (Get-Item -LiteralPath $SourcePath).Name } else { ($SourcePath.TrimEnd('\', '/') -split '[\\/]')[-1] }
    if ($rootName) { $names.Add($rootName) }
}
if ($names.Count -eq 0) {
    Write-Warning 'Подходящие папки не найдены. Файл результата не создан.'
    return
}

$nameSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($name in $names) { [void]$nameSet.Add($name) }
$paths = [System.Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($entry in Get-DirectoryEntries -Path $SortPath -Kind $sortKind -Recursive) {
    if ($nameSet.Contains($entry.Name) -and -not $paths.ContainsKey($entry.Name)) {
        $paths.Add($entry.Name, $entry.FullName)
        if ($paths.Count -eq $nameSet.Count) { break }
    }
}

$index = 0
$records = foreach ($name in $names) {
    $path = if ($paths.ContainsKey($name)) { $paths[$name] } else { $name }
    [pscustomobject]@{ Name = $name; Key = Get-OrderKey $path; Index = $index }
    $index++
}
$ordered = @($records | Sort-Object -Property Key, Index)
if ($Unique) {
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ordered = @($ordered | Where-Object { $seen.Add($_.Name) })
}
$result = [string[]]@($ordered | ForEach-Object { $_.Name })
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)
if ((Test-Path -LiteralPath $destination) -and -not $Force) {
    throw "Файл результата уже существует: $destination. Для перезаписи укажите -Force."
}
if ($PSCmdlet.ShouldProcess($destination, "Записать $($result.Count) имён папок")) {
    $directory = Split-Path -Parent $destination
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $directory -Force)
    }
    $encoding = [System.Text.UTF8Encoding]::new($true)
    [System.IO.File]::WriteAllLines($destination, $result, $encoding)
    Write-Host "Сохранено имён: $($result.Count). Файл: $destination"
    if ($paths.Count -lt $nameSet.Count) {
        Write-Warning "Не найдено соответствий в каталоге сортировки: $($nameSet.Count - $paths.Count). Эти имена упорядочены по собственному имени."
    }
}
