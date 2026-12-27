# PSWorkbench:Title=Перенумерация по номерам
# PSWorkbench:Target=Directory
<#
.SYNOPSIS
    Перенумеровывает файлы с числовым префиксом в имени.
.DESCRIPTION
    Выбирает файлы, имена которых начинаются с цифр, и сортирует их по числовому
    значению префикса. При равных номерах использует порядковое сравнение имён.
    Присваивает последовательные номера, сохраняя расширения файлов.
    Переименование выполняется через временные имена с попыткой восстановления
    при ошибке. JSON-журнал позволяет впоследствии отменить изменения.
    Подкаталоги и символические ссылки не обрабатываются.
.PARAMETER Path
    Каталог с файлами. По умолчанию текущий каталог.
.PARAMETER StartNumber
    Первый номер в новой последовательности.
.PARAMETER MinDigits
    Минимальное число цифр в номере (от 1 до 99). Псевдоним: Digits.
    По умолчанию ширина определяется по последнему номеру.
.PARAMETER LogPath
    Путь к JSON-журналу. Существующий журнал не перезаписывается.
.PARAMETER Rollback
    Восстанавливает исходные имена по журналу успешной операции.
.PARAMETER ShowHelp
    Выводит справку.
.EXAMPLE
    .\RenameByName.ps1 -Path 'C:\Документы' -StartNumber 100 -MinDigits 4 -WhatIf
.EXAMPLE
    .\RenameByName.ps1 -Path 'C:\Документы' -LogPath 'C:\Logs\names.json'
