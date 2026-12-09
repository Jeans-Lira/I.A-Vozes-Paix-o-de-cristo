"""João Batista com entonação de profeta, a partir da voz aberta Piper pt_BR "faber".

O Piper fala com melodia quase reta ("monocromática"). Este script gera cada trecho
no Piper e depois redesenha a melodia com o vocoder WORLD:
  * troca a melodia reta do Piper por uma melodia desenhada de declamação;
  * coloca picos de tom e de volume nas sílabas tônicas das palavras-chave;
  * faz a queda final das ordens e deixa "Produzi, pois..." suspenso;
  * alonga as vogais tônicas e dá mais brilho nos picos (voz projetada à multidão);
  * dá um tremor leve nos picos, como voz carregada de convicção;
  * desce o registro para uma voz grave, de peito, preservando os formantes.

Uso: python gerar_joao_batista_profeta.py <pasta_do_modelo> <pasta_de_saida>
Requer: pip install piper-tts pyworld numpy; ffmpeg.
"""
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np
import pyworld as pw
from piper import PiperVoice, SynthesisConfig

MODELO = Path(sys.argv[1]) / "pt_BR-faber-medium.onnx"
SAIDA = Path(sys.argv[2])
SAIDA.mkdir(parents=True, exist_ok=True)

# enfase: (trecho do texto em torno da vogal tônica, semitons de pico, dB de volume, largura s,
#          alongamento da vogal: 1.0 = normal, 1.6 = 60% mais longa)
# hz: registro de base da voz; faixa: quanto da microentonação do Piper é mantida;
# final: semitons da curva no fim da frase (negativo = queda conclusiva, positivo = suspensão)
FALAS = [
    dict(n="1", texto="Preparai o caminho do Senhor!", length_scale=1.18, noise=0.8,
         hz=118, faixa=1.2, final=-3.5, lufs=-14.5, pausa=0.75,
         enfase=[("rai", 4.0, 3, 0.16, 1.25), ("mi", 2.0, 1.5, 0.12, 1.1), ("nhor", 7.0, 5, 0.22, 1.7)]),
    dict(n="2", texto="Endireitai as suas estradas!", length_scale=1.06, noise=0.85,
         hz=124, faixa=1.2, final=-4.0, lufs=-12.8, pausa=1.25,
         enfase=[("di", 3.0, 2, 0.12, 1.15), ("tai", 5.0, 3.5, 0.16, 1.3), ("tra", 7.5, 5, 0.22, 1.6)]),
    dict(n="3", texto="Produzi, pois...", length_scale=1.42, noise=0.6,
         hz=100, faixa=1.0, final=1.5, lufs=-17.5, pausa=0.9,
         enfase=[("zi", 4.0, 3, 0.2, 1.45), ("pois", -1.5, -1, 0.25, 1.3)]),
    dict(n="4", texto="frutos dignos de verdadeira conversão!", length_scale=1.22, noise=0.7,
         hz=114, faixa=1.2, final=-4.5, lufs=-13.8, pausa=0.0,
         enfase=[("fru", 2.5, 2, 0.12, 1.15), ("dig", 5.5, 3.5, 0.16, 1.3), ("dei", 4.0, 2.5, 0.14, 1.2),
                 ("são", 6.0, 4.5, 0.22, 1.6)]),
]
TIMBRE = ("highpass=f=70,equalizer=f=140:t=q:w=1:g=3.5,equalizer=f=420:t=q:w=1.2:g=-2,"
          "equalizer=f=2600:t=q:w=1:g=2.5,lowpass=f=9000,asoftclip=type=tanh:param=1.2")

voz = PiperVoice.load(str(MODELO))
SR = voz.config.sample_rate
PASSO = 5.0  # ms por quadro do WORLD


def sintetiza(f):
    cfg = SynthesisConfig(length_scale=f["length_scale"], noise_scale=f["noise"], noise_w_scale=0.9)
    pedacos = [c.audio_float_array for c in voz.synthesize(f["texto"], syn_config=cfg)]
    return np.concatenate(pedacos).astype(np.float64)


