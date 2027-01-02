# Household Media Platform — Specifications

A self-hosted media system for one household: catalog, preservation, and
consumption in one application. Music, video, documents, photographs, scanned
correspondence, ebooks, and home recordings — anything the household holds.

**Status:** specification, with an implementation of a basic API; do not use, there is no visual interface yet.

## The specification series

[spec-01](docs/spec-01-catalog-data-model.md) is normative and has no upstream
dependency. Everything else builds on it.

| Spec | Covers | Status |
|---|---|---|
| [01 — Catalog Data Model](docs/spec-01-catalog-data-model.md) | Identifiers, IFLA LRM entities, assets, nomens, addressing, principals, preservation, deletion. 43 conformance criteria. | Draft, amended |
| [01 Annex A — Worked WEMI Mappings](docs/spec-01-annex-a-wemi-mappings.md) | §5–6 applied to seven media classes. Non-normative. | Draft |
| [02 — Annotations and Derived Data](docs/spec-02-annotations-and-derived-data.md) | Bodies attached to §8 addresses. Provenance, model versioning, supersession. The one abstraction spanning audio segments, video scenes, document chunks, OCR words, face tags. | Draft |
| [03 — Assets, Storage and Preservation](docs/spec-03-assets-storage-and-preservation.md) | Normalization, checksum scheduling, format risk, backup scope, dedupe. | Draft |
| [04 — Ingest and Normalization](docs/spec-04-ingest-and-normalization.md) | Acquisition from an inbox, identification, placement per media class, normalization, analysis by native and sidecar tools. Idempotency and resumability. | Draft |
| [05 — Metadata Acquisition and Matching](docs/spec-05-metadata-acquisition-and-matching.md) | Where a scheme's identifier sits in WEMI, and what a match at one level licenses. The holding, a local corpus, a provider. Equality acts; resemblance raises a candidate. 40 conformance criteria; §16 says where the six things it rests on are specified. | Draft |
| [06 — Principals, Auth and Authorization](docs/spec-06-principals-auth-and-authorization.md) | Principals and roles, identity from an OpenID Connect provider, household boundary, per-principal scoping, audit. | Draft |
| [07 — Wire Protocol](docs/spec-07-wire-protocol.md) | Native API, change notification, app passwords, and an OpenSubsonic surface for existing music clients. | Draft |
| [08 — Playback and Transcode Negotiation](docs/spec-08-playback-and-transcode-negotiation.md) | The session, the delivery and the rendition. Declared capability, the path decision, track selection and subtitles, seeking, capacity allocated per principal. 47 conformance criteria; §19 says where the thirteen things it rests on are specified. | Draft |
| [09 — Search, Ranking and Recommendation](docs/spec-09-search-ranking-and-recommendation.md) | The four operations — search, ranking, similarity, recommendation — and which one reads a principal. The terms gate: what a derived body may be computed from, refused at computation rather than filtered afterwards. Regions as the unit of comparison, component sets over a principal's preferences and over an agent, set generation and sequencing, faces, and what may leave the household. 64 conformance criteria; §19 says where the thirteen things it rests on are specified. | Draft |
| [10 — Presentation](docs/spec-10-presentation.md) | The render boundary. Surfaces, absence, names at the point of display, browsing without ranking, presentation profiles, the transport, continuity, correction, and the television client contract. 60 conformance criteria; §19 says where the eight things it rests on are specified. | Draft |
| [10 Annex A — Design Language](docs/spec-10-annex-a-design-language.md) | Tokens, colour, type, space, focus, motion, iconography, components. Heroicons 2.2.0 is the icon base; A.8 gives the construction and reduction rules for the seventeen glyphs drawn on top of it. Normative for the interface; values are a registry. | Draft |
| [11 — Storage Service](docs/spec-11-storage-service.md) | The service that reads library files whole on the machine that holds them: discovery, approval, leases, what a report may record, how a file's sound is sent. 23 conformance criteria. | Draft |

**01, 02, 03 and 06 gate implementation.** No specification carries an open
item; the last four, in spec-01, were closed in favour of the answers recorded
in §6.3, §6.5, §11.2 and §14.2.

