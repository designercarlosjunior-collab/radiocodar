# Radiocodar no Windows 10 ou 11 (64 bits). Tudo fica na pasta Radiocodar do usuario.
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
& {
  $base = if ($env:RADIOCODAR_BASE) { $env:RADIOCODAR_BASE } else { 'https://raw.githubusercontent.com/designercarlosjunior-collab/radiocodar/main' }
  $sha = '5ff1546f756beeccac81913231c5494e0a61702f99a8e188065027837bde32d2'; $v = '22.24.0'; $casa = Join-Path $env:USERPROFILE 'Radiocodar'; $prog = Join-Path $casa 'programas'; $dados = Join-Path $casa 'dados'
  $tmp = Join-Path $env:TEMP ('radiocodar-' + [guid]::NewGuid()); New-Item -ItemType Directory -Force $tmp, $prog, $dados | Out-Null
  function Baixa($url, $dest, $soma) {
    Invoke-WebRequest -UseBasicParsing $url -OutFile $dest
    if ((Get-FileHash $dest -Algorithm SHA256).Hash.ToLower() -ne $soma) { Remove-Item $dest; throw "O arquivo $url veio diferente do esperado. Nada foi instalado; tente de novo." }
  }
  function Abre-Gz($de, $para) {
    $i = [IO.File]::OpenRead($de); $o = [IO.File]::Create($para); $g = New-Object IO.Compression.GZipStream($i, [IO.Compression.CompressionMode]::Decompress)
    try { $g.CopyTo($o) } finally { $g.Dispose(); $o.Dispose(); $i.Dispose() }
  }
  $ligada = $false; try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 2 'http://127.0.0.1:4800/api/publico' | Out-Null; $ligada = $true } catch {}
  if ($ligada) { throw 'A radio ja esta ligada neste computador. Feche a janela dela e rode o comando de novo para atualizar.' }
  Write-Host "`n[1/3] Programas (uns 100 MB, tudo dentro de $casa)"
  $node = Join-Path $prog 'node.exe'
  if (-not (Test-Path $node)) {
    Baixa "https://nodejs.org/dist/v$v/node-v$v-win-x64.zip" "$tmp\node.zip" '4263b6f719b291ceec663d4416100e745429f3981e76eb97d362409e635e3366'
    Expand-Archive "$tmp\node.zip" $tmp; Copy-Item "$tmp\node-v$v-win-x64\node.exe" $node
  }
  $ff = 'https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1'
  foreach ($p in @(@('ffmpeg', '8883a3dffbd0a16cf4ef95206ea05283f78908dbfb118f73c83f4951dcc06d77'), @('ffprobe', 'f309e6223ad89d2fe54bccd420a7709b66fd27540674e92309578ed491a43c8d'))) {
    $exe = Join-Path $prog ($p[0] + '.exe')
    if (-not (Test-Path $exe)) { Baixa "$ff/$($p[0])-win32-x64.gz" "$tmp\$($p[0]).gz" $p[1]; Abre-Gz "$tmp\$($p[0]).gz" $exe }
  }
  Write-Host "`n[2/3] Arquivos da radio"
  Baixa "$base/radiocodar.tar.gz" "$tmp\r.tgz" $sha
  $app = Join-Path $casa 'app'; $novo = Join-Path $casa 'app.novo'
  if (Test-Path $novo) { Remove-Item -Recurse -Force $novo }; New-Item -ItemType Directory $novo | Out-Null
  & "$env:SystemRoot\System32\tar.exe" -xzf "$tmp\r.tgz" -C $novo; if ($LASTEXITCODE -ne 0) { throw 'Nao consegui abrir o pacote da radio.' }
  if (Test-Path $app) { Remove-Item -Recurse -Force $app }; Move-Item $novo $app
  $senha = ''
  if ($env:RADIOCODAR_NOVA_SENHA -or -not (Test-Path (Join-Path $dados 'radio.json'))) {
    $letras = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'; $b = New-Object byte[] 14; $r = [Security.Cryptography.RandomNumberGenerator]::Create(); $r.GetBytes($b)
    $senha = -join ($b | ForEach-Object { $letras[$_ % $letras.Length] }); $env:RADIO_DATA = $dados
    $senha | & $node (Join-Path $app 'server.js') definir-senha | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Nao consegui guardar a senha.' }
  }
  Write-Host "`n[3/3] Botao de ligar"
  $bat = Join-Path $casa 'Ligar Radiocodar.bat'
  @'
@echo off
title Radiocodar
cd /d "%~dp0"
set "PATH=%~dp0programas;%PATH%"
set "RADIO_DATA=%~dp0dados"
set HOST=0.0.0.0
set PORT=4800
echo Painel: http://localhost:4800/painel
echo Deixe esta janela aberta. Fechar desliga a radio.
start "" /b cmd /c "timeout /t 4 /nobreak >nul & start http://localhost:4800/painel/"
node app\server.js
pause
'@ | Set-Content -Encoding Ascii $bat
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path ([Environment]::GetFolderPath('Desktop')) 'Ligar Radiocodar.lnk')); $s.TargetPath = $bat; $s.WorkingDirectory = $casa; $s.Save()
  Remove-Item -Recurse -Force $tmp
  Write-Host "`nRadiocodar pronto`nPainel:           http://localhost:4800/painel"
  if ($senha) { Write-Host "Senha do painel:  $senha   (anote agora e troque em Ajustes)" }
  Write-Host 'Para ligar: abra "Ligar Radiocodar" na Area de Trabalho.'
}
