# PSWorkbench:Title=Сортировка имён папок
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Сортирует список имён папок из текстового файла по их расположению в каталоге.
.DESCRIPTION
    Читает имена из текстового файла (по одному имени в строке). Ищет
    соответствующие папки в SortPath рекурсивно, без учёта регистра.
    Если одно имя встречается в нескольких папках, используется первый
    найденный путь. Поиск прекращается, когда найдены все имена.
    Сортирует по полным путям: спецсимволы, цифры, латиница, кириллица
    (Ё после Е). Имена, для которых путь не найден, сортируются по имени.
    Поддерживает файловую систему и MTP-устройства через Windows Shell.
    Ссылки и точки повторной обработки пропускаются.
    Исходный файл сохраняется без изменений.
.PARAMETER InputFile
    Исходный текстовый файл со списком имён.
.PARAMETER SortPath
    Папка, в которой ищутся пути для сортировки.
.PARAMETER OutputFile
    Путь к новому текстовому файлу с отсортированным списком (UTF-8 с BOM).
.PARAMETER Unique
    Удалить повторяющиеся имена без учёта регистра после сортировки.
.PARAMETER Force
    Разрешить перезапись существующего файла результата.
.PARAMETER ShowHelp
    Вывести справку.
.EXAMPLE
    .\SortFolderNames.ps1 -InputFile '.\names.txt' -SortPath 'D:\Backup\Music' -OutputFile '.\sorted.txt'
