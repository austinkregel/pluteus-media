# Assets, Storage and Preservation

**Specification 03**
**Status:** Draft
**Version:** 0.5
**Depends on:** spec-01 (Catalog Data Model), spec-02 (Annotations and Derived Data)
**Obsoletes:** nothing

## Abstract

spec-01 §5.5 defines an asset and §13 states the household's integrity
obligations. This document specifies how those obligations are met: what
normalization may and may not do, how integrity is verified and reported, how
format risk is identified, what is backed up, and how duplicates are found and
resolved.

Its governing principle, from spec-01 §13.4: **recovery cannot be guaranteed;
detection can.** Everything here is built to turn silent loss into a known fact.

---

## 1. Introduction

### 1.1 Scope

- Normalization: what it may change and what it must preserve
- Asset roles and the original/copy relationship
- Integrity verification, scheduling, and reporting
- Format risk identification
- Backup scope
- Deduplication

### 1.2 What this document does not specify

Where bytes physically live and how the ingest pipeline drives normalization
(spec-04). Playback-time transcode negotiation (spec-08). The asset role
vocabulary, which is seed data (spec-01 §7.5, §17).

---

## 2. Conventions

BCP 14 key words per spec-01 §2.

---

## 3. Assets and roles

### 3.1 Structure

spec-01 §5.5 is normative: an asset records one stored byte sequence realizing
one digital item at one location; a digital item may have zero or more assets;
every asset carries a role in one of four classes — acquired, normalized,
redundant, derived.

A copy is an asset. There is no separate copy entity.

### 3.2 What an asset MUST record

| Field | Purpose |
| --- | --- |
| `digital_item` | The holding it realizes (exactly one) |
| `roles` | One or more seed values, within the four classes (spec-01 §5.5) |
| `location` | Where the bytes are, as a storage-layer reference |
| name | A nomen (spec-01 §7), which spec-01 §6.1 requires of every asset. For an acquired asset it is the name the bytes arrived under — evidence of provenance that a location in primary storage does not preserve, since acquisition and normalization file the bytes anew |
| `size` | Octets |
| `digest` | Cryptographic content digest, per §5.1; absent only for a file in a library root not yet read whole |
| `digest_algorithm` | The algorithm producing `digest`, per §5.1; absent where the digest is |
| `format` | Identified format, per §6 |
| `essence` | Lossy, lossless, unknown, or not applicable, per [spec-04] §5.2. Only lossless is ever re-encoded |
| `part_sequence` | Nullable; only for multi-part digital items (spec-01 §12.1) |
| `verified_at` | Last successful verification, nullable |
| `verification_interval` | How often this asset must be verified |

`size`, `digest`, `digest_algorithm` and `format` are read from the bytes, when the
asset is recorded or, for a digest §5.1 lets wait, at its first verification. They
MUST NOT be accepted from the caller. A digest supplied
alongside the bytes is a claim about them; the record is of what was read.

### 3.3 Original and normalized-copy coupling

spec-01 §13.2 couples them: deleting the acquired original MUST delete the
normalized copy, because the copy is then unsupported by anything the household
can prove it held. The one exception is §4.3's discard, where the original was
deliberately replaced by a recompression verified against it; there the
recompression assumes the Acquired role and nothing remains to couple to.

This coupling runs one way only. Deleting a normalized copy MUST NOT delete the
acquired original, and MUST be permitted — a normalized copy is regenerable from
the original by definition.

Where a digital item is realized by parts (spec-01 §5.5), coupling is per part:
an acquired part supports only the normalized copy of the same part.

Where normalization was the identity, one asset carries both roles (spec-01 §5.5)
and there is nothing to couple: the two rules describe the same row.

An acquired original in a library root ([spec-04] §4.7) is coupled to its
normalized copy in primary storage the same way. When the tool maintaining the
root removes or replaces the original, the normalized copy is recycled with the
original's asset, and a replacement is normalized afresh from its own bytes
([spec-04] §4.9).

---

## 4. Normalization

### 4.1 What it is for

Normalization produces the standardized master so that analysis, playback and
preservation do not each depend on the format the household happened to acquire,
and so that one standard path serves many acquisition formats. The standard
format for each media class is a registry (spec-01 §17).

