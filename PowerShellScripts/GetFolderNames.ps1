# PSWorkbench:Title=Сбор имён папок
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Собирает имена папок, содержащих файлы, и сохраняет их в текстовый файл.
.DESCRIPTION
    Рекурсивно обходит вложенные папки и собирает имена тех, в которых
    непосредственно находится хотя бы один файл, в том числе скрытый.
    Наличие подпапок не влияет на результат. Исходная папка не включается
    в список, повторяющиеся имена сохраняются.
    Поддерживает файловую систему и MTP-устройства через Windows Shell.
    Ссылки и точки повторной обработки пропускаются.
    С флагом Log папки отображаются в виде дерева по мере обхода.
    Сортировка не выполняется. Каждое имя записывается отдельной строкой
    в кодировке UTF-8 с BOM. Пустой список сохраняется тоже.
.PARAMETER SourcePath
    Папка на компьютере или путь к MTP-устройству из Проводника.
.PARAMETER OutputFile
    Путь к текстовому файлу результата.
.PARAMETER Force
    Разрешить перезапись существующего файла результата.
.PARAMETER Log
    Выводить информационные сообщения
.PARAMETER ShowHelp
    Вывести справку.
.EXAMPLE
    .\GetFolderNames.ps1 -SourcePath 'C:\Music' -OutputFile '.\names.txt'
.EXAMPLE
    .\GetFolderNames.ps1 -SourcePath 'Этот компьютер\realme 13 Pro 5G\Внутренняя память\Music' -OutputFile '.\names.txt'
