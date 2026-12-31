# 10 — Audio Analysis Beside the Disks

> **Non-normative.** The storage service sends a file's sound and the sidecar measures it, as
> [spec-11](../spec-11-storage-service.md) §5.4 and §6.4 and
> [spec-04](../spec-04-ingest-and-normalization.md) §8.1 specify. The work under "Other whole-file
> reading" is a proposal; none of it is built.

**The storage server reads each file and sends only its sound. The deployment does the
measuring.** The storage server never decodes audio, so its processor hardly matters. The network
carries about 2.4 TB instead of 18 TB, because whole videos do not cross it to reach their audio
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

## What a copy keeps

An MP4 or MOV video is copied to its own container, because Matroska loses the MP4 edit list and the
sound shifts by about 21 ms. Every other video is copied to Matroska.

The first two minutes of real library files, copied and then decoded, gave exactly the original's
samples:

| Container | Codecs |
|---|---|
| Matroska | AAC, DTS, TrueHD, 24-bit PCM |
| MP4 | AAC, AC-3 |
| AVI | AC-3, MP3, MP2 |
| MPEG transport stream | AAC |
| VOB | AC-3 |

E-AC-3, FLAC and Opus gave the same on made-up Matroska files, and have not been tried on real ones.
DVD PCM is refused by Matroska. The library has one such file, which is reported as not copied.

---

## Other whole-file reading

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
the cores.

The disks are not the limit. At the 75 MB/s the service managed on its first files, reading 17.6 TB
takes about 3 days. Sent over the same time, 2.4 TB is about 10 MB/s, a tenth of the link.

The sidecar has 2 cores and 2 GB in the deployment. Four at a time needs about twice that.

---

## Decisions

1. **Audio is measured on the deployment's machine.** Measuring on the NAS would need Python and its
   libraries there, and a processor nobody has measured.
2. **Library files wait for the storage service.** There is one path, and no whole reads over the
   network. Without the service, nothing in the library is analysed.
3. **Sending has no hours.** It takes about a tenth of the link. Kept to the reading hours, it would
   take about 16 nights.

Settings names a file whose sound could not be sent. Counts of files not analysed and of files on
their way are drawn on the UX revision canvas before they are built.
