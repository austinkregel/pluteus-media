# Storage Service

**Specification 11**
**Status:** Draft
**Version:** 0.1
**Depends on:** spec-03 (Assets, Storage and Preservation), spec-04 (Ingest and
Normalization), spec-06 (Principals, Auth and Authorization)
**Obsoletes:** nothing

## Abstract

A library root is commonly a share on another machine, and reading a file whole
from there carries every byte of it over the network. This document specifies a
service that runs on that machine, beside the disks, and does the reading that
needs a whole file: how it is found, how it joins, what it is given to read, what
it may send and report, and what the deployment keeps of either. It takes the digest
of a library file (spec-03 §5.1), and sends a file's sound to be analysed (spec-04
§8).

Its governing principle: **the service answers for bytes and for nothing else.**
It learns no name the catalog gives, writes nothing in the library, and reports
only on what it was given.

---

## 1. Introduction

### 1.1 Scope

- What the service is, and what it may touch
- How it finds the deployment, joins it and is refused by it
- The protocol between the two
- Which library files it is given, and in what order
- What makes a report acceptable, and what is recorded of one
- How a file's sound is sent, and how long it is kept

### 1.2 What this document does not specify

When a file already read is due to be read again (spec-03 §5). What a digest is
used for (spec-03 §5.4, §8). The analysing sidecar (spec-04 §8), which is another
service, beside the deployment.

---

## 2. Conventions

BCP 14 key words per spec-01 §2.

---

## 3. The service

A deployment MAY have any number of storage services, or none. It MUST NOT need
one: a file is found, placed, played and represented with no storage service
connected, and a library file nothing has read whole has no digest (spec-03 §5.1)
and no analysis (spec-04 §8.1).

**The deployment does not itself read a library file whole to take its digest.**
A file whose sample is every byte of it (spec-04 §4.8) has its digest from
adoption. Every other library file has it from a storage service. A file recorded
with a digest and no sample is recognized when it moves by its digest (spec-04
§4.9), and adoption reads the candidate whole to compare it.

The service MUST NOT write to, move, rename, copy or remove anything in a library
root, and its mounts of them SHOULD be read-only. What it keeps is one secret
(§4.2), why it last stopped (§5.5) and, while it sends one, the sound copied out of one
file (§5.4). It holds no database credential and no principal's.

### 3.1 Its folders

The service serves folders, and each carries the name of the library root it is
(spec-04 §4.7): the folder named `music` is the root configured as `music`. A
folder whose name is no root's is never read.

A folder is served only while it holds `.pluteus/mount-check`, the sentinel the
root itself carries. The sentinel says that a volume is mounted. It does not say
which, so the name is a claim, and §6.2's comparison is what a wrong one fails.

---

## 4. Joining

### 4.1 Finding the deployment

The service connects to the deployment. The deployment never connects to it, so
the storage server opens no port.

The address is stated in the service's configuration, or is discovered. A stated
address MUST be used where there is one, and discovery is then not attempted.

Discovery is DNS-based service discovery [RFC6763] over multicast DNS [RFC6762].
The service asks for `_pluteus._tcp.local`, and an answer's `url` attribute is the
address. A discovered address MUST be `https`. Where answers name more than one
address, the service MUST use none and name them all.

Multicast DNS does not leave the link it is sent on, and a container on a bridge
network is on a link of its own. Both sides therefore need the host's network: the
service to ask, and an announcer, a second mode of the same program, to answer on
the machine the deployment runs on. The deployment itself announces nothing.

### 4.2 The key

The service makes a secret of 256 bits from a cryptographically secure source when
it first starts, and keeps it. The key it presents to an address is derived from
the secret and that address, so a key given to one address opens nothing at
another.

The key is presented in the `Authorization` header of every request, as a bearer
token [RFC6750]. The deployment MUST store only a digest of it. Its entropy makes
a fast digest sufficient.

The service MUST NOT follow a redirect, and MUST refuse a certificate that does
not verify. An `http` address MAY be stated, and the key is then readable on the
network between the two.

### 4.3 Approval

