# Wire Protocol

**Specification 07**
**Status:** Draft
**Version:** 0.5
**Depends on:** spec-01 (Catalog Data Model), spec-02 (Annotations and Derived
Data), spec-03 (Assets, Storage and Preservation), spec-04 (Ingest and
Normalization), spec-06 (Principals, Auth and Authorization), spec-08 (Playback
and Transcode Negotiation)
**Obsoletes:** nothing

## Abstract

This document specifies how clients reach the deployment: a native API over the
catalog, change notification, and an OpenSubsonic surface through which
existing music clients read the library, stream it, and record what their
principal played. The native API is the architecture; the OpenSubsonic surface
is a projection of it into a model with artists, albums and songs, which loses
what that model cannot hold and adds nothing the native API cannot reach.

---

## 1. Introduction

### 1.1 Scope

- The native API: resources, representations, paging, writes, bytes, errors
- Change notification over a WebSocket, and reconciliation after a gap
- The session a browser holds once a person has signed in
- App passwords: how a client that cannot sign in through a browser proves
  which principal it acts for
- The OpenSubsonic surface: which endpoints and extensions, and how the catalog
  maps onto them

### 1.2 What this document does not specify

The transcode decision and the streams it produces (spec-08); this document
serves an asset's stored bytes at §4.4 and projects spec-08's negotiation onto
the OpenSubsonic surface at §6.7. Search ranking and similarity (spec-09);
searching here matches names and orders them alphabetically. What a surface draws, and which
presentation profiles exist (spec-10); §4.6 serves them and spec-10 §20 names
them. Metadata matching (spec-05).

---

## 2. Conventions

BCP 14 key words per spec-01 §2.

---

## 3. Identity on the wire

### 3.1 The session

Every page, the WebSocket, and every native API request §3.5 does not open to an app
password (§3.2) admit a request only from a signed-in session. The pages a person
signs in and out on, the requests §3.4 admits an app password on, and the paths a
storage service speaks to (spec-11 §5) are the only ones answered without one.

A session starts when a browser returns from the provider with an identity that
holds (spec-06 §3.2). It is a cookie, encrypted, kept from scripts, not sent with
another site's writes, and sent over HTTPS alone outside development. It carries
the `(iss, sub)` pair, when the person signed in, and the ID token that ends the
session at the provider.

- The principal MUST be read again on every request, so that retiring one refuses
  its next request.
- A session MUST end a configured time after its sign-in, whatever is done under
  it.
- Signing out MUST end the browser's session, disconnect the sockets opened under
  it, and send the browser to end its session at the provider.
- A request that writes MUST carry a token the session's own pages were given.
- A socket MUST carry the same token to be read as the session's, and a page
  whose session has become another principal's MUST NOT join.

A request without a session is answered 401, or sent to sign in and back where it
asked for a page.

### 3.2 App passwords

A music client on a phone, and another program that reads the library for a person,
cannot follow a browser through the identity provider's sign-in. Each signs in with
an app password: a credential a principal makes for one device while signed in, and
which the device proves it holds on every request.

An app password is not the password a person signs in to the identity provider
with, which the deployment never sees. The deployment generates each one, and a
principal MUST NOT be able to choose it.

An app password is the credential of a device in spec-06 §4's sense. Making one
binds a device to the principal making it, with a label naming it; the app
password is that device's, and nothing it does is attributed to anyone else.

- An app password MUST carry at least 100 bits from a cryptographically secure
  source, in characters a person can read off one screen and type on another.
  It MUST be shown to the principal once, when it is made, and never again.
- It MUST be stored encrypted, with an authenticated cipher, under a key the
  database does not hold, and bound to the credential it belongs to so that it
  opens for no other. The salted token of §6.1 is a digest of the password and a
  salt the client chooses, and can be checked only by a server that can read the
  password.
- A digest of it MAY be stored beside it, to find the credential an app password
  presented whole belongs to. Its entropy makes a fast digest sufficient.
- A principal MAY list and revoke its own. An Administrator MAY revoke any
  principal's, which spec-06 §6.6 audits. Revoking one MUST erase both stored
  forms.
- A revoked app password, or one whose principal is retired, MUST be refused.
- It is accepted only where §3.4 names. A page, the socket, and a native API request
  §3.5 does not open never accept one, in a header or otherwise.
- On the OpenSubsonic surface it MAY be presented in an `X-API-Key` header rather
  than in the query string, and SHOULD be where a client can: §8 notes that query
  strings reach access logs, and a header does not. On the native API it is
  accepted in a header alone (§3.5).

**A principal has a username, which a client sends beside an app password.** The
deployment MUST give every principal the identity provider admits one, which is
free, holds no space, and is unique whatever its case. A principal MAY change its
own. A username names a principal only to a client signing in and in what that
client is shown: nothing stored refers to a principal by it (spec-06 §3.1).

The encryption key is the deployment's configuration. A deployment MUST NOT start
without one, and one that has lost its key cannot open the app passwords it
holds: each has to be made again.

On the OpenSubsonic and projected surfaces an app password is the whole of a
request's authentication, and a session there is not read. On the native API it is
the whole of it wherever one is presented, and a session beside it is not read.

### 3.3 Attribution

Every request signed in with an app password acts as its principal. Every catalog
write it makes is attributed to that principal (spec-06 §6.2), and every
consumption event it records belongs to that principal (spec-01 §11). The
device is recorded with the event where the event carries one, and never
accumulates history of its own (spec-06 §4).

