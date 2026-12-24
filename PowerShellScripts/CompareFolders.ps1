# PSWorkbench:Title=Сравнение папок
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Показывает различия в структуре двух каталогов.
.DESCRIPTION
    Сравнивает относительные пути файлов и папок без учёта регистра.
    Содержимое файлов не проверяется. Скрытые объекты учитываются.
    Ссылки и точки повторной обработки не обходятся: при их обнаружении
    сравнение прекращается, чтобы не выдать неполный результат.
.PARAMETER Path
    Путь к первой папке.
.PARAMETER ComparePath
    Путь ко второй папке.
.PARAMETER Mode
    All — все объекты, Files — только файлы, Folders — только папки.
.PARAMETER OutputPath
    Путь к новому текстовому файлу отчёта. Существующий файл не перезаписывается.
.PARAMETER ShowHelp
    Выводит справку.
.EXAMPLE
    .\CompareFolders.ps1 -Path 'C:\Data' -ComparePath 'D:\Backup'
.EXAMPLE
    .\CompareFolders.ps1 -Path 'C:\Data' -ComparePath 'D:\Backup' -Mode Folders
#>
[CmdletBinding(DefaultParameterSetName = 'Compare', SupportsShouldProcess = $true)]
param(
    [Parameter(ParameterSetName = 'Compare', Mandatory = $true, Position = 0)]
    [string]$Path,

    [Parameter(ParameterSetName = 'Compare', Mandatory = $true, Position = 1)]
    [string]$ComparePath,

    [Parameter(ParameterSetName = 'Compare')]
    [ValidateSet('All', 'Files', 'Folders')]
    [string]$Mode = 'All',

    [Parameter(ParameterSetName = 'Compare')]
    [string]$OutputPath,

    [Parameter(ParameterSetName = 'Help', Mandatory = $true)]
    [Alias('h')]
    [switch]$ShowHelp
)

$ErrorActionPreference = 'Stop'

if ($ShowHelp) {
    Get-Help -Name $PSCommandPath -Detailed
    return
}

function Get-DirectoryEntries {
    param([string]$RootPath)

    $root = Get-Item -LiteralPath $RootPath -Force
    if ($root -isnot [System.IO.DirectoryInfo]) {
        throw "Путь не является каталогом: $RootPath"
    }
    $prefix = $root.FullName.TrimEnd([char[]]@('\', '/')) + [IO.Path]::DirectorySeparatorChar
    $entries = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::OrdinalIgnoreCase)
    $pending = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $pending.Push($root)

    while ($pending.Count -gt 0) {
        $directory = $pending.Pop()
        if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Обход ссылок и точек повторной обработки не поддерживается: $($directory.FullName)"
        }
        foreach ($entry in (Get-ChildItem -LiteralPath $directory.FullName -Force)) {
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Обнаружена ссылка или точка повторной обработки: $($entry.FullName)"
            }
            $relativePath = $entry.FullName.Substring($prefix.Length)
            if ($entry.PSIsContainer) {
                $pending.Push($entry)
                $kind = 'Папка'
            } else {
                $kind = 'Файл'
            }
            if ($entries.ContainsKey($relativePath)) {
                throw "Неоднозначный путь при сравнении без учёта регистра: $($entry.FullName)"
            }
            $entries.Add($relativePath, $kind)
        }
    }
    return ,$entries
}

function Get-UniqueEntries {
    param($Source, $Other, [string]$Mode)

    foreach ($name in ($Source.Keys | Sort-Object)) {
        $kind = $Source[$name]
        if ($Mode -eq 'Files' -and $kind -ne 'Файл') { continue }
        if ($Mode -eq 'Folders' -and $kind -ne 'Папка') { continue }
        if (-not $Other.ContainsKey($name) -or $Other[$name] -ne $kind) {
            '[{0}] {1}' -f $kind, $name
        }
    }
}

$first = Get-DirectoryEntries -RootPath $Path
$second = Get-DirectoryEntries -RootPath $ComparePath
$onlyFirst = @(Get-UniqueEntries -Source $first -Other $second -Mode $Mode)
$onlySecond = @(Get-UniqueEntries -Source $second -Other $first -Mode $Mode)

$report = @(
    'Сравнение папок'
    "Первая папка: $Path"
    "Вторая папка: $ComparePath"
    "Режим: $Mode"
    ''
    "Только в первой папке ($($onlyFirst.Count)):"
    if ($onlyFirst.Count) { $onlyFirst } else { 'Нет расхождений' }
    ''
    "Только во второй папке ($($onlySecond.Count)):"
    if ($onlySecond.Count) { $onlySecond } else { 'Нет расхождений' }
    ''
    "Всего расхождений: $($onlyFirst.Count + $onlySecond.Count)"
)

$report | Write-Output

if ($OutputPath) {
    $provider = $null
    $drive = $null
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') {
        throw 'Отчёт можно сохранить только в файловой системе.'
    }
    if (Test-Path -LiteralPath $destination) {
        throw "Файл отчёта уже существует: $destination"
    }
    if ($PSCmdlet.ShouldProcess($destination, 'Сохранить отчёт')) {
        $stream = [IO.File]::Open($destination, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $writer = [IO.StreamWriter]::new($stream, [Text.UTF8Encoding]::new($true))
            try {
                foreach ($line in $report) { $writer.WriteLine($line) }
            } finally {
                $writer.Dispose()
            }
        } finally {
            $stream.Dispose()
        }
        Write-Output "Отчёт сохранён: $destination"
    }
}