### 4.2 The fidelity rule

spec-01 §13.3 is normative: **normalization MUST NOT reduce fidelity.** Within
that bound it MAY re-encode, so converting a camera raw capture or a lossless
recording in one codec into the standard codec for its media class is
normalization and is accepted.

Re-encoding lossy essence MUST be rejected. Where only a lossy record exists,
that lossy record is already the normalized master, and the same asset carries
both roles. There is no quality to recover and re-encoding only compounds
generation loss.

A lossy rendition made for a client to play is not normalization at all. It is a
transcode under spec-01 §13.6: produced on demand, retained only as a Derived
asset, never backed up.

The excluded case worth naming, because it looks like an improvement: converting
JPEG to PNG loses no visual information, since PNG stores decoded pixels exactly,
but it destroys the ability to reproduce the original file and typically triples
to decuples the size. [JPEG-XL] lossless recompression achieves the actual
intent — bit-exact reversible to the original JPEG, roughly 20% smaller.

### 4.3 Reversibility verification

Reversibility verification applies in exactly one circumstance.

Where a normalization claims to be reversible to its input, and the household
intends to **discard the acquired original** in favour of the recompressed form,
the implementation MUST verify reversibility by reconstructing the original and
comparing its digest before the original is deleted. Deletion MUST NOT proceed
on the codec's claim alone.

Where the original is retained — the default under spec-01 §13.2 — reversibility
verification is unnecessary. The original is right there; a claim about
reconstructing it changes nothing.

The rule therefore reduces to: *verify reversibility if and only if you are
about to rely on it.*

An acquired original in a library root is never discarded. It is not the
deployment's to delete ([spec-04] §4.7), so the discard does not apply to it,
and a recompression of it stays a normalized copy in primary storage.

### 4.4 Format selection

spec-01 §13.6 makes transcoding on-demand and forbids pre-generation, which puts
sustained real-time transcoding on the critical path for playback.

The standardized format is nonetheless chosen for fidelity and longevity, not for
direct-play compatibility. Serving transcodes routinely as a result, and the cost
is accepted at one household's concurrency: the storage decision outlives every
client that exists today, and choosing it to suit them trades a permanent
property for a temporary convenience.

What follows is a capacity obligation rather than a format one. Implementations
SHOULD be able to serve the household's realistic concurrency, and the registry
SHOULD NOT adopt a standard format whose decode alone cannot keep pace with
real-time playback on the deployment's hardware.

---

## 5. Integrity

### 5.1 Digests

Every asset in primary storage MUST carry a cryptographic content digest, recorded
at the time the bytes were written or first read.

An asset in a library root MAY be recorded without one. Its first verification
(§5.3) reads the file whole and records the digest. Until then it takes no part in
§8.2's identical-digest signal, and damage to it cannot be detected.

The digest algorithm MUST be recorded alongside the value, so that an algorithm
change is a migration rather than an ambiguity.

### 5.2 Verification is scheduled, not incidental

Verification MUST be a scheduled operation with recorded outcomes. It MUST NOT
be an operator convention, a manual action, or a side effect of playback.

Each verification attempt MUST record its outcome — verified, mismatched, or
unreadable — with a timestamp, whether it succeeded or not. A verification pass
that fails to run is itself a finding, and is invisible if only successes are
recorded.

Scheduled verification of the files of a library root, and playing its recordings
through ([spec-04] §5.4), are started only within the deployment's **reading hours**,
01:00 to 05:00 in its own time zone unless configured otherwise. Work already queued
when they end is finished. Within them, the assets checked least recently are verified first, and
one never checked before any other. A check a person asks for runs at once, at any
hour. Assets in primary storage are verified at any hour.

**A library file is verified by a storage service ([spec-11]), and never by the
deployment.** A check of one is a request to a service, which reads the file at any
hour; where none is connected the request waits. A file with no digest is given to
a service without a check being scheduled.

**Whether a library file is read again is the household's to choose.** Reading every
library file that has a digest again on its root's interval, to find corruption, is
a setting, and is off unless the household turns it on. While it is off, a library
asset past its interval is still unverified (§5.3), and is not counted among those a
schedule is late for.