A key the deployment does not hold becomes a request to join. **A request grants
nothing.** An Administrator approves or refuses it (spec-06 §6.1), and both are
audited (spec-06 §6.6).

Both sides show a code of eight characters derived from the key: the service in
its log, the deployment beside the request. The two are equal where the request is
that service's.

Anyone who reaches the deployment can ask to join, so:

- no more than five requests MAY wait at once, and one more is refused;
- a request whose service has not been heard from for an hour is forgotten.

### 4.4 Revocation

An Administrator revokes an approved service, or refuses one that waits, and
either is final for that key. A revoked key MUST be refused from its next request,
what it had been given is given back at once, and what it recorded stands. The
service joins again by discarding its secret, which makes it another service.

### 4.5 What it may do

A storage service is not a principal and holds no role. Its key is accepted at the
paths of §5 and nowhere else, and no session or app password is accepted there.
What a report causes to be written is the deployment's own maintenance, attributed
to the System principal (spec-06 §6.1).

---

## 5. The protocol

Requests and answers are JSON, except that a part (§5.4) is sent as its bytes.
Refusals are problem details, as spec-07 §4 has them.

| Request | Answer |
| --- | --- |
| `PUT /storage-service` | the service's standing: `waiting` or `approved` |
| `POST /storage-service/claims` | work given to it, each with a lease |
| `POST /storage-service/leases` | the leases it holds, extended |
| `PUT /storage-service/leases/{lease}/parts/{offset}` | that the part was kept |
| `POST /storage-service/leases/{lease}/report` | whether the report was recorded |

`PUT /storage-service` carries the service's `name`, its `version`, the `protocol`
it speaks, which is `2`, the `roots` it serves now and, where it has one, why it last
`stopped` (§5.5). A service sends it when it starts and while it waits. A claim carries
the `protocol` too. At either, another protocol is refused, naming the one spoken.

A key not yet approved is refused 403 at every path but that one, and a revoked key
at every path.

### 5.1 Work

A claim carries the `roots` the service serves now. Each piece of work it is
answered with states its `kind`, its `lease`, the `root`, the `path` within it, and
the `size` and `mtime` the deployment recorded.

| `kind` | What the service does |
| --- | --- |
| `digest` | reads the file whole and reports its digest |
| `audio` | sends the file's sound (§5.4), in what the work's `send` names |

A service given a kind it does not know MUST stop with an error naming it.

### 5.2 Reading

The service resolves the path beneath the root's folder and MUST NOT open anything
outside it, whether by `..`, by an absolute path or through a symbolic link.

It reads only a regular file with the size and modification time stated. It
compares both before reading and after, on the open file and at the path, and where
any differs it reports the file changed. Modification times are whole seconds.

One file is read at a time, at the lowest priority the machine's disks schedule.
Nothing limits its speed otherwise.

### 5.3 Reports

| `outcome` | States |
| --- | --- |
| `read` | the `size`, `mtime`, `sample` (spec-04 §4.8) and SHA-256 `digest` of what was read |
| `sent` | the `size` and `mtime` of the file, and how many bytes of sound were `sent` |
| `changed` | the file is not the one described, or did not stay it |
| `missing` | nothing is at the path |
| `unreadable` | the `error`, as the name of the system's error |
| `unsendable` | the `error`, as what the copying program said, at most 500 printable characters |

`read` answers work of kind `digest`; `sent` and `unsendable` answer `audio`; the
others answer either. A report of another kind than its lease is refused.

### 5.4 Sending sound

| `send` | What is sent |
| --- | --- |
| `file` | the file, byte for byte |
| `matroska`, `mp4`, `mov` | every audio stream of the file, in its order, copied without decoding into that container, and nothing else of the file |

The bytes are sent in parts of at most 16 MiB, in order, each at the offset it begins
at. A part is `application/octet-stream` and carries its SHA-256 in `Content-Digest`
[RFC9530]; one that does not match is refused.

A part begins where the bytes held end, or before. One that begins before replaces
everything held from there on, so a part whose answer was lost is sent again. The
deployment refuses a part beyond the file's own size and 16 MiB for a container.

