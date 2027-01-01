# Ingest and Normalization

**Specification 04**
**Status:** Draft
**Version:** 0.6
**Depends on:** spec-01 (Catalog Data Model), spec-02 (Annotations and Derived
Data), spec-03 (Assets, Storage and Preservation), spec-06 (Principals, Auth
and Authorization)
**Obsoletes:** nothing

## Abstract

This document specifies how a file becomes a holding: how it is acquired —
taken into primary storage from an inbox, or adopted where it lies in a library
the household keeps — identified, placed in the catalog, normalized, and analysed.
spec-01 defines what a holding is, spec-02 what may be computed about one, and
spec-03 what custody of its bytes requires. This document is the path between a
file appearing and all three being true of it.

---

## 1. Introduction

### 1.1 Scope

- Acquisition from an inbox into primary storage, and the storage layout
- Adoption in place from a library root, and what the tools maintaining a root
  change there
- The acquisition record that holds a file between acquisition and placement
- Identification of format, streams, essence and media class
- Placement in the catalog per media class, including how music releases are
  structured and grouped
- When normalization runs and what it reads
- Analysis by deriving tools, and the contract every tool meets
- Resumability, idempotency and failure

### 1.2 What this document does not specify

Matching holdings against external metadata sources, including linking the same
recording across releases (spec-05). Transcoding for playback (spec-08). The
feature, body-type, codec-essence and category vocabularies, which are seed data
(spec-01 §7.5, §17; spec-02 §6.1). How derived measurements are assembled,
weighted or searched (spec-09).

---

## 2. Conventions

BCP 14 key words per spec-01 §2.

---

## 3. The stages

A file passes through five stages, and a recording through a sixth, which nothing
else waits for. Each is a unit of scheduled work, and each is idempotent: running a
stage over something it has already completed changes nothing.

| Stage | Reads | Produces |
| --- | --- | --- |
| Acquire | a file in the inbox or in a library root | an acquisition record, and the bytes in primary storage for a file from the inbox or where they lie for one in a library root |
| Identify | the stored bytes | format, streams, essence and media class, on the acquisition record |
| Play through | a recording's stored bytes | the length its sound plays for, on the acquisition record (§5.4) |
| Place | the acquisition record | a holding in the catalog and its asset, in one transaction |
| Normalize | the acquired asset | the standardized master (spec-03 §4) |
| Analyse | the normalized master | derived annotations (spec-02) |

**Progress is recorded state, not queue state.** Each stage finds its work by
querying for what lacks its output and has no recorded failure for it (§9): an
acquisition not yet identified, an identified acquisition not yet placed, a
digital item with no normalized master, a manifestation with no current
derivation from a given tool. The job queue is a schedule and holds nothing that
cannot be reconstructed. Losing it loses no work.

Concurrency is set in one place, per stage, in the queue configuration. A stage
MUST NOT run a pool of its own underneath it.

All catalog writes ingest makes are the deployment's own and are attributed to
the System principal (spec-06 §6.1).

---

## 4. Acquisition

### 4.1 The inbox

Files enter one of two ways. Through an inbox — a directory the household writes
to and the deployment watches — a file is taken into primary storage, and the
deployment holds its bytes from then on. In a library root (§4.7), a file is
adopted where it lies, and its bytes remain the household's. The inbox is for a
file with no home of its own. A library the household already keeps is adopted
through its root and is never moved into the inbox: its files stay where the
household and the tools that maintain it put them.

A file is acquired only once it has stopped changing. A file whose size or
modification time changed within the settle interval is still being written and
MUST NOT be acquired yet. Acquiring a half-copied file records bytes that were
never the file.

Some files in an inbox are not holdings: operating-system metadata such as
`.DS_Store`, `Thumbs.db`, `desktop.ini`, AppleDouble `._` files and a NAS's
`@eaDir` directories, and downloads still in progress under a temporary name
such as `.part` or `.crdownload`. They are recognized by a registry of names and
patterns (spec-01 §17), and are never acquired and never removed. A stalled
partial download that stops changing is exactly the file the settle interval
alone would acquire.

A symbolic link is not acquired: moving it moves the link and not the bytes, and
following it could read outside the inbox. A file with more than one hard link
is copied and never renamed, and only the inbox's link is removed afterwards,
since the bytes remain reachable, and changeable, through the other.

Each of these is reported, so the household can see what the inbox is holding
back.

### 4.2 The acquisition record

Between arriving and being placed, a file has no place in the catalog: an asset
must realize a digital item, which must carry a manifestation, which spec-01
§6.2 requires to embody an expression of a work. The acquisition record holds
the file in the meantime. It belongs to the custody layer, not the catalog, and
holds:

| Field | Holds |
| --- | --- |
| identifier | minted at acquisition; the asset placement creates carries it |
| inbox path | where the file arrived, relative to the inbox; for a file adopted in place, the library root and the path relative to it (§4.7) |
| location | where the bytes are: in primary storage (§4.5) for a file from the inbox, and at the path it was found at for a file adopted in place |
| size, digest, digest algorithm | measured from the stored bytes (spec-03 §3.2, §5.1); the digest of a file adopted in place may wait for its first verification |
| sample | for a file adopted in place, the digest of its first, middle and last mebibyte, or of the whole file where it is three mebibytes or less |
| format | PRONOM identification of the stored bytes (spec-03 §6) |
| probe output | streams, codecs, duration, dimensions, chapters, embedded tags |
| played length | how long a recording's sound plays, once it has been played through (§5.4) |
| essence | per stream and for the whole (§5.2) |
| media class | §5.3 |
| what a person said it is | the kind, who said it and when (§6.3) |
| state | how far the file has come, and any recorded failure (§9); for a file adopted in place, since when it has been missing from its root, and whether a later file now carries its holding (§4.9) |
| placement | the digital item it was placed under, once placed |

The record outlives placement. The inbox path and probe output are provenance,
and what placement concluded from them stays inspectable after the fact.

### 4.3 Order of operations

A file is taken from the inbox in this order. A file in a library root is adopted
in §4.8's order instead, and nothing in this section moves or removes it.

1. Mint the identifier, derive the location from it (§4.5), and write the
   acquisition record with the inbox path and the location, before any byte
   moves. At most one acquisition in progress holds a given inbox path.
2. Identify the bytes where they lie, in the inbox (§5), and decide the
   category from the evidence around them (§6.3).
3. Place the bytes at the location. Within one filesystem this is a rename.
   Across filesystems it is a copy, digested and compared with the source.
4. Measure the bytes at the location, and record what step 2 read.
5. Where the bytes were copied, remove the inbox file.

**A file is taken only where the deployment can say what it is.** Where
identification fails, or where no evidence decides a category, the bytes are not
moved: the file stays at the inbox path the household put it at, the record says
it was examined, and a finding states what could not be decided. The finding is
not permanent. What answers it is a person — a document placed beside the file, a
move into a directory that says what it is, or their saying what it is (§6.3) — and
the next pass reads that.

The reason the file stays is that the inbox is where a person can act on it. Bytes
under primary storage are addressed by an identifier and arranged for the
deployment's own use; a file there that the catalog cannot describe is reachable
only through a surface built for the purpose. A file in the inbox is reachable
with the tools the household already uses on files.

What identification read is kept on the record, so a later pass re-reads the
evidence around the file and not the file: the bytes cannot have changed, the
record is of that same settled file, and what a person puts beside it can.

Because the record precedes the move, every interruption leaves a state the
next pass recognizes:

| Found | Meaning | Next pass |
| --- | --- | --- |
| Record, inbox file, nothing at the location | not yet taken, or nothing yet decides what it is | examines it, and moves it where something does |
| Record, inbox file, bytes at the location | interrupted during or after a copy | compares digests: where identical it continues from recording; otherwise it discards the bytes at the location and copies again |
| Record, bytes at the location, no inbox file | moved, or copied and removed; not yet recorded | identifies the bytes and records what it reads |
| Record, no inbox file, nothing at the location | the file left the inbox by other means before it was moved | records a finding against the record |
| Bytes under primary storage whose identifier has no record | cannot arise from this order | records a finding, and deletes nothing |

### 4.4 Idempotency

An inbox file whose digest equals that of an acquisition recorded from the same
inbox path, and whose holding is still live, is already acquired. It MUST be
removed from the inbox and MUST NOT produce a second acquisition. Where that
holding has since been recycled or purged, the file is a new acquisition: the
household is bringing back something it deleted.

A file whose digest equals an acquisition from a different path is a new
acquisition, and a candidate for spec-03 §8. Acquisition does not decide it is a
duplicate; spec-03 §8.3 leaves that to a person.

A file in a library root is recognized again by §4.9 and is never removed.

### 4.5 Layout

A location in primary storage derives from the identifier and from nothing else:
not the file's name, not its format, not its place in the catalog. Renaming,
re-placing or re-identifying a holding never moves its bytes. What a file was
called is its nomen; where it sat in the inbox is on its acquisition record.

A file adopted in place keeps the path it was found at. The deployment never
arranges a library root; its layout is whatever the household and the tools that
maintain it make it.

### 4.6 Companion files

