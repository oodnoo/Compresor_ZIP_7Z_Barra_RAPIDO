# Portable ZIP target-size compressor. Requires Internet ONLY on first run if no 7-Zip is installed.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$bin = Join-Path $root '7zip_portable'
$work = $null
$script:tempCandidates = @()
function Format-Bytes([double]$n) {
    if ($n -ge 1GB) { return ('{0:N2} GB' -f ($n/1GB)) }
    if ($n -ge 1MB) { return ('{0:N2} MB' -f ($n/1MB)) }
    if ($n -ge 1KB) { return ('{0:N2} KB' -f ($n/1KB)) }
    return ('{0:N0} bytes' -f $n)
}
function Format-Time([double]$seconds) {
    if ([double]::IsNaN($seconds) -or [double]::IsInfinity($seconds) -or $seconds -lt 0) { return '--:--:--' }
    # TimeSpan 'hh' se reinicia a 00 al pasar de 24 h; se usan horas totales.
    $ts = [TimeSpan]::FromSeconds([Math]::Floor($seconds))
    return ('{0:00}:{1:00}:{2:00}' -f [Math]::Floor($ts.TotalHours), $ts.Minutes, $ts.Seconds)
}
function Test-7ZipOk([int]$code) {
    # 7-Zip: 0 = OK, 1 = aviso (p. ej. un archivo bloqueado/omitido), 2+ = error.
    if ($code -eq 1) { Write-Host 'Aviso: 7-Zip termino con advertencias (codigo 1). Algun archivo pudo omitirse.' -ForegroundColor Yellow }
    return ($code -eq 0 -or $code -eq 1)
}
function Get-7Zip {
    $local = Join-Path $bin '7za.exe'
    if (Test-Path -LiteralPath $local) { return $local }
    # ProgramW6432 apunta a 'Program Files' de 64 bits aunque PowerShell se ejecute en 32 bits.
    $known = @("$env:ProgramW6432\7-Zip\7z.exe", "$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe")
    $inPath = Get-Command 7z.exe,7za.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($inPath) { $known += $inPath.Source }
    foreach ($candidate in $known) { if ($candidate -and (Test-Path -LiteralPath $candidate)) { return $candidate } }
    Write-Host 'Descargando 7-Zip PORTABLE oficial (solo la primera vez)...' -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $bin -Force | Out-Null
    $bootstrap = Join-Path $bin '7zr.exe'
    $archive = Join-Path $bin '7z-extra.7z'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $wc = New-Object Net.WebClient
    try {
        $wc.DownloadFile('https://www.7-zip.org/a/7zr.exe', $bootstrap)
        # La version 26.06 no existe. Se prueban versiones publicadas, de la mas nueva a la mas antigua,
        # primero en 7-zip.org y luego en GitHub.
        $versions = @('26.04','26.03','26.02','26.01','26.00','25.01')
        $downloaded = $false
        $lastError = $null
        foreach ($v in $versions) {
            $tag = $v.Replace('.','')
            foreach ($url in @("https://www.7-zip.org/a/7z$tag-extra.7z", "https://github.com/ip7z/7zip/releases/download/$v/7z$tag-extra.7z")) {
                try {
                    $wc.DownloadFile($url, $archive)
                    if ((Get-Item -LiteralPath $archive).Length -gt 100KB) { $downloaded = $true; break }
                } catch { $lastError = $_.Exception.Message }
            }
            if ($downloaded) { break }
        }
        if (-not $downloaded) { throw ('No se encontro ningun paquete 7-Zip Extra. ' + $lastError) }
        & $bootstrap x '-y' "-o$bin" $archive | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'No se pudo extraer el paquete 7-Zip Extra.' }
        if (-not (Test-Path -LiteralPath $local)) { throw 'El paquete no contiene 7za.exe.' }
        Remove-Item -LiteralPath $bootstrap,$archive -Force -ErrorAction SilentlyContinue
        return $local
    } catch {
        throw ('No se pudo obtener 7-Zip portable. Comprueba Internet o instala 7-Zip desde https://www.7-zip.org/. Detalle: ' + $_.Exception.Message)
    } finally { $wc.Dispose() }
}
function Get-Size([string]$path) {
    if (Test-Path -LiteralPath $path -PathType Leaf) { return [double](Get-Item -LiteralPath $path).Length }
    return [double]((Get-ChildItem -LiteralPath $path -File -Recurse -Force | Measure-Object -Property Length -Sum).Sum)
}
function Show-Bar([int]$percent, [double]$elapsed, [double]$sourceBytes, [string]$stage, [int]$tick, [bool]$final = $false) {
    $barWidth = 30
    if ($percent -ge 0) {
        $percent = [Math]::Min(100, [Math]::Max(0, $percent))
        $filled = [int][Math]::Floor($barWidth * $percent / 100.0)
        $bar = ('#' * $filled) + ('-' * ($barWidth - $filled))
        $speed = if ($elapsed -gt 0 -and $percent -gt 0) { ('{0:N2} MB/s' -f ($sourceBytes * $percent / 100 / $elapsed / 1MB)) } else { 'calculando' }
        $eta = if ($percent -gt 0 -and $percent -lt 100) { Format-Time ($elapsed * (100-$percent) / $percent) } elseif ($percent -eq 100) { '00:00:00' } else { '--:--:--' }
        $label = ('{0,3}%' -f $percent)
    } else {
        # 7-Zip does not always emit progress when its output is redirected.
        # Moving marker represents ACTIVITY, not a fabricated percentage.
        $pos = $tick % ($barWidth * 2 - 2)
        if ($pos -ge $barWidth) { $pos = ($barWidth * 2 - 2) - $pos }
        $bar = ('-' * $pos) + '#' + ('-' * ($barWidth - $pos - 1))
        $speed = 'calculando'
        $eta = '--:--:--'
        $label = ' --%'
    }
    $line = ('[{0}] {1}  Vel: {2}  Tiempo: {3}  Falta: {4}' -f $bar,$label,$speed,(Format-Time $elapsed),$eta)
    # A stable, single-line console display: overwrite previous line.
    $width = 100
    try { $width = [Math]::Max(40, [Console]::WindowWidth - 1) } catch { }
    if ($line.Length -gt $width) { $line = $line.Substring(0,$width) }
    Write-Host ("`r" + $line.PadRight($width)) -NoNewline
    if ($final) { Write-Host '' }
}
function Get-LastPercent([string]$logFile, [string]$errFile) {
    # 7-Zip can send its progress stream to stdout or stderr.
    $result = -1
    foreach ($file in @($logFile,$errFile)) {
        try {
            if (-not (Test-Path -LiteralPath $file)) { continue }
            $stream = [IO.File]::Open($file,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::ReadWrite)
            try {
                $length = [int][Math]::Min(65536, $stream.Length)
                if ($length -eq 0) { continue }
                [void]$stream.Seek(-$length,[IO.SeekOrigin]::End)
                $buffer = New-Object byte[] $length
                $count = $stream.Read($buffer,0,$length)
                $s = [Text.Encoding]::UTF8.GetString($buffer,0,$count)
                # El progreso de 7-Zip empieza tras un retroceso (\b), \r o salto de linea.
                # Asi no se confunde con un '%' que aparezca en el nombre de un archivo.
                $found = [regex]::Matches($s,'(?:^|[\r\n\x08])[ \t]*(\d{1,3})%')
                if ($found.Count -gt 0) {
                    $result = [Math]::Max($result,[Math]::Min(100,[int]$found[$found.Count-1].Groups[1].Value))
                }
            } finally { $stream.Dispose() }
        } catch { }
    }
    return $result
}
function Compress-WithProgress([string]$exe, [string]$baseDir, [string]$item, [string]$dest, [string[]]$options, [double]$sourceBytes, [string]$label, [string]$archiveType) {
    $progressLog = Join-Path $work ('progress-' + [guid]::NewGuid().ToString('N') + '.log')
    $errorLog = Join-Path $work ('errors-' + [guid]::NewGuid().ToString('N') + '.log')
    # -bsp1: 7-Zip percent output to stdout; -bso0 suppresses verbose lines.
    $arguments = @('a', ('-t' + $archiveType), '-y', '-bsp1', '-bso0', '-bse2', '-sccUTF-8') + $options + @(('"' + $dest + '"'), ('"' + $item + '"'))
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.Arguments = ($arguments -join ' ')
    $info.WorkingDirectory = $baseDir
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $info
    $outFile = $null
    $errFile = $null
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $lastPercent = -1
    $tick = 0
    try {
        # Buffer de 1 byte: lo que escribe la copia asincrona llega al disco al instante.
        # Antes se llamaba a Flush() desde este hilo mientras CopyToAsync escribia en otro,
        # y FileStream no es seguro entre hilos (excepciones o logs corruptos).
        $outFile = New-Object IO.FileStream($progressLog, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite, 1)
        $errFile = New-Object IO.FileStream($errorLog, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite, 1)
        Write-Host ("Procesando: {0}" -f $label) -ForegroundColor Cyan
        Show-Bar -1 0 $sourceBytes $label 0
        if (-not $process.Start()) { throw 'No se pudo iniciar 7-Zip.' }
        # Asynchronous stream copies prevent stdout/stderr deadlocks.
        $outTask = $process.StandardOutput.BaseStream.CopyToAsync($outFile)
        $errTask = $process.StandardError.BaseStream.CopyToAsync($errFile)
        while (-not $process.WaitForExit(350)) {
            $percentageNow = Get-LastPercent $progressLog $errorLog
            if ($percentageNow -ge 0) { $lastPercent = [Math]::Max($lastPercent,$percentageNow) }
            $tick++
            Show-Bar $lastPercent $watch.Elapsed.TotalSeconds $sourceBytes $label $tick
        }
        $process.WaitForExit()
        [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($outTask,$errTask))
        $outFile.Flush()
        $errFile.Flush()
        $exitCode = $process.ExitCode
        $watch.Stop()
        if ($exitCode -eq 1) { Write-Host '' }
        if (-not (Test-7ZipOk $exitCode)) {
            Write-Host ''
            # Read from the log streams only AFTER releasing our write handles.
            # 7-Zip may have finished but PowerShell still holds these files open.
            $outFile.Dispose(); $outFile = $null
            $errFile.Dispose(); $errFile = $null
            $detail = ''
            foreach ($file in @($errorLog, $progressLog)) {
                try {
                    $stream = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                    try {
                        $reader = New-Object IO.StreamReader($stream)
                        try { $detail = $reader.ReadToEnd() } finally { $reader.Dispose() }
                    } finally { $stream.Dispose() }
                    if ($detail) { break }
                } catch { }
            }
            # Quitar retrocesos y otros caracteres de control de la barra de 7-Zip.
            $detail = ([regex]::Replace($detail, '[\x00-\x08\x0B\x0C\x0E-\x1F]+', ' ')).Trim()
            if ($detail.Length -gt 1200) { $detail = $detail.Substring(0,1200) }
            throw "7-Zip termino con codigo $exitCode. $detail"
        }
        if (-not (Test-Path -LiteralPath $dest)) { throw '7-Zip termino sin generar el archivo de salida.' }
        Show-Bar 100 $watch.Elapsed.TotalSeconds $sourceBytes $label $tick $true
        Write-Host ("Hecho en {0}. Resultado: {1}" -f (Format-Time $watch.Elapsed.TotalSeconds), (Format-Bytes (Get-Size $dest))) -ForegroundColor Green
    } finally {
        try { if ($process.StartInfo -and -not $process.HasExited) { $process.Kill(); $process.WaitForExit() } } catch { }
        if ($outFile) { $outFile.Dispose() }
        if ($errFile) { $errFile.Dispose() }
        $process.Dispose()
        Remove-Item -LiteralPath $progressLog,$errorLog -Force -ErrorAction SilentlyContinue
    }
}

