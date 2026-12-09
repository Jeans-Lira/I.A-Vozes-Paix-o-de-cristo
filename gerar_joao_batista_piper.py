"""Gera a fala de João Batista com a voz aberta Piper pt_BR "faber" (sem VoiceStudio).

O Piper não aceita instruções de emoção. A direção de interpretação é simulada
gerando cada trecho separado com ritmo, variação, tom e volume próprios e
juntando tudo com pausas deliberadas.

Uso: python gerar_joao_batista_piper.py <pasta_do_modelo> <pasta_de_saida> [profeta]

Com "profeta", aplica o arquétipo do profeta do deserto: voz mais grave e pesada,
cadência mais lenta, timbre mais áspero e encorpado, pausas mais longas.
Requer: pip install piper-tts, ffmpeg com rubberband e loudnorm.
"""
import subprocess
import sys
import wave
from pathlib import Path

from piper import PiperVoice, SynthesisConfig

MODELO = Path(sys.argv[1]) / "pt_BR-faber-medium.onnx"
SAIDA = Path(sys.argv[2])
SAIDA.mkdir(parents=True, exist_ok=True)

# length_scale > 1 = mais lento; noise_scale = variação expressiva;
# semitons = tom; lufs = volume percebido; pausa = silêncio depois do trecho (s)
FALAS = [
    dict(n="1", texto="Preparai o caminho do Senhor!",
         length_scale=1.10, noise_scale=0.75, noise_w=0.9, semitons=-1.0, lufs=-15.0, pausa=0.55),
    dict(n="2", texto="Endireitai as suas estradas!",
         length_scale=1.00, noise_scale=0.80, noise_w=0.9, semitons=+0.8, lufs=-13.5, pausa=0.95),
    dict(n="3", texto="Produzi, pois...",
         length_scale=1.30, noise_scale=0.45, noise_w=0.6, semitons=-2.5, lufs=-18.5, pausa=0.70),
    dict(n="4", texto="frutos dignos de verdadeira conversão!",
         length_scale=1.15, noise_scale=0.55, noise_w=0.7, semitons=-0.8, lufs=-14.5, pausa=0.0),
]

PROFETA = len(sys.argv) > 3 and sys.argv[3] == "profeta"
TIMBRE = ""
if PROFETA:
    for f in FALAS:
        f["semitons"] -= 2.5          # registro mais grave, de peito
        f["length_scale"] += 0.08     # fala mais pesada, sem pressa
        f["pausa"] *= 1.25            # silêncios mais carregados
    FALAS[2]["semitons"] -= 0.5       # "Produzi, pois..." ainda mais sombrio
    FALAS[2]["length_scale"] += 0.07
    # corpo grave, presença para projetar ao ar livre, leve aspereza de voz gasta pelo deserto
    TIMBRE = ("highpass=f=70,equalizer=f=140:t=q:w=1:g=3.5,equalizer=f=420:t=q:w=1.2:g=-2,"
              "equalizer=f=2600:t=q:w=1:g=2.5,lowpass=f=9000,"
              "asoftclip=type=tanh:param=1.2,")

voz = PiperVoice.load(str(MODELO))
taxa = voz.config.sample_rate


def loudness(arq, filtro):
    r = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(arq), "-af",
                        f"{filtro},ebur128", "-f", "null", "-"], capture_output=True, text=True)
    linhas = [l for l in r.stderr.splitlines() if l.strip().startswith("I:")]
    return float(linhas[-1].split()[1])


def gerar(f):
    bruto = SAIDA / f"_bruto_{f['n']}.wav"
    cfg = SynthesisConfig(length_scale=f["length_scale"], noise_scale=f["noise_scale"],
                          noise_w_scale=f["noise_w"])
    with wave.open(str(bruto), "wb") as w:
        voz.synthesize_wav(f["texto"], w, syn_config=cfg)
    fator = 2 ** (f["semitons"] / 12)
    tom = f"rubberband=pitch={fator:.4f}:formant=preserved,aresample={taxa}"
    # loudnorm não é confiável em trechos de 2 s: mede a loudness e aplica ganho fixo
    ganho = f["lufs"] - loudness(bruto, tom + ("," + TIMBRE.rstrip(",") if TIMBRE else ""))
    final = SAIDA / f"fala_{f['n']}.wav"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(bruto), "-af",
                    f"{tom},{TIMBRE}volume={ganho:.2f}dB,alimiter=limit=0.94",
                    "-ac", "1", "-c:a", "pcm_s16le", str(final)], check=True)
    bruto.unlink()
    return final


arquivos = [gerar(f) for f in FALAS]

# Junta os trechos com as pausas e um leve ambiente de ar livre (eco curto e discreto).
entradas, partes = [], []
for i, (arq, f) in enumerate(zip(arquivos, FALAS)):
    entradas += ["-i", str(arq)]
    partes.append(f"[{i}]apad=pad_dur={f['pausa']}[p{i}]")
concat = "".join(f"[p{i}]" for i in range(len(FALAS)))
filtro = (";".join(partes) + f";{concat}concat=n={len(FALAS)}:v=0:a=1,"
          + ("aecho=0.8:0.85:70|140|260:0.14|0.08|0.04," if PROFETA else "aecho=0.8:0.85:60|120:0.12|0.06,") + "alimiter=limit=0.94[out]")
subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *entradas, "-filter_complex", filtro,
                "-map", "[out]", "-ac", "1", "-c:a", "pcm_s16le",
                str(SAIDA / "fala_completo.wav")], check=True)
print("ok:", SAIDA)
