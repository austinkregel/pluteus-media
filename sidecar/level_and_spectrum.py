"""Level, loudness and short-time spectral measurements, fed a recording in pieces."""

import numpy as np
import scipy.fft
import scipy.signal

WINDOW = 2_048
HOP = 1_024
FRAMES_AT_ONCE = 1_024
MEL_BANDS = 40
MFCC_COEFFICIENTS = 13
SUB_BLOCK = 4_800
SUB_BLOCKS_IN_BLOCK = 4
ROLLOFF_SHARE = 0.85
LOWEST_PITCH_HZ = 27.5
HIGHEST_PITCH_HZ = 4_186.0

SHELF = ([1.53512485958697, -2.69169618940638, 1.19839281085285], [1.0, -1.69065929318241, 0.73248077421585])
HIGH_PASS = ([1.0, -2.0, 1.0], [1.0, -1.99004745483398, 0.99007225036621])


class Level:
    def __init__(self):
        self.sum_squares = 0.0
        self.count = 0
        self.peak = 0.0

    def feed(self, samples):
        samples = samples.astype(np.float64)
        self.sum_squares += float(np.dot(samples, samples))
        self.count += samples.size
        self.peak = max(self.peak, float(np.abs(samples).max(initial=0.0)))

    def measurements(self):
        if self.peak == 0.0:
            return {}

        return {
            "rms_dbfs": 10 * float(np.log10(self.sum_squares / self.count)),
            "peak_dbfs": 20 * float(np.log10(self.peak)),
        }


class Loudness:
    def __init__(self):
        self.shelf = np.zeros(2)
        self.high_pass = np.zeros(2)
        self.pending = np.empty(0)
        self.sub_blocks = []

    def feed(self, samples):
        shelved, self.shelf = scipy.signal.lfilter(*SHELF, samples.astype(np.float64), zi=self.shelf)
        weighted, self.high_pass = scipy.signal.lfilter(*HIGH_PASS, shelved, zi=self.high_pass)

        held = np.concatenate([self.pending, weighted])
        whole = held.size // SUB_BLOCK * SUB_BLOCK
        self.sub_blocks.append(np.square(held[:whole]).reshape(-1, SUB_BLOCK).mean(axis=1))
        self.pending = held[whole:]

    def measurements(self):
        sub_blocks = np.concatenate([np.empty(0), *self.sub_blocks])

        if sub_blocks.size < SUB_BLOCKS_IN_BLOCK:
            return {}

        blocks = np.lib.stride_tricks.sliding_window_view(sub_blocks, SUB_BLOCKS_IN_BLOCK).mean(axis=1)
        audible = blocks[lufs(blocks) > -70.0]

        if audible.size == 0:
            return {}

        gated = audible[lufs(audible) > lufs(audible.mean()) - 10.0]
        return {"loudness_lufs": float(lufs(gated.mean()))}


def lufs(mean_square):
    with np.errstate(divide="ignore"):
        return -0.691 + 10 * np.log10(mean_square)


class Spectrum:
    def __init__(self, sample_rate, pitch_classes):
        self.bins_hz = np.arange(WINDOW // 2 + 1) * sample_rate / WINDOW
        self.mel_filters = mel_filters(self.bins_hz, sample_rate)
        self.pitch_classes = pitch_classes
        self.pitches = pitch_of_each_bin(self.bins_hz, len(pitch_classes))
        self.window = np.hanning(WINDOW)
        self.pending = np.empty(0, dtype=np.float32)
        self.previous = None
        self.frames = 0
        self.centroid = 0.0
        self.rolloff = 0.0
        self.flux = 0.0
        self.mel = np.zeros(MEL_BANDS)
        self.mfcc = np.zeros(MFCC_COEFFICIENTS)
        self.chroma = np.zeros(len(pitch_classes))

    def feed(self, samples):
        held = np.concatenate([self.pending, samples])

        if held.size < WINDOW:
            self.pending = held
            return

        frames = np.lib.stride_tricks.sliding_window_view(held, WINDOW)[::HOP]

        for start in range(0, len(frames), FRAMES_AT_ONCE):
            self.measure(frames[start : start + FRAMES_AT_ONCE])

        self.pending = held[len(frames) * HOP :].copy()

    def measure(self, frames):
        power = np.square(np.abs(scipy.fft.rfft(frames * self.window, axis=1)))
        total = power.sum(axis=1)
        log_mel = np.log(power @ self.mel_filters.T + 1.0e-10)
        by_pitch = power @ self.pitches.T
        strongest = by_pitch.max(axis=1, keepdims=True)
        rolled_off = np.cumsum(power, axis=1) >= ROLLOFF_SHARE * total[:, np.newaxis]

        self.centroid += float(ratio(power @ self.bins_hz, total).sum())
        self.rolloff += float(self.bins_hz[rolled_off.argmax(axis=1)].sum())
        self.mel += log_mel.sum(axis=0)
        self.mfcc += scipy.fft.dct(log_mel, axis=1, norm="ortho")[:, :MFCC_COEFFICIENTS].sum(axis=0)
        self.chroma += ratio(by_pitch, strongest).sum(axis=0)

        followed = power if self.previous is None else np.concatenate([self.previous, power])
        self.flux += float(np.linalg.norm(np.diff(followed, axis=0), axis=1).sum())
        self.previous = power[-1:]
        self.frames += len(frames)

    def measurements(self):
        if self.frames == 0:
            self.measure(np.pad(self.pending, (0, WINDOW - self.pending.size))[np.newaxis])

        measured = {
            "spectral_centroid_hz": self.centroid / self.frames,
            "spectral_rolloff_hz": self.rolloff / self.frames,
        }

        if self.frames > 1:
            measured["spectral_flux"] = self.flux / (self.frames - 1)

        measured.update(numbered("mel", self.mel / self.frames))
        measured.update(numbered("mfcc", self.mfcc / self.frames))
        measured.update(
            {f"chroma_{pitch}": float(value) for pitch, value in zip(self.pitch_classes, self.chroma / self.frames)}
        )
        return measured


def ratio(values, totals):
    return np.divide(values, totals, out=np.zeros_like(values), where=totals > 0.0)


def numbered(name, values):
    return {f"{name}_{number:02d}": float(value) for number, value in enumerate(values, start=1)}


def mel_filters(bins_hz, sample_rate):
    top = 2_595 * np.log10(1 + sample_rate / 2 / 700)
    edges = 700 * (10 ** (np.linspace(0, top, MEL_BANDS + 2) / 2_595) - 1)
    low, centre, high = edges[:-2, np.newaxis], edges[1:-1, np.newaxis], edges[2:, np.newaxis]
    return np.maximum(0.0, np.minimum((bins_hz - low) / (centre - low), (high - bins_hz) / (high - centre)))


def pitch_of_each_bin(bins_hz, classes):
    pitched = np.flatnonzero((bins_hz >= LOWEST_PITCH_HZ) & (bins_hz <= HIGHEST_PITCH_HZ))
    nearest = np.round(12 * np.log2(bins_hz[pitched] / 440.0)).astype(int)
    membership = np.zeros((classes, bins_hz.size))
    membership[(nearest + 9) % classes, pitched] = 1.0
    return membership