A companion is a file that describes another: a cover image, synchronized
lyrics, subtitles, a cue sheet, a playlist, a log, an `.nfo`, or a metadata
sidecar a media manager wrote. It is recognized as one at identification, before
any category is decided, by its name and format against a registry of companion
patterns (spec-01 §17) — `cover.*`, `folder.*`, `poster.*`, `*.lrc`, `*.srt`,
`*.vtt`, `*.cue`, `*.m3u`, `*.m3u8`, `*.pls`, `*.log`, `*.accurip`, `*.nfo`,
`*.xml`, `*.xmp`, `*.info.json`, `gamelist.xml`, `.plexmatch` and `metadata.opf`
among them — so that album art never reaches placement as a photograph, nor
lyrics, a subtitle or a sidecar as a document.

A playlist lists a release's files in order, and a log is what a tool wrote down
while it ripped or checked them. PRONOM answers plain text for one at most, and
for many of them nothing, so only the name says what it is, and a media reader
given one finds nothing in it to decode.

A metadata sidecar is a companion for the same reason the others are: it
describes a holding rather than being one. Catalogued as a document it would
count as a release placed from its directory, which would leave a cover image
beside it describing two releases and linked to neither.

A photographic edit sidecar is the same case at the other end of the library:
`*.xmp` beside a raw capture, and the editor-specific `*.pp3`, `*.dop` and
`*.aae`. Each records adjustments to a capture rather than a capture of its own,
and placing one as a document files a text record of a photograph beside the
photograph.

One extension carries more than one thing, and a name alone cannot always say
which: an `.nfo` is a media manager's metadata where its markup begins with an
element the registry names — `movie`, `episodedetails`, `album`, `artist`,
`details`, `ComicInfo`, `MetronInfo` among them — and a release's notes where it
is not markup at all. A pattern that names root elements is matched against the
file's first bytes, so an XML file whose root the registry does not name is no
companion but a document in its own right.

A plain text file says by neither its name nor its bytes whether it is a letter or
the notes a film was released with. Where it lies says it: one whose directory
holds a video, or has one anywhere below it, is a description. The inbox's and a
root's own directory hold everything, so only a video lying in that directory
itself counts there. A web shortcut is a description wherever it lies.

A companion is acquired as a holding of its own, whose category is its companion
kind — cover art, lyrics, subtitles, cue sheet, playlist, log, description,
metadata — which is what §6.3 decides for it and the one category that needs no
evidence beyond the file itself. It is not an asset of the media it
describes. A digital item's assets are copies of one content (spec-01 §5.5),
and a cover image made an Acquired asset of a track would become the original
the track's normalized master depends on (spec-03 §3.3).

A companion finds what it describes through the directory it was found in, in
the inbox or a library root, which is the only link an untagged `cover.jpg` has
to its album. The directory is
on its acquisition record, and the link is made once both the companion and a
holding acquired from the same directory are placed, in whichever order they
arrive:

| Companion | Describes |
| --- | --- |
| lyrics sharing a media file's base name | the track manifestation placed from that file |
| a metadata sidecar or subtitle sharing a media file's base name | the holding placed from that file |
| a picture a person said is a cover (§6.3), sharing a file's base name | every holding placed from a file of that name |
| any other companion | the release placed from the directory's files |

A companion may carry marks the file it describes does not: `film.en.forced.srt`
is the subtitle of `film.mkv`. A companion whose base name begins with a media
file's base name, followed by a dot, is named after that file, and where several
match, the longest does.

Where a directory's files were placed into more than one release, a
directory-level companion is not linked, and the ambiguity is recorded as a
finding for a person. A companion in a directory that produced no release —
an `artist.nfo` beside album directories and no media of its own — describes
nothing this deployment can name, and is not linked.

**A cover a person names is its book's.** A folder of an author's books commonly holds
a picture beside each, under the book's own name, and no registry pattern tells such a
picture from a photograph. Where a person says it is a cover, its name says whose: one
book held as an EPUB and a PDF of one name wears it on both, whether the two are
editions of one work or works of their own, and the other books in the folder do not.
Such a cover is linked as soon as it is placed, and to a file of its name placed later
as that file is. It waits for no other file in the directory, since none of them bears
on whose it is. A picture is never what a cover describes, so one picture beside another
of its name leaves the book the only file the two are named after.

A holding keeps the cover it has. A picture a person says is a cover is refused, and its
finding stays open, where:

- every holding it is named after has a cover;
- the file it is named after is no holding, because what it is could not be decided or
  decoded, or because its holding was recycled or purged;
- it is named after no file there, and the directory produced no release or several.

It is never given to another holding of the directory in place of the one it is named
after.

The link is an association refining LRM-R1 (spec-01 §7.5) whose type names the
relation. A deriving tool then reads the companion into what it describes:
synchronized lyrics become derived temporal annotations on the track
manifestation (spec-02), and a cue sheet or `.nfo` becomes evidence for
placement. The companion itself is kept, since it cannot be regenerated.

What a metadata sidecar asserts is evidence for matching (spec-05) and not for
placement: placement acts on the file's own bytes and tags. Where those sources
disagree, spec-05 ranks them — a person's correction first, then a colocated
sidecar, then the file's own tags, then an external provider — and a deployment
may order the three automatic sources otherwise.

### 4.7 Library roots

A library root is a directory the household keeps media in — commonly a network
share, and commonly organised by other tools: a media server reads it, a download
manager files into it — which the deployment catalogues without taking custody of
its bytes.

A root is deployment configuration: a name, the path it is mounted at, and the
verification interval its assets take (spec-03 §5.3). A deployment MAY configure
any number of roots, or none.

**The deployment MUST NOT write to a library root.** Nothing it does creates,
renames, moves, rewrites or removes anything in one: not acquisition, not
normalization, not purge (spec-01 §14.3), not a duplicate decision (spec-03
§8.3), not a discard (spec-03 §4.3). Every process of the deployment SHOULD mount
a root read-only, so that this holds when the deployment's own code is wrong and
not only when it is right. Everything the deployment makes from an adopted file —
a normalized master, a presentation asset, a rendition, an analysis result — is
written to primary storage.

**A root is read only while it is known to be mounted.** An unmounted share is an
empty directory, and a pass that read one would find every holding in it gone. A
file at `.pluteus/mount-check` on the volume says the volume is mounted; on a
library root the household places it, since the deployment writes nothing there.
A pass over a root whose sentinel is absent MUST stop, name the root, and record
nothing about what the root holds. Primary storage and the inbox are guarded by
the same sentinel, for the same reason.

The rest of §4.1 holds in a root as in the inbox: a file is adopted only once it
has settled, the names and patterns the registry excludes are never adopted, and
a symbolic link is not followed, since it can lead out of the root. A file with
more than one hard link is adopted like any other: nothing is moved, so no other
link is left holding bytes the deployment believes it took.

### 4.8 Adoption in place

A pass walks each mounted root. A settled file at a path no acquisition records,
and which is not an asset moved from its recorded path (§4.9), is adopted in this
order:

1. Mint the identifier, and write the acquisition record with the root, the path,
   the path as the location, and the size and sample measured from the bytes
   where they lie. Where the sample is of the whole file, it is the digest too.
2. Identify the bytes where they lie (§5), and decide the category from the
   evidence around them (§6.3). The path is evidence exactly as an inbox path is.
3. Record what step 2 read.

No step moves, copies or removes the file, so an interruption can leave only a
record not yet identified, which the next pass identifies, or a file measured and
not yet recorded, which the next pass measures again.

**Adoption does not read a large file whole.** What identifies and places a file is
in its path, its headers, its tags and the documents beside it, so a file can be
found and played before every byte of it has been read. The digest is taken at the
asset's first verification (spec-03 §5.3).

A pass takes a file from each root in turn, so no root waits for another to be
finished. It adopts until its budget is spent. The files it listed and did not
reach are adopted in rounds of the same budget, each behind whatever
identification and placement is already waiting, and no round walks a root. A
round adopts a file only where it has settled and still has the size and
modification time the walk listed. One that does not, one that cannot be read, and
one that could be an asset moved (§4.9) are left for a walk to decide.

What lies around a file is read once in a pass or a round, for every file it is
evidence of. A document that arrives after its directory was read is evidence from
the next one.

A file whose bytes were read and which no evidence decided is examined again, within
the same budget, when a file in its directory, in one above it or beneath its own has
arrived, gone or changed, when its finding has been cleared, and once after the
deployment has started. Otherwise a pass leaves it as it was.

**A file is placed only where the deployment can say what it is**, as in §4.3.
Where identification fails or no evidence decides a category, the record says it
was examined and a finding states what could not be decided. The file stays
where it is, as every adopted file does; what answers the finding is a document
placed beside it, a person saying what it is (§6.3), or the tool maintaining the
root filing the file somewhere that says what it is.

A file whose digest equals another acquisition's is a new acquisition and a
candidate for spec-03 §8, as in §4.4, once it has a digest. Placement,
normalization and analysis then proceed as they do for a file taken from the
inbox, except that placement records a step 1 that read the whole file as the
asset's first verification (spec-03 §5.3), and that analysis waits for the file's
sound (§8.1).

### 4.9 What the tools maintaining a root change

