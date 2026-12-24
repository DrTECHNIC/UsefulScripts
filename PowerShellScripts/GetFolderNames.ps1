# PSWorkbench:Title=Сбор имён папок
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Собирает имена папок и сохраняет их в текстовый файл.
.DESCRIPTION
    По умолчанию собирает имена только непосредственных подпапок.
    В режиме LeafOnly обходит вложенные папки и выбирает те, у которых
    нет подпапок. Файлы не учитываются.
    Поддерживает файловую систему и MTP-устройства через Windows Shell.
    Ссылки и точки повторной обработки пропускаются.
    Сортировка не выполняется. Каждое имя записывается отдельной строкой
    в кодировке UTF-8 с BOM. Пустой список сохраняется тоже.
.PARAMETER SourcePath
    Папка на компьютере или путь к MTP-устройству из Проводника.
.PARAMETER OutputFile
    Путь к текстовому файлу результата.
.PARAMETER LeafOnly
    Собирать только имена конечных папок на любой глубине.
.PARAMETER IncludeRootIfLeaf
    Добавить имя исходной папки, если у неё нет подпапок.
.PARAMETER Unique
    Удалить повторяющиеся имена без учёта регистра, оставив первое вхождение.
.PARAMETER Force
    Разрешить перезапись существующего файла результата.
.PARAMETER ShowHelp
    Вывести справку.
.EXAMPLE
    .\GetFolderNames.ps1 -SourcePath 'C:\Music' -OutputFile '.\names.txt'
.EXAMPLE
    .\GetFolderNames.ps1 -SourcePath 'Этот компьютер\realme 13 Pro 5G\Внутренняя память\Music' -OutputFile '.\names.txt' -LeafOnly
#>
[CmdletBinding(DefaultParameterSetName = 'Collect', SupportsShouldProcess = $true)]
param(
    [Parameter(ParameterSetName = 'Collect', Mandatory = $true, Position = 0)]
    [ValidateNotNullOrEmpty()]
    [string]$SourcePath,

    [Parameter(ParameterSetName = 'Collect', Mandatory = $true, Position = 1)]
    [ValidateNotNullOrEmpty()]
    [string]$OutputFile,

    [Parameter(ParameterSetName = 'Collect')]
    [switch]$LeafOnly,

    [Parameter(ParameterSetName = 'Collect')]
    [switch]$IncludeRootIfLeaf,

    [Parameter(ParameterSetName = 'Collect')]
    [switch]$Unique,

    [Parameter(ParameterSetName = 'Collect')]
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

function Get-LocalFolderNames {
    param(
        [IO.DirectoryInfo]$Root,
        [System.Collections.Generic.List[string]]$Names,
        [bool]$LeafOnly,
        [bool]$IncludeRootIfLeaf
    )

    if (-not $LeafOnly) {
        $children = @(Get-ChildItem -LiteralPath $Root.FullName -Directory -Force)
        foreach ($child in $children) {
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                Write-Warning "Пропущена ссылка или точка повторной обработки: $($child.FullName)"
                continue
            }
            $Names.Add($child.Name)
        }
        if ($children.Count -eq 0 -and $IncludeRootIfLeaf) {
            $Names.Add($Root.Name)
        }
        return
    }

    $pending = [System.Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $pending.Push($Root)
    $visited = 0
    while ($pending.Count -gt 0) {
        $folder = $pending.Pop()
        $children = @(Get-ChildItem -LiteralPath $folder.FullName -Directory -Force)
        $visited++
        if ($visited % 50 -eq 0) {
            Write-Progress -Activity 'Сбор имён папок' -Status "Просмотрено: $visited. Собрано: $($Names.Count)." -CurrentOperation $folder.FullName
        }
        if ($children.Count -eq 0 -and ($folder.FullName -ne $Root.FullName -or $IncludeRootIfLeaf)) {
            $Names.Add($folder.Name)
        }
        for ($i = $children.Count - 1; $i -ge 0; $i--) {
            $child = $children[$i]
            if ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                Write-Warning "Пропущена ссылка или точка повторной обработки: $($child.FullName)"
                continue
            }
            $pending.Push($child)
        }
    }
}