## Foundations

**Base model.** IFLA LRM (2024-07), adopted whole — no entity omitted. Work,
expression, manifestation, item, plus a `digital item` extension LRM §5.3
anticipates, and an `asset` at the preservation layer beneath it.

**Three layers, never conflated.** Catalog (what exists and what it is called,
from LRM), preservation (custody and integrity, outside LRM), consumption (what
a person did, outside LRM).

**Names are entities.** There is no title column anywhere. A nomen carries its
own language, script, scheme, assigner, and context of use, and resolution to a
preferred form is a pure function evaluated at the render boundary. A null
assigner means the household's shared vocabulary.

**Regions are addressable.** LRM's smallest unit is a whole entity; typed
selectors address a part of one — a time range, a pixel region, a text quote —
in units natural to the medium, on a basis that survives re-encoding.

**Detection over recovery.** Recovery cannot be guaranteed, so integrity work is
scheduled checksum verification and format-risk identification, with the backup
copy carrying recovery.

**One household, several people.** Every playback is attributable to a
principal, and no principal's consumption is visible to another.

## Implementation

**Pluteus** — one Phoenix application, one PostgreSQL database, Ecto as sole
schema owner. Each specification's conformance criteria are its test suite.

The implementation met spec-01 except criterion 33, and spec-02, spec-03,
spec-04, spec-06 and spec-07 in full, against those documents as they stood
before spec-05 and spec-10 were written. Twenty-four criteria have been added
since, across spec-01, spec-02, spec-03, spec-04, spec-06 and spec-07, and none
of them is met yet. None of spec-08 is built: no rendition is produced, no
session exists, and spec-01 criteria 33 and 40 are unmet because nothing yet
opens a delivery or counts a session's reports. None of spec-09 is built either:
there is no ranker, no similarity, no taste model, and `sonicSimilarity` is not
advertised.

Analysis runs in a Python sidecar in [sidecar/](sidecar/), on an internal network
it shares only with the app, with storage mounted read-only and no database
credentials. It runs two tools over one decode of each recording: `pluteus-native`
for level, loudness and spectrum, and `pluteus-sidecar` for key, rhythm and
fingerprint. The app and the sidecar speak one wire schema and are updated
together.

Library files are fingerprinted by a Go program in
[storage-service/](storage-service/), on the machine that holds their disks. The app
reads one whole for its digest only where the file is 3 MiB or smaller, or where a
file recorded with no sample may have moved. The same program sends the sound of
each file to the app, a video's audio tracks copied out of it without decoding, and
the sidecar measures that copy. Library files are analysed only while it is connected.

Everything runs in containers; [CLAUDE.md](CLAUDE.md) states the working
constraints and the commands.

### Signing in

People sign in through an OpenID Connect provider. The app does not start until it
is that provider's client, in one of two ways:

| Setting | |
|---|---|
| `OIDC_ISSUER` | the provider, `https://aut.hair` in development |
| `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET` | a client made for this deployment, or |
| `OIDC_INITIAL_ACCESS_TOKEN` | a token the app registers its own client with, read only while it holds none |
| `OIDC_CLIENT_KEY` | 32 bytes in base64, encrypting a client the app registered; set outside development |
| `OIDC_SESSION_HOURS` | how long a sign-in lasts, 24 unless set |

In development they go in `.env`, which is not committed. The provider returns a
browser to `<address>/auth/callback` after signing in and
`<address>/auth/signed-out` after signing out; a client made by hand allows both.
Development is reached at `http://localhost:4100` and no other address.

    docker compose run --rm app mix pluteus.oidc.show        # the registered client
    docker compose run --rm app mix pluteus.oidc.register    # register another
    docker compose run --rm app mix pluteus.oidc.deregister  # delete it

The first Administrator is whoever signs in and gives `/onboarding` the one-time
secret the app logs at start.

### Connecting other programs

A program signs in with an app password, made under Account. Each allows one or more of:

| Account | Name | |
|---|---|---|
| Read the library | `read_catalog` | names, credits, pictures, text, findings and changes |
| Play and download | `stream` | the files |
| Plays, stars and playlists | `own_consumption` | that person's own |