A library root changes without the deployment. A media manager renames a file
when it learns more about it, replaces one with a better copy, and removes one
nobody wants. Each pass compares what a mounted root holds with what was recorded
of it. A file is recognized by its path, its size and its modification time, and
by its sample where those do not settle it. A file recorded with a digest and no
sample is recognized by its digest:

| Found | Means | Handling |
| --- | --- | --- |
| A file at a recorded path, with its recorded size and modification time | unchanged | nothing; verification checks its bytes (spec-03 §5) |
| A settled file at a recorded path, its size or modification time changed | replaced | a new acquisition, examined from the start as its bytes require (§4.8) |
| No file at a recorded path, and a file of the same size and sample at a path no acquisition records | moved or renamed | the record's path and the asset's location become the new path, and nothing else changes |
| No file at a recorded path, and nothing of its size and sample in any mounted root | removed | a finding names the holding and the path it was last found at |
| A file at a path recorded as removed, with its recorded size and modification time | returned | the removal's finding is resolved |
| A new file placed where a holding whose file was removed or replaced is | the holding's new copy | the new file takes the holding's place (below) |

Before a pass adopts anything or records anything as removed, it measures, in
every mounted root, each settled file at a path no acquisition records whose size
equals that of an asset whose recorded path is now empty. One whose sample also
equals that asset's is that asset, moved, and is not adopted again. Equal samples
do not prove equal bytes: where the asset has a digest, its next verification
reports a file that differs as a mismatch. A file whose
size equals no such asset's cannot be one that moved, and is adopted as it is
reached (§4.8). Only then is anything recorded as removed, so a file moved
between directories or between roots is recognized as moved, and not as one
holding removed and another arriving. A file of such a size that has not yet
settled — a rename is seen before it has been seen for long — is measured once it
has, and a pass that finds one records nothing as removed meanwhile; so does a
pass whose budget runs out before every such file is measured. An asset recorded as removed
still has an empty recorded path, so a file that settles only after its removal
was recorded — one copied slowly from one share to another — is recognized as
moved on the pass it settles, and the removal is resolved.

**A replacement is a new file.** It is identified, probed and placed from its own
bytes, and normalized and analysed as any new file is; nothing of the old file's
identification, placement or derived data is carried over because the two share a
path. Before it is placed, the asset recorded at the path is recycled (spec-01
§14.1), with the normalized copy made from it and everything derived from it
(spec-03 §3.3), so the new file is placed against a catalog that no longer counts
the old one. The holding the old file was placed as is recorded as having lost its
file, with a finding as a removal has, until a new file takes its place or a person
decides.

What a person said the file at a path is (§6.3) is theirs and not the old file's, so it
is said of the new one too, where the new bytes are of a class it can be said of. A
scan replaced with a better scan is still a scan; an EPUB under the picture's name is
decided by its own evidence.

**A holding outlives its file.** A holding whose file was removed or replaced
stays in the catalog with everything a person has done with it: its names and
corrections, its ratings, its resume positions, the annotations members wrote. A
media manager that upgrades a file commonly names the better copy differently and
removes the worse one, so a new file arriving at a new path is how a holding most
often gets its next copy. Where placement's own evidence puts a new file where
such a holding is, the new file is that holding's copy:

- a file at the path the lost file was found at, with the size and sample the lost
  file had, since only its modification time is new;
- a track at the same disc and track position of the same release (§6.4);
- an issue or an episode at the same position in the same serial (§6.9);
- a companion (§4.6) of the same kind at the path the lost companion's file was
  found at, since a media manager rewrites the documents and pictures it keeps
  beside a holding where they are, and a directory commonly holds several;
- a holding placement gives no position, in the directory of the same root that
  the lost holding's file was found in, where no other holding of its broad class
  was placed from that directory. A tool that files one film to a directory files
  its better copy there too; a directory holding several says nothing about which
  of them a new file is.

The rule is for a holding carried by one file. A reading in parts (§6.9) has a
file per part, and a new file takes the place of the part that lost its file where
it comes to the same place in the same reading.

The new file's asset realizes the holding's digital item in the old asset's place.
The old asset is recycled, where replacement has not already recycled it, with
its normalized copy and everything derived from it; the old file's record stays,
as the record of what arrived, and no longer carries the holding; and the
removal's finding is resolved. What the bytes say is read from the new bytes: the
probe, the extent, the stream addresses of §6.5 — an address naming a stream the
new file does not carry is recycled, and a stream the new file carries that the
holding has no address for is given one — and analysis, which runs again over the
new master (§8.1). What placement made above the digital item — the work, its
expressions, their names and categories — is catalog content, and is kept as §6.2
keeps it from placement running again.

A position whose holding still has its file is taken, as §6.4 has it. A position
whose only part is in the recycle bin is free (spec-01 §14.3), whether that part's
file is there or not, and a new file there is a holding of its own. Evidence
that puts a new file nowhere a lost holding is leaves that holding as it was: with
no asset present, which spec-01 §5.5 represents as a holding whose copies are lost,
and its finding open for a person to decide.

**A file removed before it was placed** leaves nothing in the catalog. Its record
is released, and what was found about it is resolved, since the file it was about
is gone.

**A removal is not damage.** The asset stays recorded and the holding stays in the
catalog until a person decides what to do with it. It is not reported unreadable
(spec-03 §5.2): its bytes were taken away by whatever maintains the root, not
found damaged.

---

## 5. Identification

Identification reads the stored bytes and nothing else, and writes what it finds
to the acquisition record.

### 5.1 Format and streams

Format is the PRONOM identifier of spec-03 §6. Streams, codecs, duration,
dimensions, chapters, embedded tags and embedded artwork come from probing the
container. On placement, the probe output becomes derived annotations of the
probing tool on the manifestation (spec-02 §4), since re-running the probe
regenerates them from the asset.

**A tool's complaint about a file is not its failure to read it.** A probe reads past
a damaged frame or a malformed tag and says so. The file is taken as read, and
the complaint is logged with the file's name. Only a probe that fails makes a
file undecodable (§9).

**A text file has no streams.** A probe draws a text file's characters as pictures and
answers with a video of them. Which readers do so is a registry (spec-01 §17), and
what one of them answers is not taken as a stream.

**A format known to hold no streams is not probed.** A probe asked about a document or
an archive looks for the nearest thing it can play, and answers with a video found in a
PDF's pictures or an EPUB's compressed pages. PRONOM's signature decides what such a file
is. A companion is probed whatever its format, since a subtitle track is text.

**A probe that states no channels for a sound stream has not counted them.** The stream's
channels are unstated, not zero.

**A stream's tags describe the stream, not the holding.** A container that
carries several tracks gives each a title and a language of its own, and a
track's title is a label — "French (France)", a release group's "JPBD@Japanese"
— which, read as the holding's, names an episode after its soundtrack. The
holding's embedded tags are the container's. Some formats have no header of
their own to hold them: an Ogg file carries its tags in the codec's header
packets, where a probe reports them on the audio stream. Which formats do so is
a registry (spec-01 §17), keyed by format, and only for those are a stream's
tags read as the holding's.

**A large file's format is read from its two ends.** PRONOM's signatures are
anchored to the start or the end of a file, and an identifier given a whole film
can read all of it to look for one more. A file over two mebibytes is matched on
its first and last mebibyte. A ZIP or OLE2 container is matched where it lies,
since what it holds decides its format and is found without reading the rest.

**Where PRONOM holds no byte signature for a format, the deployment MAY hold one
of its own**, and the format is then that signature's name rather than a PUID. A
registry (spec-01 §17) gives per format the offset, the bytes expected there, and
the essence that follows; an entry MUST identify the format from the content
alone. PRONOM answers a match on the filename's extension for some formats and
spec-03 §6 refuses it, correctly: the same name can hold anything. A signature
read at an offset is not that refusal reversed — it is the rule of this section
applied where the registry PRONOM offers has no entry to apply.

Console and computer software is the case, and it is not a marginal one: a
household that holds cartridge and disc dumps holds a media class PRONOM will
identify none of. Without this the class is unreachable, and §5.3's `software`,
§6.3's `video game` and every rule resting on them would describe a holding that
could not enter the catalog.

A format a PUID names MUST take the PUID. A deployment signature is for a format
PRONOM does not answer for at all, so the two never compete for one file, and a
format identifier is a PUID wherever one exists.

**A metadata document inside a container is an embedded tag, not a companion.**
A `ComicInfo.xml` or `MetronInfo.xml` within a `.cbz`, and an OPF package within
an `.epub`, describe the thing they are inside rather than a sibling file.
§4.6's mechanism does not reach them — nothing arrived beside anything — so
identification reads them here, from the container, alongside the tags a probe
finds.

Which documents are read from which containers is a registry (spec-01 §17),
keyed by the container's format and the document's path or root element. A
container is not searched for arbitrary metadata: the registry names what is
looked for, and a document it does not name is part of the holding's content
rather than a description of it.

### 5.2 Essence

Essence — whether bytes have already discarded information — belongs to a
stream, and is decided per content stream. A content stream carries the media
itself. Streams that accompany it are not counted: embedded cover art, data
streams, timecode tracks, and attached files such as fonts.