### 3.4 Where an app password is accepted, and what it grants

| Surface | Authentication |
| --- | --- |
| every page, and the native API's socket (§5.2) | a session (§3.1) |
| the native API (§4, §5.1) | a session, or an app password for the reads §3.5 names |
| the OpenSubsonic surface (§6) | an app password |
| the projected surface spec-10 §18 serves | an app password |

The last exists because a television client cannot follow a browser through the
provider's sign-in any more than a phone's music player can. Its enrolment is
the OIDC device authorization grant [RFC8628], which spec-06 §4 recommends for
an input-constrained client: the deployment asks the provider's
device-authorization endpoint, the television displays the user code, and the
deployment polls until the person approves it from a session elsewhere.

The grant establishes the person. What the television holds afterwards is an
app password in §3.2's sense, with everything §3.2 requires of one except that it
is given to the television and shown to nobody. The provider's token is read
once, to learn which principal approved, and is not retained: a credential's
grant MUST NOT widen when its principal's role changes (spec-06 §4.2), and that
is an invariant the deployment enforces over a credential it made rather than one
a provider's scopes carry.

**An app password is made with a grant, and the grant may be narrower than its
principal's role.** The grant is recorded with the credential (spec-06 §4.2) and
is checked on every request. It names one or more of three operations:

| Operation | Covers |
| --- | --- |
| `read_catalog` | what the household holds and what is known of it: names, credits, pictures, text, findings and changes |
| `stream` | the bytes of a holding |
| `own_consumption` | reading and writing the principal's own plays, stars, ratings, playlists, queue and bookmarks |

One made for a television grants all three. No grant names administration, identity
mapping, or the catalog writes of spec-10 §15.

The principal making an app password MUST be able to choose what it grants, and MUST
be shown what each one it holds grants. One made with no choice stated grants all
three. A grant naming nothing, or an operation that is not one of the three, is
refused.

The grant MUST NOT widen when the principal's role changes. An app password is a
credential for a device, and a device that becomes administrative because the
person who enrolled it was promoted is a surprise in the wrong direction.

**One device MAY hold an app password for each of several principals** (spec-06
§4.1), each separately revocable, so that a household television can switch
viewer without re-enrolling. Revoking one leaves the others, and a request
presenting one acts as that one's principal and no other.

### 3.5 An app password on the native API

An app password is presented in one of two headers:

| Header | Value |
| --- | --- |
| `Authorization` | `Bearer` and the app password [RFC6750] |
| `X-API-Key` | the app password |

It MUST NOT be read from a query string or a body. An `Authorization` header of
another scheme presents none. A request presenting two is refused as malformed.

It opens the reads below, by `GET` or `HEAD`, to a credential granted the operation
beside them:

| Request | Operation |
| --- | --- |
| a collection, a res, its presentation assets and its image tiles | `read_catalog` |
| `/changes`, `/platform-events`, `/findings`, `/findings/{id}`, `/findings/{id}/picture` | `read_catalog` |
| `/assets/{id}/content` | `stream` |

Every other request on the native API MUST be refused to one: every write, `/devices`,
which makes and revokes credentials, and `/preferences`, which are the principal's
presentation of the interface. **A route neither table row names is refused**, so that
one added later is closed until it is classified.

A request made with one acts as its principal and no other (§3.3): names resolve by
that principal's preferences, whichever principals share the device. What it reads is
the household's. **No read above carries what any principal has played, starred, rated,
queued, bookmarked or listed**, the requesting principal's own included.

A request that asks for the interface (§4.1) is a page's, and an app password
presented with it is not read.

An app password that is unknown or revoked, or whose principal is retired, is
answered 401, and the three are not told apart. One that does not grant what was
asked is answered 403 naming the operation, or naming none where no grant would open
it. Every 401 on the native API carries a `WWW-Authenticate` header naming the
`Bearer` scheme [RFC9110] §11.6.1.

---

## 4. The native API

### 4.1 Resources

Every res kind has a collection and an entity URI. The entity URIs are spec-01
§9.1's, and a deep link's selector is honoured on them as §9 specifies.

| Resource | URI |
| --- | --- |
| a res of a kind | `/{kind}/{id}` — `/works/…`, `/expressions/…`, `/manifestations/…`, `/items/…`, `/digital-items/…`, `/assets/…`, `/persons/…`, `/collective-agents/…`, `/places/…`, `/time-spans/…`, `/nomens/…`, `/addresses/…`, `/annotations/…` |
| every res of a kind | `/{kind}` |
| an asset's bytes | `/assets/{id}/content` |
| the change feed | `/changes` |
| the household's platform events | `/platform-events` |
| the principal's own devices | `/devices`, `/devices/{id}` |
| the principal's own preferences | `/preferences` |
| findings | `/findings`, `/findings/{id}`, `/findings/{id}/picture` |

`/platform-events` answers [spec-01] §11.2's platform class — what happened to the
holdings — which that section makes visible to the household and [spec-06] §6.4
names among the things a member contributes that the household sees by design.
Every member is answered every one of them, including those the System principal
recorded, so the answer is not scoped by the requesting principal.