### 5.3 Unverified is a reportable state

**An asset whose last successful verification is older than its verification
interval MUST be reported as unverified.** This is spec-01's conformance
criterion 24 and the single most load-bearing requirement in this document.

Unverified is distinct from corrupt. It means the household does not currently
know, which is the state that silently becomes data loss.

An asset that has never been verified MUST be reported as unverified.

Each library root carries a verification interval of its own ([spec-04] §4.7),
which its assets take in place of the interval for their broad class. Verifying
a root reads every byte in it, and the household sets how often that is worth
doing separately from the storage the deployment owns.

The first read of a library file whole is its asset's first verification. For a
file whose sample is all of its bytes ([spec-04] §4.8), that read is adoption's:
the asset is placed with its digest and a verification at the time adoption
recorded the file. A larger file is placed with neither and is reported
unverified until it is read whole. That read records the digest and the
verification together, and only where the file has its recorded size and
modification time both before and after it. The asset's interval runs from its
first verification.

### 5.4 What detection does not do

Detection does not repair. On a digest mismatch the implementation MUST record
the finding and surface it; it MUST NOT overwrite, re-derive, or silently
replace the asset. Recovery is a decision made against the backup copy
(spec-01 §13.5) with a person in the loop. For an asset in a library root it is
made against whatever backs up the root (§7).

In a library root, a file whose digest changed while its size and modification
time did not is a mismatch: the bytes changed without anything writing the file,
which is what corruption looks like. A file whose size or modification time
changed was replaced by whatever maintains the root, and [spec-04] §4.9 acquires
it anew rather than reporting damage. A tool that rewrites a file and then
restores its modification time is indistinguishable from corruption, and the
finding says the file may have been rewritten.

Parity recovery sets remain OPTIONAL and secondary, per spec-01 §13.4. An N%
recovery set recovers up to N% damage and covers neither whole-file loss, nor
drive failure, nor deletion.

### 5.5 Interaction with the storage layer

spec-01 §13.5 notes that conventional RAID has no block checksums, so silent
corruption is neither detected nor repaired and may be propagated into a rebuild.
Application-level verification is what covers that gap.

Where a checksumming filesystem is in use, application-level verification is
redundant at that tier but MUST still be performed on copies that leave it —
notably the backup copy, whose whole purpose is to survive events that take the
primary tier with them.

---

## 6. Format risk

An intact file in a format nothing can decode is lost as thoroughly as a
corrupt one. Format risk is a separate concern from bit-level integrity and MUST
be tracked separately.

Every asset MUST carry an identified format, determined by inspecting the bytes
rather than by trusting a filename extension. A match on the extension alone is
not an identification: such a file, and one no signature recognizes, is recorded
as `UNKNOWN`, which keeps it visible in a report of holdings by format rather
than filed under a format its bytes were never shown to have.

Identification SHOULD resolve to a registry entry rather than a local string, so
that risk assessments published against the registry apply. [PRONOM] is the
established registry; DROID and Siegfried are the identification tools against
it.

Where PRONOM holds no byte signature for a format the household keeps, a
deployment signature supplies one and the identifier is that signature's name
([spec-04] §5.1). The rule above is unchanged by it: the bytes are still what
decides, and a format PRONOM answers for still takes its PUID. What such an entry
forgoes is the published risk assessment, so a format identified this way carries
no decoder-support horizon and a report of holdings by format says so.

Implementations SHOULD be able to report holdings by format, so that "what do we
hold in formats losing decoder support" is answerable.

> **Availability.** No Elixir package performs PRONOM-based identification.
> Siegfried offers a server mode, making this an out-of-process call rather than
> a library dependency. No in-process path exists.

---

## 7. Backup scope

spec-01 §13.7 divides holdings by regenerability, and the division is normative.

**MUST be backed up** — not regenerable from anything the household retains:

- Acquired originals
- Normalized masters and standardized copies
- Authored annotations (spec-02 §3.2)
- Consumption events (spec-01 §11)
- The catalog itself — every entity, relationship, and nomen

