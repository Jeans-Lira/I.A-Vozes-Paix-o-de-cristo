# Gera as falas de Joao Batista no VoiceStudio (Windows / PowerShell 5.1 ou 7)
# Uso:  powershell -ExecutionPolicy Bypass -File .\gerar_joao_batista.ps1
# Opcional: -Base http://localhost:3900  -Vozes "Randel","Paulo Becker"
#           -Desenhadas   gera com 3 vozes MASCULINAS desenhadas pelo motor (sem perfil salvo),
#                         falando portugues nativo - util quando as vozes salvas nao existem
#                         ou quando um perfil clonado sai com sotaque / genero errado.
#
# Contrato conferido no codigo-fonte do VoiceStudio (backend/api/routers/openai_compat.py):
#   GET  /v1/audio/voices  -> { voices: [ { voice_id, id, name, type: "profile"|"openai_alias" } ], engines: [...] }
#   GET  /engines/tts      -> { active: "<motor>", backends: [ { id, instruct_vocabulary, expression_caps } ] }
#   POST /v1/audio/speech  -> model, voice, input, language, speed, response_format, instructions, instruct
# Atencao: nos motores OmniVoice ("instruct_vocabulary" = "tags") o campo `instruct` so aceita
# etiquetas de desenho de voz (male, low pitch...). Texto livre ali devolve erro 400. Por isso a
# direcao de interpretacao vai em `instructions`, que o servidor repassa aos motores de texto livre
# e descarta nos de etiquetas - e o script avisa quando ela nao foi aplicada.
param(
  [string]$Base = "http://localhost:3900",
  [string[]]$Vozes = @("Randel", "Paulo Becker", "Victor Power"),
  [switch]$Desenhadas
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Net.Http

$Raiz  = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$Saida = Join-Path $Raiz "joao_batista_audios"
New-Item -ItemType Directory -Force -Path $Saida | Out-Null

$Geral = "João Batista, profeta no deserto, falando ao ar livre para uma multidão. Voz masculina com autoridade espiritual, urgência e convicção, projetada mas natural, sem gritar e sem exagero teatral. Português do Brasil."

$Falas = @(
  @{ n="1"; texto="Preparai o caminho do Senhor!"; velocidade=0.92;
     direcao="Firm, powerful proclamation with prophetic authority. Project the voice to reach the whole crowd. Steady, open, resonant." },
  @{ n="2"; texto="Endireitai as suas estradas!"; velocidade=0.97;
     direcao="Intensify the firmness of the command. Convey urgency and rising energy, but controlled, never an uncontrolled shout." },
  @{ n="3"; texto="Produzi, pois..."; velocidade=0.86;
     direcao="Change of intention: leave the proclamation and enter a serious warning. Lower, weightier, deliberate. Let the phrase hang, suspended." },
  @{ n="4"; texto="...frutos dignos de verdadeira conversão!"; velocidade=0.9;
     direcao="Conclude with incisiveness and conviction. Give weight to the demand for authentic conversion. Firm, grounded, no theatrical exaggeration." },
  @{ n="completo"; texto="Preparai o caminho do Senhor! Endireitai as suas estradas! ... Produzi, pois... frutos dignos de verdadeira conversão!"; velocidade=0.92;
     direcao="Prophetic outdoor speech to a crowd. Line 1: firm, powerful proclamation. Line 2: more urgent, firmer command, no shouting. Brief deliberate pause, then line 3 shifts to a serious, lower warning. Line 4: incisive, convinced conclusion. Vary intensity with meaning; do not keep the same tone throughout." }
)
# Vozes desenhadas (so motores de etiquetas, como o OmniVoice). As etiquetas definem genero,
# idade e altura da voz; a semente fixa faz as 5 falas sairem com o MESMO timbre.
$VozesDesenhadas = @(
  @{ nome = "Profeta_grave";       etiquetas = "male, middle-aged, low pitch";      semente = 1101 },
  @{ nome = "Profeta_muito_grave"; etiquetas = "male, middle-aged, very low pitch"; semente = 2202 },
  @{ nome = "Profeta_anciao";      etiquetas = "male, elderly, low pitch";          semente = 3303 }
)
# Silencio (segundos) colocado ANTES de cada fala na versao montada (fala_completo_montado.wav).
# A pausa maior antes da fala 3 e a "pausa breve e deliberada" da mudanca de intencao.
$PausaAntes = @{ "1" = 0.0; "2" = 0.35; "3" = 0.7; "4" = 0.3 }

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [TimeSpan]::FromMinutes(25)
$Utf8 = New-Object System.Text.UTF8Encoding($false)

function ObterJson($caminho) {
  $r = $Http.GetAsync("$Base$caminho").GetAwaiter().GetResult()
  $txt = $Utf8.GetString($r.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult())
  if (-not $r.IsSuccessStatusCode) { throw "GET $caminho -> HTTP $([int]$r.StatusCode): $txt" }
  return ($txt | ConvertFrom-Json)
}

function Normaliza($s) { (("$s") -replace '\s','').ToLowerInvariant() }

# Le o cabecalho WAV de verdade (procura os blocos "fmt " e "data"; nao assume 44 bytes).
function LerWav([byte[]]$b) {
  if ($b.Length -lt 44) { return $null }
  if ([System.Text.Encoding]::ASCII.GetString($b, 0, 4) -ne "RIFF") { return $null }
  if ([System.Text.Encoding]::ASCII.GetString($b, 8, 4) -ne "WAVE") { return $null }
  $pos = 12; $fmt = $null
  while ($pos + 8 -le $b.Length) {
    $id  = [System.Text.Encoding]::ASCII.GetString($b, $pos, 4)
    $tam = [BitConverter]::ToUInt32($b, $pos + 4)
    $ini = $pos + 8
    if ($id -eq "fmt ") {
      $fmt = @{ formato = [BitConverter]::ToUInt16($b, $ini); canais = [BitConverter]::ToUInt16($b, $ini + 2)
                taxa = [BitConverter]::ToInt32($b, $ini + 4); bytesSeg = [BitConverter]::ToInt32($b, $ini + 8)
                bloco = [BitConverter]::ToUInt16($b, $ini + 12); bits = [BitConverter]::ToUInt16($b, $ini + 14) }
    } elseif ($id -eq "data") {
      if (-not $fmt -or $fmt.bytesSeg -le 0) { return $null }
      $resto = $b.Length - $ini
      # servidores que transmitem em fluxo gravam tamanho 0 ou 0xFFFFFFFF no bloco data
      if ($tam -eq 0 -or $tam -gt $resto) { $tam = $resto }
      $fmt.inicio = $ini; $fmt.tamanho = [int]$tam
      $fmt.duracao = [math]::Round($tam / $fmt.bytesSeg, 2)
      return $fmt
    }
    $pos = $ini + $tam + ($tam % 2)
  }
  return $null
}

function EscreverWav($caminho, $fmt, [byte[]]$dados) {
  $ms = New-Object System.IO.MemoryStream
  $w  = New-Object System.IO.BinaryWriter($ms)
  $w.Write([System.Text.Encoding]::ASCII.GetBytes("RIFF")); $w.Write([uint32](36 + $dados.Length))
  $w.Write([System.Text.Encoding]::ASCII.GetBytes("WAVEfmt ")); $w.Write([uint32]16)
  $w.Write([uint16]$fmt.formato); $w.Write([uint16]$fmt.canais); $w.Write([int32]$fmt.taxa)
  $w.Write([int32]$fmt.bytesSeg); $w.Write([uint16]$fmt.bloco); $w.Write([uint16]$fmt.bits)
  $w.Write([System.Text.Encoding]::ASCII.GetBytes("data")); $w.Write([uint32]$dados.Length); $w.Write($dados)
  $w.Flush(); [System.IO.File]::WriteAllBytes($caminho, $ms.ToArray()); $w.Dispose()
}

# Envia um pedido de fala. Devolve @{ ok; bytes; erro; status }.
function PedirFala($corpo) {
  $json = $corpo | ConvertTo-Json -Compress
  for ($tentativa = 1; $tentativa -le 3; $tentativa++) {
    $conteudo = New-Object System.Net.Http.ByteArrayContent(, $Utf8.GetBytes($json))
    $conteudo.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse("application/json; charset=utf-8")
    try { $r = $Http.PostAsync("$Base/v1/audio/speech", $conteudo).GetAwaiter().GetResult() }
    catch { return @{ ok = $false; status = 0; erro = "sem resposta do VoiceStudio: $($_.Exception.Message)" } }
    $bytes = $r.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
    $status = [int]$r.StatusCode
    if ($r.IsSuccessStatusCode) { return @{ ok = $true; status = $status; bytes = $bytes } }
    $texto = $Utf8.GetString($bytes)
    if ($status -eq 503 -and $tentativa -lt 3) {   # motor ocupado/carregando: o servidor pede nova tentativa
      $espera = 30
      if ($r.Headers.RetryAfter -and $r.Headers.RetryAfter.Delta) { $espera = [int]$r.Headers.RetryAfter.Delta.TotalSeconds }
      Write-Host " (ocupado, nova tentativa em $espera s)" -NoNewline
      Start-Sleep -Seconds ([math]::Max(1, $espera)); continue
    }
    return @{ ok = $false; status = $status; erro = "HTTP ${status}: $texto" }
  }
}

# ---------------------------------------------------------------- 1. servidor
try { [void]$Http.GetAsync("$Base/health").GetAwaiter().GetResult().EnsureSuccessStatusCode() }
catch { Write-Host "VoiceStudio nao respondeu em $Base. Abra o aplicativo e espere carregar." -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- 2. esquema real
$camposFala = @()
try {
  $api = ObterJson "/openapi.json"
  $camposFala = @($api.components.schemas.SpeechRequest.properties.PSObject.Properties.Name)
} catch { Write-Host "Aviso: nao consegui ler /openapi.json ($($_.Exception.Message))." -ForegroundColor Yellow }

$resVozes = ObterJson "/v1/audio/voices"
$lista = @($resVozes.voices | Where-Object { $_.type -eq "profile" })
Write-Host "Vozes salvas encontradas: $(($lista | ForEach-Object { $_.name }) -join ', ')"

$motorAtivo = $null; $vocabulario = $null; $emocao = $null
try {
  $tts = ObterJson "/engines/tts"
  $motorAtivo = $tts.active
  $info = $tts.backends | Where-Object { $_.id -eq $motorAtivo } | Select-Object -First 1
  if ($info) { $vocabulario = $info.instruct_vocabulary; $emocao = $info.expression_caps.emotion }
} catch { Write-Host "Aviso: nao consegui ler /engines/tts ($($_.Exception.Message))." -ForegroundColor Yellow }

# Em qual campo a direcao de interpretacao pode ir sem causar erro?
$campoDirecao = $null
if ($camposFala -contains "instructions") { $campoDirecao = "instructions" }
elseif ($camposFala -contains "instruct" -and $vocabulario -eq "freeform") { $campoDirecao = "instruct" }
elseif ($camposFala.Count -eq 0 -and $vocabulario -ne "tags") { $campoDirecao = "instructions" }

$direcaoAplicada = if (-not $campoDirecao) { "NAO (esta versao nao tem campo seguro para a direcao)" }
  elseif ($vocabulario -eq "freeform") { "SIM, enviada ao motor em '$campoDirecao' (texto livre)" }
  elseif ($vocabulario -eq "tags") { "NAO - o motor '$motorAtivo' so aceita etiquetas de desenho de voz; o servidor descarta o texto de interpretacao" }
  else { "DESCONHECIDO - enviada em '$campoDirecao', mas nao deu para confirmar o motor ativo" }

Write-Host "Motor TTS ativo: $motorAtivo | instruct_vocabulary: $vocabulario | emocao: $emocao"
Write-Host "Direcao de interpretacao aplicada pelo motor: $direcaoAplicada"
$temLingua = ($camposFala.Count -eq 0) -or ($camposFala -contains "language")
$temVeloc  = ($camposFala.Count -eq 0) -or ($camposFala -contains "speed")

# ---------------------------------------------------------------- 3. geracao
$Relatorio = New-Object System.Collections.ArrayList
$Alvos = New-Object System.Collections.ArrayList
if ($Desenhadas) {
  if ($vocabulario -ne "tags") {
    Write-Host "As vozes desenhadas por etiquetas so funcionam em motores OmniVoice; o motor ativo e '$motorAtivo'." -ForegroundColor Red; exit 1
  }
  foreach ($d in $VozesDesenhadas) { [void]$Alvos.Add(@{ nome = $d.nome; idVoz = "alloy"; etiquetas = $d.etiquetas; semente = $d.semente }) }
  $resumoDes = ($VozesDesenhadas | ForEach-Object { $_.nome + " [" + $_.etiquetas + "]" }) -join "; "
  Write-Host "Modo vozes desenhadas: $resumoDes"
}
else { foreach ($v in $Vozes) { [void]$Alvos.Add(@{ nome = $v }) } }

foreach ($alvo in $Alvos) {
  $voz = $alvo.nome
  if ($alvo.etiquetas) { $perfil = @{ voice_id = $alvo.idVoz } }
  else {
  $perfil = $lista | Where-Object { (Normaliza $_.name) -eq (Normaliza $voz) } | Select-Object -First 1
  if (-not $perfil) { $perfil = $lista | Where-Object { (Normaliza $_.name) -like "*$(Normaliza $voz)*" } | Select-Object -First 1 }
  if (-not $perfil) {
    Write-Host "Voz '$voz' nao encontrada no VoiceStudio - pulando." -ForegroundColor Yellow
    [void]$Relatorio.Add([pscustomobject]@{ Voz = $voz; Fala = "(todas)"; Resultado = "PULADA: voz nao encontrada"; Duracao_s = ""; Arquivo = "" })
    continue
  }
  }
  $idVoz = if ($perfil.voice_id) { $perfil.voice_id } else { $perfil.id }
  $pasta = Join-Path $Saida ($voz -replace '\s','_')
  New-Item -ItemType Directory -Force -Path $pasta | Out-Null
  $trechos = @{}

  foreach ($f in $Falas) {
    $corpo = @{ model = "tts-1"; voice = $idVoz; input = $f.texto; response_format = "wav" }
    if ($temLingua) { $corpo.language = "pt" }
    if ($temVeloc)  { $corpo.speed = $f.velocidade }
    if ($alvo.etiquetas) { $corpo.instruct = $alvo.etiquetas; $corpo.seed = $alvo.semente }
    elseif ($campoDirecao) { $corpo[$campoDirecao] = "$Geral $($f.direcao)" }

    $arquivo = Join-Path $pasta "fala_$($f.n).wav"
    Write-Host "Gerando [$voz] fala $($f.n)..." -NoNewline
    $r = PedirFala $corpo
    # Se o servidor recusar justamente o campo de direcao, repete sem ele (e registra isso).
    $semDirecao = $false
    if (-not $r.ok -and $campoDirecao -and -not $alvo.etiquetas -and $r.status -in 400, 422 -and $r.erro -match "instruct") {
      $corpo.Remove($campoDirecao); $semDirecao = $true
      Write-Host " (direcao recusada, repetindo sem ela)" -NoNewline
      $r = PedirFala $corpo
    }
    $resultado = ""; $dur = ""; $caminhoOk = ""
    if (-not $r.ok) { $resultado = "ERRO: $($r.erro)" }
    else {
      $wav = LerWav $r.bytes
      if (-not $wav) { $resultado = "ERRO: resposta nao e WAV valido ($($r.bytes.Length) bytes)" }
      elseif ($wav.duracao -lt 0.4) { $resultado = "ERRO: audio curto demais ($($wav.duracao) s)" }
      else {
        [System.IO.File]::WriteAllBytes($arquivo, $r.bytes)
        $dur = $wav.duracao; $caminhoOk = $arquivo
        $resultado = if ($semDirecao) { "ok (SEM direcao: recusada pelo servidor)" } else { "ok" }
        if ($f.n -ne "completo") { $trechos[$f.n] = @{ fmt = $wav; bytes = $r.bytes } }
      }
    }
    if ($caminhoOk) { Write-Host " $resultado ($dur s, $($wav.taxa) Hz)" -ForegroundColor Green }
    else { Write-Host " $resultado" -ForegroundColor Red; if (Test-Path $arquivo) { Remove-Item $arquivo } }
    [void]$Relatorio.Add([pscustomobject]@{ Voz = $voz; Fala = $f.n; Resultado = $resultado; Duracao_s = $dur; Arquivo = $caminhoOk })
  }

  # Versao montada: junta as falas 1-4 (cada uma gerada com seus proprios parametros) com as pausas.
  $montado = Join-Path $pasta "fala_completo_montado.wav"
  $ordem = "1", "2", "3", "4"
  if (@($ordem | Where-Object { -not $trechos.ContainsKey($_) }).Count -gt 0) {
    [void]$Relatorio.Add([pscustomobject]@{ Voz = $voz; Fala = "completo_montado"; Resultado = "PULADA: falta alguma das falas 1-4"; Duracao_s = ""; Arquivo = "" })
  } else {
    $ref = $trechos["1"].fmt
    $iguais = @($ordem | Where-Object { $t = $trechos[$_].fmt; $t.taxa -ne $ref.taxa -or $t.canais -ne $ref.canais -or $t.bits -ne $ref.bits -or $t.formato -ne $ref.formato }).Count -eq 0
    if (-not $iguais) {
      [void]$Relatorio.Add([pscustomobject]@{ Voz = $voz; Fala = "completo_montado"; Resultado = "PULADA: as falas sairam em formatos de audio diferentes"; Duracao_s = ""; Arquivo = "" })
    } else {
      $ms = New-Object System.IO.MemoryStream
      foreach ($n in $ordem) {
        $nSil = [int]([math]::Round($PausaAntes[$n] * $ref.taxa)) * $ref.bloco
        if ($nSil -gt 0) { $sil = New-Object byte[] $nSil; $ms.Write($sil, 0, $nSil) }
        $t = $trechos[$n]; $ms.Write($t.bytes, $t.fmt.inicio, $t.fmt.tamanho)
      }
      $dados = $ms.ToArray(); EscreverWav $montado $ref $dados
      $durM = [math]::Round($dados.Length / $ref.bytesSeg, 2)
      Write-Host "Montado [$voz] falas 1-4 com pausas -> $durM s" -ForegroundColor Green
      [void]$Relatorio.Add([pscustomobject]@{ Voz = $voz; Fala = "completo_montado"; Resultado = "ok (falas 1-4 unidas com pausas)"; Duracao_s = $durM; Arquivo = $montado })
    }
  }
}

# ---------------------------------------------------------------- 4. relatorio
$linhas = @(
  "Relatorio - falas de Joao Batista - $(Get-Date -Format 'yyyy-MM-dd HH:mm')",
  "Servidor: $Base",
  "Motor TTS ativo: $motorAtivo (instruct_vocabulary: $vocabulario; emocao: $emocao)",
  "Campos aceitos em /v1/audio/speech: $($camposFala -join ', ')",
  "Direcao de interpretacao aplicada pelo motor: $direcaoAplicada",
  "Vozes salvas no VoiceStudio: $(($lista | ForEach-Object { $_.name }) -join ', ')",
  ""
) + ($Relatorio | Format-Table -AutoSize -Wrap | Out-String -Width 250)
$arqRel = Join-Path $Saida "relatorio.txt"
[System.IO.File]::WriteAllLines($arqRel, [string[]]$linhas, (New-Object System.Text.UTF8Encoding($true)))

Write-Host ""
$Relatorio | Format-Table Voz, Fala, Resultado, Duracao_s -AutoSize -Wrap | Out-String -Width 200 | Write-Host
$falhas = @($Relatorio | Where-Object { $_.Resultado -notlike "ok*" }).Count
Write-Host "Arquivos em: $Saida"
Write-Host "Relatorio:   $arqRel"
if ($falhas -gt 0) { Write-Host "$falhas item(ns) com erro ou pulado(s) - veja o relatorio." -ForegroundColor Yellow; exit 2 }
