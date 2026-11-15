# Gera as falas de Joao Batista no VoiceStudio (Windows / PowerShell)
$ErrorActionPreference = "Stop"
$Base   = "http://localhost:3900"
$Vozes  = @("Randel", "Paulo Becker", "Victor Power")
$Saida  = Join-Path $PSScriptRoot "joao_batista_audios"
New-Item -ItemType Directory -Force -Path $Saida | Out-Null

$Geral = "João Batista, profeta no deserto, falando ao ar livre para uma multidão. Voz masculina com autoridade espiritual, urgencia e conviccao, projetada mas natural, sem gritar e sem exagero teatral. Português do Brasil."

$Falas = @(
  @{ n="1"; texto="Preparai o caminho do Senhor!"; velocidade=0.92;
     direcao="Firm, powerful proclamation with prophetic authority. Project the voice to reach the whole crowd. Steady, open, resonant." },
  @{ n="2"; texto="Endireitai as suas estradas!"; velocidade=0.95;
     direcao="Intensify the firmness of the command. Convey urgency and rising energy, but controlled, never an uncontrolled shout." },
  @{ n="3"; texto="Produzi, pois..."; velocidade=0.88;
     direcao="Change of intention: leave the proclamation and enter a serious warning. Lower, weightier, deliberate. Let the phrase hang, suspended." },
  @{ n="4"; texto="...frutos dignos de verdadeira conversão!"; velocidade=0.9;
     direcao="Conclude with incisiveness and conviction. Give weight to the demand for authentic conversion. Firm, grounded, no theatrical exaggeration." },
  @{ n="completo"; texto="Preparai o caminho do Senhor! Endireitai as suas estradas! ... Produzi, pois... frutos dignos de verdadeira conversão!"; velocidade=0.92;
     direcao="Prophetic outdoor speech to a crowd. Line 1: firm, powerful proclamation. Line 2: more urgent, firmer command, no shouting. Brief deliberate pause, then line 3 shifts to a serious, lower warning. Line 4: incisive, convinced conclusion. Vary intensity with meaning; do not keep the same tone throughout." }
)

try { Invoke-RestMethod "$Base/health" -TimeoutSec 10 | Out-Null }
catch { Write-Host "VoiceStudio nao respondeu em $Base. Abra o aplicativo e espere carregar." -ForegroundColor Red; exit 1 }

$lista = (Invoke-RestMethod "$Base/v1/audio/voices").voices | Where-Object { $_.type -eq "profile" }
Write-Host "Vozes salvas encontradas: $(( $lista | ForEach-Object { $_.name }) -join ', ')"

function Normaliza($s) { ($s -replace '\s','').ToLowerInvariant() }

foreach ($voz in $Vozes) {
  $perfil = $lista | Where-Object { (Normaliza $_.name) -eq (Normaliza $voz) } | Select-Object -First 1
  if (-not $perfil) { $perfil = $lista | Where-Object { (Normaliza $_.name) -like "*$(Normaliza $voz)*" } | Select-Object -First 1 }
  if (-not $perfil) { Write-Host "Voz '$voz' nao encontrada no VoiceStudio - pulando." -ForegroundColor Yellow; continue }

  $pasta = Join-Path $Saida ($voz -replace '\s','_')
  New-Item -ItemType Directory -Force -Path $pasta | Out-Null

  foreach ($f in $Falas) {
    $corpo = @{
      model = "tts-1"; voice = $perfil.voice_id; input = $f.texto; language = "pt"
      instruct = "$Geral $($f.direcao)"; speed = $f.velocidade; response_format = "wav"
    } | ConvertTo-Json -Compress
    $arquivo = Join-Path $pasta "fala_$($f.n).wav"
    Write-Host "Gerando [$voz] fala $($f.n)..." -NoNewline
    try {
      Invoke-WebRequest "$Base/v1/audio/speech" -Method Post -ContentType "application/json; charset=utf-8" `
        -Body ([System.Text.Encoding]::UTF8.GetBytes($corpo)) -OutFile $arquivo -TimeoutSec 600 -UseBasicParsing
      $bytes = [System.IO.File]::ReadAllBytes($arquivo)
      $cab = [System.Text.Encoding]::ASCII.GetString($bytes, 0, 4)
      if ($cab -ne "RIFF") { Write-Host " ERRO: resposta nao e audio -> $(Get-Content $arquivo -Raw)" -ForegroundColor Red; Remove-Item $arquivo }
      else {
        $taxa = [BitConverter]::ToInt32($bytes, 28)   # bytes por segundo (cabecalho WAV)
        $dur  = if ($taxa -gt 0) { [math]::Round(($bytes.Length - 44) / $taxa, 1) } else { 0 }
        Write-Host " ok ($([math]::Round($bytes.Length/1KB)) KB, ~$dur s)" -ForegroundColor Green
      }
    } catch {
      $msg = $_.ErrorDetails.Message; if (-not $msg) { $msg = $_.Exception.Message }
      Write-Host " ERRO: $msg" -ForegroundColor Red
    }
  }
}
Write-Host "`nPronto. Arquivos em: $Saida"