function Get-MtpFolderNames {
    param(
        $Folder,
        [string]$Name,
        [string]$FullPath,
        [System.Collections.Generic.List[string]]$Names,
        [bool]$LeafOnly,
        [bool]$IncludeCurrentIfLeaf,
        [hashtable]$Statistics
    )

    $Statistics.Visited++
    if ($Statistics.Visited % 50 -eq 0) {
        Write-Progress -Activity 'Сбор имён папок' -Status "Просмотрено: $($Statistics.Visited). Собрано: $($Names.Count)." -CurrentOperation $FullPath
    }

    $items = $null
    $hasChildren = $false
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

                $hasChildren = $true
                $childName = [string]$item.Name
                if ([string]::IsNullOrWhiteSpace($childName) -or $childName -match '[\r\n\\/]') {
                    throw "Некорректное имя папки в MTP-пути '$FullPath': $childName"
                }
                $childPath = "$FullPath\$childName"
                if ($item.IsLink) {
                    Write-Warning "Пропущена ссылка: $childPath"
                    continue
                }

                if (-not $LeafOnly) {
                    $Names.Add($childName)
                    continue
                }

                $childFolder = $item.GetFolder
                if ($null -eq $childFolder) {
                    throw "Не удалось открыть MTP-папку: $childPath"
                }
                Get-MtpFolderNames -Folder $childFolder -Name $childName -FullPath $childPath -Names $Names -LeafOnly $true -IncludeCurrentIfLeaf $true -Statistics $Statistics
            }
            finally {
                Close-ShellObject $childFolder
                Close-ShellObject $item
            }
        }
        if (-not $hasChildren -and $IncludeCurrentIfLeaf) {
            $Names.Add($Name)
        }
    }
    finally {
        Close-ShellObject $items
    }
}

try {
    $destination = Get-OutputFilePath -Path $OutputFile -Force:$Force
    $names = [System.Collections.Generic.List[string]]::new()
    $kind = Get-PathKind $SourcePath

    Write-Output "Источник: $SourcePath"
    Write-Output ('Режим: ' + $(if ($LeafOnly) { 'Конечные папки' } else { 'Непосредственные подпапки' }))

    try {
        if ($kind -eq 'FS') {
            $root = Get-LocalFolder $SourcePath
            Get-LocalFolderNames -Root $root -Names $names -LeafOnly ([bool]$LeafOnly) -IncludeRootIfLeaf ([bool]$IncludeRootIfLeaf)
        }
        else {
            $mtp = Open-MtpFolder $SourcePath
            try {
                Get-MtpFolderNames -Folder $mtp.Folder -Name $mtp.RootName -FullPath $mtp.FullPath -Names $names -LeafOnly ([bool]$LeafOnly) -IncludeCurrentIfLeaf ([bool]$IncludeRootIfLeaf) -Statistics @{ Visited = 0 }
            }
            finally {
                Close-ShellObject $mtp.Folder
                Close-ShellObject $mtp.Shell
            }
        }
    }
    finally {
        Write-Progress -Activity 'Сбор имён папок' -Completed
    }

    $collected = $names.Count
    if ($Unique) {
        $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $names = [string[]]@($names | Where-Object { $seen.Add($_) })
    }

    Write-Output "Собрано имён: $collected"
    if ($Unique) {
        Write-Output "После удаления повторов: $($names.Count)"
    }
    if ($PSCmdlet.ShouldProcess($destination, "Записать имена папок ($($names.Count))")) {
        Write-FolderNameList -Destination $destination -Names ([string[]]$names) -Force:$Force
        Write-Output "Файл сохранён: $destination"
    }
}
catch {
    Write-Error -Message "Не удалось собрать имена папок: $($_.Exception.Message)" -ErrorAction Continue
    exit 1
}
