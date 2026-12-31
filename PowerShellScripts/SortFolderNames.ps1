# PSWorkbench:Title=Сортировка имён папок
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Сортирует список имён папок из текстового файла по их расположению в каталоге.
.DESCRIPTION
    Читает имена из текстового файла (по одному имени в строке). Ищет
    соответствующие папки в SortPath рекурсивно, без учёта регистра.
    Если одно имя встречается в нескольких папках, используется путь
    к самой глубоко вложенной папке. При равной глубине сохраняется
    первый найденный путь. Обход выполняется до конца.
    Сортирует по полным путям в следующем порядке: спецсимволы, числа,
    английский алфавит, русский алфавит (Ё после Е), остальные алфавиты.
    Пробел следует за остальными спецсимволами. Последовательности цифр
    сравниваются как целые неотрицательные числа в любой части пути.
    При равных числовых значениях первым идёт число с меньшим количеством
    ведущих нулей (2, 02, 002).
    Регистр букв не учитывается. Прочие буквы упорядочиваются по коду Unicode.
    Имена, для которых путь не найден, сортируются по имени.
    С флагом ShortNames после сортировки сохраняются кратчайшие начала имён,
    различающие их в исходном списке без учёта регистра. Имя, целиком
    совпадающее с началом другого имени, сохраняется полностью.
    Поддерживает файловую систему и MTP-устройства через Windows Shell.
    Ссылки и точки повторной обработки пропускаются.
    Повторяющиеся имена сохраняются. Если указан OutputFile, результат
    записывается в него с перезаписью существующего файла. Если OutputFile
    не указан, перезаписывается исходный файл.
    С флагом Log выводятся итоги поиска и сортировки после записи результата.
.PARAMETER InputFile
    Исходный текстовый файл со списком имён.
.PARAMETER SortPath
    Папка, в которой ищутся пути для сортировки.
.PARAMETER OutputFile
    Путь к файлу результату
.PARAMETER ShortNames
    Сокращать имена до минимальных однозначных префиксов
.PARAMETER Log
    Выводить информационные сообщения
.PARAMETER ShowHelp
    Вывести справку.
.EXAMPLE
    .\SortFolderNames.ps1 -InputFile '.\names.txt' -SortPath 'D:\Backup\Music' -OutputFile '.\sorted.txt'
.EXAMPLE
    .\SortFolderNames.ps1 -InputFile '.\names.txt' -SortPath 'D:\Backup\Music'
.EXAMPLE
    .\SortFolderNames.ps1 -InputFile '.\names.txt' -SortPath 'D:\Backup\Music' -OutputFile '.\short.txt' -ShortNames