**MUST NOT consume backup capacity** — regenerable from a master and a recipe:

- Derived assets: thumbnails, waveform data, sprite sheets, parsed and cropped
  derivatives, retained transcodes (spec-01 §13.6)
- Derived annotations (spec-02 §3.2): machine transcripts, feature values,
  embeddings, computed region boundaries

The catalog belongs in the first list and is easy to omit, because it is not a
media file. It is also the only thing that makes the media files intelligible:
restoring bytes without the catalog restores a directory of unnamed files.

**Acquired originals in a library root** ([spec-04] §4.7) are backed up by
whatever keeps the root — the household's NAS and its own backup — and not by the
deployment, whose backup MUST NOT copy them. The catalog's records of them,
including each asset's root and path, are part of the catalog and are backed up
with it. A normalized master made from such an original is in primary storage
and is backed up as any master is.

---

## 8. Deduplication

### 8.1 Explicit, never implicit

Deduplication MUST be explicit. Identity MUST NOT be derived from content
addressing.

The reason is structural. spec-01 §4.1 requires identifiers to be immutable and
to encode no semantic content, and §5.2 anticipates that a digital item may be
altered after acquisition by added rights statements, annotations, or degradation
of the octet stream. A content-addressed identifier changes when any of those
happen, which is precisely the case the model was built to accommodate.

### 8.2 Three signals, three meanings

| Signal | Detects | Means |
| --- | --- | --- |
| Identical digest (§5.1) | Byte-identical assets | Possibly nothing — see below |
| Perceptual hash | Same content, different bytes | A candidate, never a fact |
| Shared external identifier (spec-01 §4.3) | Same catalogued thing | A candidate; §4.3 explicitly tolerates duplicates |

**Byte identity is not duplication.** The original and the backup copy of one
digital item are byte-identical by design. Two assets sharing a digest are
duplicates only where they realize different digital items, and even then the
household may have deliberate reasons for both.

### 8.3 Resolution is a decision, not a rule

Deduplication MUST produce candidate pairs for a person to resolve. It MUST NOT
merge, delete, or re-point references automatically, with one exception: an agent
a source identifies and an agent known only by the name the files gave it,
carrying exactly the same name, are one agent, and detection decides the pair
*same agent* itself ([spec-05] §10). That decision is changed as any other is.

A candidate is raised by one of §8.2's signals, by matching ([spec-05] §8.5), or
by a member, who MAY propose a pair no signal found — two scans of one letter
differ in every byte. An identical digest or a shared identifier raises nothing
about a half in the recycle bin or purged.

A decision names the level at which the two are one:

| Decision | Means | Resolution |
| --- | --- | --- |
| *same holding* | one digital item | move the assets under one digital item |
| *same manifestation* | one manifestation | move the digital items and items under one manifestation |
| *same expression* | one expression | move the manifestations under one expression |
| *same work* | one work | move the expressions under one work |
| *same agent* | one agent | move every reference to the other agent onto the one kept |
| *distinct* | not the same | recorded, and not asked again |

A candidate matching raises from a resemblance MAY instead propose an association
between the two ([spec-05] §8.5) — that a photograph was taken in a place, where
the evidence supports only somewhere coarser. Such a candidate carries the decision
it proposes and is decided as proposed or as *distinct*, and as nothing else:

| Decision | Means | Resolution |
| --- | --- | --- |
| *place of capture* | the work was made in the place | the association is written as the household's own, and the automatic place of capture it refines is withdrawn |

Accepting one moves nothing and recycles nothing. It records what the household
now asserts, which no later automatic answer overturns ([spec-05] §8.7).

The vocabulary names a level because the decision is only ever about one. Two
scans of a letter are the same expression and remain two manifestations; two
pressings of a record are the same expression and two releases; two files of one
encode are the same holding. Collapsing these into a single "duplicate" decision
would force an implementation to guess which level a person meant, and a wrong
guess destroys a relation rather than a value.

Whichever level is chosen, the resolution moves children under the surviving res
and recycles whichever of the emptied res are left holding nothing. It MUST NOT
purge, and it MUST NOT delete an asset; assets are deleted only by the rules in
§3.3. Because the emptied res are recycled, spec-01 §14.1's window makes the
decision reversible for thirty days.

