# PSWorkbench:Title=Сравнение файлов
# PSWorkbench:Target=File
<#
.SYNOPSIS
    Сравнивает две версии текстового файла построчно и показывает различия.

.DESCRIPTION
    Первый переданный файл считается новой версией, второй — старой.
    Строка считается изменённой при отличии хотя бы в одном символе (с учётом регистра).
    Участки длиннее трёх неизменённых строк сворачиваются многоточием "...".
    Если параметр -OutputPath не задан, результат выводится в терминал с подсветкой
    (красный — старые строки, зелёный — новые). Если -OutputPath указан, в файл
    записывается текстовая таблица без цветовых кодов. Существующий файл результата
    не перезаписывается без -Force. Сравнение предназначено для UTF-8 текстов.

.PARAMETER Path
    Путь к новой версии файла.

.PARAMETER OldPath
    Путь к старой версии файла.

.PARAMETER OutputPath
    Путь к файлу для сохранения результата в виде таблицы (необязательно).

.PARAMETER Force
    Разрешает перезапись существующего файла результата.

.PARAMETER ShowHelp
    Выводит справку по использованию скрипта.

.EXAMPLE
    .\CompareFiles.ps1 -Path "C:\Temp\new.txt" -OldPath "C:\Temp\old.txt"

.EXAMPLE
    .\CompareFiles.ps1 -Path "C:\Temp\new.txt" -OldPath "C:\Temp\old.txt" -OutputPath "C:\Temp\diff.txt"
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium', DefaultParameterSetName = 'Compare')]
param(
    [Parameter(ParameterSetName = 'Compare', Mandatory = $true, Position = 0)]
    [Alias('NewFile', 'NewPath')]
    [string]$Path,

    [Parameter(ParameterSetName = 'Compare', Mandatory = $true, Position = 1)]
    [Alias('OldFile')]
    [string]$OldPath,

    [Parameter(ParameterSetName = 'Compare', Position = 2)]
    [Alias('OutputFile')]
    [string]$OutputPath,

    [Parameter(ParameterSetName = 'Compare')]
    [switch]$Force,

    [Parameter(ParameterSetName = 'Help', Mandatory = $true)]
    [Alias('h')]
    [switch]$ShowHelp
)

$ErrorActionPreference = 'Stop'

if ($PSCmdlet.ParameterSetName -eq 'Help') {
    $scriptName = $MyInvocation.MyCommand.Name
    Write-Output @"
=== Сравнение двух файлов ===

Использование:
  .\$scriptName -Path <новый_файл> -OldPath <старый_файл> [-OutputPath <файл_результата>] [-Force] [-WhatIf]

Параметры:
  -Path (-NewFile)          Путь к новой версии файла.
  -OldPath (-OldFile)       Путь к старой версии файла.
  -OutputPath (-OutputFile) Путь к файлу для сохранения результата в виде таблицы.
  -Force                  Разрешить перезапись файла результата.
  -WhatIf                 Предварительный просмотр записи файла.
  -ShowHelp (-h)            Показать эту справку.

Правила вывода:
  - В терминале старые строки подсвечиваются красным, новые — зелёным.
  - В файле записывается таблица (номер строки | +/- | текст) без цветовых кодов.
  - Если подряд идёт более 3 неизменённых строк, лишние строки сворачиваются в "...".
  - Поддерживаются текстовые файлы UTF-8; бинарные файлы не поддерживаются.

Примеры:
  .\$scriptName "C:\Temp\new.txt" "C:\Temp\old.txt"
  .\$scriptName -Path "C:\Temp\new.txt" -OldPath "C:\Temp\old.txt" -OutputPath "C:\Temp\diff.txt"
"@
    exit 0
}

# Входные файлы должны существовать и быть обычными файлами.
$resolvedNew = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
$resolvedOld = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OldPath)

if (-not (Test-Path -LiteralPath $resolvedNew -PathType Leaf)) {
    Write-Error "Новая версия файла не найдена: $resolvedNew"
    exit 1
}
if (-not (Test-Path -LiteralPath $resolvedOld -PathType Leaf)) {
    Write-Error "Старая версия файла не найдена: $resolvedOld"
    exit 1
}

