# PSWorkbench:Title=Свойства файла
# PSWorkbench:Target=File
<#
.SYNOPSIS
    Выводит свойства указанного файла в структурированном и удобочитаемом виде.
.DESCRIPTION
    Показывает краткую сводку, базовые свойства .NET (включая сведения о версии исполняемых файлов
    и данные о ссылках), расширенные метаданные Windows Shell, контрольные суммы и цифровую подпись.
.PARAMETER Path
    Путь к файлу.
.PARAMETER Mode
    Глубина вывода: Summary (кратко), Basic (базовые свойства), Extended (расширенные метаданные), All (все свойства).
.PARAMETER IncludeHash
    Вычислить контрольную сумму выбранным алгоритмом (по умолчанию SHA-256).
.PARAMETER HashAlgorithm
    Алгоритм контрольной суммы. Указание параметра включает вычисление хэша.
.PARAMETER IncludeSignature
    Проверить цифровую подпись Authenticode в Windows.
.PARAMETER AsJson
    Вывести свойства в формате JSON. Предупреждения передаются отдельным потоком.
.PARAMETER ShowHelp
    Вывести справку по использованию скрипта.
.EXAMPLE
    .\FileInfo.ps1 -Path "C:\Temp\photo.png" -Mode Summary
.EXAMPLE
    .\FileInfo.ps1 -Path "C:\Temp\photo.png" -Mode All -IncludeHash
#>
[CmdletBinding(DefaultParameterSetName = 'Inspect')]
param(
    [Parameter(ParameterSetName = 'Inspect', Mandatory = $true, Position = 0)]
    [Alias('FilePath')]
    [string]$Path,

    [Parameter(ParameterSetName = 'Inspect', Position = 1)]
    [ValidateSet('Summary', 'Basic', 'Extended', 'All')]
    [string]$Mode = 'Summary',

    [Parameter(ParameterSetName = 'Inspect')]
    [switch]$IncludeHash,

    [Parameter(ParameterSetName = 'Inspect')]
    [ValidateSet('SHA256', 'SHA384', 'SHA512')]
    [string]$HashAlgorithm = 'SHA256',

    [Parameter(ParameterSetName = 'Inspect')]
    [switch]$IncludeSignature,

    [Parameter(ParameterSetName = 'Inspect')]
    [switch]$AsJson,

    [Parameter(ParameterSetName = 'Help', Mandatory = $true)]
    [Alias('h')]
    [switch]$ShowHelp
)

if ($ShowHelp) {
    $scriptName = $MyInvocation.MyCommand.Name
    Write-Output @"
Использование: .\$scriptName -Path <путь_к_файлу> [-Mode <режим>] [-IncludeHash] [-HashAlgorithm <алгоритм>] [-IncludeSignature] [-AsJson]

Параметры:
  -Path (-FilePath)  Путь к файлу.
  -Mode              Глубина вывода:
                       Summary   краткая сводка
                       Basic     базовые свойства файловой системы и сведения о версии
                       Extended  расширенные метаданные Windows Shell
                       All       базовые свойства и расширенные метаданные
  -IncludeHash       Добавить контрольную сумму (по умолчанию SHA-256).
  -HashAlgorithm     SHA256, SHA384 или SHA512; включает вычисление хэша.
  -IncludeSignature  Проверить цифровую подпись Authenticode.
  -AsJson            Вывести свойства в формате JSON.
  -ShowHelp (-h)     Показать эту справку.

Примеры:
  .\$scriptName -Path "C:\Temp\photo.png" -Mode Summary
  .\$scriptName -Path "C:\Temp\photo.png" -Mode All -IncludeHash
"@
    return
}

function Format-FileSize {
    param([long]$Bytes)

    if ($Bytes -lt 1024) {
        return "$Bytes Б"
    }

    $units = @('КиБ', 'МиБ', 'ГиБ', 'ТиБ', 'ПиБ')
    $size = [double]$Bytes
    $index = -1

    do {
        $size /= 1024
        $index++
    } while ($size -ge 1024 -and $index -lt ($units.Count - 1))

    return ('{0:N2} {1}' -f $size, $units[$index])
}

function Clear-ShellText {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return ($Text -replace '[\u200E\u200F\u202A-\u202E\u2066-\u2069]', '').Trim()
}

function Write-PropertySection {
    param(
        [string]$Title,
        [System.Collections.IDictionary]$Rows
    )

    if (-not $Rows -or $Rows.Count -eq 0) { return }

    $maxKeyLen = 18
    foreach ($key in $Rows.Keys) {
        $len = ([string]$key).Length
        if ($len -gt $maxKeyLen) { $maxKeyLen = $len }
    }
    if ($maxKeyLen -gt 34) { $maxKeyLen = 34 }

    Write-Output "=== $Title ==="
    foreach ($key in $Rows.Keys) {
        $val = [string]$Rows[$key]
        Write-Output ("{0,-$maxKeyLen} : {1}" -f $key, $val)
    }
}