def redesenha(x, f):
    f0, t = pw.harvest(x, SR, f0_floor=60, f0_ceil=400, frame_period=PASSO)
    sp = pw.cheaptrick(x, f0, t, SR)
    ap = pw.d4c(x, f0, t, SR)
    voz_on = f0 > 0
    if not voz_on.any():
        return x
    idx = np.where(voz_on)[0]
    ini, fim = t[idx[0]], t[idx[-1]]

    # 1) separa a curva longa do Piper (que é quase reta) da microentonação das sílabas
    st = np.zeros_like(f0)
    st[voz_on] = 12 * np.log2(f0[voz_on])
    cheio = np.interp(t, t[voz_on], st[voz_on])
    k = int(0.35 * 1000 / PASSO) | 1
    tendencia = np.convolve(np.pad(cheio, k // 2, mode="edge"), np.ones(k) / k, mode="valid")
    micro = (cheio - tendencia) * f["faixa"]
    micro = np.clip(micro, -2.5, 2.5)  # evita saltos que soam como guincho

    # 2) melodia desenhada: registro grave + declinação + picos nas tônicas + final
    txt = f["texto"].lower()
    letras = [i for i, c in enumerate(txt) if c.isalpha()]
    dur = fim - ini
    curva = 12 * np.log2(f["hz"]) + 1.5 - 2.0 * np.clip((t - ini) / dur, 0, 1)
    ganho_db = np.zeros_like(f0)
    ultimo = ini
    alonga = np.ones_like(f0)
    for trecho, semi, db, largura, estica in f["enfase"]:
        pos = txt.find(trecho)
        rel = (sum(1 for i in letras if i < pos) + len(trecho) / 2) / len(letras)
        centro = ini + rel * dur
        ultimo = max(ultimo, centro)
        janela = np.exp(-0.5 * ((t - centro) / (largura / 2)) ** 2)
        curva += semi * janela
        ganho_db += db * janela
        alonga += (estica - 1) * janela
        if semi >= 4:  # tremor de convicção nos picos fortes
            curva += 0.35 * janela * np.sin(2 * np.pi * 5.2 * t)
    # queda conclusiva (ou suspensão) só depois da última tônica
    cauda = np.clip((t - ultimo) / max(fim - ultimo, 0.08), 0, 1)
    curva += f["final"] * cauda ** 1.3

    st = curva + micro
    novo_f0 = np.where(voz_on, np.clip(2 ** (st / 12), 70, 230), 0.0)

    # 3) volume e esforço vocal: nos picos o ganho é maior nos agudos (voz projetada)
    freqs = np.linspace(0, SR / 2, sp.shape[1])
    inclina = 0.6 + 0.8 * np.clip(freqs / 3000, 0, 1)          # 0.6x nos graves, 1.4x acima de 3 kHz
    ganho = 10 ** (ganho_db[:, None] * inclina[None, :] / 20)
    sp = sp * ganho ** 2                                         # envelope é potência

    # 4) alonga as vogais tônicas (arrasto da proclamação) reamostrando os quadros
    saida = np.cumsum(alonga)
    novos = np.arange(0, saida[-1], 1.0)
    origem = np.clip(np.interp(novos, saida, np.arange(len(alonga))), 0, len(alonga) - 1)
    i0 = np.round(origem).astype(int)
    lf0 = np.where(novo_f0 > 0, np.log(np.maximum(novo_f0, 1)), 0)
    f0_s = np.where(novo_f0[i0] > 0, np.exp(np.interp(origem, np.arange(len(lf0)), lf0)), 0.0)
    y = pw.synthesize(np.ascontiguousarray(f0_s), np.ascontiguousarray(sp[i0]),
                      np.ascontiguousarray(ap[i0]), SR, frame_period=PASSO)
    return y


def loudness(arq):
    r = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(arq), "-af",
                        f"{TIMBRE},ebur128", "-f", "null", "-"], capture_output=True, text=True)
    return float([l for l in r.stderr.splitlines() if l.strip().startswith("I:")][-1].split()[1])


def grava(arq, y):
    y = np.clip(y / (np.abs(y).max() + 1e-9) * 0.7, -1, 1)
    with wave.open(str(arq), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes((y * 32767).astype(np.int16).tobytes())


arquivos = []
for f in FALAS:
    bruto = SAIDA / f"_bruto_{f['n']}.wav"
    grava(bruto, redesenha(sintetiza(f), f))
    ganho = f["lufs"] - loudness(bruto)
    final = SAIDA / f"fala_{f['n']}.wav"
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(bruto), "-af",
                    f"{TIMBRE},volume={ganho:.2f}dB,alimiter=limit=0.94",
                    "-c:a", "pcm_s16le", str(final)], check=True)
    bruto.unlink()
    arquivos.append(final)

entradas, partes = [], []
for i, (arq, f) in enumerate(zip(arquivos, FALAS)):
    entradas += ["-i", str(arq)]
    partes.append(f"[{i}]apad=pad_dur={f['pausa']}[p{i}]")
concat = "".join(f"[p{i}]" for i in range(len(FALAS)))
filtro = (";".join(partes) + f";{concat}concat=n={len(FALAS)}:v=0:a=1,"
          "aecho=0.8:0.85:70|140|260:0.14|0.08|0.04,alimiter=limit=0.94[out]")
subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *entradas, "-filter_complex", filtro,
                "-map", "[out]", "-ac", "1", "-c:a", "pcm_s16le",
                str(SAIDA / "fala_completo.wav")], check=True)
print("ok:", SAIDA)