The person deciding names which half of the pair survives, and the one thing the
two become carries its name. Matching, deciding a pair it equated ([spec-05]
§8.4), keeps the half whose identifier was minted first.

A decision records what it moved, and changing it reverses exactly that — what it
recycled is restored at its original identifiers and what it moved returns —
before the new decision is carried out. Where restoring is refused because
another part holds the position (spec-01 §14.3), changing the decision is refused
for the same reason and the decision stands. A pair already decided is not decided
a second time any other way. A pair matching proposed at a level of sameness MAY be
decided at any level of sameness, or *distinct*: a person who knows matching's
"same recording" is wrong may know the two are the same song.

Undecided pairs of identical bytes MAY be decided together. Holdings of one
digest are one set of copies, however many pairs they make, and the sets whose
copies lie in the same wholes — a season of a series, a release — or else in the
same folders are one place, decided all at once or in part. Each pair is recorded
as a decision of its own, and either all of them are carried out or none. Where a
set was decided in part, or gained a copy, after the person read it, the decision
is refused and names the set.

Keeping one side of a place decides each set *same manifestation*: every file
stays a digital item, and what the other copies were catalogued as is recycled.
It is not *same holding*, since each file adopted as it is holds the Normalized
role itself, and a digital item has one normalized master for each of its parts.
A set holding a companion (spec-04 §4.6) is decided *same expression*, so each
copy goes on describing what it describes.

Deciding some pairs of a set of three or more copies makes the rest one. Each of
those is recorded at the same level as following the decisions that made it one,
and moves nothing. It is not changed by itself, and changing a decision it
follows opens it again. A copy decided *distinct* from one already joined is not
joined by way of another, and its undecided pairs with the joined copies are
decided *distinct*.

Children are every res one level below, so a manifestation's are its digital
items and its items alike. Moving one kind and not the other would leave the res
that was decided away still holding something, and therefore still live — two
rows surviving a decision that says they are one.

A pair of two agents (spec-01 §3.1) is decided *same agent* or *distinct* and at
no other level, and a pair of an agent and a holding is not a pair. An agent has
no children; what it holds is the references naming it, and *same agent* moves
every one of them onto the agent kept: the credits, the works it is a creator
of, the keys placement finds it by (spec-04 §6.4) — so a file carrying either
agent's key arrives under the one kept — the associations it is either side of,
what is written about it, and the stars and ratings given to it. Where a
reference would become one the kept agent already has, the kept agent's stands
and the other's is recorded and removed. The other agent's names are copied onto
the one kept, so a name the files gave it still finds the agent, and the kept
agent is shown by the name it was shown by. The other agent, holding nothing, is
recycled, and the decision is reversed as every other is.

*same agent* is refused, before anything moves, for two agents each carrying an
identifier in a scheme the matching registry gives an agent once whose values
differ, since that source names them as two; for a person and a collective
agent; for keeping an agent known only as an artist over one known to be a
person or a collective agent, since a kind is narrowed and never widened; and
for recycling an agent that is a principal's person, a matching source
([spec-05] §3.1), or the household.

This follows spec-01 §7.5's pattern, where an automatic match and a human
correction are separate rows and the correction wins by preference rather than by
overwriting. A resolved duplicate decision MUST NOT be overturned by a later
automatic detection run.

Where the household decides two holdings are manifestations of one expression —
a second scan of a letter already catalogued — the resolution moves the second's
manifestation under the first's expression, and recycles whichever of the work
and expression the second was placed under are left holding nothing. That is the
*same expression* row above, worked through; every other row behaves the same way
at its own level.

### 8.4 Across media types

The same three signals apply to documents, photographs, and video. Perceptual
hashing is the visual analogue of an audio fingerprint, and near-duplicate
detection over artwork, video frames, and scanned pages is the same operation
with a different hash function. Implementations SHOULD share the mechanism rather
than building one per media type.

---

## 9. Conformance

1. An asset references exactly one digital item and carries at least one role
   within the four classes; an asset carrying both Acquired and Normalized is
   accepted.