### 5.5 When the service stops

The deployment is away where it cannot be connected to, where it answers 5xx, and where
the answer is a 404 that is not problem details: that one is a proxy's, which has no
route to the deployment. The service then keeps the leases and the report it holds, says
so in its log, and asks again until it is answered. A service not approved, or one too
many waiting, asks again too.

Any other error stops the service. It MUST first keep when it stopped, as `at`, an
[RFC3339] date and time, and the error, as `because`, one line of at most 500 printable
characters. It sends both as `stopped` whenever it joins, until it stops of another
error. A service told to stop, and one killed, keeps nothing of it.

---

## 6. What the deployment does with it

### 6.1 What is given

A service is given files only of roots it serves, that the deployment has
configured and that are mounted at the deployment. It is given, in order:

1. files a person asked to have checked, and scheduled checks (spec-03 §5.2);
2. files without a digest that may be copies: another file has the same size, and
   its sample is the same or was never taken;
3. every other file without a digest, the earliest adopted first;
4. where none of those is due, one file whose sound is wanted (§6.4): music and
   audiobooks first, then films, then every other.

Files of different sizes are different files, and so are files of one size with
different samples, so the second group is every library file that identical bytes
can be found in.

**A lease is what makes a part or a report acceptable.** It names one file, one kind
of work, one service and a moment it ends, two minutes ahead. The service extends its
leases while it reads and sends. Work under a lease that has not ended is given to no
other.

A service that stops, for whatever reason, stops extending, and what it held is
given out again when its leases end. Nothing it was reading is recorded in part.

### 6.2 What is accepted

Everything a service sends is untrusted input. A part and a report name their work by
its lease alone. They carry no path, no root and no identifier, so there is none to
check.

Either MUST be refused where its lease is not held by the service sending it: one
never given, one given since to another, or one already reported on.

A digest is recorded only where all of these hold:

- the size and modification time reported are those recorded of the file;
- for a file without a digest, the sample reported is the one adoption took;
- the file at its location, as the deployment sees it, still has that size and
  modification time when the report arrives;
- the record of the file has not changed by the time it is written.

The first three together say that the service read the file the deployment adopted:
a folder served under the wrong name fails them.

For a file without a digest, the report records the digest and the asset's first
verification together (spec-03 §5.3). For a file with one, the two digests are
compared, and the outcome is recorded as any verification's is (spec-03 §5.2).

Sound is kept only where all of these hold:

- the size and modification time reported are those recorded of the file;
- the file at its location, as the deployment sees it, still has them when the report
  arrives;
- as many bytes arrived as were reported sent;
- what arrived is that file's sound: for a file sent whole, its size and its sample
  are the recorded ones; for streams copied out, their codecs are those of the
  file's recorded audio streams, in the same order.

### 6.3 What is not recorded

A file not read is not damage, except where the disk itself failed. `unreadable`
with `EIO` is recorded as an unreadable verification (spec-03 §5.2). Every other
outcome, and a report that fails §6.2, is kept beside the file as why it has no
digest or its sound has not arrived, and the work is given out again after a day, or
when a service serving its root next starts.

### 6.4 What is kept of sound

The sound of a library file is wanted while an analysis of it is due (spec-04 §8.4),
and of no other. A file's sound arrives in primary storage, where the analysing
sidecar reads it, and is removed once no analysis of the file is due, whether each
measured it or failed for good.

What has arrived and is not yet removed is held to a limit, 20 GiB unless configured
otherwise. No sound is given out while it is reached; the one file being sent when it
is reached is still kept.

What arrived under a lease is removed when the lease is reported on. Anything else
among the arrivals that no lease or wanted sound accounts for is removed once an hour
has passed since it was written.

---

## 7. What is shown

The settings page shows an Administrator each service that waits, with its code;
each approved service, the folders it serves, whether it is connected, and how many
files it is reading; a revoked service that still asks; when each last stopped of an
error, and which; and the files that could not be read or whose sound could not be
sent, each with why.

A service is connected where it was heard from within three minutes.