**There is no resource for the consumption class.** [spec-01] §11.2 scopes a
consumption event to its principal alone, and §11.3 forbids the two classes to
share a representation; a principal reaches its own consumption through the
surfaces that already carry it. The path is `/platform-events` rather than
`/events` for the same reason: a path that read as covering events in general
would invite the class that may not be there.

`/preferences` answers the requesting principal's presentation preferences and
carries no principal identifier, as `/devices` does not. [spec-10] §14.5 makes
these "that principal's" and requires they "MUST NOT be visible to another", and
§21 states they "are not household-visible". A path naming another principal would
need a refusal, and §4.5 makes the refusal a disclosure in itself — so the resource
is shaped so the question cannot be asked. Every key is answered, carrying the
registry's default where the principal has set none, so a client holds no defaults
of its own.

A value outside a key's domain is §4.5's constraint refusal, 422, and the response
names the domain rather than echoing the value, so a client can offer the choices.

`/findings/{id}/picture` answers the picture held by a file whose kind is
undecided (spec-04 §6.3), so that a person can see what they are asked to name. The
file is addressed by its finding and never by a path. Its format is identified from
its bytes alone, and is one of PNG, JPEG, GIF and WebP; any other bytes, a finding
of another kind or one cleared, and a file that is gone or is not the one recorded
are answered 404. The response forbids a client to infer another type and to run
anything in it.

A representation carries the res's identifier and kind, its preferred name
resolved under the requesting principal's resolution profile (spec-01 §7.4),
every nomen it carries, the identifiers of the res it is related to by each
relationship, and its lifecycle state (spec-01 §14). The profile's assigner is
the requesting principal's own person, where it has one; a client MAY ask for
another resolution with `language` and `assigner`.

A representation MUST NOT embed another res's representation. It names related
res by identifier, and a client asks for what it needs: embedding would let one
resource's representation carry another's recycled or purged state stale.

**Every field carries a value and a state.** The state is one of spec-10 §5.2's,
and a field is never carried by its omission:

```
"photographer": { "state": "sought_not_found" }
"taken_at":     { "state": "held", "value": "2009-07-14T16:12:00Z" }
"loudness":     { "state": "not_yet_examined" }
```

A client receiving no field cannot tell a value nobody has looked for from one a
tool failed on from one this deployment does not implement, and will render one
as another. Carrying the state makes the three distinguishable by a client that
knows the field, and leaves a client that does not knowing it received something
it cannot interpret rather than nothing at all.

A state a deployment cannot establish for a field is `not_yet_examined`, which
is true; spec-10 §5.2 forbids reporting any other in its place, and spec-02 §6.5
is what establishes the three a person asserts.

**A representation carries the composed name** where resolution yields nothing
displayable — a reified address, an annotation, any res whose only nomen is the
identifier-nomen (spec-01 §4.1). spec-10 §6.3 specifies how it is composed and
requires it terminate in a noun for the res's kind. It is carried rather than
left to the client because a client composing it from bare identifiers would
have to fetch every related res to do so, and would get a different answer than
the interface.

The composed name is not a nomen. It MUST NOT appear among the nomens the
representation carries, and MUST NOT be written to the catalog.

**An entity URI content-negotiates.** It answers with the interface where the
request's `Accept` header contains `text/html`, and with the representation
above otherwise. The representation is unchanged by this: the same URI, the same
authorization, the same body for every request that did not ask for HTML.

**The negotiation is on the presence of `text/html` in the header, not on a
media-type preference list.** A framework that treats `*/*` as matching HTML
will serve HTML to every programmatic client, because `*/*` is what a
command-line client, a fetch call and most HTTP libraries send by default. A
client that cannot control its header MAY send `_format` instead, which is
honoured, and a selector parser MUST ignore query parameters naming no selector
dimension.

Which res kinds answer with an interface is spec-10 §9.1's; the rest answer with
the representation whatever was asked for.

### 4.2 Paging

A collection is paged by keyset on the primary identifier, which is time-ordered
(spec-01 §4.1). A request carries `limit` and, after the first page, `after`,
the last identifier of the page before. The response carries the identifier to
pass as `after` for the next page, or none on the last.

Offset paging MUST NOT be offered. Rows created or recycled between two requests
shift every later offset, and a client paging by offset skips or repeats what it
was shown; a keyset does neither.

### 4.3 Writes

The native API writes through the same operations the deployment's own code
uses, and adds none. Each is a request on the resource it changes:

| Operation | Request |
| --- | --- |
| add or correct a name (spec-01 §7) | `POST /nomens` |
| categorize (spec-01 §7.5) | `POST /{kind}/{id}/categories` |
| annotate (spec-02) | `POST /annotations` |
| record representative or significant attributes (spec-01 §6.5) | `POST /works/{id}/attributes`, `POST /expressions/{id}/attributes` |
| propose a duplicate candidate (spec-03 §8.3) | `POST /duplicate-candidates` |
| decide a duplicate candidate (spec-03 §8.3) | `POST /duplicate-candidates/{id}/decision` |
| recycle, restore, empty (spec-01 §14) | `DELETE /{kind}/{id}`, `POST /recyclings/{id}/restoration`, `DELETE /recyclings/{id}` |
| clear a finding (spec-04 §9) | `POST /findings/{id}/clearing` |
| make and revoke an app password (§3.2) | `POST /devices`, `DELETE /devices/{id}` |

A write a catalog constraint refuses is answered with problem details naming the
constraint. A write that raises is answered 500 and is not retried by the
server.