#>
[CmdletBinding(DefaultParameterSetName = 'Sort')]
param(
    [Parameter(ParameterSetName = 'Sort', Mandatory = $true, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$InputFile,

    [Parameter(ParameterSetName = 'Sort', Mandatory = $true, Position = 1)]
    [ValidateNotNullOrEmpty()]
    [string]$SortPath,

    [Parameter(ParameterSetName = 'Sort', Position = 2)]
    [AllowEmptyString()]
    [string]$OutputFile,

    [Parameter(ParameterSetName = 'Sort')]
    [switch]$ShortNames,

    [Parameter(ParameterSetName = 'Sort')]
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

        $openedPath = $deviceName
        foreach ($segment in $subPath) {
            $next = $current.Items() |
                Where-Object { $_.Name -eq $segment -and $_.IsFolder } |
                Select-Object -First 1
            if (-not $next) {
                throw "Папка не найдена: '$segment' (в пути: $Path)"
            }

            $openedPath += '\' + $next.Name
            $current = $next.GetFolder
            if ($null -eq $current) {
                throw "Не удалось открыть MTP-папку: $openedPath"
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
    param([string]$Path)

    $provider = $null
    $drive = $null
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path, [ref]$provider, [ref]$drive)
    if ($provider.Name -ne 'FileSystem') {
        throw 'Файл результата необходимо сохранить в файловой системе.'
    }
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        throw "Вместо файла результата указана папка: $resolved"
    }
    return $resolved
}

function Write-FolderNameList {
    param(
        [string]$Destination,
        [AllowEmptyCollection()][string[]]$Names
    )

    $parent = [IO.Path]::GetDirectoryName($Destination)
    [void][IO.Directory]::CreateDirectory($parent)
    $temporary = [IO.Path]::Combine($parent, [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllLines($temporary, $Names, [Text.UTF8Encoding]::new($true))
        # Готовый список заменяет старый только после успешной записи.
        if ([IO.File]::Exists($Destination)) {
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

    # Составные буквы, например Е с диакритикой, сравниваются как один символ.
    $Text = $Text.Normalize([Text.NormalizationForm]::FormC)
    $builder = [Text.StringBuilder]::new()
    for ($index = 0; $index -lt $Text.Length; $index += $length) {
        $digit = [Globalization.CharUnicodeInfo]::GetDecimalDigitValue($Text, $index)
        if ($digit -ge 0) {
            $digits = [Text.StringBuilder]::new()
            $end = $index
            while ($digit -ge 0) {
                [void]$digits.Append([char](0x30 + $digit))
                $end += if ([char]::IsSurrogatePair($Text, $end)) { 2 } else { 1 }
                if ($end -ge $Text.Length) {
                    break
                }
                $digit = [Globalization.CharUnicodeInfo]::GetDecimalDigitValue($Text, $end)
            }

            $number = $digits.ToString().TrimStart([char]0x30)
            if ($number.Length -eq 0) {
                $number = '0'
            }

            $leadingZeros = $digits.Length - $number.Length
            # Сначала сравнивается числовое значение, затем количество ведущих нулей.
            [void]$builder.AppendFormat([Globalization.CultureInfo]::InvariantCulture, '1{0:D10}{1}{2:D10}', $number.Length, $number, $leadingZeros)
            $length = $end - $index
            continue
        }

        $length = if ([char]::IsSurrogatePair($Text, $index)) { 2 } else { 1 }
        $code = if ($length -eq 2) {
            [char]::ConvertToUtf32($Text, $index)
        }
        else {
            [int]$Text[$index]
        }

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
        elseif ([char]::IsLetter($Text, $index)) {
            $group = 4
            $upper = $Text.Substring($index, $length).ToUpperInvariant()
            $weight = [char]::ConvertToUtf32($upper, 0)
        }
        else {
            $group = 0
            $weight = if ($code -eq 0x20) { 0x110000 } else { $code }
        }

        # Семь разрядов охватывают все кодовые точки Unicode, включая дополнительные плоскости.
        [void]$builder.AppendFormat([Globalization.CultureInfo]::InvariantCulture, '{0}{1:D7}', $group, $weight)
    }
    return $builder.ToString()
}

function Get-CommonPrefixLength {
    param([string]$First, [string]$Second)

    $low = 0
    $high = [Math]::Min($First.Length, $Second.Length)
    while ($low -lt $high) {
        $middle = $low + [int][Math]::Ceiling(($high - $low) / 2.0)
        if ([string]::Compare($First, 0, $Second, 0, $middle, [StringComparison]::OrdinalIgnoreCase) -eq 0) {
            $low = $middle
        }
        else {
            $high = $middle - 1
        }
    }

    return $low
}

function Get-ShortFolderNames {
    param([AllowEmptyCollection()][string[]]$Names)

    $unique = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Names) {
        [void]$unique.Add($name)
    }

    $ordered = [string[]]::new($unique.Count)
    $unique.CopyTo($ordered)
    [array]::Sort($ordered, [StringComparer]::OrdinalIgnoreCase)

    $widths = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::OrdinalIgnoreCase)
    $previous = 0
    # В лексикографическом порядке достаточно сравнить имя с двумя соседями.
    for ($i = 0; $i -lt $ordered.Length; $i++) {
        $name = $ordered[$i]
        $next = if ($i + 1 -lt $ordered.Length) {
            Get-CommonPrefixLength -First $name -Second $ordered[$i + 1]
        }
        else {
            0
        }

        $widths.Add($name, [Math]::Min($name.Length, [Math]::Max($previous, $next) + 1))
        $previous = $next
    }

    foreach ($name in $Names) {
        $width = $widths[$name]
        if ($width -ge $name.Length) {
            $name
            continue
        }

        # Не разрываем составные символы или суррогатные пары Unicode.
        $end = $name.Length
        foreach ($offset in [Globalization.StringInfo]::ParseCombiningCharacters($name)) {
            if ($offset -ge $width) {
                $end = $offset
                break
            }
        }
        $name.Substring(0, $end)
    }
}

function Add-FolderMatch {
    param([string]$Name, [string]$Path, [int]$Depth)

    if (-not $nameSet.Contains($Name)) {
        return
    }

    if (-not $map.ContainsKey($Name) -or $Depth -gt $map[$Name].Depth) {
        $map[$Name] = [pscustomobject]@{
            Path = $Path
            Depth = $Depth
        }
    }
}

function Find-LocalFolderPaths {
    param([IO.DirectoryInfo]$Root)

    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push(@{ Folder = $Root; Depth = 0 })
    while ($pending.Count -gt 0) {
        $entry = $pending.Pop()
        $folder = $entry.Folder
        $childDepth = $entry.Depth + 1
        $children = @(Get-ChildItem -LiteralPath $folder.FullName -Directory -Force)
        $stats.Visited++

        foreach ($child in $children) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                Write-Warning "Пропущена ссылка или точка повторной обработки: $($child.FullName)"
                continue
            }
            Add-FolderMatch -Name $child.Name -Path $child.FullName -Depth $childDepth
        }
        for ($i = $children.Count - 1; $i -ge 0; $i--) {
            if (-not ($children[$i].Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                $pending.Push(@{ Folder = $children[$i]; Depth = $childDepth })
            }
        }
    }
}

function Invoke-SortWalk {
    param($Folder, [string]$RelPath, [int]$Depth = 0)

    $stats.Visited++
    $childDepth = $Depth + 1

    foreach ($item in $Folder.Items()) {
        if (-not $item.IsFolder) {
            continue
        }

        $childRel = $RelPath + '\' + $item.Name
        Add-FolderMatch -Name $item.Name -Path $childRel -Depth $childDepth

        $childFolder = $item.GetFolder
        if ($null -eq $childFolder) {
            throw "Не удалось открыть MTP-папку: $childRel"
        }
        Invoke-SortWalk -Folder $childFolder -RelPath $childRel -Depth $childDepth
    }
}

try {
    $sourceFile = Get-Item -LiteralPath $InputFile -Force
    if ($sourceFile -isnot [IO.FileInfo]) {
        throw "Указанный путь не является файлом: $InputFile"
    }
    $outFull = if ([string]::IsNullOrWhiteSpace($OutputFile)) {
        $sourceFile.FullName
    }
    else {
        Get-OutputFilePath -Path $OutputFile
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $names = [string[]]@([IO.File]::ReadAllLines($sourceFile.FullName, $encoding) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

    # Множество имён используется только для поиска, исходный список сохраняет повторы.
    $nameSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $names) {
        [void]$nameSet.Add($name)
    }

    $map = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $stats = @{ Visited = 0 }

    if ($nameSet.Count -gt 0) {
        $kind = Get-PathKind $SortPath
        if ($kind -eq 'FS') {
            $root = Get-LocalFolder $SortPath
            Find-LocalFolderPaths -Root $root
        }
        else {
            $mtp = Open-MtpFolder -Path $SortPath
            try {
                # Начинаем с корня, чтобы учитывать и непосредственные подпапки.
                Invoke-SortWalk -Folder $mtp.Folder -RelPath $mtp.FullPath
            }
            finally {
                Close-MtpShell $mtp.Shell
                $mtp = $null
                [GC]::Collect()
            }
        }
    }

    $missing = @($nameSet | Where-Object { -not $map.ContainsKey($_) } | Sort-Object -Property @{ Expression = { Get-SortKey $_ } })
    $index = 0
    $records = foreach ($name in $names) {
        $fullPath = if ($map.ContainsKey($name)) { $map[$name].Path } else { $name }
        [pscustomobject]@{
            Name = $name
            Key = Get-SortKey $fullPath
            Index = $index
        }
        $index++
    }
    $sortedNames = [string[]]@($records | Where-Object { $null -ne $_ } |
        Sort-Object -Property Key, Index | Select-Object -ExpandProperty Name)

    if ($ShortNames) {
        $sortedNames = [string[]]@(Get-ShortFolderNames -Names $sortedNames)
    }

    Write-FolderNameList -Destination $outFull -Names $sortedNames

    if ($Log) {
        Write-Host 'Итоги' -ForegroundColor Magenta
        Write-Host "Прочитано имён: $($names.Count)"
        Write-Host "Просмотрено папок: $($stats.Visited)"
        Write-Host "Найдено уникальных имён: $($map.psbase.Count)/$($nameSet.Count)"
        Write-Host "Не найдено уникальных имён: $($missing.Count)"
        if ($missing.Count -gt 0) {
            Write-Host 'Не найденные имена отсортированы по собственному имени:' -ForegroundColor DarkYellow
            foreach ($name in $missing) {
                Write-Host "    $name" -ForegroundColor DarkYellow
            }
        }
        Write-Host "Отсортировано записей: $($sortedNames.Count)" -ForegroundColor Green
        Write-Host "Файл сохранён: $outFull"
    }
}
catch {
    Write-Error -Message "Не удалось отсортировать имена папок: $($_.Exception.Message)" -ErrorAction Continue
    exit 1
}