.EXAMPLE
    .\RenameByName.ps1 -Rollback -LogPath 'C:\Logs\names.json'
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium', DefaultParameterSetName = 'Rename')]
param(
    [Parameter(ParameterSetName = 'Rename', Position = 0)]
    [string]$Path = '.',

    [Parameter(ParameterSetName = 'Rename')]
    [ValidateRange(1, 99)]
    [Alias('Digits')]
    [int]$MinDigits = 1,

    [Parameter(ParameterSetName = 'Rename')]
    [ValidateRange(1, [int]::MaxValue)]
    [int]$StartNumber = 1,

    [Parameter(ParameterSetName = 'Rename')]
    [Parameter(ParameterSetName = 'Rollback', Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$LogPath,

    [Parameter(ParameterSetName = 'Rollback', Mandatory = $true)]
    [switch]$Rollback,

    [Parameter(ParameterSetName = 'Help', Mandatory = $true)]
    [Alias('h')]
    [switch]$ShowHelp
)

function Test-SamePath {
    param([string]$First, [string]$Second)
    return [string]::Equals($First, $Second, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-AbsolutePath {
    param([string]$InputPath)
    return [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InputPath))
}

function Save-RenameJournal {
    param([string]$JournalPath, [object]$Journal, [switch]$Create)
    $json = ConvertTo-Json -InputObject $Journal -Depth 8
    $encoding = New-Object System.Text.UTF8Encoding($false)
    if ($Create) {
        $stream = [System.IO.File]::Open($JournalPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write)
        try {
            $writer = New-Object System.IO.StreamWriter($stream, $encoding)
            try { $writer.Write($json); $writer.Flush() }
            finally { $writer.Dispose() }
        }
        finally { $stream.Dispose() }
    }
    else {
        $tempPath = "$JournalPath.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [System.IO.File]::WriteAllText($tempPath, $json, $encoding)
            # Замена через Move-Item не атомарна на всех файловых системах.
            [System.IO.File]::Copy($tempPath, $JournalPath, $true)
        }
        finally { if ([System.IO.File]::Exists($tempPath)) { [System.IO.File]::Delete($tempPath) } }
    }
}

function Invoke-RenameBatch {
    param([string]$Directory, [object[]]$Entries)

    $staged = New-Object System.Collections.ArrayList
    $completed = New-Object System.Collections.ArrayList
    try {
        foreach ($entry in $Entries) {
            $temporaryName = '.pswb-' + [guid]::NewGuid().ToString('N') + '.tmp'
            while (Test-Path -LiteralPath (Join-Path $Directory $temporaryName)) {
                $temporaryName = '.pswb-' + [guid]::NewGuid().ToString('N') + '.tmp'
            }
            Rename-Item -LiteralPath (Join-Path $Directory $entry.From) -NewName $temporaryName -ErrorAction Stop
            $entry.Temp = $temporaryName
            [void]$staged.Add($entry)
        }
        foreach ($entry in $Entries) {
            Rename-Item -LiteralPath (Join-Path $Directory $entry.Temp) -NewName $entry.To -ErrorAction Stop
            [void]$completed.Add($entry)
        }
    }
    catch {
        $originalError = $_
        $recoveryErrors = New-Object System.Collections.ArrayList
        # Освобождаем исходные имена, прежде чем восстанавливать их.
        foreach ($entry in $completed) {
            try {
                $recoveryName = '.pswb-' + [guid]::NewGuid().ToString('N') + '.tmp'
                Rename-Item -LiteralPath (Join-Path $Directory $entry.To) -NewName $recoveryName -ErrorAction Stop
                $entry.Temp = $recoveryName
            }
            catch { [void]$recoveryErrors.Add($_.Exception.Message) }
        }
        foreach ($entry in $staged) {
            if (-not (Test-Path -LiteralPath (Join-Path $Directory $entry.Temp) -PathType Leaf)) { continue }
            try { Rename-Item -LiteralPath (Join-Path $Directory $entry.Temp) -NewName $entry.From -ErrorAction Stop }
            catch { [void]$recoveryErrors.Add($_.Exception.Message) }
        }
        if ($recoveryErrors.Count -gt 0) {
            throw "Ошибка операции: $($originalError.Exception.Message). Восстановление неполное: $($recoveryErrors -join '; ')"
        }
        throw "Ошибка операции, исходные имена восстановлены: $($originalError.Exception.Message)"
    }
}

if ($ShowHelp) {
    Get-Help -Name $MyInvocation.MyCommand.Path -Full
    return
}

try {
    if ($Rollback) {
        $journalPath = Get-AbsolutePath $LogPath
        if (-not (Test-Path -LiteralPath $journalPath -PathType Leaf)) { throw "Журнал не найден: $journalPath" }
        $journal = Get-Content -LiteralPath $journalPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        if ($journal.Format -ne 'PSWorkbench.RenameByName/1' -or -not $journal.Directory -or $null -eq $journal.Entries) {
            throw 'Неподдерживаемый или повреждённый формат журнала.'
        }
        if ($journal.Status -ne 'Completed') { throw "Откат недоступен: состояние журнала '$($journal.Status)'." }
        $directory = [string]$journal.Directory
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { throw "Каталог не найден: $directory" }
        $entries = @($journal.Entries | ForEach-Object {
            [pscustomobject]@{ From = [string]$_.To; To = [string]$_.From; Temp = $null }
        })
        $expected = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $entries) {
            if ([System.IO.Path]::GetFileName($entry.From) -cne $entry.From -or
                [System.IO.Path]::GetFileName($entry.To) -cne $entry.To -or
                -not $expected.Add($entry.From)) { throw 'Журнал содержит некорректные или повторяющиеся имена.' }
        }
    }
    else {
        if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw "Каталог не найден: $Path" }
        $directory = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath
        $journalPath = if ($PSBoundParameters.ContainsKey('LogPath')) { Get-AbsolutePath $LogPath } else { $null }
        if ($journalPath -and (Test-Path -LiteralPath $journalPath)) { throw "Журнал уже существует: $journalPath" }
        $files = @(Get-ChildItem -LiteralPath $directory -File -Force -ErrorAction Stop | Where-Object {
            (-not $journalPath -or -not (Test-SamePath $_.FullName $journalPath)) -and
            -not ($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -and
            $_.BaseName -cmatch '^[0-9]+'
        } | ForEach-Object {
            $prefix = [regex]::Match($_.BaseName, '^[0-9]+').Value
            [pscustomobject]@{
                File = $_
                Number = [System.Numerics.BigInteger]::Parse($prefix, [System.Globalization.CultureInfo]::InvariantCulture)
            }
        })
        [array]::Sort($files, [System.Collections.Generic.Comparer[object]]::Create([System.Comparison[object]] {
            param($a, $b)
            $comparison = $a.Number.CompareTo($b.Number)
            if ($comparison -ne 0) { return $comparison }
            $comparison = [string]::Compare($a.File.Name, $b.File.Name, [System.StringComparison]::OrdinalIgnoreCase)
            if ($comparison -eq 0) { return [string]::CompareOrdinal($a.File.Name, $b.File.Name) }
            return $comparison
        }))
        if ($files.Count -eq 0) { Write-Output 'Файлы с числовым префиксом не найдены.'; return }
        $entries = @()
        $width = [Math]::Max($MinDigits, ([long]$StartNumber + $files.Count - 1).ToString().Length)
        for ($i = 0; $i -lt $files.Count; $i++) {
            $target = ('{0:D' + $width + '}' ) -f ([long]$StartNumber + $i)
            $target += $files[$i].File.Extension
            if ($files[$i].File.Name -cne $target) {
                $entries += [pscustomobject]@{ From = $files[$i].File.Name; To = $target; Temp = $null }
            }
        }
    }

    if ($entries.Count -eq 0) { Write-Output 'Изменения не требуются.'; return }

    $sourceNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $targetNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $entries) {
        if (-not $sourceNames.Add($entry.From) -or -not $targetNames.Add($entry.To)) {
            throw 'Обнаружены повторяющиеся исходные или целевые имена.'
        }
        if (-not (Test-Path -LiteralPath (Join-Path $directory $entry.From) -PathType Leaf)) {
            throw "Исходный файл отсутствует: $($entry.From)"
        }
    }
    foreach ($entry in $entries) {
        if (-not $sourceNames.Contains($entry.To) -and (Test-Path -LiteralPath (Join-Path $directory $entry.To))) {
            throw "Целевое имя занято: $($entry.To)"
        }
    }

    Write-Output "Каталог: $directory"
    Write-Output "Планируемых переименований: $($entries.Count)"
    foreach ($entry in $entries) { Write-Output "$($entry.From) -> $($entry.To)" }

    if ($WhatIfPreference) {
        Write-Output 'Режим WhatIf: файлы и журнал не изменены.'
        return
    }
    if (-not $PSCmdlet.ShouldProcess($directory, "Выполнить пакет из $($entries.Count) переименований")) { return }

    if (-not $Rollback -and $journalPath) {
        $logDirectory = Split-Path -Parent $journalPath
        if (-not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
            throw "Каталог журнала не существует: $logDirectory"
        }
        $journal = [pscustomobject]@{
            Format = 'PSWorkbench.RenameByName/1'
            Directory = $directory
            Status = 'Pending'
            CreatedAt = [datetime]::UtcNow.ToString('o')
            Entries = @($entries | ForEach-Object { @{ From = $_.From; To = $_.To } })
        }
        Save-RenameJournal -JournalPath $journalPath -Journal $journal -Create
    }

    Invoke-RenameBatch -Directory $directory -Entries $entries
    if ($journalPath) {
        $journal.Status = if ($Rollback) { 'RolledBack' } else { 'Completed' }
        Save-RenameJournal -JournalPath $journalPath -Journal $journal
    }
    Write-Output "Успешно переименовано: $($entries.Count)"
    if ($journalPath) { Write-Output "Журнал: $journalPath" }
}
catch {
    Write-Error -Message $_.Exception.Message -ErrorAction Continue
    $global:LASTEXITCODE = 1
}