An attributes write names the attributes it sets and leaves the rest as they
were, and a value of null removes the one it names. An attribute the res's type
does not name, and a value outside an attribute's vocabulary, are refused naming
which.

A proposal names two res, `left_id` and `right_id`, in either order. A pair
already decided is refused with the decision it carries, and a pair already
raised and undecided answers with that candidate, since a pair appears once
([spec-05] §8.5).

A decision names its level as `decision`, and a decision at a level of sameness
names the half of the pair that survives as `kept`. A decision missing it, or
naming a res that is neither half, is refused naming which. A pair already
decided is refused with the decision it carries.

**What `/devices` names is a credential, not a screen.** [spec-06] §4.1 lets one
device hold a credential for each of several principals, so each entry is the
requesting principal's own credential on a device, and `DELETE` revokes that one
and leaves every other on the same device usable. Two parameters follow from that,
because without them §4.1 and §6.1 have operations no request could perform:

- `POST /devices` takes either a `label`, which enrols the principal on a new
  device and names it, or a `device_id`, which takes a further credential on a
  device that already exists. Both together are refused: the label is the device's,
  and a second principal enrolling does not rename the screen for the first.
  Either takes an optional `granted`, the list of operations the app password
  grants (§3.4).
- `DELETE /devices/{id}` takes an optional `principal_id`, naming whose credential
  to revoke. Absent, it is the requesting principal's own. Another's is the
  Administrator power [spec-06] §6.1's row carries, and is refused to anyone else
  as an absence rather than a prohibition, per §4.2's rule for a res a principal
  may not reach.

### 4.4 Bytes

`/assets/{id}/content` serves an asset's stored bytes. It MUST honour byte range
requests [RFC9110] §14, since a player seeks by range, and MUST answer with the
asset's identified format as its media type where the format registry maps one,
and `application/octet-stream` where it does not.

It serves the bytes as they are stored. It MUST NOT transform them: a transcode
is spec-08's, produced on demand and never stored as the asset (spec-01 §13.6).

A presentation asset is served elsewhere, by profile (§4.6). This route is
untouched by that and continues to serve stored bytes untransformed.

### 4.5 Errors

Every error is problem details [RFC9457] with a type this system defines.

| Condition | Status | Type |
| --- | --- | --- |
| no res carries the identifier | 404 | `not-found` |
| a res of another kind carries it | 404 | `not-found` |
| the res is recycled | 410 | `recycled`, with when it can be restored until |
| the res is purged | 410 | `purged` |
| the request is malformed, or a selector invalid at the level (spec-01 §8.5) | 400 | `invalid-request` |
| a constraint refuses the write | 422 | `constraint`, naming it |
| no session, and no app password that signs in | 401 | `unauthenticated` |
| an app password that does not open the request (§3.5) | 403 | `not-granted`, naming the operation where a grant would open it |
| a consumption datum of another principal | 404 | `not-found` |

The last row is deliberate. Answering 403 would confirm that another principal's
datum exists, which is itself consumption data (spec-06 §6.3).

### 4.6 Presentation assets

A derived artefact a surface needs to draw a holding — a cover at a given width,
a key frame, a trickplay sheet, an overview waveform, a page of extracted text —
is served at `/{kind}/{id}/presentation/{profile}`, where `{profile}` is a name
from spec-10 §20's registry.

**A request naming dimensions rather than a profile MUST be refused.** An
endpoint that accepts arbitrary width and height is an unbounded transcoder
addressable by anyone who can construct a query string, and at household scale
one crawler fills a disk. The closed set is the control.

The response names the profile it served, in a header, so that a client caching
the bytes knows which artefact it holds. Where the profile exists and the
artefact has not been generated, the deployment generates it or answers that it
has not been; the absence of a presentation asset is never an error (spec-10
§17.1), because spec-03 §7 makes it regenerable and excludes it from backup.

The OpenSubsonic surface's `getCoverArt` carries an integer `size`, which the
protocol requires. That integer maps to the smallest profile at or above it
(§6.7). It is the one place a dimension is accepted, and it is accepted by being
translated into the closed set rather than by widening it.

---

## 5. Change notification

### 5.1 The feed

spec-01 §12.2 makes propagation a notification that something changed, never a
delta. The feed is the record of catalog writes spec-06 §6.2 already keeps: every
write is numbered in the order it was recorded, and names the res it touched.

`GET /changes?after={n}` returns, in order, each recorded write after `n`: its
number, the operation, and the identifiers of every res in the row it wrote. A
client reconciles by fetching those res again. Several writes to one res are
several entries, and a client MAY fetch it once. The response also gives the
number the feed was released through when it was read, so a client that has
read that far knows it has seen every write so far.

**A purge is not a feed entry** (spec-01 §14.2). The recycling that preceded it
was one, and a client that saw it already knows; a client that did not will be
answered 410 on its next request. Feeding the purge would mean retaining it for
as long as any client might be away, which is indefinitely, to save that client
one request it was going to make regardless.

A write MUST NOT appear in the feed before every write numbered below it has
either committed or failed. Numbers are assigned as rows are written and
transactions commit in their own order, so a feed that released a committed
write while a lower-numbered one was still in flight would let a client read
past a write it had not yet seen, and never see it.

### 5.2 The socket