The registry (spec-01 §17) maps each codec to lossy, to lossless, or to *by
parameter* for codecs with both modes: WebP, JPEG XL, JPEG 2000 and HEVC among
them. For a by-parameter codec the stream's essence is read from the probed
parameters that distinguish the modes. Where the codec is not in the registry,
or its distinguishing parameters are not in the probe, the stream's essence is
**unknown**.

The file's essence follows from its content streams:

| Content streams | File essence |
| --- | --- |
| none | not applicable |
| any lossy | lossy |
| every one lossless | lossless |
| otherwise | unknown |

A file in which the probe finds no streams at all — a PDF, a plain text file —
takes its essence from its format instead, through the same registry, which maps
a format to lossy, lossless or not applicable, and gives unknown where it has no
entry.

Unknown is recorded as unknown, never as lossy or lossless; not applicable is
recorded as such, never as a vacuous lossless. Neither is ever re-encoded (§7).
When the registry learns more, the assets of unknown essence are found by query
and identified again.

### 5.3 Media class

Identification decides the broad media class: companion, when the file matches
a companion pattern (§4.6), which is decided first; otherwise audio, video,
image, text, package or software, from the format and the streams. It is
recorded on the acquisition record and routes placement (§6) and normalization
(§7). The finer category a holding belongs to — film, television episode or home
video; photograph or scan; audiobook or podcast episode — is placement's
decision (§6.3), since bytes alone do not carry it.

**package** is a container carrying an ordered set of renderable parts that is
one holding rather than many: a comic archive of page images is the case. The
parts are addressed by a `page` selector (spec-01 §8.3) on the holding, and are
never acquired as holdings of their own — a page of a comic is no more a
photograph than a page of a scan is.

**software** is a byte sequence a machine executes rather than a person reads or
hears: a cartridge or disc dump. It has no streams, so §5.2 takes its essence
from its format, and the registry maps these formats to not applicable.

### 5.4 Whether a recording is whole

A download that stopped partway is often a file any player opens. Its header and
its tags are at its start, so a probe reads them and answers with the length the
whole recording has, and the sound stops after fourteen seconds. Only decoding it
to its end shows that.

Each recording is played through once, and again when a person clears what playing
it found (§9): its first audio stream is decoded to its end, and the length that
came out is recorded on its acquisition record. One that
plays for more than a second less than its file states is recorded as a finding
(§9) against that record, carrying both lengths, what the decoder complained of and
what the file's bytes show. The stage reads the file and changes nothing: the
recording stays where it is and is placed, normalized and analysed as any other.
One in a library root is played through only in the reading hours (spec-03 §5.2).

**An estimate is not a statement.** Many MP3 files state no length, and a probe
answers for one anyway by dividing the file's size by its bitrate. That counts every
byte as sound, so a second copy of the cover at the file's end makes the estimate
longer than the song. Nothing is compared with an estimate. An uncompressed WAV is
the exception to what a probe can be asked: cut short, it is estimated too, and its
own header still states how many bytes of sound it was written to hold ([RIFF]), so
the length is read from there.

**A file that states no length can still show that part of it was never written.**
Compressed sound holds no stretch of 64 KiB of zeros, and a download whose pieces
never all arrived does. A compressed recording that states no length and holds such
a stretch is a finding. The zeros an ID3v2 tag at the file's head is padded with are
not such a stretch: a tagger writes them on purpose, by megabytes in some files, and
the tag's own header says where they end. Uncompressed sound is zeros wherever it is
silent, so one that states no length shows nothing by them.

**A whole recording can be one nothing plays.** A FLAC's sound follows a chain of
blocks, each stating its length in 24 bits ([RFC9639]), and a block of 16 MiB or more
cannot state its own. A tagger that pads a file so leaves a length short by a multiple
of 16 MiB, and a decoder that goes by it looks for sound inside the padding and plays
none. A FLAC that plays for less than it states is therefore decoded again from the
first frame at such a distance past its blocks, where there is one. If that plays for
the stated length the finding says the sound is misplaced, and where it is, and not
that any is missing.

Two files cut short cannot be told from whole ones by this: an Ogg file, whose
length is read from its last page, whichever page that is; and an MP3 that states no
length and simply ends.

A file in a library root is compared with its recorded size and modification time
before and after it is played through, and nothing is recorded of one that is no
longer the file on record. Where it is replaced, or a later file takes its holding's
place (§4.9), the finding is resolved, and the new file is played through as any new
recording is. A pass begins no more recordings once its budget is spent, as one that
adopts does, so a library of them is played through over many passes.

---

## 6. Placement

### 6.1 What placement writes

Placement writes a holding's work, expression, manifestation, digital item and
asset in one transaction, with the asset taking the acquisition's identifier.
No asset exists before its digital item does. The same transaction records the
placement on the acquisition record and turns its probe output into derived
annotations on **the asset whose bytes were probed**. The asset's verification
interval (spec-03 §3.2) is the one the deployment configures for its broad class,
or for a file adopted in place, the one configured for its library root (§4.7).

**The asset and not the manifestation.** spec-02 §4.1 makes a derivation's input
the res the tool ran over, and the tool ran over one file. A digital item realized
by parts (§6.9) has an asset per part under one manifestation, so recording each
part's probe against the manifestation makes every part's reading the current run
of ffprobe over that input and supersedes the one before it: a multi-file audiobook
would keep only the probe of whichever part was placed last, and the rest would be
retained as superseded without anything having gone wrong. A reader wanting the
probe for a manifestation reads it from the asset carrying the bytes it means.

Placement of a file waits until the directory it was found in, in the inbox or a
library root, has settled: until no file in the directory is still being written
or awaiting identification. A
directory's companions are thereby identified before its media are placed, so a
cue sheet or an `.nfo` is read as evidence rather than arriving after the
decision it bears on.

Placement MUST NOT treat each acquired file as a singleton manifestation of its
own work (spec-01 §5.2). Files that are one release are placed as one release
(§6.4).

### 6.2 Placement is provisional

Placement acts on evidence that is often incomplete and sometimes wrong. What it
creates is the household's catalog, and is corrected the way any catalog content
is.

Every name placement writes, and every category it decides from evidence, carries
**automatic** provenance. A category a person said (§6.3) is a member's, and carries
**local**. A member's correction is local and outranks it under spec-01 §7.5;
without that distinction the two would tie, and the older of them — placement's
— would win. Placement running again MUST NOT overwrite or duplicate a name or
category, whether placement wrote it or a member did.

### 6.3 Category

Placement records a category on the work, drawn from the category registry
(spec-01 §17). It is decided from evidence, and from nothing else. The evidence,
nearest first:

| Evidence | What it is | Example |
| --- | --- | --- |
| A person's word | what somebody in the household said this file is | a picture beside a book, said to be its cover |
| The container's own tags | the holding speaking about itself | a genre of Audiobook; an album and a track number, which say the file is a track of a release |
| A document beside it | a record somebody kept about it | an `.nfo` whose root element says what it describes; a match file that names the files it is about by path |
| The inbox path, or the path in a library root | where the household, or a tool maintaining the root, filed it | a segment matched whole and case-folded against the registry |
| The format | what the bytes are an instance of | an EPUB is a book; a cartridge dump is a game |
| The broad class | what the bytes are made of, **only where the class means one kind of thing** | software is a game; a package is an archive of pages; text, once an ebook's format is told from it, is a document |

The nearer statement wins: a recording tagged as a podcast sitting under the
television directory is still a podcast. Of the directories a path names, the one
nearest the file decides: films kept in a show's directory are films.

A library root's name (§4.7) is the outermost directory of every path in it, a hyphen
or an underscore in it read as a space: a video in the root named `movies` is a film,
and one in the root named `live-action` is an episode of the series its first
directory names. Where a match file above an episode names the show and not the
episode, that name is the series'.

Three things a path files under films or television are not what the directory says:

- A sample, by the name of its directory or of its file, is decided by nothing.
- A file among films whose name carries a season and an episode is decided by nothing.
- A file in a directory of extras — `Featurettes`, `Deleted Scenes`, a name ending in
  `Extras` — or whose name ends as a media manager marks one, `-trailer`, is an extra
  (§6.5). A directory of extras that lies in no film's or series' directory decides
  nothing.

A path numbers nothing. An episode nothing beside it numbers joins its series without a
place. Where its file name carries a season and an episode as a media manager writes
them, `S03E07`, placement records a finding offering that place, and a person numbers
the episode from it or clears it. A place another episode already holds is refused.

A document about a holding — an `episodedetails`, a `movie` — speaks for the file it is
named after, and one named after no file there for the only file in its directory that is
not a companion, counting the files already taken from the inbox's directory. Beside
several files, the one it is about is not stated, and it speaks for none of them. A
document taken from the inbox speaks while its holding is live, and not once it is
recycled or purged. A document about what the files belong to — an `album`, a `tvshow` —
speaks for every file in its directory, and its title is the album's or the show's and
not any file's. An album's date is its release's, and so its tracks'. A show's year and
premiere are when the show began, and date no episode.

A document that speaks for a file and cannot be read is a finding naming it, and the file
is not taken (§4.3) or placed (§4.8) until the document reads or is gone.