2. An asset whose last successful verification exceeds its interval is reported
   as unverified.
3. An asset that has never been verified is reported as unverified.
4. A verification pass that fails to run is distinguishable from one that ran and
   found nothing wrong.
5. A digest mismatch is recorded and surfaced, and does not overwrite or
   re-derive the asset.
6. Normalization that re-encodes lossy essence is rejected; normalization that
   re-encodes lossless essence into the standard codec is accepted.
7. Discarding an acquired original in favour of a reversibly recompressed form is
   rejected unless reconstruction has been verified against the original's digest.
8. Deleting a normalized copy is permitted and leaves the acquired original
   intact; deleting the original removes the normalized copy, except after a §4.3
   discard.
9. Every asset carries a format identified from its bytes, not its filename.
10. Derived assets and derived annotations are excluded from backup; the catalog
    is included.
11. Two byte-identical assets of one digital item are not reported as duplicates.
12. Deduplication produces candidates and never merges automatically, save the
    two agents of one name [spec-05] §10 makes one; a resolved decision survives
    a subsequent detection run.
13. A decision names one of *same holding*, *same manifestation*, *same
    expression*, *same work*, *same agent* or *distinct*, and resolving it moves children under
    the surviving res, recycles only what is left holding nothing, purges
    nothing, and deletes no asset.
14. A pair decided *distinct* is not raised again, by a detection run or by
    matching.
15. A pair of agents decided *same agent* leaves no reference naming the other
    agent, keeps a file carrying either agent's key arriving under the one kept,
    and is reversed exactly; each of its refusals is refused before anything
    moves.
16. An acquired original in a library root is never deleted, discarded or
    rewritten by the deployment; its normalized copy is recycled when the tool
    maintaining the root removes or replaces it.
17. An asset in a library root that has a digest is scheduled for verification on
    its root's interval where corruption checks are on, and is queued only within
    the reading hours; where they are off it is not scheduled.
18. In a library root, a file whose digest changed while its size and
    modification time did not is recorded as a mismatch; one whose size or
    modification time changed is not.
19. The deployment's backup excludes acquired originals in a library root and
    includes the catalog's records of them.
20. A library file adoption read whole is placed with a digest and a verification
    at that time. A larger one is placed with neither, is reported unverified, and
    gains both at its first verification.

---

## 10. Security considerations

Location references disclose storage topology. They are not secrets in the sense
of spec-01 §16, but they are operational detail and SHOULD NOT be exposed on
surfaces reachable outside the household network.

The backup copy is the control against ransomware and deletion (spec-01 §13.5).
That control is only real if the backup is not writable by the same credentials
that reach primary storage; an application that can silently rewrite its own
backups has a copy, not a backup.

A library root is writable by the tools that maintain it and MUST NOT be
writable by the deployment's credentials, for a related reason: what the
household keeps outside the deployment is not the deployment's to damage, and a
defect in the deployment that could write there would reach the library every
other tool the household runs depends on.

---

## 11. References

### 11.1 Normative

- **[spec-01]** *Catalog Data Model*, this system.
- **[spec-02]** *Annotations and Derived Data*, this system.
- **[RFC2119]**, **[RFC8174]**, **[RFC3339]** as in spec-01 §18.1.

### 11.2 Informative

- **[spec-04]** *Ingest and Normalization*, this system. §5.2 decides the
  `essence` value §3.2 requires an asset to record, from the codec and format
  registry spec-01 §17 holds; §7 is when normalization runs over the bytes §4
  governs.
- **[spec-05]** *Metadata Acquisition and Matching*, this system. §8.4 equates
  res through §8.3's vocabulary and raises §8.5's candidates into it.
- **[spec-11]** *Storage Service*, this system. What reads a library file whole.
- **[PRONOM]** The National Archives (UK) format registry.
- **[JPEG-XL]** ISO/IEC 18181.
- **[PREMIS]** Library of Congress, *PREMIS Data Dictionary for Preservation
  Metadata*. Its event and agent model informed §5.2's insistence on recorded
  outcomes; not adopted.
- **[OAIS]** ISO 14721.