A client MAY hold a WebSocket open at `/socket`. On it the server pushes, on the
topic `catalog`, the number of the newest write released to the feed, whenever
it advances. It pushes no rows: the client fetches `/changes` from the last
number it reconciled. Pushes MAY be coalesced; one push MAY stand for many
writes.

On the topic `principal:{id}`, joinable only by that principal, the server
pushes a notice that the principal's own consumption data changed — its events,
play queue, bookmarks, stars, ratings and dismissals from Continue — so that
another of the same person's devices can refresh. No principal can join another's topic, and no notice of one
principal's consumption is ever pushed where another can receive it (spec-06
§6.3).

A socket carries nothing a client cannot recover without it. A client that was
disconnected reconciles from `/changes` and loses nothing.

---

## 6. The OpenSubsonic surface

### 6.1 Protocol

The surface is served at `/rest/{endpoint}`, and at `/rest/{endpoint}.view` for
clients that append it. It speaks the Subsonic API at version 1.16.1 with the
OpenSubsonic additions [OPENSUBSONIC]: every response carries `status`,
`version`, `type`, `serverVersion` and `openSubsonic: true`, in XML by default
and in JSON when `f=json` is asked for.

Every response carries the fields [OPENSUBSONIC] requires of its type,
whether or not this deployment holds a value for one: a client reads them
without asking what the server happened to fill in. A request naming a
protocol version newer than 1.16.1 is refused with error 30 before its
credential is read.

Authentication is by app password (§3.2), which is accepted in every place the
protocol has for a credential:

| Sent | As |
| --- | --- |
| `apiKey` | the app password, with no username |
| `u` and `p` | the username, and the app password written out or, after `enc:`, in hexadecimal |
| `u`, `t` and `s` | the username, `md5(app password + s)`, and the salt |
| `X-API-Key` | the app password, in a header |

Two of these in one request are conflicting mechanisms and MUST be refused with
error 43, two `X-API-Key` headers among them. None of them, or a part of one, is
refused with error 10 naming the parameter that is missing. A username and app
password that do not belong together MUST be refused with error 40, which clients
take as the cue to ask for them again, and an `apiKey` that is no app password
with error 44. A refusal MUST NOT say which of the two was wrong, and both carry
`helpUrl`, the address of the page a principal makes an app password on.

Where the app password arrives in the `X-API-Key` header, an `apiKey`, `u`, `p`,
`t` or `s` the client sent with it is ignored rather than refused. The header
says which principal acts without ambiguity, and a client that cannot be
configured without filling a password field would otherwise be shut out over a
value this deployment never reads.

**`getOpenSubsonicExtensions` MUST be answered to a client that has not signed
in**, and a credential sent with it is not read. [OPENSUBSONIC] requires it, and
it is how a client learns which ways of signing in there are. It says what the
deployment implements and nothing about what it holds or for whom. It is the
only endpoint so answered.

**A client that is a page in a browser, at another address, MUST be able to read
the answers.** Every response on this surface allows every origin, and an
`OPTIONS` request is answered without a credential. It MUST NOT allow credentials
the browser would attach by itself. The app password is in the request because
the client put it there, so a page holding none learns what anyone without one
does. No other surface allows another origin.

A principal is named to a client by its username, wherever the protocol carries
one, and a request naming a username means the principal's own in any case.

### 6.2 Extensions

`getOpenSubsonicExtensions` advertises exactly these:

| Extension | Version | Serves |
| --- | --- | --- |
| `apiKeyAuthentication` | 1 | §6.1, and `tokenInfo` |
| `formPost` | 1 | every endpoint by `application/x-www-form-urlencoded` POST |
| `songLyrics` | 1 | `getLyricsBySongId`, from lyrics companions (spec-04 §4.6) |
| `indexBasedQueue` | 1 | `getPlayQueueByIndex`, `savePlayQueueByIndex` |
| `topSongsByArtistId` | 1 | the `id` `getTopSongs` accepts in place of a name |
| `playbackReport` | 1 | `reportPlayback`, and the timeline `getNowPlaying` carries (§6.5) |
| `transcoding` | 1 | `getTranscodeDecision`, `getTranscodeStream` (§6.7) |
| `transcodeOffset` | 1 | the start offset `getTranscodeStream` accepts (§6.7) |
| `sonicSimilarity` | 1 | `getSonicSimilarTracks`, `findSonicPath` (spec-09 §15.2) |

An extension not listed MUST NOT be advertised.

### 6.3 Endpoints

| Group | Endpoints |
| --- | --- |
| System | `ping`, `getLicense`, `getOpenSubsonicExtensions`, `tokenInfo` |
| Browsing | `getMusicFolders`, `getIndexes`, `getMusicDirectory`, `getGenres`, `getArtists`, `getArtist`, `getAlbum`, `getSong`, `getArtistInfo2`, `getAlbumInfo2`, `getCoverArt`, `getSimilarSongs`, `getSimilarSongs2`, `getSonicSimilarTracks`, `findSonicPath` (spec-09 §15.2) |
| Lists | `getAlbumList`, `getAlbumList2`, `getRandomSongs`, `getSongsByGenre`, `getTopSongs`, `getNowPlaying`, `getStarred`, `getStarred2` |
| Searching | `search2`, `search3` |
| Retrieval | `stream`, `download`, `getTranscodeDecision`, `getTranscodeStream` |
| Annotation | `star`, `unstar`, `setRating`, `scrobble`, `reportPlayback`, `getLyricsBySongId` |
| Playlists | `getPlaylists`, `getPlaylist`, `createPlaylist`, `updatePlaylist`, `deletePlaylist` |
| Play queue | `getPlayQueue`, `savePlayQueue`, `getPlayQueueByIndex`, `savePlayQueueByIndex` |
| Bookmarks | `getBookmarks`, `createBookmark`, `deleteBookmark` |
| Users | `getUser`, for the requesting principal only |
| Scanning | `getScanStatus`, `startScan` |