# ---------------------------------------------------------------
# Движок сравнения строк (алгоритм Майерса O(ND), C# 5)
# ---------------------------------------------------------------
if (-not ('PSWorkbenchFileDiff' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;

public class PSWorkbenchDiffItem
{
    public string Kind { get; set; }      // "=", "-", "+", "..."
    public int LineNumber { get; set; }   // 1-based номер строки (для "-" из старого, для "+"/"=" из нового)
    public string Text { get; set; }
}

public static class PSWorkbenchFileDiff
{
    private static PSWorkbenchDiffItem MakeItem(string kind, int lineNumber, string text)
    {
        PSWorkbenchDiffItem item = new PSWorkbenchDiffItem();
        item.Kind = kind;
        item.LineNumber = lineNumber;
        item.Text = text;
        return item;
    }

    private static List<PSWorkbenchDiffItem> ComputeRawDiff(string[] oldLines, string[] newLines)
    {
        List<PSWorkbenchDiffItem> result = new List<PSWorkbenchDiffItem>();
        int oldLen = oldLines.Length;
        int newLen = newLines.Length;

        int prefix = 0;
        while (prefix < oldLen && prefix < newLen &&
               string.Equals(oldLines[prefix], newLines[prefix], StringComparison.Ordinal))
        {
            prefix++;
        }

        int suffix = 0;
        while (suffix < (oldLen - prefix) && suffix < (newLen - prefix) &&
               string.Equals(oldLines[oldLen - 1 - suffix], newLines[newLen - 1 - suffix], StringComparison.Ordinal))
        {
            suffix++;
        }

        for (int i = 0; i < prefix; i++)
        {
            result.Add(MakeItem("=", i + 1, newLines[i]));
        }

        int n = oldLen - prefix - suffix;
        int m = newLen - prefix - suffix;

        if (n == 0)
        {
            for (int j = 0; j < m; j++)
            {
                result.Add(MakeItem("+", prefix + j + 1, newLines[prefix + j]));
            }
        }
        else if (m == 0)
        {
            for (int i = 0; i < n; i++)
            {
                result.Add(MakeItem("-", prefix + i + 1, oldLines[prefix + i]));
            }
        }
        else
        {
            int max = n + m;
            int maxD = Math.Min(max, 4000);
            int offset = max;
            int[] v = new int[2 * max + 1];
            List<int[]> trace = new List<int[]>();
            int foundD = -1;

            for (int d = 0; d <= maxD; d++)
            {
                if (d == 0)
                {
                    trace.Add(null);
                }
                else
                {
                    int sliceLen = 2 * d - 1;
                    int[] snap = new int[sliceLen];
                    Array.Copy(v, offset - (d - 1), snap, 0, sliceLen);
                    trace.Add(snap);
                }

                for (int k = -d; k <= d; k += 2)
                {
                    int x;
                    if (k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1]))
                    {
                        x = v[offset + k + 1];
                    }
                    else
                    {
                        x = v[offset + k - 1] + 1;
                    }

                    int y = x - k;
                    while (x < n && y < m &&
                           string.Equals(oldLines[prefix + x], newLines[prefix + y], StringComparison.Ordinal))
                    {
                        x++;
                        y++;
                    }

                    v[offset + k] = x;

                    if (x == n && y == m)
                    {
                        foundD = d;
                        break;
                    }
                }

                if (foundD != -1)
                {
                    break;
                }
            }

            if (foundD != -1)
            {
                List<PSWorkbenchDiffItem> rev = new List<PSWorkbenchDiffItem>();
                int cx = n;
                int cy = m;

                for (int d = foundD; d >= 1; d--)
                {
                    int[] prevV = trace[d];
                    int shift = d - 1;
                    int k = cx - cy;
                    int prevK;

                    if (k == -d || (k != d && prevV[k - 1 + shift] < prevV[k + 1 + shift]))
                    {
                        prevK = k + 1;
                    }
                    else
                    {
                        prevK = k - 1;
                    }

                    int prevX = prevV[prevK + shift];
                    int prevY = prevX - prevK;

                    while (cx > prevX && cy > prevY)
                    {
                        cx--;
                        cy--;
                        rev.Add(MakeItem("=", prefix + cy + 1, newLines[prefix + cy]));
                    }

                    if (cx == prevX)
                    {
                        rev.Add(MakeItem("+", prefix + prevY + 1, newLines[prefix + prevY]));
                    }
                    else
                    {
                        rev.Add(MakeItem("-", prefix + prevX + 1, oldLines[prefix + prevX]));
                    }

                    cx = prevX;
                    cy = prevY;
                }

                while (cx > 0 && cy > 0)
                {
                    cx--;
                    cy--;
                    rev.Add(MakeItem("=", prefix + cy + 1, newLines[prefix + cy]));
                }

                rev.Reverse();
                result.AddRange(rev);
            }
            else
            {
                throw new InvalidOperationException(
                    "Слишком много различий для точного сравнения (предел 4000 операций). " +
                    "Сравните файлы меньшего размера или разделите их на части.");
            }
        }

        for (int s = 0; s < suffix; s++)
        {
            int newIdx = newLen - suffix + s;
            result.Add(MakeItem("=", newIdx + 1, newLines[newIdx]));
        }

        return result;
    }

    public static List<PSWorkbenchDiffItem> Compare(string[] oldLines, string[] newLines)
    {
        List<PSWorkbenchDiffItem> raw = ComputeRawDiff(oldLines, newLines);

        // Попарно чередуем удаления и добавления внутри каждого блока изменений (-, +, -, +)
        List<PSWorkbenchDiffItem> interleaved = new List<PSWorkbenchDiffItem>(raw.Count);
        bool hasChanges = false;
        int i = 0;

        while (i < raw.Count)
        {
            if (raw[i].Kind == "=")
            {
                interleaved.Add(raw[i]);
                i++;
            }
            else
            {
                hasChanges = true;
                List<PSWorkbenchDiffItem> dels = new List<PSWorkbenchDiffItem>();
                List<PSWorkbenchDiffItem> ins = new List<PSWorkbenchDiffItem>();

                while (i < raw.Count && raw[i].Kind != "=")
                {
                    if (raw[i].Kind == "-") dels.Add(raw[i]);
                    else ins.Add(raw[i]);
                    i++;
                }

                int pairs = Math.Max(dels.Count, ins.Count);
                for (int p = 0; p < pairs; p++)
                {
                    if (p < dels.Count) interleaved.Add(dels[p]);
                    if (p < ins.Count) interleaved.Add(ins[p]);
                }
            }
        }

        if (!hasChanges)
        {
            return new List<PSWorkbenchDiffItem>();
        }

        // Сворачиваем участки длиной больше 3 неизменённых строк в "..."
        List<PSWorkbenchDiffItem> display = new List<PSWorkbenchDiffItem>();
        int idx = 0;
        while (idx < interleaved.Count)
        {
            if (interleaved[idx].Kind != "=")
            {
                display.Add(interleaved[idx]);
                idx++;
                continue;
            }

            int start = idx;
            while (idx < interleaved.Count && interleaved[idx].Kind == "=")
            {
                idx++;
            }

            int count = idx - start;
            bool hasPrevChange = (start > 0);
            bool hasNextChange = (idx < interleaved.Count);

            if (count <= 3)
            {
                for (int k = start; k < idx; k++)
                {
                    display.Add(interleaved[k]);
                }
            }
            else if (hasPrevChange && hasNextChange)
            {
                display.Add(interleaved[start]);
                display.Add(MakeItem("...", 0, "..."));
                display.Add(interleaved[idx - 1]);
            }
            else if (!hasPrevChange && hasNextChange)
            {
                display.Add(MakeItem("...", 0, "..."));
                display.Add(interleaved[idx - 1]);
            }
            else
            {
                display.Add(interleaved[start]);
                display.Add(MakeItem("...", 0, "..."));
            }
        }

        return display;
    }
}
'@
}

