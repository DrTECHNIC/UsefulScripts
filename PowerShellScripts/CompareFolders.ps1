# PSWorkbench:Title=Сравнение папок
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Сравнивает имена непустых конечных папок двух каталогов.
.DESCRIPTION
    Рекурсивно собирает имена папок, у которых нет подпапок, но есть хотя бы
    один файл, в том числе скрытый, если он доступен при обходе.
    Имена и содержимое файлов, полные и относительные пути не сравниваются.
    Исходные папки не включаются в списки. Имена сравниваются без учёта
    регистра; повторения одного имени внутри каталога учитываются один раз.
    Расхождения сортируются по полным путям, независимо от флага ShowPaths.
    Поддерживает локальные и сетевые каталоги, а также MTP-устройства
    в Windows. Пути MTP указываются как в Проводнике.
    Учитываются скрытые папки и папки, доступные через Windows Shell.
    При обнаружении ссылок на папки или точек повторной обработки
    в файловой системе, а также при ошибке чтения сравнение прекращается.
    С флагом Log отображаются деревья первой и второй папок и итоги сравнения.
    Если OutputPath не указан, результат выводится независимо от Log.
.PARAMETER Path
    Путь к первой папке.
.PARAMETER ComparePath
    Путь ко второй папке.
.PARAMETER OutputPath
    Путь к текстовому файлу отчёта
.PARAMETER ShowPaths
    Выводить пути относительно корня
.PARAMETER Log
    Выводить информационные сообщения
.PARAMETER ShowHelp
    Выводит справку.
.EXAMPLE
    .\CompareFolders.ps1 -Path 'C:\Data' -ComparePath 'D:\Backup' -ShowPaths
.EXAMPLE
    .\CompareFolders.ps1 -Path 'Этот компьютер\realme 13 Pro 5G\Внутренняя память\Music' -ComparePath 'D:\Backup\Music'
#>
[CmdletBinding(DefaultParameterSetName = 'Compare')]
param(
    [Parameter(ParameterSetName = 'Compare', Mandatory = $true, Position = 0)]
    [string]$Path,

    [Parameter(ParameterSetName = 'Compare', Mandatory = $true, Position = 1)]
    [string]$ComparePath,

    [Parameter(ParameterSetName = 'Compare')]
    [string]$OutputPath,

    [Parameter(ParameterSetName = 'Compare')]
    [switch]$ShowPaths,

    [Parameter(ParameterSetName = 'Compare')]
    [switch]$Log,

    [Parameter(ParameterSetName = 'Help', Mandatory = $true)]
    [Alias('h')]
    [switch]$ShowHelp
)

$ErrorActionPreference = 'Stop'

if ($ShowHelp) {
    Get-Help -Name $PSCommandPath -Detailed
    return
}

function Get-TreeBranch {
    param([string]$Prefix, [bool]$IsLast)

    if ($IsLast) {
        return @{
            LinePrefix = $Prefix + '└── '
            ChildPrefix = $Prefix + '    '
        }
    }

    return @{
        LinePrefix = $Prefix + '├── '
        ChildPrefix = $Prefix + '│   '
    }
}

function Add-LeafFolder {
    param(
        [System.Collections.Generic.Dictionary[string, object]]$Folders,
        [string]$Name,
        [string]$RelativePath,
        [string]$FullPath
    )

    if (-not $Folders.ContainsKey($Name)) {
        $Folders.Add($Name, [System.Collections.Generic.List[object]]::new())
    }
    $Folders[$Name].Add([pscustomobject]@{
        Name = $Name
        RelativePath = $RelativePath
        FullPath = $FullPath
    })
}

function Get-FileSystemLeafNames {
    param([string]$RootPath)

    $root = Get-Item -LiteralPath $RootPath -Force
    if ($root -isnot [System.IO.DirectoryInfo]) {
        throw "Путь не является каталогом: $RootPath"
    }

    $folders = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push(@{
        Folder = $root
        RelativePath = ''
        LinePrefix = ''
        ChildPrefix = ''
    })

    while ($pending.Count -gt 0) {
        $entry = $pending.Pop()
        $folder = $entry.Folder
        $isRoot = $folder.FullName -eq $root.FullName
        if ($Log) {
            Write-Host ($entry.LinePrefix + $folder.Name)
        }

        if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Обход ссылок и точек повторной обработки не поддерживается: $($folder.FullName)"
        }
        $children = @(Get-ChildItem -LiteralPath $folder.FullName -Directory -Force)
        if ($children.Count -eq 0) {
            if (-not $isRoot) {
                $firstFile = Get-ChildItem -LiteralPath $folder.FullName -File -Force |
                    Select-Object -First 1
                if ($null -ne $firstFile) {
                    Add-LeafFolder -Folders $folders -Name $folder.Name -RelativePath $entry.RelativePath -FullPath $folder.FullName
                }
            }
            continue
        }

        for ($i = $children.Count - 1; $i -ge 0; $i--) {
            $child = $children[$i]
            $relativePath = if ($entry.RelativePath) {
                $entry.RelativePath + '\' + $child.Name
            }
            else {
                $child.Name
            }
            $branch = Get-TreeBranch -Prefix $entry.ChildPrefix -IsLast ($i -eq $children.Count - 1)
            $pending.Push(@{
                Folder = $child
                RelativePath = $relativePath
                LinePrefix = $branch.LinePrefix
                ChildPrefix = $branch.ChildPrefix
            })
        }
    }

    return ,$folders
}

