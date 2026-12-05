# Set-Utf8Bom.ps1 -- 把目录下所有 .ps1 统一改写为 UTF-8 with BOM
# 为什么必须这么做：Windows PowerShell 5.1 读「无 BOM 的 UTF-8」脚本时按 ANSI(GBK) 解码，
# 中文注释的字节会把紧随其后的 ASCII 字符（引号、花括号）吃掉，报一堆莫名其妙的语法错误。
# 注意：判断 BOM 不能用 StartsWith——U+FEFF 在文化敏感比较里是可忽略字符，永远返回 True。
param([string]$Root = (Split-Path -Parent $PSScriptRoot))
$plain = New-Object System.Text.UTF8Encoding($false)
$bom = New-Object System.Text.UTF8Encoding($true)

Get-ChildItem -LiteralPath $Root -Recurse -Filter *.ps1 | ForEach-Object {
    $text = [System.IO.File]::ReadAllText($_.FullName, $plain)
    if ($text.Length -gt 0 -and [int]$text[0] -eq 0xFEFF) { $text = $text.Substring(1) }
    [System.IO.File]::WriteAllText($_.FullName, $text, $bom)
    Write-Host "BOM 已写入: $($_.Name)" -ForegroundColor DarkGray
}
