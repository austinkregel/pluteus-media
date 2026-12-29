"""Audio analysis service: chroma, key, rhythm and fingerprint measurements."""

import json
import os
import subprocess
import tempfile

import librosa
import numpy as np
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

NAME = "pluteus-sidecar"
VERSION = f"2+librosa{librosa.__version__}"
SCHEMA_VERSION = 1
SAMPLE_RATE = 22_050
HOP = 512
PIECE_SAMPLES = 300 * SAMPLE_RATE // HOP * HOP
SHORTEST_PIECE_SAMPLES = 30 * SAMPLE_RATE
FINGERPRINTED_SAMPLES = 130 * SAMPLE_RATE
PITCH_CLASSES = ["c", "c_sharp", "d", "d_sharp", "e", "f", "f_sharp", "g", "g_sharp", "a", "a_sharp", "b"]

MAJOR = np.array([6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88])
MINOR = np.array([6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17])

ROOTS = [os.path.realpath(root) for root in os.environ["ALLOWED_ROOTS"].split(":") if root]

app = FastAPI(debug=True)


class Request(BaseModel):
    path: str
    stream_index: int | None = None
    start_ms: int | None = None
    end_ms: int | None = None


@app.get("/describe")
def describe():
    return {"name": NAME, "version": VERSION, "schema_version": SCHEMA_VERSION}


@app.post("/analyse")
def analyse(request: Request):
    path = os.path.realpath(request.path)

    if not any(os.path.commonpath([path, root]) == root for root in ROOTS):
        raise HTTPException(status_code=422, detail={"refused": "path outside the storage roots"})

    opening = np.empty(0, dtype=np.float32)
    sample_count = 0
    chroma_sum = np.zeros(12)
    chroma_frames = 0
    beat_curves = []
    onset_curves = []

    for samples, last in pieces(path, request):
        if sample_count == 0:
            opening = samples[:FINGERPRINTED_SAMPLES].copy()

        sample_count += samples.size
        frames = None if last else samples.size // HOP

        chroma = librosa.feature.chroma_cqt(y=samples, sr=SAMPLE_RATE, hop_length=HOP)[:, :frames]
        chroma_sum += chroma.sum(axis=1, dtype=np.float64)
        chroma_frames += chroma.shape[1]

        decibels = librosa.power_to_db(
            librosa.feature.melspectrogram(y=samples, sr=SAMPLE_RATE, hop_length=HOP, fmax=SAMPLE_RATE / 2)
        )
        beat_curves.append(onset_curve(decibels, np.median)[:frames])
        onset_curves.append(onset_curve(decibels, np.mean)[:frames])

    if sample_count == 0:
        raise HTTPException(status_code=422, detail={"undecodable": "no samples decoded"})

    duration = sample_count / SAMPLE_RATE
    measurements = {}
    measurements.update(chroma_and_key(chroma_sum / chroma_frames))
    measurements.update(rhythm(np.concatenate(beat_curves), np.concatenate(onset_curves), duration))
    measurements.update(fingerprint(opening, duration))

    return {"schema_version": SCHEMA_VERSION, "measurements": measurements}


def pieces(path, request):
    with tempfile.TemporaryFile(dir="/tmp") as errors:
        with subprocess.Popen(decoding(path, request), stdout=subprocess.PIPE, stderr=errors) as decoder:
            held = read_samples(decoder.stdout, PIECE_SAMPLES)

            while held.size:
                following = read_samples(decoder.stdout, PIECE_SAMPLES)

                if following.size < SHORTEST_PIECE_SAMPLES:
                    held = np.concatenate([held, following])
                    following = following[:0]

                yield held, following.size == 0
                held = following

        if decoder.returncode != 0:
            errors.seek(0)
            detail = errors.read().decode(errors="replace")
            raise HTTPException(status_code=422, detail={"undecodable": detail})


def read_samples(stream, count):
    return np.frombuffer(stream.read(count * 4), dtype="<f4").astype(np.float32)


def onset_curve(decibels, aggregate):
    return librosa.onset.onset_strength(S=decibels, sr=SAMPLE_RATE, hop_length=HOP, aggregate=aggregate)


def decoding(path, request):
    args = ["ffmpeg", "-loglevel", "error", "-nostdin"]

    if request.start_ms is not None:
        args += ["-ss", f"{request.start_ms / 1000:.3f}", "-to", f"{request.end_ms / 1000:.3f}"]

    stream = "0:a:0" if request.stream_index is None else f"0:{request.stream_index}"
    return args + ["-i", path, "-map", stream, "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "f32le", "-"]


def chroma_and_key(chroma):
    measurements = {f"cqt_chroma_{pitch}": float(value) for pitch, value in zip(PITCH_CLASSES, chroma)}

    if np.ptp(chroma) == 0:
        return measurements

    scores = [
        (float(np.corrcoef(np.roll(profile, tonic), chroma)[0, 1]), tonic, major)
        for tonic in range(12)
        for profile, major in ((MAJOR, 1), (MINOR, 0))
    ]
    correlation, tonic, major = max(scores)

    measurements["key_pitch_class"] = tonic
    measurements["key_mode_major"] = major
    measurements["key_correlation"] = correlation
    return measurements


def rhythm(beat_curve, onset_curve, duration):
    tempo, beats = librosa.beat.beat_track(
        onset_envelope=beat_curve, sr=SAMPLE_RATE, hop_length=HOP, bpm=prevailing_tempo(beat_curve)
    )
    onsets = librosa.onset.onset_detect(onset_envelope=onset_curve, sr=SAMPLE_RATE, hop_length=HOP)

    return {
        "tempo_bpm": float(np.atleast_1d(tempo)[0]),
        "beat_count": int(len(beats)),
        "onset_rate_hz": float(len(onsets) / duration),
    }


def prevailing_tempo(curve):
    frames = PIECE_SAMPLES // HOP
    window = librosa.time_to_frames(8.0, sr=SAMPLE_RATE, hop_length=HOP).item()
    periodicity = np.zeros(window)

    for start in range(0, curve.size, frames):
        periodicity += librosa.feature.tempogram(
            onset_envelope=curve[start : start + frames], sr=SAMPLE_RATE, hop_length=HOP, win_length=window
        ).sum(axis=1)

    return librosa.feature.tempo(tg=(periodicity / curve.size)[:, np.newaxis], sr=SAMPLE_RATE, hop_length=HOP)


def fingerprint(samples, duration):
    with tempfile.NamedTemporaryFile(suffix=".wav", dir="/tmp") as wav:
        pcm = (np.clip(samples, -1.0, 1.0) * 32767).astype("<i2").tobytes()
        encode = subprocess.run(
            ["ffmpeg", "-loglevel", "error", "-nostdin", "-y", "-f", "s16le", "-ar", str(SAMPLE_RATE), "-ac", "1",
             "-i", "-", wav.name],
            input=pcm,
            capture_output=True,
        )

        if encode.returncode != 0:
            raise RuntimeError(encode.stderr.decode(errors="replace"))

        result = subprocess.run(["fpcalc", "-json", wav.name], capture_output=True)

    if result.returncode != 0:
        raise HTTPException(status_code=422, detail={"unfingerprintable": result.stderr.decode(errors="replace")})

    computed = json.loads(result.stdout)
    return {"acoustic_fingerprint": computed["fingerprint"], "fingerprint_duration_s": duration}