`startScan` asks for the pass over the library roots (spec-04 §4.8) ahead of its
schedule, and one already under way is the one asked for. `getScanStatus` says
whether one is, how many songs and albums are held, and when the last one
finished.

Any other endpoint MUST answer error 0 naming the endpoint as not provided, and
MUST NOT answer with an empty success. A client that asked for podcasts told
there are none is misled; one told the endpoint is not provided can say so.

### 6.4 The mapping

| Subsonic | Catalog |
| --- | --- |
| music folder | one, the household's, identified as `1`: the protocol types a folder's identifier as an integer, and it is the one identifier here that is not a res's |
| artist | the agent a track's or release's credit names (spec-04 §6.4): an artist, or the person or collective agent it was narrowed to, under the same identifier |
| album | a release manifestation (spec-04 §6.4) |
| song | a track manifestation |
| genre, year, duration | the current probe annotation of the manifestation's analysis source (spec-04 §5.1, §8.1) |
| bit rate, suffix, content type | what was served: the master's probe where it was served as stored, and the rendition's where one was produced (spec-08 §6) |
| bit depth, sampling rate, channel count | the probed audio stream; a lossy stream has no bit depth, and answers the zero the protocol reads as none |
| bpm | the tempo the analysis measured, where it has run (spec-04 §8) |
| MusicBrainz identifier, comment | the track's own tags |
| cover art | the cover-art companion linked to the release (spec-04 §4.6), or the picture embedded in the track's master |
| lyrics | the lyrics companion linked to the track |
| album info | the description companion linked to the release as its notes, and the MusicBrainz release its tracks are tagged with; no image URLs, which would have to carry the client's app password |
| star, rating, playlist, play queue, bookmark, now playing | the requesting principal's own consumption data |
| player | the device the client's app password belongs to, under a number of its own: the protocol types a player's identifier as an integer, and the device's label names it |

Every name is the preferred nomen under the principal's resolution profile. Every
identifier is the res's primary identifier, as a string.

`search2` and `search3` match a res by every name it carries (spec-01 §7.4),
and match an album or a song by the names of the artists credited on it as
well: a person searching for a band means its records, and a release is rarely
titled after whoever made it.

An artist's albums are those credited to it. `getArtists` and `getIndexes` list
the artists that have one. An artist credited on songs alone is found by search
and by identifier, is starred and rated as any other is, and its albums are those
holding its songs.

`getIndexes` and `getMusicDirectory` present the same catalog as directories:
artists at the top, an artist's albums within it, an album's songs within that.
The directories are a presentation of the catalog, and name nothing the
filesystem holds; storage has no directories that mean anything (spec-04 §4.5).

### 6.5 Consumption

Stars, ratings, playlists, the play queue, bookmarks, and what is playing now
are consumption data, and each principal's are its own (spec-06 §6.3):

- A song carries the requesting principal's own play count, when it last
  played it, its bookmark position, its star and its rating, and no trace of
  anyone else's.
- `getNowPlaying` returns only the requesting principal's own sessions.
- `getTopSongs` returns the songs of an artist that the requesting principal has
  played, the most played first and, of those played as often, the one played
  last. A song it has not played is not among them. Where a name is given rather
  than an identifier, the songs are those of every artist carrying the name.
- `getStarred`, `getStarred2` and the `starred`, `highest`, `frequent` and
  `recent` album lists read only the requesting principal's own data.
- `scrobble` with `submission=true` records a playback event of the requesting
  principal (spec-01 §11); with `submission=false` it records what that
  principal is playing now, which is not kept as an event.
- `reportPlayback` records where the requesting principal's player is: the song,
  what the player is doing, how far in it is and how fast it plays. Between
  reports the position is worked out from the last one, moves only while the
  player is playing, and stops at the end of the song. `starting`, or another
  song, begins a new session and `stopped` ends one. A player that says nothing
  for the period spec-10 §20 names after its song would have ended is no longer
  playing it.
- Where `reportPlayback` is sent without `ignoreScrobble`, the deployment records
  the playback event itself, once a session, when the principal has heard as much
  of the song as spec-10 §20 says makes a play. What is counted is how long the
  song has played, so a seek counts for nothing. With `ignoreScrobble` the client
  says what was played, with `scrobble`.
- A play queue and a bookmark belong to their principal, and the bookmark is the
  principal's resume position (spec-01 §11). A queue holding entries names one
  of them current, as [OPENSUBSONIC] requires; a queue saved without one is at
  its first entry.

No response on this surface reveals another principal's consumption, whether
directly, as a count, or as an ordering.

### 6.6 Playlists

A playlist is its principal's, like a star or a rating: an ordered list of songs
that says what one person chose to hear, and so consumption data rather than
catalog content (spec-06 §6.3). It lives with the principal's other consumption
data, not in the catalog, and references songs by identifier.