A companion is decided by what it is: §4.6 establishes a companion's kind from the
file, and the kind is its category.

**Where none of them decides, nothing is.** There is no default by broad class.
Video covers a film, an episode of a series and a video of a birthday; audio
covers a recording, a reading and an episode of a podcast; image covers a
photograph and a scan. The bytes cannot say which, and a deployment that wrote one
of them down anyway would be recording a guess with the same provenance as a
determination — leaving nothing, not the catalog, not a surface, not a member
looking at it, able to tell the two apart. A file nothing decides is not taken
(§4.3) or placed (§4.8); it stays where it was found until something says what
it is.

**A person says what an undecided file is**, one file or thousands at once. The registry
names, for each broad class, the kinds that can be said of it: a picture can be a cover,
a photograph, a scan or a document, and no person can say it is an audiobook. What they
said is recorded on the acquisition with who said it and when, answers the finding in
their name, and is read before any other evidence whenever the file is looked at again:
when its directory changes, when its documents are read again, when it is moved, when
its bytes are replaced (§4.9) and when everything is placed again from nothing. Placement
then places the file as it places any other.

Saying a kind of many files is work like any stage's: what is done and what is left is
recorded per file, so an interruption loses nothing and repeats nothing. It proceeds in
rounds with a budget, between which files that have just arrived are adopted, identified
and placed. Each file ends added, or refused with a reason and its finding still open.
A file is being said to be one thing at a time. A person may stop the rest; what was
added stays, and the files not reached stay undecided.

A member's correction outranks whatever evidence decided (§6.2). Normalization's
standard format is looked up by the broad class, which the bytes decide and which
does not change when the category is corrected.

### 6.4 Music

#### Structure

| Level | Instance | Relation |
| --- | --- | --- |
| Work | the composition | — |
| Expression | the recording | realizes the work (LRM-R2) |
| Track manifestation | the track as released | embodies the recording; part of a medium (LRM-R26), positioned |
| Medium manifestation | one disc or side | part of the release (LRM-R26), positioned; embodies the album's aggregating expression |
| Release manifestation | the release | embodies the album's aggregating expression |
| Digital item | the track's file | carries the track manifestation |

The release is an aggregating work whose expression aggregates the track
recordings through LRM-R25 (spec-01 §5.3). Order lives on the whole-part
relations: a medium's position within the release and a track's position within
its medium, each as the arrangement integer of spec-01 §12.1, taken from the
release's medium and track positions. Placement does not set an arrangement on
the aggregation; the order is the whole-part positions, and a second copy of it
could only drift from the first.

Placement does not match works or recordings across releases. The same song on
an album and on a compilation is two works and two recordings after placement,
until matching (spec-05) or a person links them.

#### Grouping tracks into a release

A track's release is decided by its grouping key:

1. Where the track carries an external release identifier, such as a
   MusicBrainz release identifier, the key is that identifier.
2. Otherwise, where it carries an album title and an album artist, the key is
   the album title, album artist, release date and total disc count, compared
   exactly. A missing field is a value of its own: it equals another missing
   field and nothing else, so a track lacking a date and a track bearing one are
   placed in different releases.
3. Otherwise, where it carries an album title and was found in a directory of
   the inbox or of a library root, the key is that root, the directory and the
   album title. The inbox's own directory, and a root's own, hold files with
   nothing in common and are no evidence of a release.
4. Any other track is a release of its own.

The key depends only on the track's own evidence, never on which tracks arrived
first, so placing the same files in any order yields the same releases.
Untagged files — a plain WAV rip carries no album evidence at all — each become
a release of their own, and a track whose date is missing where its siblings'
are present is split from them. A split release is corrected by joining it,
whereas two releases wrongly merged must first be noticed.

A track alone on a release of its own is moved to the release its evidence
names. Where that release does not exist, the track's own becomes it. Where it
does, the track takes its place there, what was recorded of the emptied release
— who issued it, the cover it is linked to — is recorded of the one it joined,
and the emptied release is recycled. A track whose place there is taken stays
where it is.

Files settle one at a time, so a release arrives piecemeal, and placement joins
a track to the release already holding its key. The key is recorded by ingest,
outside the catalog, and is unique: two tracks with one key placed at the same
moment cannot create two releases, and a member's renaming of the release does
not change which tracks join it.

Placement does not guess. A track whose own evidence names two different
releases — two differing external release identifiers, as a file tagged by two
taggers can carry — and a track whose medium and track position are already
taken in its release by a holding that still has its file (§4.9), are each
recorded as a finding and left unplaced until a person decides. Where a track carries an external release identifier its tags
are not compared with other tracks' for this, since whether they disagree would
depend on which track was placed first.

#### Credits

Placement records who each track's tags credit, as the tags say it: the track's
artists as credits on the track's work, and its album artists as credits on the
release's aggregating work. The names are each value of `artists` where the
track carries it, and otherwise of `artist`; for album artists, of
`album_artist`. A tag holding several values — joined with `;`, or repeated —
is a credit for each, in order. A credit carries the name in Unicode normal
form C, the MusicBrainz artist identifier where one is tagged, and automatic
provenance, so a member's correction outranks it and survives placement running
again (§6.2).

Identifiers are paired with names by position — `musicbrainz_artistid` with the
artists, `musicbrainz_albumartistid` with the album artists — and only where the
two hold the same number of values. Where they do not, no credit of that kind
carries an identifier: taggers write a display string such as "A & B" in
`artist` beside one identifier per artist, and pairing them any other way would
give a credit another artist's identifier.

A credit is not an agent. It is what the release says, LRM's statement of
responsibility. But every credit names an agent from the moment it is placed:
an artist who has made a record can be starred, rated and browsed whether or
not a music database knows of them, and a small artist is not made to wait on
one.

Placement links each credit to an artist (spec-01 §3.1), creating it where
none exists, in placement's own transaction:

- A credit carrying a MusicBrainz artist identifier names the one artist for
  that identifier.
- A credit carrying none names the one artist for its name, compared in Unicode
  normal form C. Two credits of the same name with no identifier are the same
  artist, on whatever release they appear.
- An artist for an identifier and an artist for a name are never the same
  artist by placement, even where the names agree; matching (spec-05) or a
  person links them.

The identifier or name is the artist's key, recorded by ingest and unique, as a
release key is, so two tracks placed at once create one artist. The artist is
created with the credit's name as a nomen, and the identifier as a nomen in the
MusicBrainz scheme where there is one; it is credited as creator of the
credit's work (LRM-R5).

Whether an artist is a person or a collective agent is known music data, and
an artist carrying a MusicBrainz identifier is narrowed from it. A scheduled
stage after placement, and never inside placement's transaction, asks
MusicBrainz for the artist's type:

| MusicBrainz type | Artist |
| --- | --- |
| Person | narrowed to a person |
| Group, Orchestra, Choir | narrowed to a collective agent |
| Character, Other | stays an artist |

Narrowing keeps the artist's identifier and everything recorded against it
(spec-01 §3.1). A request sends MusicBrainz the artist identifier and nothing
else, at no more than one request a second, with a User-Agent carrying the
contact the deployment is configured with; a deployment configured with none
does not run the stage, says so, and leaves its artists as artists.

An artist with no identifier stays an artist until matching (spec-05) or a
person says what it is. A lookup MusicBrainz answers with not-found is a
finding against the identifier; one it cannot answer is a transient failure,
tried again on the stage's next pass, and after three is a finding (§9).

The stage names an artist for every credit that has none, by the rule
placement follows, before it asks MusicBrainz anything. A credit acquires an
artist wherever it was placed, and a catalog holding credits from before this
was required does not stay half-named.

#### Label and carrier

Placement records who issued the release and what each medium was issued on, as
the tags say them.

The label is the agent that created the release (spec-01 Annex A §A.1). It is
the value of the first of `label`, `publisher` and `organization` the track
carries, in Unicode normal form C, and it is related to the release
manifestation by an association refining LRM-R7 (spec-01 §6.3), with automatic
provenance. The label is a collective agent, created where none exists for the
name: two releases naming one label name one agent. Its name is its key,
recorded by ingest and unique as an artist's is, and kept apart from the artist
keys, so a label and an artist sharing a name are two agents until matching
(spec-05) or a person says they are one. Every track of a release names its
label, and the relation is written once.

The carrier is LRM's category of carrier, recorded on the medium manifestation
the track is on, under a categorization scheme of its own (spec-01 §3.3): the
value of `media` as stated, such as `CD` or `12" Vinyl`. The first track of a
medium to state one records it; a medium is one carrier.

A track stating neither records neither. Nothing is inferred from the format of
the file: a FLAC rip is not evidence of a CD.

#### A release in one file

A release ripped to a single file with a cue sheet beside it is one digital item
carrying the release manifestation. Its tracks are still track manifestations,
positioned within their medium as above, but no digital item carries them. Each
track's extent within the file is a temporal address on the release
manifestation, taken from the cue sheet and linked to its track manifestation by
an association refining LRM-R1. Analysing a track reads that extent of the
release's file.

### 6.5 Film and television