#>
[CmdletBinding(DefaultParameterSetName = 'Sort', SupportsShouldProcess = $true)]
param(
    [Parameter(ParameterSetName = 'Sort', Mandatory = $true, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$InputFile,

    [Parameter(ParameterSetName = 'Sort', Mandatory = $true, Position = 1)]
    [ValidateNotNullOrEmpty()]
    [string]$SortPath,

    [Parameter(ParameterSetName = 'Sort', Mandatory = $true, Position = 2)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputFile,

    [Parameter(ParameterSetName = 'Sort')]
    [switch]$Unique,

    [Parameter(ParameterSetName = 'Sort')]
    [switch]$Force,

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
        (Test-Path -LiteralPath $Path)) {
        return 'FS'
    }

    return 'MTP'
}

function Get-LocalFolder {
    param([string]$Path)

    $folder = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($folder -isnot [IO.DirectoryInfo]) {
        throw "Указанный путь не является папкой файловой системы: $Path"
    }
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Обход ссылок и точек повторной обработки не поддерживается: $Path"
    }
    return $folder
}

function Close-ShellObject {
    param($Object)

    if ($null -ne $Object -and [Runtime.InteropServices.Marshal]::IsComObject($Object)) {
        try {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($Object)
        }
        catch {
            Write-Verbose "Не удалось освободить объект Windows Shell: $($_.Exception.Message)"
        }
    }
}

function Get-MtpChildFolder {
    param($Folder, [string]$Name)

    $items = $null
    try {
        $items = $Folder.Items()
        if ($null -eq $items) {
            throw "Не удалось прочитать содержимое папки при поиске '$Name'."
        }
        $count = $items.Count
        for ($i = 0; $i -lt $count; $i++) {
            $item = $null
            try {
                $item = $items.Item($i)
                if ($null -eq $item) {
                    throw "Не удалось прочитать объект Windows Shell при поиске '$Name'."
                }
                if ($item.IsFolder -and [string]::Equals([string]$item.Name, $Name, [StringComparison]::OrdinalIgnoreCase)) {
                    $child = $item.GetFolder
                    if ($null -eq $child) {
                        throw "Не удалось открыть папку '$Name'."
                    }
                    return ,$child
                }
            }
            finally {
                Close-ShellObject $item
            }
        }
        throw "Устройство или папка не найдены: $Name"
    }
    finally {
        Close-ShellObject $items
    }
}

function Open-MtpFolder {
    param([string]$Path)

    if ($env:OS -ne 'Windows_NT') {
        throw 'Доступ к MTP через Windows Shell поддерживается только в Windows.'
    }

    $parts = @($Path.Trim().Replace('/', '\').Split('\') | Where-Object { $_ -ne '' })
    if ($parts.Count -gt 0 -and $parts[0] -in @('Этот компьютер', 'This PC')) {
        $parts = @($parts | Select-Object -Skip 1)
    }
    if ($parts.Count -eq 0) {
        throw "Не указано имя MTP-устройства: $Path"
    }

    $shell = $null
    $folder = $null
    try {
        $shell = New-Object -ComObject Shell.Application -ErrorAction Stop
        $folder = $shell.Namespace(17)
        if ($null -eq $folder) {
            throw 'Не удалось открыть «Этот компьютер» через Windows Shell.'
        }
        foreach ($part in $parts) {
            $nextFolder = Get-MtpChildFolder -Folder $folder -Name $part
            Close-ShellObject $folder
            $folder = $nextFolder
        }
        return @{
            Shell = $shell
            Folder = $folder
            RootName = $parts[-1]
            FullPath = $Path.Trim().Replace('/', '\').TrimEnd([char]92)
        }
    }
    catch {
        Close-ShellObject $folder
        Close-ShellObject $shell
        throw "Не удалось открыть MTP-путь '$Path': $($_.Exception.Message)"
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

function Get-SortKey {
    param([string]$Text)

    $builder = [Text.StringBuilder]::new()
    foreach ($character in $Text.ToCharArray()) {
        $code = [int]$character
        if ($code -ge 0x0430 -and $code -le 0x044F) {
            $code -= 0x20
        }
        if ($code -ge 0x0061 -and $code -le 0x007A) {
            $code -= 0x20
        }

        if ($code -eq 0x0401 -or $code -eq 0x0451) {
            $group = 3
            $weight = 6
        }
        elseif ($code -ge 0x0410 -and $code -le 0x042F) {
            $group = 3
            $weight = $code - 0x0410
            # Буквы после Е сдвигаются, чтобы выделить Ё отдельную позицию.
            if ($code -gt 0x0415) { $weight++ }
        }
        elseif ($code -ge 0x0041 -and $code -le 0x005A) {
            $group = 2
            $weight = $code - 0x0041
        }
        elseif ($code -ge 0x0030 -and $code -le 0x0039) {
            $group = 1
            $weight = $code - 0x0030
        }
        else {
            $group = 0
            $weight = $code
        }
        [void]$builder.AppendFormat([Globalization.CultureInfo]::InvariantCulture, '{0}{1:D5}', $group, $weight)
    }
    return $builder.ToString()
}

function Find-LocalFolderPaths {
    param(
        [IO.DirectoryInfo]$Root,
        [System.Collections.Generic.HashSet[string]]$NameSet,
        [System.Collections.Generic.Dictionary[string,string]]$Paths
    )

    $pending = [System.Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push($Root)
    $visited = 0
    while ($pending.Count -gt 0 -and $Paths.Count -lt $NameSet.Count) {
        $folder = $pending.Pop()
        $children = @(Get-ChildItem -LiteralPath $folder.FullName -Directory -Force)
        $visited++
        if ($visited % 50 -eq 0) {
            Write-Progress -Activity 'Поиск путей' -Status "Просмотрено: $visited. Найдено: $($Paths.Count)/$($NameSet.Count)." -CurrentOperation $folder.FullName
        }

        foreach ($child in $children) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                Write-Warning "Пропущена ссылка или точка повторной обработки: $($child.FullName)"
                continue
            }
            if ($NameSet.Contains($child.Name) -and -not $Paths.ContainsKey($child.Name)) {
                $Paths.Add($child.Name, $child.FullName)
                if ($Paths.Count -eq $NameSet.Count) { return }
            }
        }
        for ($i = $children.Count - 1; $i -ge 0; $i--) {
            if (-not ($children[$i].Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $pending.Push($children[$i])
            }
        }
    }
}

function Find-MtpFolderPaths {
    param(
        $Folder,
        [string]$FullPath,
        [System.Collections.Generic.HashSet[string]]$NameSet,
        [System.Collections.Generic.Dictionary[string,string]]$Paths,
        [hashtable]$Statistics
    )

    $Statistics.Visited++
    if ($Statistics.Visited % 50 -eq 0) {
        Write-Progress -Activity 'Поиск путей' -Status "Просмотрено: $($Statistics.Visited). Найдено: $($Paths.Count)/$($NameSet.Count)." -CurrentOperation $FullPath
    }

    $items = $null
    try {
        $items = $Folder.Items()
        if ($null -eq $items) {
            throw "Не удалось прочитать MTP-папку: $FullPath"
        }
        $count = $items.Count
        for ($i = 0; $i -lt $count; $i++) {
            $item = $null
            $childFolder = $null
            try {
                $item = $items.Item($i)
                if ($null -eq $item) {
                    throw "Не удалось прочитать объект в MTP-папке: $FullPath"
                }
                if (-not $item.IsFolder) { continue }

                $childName = [string]$item.Name
                if ([string]::IsNullOrWhiteSpace($childName) -or $childName -match '[\r\n\\/]') {
                    throw "Некорректное имя папки в MTP-пути '$FullPath': $childName"
                }
                $childPath = "$FullPath\$childName"
                if ($item.IsLink) {
                    Write-Warning "Пропущена ссылка: $childPath"
                    continue
                }
                if ($NameSet.Contains($childName) -and -not $Paths.ContainsKey($childName)) {
                    $Paths.Add($childName, $childPath)
                    if ($Paths.Count -eq $NameSet.Count) { return }
                }

                $childFolder = $item.GetFolder
                if ($null -eq $childFolder) {
                    throw "Не удалось открыть MTP-папку: $childPath"
                }
                Find-MtpFolderPaths -Folder $childFolder -FullPath $childPath -NameSet $NameSet -Paths $Paths -Statistics $Statistics
                if ($Paths.Count -eq $NameSet.Count) { return }
            }
            finally {
                Close-ShellObject $childFolder
                Close-ShellObject $item
            }
        }
    }
    finally {
        Close-ShellObject $items
    }
}

try {
    $sourceFile = Get-Item -LiteralPath $InputFile -Force
    if ($sourceFile -isnot [IO.FileInfo]) {
        throw "Указанный путь не является текстовым файлом: $InputFile"
    }
    $destination = Get-OutputFilePath -Path $OutputFile -Force:$Force
    if ([string]::Equals($sourceFile.FullName, $destination, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Исходный файл и файл результата должны различаться.'
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $names = [string[]]@([IO.File]::ReadAllLines($sourceFile.FullName, $encoding) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $nameSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $names) {
        [void]$nameSet.Add($name)
    }
    $paths = [System.Collections.Generic.Dictionary[string,string]]::new([StringComparer]::OrdinalIgnoreCase)

    Write-Output "Исходных имён: $($names.Count)"
    Write-Output "Каталог сортировки: $SortPath"

    if ($nameSet.Count -gt 0) {
        try {
            if ((Get-PathKind $SortPath) -eq 'FS') {
                $root = Get-LocalFolder $SortPath
                Find-LocalFolderPaths -Root $root -NameSet $nameSet -Paths $paths
            }
            else {
                $mtp = Open-MtpFolder $SortPath
                try {
                    Find-MtpFolderPaths -Folder $mtp.Folder -FullPath $mtp.FullPath -NameSet $nameSet -Paths $paths -Statistics @{ Visited = 0 }
                }
                finally {
                    Close-ShellObject $mtp.Folder
                    Close-ShellObject $mtp.Shell
                }
            }
        }
        finally {
            Write-Progress -Activity 'Поиск путей' -Completed
        }
    }

    $missing = @($nameSet | Where-Object { -not $paths.ContainsKey($_) } | Sort-Object)
    Write-Output "Найдено уникальных имён: $($paths.Count)/$($nameSet.Count)"
    if ($missing.Count -gt 0) {
        Write-Warning "Не найдены пути для $($missing.Count) имён. Они будут сортироваться по собственному имени."
        foreach ($name in $missing) {
            Write-Output "  $name"
        }
    }

    $index = 0
    $records = foreach ($name in $names) {
        $fullPath = if ($paths.ContainsKey($name)) { $paths[$name] } else { $name }
        [pscustomobject]@{
            Name = $name
            Key = Get-SortKey $fullPath
            Index = $index
        }
        $index++
    }
    $sorted = @($records | Where-Object { $null -ne $_ } | Sort-Object -Property Key, Index)
    if ($Unique) {
        $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $sorted = @($sorted | Where-Object { $seen.Add($_.Name) })
    }
    $sortedNames = [string[]]@($sorted | ForEach-Object { $_.Name })

    Write-Output "Отсортировано имён: $($sortedNames.Count)"
    if ($PSCmdlet.ShouldProcess($destination, "Записать отсортированные имена ($($sortedNames.Count))")) {
        Write-FolderNameList -Destination $destination -Names $sortedNames -Force:$Force
        Write-Output "Файл сохранён: $destination"
    }
}
catch {
    Write-Error -Message "Не удалось отсортировать имена папок: $($_.Exception.Message)" -ErrorAction Continue
    exit 1
}