Music apps use the address and username shown there, and need all three. Other programs
read JSON from the native API with the app password in a header:

    curl -H "Authorization: Bearer <app password>" "https://pluteus.example.org/works?limit=10"

It opens reading and nothing else; every write needs a signed-in browser.
[Spec-07](docs/spec-07-wire-protocol.md) §3.5 lists the requests it opens, and §4 what
they answer. Revoking it under Account refuses its next request.

### Settings

Administrators open `/settings` from the identity menu:

- **Failures**: each scheduled pass whose latest run failed, and queued work that failed in
  the last seven days, with its cause. Absent when there are none.
- **Library**: files still to read and to place, and how many are placed, missing and
  fingerprinted, for each library root and the inbox.
- **Passes**: when each runs, how its last 12 runs ended, and a button to run it now.
- **Storage services**, to approve or revoke, and the deployment's configuration.

A pass or a kind of queued work opens on `/settings/jobs/<name>`: its latest error in full,
its failures by day, cause and file, and its last 50 runs. Finished jobs are kept for seven
days. Times are in the zone `TZ` names.

### Performance

Administrators open `/settings/performance` from Settings:

- **Overview**: the slowest page and query, the time spent on repeated queries,
  failures, and database time over the last seven days with the library scans under it.
- **Pages and jobs**: how often each page, request, music app call and job ran, how long
  its runs took and what that time went on. One opens on its slowest run, query by
  query.
- **Queries**: each distinct query, by the line that runs it. One opens on its plan, its
  text and what runs it.

Figures are held in memory, up to a fixed number of entries, and a restart or Clear
figures clears them. A query's text is kept and the values given to it are not. Rows are
those a query returned, not those the database read to find them. A plan is Postgres's
estimate without the values, and asking for one does not run the query.

In development, Phoenix LiveDashboard is at `/dev/dashboard`.

### Deploying

A tag such as `v0.1.0` publishes three images once CI passes, each under the tag,
the version and the minor version:

- `ghcr.io/austinkregel/pluteus-media`, the app, on port 4000
- `ghcr.io/austinkregel/pluteus-media-sidecar`, the analysis sidecar, on port 8000
- `ghcr.io/austinkregel/pluteus-media-storage`, the [storage service](#the-storage-service),
  for amd64, arm64 and arm/v7, also on Docker Hub as `austinkregel/pluteus-media-storage`

Publishing to Docker Hub takes the repository secret `DOCKERHUB_TOKEN`, a Docker Hub
access token that can read and write.

The app also needs PostgreSQL with pgvector (`pgvector/pgvector:pg17`). It
creates and migrates its three databases each time it starts; one server can hold
all three. A TLS proxy in front sends `X-Forwarded-Proto`.

| App setting | |
|---|---|
| `PHX_HOST` | the public host name, without a scheme |
| `DATABASE_URL`, `JOBS_DATABASE_URL`, `CORPUS_DATABASE_URL` | `ecto://USER:PASS@HOST/DATABASE`, a different database in each |
| `SECRET_KEY_BASE` | `openssl rand -hex 48` |
| `APP_PASSWORD_KEY` | `openssl rand -base64 32` |
| `SIDECAR_URL` | `http://<sidecar>:8000` |
| `OIDC_ISSUER` and a client | as under [Signing in](#signing-in) |
| `LIBRARY_ROOTS` | `name:path:days` for each library share, separated by `;`; optional |
| `LIBRARY_READING_HOURS` | when library recordings are played through and checks of library files are asked for, as `HH:MM-HH:MM`; `01:00-05:00` unless set, all day where both are the same |
| `LIBRARY_CORRUPTION_CHECKS` | `on` has a storage service read every library file again after its root's `days`; `off` unless set |
| `TZ` | the time zone of those hours and of the times Settings shows, such as `Europe/Paris`; UTC unless set |

| Volume | |
|---|---|
| `/data/storage` | the household's files; backed up, except `arrivals/`, which holds about 20 GB of sound waiting to be analysed |
| `/data/inbox` | files dropped in to be acquired |
| `/data/corpora` | downloaded reference data, tens of gigabytes; not backed up |

The app runs as user 1000, which must be able to write to all three. The first
start on an empty database marks the storage and inbox volumes; after that, the
app does not start while either is missing. A library share is mounted read-only
and is read while it holds a file at `.pluteus/mount-check`.

The sidecar mounts the same storage and library shares, read-only and at the same
paths, and lists them in `ALLOWED_ROOTS`, separated by `:`.

A running app outlives a stopped database: it logs each failed connection and
reconnects when the server is back. Pages answer 500 while the catalogue is
stopped. Starting the app needs all three. This stops each database of a release
image for 60 seconds, on a network and volumes of its own:

    docker build -t pluteus-release .
    test/release/database_outages.sh pluteus-release

### The storage service

It runs on the machine that holds the library's disks, reads each file whole there
and reports its SHA-256. Once every file has one, it reads each again and sends its
sound to the app to be analysed. Without the service, library files are found, placed
and played, stay "Not fingerprinted", and are not analysed. It connects out to the app
and opens no port. The app and the service speak one protocol and are updated
together.

    services:
      pluteus-storage:
        image: austinkregel/pluteus-media-storage:0.3.9
        restart: unless-stopped
        read_only: true
        cap_drop: [ALL]
        environment:
          PLUTEUS_URL: https://pluteus.example.org
          SERVICE_NAME: nas
        volumes:
          - /volume1/Music:/library/music:ro
          - /volume1/Shows:/library/shows:ro
          - state:/state
    volumes:
      state:

Each folder under `/library` carries the name its root has in `LIBRARY_ROOTS`, and
is the same directory the app has mounted, `.pluteus/mount-check` included. It runs
as user 1000; `user:` names another where the files are not readable by that one.

| Setting | |
|---|---|
| `PLUTEUS_URL` | the app's address; discovered where it is not set |
| `SERVICE_NAME` | the name shown in Settings; the container's host name unless set |
| `SSL_CERT_FILE` | a certificate authority's file, where the app's certificate is not a public one's |

The first start logs a code and waits. An Administrator approves the request that
shows the same code, under Storage services in Settings. The secret in `/state` is
what was approved: a new volume, or another `PLUTEUS_URL`, is a new request. `/state`
also holds the sound of one file while it is sent, a few GB for the longest films.

While the app cannot be reached, or a proxy in front of it has no route to it, the
service logs that and asks again every 15 seconds. An error it cannot wait out stops
it, and `restart` starts it again. Settings then shows when it last stopped and why. A
service that is killed, for want of memory or with its machine, leaves no reason.

Discovery takes multicast, which does not leave a container's bridge network. Both
sides use the host's network for it: the service with `network_mode: host` and no
`PLUTEUS_URL`, and an announcer on the app's machine:

    services:
      pluteus-announce:
        image: austinkregel/pluteus-media-storage:0.3.9
        restart: unless-stopped
        network_mode: host
        command: ["announce", "https://pluteus.example.org"]

`-interface` before the address names the network interface to answer on.

### Demo corpus

`mix pluteus.demo.seed` fetches 21 real, openly licensed files into the inbox,
for demonstrating what ingest does with media nobody made for a test: Musopen's
CC0 Chopin recordings with their real tags, a public-domain civil-defence film,
Pride and Prejudice as EPUB and plain text, scans of George Washington's
letters, and CC0 camera photographs. Some are there because they are awkward:
two scans of one letter, one image encoded twice, a lossy copy of a lossless
track, a file name in decomposed Unicode, a photograph stored rotated.

[priv/demo/manifest.json](priv/demo/manifest.json) lists each file's source,
licence, credit, pinned SHA-256, and what it demonstrates. The media are
downloaded into a cache and never committed.

    docker compose run --rm app mix pluteus.demo.seed

## Research notes

[docs/notes/](docs/notes/) — non-normative background: protocol survey, Elixir
package inventory, media pipeline, analysis and playlist research. Each file
names what in it the specifications supersede. The
[Elixir package reference](docs/notes/04-elixir-package-reference.md) remains
current.

[docs/drafts/](docs/drafts/) — the decision logs behind spec-01, spec-08 and
spec-09.