function Get-SummaryRows {
    param([System.IO.FileInfo]$File)

    $rows = [ordered]@{
        'Имя' = $File.Name
        'Путь' = $File.FullName
        'Размер' = '{0} ({1:N0} байт)' -f (Format-FileSize -Bytes $File.Length), $File.Length
        'Атрибуты' = [string]$File.Attributes
        'Создан' = $File.CreationTime.ToString('yyyy-MM-dd HH:mm:ss')
        'Изменён' = $File.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        'Последний доступ' = $File.LastAccessTime.ToString('yyyy-MM-dd HH:mm:ss')
    }
    return $rows
}

function Get-BasicRows {
    param([System.IO.FileInfo]$File)

    $rows = [ordered]@{
        'Имя файла' = $File.Name
        'Базовое имя' = $File.BaseName
        'Расширение' = if ($File.Extension) { $File.Extension } else { '(нет)' }
        'Папка' = $File.DirectoryName
        'Полный путь' = $File.FullName
        'Размер' = '{0} ({1:N0} байт)' -f (Format-FileSize -Bytes $File.Length), $File.Length
        'Атрибуты' = [string]$File.Attributes
        'Только чтение' = if ($File.IsReadOnly) { 'Да' } else { 'Нет' }
        'Создан' = $File.CreationTime.ToString('yyyy-MM-dd HH:mm:ss')
        'Создан (UTC)' = $File.CreationTimeUtc.ToString('yyyy-MM-dd HH:mm:ss')
        'Изменён' = $File.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        'Изменён (UTC)' = $File.LastWriteTimeUtc.ToString('yyyy-MM-dd HH:mm:ss')
        'Последний доступ' = $File.LastAccessTime.ToString('yyyy-MM-dd HH:mm:ss')
        'Последний доступ (UTC)' = $File.LastAccessTimeUtc.ToString('yyyy-MM-dd HH:mm:ss')
    }

    if ($File.PSObject.Properties['LinkType'] -and $File.LinkType) {
        $rows['Тип ссылки'] = [string]$File.LinkType
    }
    if ($File.PSObject.Properties['Target'] -and $File.Target) {
        $rows['Цель ссылки'] = ($File.Target -join ', ')
    }

    return $rows
}

function Get-VersionRows {
    param([System.IO.FileInfo]$File)

    $rows = [ordered]@{}
    try {
        $vi = $File.VersionInfo
        if (-not $vi) { return $rows }

        $fields = [ordered]@{
            'Описание' = $vi.FileDescription
            'Продукт' = $vi.ProductName
            'Версия файла' = $vi.FileVersion
            'Версия продукта' = $vi.ProductVersion
            'Компания' = $vi.CompanyName
            'Исходное имя' = $vi.OriginalFilename
            'Авторские права' = $vi.LegalCopyright
        }

        foreach ($k in $fields.Keys) {
            $v = if ($null -ne $fields[$k]) { ([string]$fields[$k]).Trim() } else { '' }
            if (-not [string]::IsNullOrWhiteSpace($v)) {
                $rows[$k] = $v
            }
        }
    }
    catch {
        Write-Warning "Не удалось получить сведения о версии: $($_.Exception.Message)"
    }
    return $rows
}

function Get-ExtendedRows {
    param([System.IO.FileInfo]$File)

    $rows = [ordered]@{}
    if ($env:OS -ne 'Windows_NT') {
        Write-Warning 'Метаданные Windows Shell доступны только в Windows.'
        return $rows
    }

    $shell = $null
    $folder = $null
    $shellItem = $null

    try {
        $shell = New-Object -ComObject Shell.Application -ErrorAction Stop
        $folder = $shell.Namespace($File.DirectoryName)
        if ($null -eq $folder) {
            Write-Warning "Не удалось открыть каталог в Windows Shell: $($File.DirectoryName)"
            return $rows
        }

        $shellItem = $folder.ParseName($File.Name)
        if ($null -eq $shellItem) {
            Write-Warning "Не удалось получить объект Windows Shell для файла: $($File.Name)"
            return $rows
        }

        $failedColumns = 0
        # Номера столбцов зависят от версии Windows и обработчиков свойств.
        for ($index = 0; $index -le 400; $index++) {
            try {
                $propName = Clear-ShellText ($folder.GetDetailsOf($null, $index))
                if ([string]::IsNullOrWhiteSpace($propName)) { continue }

                $propValue = Clear-ShellText ($folder.GetDetailsOf($shellItem, $index))
                if ([string]::IsNullOrWhiteSpace($propValue)) { continue }

                if ($rows.Contains($propName)) {
                    if ($rows[$propName] -eq $propValue) { continue }
                    $propName = "$propName ($index)"
                }
                $rows[$propName] = $propValue
            }
            catch {
                $failedColumns++
            }
        }
        if ($failedColumns -gt 0) {
            Write-Warning "Не удалось прочитать столбцы Windows Shell: $failedColumns."
        }
    }
    catch {
        Write-Warning "Не удалось получить расширенные метаданные: $($_.Exception.Message)"
    }
    finally {
        foreach ($comObj in @($shellItem, $folder, $shell)) {
            if ($null -ne $comObj -and [System.Runtime.InteropServices.Marshal]::IsComObject($comObj)) {
                try {
                    [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObj)
                }
                catch { Write-Verbose "Ошибка освобождения COM-объекта: $($_.Exception.Message)" }
            }
        }
    }

    return $rows
}