# ---------------------------------------------------------------
# Чтение файлов и расчёт различий
# ---------------------------------------------------------------
# Строгий декодер не заменяет повреждённые байты символом U+FFFD.
$utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$newLines = [System.IO.File]::ReadAllLines($resolvedNew, $utf8Strict)
$oldLines = [System.IO.File]::ReadAllLines($resolvedOld, $utf8Strict)

$diffItems = [PSWorkbenchFileDiff]::Compare($oldLines, $newLines)

# ---------------------------------------------------------------
# Вариант 1: запись таблицы в выходной файл (без цветовых кодов)
# ---------------------------------------------------------------
if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
    $resolvedOut = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    if ([string]::Equals($resolvedOut, $resolvedNew, [StringComparison]::OrdinalIgnoreCase) -or
        [string]::Equals($resolvedOut, $resolvedOld, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Файл результата не может совпадать ни с одним из сравниваемых файлов.'
    }

    if ((Test-Path -LiteralPath $resolvedOut) -and -not $Force) {
        throw "Файл результата уже существует: $resolvedOut. Для перезаписи укажите -Force."
    }

    $tableLines = New-Object 'System.Collections.Generic.List[string]'

    if ($diffItems.Count -eq 0) {
        $tableLines.Add('Файлы идентичны — различий не найдено.')
    }
    else {
        $maxNum = 0
        foreach ($item in $diffItems) {
            if ($item.LineNumber -gt $maxNum) { $maxNum = $item.LineNumber }
        }
        $colNumWidth = [Math]::Max(6, $maxNum.ToString().Length)
        $colSignWidth = 6

        $tableLines.Add(("{0,-$colNumWidth} | {1,-$colSignWidth} | {2}" -f 'Строка', 'Статус', 'Текст'))
        $tableLines.Add(("{0}-+-{1}-+------" -f ('-' * $colNumWidth), ('-' * $colSignWidth)))

        foreach ($item in $diffItems) {
            if ($item.Kind -eq '...') {
                $tableLines.Add(("{0,-$colNumWidth} | {1,-$colSignWidth} | {2}" -f '...', '', '...'))
            }
            else {
                $sign = if ($item.Kind -eq '=') { '' } else { $item.Kind }
                $tableLines.Add(("{0,-$colNumWidth} | {1,-$colSignWidth} | {2}" -f $item.LineNumber, $sign, $item.Text))
            }
        }
    }

    if (-not $PSCmdlet.ShouldProcess($resolvedOut, 'Записать результаты сравнения')) {
        return
    }

    $outDir = Split-Path -Parent $resolvedOut
    if ($outDir -and -not (Test-Path -LiteralPath $outDir -PathType Container)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }

    # CreateNew исключает случайную перезапись при параллельном создании файла.
    $mode = if ($Force) { [System.IO.FileMode]::Create } else { [System.IO.FileMode]::CreateNew }
    $stream = New-Object System.IO.FileStream($resolvedOut, $mode, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        $writer = [System.IO.StreamWriter]::new($stream, [System.Text.UTF8Encoding]::new($true))
        try {
            foreach ($line in $tableLines) { $writer.WriteLine($line) }
        }
        finally { $writer.Dispose() }
    }
    finally { $stream.Dispose() }

    $removedCount = @($diffItems | Where-Object { $_.Kind -eq '-' }).Count
    $addedCount   = @($diffItems | Where-Object { $_.Kind -eq '+' }).Count

    Write-Output "=== Сравнение файлов завершено ==="
    Write-Output ("Новая версия : {0}" -f $resolvedNew)
    Write-Output ("Старая версия: {0}" -f $resolvedOld)
    Write-Output ("Удалено строк: {0}" -f $removedCount)
    Write-Output ("Добавлено    : {0}" -f $addedCount)
    Write-Output ("Результат    : {0}" -f $resolvedOut)
    exit 0
}