A check a person asked for of a library file no connected service serves waits for
one, and is shown waiting.

---

## 8. Conformance

1. A library file is adopted, placed and played with no storage service, and has no
   digest until one reads it.
2. No check of a library file reads it whole in the deployment.
3. A key the deployment has not seen is a request that is given no work and can
   report nothing, until an Administrator approves it.
4. A Member can neither approve nor revoke, and both are audited, refusals included.
5. A revoked key is refused at once and cannot ask again, and its work is given out
   again.
6. A sixth waiting request is refused, and one unheard for an hour is forgotten.
7. The deployment stores no key it could present.
8. A service is given only files of roots it serves that are mounted at the
   deployment.
9. A file asked for is given first, then one that may be a copy, then any other.
10. A file under a lease is given to no other service, and is given again once the
    lease ends.
11. A part or a report on a lease the service does not hold, or of another kind of
    work, is refused and records nothing.
12. A digest is refused where the size, the modification time or the sample is not
    the recorded one, or where the file changed since.
13. A recorded digest and its verification are attributed to the System principal.
14. The service opens nothing outside a folder it serves.
15. The service reports a file that changed while it was read as changed, and never
    a digest of it.
16. The key presented to one address is not the key presented to another.
17. A discovered address that is not `https`, or that is one of several, is not
    used.
18. A storage service's key is accepted at no other path, and nothing else is
    accepted at its paths.
19. Sound is given only once no digest is due, one file at a time, music and
    audiobooks before films and films before the rest.
20. No sound is given while what has arrived reaches its limit.
21. Sound is kept only where the file is still the one recorded and what arrived is
    all of what was sent and is that file's.
22. A part sent again replaces what followed it; one past the end of what is held, or
    beyond what the file could hold, is refused.
23. Sound no analysis is due for is removed, and so is what no lease or wanted sound
    accounts for.
24. Why a service last stopped is recorded when it next joins, and a stop without a
    moment or a reason is refused.
25. A proxy's 404 neither stops the service nor costs it a lease or a report.

---

## 9. Security considerations

An approved service is believed about the digest of a file it was given. One that
lies can make a sound file look damaged, or two files look alike. Neither changes a
file: damage is a finding (spec-03 §5.4) and a likeness is a candidate a person
decides (spec-03 §8.3).

One that sends other sound than the file's, in the same codecs, has that file measured
wrongly. The measurements are derived and are made again from the file (spec-04 §8.4).

A program that parses media reads library files on the storage server. It is given one
open file and an empty environment, and is built without network access, without
decoders beyond those that identify a stream, and with only the containers it copies
between.

An approved service learns the paths, sizes and modification times of library
files. It runs where those files are kept, and could read them there.

Anyone on the network can answer a multicast query. The service then asks to join
the wrong deployment, which is given a key that opens nothing else (§4.2), and
which could have the service report digests of paths it guesses. The service logs
the address it joined, and the right deployment shows no request.

The code guards the approval, not the connection. An Administrator who approves
without comparing it may approve whoever asked at that moment.

The five requests can all be a stranger's, which keeps a new service from joining
while they last. It reaches none already approved.

---

## 10. References

### 10.1 Normative

- **[spec-03]** *Assets, Storage and Preservation*, this system.
- **[spec-04]** *Ingest and Normalization*, this system. §4.7 to §4.9 are the
  library roots and the files recorded in them.
- **[spec-06]** *Principals, Auth and Authorization*, this system.
- **[RFC6750]** Jones, M., Hardt, D., *The OAuth 2.0 Authorization Framework: Bearer
  Token Usage*.
- **[RFC6762]** Cheshire, S., Krochmal, M., *Multicast DNS*.
- **[RFC6763]** Cheshire, S., Krochmal, M., *DNS-Based Service Discovery*.
- **[RFC9530]** Polli, R., Pardue, L., *Digest Fields*.
- **[RFC2119]**, **[RFC8174]**, **[RFC3339]** as in spec-01 §18.1.

### 10.2 Informative

- **[spec-07]** *Wire Protocol*, this system. Problem details.