try {
    Write-Host '=====================================================' -ForegroundColor Cyan
    Write-Host '  COMPRESOR ZIP / 7Z - TAMANO OBJETIVO' -ForegroundColor Cyan
    Write-Host '=====================================================' -ForegroundColor Cyan
    $zip = Get-7Zip
    Write-Host "Motor de compresion: $zip" -ForegroundColor Green
    $inputPath = if ($args.Count -gt 0) { $args[0] } else { Read-Host 'Arrastra una carpeta, ZIP o 7Z aqui y pulsa ENTER' }
    if ([string]::IsNullOrWhiteSpace($inputPath)) { throw 'No se indico ninguna ruta.' }
    # Al arrastrar a una consola de PowerShell la ruta puede llegar como: & 'C:\ruta'
    $inputPath = ($inputPath.Trim() -replace "^&\s+", '').Trim().Trim('"').Trim("'")
    if (-not (Test-Path -LiteralPath $inputPath)) { throw ('No existe la ruta especificada: ' + $inputPath) }
    $inputPath = (Resolve-Path -LiteralPath $inputPath).ProviderPath
    $isFolder = Test-Path -LiteralPath $inputPath -PathType Container
    if (-not $isFolder -and [IO.Path]::GetExtension($inputPath).ToLowerInvariant() -notin @('.zip','.7z')) { throw 'Selecciona una carpeta o un archivo .zip o .7z.' }
    $size = Get-Size $inputPath
    if ($size -le 0) { throw 'El origen no contiene datos.' }
    Write-Host ('Tamano de origen: ' + (Format-Bytes $size))
    # La unidad se propone segun el tamano de origen, pero siempre se puede cambiar.
    $suggested = if ($size -ge 1GB) { 'GB' } elseif ($size -ge 1MB) { 'MB' } else { 'KB' }
    Write-Host ('Unidad sugerida: ' + $suggested) -ForegroundColor Cyan
    Write-Host '1 - KB (kilobytes)'
    Write-Host '2 - MB (megabytes)'
    Write-Host '3 - GB (gigabytes)'
    do {
        $choice = ([string](Read-Host ("Elige unidad [1=KB / 2=MB / 3=GB; ENTER={0}]" -f $suggested))).Trim().ToUpperInvariant()
        if ($choice -eq '') { $unit = $suggested }
        elseif ($choice -in @('1','KB')) { $unit = 'KB' }
        elseif ($choice -in @('2','MB')) { $unit = 'MB' }
        elseif ($choice -in @('3','GB')) { $unit = 'GB' }
        else { $unit = $null; Write-Host 'Seleccion invalida: escribe 1, 2 o 3.' -ForegroundColor Yellow }
    } until ($unit)
    Write-Host ''
    Write-Host 'FORMATO DE SALIDA' -ForegroundColor Cyan
    Write-Host '1 - ZIP (mayor compatibilidad)'
    Write-Host '2 - 7Z (LZMA2, generalmente comprime mas)'
    do {
        $fmtChoice = ([string](Read-Host 'Elige formato [1=ZIP / 2=7Z; ENTER=1]')).Trim().ToUpperInvariant()
        if ($fmtChoice -in @('', '1', 'ZIP')) { $format = 'zip' }
        elseif ($fmtChoice -in @('2', '7Z', '7-ZIP')) { $format = '7z' }
        else { $format = $null; Write-Host 'Seleccion invalida.' -ForegroundColor Yellow }
    } until ($format)
    $target = 0.0
    do {
        $textValue = ([string](Read-Host ("Cuanto quieres que pese el archivo final en {0}? (ejemplo: 250 o 0,5)" -f $unit))).Trim().Replace(',', '.')
        $validNumber = [double]::TryParse($textValue, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$target)
        if (-not $validNumber -or $target -le 0 -or [double]::IsNaN($target) -or [double]::IsInfinity($target)) {
            Write-Host 'Escribe un numero positivo valido.' -ForegroundColor Yellow
            $validNumber = $false
        }
    } until ($validNumber)
    $factor = if ($unit -eq 'GB') { 1GB } elseif ($unit -eq 'MB') { 1MB } else { 1KB }
    $targetBytes = $target * $factor
    if ([double]::IsInfinity($targetBytes) -or $targetBytes -lt 1) { throw 'El tamano objetivo esta fuera del rango valido.' }
    Write-Host ('Objetivo: {0} {1} ({2})' -f $target,$unit,(Format-Bytes $targetBytes)) -ForegroundColor Green
    if ($targetBytes -ge $size) {
        $sameFormat = (-not $isFolder) -and ([IO.Path]::GetExtension($inputPath).ToLowerInvariant() -eq ('.' + $format))
        if ($sameFormat) {
            # Atajo: el archivo ya cumple el objetivo y no cambia de formato; no hay nada que hacer.
            Write-Host 'El archivo ya pesa menos que el objetivo y tiene el mismo formato. No hace falta recomprimir.' -ForegroundColor Green
            return
        }
        Write-Host 'Aviso: el objetivo es igual o superior al tamano del origen.' -ForegroundColor Yellow
    }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('CompresorZIP7Z_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $parent = Split-Path -Parent $inputPath
    $stem = if ($isFolder) { Split-Path -Leaf $inputPath } else { [IO.Path]::GetFileNameWithoutExtension($inputPath) }
    $output = Join-Path $parent ($stem + '_comprimido.' + $format)
    if (Test-Path -LiteralPath $output) { $output = Join-Path $parent ($stem + '_comprimido_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.' + $format) }
    if ($isFolder) {
        $baseDir = Split-Path -Parent $inputPath
        $sourceItem = Split-Path -Leaf $inputPath
    } else {
        $baseDir = Join-Path $work 'contenido'
        New-Item -ItemType Directory -Path $baseDir -Force | Out-Null
        Write-Host 'Extrayendo el archivo original para recomprimir...' -ForegroundColor Yellow
        # -p con contrasena ficticia: sin esto, un archivo cifrado deja a 7-Zip esperando
        # una contrasena con la salida oculta y el programa parece colgado.
        & $zip x '-y' '-pCOMPRESOR_SIN_CLAVE' "-o$baseDir" $inputPath | Out-Null
        if (-not (Test-7ZipOk $LASTEXITCODE)) { throw 'No se pudo abrir el archivo comprimido de entrada (esta danado o protegido con contrasena).' }
        if ((Get-Size $baseDir) -le 0) { throw 'El archivo comprimido de entrada esta vacio.' }
        $sourceItem = '*'
    }
    # VELOCIDAD: los intentos van del mas rapido al mas lento. Si el rapido ya cumple el
    # objetivo se termina ahi. -mmt=on usa todos los nucleos del procesador.
    # Sin perdida de informacion en ningun caso.
    if ($format -eq 'zip') {
        $strategies = @(
            @{Label='ZIP Deflate rapido'; Options=@('-mx=5','-mm=Deflate','-mmt=on')},
            @{Label='ZIP Deflate maximo'; Options=@('-mx=9','-mm=Deflate','-mfb=258','-mpass=10','-mmt=on')},
            @{Label='ZIP Deflate64 maximo'; Options=@('-mx=9','-mm=Deflate64','-mfb=257','-mpass=10','-mmt=on')}
        )
    } else {
        $strategies = @(
            @{Label='7Z LZMA2 rapido (nivel 5)'; Options=@('-mx=5','-m0=LZMA2','-mmt=on')},
            @{Label='7Z LZMA2 nivel 7'; Options=@('-mx=7','-m0=LZMA2','-mmt=on')},
            @{Label='7Z LZMA2 maximo (nivel 9)'; Options=@('-mx=9','-m0=LZMA2','-mmt=on')}
        )
    }
    Write-Host ('Formato elegido: ' + $format.ToUpperInvariant()) -ForegroundColor Green
    $best = [double]::PositiveInfinity
    $bestCandidate = $null
    $readBytes = if ($isFolder) { $size } else { Get-Size $baseDir }
    # Si el intento rapido queda muy lejos del objetivo (>15%), los niveles intermedios
    # no van a alcanzarlo: se salta directo al maximo para no perder tiempo.
    $skipMargin = 1.15
    $i = 0
    while ($i -lt $strategies.Count) {
        $attempt = $strategies[$i]
        # Los intentos se escriben junto al archivo final (misma unidad): al terminar
        # basta con renombrar, sin copiar gigas desde la carpeta temporal.
        $candidate = Join-Path $parent ('.' + $stem + '_intento' + ($i+1) + '_' + [guid]::NewGuid().ToString('N').Substring(0,8) + '.tmp')
        $script:tempCandidates += $candidate
        Write-Host ("`nIntento {0}/{1}: {2}" -f ($i+1),$strategies.Count,$attempt.Label) -ForegroundColor Cyan
        Compress-WithProgress $zip $baseDir $sourceItem $candidate $attempt.Options $readBytes $attempt.Label $format
        $candidateSize = Get-Size $candidate
        if ($candidateSize -lt $best) {
            if ($bestCandidate) { Remove-Item -LiteralPath $bestCandidate -Force -ErrorAction SilentlyContinue }
            $best = $candidateSize; $bestCandidate = $candidate
        } else {
            Remove-Item -LiteralPath $candidate -Force -ErrorAction SilentlyContinue
        }
        if ($best -le $targetBytes) { Write-Host 'Tamano objetivo alcanzado.' -ForegroundColor Green; break }
        if ($i -eq 0 -and $strategies.Count -gt 2 -and $best -gt ($targetBytes * $skipMargin)) {
            Write-Host 'El objetivo esta lejos: se salta al nivel maximo directamente.' -ForegroundColor Yellow
            $i = $strategies.Count - 1
        } else { $i++ }
    }
    if (-not $isFolder -and $best -ge $size) {
        Write-Host ("`nNo se consiguio un archivo mas pequeno. Original: {0}; mejor intento: {1}." -f (Format-Bytes $size),(Format-Bytes $best)) -ForegroundColor Yellow
        Write-Host 'Se conserva el archivo original sin reemplazarlo.'
    } else {
        Move-Item -LiteralPath $bestCandidate -Destination $output
        Write-Host ("`nArchivo creado: " + $output) -ForegroundColor Green
        Write-Host ('Tamano final: ' + (Format-Bytes $best))
        Write-Host ('Objetivo solicitado: ' + (Format-Bytes $targetBytes))
        if ($best -gt $targetBytes) { Write-Host 'No se pudo alcanzar el tamano objetivo sin perder informacion.' -ForegroundColor Yellow }
    }
} catch {
    Write-Host ('ERROR: ' + $_.Exception.Message) -ForegroundColor Red
} finally {
    foreach ($tmp in $script:tempCandidates) {
        if ($tmp -and (Test-Path -LiteralPath $tmp)) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
    if ($work -and (Test-Path -LiteralPath $work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