# ---------------------------------------------------------------
# Вариант 2: цветной вывод в терминал
# ---------------------------------------------------------------
if ($diffItems.Count -eq 0) {
    Write-Output 'Файлы идентичны — различий не найдено.'
    exit 0
}

# Перенаправленный вывод не должен содержать управляющие ANSI-последовательности.
$useAnsi = (-not [Console]::IsOutputRedirected) -and
    (($PSVersionTable.PSVersion.Major -ge 7) -or (-not [string]::IsNullOrEmpty($env:WT_SESSION)))
$esc     = [char]27
$red     = "${esc}[38;2;239;83;80m"
$green   = "${esc}[38;2;52;197;135m"
$muted   = "${esc}[38;2;127;137;152m"
$reset   = "${esc}[0m"

foreach ($item in $diffItems) {
    if ($useAnsi) {
        switch ($item.Kind) {
            '-'   { Write-Output "${red}$($item.Text)${reset}" }
            '+'   { Write-Output "${green}$($item.Text)${reset}" }
            '...' { Write-Output "${muted}...${reset}" }
            default { Write-Output $item.Text }
        }
    }
    else {
        if ([Console]::IsOutputRedirected) {
            $prefix = if ($item.Kind -eq '=') { ' ' } elseif ($item.Kind -eq '...') { ' ' } else { $item.Kind }
            Write-Output ("{0} {1}" -f $prefix, $item.Text)
        }
        else {
            switch ($item.Kind) {
                '-'   { Write-Host $item.Text -ForegroundColor Red }
                '+'   { Write-Host $item.Text -ForegroundColor Green }
                '...' { Write-Host '...' -ForegroundColor DarkGray }
                default { Write-Host $item.Text }
            }
        }
    }
}