`getPlaylists` returns only the requesting principal's playlists, and every
playlist is reported with `public: false` and the requesting principal as its
`owner`. A request naming another principal's playlist, to read, change or
delete it, answers error 70, as if it did not exist. A request to create or
update one as public is refused with error 50: nothing on this surface can make
one principal's consumption visible to another.

A song a playlist names that is later recycled or purged stays in the playlist
and is left out of what `getPlaylist` returns, so restoring the song restores
it to the playlist.

### 6.7 Retrieval

`stream` serves the song's normalized master as stored where `format`,
`maxBitRate` and `estimateContentLength` admit it, honouring byte ranges, and
otherwise opens a delivery under spec-08 §6 and serves what that decides. The
response's content type says what was served.

`getTranscodeDecision` carries the client's capability declaration (spec-08 §5)
and answers the path spec-08 §6 decided, with the parameters `getTranscodeStream`
requires. A client MUST NOT reconstruct those parameters (spec-08 §10.3).
`getTranscodeStream` serves the rendition, and its offset is a time (spec-08
§9.2).

**A `Range` header on a request that has been transcoded is answered with the
whole stream rather than a range, and the response says so.** A byte offset into
a rendition of unknown length addresses nothing (spec-01 §8.4), and a client
predating the `transcoding` extension knows only `stream` and a range.

A song whose track manifestation has no digital item of its own — a track of a
release held in one file (spec-04 §6.4) — is served by cutting its extent from
the release's master, which is a transcode under spec-08 §13.1.

`download` serves the song's acquired original, the bytes as they arrived. It
refuses a track of a release held in one file: a cut of a release's master is
not the bytes that arrived.

`getCoverArt` serves the cover image, and its integer `size` maps to the smallest
presentation profile at or above it (§4.6; spec-10 §11.1 fixes the mapping). The
response names the profile it served. This is the one place on any surface where a
dimension is accepted, and it is accepted by being translated into §4.6's closed
set rather than by widening it.

### 6.8 Errors

| Condition | Subsonic error |
| --- | --- |
| a required parameter missing | 10 |
| a client asking for a newer protocol version than 1.16.1 | 30 |
| a username and an app password or token that do not belong together, or whose app password is revoked or principal retired | 40 |
| two ways of signing in at once | 43 |
| an `apiKey` that is no app password, or a revoked one, or one whose principal is retired | 44 |
| the requesting principal may not | 50 |
| no res carries the identifier, or it is recycled or purged, or it is another principal's consumption datum | 70 |
| anything else | 0, with a message |

A recycled entity answers 70 like an absent one: the Subsonic model has no way to
say "gone but restorable", and a client offered nothing better treats both as
missing. The native API (§4.5) is where the difference is told.

---

## 7. Conformance

1. Every request but §3.1's exceptions is refused without a session, whether or not
   it presents an app password. The socket refuses the same.
2. An app password is shown once, stored encrypted and at most as a digest
   besides, opens only for the credential it was sealed for, is bound to one
   device of one principal, and is refused once revoked or once its principal is
   retired.
3. A session ends when its time is up, when its person signs out and when its
   principal is retired, and a write under one is refused without its token.
4. An app password signs in as an API key, as a password, as a salted token and
   in a header. A username and app password that do not belong together are
   refused with error 40 and an unknown API key with 44, revoked and retired ones
   among them; two ways at once are refused with 43, except that whatever
   accompanies the header is ignored.
5. Every catalog write and every consumption event made with an app password is
   attributed to its principal.
6. A representation names related res by identifier and embeds none.
7. Paging by keyset neither skips nor repeats a row created or recycled between
   two pages.
8. Asset content honours byte ranges and is served as stored.
9. A recycled res answers 410 with the recycled type and when it can be
   restored until; a purged one 410 with the purged type; an absent one 404.
10. Another principal's consumption datum answers 404 on the native API and 70
    on the OpenSubsonic surface.
11. The change feed returns every catalog write after a number, in order, and
    never releases a write before every lower-numbered one has committed or
    failed; a purge produces no entry.
12. The socket pushes feed numbers and no rows; a client that reconciles from
    the feed after a disconnection has lost nothing.
13. No principal can join another's topic or receive a notice of another's
    consumption.
14. Every OpenSubsonic response carries `openSubsonic: true`, its `type` and
    `serverVersion`, in XML by default and JSON on `f=json`.
15. `getOpenSubsonicExtensions` advertises exactly the extensions of §6.2, and
    alone of the surface's endpoints is answered without a credential.
16. An endpoint not provided answers error 0 naming it, never an empty success.
17. An album is a release, a song a track, and an artist the agent a credit
    names, which any principal may star and rate whether or not it has been
    narrowed; every name is the preferred nomen under the principal's profile.
18. Stars, ratings, playlists, the play queue, bookmarks, plays and now-playing
    are per principal, and no list or count on the surface reflects another
    principal's.
19. Another principal's playlist answers error 70 whether read, changed or
    deleted, and a playlist cannot be made public.
20. `stream` serves the normalized master as stored, with byte ranges, where the
    format and bitrate asked for admit it, and otherwise what spec-08 §6
    decides; a `Range` on a transcoded response is answered with the whole
    stream. `download` serves the acquired original and refuses a track with no
    digital item of its own, which `stream` serves by cutting its extent.
21. A recycled or purged entity answers error 70.
22. Every field of a representation carries a value and a state; no field is
    carried by its omission, and a field the deployment cannot establish a state
    for reports not-yet-examined.
