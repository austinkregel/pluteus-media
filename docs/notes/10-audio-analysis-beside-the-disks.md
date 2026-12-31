# 10 — Audio Analysis Beside the Disks

> **Non-normative. A proposal; none of it is built.** Where this conflicts with
> [spec-04](../spec-04-ingest-and-normalization.md) or
> [spec-11](../spec-11-storage-service.md), the specification governs.

**The storage server reads each file and sends only its sound. The deployment does the
measuring.** The storage server never decodes audio, so its processor hardly matters. The network
carries about 2.4 TB instead of 18 TB, because whole videos no longer cross it to reach their audio
tracks.

---

## What was measured

The sidecar decodes each file once for both tools. On a 23-minute episode, with two processor cores,
the two together took 29 seconds: about 75 seconds per hour of audio.

The library, from the deployment's catalogue of 2026-12-30:

| Library | Files | On disk | Audio in it |
|---|---|---|---|
| Video | 22,206 | 17.6 TB | about 1.9 TB |
| Audio | 17,571 | 0.5 TB | 0.5 TB |

That is about 17,100 hours of audio, counting each language of a video. The video figure is the
sum of the bit rates its tracks state; roughly one track in ten states none.

---

## Stage 1: send only the sound

The storage service gets a second kind of work, `audio`, beside `digest`.

```mermaid
sequenceDiagram
    participant D as Disks
    participant S as Storage service
    participant P as Pluteus
    participant A as Sidecar
    S->>P: claim
    P-->>S: audio · root, path, size, mtime
    D->>S: the file, read once
    S->>S: copy the audio tracks out, not decoded
    S->>P: upload in parts, then report
    P->>A: analyse the arrived copy
    A-->>P: measurements, both tools
    P->>P: record, delete the copy
```

**What is sent**

| File | Sent | Why |
|---|---|---|
| MP4 or MOV video | every audio track, in an MP4 | Matroska loses the MP4 edit list, and the sound shifts by about 21 ms |
| Any other video | every audio track, in a Matroska file | |
| Audio | the file, unchanged | it is already only sound |

The tracks are copied without decoding. On made-up MKV files in AAC, AC-3, E-AC-3, FLAC, Opus and
DTS, the copy decoded to exactly the original's samples, for both of two tracks. MP4 to MP4 was
exact for AAC, MP3 and AC-3. AVI, MPEG and TrueHD are untested, and real files have not been tried.

**The protocol**

- It becomes protocol `2`. A service speaking `1` is refused, so the app and the NAS container are
  updated together.
- The upload is in parts of 64 MB, each naming its lease and its place, so a dropped connection
  resumes and no proxy limit on one request's length is met.
- The final report carries the size and SHA-256 of what was sent, and the size and modification
  time of the original, compared before and after reading as for a digest (spec-11 §5.2).
- The copy is refused where the original has changed, the digest differs, or it does not hold the
  audio tracks the catalogue records.

**The storage server** needs ffmpeg in the image, built with only what copying needs, and room in
`/state` for one file's sound: a few GB for the longest films. The service still mounts the library
read-only and opens no port.

**The deployment** keeps arrivals on a volume of their own, `/data/arrivals`, which the sidecar
mounts read-only. It is not backed up. It holds at most 20 GB, and no more audio is given out while
it is full. A copy is deleted once both tools have answered or failed for good.

**Order.** Digests first, then audio: music, audiobooks, films, then episodes. One file is read at
a time, at the lowest disk priority, as now.

**No storage service, no analysis of library files,** as with digests (spec-11 §3). The deployment
stops reading library files whole for analysis, and the reading hours stop governing it.

## Stage 2: the rest of the whole-file reading

| Work | Reads | Proposal |
|---|---|---|
| Playing music through, for recordings cut short | 17,571 audio files, whole | Run it on the arrived copy, which is the whole file |
| Waveforms | one audio file, when asked for | The same, made on arrival |
| Scrubbing previews | a whole video, decoded, when asked for | Stay as they are; this one needs a capable processor beside the disks |
| Converting lossless audio that is not FLAC | a few dozen files | Stay as they are |

---

## How long it takes

Measuring 17,100 hours, two files at a time, day and night, takes between about 7 days, at the 75
seconds per hour of audio measured one file at a time, and about 11, at 115, since two files share
the cores. In the four reading hours alone it takes between about 45 and 68 nights.

The disks are not the limit. At the 75 MB/s the service managed on its first files, reading 17.6 TB
takes about 3 days. Sent over the same time, 2.4 TB is about 10 MB/s, a tenth of the link.

The sidecar has 2 cores and 2 GB in the deployment. Four at a time needs about twice that.

---

## Risks

- **An approved service can send the wrong sound.** The result is a wrong measurement of one file.
  Nothing in the library changes.
- **ffmpeg parses library files on the storage server.** It runs in the same container: no
  capabilities, a read-only root, nothing listening.
- **The proxy is part of the path.** Uploads stop whenever the app's address does, and resume after.

---

## Decisions

1. **Audio is measured on the deployment's machine.** Measuring on the NAS would need Python and its
   libraries there, and a processor nobody has measured.
2. **Library files wait for the storage service.** There is one path, and no whole reads over the
   network. Without the service, nothing in the library is analysed.
3. **Sending has no hours.** It takes about a tenth of the link. Kept to the reading hours, it would
   take about 16 nights.

What Settings shows of this — files not analysed, files on their way — is drawn on the UX revision
canvas before stage 1 is built.