function Close-MtpShell {
    param($Shell)

    if ($null -ne $Shell -and [Runtime.InteropServices.Marshal]::IsComObject($Shell)) {
        try {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($Shell)
        }
        catch {
            if ($Log) {
                Write-Verbose "Не удалось освободить объект Windows Shell: $($_.Exception.Message)"
            }
        }
    }
}

function Open-MtpFolder {
    param([string]$RootPath)

    if ($env:OS -ne 'Windows_NT') {
        throw 'Доступ к MTP через Windows Shell поддерживается только в Windows.'
    }

    $parts = @($RootPath.Replace('/', '\') -split '\\' | Where-Object { $_ -ne '' })
    if ($parts.Count -gt 0 -and $parts[0] -in @('Этот компьютер', 'This PC')) {
        $parts = @($parts | Select-Object -Skip 1)
    }
    if ($parts.Count -eq 0) {
        throw "Не указано имя MTP-устройства: $RootPath"
    }

    $deviceName = $parts[0]
    $subPath = @($parts | Select-Object -Skip 1)
    $shell = $null
    try {
        $shell = New-Object -ComObject Shell.Application

        # Прямой перебор объектов Shell, как в GetFolderNames.
        $devices = @($shell.NameSpace(17).Items() |
            Where-Object { $_.Name -eq $deviceName -and $_.IsFolder } |
            Select-Object -First 2)
        if ($devices.Count -eq 0) {
            throw "Устройство не найдено: '$deviceName'. Проверьте подключение и режим передачи файлов."
        }
        if ($devices.Count -gt 1) {
            throw "Найдено несколько устройств с именем '$deviceName'. Уточните подключение."
        }

        $current = $devices[0].GetFolder
        if ($null -eq $current) {
            throw "Не удалось открыть устройство: $deviceName"
        }

        foreach ($segment in $subPath) {
            $matchingFolders = @($current.Items() |
                Where-Object { $_.Name -eq $segment -and $_.IsFolder } |
                Select-Object -First 2)
            if ($matchingFolders.Count -eq 0) {
                throw "Папка не найдена: '$segment' (в пути: $RootPath)"
            }
            if ($matchingFolders.Count -gt 1) {
                throw "Найдено несколько папок с именем '$segment' (в пути: $RootPath)"
            }

            $current = $matchingFolders[0].GetFolder
            if ($null -eq $current) {
                throw "Не удалось открыть MTP-папку: '$segment' (в пути: $RootPath)"
            }
        }

        return @{
            Shell = $shell
            Folder = $current
            RootName = $parts[-1]
            FullPath = $RootPath.Replace('/', '\').TrimEnd([char]92)
        }
    }
    catch {
        Close-MtpShell $shell
        throw
    }
}

function Add-MtpLeafNames {
    param(
        $Folder,
        [string]$Name,
        [string]$FullPath,
        [System.Collections.Generic.Dictionary[string, object]]$Folders,
        [string]$RelativePath = '',
        [string]$Prefix = '',
        [switch]$IsRoot
    )

    $hasFile = $false
    $sub = @(foreach ($item in $Folder.Items()) {
        if ($item.IsFolder) {
            $item
        }
        else {
            $hasFile = $true
        }
    })
    if ($sub.Count -eq 0) {
        if (-not $IsRoot -and $hasFile) {
            Add-LeafFolder -Folders $Folders -Name $Name -RelativePath $RelativePath -FullPath $FullPath
        }
        return
    }

    $index = 0
    foreach ($item in $sub) {
        $index++
        $childName = [string]$item.Name
        if ([string]::IsNullOrWhiteSpace($childName) -or $childName -match '[\\/]' -or $childName -in @('.', '..')) {
            throw "Некорректное имя MTP-папки в каталоге '$FullPath': $childName"
        }

        $childPath = $FullPath + '\' + $childName
        $childRelativePath = if ($RelativePath) {
            $RelativePath + '\' + $childName
        }
        else {
            $childName
        }
        $branch = Get-TreeBranch -Prefix $Prefix -IsLast ($index -eq $sub.Count)
        if ($Log) {
            Write-Host ($branch.LinePrefix + $childName)
        }
        $childFolder = $item.GetFolder
        if ($null -eq $childFolder) {
            throw "Не удалось открыть MTP-папку: $childPath"
        }
        Add-MtpLeafNames -Folder $childFolder -Name $childName -FullPath $childPath -Folders $Folders -RelativePath $childRelativePath -Prefix $branch.ChildPrefix
    }
}

function Get-MtpLeafNames {
    param([string]$RootPath)

    $mtp = $null
    try {
        $mtp = Open-MtpFolder -RootPath $RootPath
        $folders = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
        if ($Log) {
            Write-Host $mtp.RootName
        }
        Add-MtpLeafNames -Folder $mtp.Folder -Name $mtp.RootName -FullPath $mtp.FullPath -Folders $folders -IsRoot
        return ,$folders
    }
    catch {
        throw "Не удалось прочитать MTP-путь '$RootPath': $($_.Exception.Message)"
    }
    finally {
        if ($null -ne $mtp) {
            Close-MtpShell $mtp.Shell
            $mtp = $null
            [GC]::Collect()
        }
    }
}

function Get-LeafFolderNames {
    param([string]$RootPath)

    $normalized = $RootPath.Replace('/', '\')
    if ($normalized -match '^(Этот компьютер|This PC)(\\|$)') {
        return ,(Get-MtpLeafNames -RootPath $RootPath)
    }

    if ($env:OS -ne 'Windows_NT' -or
        [IO.Path]::IsPathRooted($RootPath) -or
        $normalized -match '^([A-Za-z]:|\.{1,2}(\\|$))' -or
        (Test-Path -LiteralPath $RootPath -ErrorAction SilentlyContinue)) {
        return ,(Get-FileSystemLeafNames -RootPath $RootPath)
    }

    return ,(Get-MtpLeafNames -RootPath $RootPath)
}

function Get-SortedDifferences {
    param(
        [System.Collections.Generic.Dictionary[string, object]]$Folders,
        [AllowEmptyCollection()]
        [string[]]$Names,
        [switch]$ShowPaths
    )

    $entries = @(foreach ($name in $Names) {
        foreach ($folder in $Folders[$name]) {
            $folder
        }
    })
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    # Даже при выводе только имён порядок определяется полными путями.
    foreach ($folder in ($entries | Sort-Object -Property FullPath)) {
        if ($ShowPaths) {
            $folder.RelativePath
        }
        elseif ($seen.Add($folder.Name)) {
            $folder.Name
        }
    }
}

if ($Log) {
    Write-Host 'Сканирование первой папки' -ForegroundColor Cyan
}
$first = Get-LeafFolderNames -RootPath $Path
if ($Log) {
    Write-Host
    Write-Host 'Сканирование второй папки' -ForegroundColor Cyan
}
$second = Get-LeafFolderNames -RootPath $ComparePath

$onlyFirst = @($first.psbase.Keys | Where-Object { -not $second.ContainsKey($_) })
$onlySecond = @($second.psbase.Keys | Where-Object { -not $first.ContainsKey($_) })

$displayFirst = @(Get-SortedDifferences -Folders $first -Names $onlyFirst -ShowPaths:$ShowPaths)
$displaySecond = @(Get-SortedDifferences -Folders $second -Names $onlySecond -ShowPaths:$ShowPaths)

$report = @(
    'Итоги сравнения непустых конечных папок'
    "Первая папка: $Path"
    "Вторая папка: $ComparePath"
    "Уникальных имён в первой папке: $($first.psbase.Count)"
    "Уникальных имён во второй папке: $($second.psbase.Count)"
    ''
    "Только в первой папке ($($onlyFirst.Count) имён):"
    if ($displayFirst.Count) { $displayFirst } else { 'Нет расхождений' }
    ''
    "Только во второй папке ($($onlySecond.Count) имён):"
    if ($displaySecond.Count) { $displaySecond } else { 'Нет расхождений' }
    ''
    "Всего расхождений по именам: $($onlyFirst.Count + $onlySecond.Count)"
)

if ($Log -or -not $OutputPath) {
    if ($Log) {
        Write-Host
    }
    $report | Write-Output
}

if ($OutputPath) {
    $provider = $null
    $drive = $null
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') {
        throw 'Отчёт можно сохранить только в файловой системе.'
    }
    if (Test-Path -LiteralPath $destination -PathType Container) {
        throw "Вместо файла отчёта указана папка: $destination"
    }

    $parent = [IO.Path]::GetDirectoryName($destination)
    [void][IO.Directory]::CreateDirectory($parent)
    $temporary = [IO.Path]::Combine($parent, [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllLines($temporary, [string[]]$report, [Text.UTF8Encoding]::new($true))
        # Существующий отчёт заменяется только после успешной записи.
        if ([IO.File]::Exists($destination)) {
            [IO.File]::Replace($temporary, $destination, [NullString]::Value)
        }
        else {
            [IO.File]::Move($temporary, $destination)
        }
    }
    finally {
        if ([IO.File]::Exists($temporary)) {
            [IO.File]::Delete($temporary)
        }
    }
    if ($Log) {
        Write-Output "Отчёт сохранён: $destination"
    }
}