23. A res whose resolution yields nothing displayable carries a composed name in
    its representation, and that name does not appear among its nomens.
24. An entity URI answers with the interface for a request whose `Accept`
    contains `text/html`, and with the unchanged representation for one
    containing `*/*` and no `text/html`.
25. A presentation asset is served by profile name and a request naming
    dimensions is refused, except that an OpenSubsonic `size` maps to the
    smallest profile at or above it; the response names the profile served, and
    an ungenerated artefact is not an error.
26. An app password's grant is checked on every request, names no administration,
    identity mapping or catalog write, and does not widen when its principal's role
    changes. A grant naming nothing or an unknown operation is refused.
27. One device holds app passwords for several principals, each separately
    revocable, and a request acts as the principal of the one it presented.
28. A page at another origin reads the OpenSubsonic surface's answers and no
    other's, and its browser's `OPTIONS` request is answered without a
    credential.
29. A reported player is shown at the position its last report puts it at now, and
    is not shown once it has stopped or been silent for the period named. A
    session the deployment counts is one playback event, and one whose client
    counts for itself is none.
30. Every agent a song's credit names is browsable by identifier, whether or not
    an album is credited to it.
31. On the native API an app password in either header opens exactly the reads §3.5
    names, each to a credential granted its operation, and is refused for every
    other route. In a query string it signs nobody in, and a session beside one in a
    header is not read.
32. Every native API route is either named by §3.5 or refused to an app password.
33. On the native API an app password acts as its own principal alone. What a
    principal consumes changes no answer one is given, and a request made with one
    changes nothing of another principal's.

---

## 8. Security considerations

An app password alone reaches the OpenSubsonic surface, and the native API's reads,
from anywhere the deployment is reached. What bounds it is that it is generated with
§3.2's entropy, that it does no more than its grant says, and that its principal
revokes it.

One granted `read_catalog` reads everything the household holds and the text of it,
and a program holding it can send that anywhere. Nothing here bounds what a program
does with what it has read.

A session lives in the browser and nowhere else, so a copy of its cookie signs in
until its time is up or its principal is retired; signing out ends the browser's
and not the copy. A page already open stays connected past that time, until it
next loads or reconnects.

An app password travels in the query string, where the Subsonic protocol puts it.
Query strings reach access logs. A deployment SHOULD keep `apiKey`, `p`, `t` and
`s` out of the logs of any proxy in front of it and of the application, and an
app password found in a log is revoked, not trusted.

A salted token is not a secret kept from whoever reads it: the salt is the
client's and the server remembers none, so a token seen once signs in again until
the app password is revoked. `md5` protects an app password from recovery only by
its entropy, which is why the deployment generates it and no person chooses one.

Whoever holds the database and the encryption key holds every app password.
Either alone yields none, so a copy of the database SHOULD NOT be kept beside the
key.

An app password grants what its recorded grant says and no more (§3.4). It does
not grant administration, identity mapping, or any write to the catalog, which a
stolen phone's or television's therefore cannot reach. It cannot make another
credential, so revoking it ends everything it opened.

One held in a television's device storage cannot be kept secret from whoever
holds the television. Its damage is bounded by that grant and by revocation, and
not by secrecy, which is why §3.4 makes the grant explicit rather than deriving
it from the principal's role. A device holding app passwords for several
principals multiplies that exposure by their number (spec-06 §4.1).

The change feed names identifiers the household can already read. It carries no
consumption data, which travels only on a principal's own topic.

---

## 9. References

### 9.1 Normative

- **[spec-01]** through **[spec-06]**, this system.
- **[spec-08]** *Playback and Transcode Negotiation*, this system. §5 is the
  declaration `getTranscodeDecision` carries, §6 the path it answers, §10.3 why
  its parameters may not be reconstructed, and §13.1 the cut §6.7 serves.
- **[RFC6750]** OAuth 2.0 Bearer Token Usage, §2.1 (the `Authorization` header).
- **[RFC8628]** OAuth 2.0 Device Authorization Grant, by which the projected
  surface of §3.4 enrols.
- **[OPENSUBSONIC]** OpenSubsonic API, <https://opensubsonic.github.io/>: the
  `subsonic-response` fields, the endpoints of §6.3, and the extensions of §6.2.
- **[RFC9110]** HTTP Semantics, §11.6.1 (`WWW-Authenticate`) and §14 (range requests).
- **[RFC9457]** Problem Details for HTTP APIs.
- **[RFC2119]**, **[RFC8174]** as in spec-01 §18.1.

### 9.2 Informative

- **[spec-09]** *Search, Ranking and Recommendation*, this system. §15.2 is the
  extension and the two Browsing endpoints §6.2 and §6.3 gain, and §9 is the
  ranking this document's alphabetical ordering (§1.2) gives way to.
- **[spec-10]** *Presentation*, this system. §5.2 is the state vocabulary §4.1
  carries, §6.3 the composed name, §9.1 which kinds negotiate to an interface,
  §20 the presentation profiles §4.6 serves, §11.1 the mapping §6.7's `size`
  takes, and §18 the surface §3.4 admits an app password on.
- **[spec-11]** *Storage Service*, this system. §5 is the paths §3.1 exempts for one.
- **[notes-02]** [Protocol landscape](notes/02-protocol-landscape.md): the
  survey this surface was chosen from, and the clients it serves.