Per Annex A §A.2–A.3. A container is not demultiplexed (spec-01 §5.3). Its
content streams (§5.2) are placed as expressions by what distinguishes them:

| Streams | Placed as |
| --- | --- |
| differing only in channel layout or encoding — a 5.1 mix and its stereo downmix in one language | one expression |
| in different languages, spoken or subtitled | parallel expressions of the film |
| marked by the container as commentary | an expression of a work of its own, the commentary, embodied in the same manifestation as an augmentation (spec-01 §5.3) |

The work and the manifestation are named by the title. An expression is named by
the title and the language of its stream, where the container states one. A
commentary is named the same way, as the commentary of that title.

Placement creates a `track` address (spec-01 §8.3) for each content stream,
whichever expression it belongs to, so a 5.1 mix and its downmix are told apart
wherever analysis needs them to be. The address identifies its stream by kind,
language, disposition and channel count, with an ordinal among streams alike in
all four. It never identifies a stream by its index in the container, its codec,
or the name its codec gives the channel layout: normalization may reorder
streams and re-encode them, a layout one codec calls `5.1(side)` another calls
`5.1` and PCM leaves unnamed, and the address must still name the same stream
afterwards. Nor does the default flag enter into it, since a muxer sets it
freely.

**An extra is a work of its own**, and is linked to what it came with by an association
refining LRM-R1, `extra-of`. A film's extra is linked to the film in the directory its
own directory of extras lies in. A series' extra is linked to the series of the
episodes there, or in the nearest directory above that holds any. It takes no position
in the series. Where the directory holds more than one film or series, the extra is
linked to none and a finding says so. The link is made whichever of the two is placed
first, and once files moved within a library root leave one film or series there.

An extra linked to something held is listed on that film's or series' page and in no
browse listing. One linked to nothing is listed among the holdings, as an extra.

### 6.6 Photographs and home video

One work, one expression, one manifestation, one digital item (Annex A §A.4,
§A.7).

### 6.7 Scans

A scan is placed as a manifestation of a work and expression of its own.
Placement cannot tell from the bytes that two scans are of one object: the scans
differ in digest, and nothing here computes a perceptual hash. That two scans are
of one object is a member's decision: the member raises the pair as a
deduplication candidate and decides it as *same expression* (spec-03 §8.3).
Resolving it moves the second scan's manifestation under the first scan's
expression and recycles whichever of the work and expression the second scan
was placed under are left holding nothing. One work remains, which is spec-01 conformance
criterion 10's outcome.

### 6.8 Documents and ebooks

Per Annex A §A.6.

### 6.9 Audiobooks, podcast episodes, comics and games

Four categories the bytes alone do not distinguish from their neighbours. Each
takes the structure its content has, and none is a special case of the placement
transaction (§6.1).

**Audiobook.** A narration is a new rendering of the same material, which §6.4's
test of spec-01 makes an expression rather than a work — the same treatment as a
translation. The author is credited on the work and the narrator on the
expression, and the edition as published is the manifestation. Chapters become
temporal addresses (spec-01 §8.3) on that manifestation, taken from the
container where it carries them, so that a chapter is a region of the reading
rather than a holding of its own.

Where an audiobook arrives as several files, they are parts of one digital item
and carry a part sequence (spec-01 §12.1), not tracks of a release: nothing was
released as a track, and treating them as one would put a reading's arbitrary
file split into the catalog as though it were arrangement.

Which reading a file is part of is decided by the first of these that applies:

1. Where the file carries a book title, the reading is the one of that title,
   compared trimmed and without case, wherever its files lie.
2. Where it carries none and lies in a folder in which a file without a book title has
   part number 0 or 1, the folder is the reading, and names it. The root and the
   folder's whole path say which folder, so two folders of one name are two readings,
   and the inbox is a place of its own. Files in the folder that carry a book title are
   not part of it. A folder that is a reading already stays one whatever becomes of its
   first part, and a file that arrives there without a book title is part of it
   whatever its number.
3. Where the folder is not a reading by that rule, each file in it without a book title
   is a reading of its own, named by its title tag or its file name. The parts of a
   reading are numbered from its first. Names without numbers say no order, and numbers
   that begin elsewhere are as likely a shelf's, each on a whole reading. A reading
   wrongly split is corrected by joining it, whereas readings wrongly merged must first
   be noticed. A folder that holds only later parts of a reading therefore gives a
   reading for each file.
4. Where it lies directly in a root or the inbox, which hold files with nothing in
   common, the reading is the one of its title tag or file name.

A part number is the file's sequence tag, or else the number in its name: the one the
name begins with, or else the last one in it. A run of more than six digits is no part
number.

A file that carries a book title takes its sequence tag as its part sequence. In a folder
that is the reading, a part takes its part number, and the files without one follow the
numbered ones in the order of their names. Where two files of the folder have the same
number, as where each disc is numbered from one, the numbers do not say the order, and
every part takes its place in the order of the names. Names are ordered with the numbers
in them compared as numbers, so part 2 comes before part 10. A part whose place is
held by another that still has its file follows the last part. No part displaces
another, since the two would otherwise be one part and one of them never heard.

A folder for each disc is a reading for each folder. No registry says which folder names
are a disc's.

A reading a folder names stays that reading when its folder is moved: a file that
arrives where its parts now lie is part of it, and a file that arrives in the folder they
left is not. The same holds of a file that is a reading of its own.

**Podcast episode.** A podcast is a serial work (spec-01 §5.4) and each episode
is a work of its own, connected to it by LRM-R21 and positioned at manifestation
level — the television shape of Annex A §A.3, for the same reason. Placement
takes the feed's identifier for the serial and the item's for the episode where
the holding carries them.

**Comic issue.** A series is a serial work; an issue is a work of its own,
positioned within the series at manifestation level. A `.cbz` is one digital
item carrying the issue manifestation, and a page is a `page` selector on it
(§5.3). A trade paperback collecting issues is an aggregate (spec-01 §5.3) and
MUST NOT be given a whole-part relation to the issues' works.

**Video game.** The game is the work, and two dumps of it are two expressions of
that work — the relation a live recording and a studio recording of one song
stand in. A regional release carrying a translated script is a parallel
expression by §6.4's test; a revision differing only in defects is a second
expression too, because it is a different combination of signs and nothing about
it is the same realization.

**Placement does not group them.** A dump carries no embedded tags, §4.5 forbids
consulting its name, and spec-01 §4.3's identifiers are not in the bytes either,
so nothing at placement can know two dumps are of one game. Each is placed as a
work of its own, and the two are brought together afterwards by the *same work*
decision of spec-03 §8.3, reached through matching (spec-05 §9.5's digest
registries) or by a person. That decision moves the expressions under one work
and recycles the emptied one.

*Same work* and not *same expression*, which is the level below it. Two dumps
have different bytes, and a household that merges them into one expression
asserts the two realize one combination of signs — a claim about content that
nothing has established. *Same work* asserts only that they are the same game,
which is what the evidence supports. A person who knows two dumps are of one
release may go on to decide *same expression* for them; the reverse, splitting an
expression back apart, is not a decision spec-03 §8.3 offers.

Normalization re-encodes none of these. A package and a software holding have no
standard format in the registry, and §7 therefore adopts each as its own master.

### 6.10 Idempotency

The acquisition record carries the placement once made. Placement over a placed
acquisition changes nothing.

---

## 7. Normalization

Normalization runs once placement is complete, and is governed by spec-03 §4.

An asset whose essence is lossy, unknown or not applicable (§5.2) is adopted as
its own master: it takes the Normalized role and nothing is re-encoded. So is a
lossless asset of a broad class for which the registry names no standard format
(spec-01 §17).

The Normalized role is held by one asset per digital item, or per part where a
digital item is realized by parts. When the registry's standard format for a
class changes, the lossless holdings of that class are normalized again and the
new master takes the role. A previous normalized asset that is not also the
Acquired asset is recycled, as spec-03 §3.3 permits for a copy regenerable from
the original. A previous master that is the Acquired asset — adopted while no
standard format was named — gives up the Normalized role and keeps the Acquired
role.

---

## 8. Analysis

### 8.1 What analysis runs over, reads and targets

Analysis of a whole manifestation runs over the manifestation; analysis of one
stream runs over that stream's `track` address (§6.5). That is the derivation's
input (spec-02 §4.1). Re-analysing after a master is replaced therefore
supersedes the earlier results for the same manifestation or stream rather than
leaving both standing, and the French and English audio of one container are
never taken for re-runs of each other.

It reads the normalized master of one digital item carrying the manifestation:
the manifestation's analysis source, which ingest records and which is the
earliest placed digital item until a member names another. The asset read is
recorded in the derivation's parameters, and naming a different source makes the
manifestation due for analysis again.

**A master in a library root is analysed from its sound, which a storage service
sends (spec-11 §5.4), and is never read there by the deployment.** Its analysis is
queued once the sound has arrived, at any hour, and waits while no storage service
serves its root. The asset recorded as read is the master.

A derived annotation targets its input or an address on it. Two manifestations
of one expression — a remaster, a second scan — differ in timing and in pixels,
and a measurement of one is not a measurement of the other. spec-02 §3.3's
association between an authored annotation on an expression and the derived
regions covering it spans the manifestations embodying that expression.