function Get-HashRows {
    param(
        [System.IO.FileInfo]$File,
        [string]$Algorithm
    )

    $rows = [ordered]@{}
    try {
        $File.Refresh()
        $length = $File.Length
        $modified = $File.LastWriteTimeUtc
        $hash = Get-FileHash -LiteralPath $File.FullName -Algorithm $Algorithm -ErrorAction Stop
        $File.Refresh()
        if ($File.Length -ne $length -or $File.LastWriteTimeUtc -ne $modified) {
            Write-Warning 'Файл изменился во время вычисления контрольной суммы.'
            return $rows
        }
        $rows[($Algorithm -replace '^SHA', 'SHA-')] = $hash.Hash
    }
    catch {
        Write-Warning "Не удалось вычислить ${Algorithm}: $($_.Exception.Message)"
    }
    return $rows
}

function Get-SignatureRows {
    param([System.IO.FileInfo]$File)

    $rows = [ordered]@{}
    if ($env:OS -ne 'Windows_NT') {
        Write-Warning 'Проверка Authenticode доступна только в Windows.'
        return $rows
    }

    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $File.FullName -ErrorAction Stop
        $rows['Статус'] = [string]$signature.Status
        $rows['Описание статуса'] = $signature.StatusMessage
        if ($signature.SignerCertificate) {
            $certificate = $signature.SignerCertificate
            $rows['Подписант'] = $certificate.Subject
            $rows['Издатель сертификата'] = $certificate.Issuer
            $rows['Отпечаток сертификата'] = $certificate.Thumbprint
            $rows['Срок действия до (UTC)'] = $certificate.NotAfter.ToUniversalTime().ToString('o')
        }
    }
    catch {
        Write-Warning "Не удалось проверить цифровую подпись: $($_.Exception.Message)"
    }
    return $rows
}

try {
    $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($file -isnot [System.IO.FileInfo]) {
        throw 'Указанный путь не является путём к файлу файловой системы.'
    }
    $file.Refresh()
    if (-not $file.Exists) {
        throw 'Файл не существует или недоступен.'
    }
    $sections = [ordered]@{}

    if ($Mode -eq 'Summary') {
        $sections['Краткая сводка'] = Get-SummaryRows -File $file
    }
    if ($Mode -in @('Basic', 'All')) {
        $sections['Базовые свойства'] = Get-BasicRows -File $file
        $versionRows = Get-VersionRows -File $file
        if ($versionRows.Count -gt 0) {
            $sections['Сведения о версии'] = $versionRows
        }
    }
    if ($Mode -in @('Extended', 'All')) {
        $sections['Расширенные метаданные'] = Get-ExtendedRows -File $file
    }
    if ($IncludeHash -or $PSBoundParameters.ContainsKey('HashAlgorithm')) {
        $sections['Контрольная сумма'] = Get-HashRows -File $file -Algorithm $HashAlgorithm
    }
    if ($IncludeSignature) {
        $sections['Цифровая подпись'] = Get-SignatureRows -File $file
    }

    if ($AsJson) {
        ConvertTo-Json -InputObject $sections -Depth 5
    }
    else {
        $first = $true
        foreach ($title in $sections.Keys) {
            if (-not $first) { Write-Output '' }
            if ($sections[$title].Count -gt 0) {
                Write-PropertySection -Title $title -Rows $sections[$title]
            }
            else {
                Write-Output "=== $title ==="
                Write-Output 'Данные отсутствуют или недоступны.'
            }
            $first = $false
        }
    }
}
catch {
    Write-Error "Не удалось получить свойства файла '$Path': $($_.Exception.Message)"
    exit 1
}