#>
[CmdletBinding(DefaultParameterSetName = 'Collect')]
param(
    [Parameter(ParameterSetName = 'Collect', Mandatory = $true, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$SourcePath,

    [Parameter(ParameterSetName = 'Collect', Mandatory = $true, Position = 1)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputFile,

    [Parameter(ParameterSetName = 'Collect')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Collect')]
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

function Get-PathKind {
    param([string]$Path)

    $normalized = $Path.Replace('/', '\')
    if ($normalized -match '^(Этот компьютер|This PC)(\\|$)') {
        return 'MTP'
    }
    if ($env:OS -ne 'Windows_NT' -or
        [IO.Path]::IsPathRooted($Path) -or
        $normalized -match '^([A-Za-z]:|\.{1,2}(\\|$))' -or
        (Test-Path -LiteralPath $Path -ErrorAction SilentlyContinue)) {
        return 'FS'
    }
    return 'MTP'
}

function Get-LocalFolder {
    param([string]$Path)

    $folder = Get-Item -LiteralPath $Path -Force
    if ($folder -isnot [IO.DirectoryInfo]) {
        throw "Указанный путь не является папкой файловой системы: $Path"
    }
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Обход ссылок и точек повторной обработки не поддерживается: $Path"
    }
    return $folder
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
    param([string]$Path)

    if ($env:OS -ne 'Windows_NT') {
        throw 'Доступ к MTP через Windows Shell поддерживается только в Windows.'
    }

    $parts = @($Path.Replace('/', '\') -split '\\' | Where-Object { $_ -ne '' })
    if ($parts.Count -gt 0 -and $parts[0] -in @('Этот компьютер', 'This PC')) {
        $parts = @($parts | Select-Object -Skip 1)
    }
    if ($parts.Count -eq 0) {
        throw "Не указано имя MTP-устройства: $Path"
    }

    $deviceName = $parts[0]
    $subPath = @($parts | Select-Object -Skip 1)
    $shell = $null
    try {
        $shell = New-Object -ComObject Shell.Application

        # Перечисляем объекты Shell напрямую, как в исходном скрипте.
        $device = $shell.NameSpace(17).Items() |
            Where-Object { $_.Name -eq $deviceName -and $_.IsFolder } |
            Select-Object -First 1
        if (-not $device) {
            throw "Устройство не найдено: '$deviceName'. Проверьте подключение и режим передачи файлов."
        }

        $current = $device.GetFolder
        if ($null -eq $current) {
            throw "Не удалось открыть устройство: $deviceName"
        }

        foreach ($segment in $subPath) {
            $next = $current.Items() |
                Where-Object { $_.Name -eq $segment -and $_.IsFolder } |
                Select-Object -First 1
            if (-not $next) {
                throw "Папка не найдена: '$segment' (в пути: $Path)"
            }

            $current = $next.GetFolder
            if ($null -eq $current) {
                throw "Не удалось открыть MTP-папку: '$segment' (в пути: $Path)"
            }
        }

        return @{
            Shell = $shell
            Folder = $current
            RootName = $parts[-1]
            FullPath = $Path.Replace('/', '\').TrimEnd([char]92)
        }
    }
    catch {
        Close-MtpShell $shell
        throw
    }
}

function Get-OutputFilePath {
    param([string]$Path, [switch]$Force)

    $provider = $null
    $drive = $null
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') {
        throw 'Файл результата необходимо сохранить в файловой системе.'
    }
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        throw "Вместо файла результата указана папка: $resolved"
    }
    if ((Test-Path -LiteralPath $resolved) -and -not $Force) {
        throw "Файл уже существует: $resolved. Для перезаписи укажите -Force."
    }
    return $resolved
}

function Write-FolderNameList {
    param(
        [string]$Destination,
        [AllowEmptyCollection()][string[]]$Names,
        [switch]$Force
    )

    $parent = [IO.Path]::GetDirectoryName($Destination)
    [void][IO.Directory]::CreateDirectory($parent)
    $temporary = [IO.Path]::Combine($parent, [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllLines($temporary, $Names, [Text.UTF8Encoding]::new($true))

        # Готовый список заменяет старый только после успешной записи.
        if ($Force -and [IO.File]::Exists($Destination)) {
            [IO.File]::Replace($temporary, $Destination, [NullString]::Value)
        }
        else {
            [IO.File]::Move($temporary, $Destination)
        }
    }
    finally {
        if ([IO.File]::Exists($temporary)) {
            [IO.File]::Delete($temporary)
        }
    }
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

function Get-LocalFolderNames {
    param([IO.DirectoryInfo]$Root)

    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push(@{
        Folder = $Root
        LinePrefix = ''
        ChildPrefix = ''
    })

    while ($pending.Count -gt 0) {
        $entry = $pending.Pop()
        $folder = $entry.Folder
        $isRoot = $folder.FullName -eq $Root.FullName
        if ($Log) {
            Write-Host ($entry.LinePrefix + $folder.Name)
        }
        $children = @(Get-ChildItem -LiteralPath $folder.FullName -Directory -Force)
        $stats.Visited++

        if (-not $isRoot) {
            $firstFile = Get-ChildItem -LiteralPath $folder.FullName -File -Force |
                Select-Object -First 1
            if ($null -ne $firstFile) {
                $names.Add($folder.Name)
            }
        }

        # Ссылки не обходятся, поэтому не учитываем их при выборе последней ветви.
        $traversable = @(foreach ($child in $children) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                Write-Warning "Пропущена ссылка или точка повторной обработки: $($child.FullName)"
                continue
            }
            $child
        })

        for ($i = $traversable.Count - 1; $i -ge 0; $i--) {
            $branch = Get-TreeBranch -Prefix $entry.ChildPrefix -IsLast ($i -eq $traversable.Count - 1)
            $pending.Push(@{
                Folder = $traversable[$i]
                LinePrefix = $branch.LinePrefix
                ChildPrefix = $branch.ChildPrefix
            })
        }
    }
}

function Invoke-SrcWalk {
    param($Folder, [string]$Name, [string]$RelPath, [string]$Prefix = '', [switch]$IsRoot)

    $hasFile = $false
    $sub = @(foreach ($item in $Folder.Items()) {
        if ($item.IsFolder) {
            $item
        }
        else {
            $hasFile = $true
        }
    })
    $stats.Visited++

    if (-not $IsRoot -and $hasFile) {
        $names.Add($Name)
    }

    $index = 0
    foreach ($sf in $sub) {
        $index++
        $childPath = $RelPath + '\' + $sf.Name
        $branch = Get-TreeBranch -Prefix $Prefix -IsLast ($index -eq $sub.Count)
        if ($Log) {
            Write-Host ($branch.LinePrefix + $sf.Name)
        }
        $childFolder = $sf.GetFolder
        if ($null -eq $childFolder) {
            throw "Не удалось открыть MTP-папку: $childPath"
        }
        Invoke-SrcWalk -Folder $childFolder -Name $sf.Name -RelPath $childPath -Prefix $branch.ChildPrefix
    }
}

try {
    $outFull = Get-OutputFilePath -Path $OutputFile -Force:$Force
    $srcKind = Get-PathKind $SourcePath
    $names = [System.Collections.Generic.List[string]]::new()
    $stats = @{ Visited = 0 }

    if ($srcKind -eq 'FS') {
        $root = Get-LocalFolder $SourcePath
        Get-LocalFolderNames -Root $root
    }
    else {
        $mtp = Open-MtpFolder -Path $SourcePath
        try {
            if ($Log) {
                Write-Host $mtp.RootName
            }
            Invoke-SrcWalk -Folder $mtp.Folder -Name $mtp.RootName -RelPath $mtp.FullPath -IsRoot
        }
        finally {
            Close-MtpShell $mtp.Shell
            $mtp = $null
            [GC]::Collect()
        }
    }

    Write-FolderNameList -Destination $outFull -Names ($names.ToArray()) -Force:$Force

    if ($Log) {
        Write-Host
        Write-Host 'Итоги' -ForegroundColor Magenta
        Write-Host "Просмотрено папок: $($stats.Visited)"
        Write-Host "Собрано имён: $($names.Count)" -ForegroundColor Green
        Write-Host "Файл сохранён: $outFull"
    }
}
catch {
    Write-Error -Message "Не удалось собрать имена папок: $($_.Exception.Message)" -ErrorAction Continue
    exit 1
}