### 8.2 Tools

Each analysing component is a deriving tool in spec-02's sense. Two run, side by
side, in one analysing service apart from the deployment, the sidecar:

| Tool | Named | Provides |
| --- | --- | --- |
| **Native** | `pluteus-native` | Level and loudness, short-time Fourier and mel spectra, MFCC, chroma from the short-time spectrum |
| **Sidecar** | `pluteus-sidecar` | Constant-Q chroma and the key and mode built on it, beat and onset tracking, acoustic fingerprinting |

They are different tools, so neither supersedes the other (spec-02 §5.2), and
each has a version of its own: a new version of one makes nothing due for the
other. Where both compute a measurement of the same name, both results stand, and
which one a vector uses is the assembling component's choice (spec-02 §6.3). One
tool reaching parity with another for a measurement is established by comparing
their stored bodies over the same holdings, never by assuming it.

### 8.3 The tool contract

Every tool, whatever it runs on, meets the same contract.

- **Description.** A service answers what tools it runs — each one's name and
  version (spec-02 §4.2) — and its wire schema version, without analysing
  anything.
- **One input per request.** A request is for one input and names the tools to run
  over it, which are the ones the input is due for. The service decodes the input
  once for all of them and holds no queue of its own. Concurrency is the stage's
  (§3).
- **An answer for each tool.** A response answers for every tool asked for, with
  its measurements or with why it could not measure the input. A tool that could
  not is a permanent failure of that tool alone (§9), and what the others
  measured is recorded.
- **Any length.** A tool reads a recording in pieces of a fixed length, so the
  memory an analysis takes does not grow with the recording. What it returns is
  still of the whole recording.
- **Named values.** A tool returns measurements by name (spec-02 §6.1) and never
  a positional vector. The response carries its wire schema version, and a
  response whose schema version the deployment does not know is refused.
- **Raw values.** A tool returns values as it computed them (spec-02 §7).
  Normalization and weighting happen after, from the stored body.
- **Read only.** A tool reads the asset and writes nothing: not to storage, not
  to the catalog. The sidecar holds no database credentials and mounts primary
  storage and every library root read-only.

### 8.4 Re-derivation

The deployment asks each tool for its description on a schedule. A version it
has not recorded makes every manifestation analysed at an earlier version due
for re-analysis — spec-02 §4.2's query — before anything has been analysed at the
new version. Re-analysis reads the normalized master again, or its sound sent again
(§8.1), and never re-acquires anything. The earlier results stand, superseded, until
the household deletes them (spec-02 §5.2).

---

## 9. Failure

A stage that cannot complete records why, as a finding a person can see. It does
not skip the item silently, and it does not retry indefinitely.

| Failure | Examples | Handling |
| --- | --- | --- |
| **Permanent** | Undecodable bytes, a file too short to analyse, an unsupported codec | Recorded, not retried |
| **Transient** | A timeout, a tool unavailable, resources exhausted | Retried a bounded number of times with backoff; exhaustion is recorded as a failure |

A failure is recorded against what the stage was working on:

| Stage | Recorded against |
| --- | --- |
| Acquire, identify, play through, place | the acquisition record, which exists from the first step of §4.3, so an unreadable inbox file has one |
| Normalize | the digital item; for an artefact made to present it (spec-10 §11.6), the subject, the profile and the ordinal, with the tool that makes the profile and its version |
| Analyse | the input, the tool and the tool's version |

The query for due work excludes anything with a recorded failure at the stage's
current tool version. A failure stops being recorded, and the item becomes due
again, only when:

- a person clears it, asking for it to be tried again, or
- the tool's version changes (§8.4).

A retry that eventually succeeds leaves the record of its failed attempts in
place.

**A person can set a finding aside, accepting what it concerns as it is.** Who did
so and when is recorded. Setting aside is not clearing: the failure stays recorded,
so the item does not become due, and no pass records the finding a second time. A
person can reopen it, which is recorded in the same way. Asking for a group of
findings to be tried again leaves out those set aside, and a finding recorded later
for the same cause is open.

**One file does not hold up the rest.** Where placing a file raises an error, the pass
places every other file that is due and then fails with that error.

**Work is interrupted only when the process doing it has ended.** How long it has
taken is not evidence of that: a long film takes longer to analyse than a short
one. An interruption is recorded against the job as an error, and the job runs
again where its attempts allow.

**A finding that a file could not be decoded says what its bytes show.** A media
reader refuses a download cut short, a web page saved under a track's name and a
damaged file in the same words, and which of them a file is decides what a person
does about it. The finding carries the name PRONOM gives the format the content
matches, where one does; the file's size and its first bytes; how many of its
bytes lie in stretches holding only zeros, which is what a download that never
finished leaves, those that pad a tag at its head left out; and where its data starts
and stops. The bytes are read and never interpreted beyond their signature (§11) and
the size such a tag states. A file is examined once, since the same bytes show the
same thing on every pass.

**A program is a finding of its own, and is never taken in.** A file is one where its
bytes match a program's format and are not text, or where its name ends as a
program's or a script's does. This is decided before a companion's name is believed.
One under a name a film, a recording, a picture, a subtitle or a document has is a
finding of another kind: the file is not what it says it is.

---

## 10. Conformance

1. A file placed in the inbox is moved into primary storage and gains an
   acquisition record; once placed, it is an asset whose identifier is the
   acquisition's and whose nomen is the name it arrived under.
2. A file whose size or modification time changed within the settle interval is
   not acquired.
3. Operating-system metadata, partial downloads under a temporary name, and
   symbolic links are never acquired and never removed, and are reported; a file
   with more than one hard link is copied, not renamed.
4. An interruption at any step of §4.3 is completed by the next pass without
   losing the bytes and without a second acquisition; a record whose file left
   the inbox before it moved is recorded as a finding; no two acquisitions in
   progress hold one inbox path.
5. A file dropped again while its holding is live is removed from the inbox and
   not acquired again; dropped after its holding was recycled or purged, it is a
   new acquisition.
6. An asset's location does not change when the holding is renamed or re-placed.
7. A companion is recognized before a category is decided: a cover image is
   never categorized as a photograph, nor lyrics as a document.
8. A directory's media are placed only once every file in the directory is
   settled and identified.
9. A companion is linked to what its directory's files were placed as, whichever
   arrives first; lyrics, a metadata sidecar and a subtitle named after a file
   link to what was placed from that file; a companion whose directory produced
   more than one release is not linked and is recorded as a finding. A metadata
   sidecar is never catalogued as a document, and never makes a directory
   produce a second release. A file whose extension carries more than one thing
   is the companion kind its first bytes say it is, and an XML file whose root
   element the registry does not name is no companion at all.
10. Removing a companion does not remove the described holding's normalized
    master.
11. Placement writes a holding's work, expression, manifestation, digital item
    and asset in one transaction, and no asset exists without its digital item.
12. Names and categories placement writes from evidence carry automatic provenance; a
    member's correction outranks them and survives placement running again.
13. Two tracks of one release are placed as track manifestations positioned
    within a medium, which is positioned within the release; the aggregation
    carries no arrangement. Each value of a track's artist tag is a credit on
    the track's work, and each value of its album artist tag a credit on the
    release's work, with automatic provenance.
14. The same files placed in any order yield the same releases; a missing field
    equals only another missing field; a track arriving after its release was
    placed joins it. Tracks that name an album and no album artist are one
    release where the album and the directory are the same, whoever their
    artists are, and are not grouped where they were found in the inbox's or
    the root's own directory.
15. Two concurrent placements of tracks with one grouping key create one release.
16. A track whose own evidence carries two different release identifiers, or
    whose position is already taken in its release by a holding that still has
    its file, is recorded as a finding and not placed.
17. A release in one file with a cue sheet is one digital item carrying the
    release manifestation, and each track is a track manifestation located by a
    temporal address on it.
18. In a multi-stream container, streams differing only in channel layout or
    encoding are one expression, streams in different languages are parallel
    expressions, and a commentary stream is an expression of a work of its own.
    A stream's language is in the name of its expression, and in no name of a
    work or a manifestation.
19. Every content stream has a `track` address that names the same stream after
    normalization reorders or re-encodes the container's streams.
20. Essence counts content streams only; a file with a lossy content stream is
    lossy; a file with no content streams is not applicable; a file with no
    streams takes its essence from its format; unknown and not applicable are
    recorded as such and never re-encoded.
21. Per-stream analysis runs over the stream's `track` address and
    whole-manifestation analysis over the manifestation; analysis reads the
    normalized master of the analysis source and records which asset it read.
22. The native and sidecar tools' measurements of one input both stand, each
    naming its own tool and version.
23. A tool response carrying a positional vector, or a schema version the
    deployment does not know, is refused.
24. A tool reporting a new version makes the inputs it analysed earlier due for
    re-analysis before any has been analysed at the new version.
25. A permanent failure is recorded and excluded from due work until a person
    clears it or the tool's version changes; a transient failure is retried a
    bounded number of times and its exhaustion is recorded.
26. Failures are recorded against the acquisition record for acquisition,
    identification and placement, against the digital item for normalization,
    and against the input, tool and version for analysis.
27. Emptying the job queue loses no work: the stages find everything unfinished
    from recorded state.
28. One asset per digital item, or per part, holds the Normalized role; changing
    a class's standard format recycles a previous copy, and takes the role from a
    previous master that is the Acquired asset without recycling it.
29. Resolving two scans as the same expression leaves one work, and recycles
    the work and expression the second scan was placed under where they are left
    holding nothing.
30. Every catalog write ingest makes is attributed to the System principal.
31. The sidecar holds no database credentials and cannot write to primary
    storage or to a library root.
32. Every credit names an artist once placed, credited as creator of the
    credit's work: one per MusicBrainz artist identifier, and one per name for
    credits with none, never one artist for both an identifier and a name.
    An artist with an identifier is narrowed to a person for type Person and a
    collective agent for Group, Orchestra or Choir, and stays an artist for
    Character or Other.
33. No lookup runs inside placement's transaction or sends anything but an
    artist identifier; a deployment configured with no contact runs none.
34. A photographic edit sidecar, a `.info.json` and a `gamelist.xml` are
    companions and are never placed as documents.
35. A metadata document the registry names inside a container is read at
    identification as an embedded tag, is not a companion, and does not make its
    container produce a second holding; a document the registry does not name is
    content.
36. A comic archive is one digital item, its pages are `page` selectors on it,
    and no page is acquired as a holding of its own.
37. A software holding takes its essence from its format, is adopted as its own
    master, and is never re-encoded.
38. A narration is placed as an expression of the text with the narrator
    credited on it; an audiobook in several files is one digital item with a
    part sequence, not a release of tracks.
39. A podcast episode is a work positioned within its serial work at
    manifestation level, and a comic issue likewise within its series.
40. Two dumps of one game are each placed as a work of their own, because nothing
    in the bytes groups them, and the *same work* decision of spec-03 §8.3 leaves
    them as two expressions of one work.
41. A file in a library root is adopted where it lies: it gains an acquisition
    record and, once placed, an asset whose location is its own path. Nothing in
    a root is created, renamed, moved, rewritten or removed by any stage, by
    purge, by a duplicate decision or by a discard. A file larger than its sample
    is placed without having been read whole.
42. Everything derived from an adopted file, its normalized master among them, is
    written to primary storage.
43. A pass over a library root, primary storage or the inbox whose mount sentinel
    is absent stops, names the root, and records nothing about what it holds.
44. A file replaced at a recorded path in a library root is acquired anew and
    placed from its own bytes; the asset recorded there is recycled, with its
    normalized copy and what was derived from it, before the new file is placed.
45. A file moved or renamed within the mounted roots with its bytes unchanged
    keeps its asset, and only its location changes, whether or not it had a digest
    when it moved.
46. A file gone from every mounted root is recorded as removed, not as
    unreadable, and its holding stays in the catalog; a file found again at that
    path with its recorded size and modification time resolves the removal.
47. A new file that placement's evidence puts at the position of a holding whose
    file was removed or replaced — a companion of the same kind at that
    companion's path, or, for a holding with no position, alone in the directory
    that holding's file was found in — becomes that holding's asset. The holding keeps its names, ratings, resume positions and authored
    annotations; its probe, extent, stream addresses and analysis are read from
    the new file; the old asset is recycled and the removal resolved.
48. A file removed from a library root before it was placed leaves nothing in
    the catalog, and the findings about it are resolved.
49. A playlist and a rip log are companions, are linked to the release placed
    from their directory, and are never reported as undecodable.
50. A finding that a file could not be decoded carries the format its content
    matches, its size, its first bytes, how much of it is empty and where its
    data starts and stops; the file is examined for them once however many
    passes look at it.
51. A recording that plays for more than a second less than its file states is a
    finding carrying both lengths; one that plays for its stated length is not,
    and neither is one whose length is only an estimate from its size. Each is
    played through once.
52. A compressed recording that states no length and holds a stretch of zeros is a
    finding; one whose only such stretch is the padding of the tag at its head is
    not.
53. A finding from playing a file through is resolved when that file is replaced or
    a later file takes its holding's place, and the new file is played through. A
    file that is not the one on record has no length recorded of it.
54. A FLAC whose last block is too long to state its length, and which holds all of
    its sound after it, is a finding that its sound is misplaced, carrying where the
    sound begins, and is not one that any is missing. One that has lost some of its
    sound as well is a finding that it is.
55. One episode's metadata document says nothing of the other episodes in its
    directory, and an album's title is read as the title of no file beside it. A
    document that speaks for a file and cannot be read is a finding naming it, and
    the file waits for it.
56. A plain text file is never a video, whatever its length. One lying with a video is
    a description and not a document, and does not stop a document beside the
    video from speaking for it.
57. A program is a finding and is not taken in, and one under a media file's name is a
    finding that says so, a companion's name among them.
58. A video in a library root is decided by the root's name where no directory nearer it
    decides. A sample, and a numbered episode among films, are decided by nothing.
59. An extra is placed as a work linked to its film or series, whichever is placed first,
    and is no episode of the series. One beside several films is linked to none and is a
    finding.
60. A document is never a video, whatever pictures it holds.
61. A file whose placing raises an error is not placed, every other file due in the same
    pass is, and the pass fails with that error.
62. A finding set aside carries who set it aside and when, and is not cleared.
    Setting it aside makes nothing due, and neither does reopening it.
63. A file a person said is of a kind is placed as that kind with local provenance, its
    finding is answered in their name, and it is still that kind after the library is
    walked again, a file arrives beside it, its documents are read again, it is moved, or
    its bytes are replaced by others of a class the kind can be said of.
64. A picture a person said is a cover describes every holding without a cover that was
    placed from a file it is named after, whichever is placed first, and no other. Named
    after no file there, it describes the one release its directory produced. Where there
    is no such holding, it is refused and its finding stays open.
65. Saying a kind of many files is resumed after an interruption where it stopped; each
    file ends added or refused with a reason; starting it again while it runs starts
    nothing; stopping it leaves what was added added and the rest undecided.
66. Audiobook files without a book title in one folder are one reading named by the
    folder where one of them has part number 0 or 1, whichever is placed first, and a
    reading each where none has. Two folders of one name are two readings. The parts are
    in order of their numbers, or of their names where the numbers do not say, and every
    part is played. A folder that is a reading is still that reading when it is moved and
    when its first part is gone.

---

## 11. Security considerations

Everything in the inbox and in a library root is untrusted input. Probing,
identification and analysis
parse arbitrary bytes, and parsers of media formats have a long history of
exploitable defects.

The sidecar reads storage read-only and holds no credentials. Probing and
identification SHOULD run with the same isolation. Where they run within the
deployment, as child processes of the application holding its database
credentials, a parser defect reaches everything the deployment can reach. Every
tool SHOULD run with bounded time and memory.

An XML document read from outside — a sidecar, a document inside a container, a
publication's own files — MUST NOT have anything it names opened, and one that
declares an external entity, or a document type by a system identifier, is refused
with the identifier it named. Entity expansion is bounded in depth and the parse in
time. The exception is a document type naming one of the definitions the W3C
publishes for XHTML, which a publication's chapters declare as a matter of form: the
ingest registry lists them, and such a document is read, with nothing it names
fetched.

Resolving credits (§6.4) is the one place ingest reaches outside the
household. Each lookup tells MusicBrainz an artist identifier the household
holds, and so, over a library, which artists it holds. A deployment that must not
disclose that configures no contact, and its credits stay names.

Moving files out of the inbox means the deployment deletes from a directory the
household writes to. It removes an inbox file only once the acquisition record
accounting for it exists (§4.3), and never removes anything it has not acquired.

A library root holds what the household keeps outside the deployment, and other
tools write to it. The deployment writes nothing there (§4.7), and the read-only
mount is what keeps that true when a defect in the deployment, or in a parser it
runs, would otherwise reach the household's library.

---

## 12. References

### 12.1 Normative

- **[spec-01]** *Catalog Data Model*, this system, with Annex A.
- **[spec-02]** *Annotations and Derived Data*, this system.
- **[spec-03]** *Assets, Storage and Preservation*, this system.
- **[spec-06]** *Principals, Auth and Authorization*, this system.
- **[RFC2119]**, **[RFC8174]** as in spec-01 §18.1.

### 12.2 Informative

- **[spec-05]** *Metadata Acquisition and Matching*, this system. It reads the
  companions §4.6 catalogues and the documents §5.1 finds inside a container,
  and resolves what §6.9 leaves to a person.
- **[RIFF]** IBM Corporation and Microsoft Corporation, *Multimedia Programming
  Interface and Data Specifications 1.0*, August 1991: the chunks a WAV file is made
  of, and the sizes §5.4 reads from them.
- **[RFC9639]** *Free Lossless Audio Codec (FLAC)*, IETF, December 2024: the blocks a
  file opens with and the size of the length each states, which §5.4 reads.
- **[PRONOM]** The National Archives (UK) format registry.
- **[MUSICBRAINZ]** MusicBrainz database schema: release, medium, track and
  recording, which §6.4's music structure mirrors.
