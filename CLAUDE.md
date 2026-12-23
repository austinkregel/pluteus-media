# Working constraints

These are constraints, not preferences. They are not suggestions to weigh against
other considerations. Violating one is an error, the same as a failing test.

## 1. No meta-commentary outside direct conversation

Meta-commentary is any statement about the work's own history, process, or
authorship. It belongs in conversation with the user and nowhere else — not in
code, not in comments, not in documents, not in commit messages.

Never write:

- "This resolves what was previously open."
- "Previously this used X; it now uses Y."
- "As noted earlier / see above / this section explains why this document exists."
- "Corrected from the earlier draft."
- `# This used to return a tuple but was changed`
- A section whose subject is the document rather than the subject matter.

A document states what is true, and does not narrate how it came to be
written. If the history matters to the reader, it is in version control.

Writing the rule is not the same as following it. Before finishing any file,
re-read it for sentences whose subject is the document, the code, or a previous
version of either.

### Comments

Code carries no comments. Not in Elixir, HEEx, JavaScript, CSS, Python, SQL,
YAML, a Dockerfile, an nginx conf, `config/*.exs`, `mix.exs`, `.credo.exs`, or
the prose fields (`for`, `description`) of `priv/registries/*.json`. No
exceptions: not for a quirk of a browser or a library, not for a spec
citation, not for a warning.

- `@moduledoc` and `@doc` stay, each one line saying what the module or
  function is. No why, no history, no spec citation, no narration.
- What a reader needs to know goes into a name — of a function, a variable, a
  module, a test.
- A spec section is cited in the name of the test that checks it.
- A durable fact that code cannot carry is a stackmap note, or it is said in
  conversation. It is never written into a file as a comment.

Files the project vendors from a third party (`assets/vendor/`,
`priv/icons/heroicons/`, `priv/fonts/`, `priv/design/schemas/dtcg/`) are not the
project's code and are not edited.

### Page text

Every word a person reads in the interface — headings, labels, helper text,
empty states, flash messages, `aria-label`s, `title`s, error pages, and any
string built in code that reaches one of them — is a label, a value, a count
or a state. The interface does not narrate. It never talks the person through
the page, the search, the decision or itself.

A sentence is written only where a fragment cannot carry it: what an action
will do to the person's things, read before they act ("Changing it moves every
route." "Synapse stops until the files have moved."), and what changes an
empty state ("The first one runs tonight at 04:00.").

Narration, never written:

- "Nobody here is known by that name." Write the state: "No one named
  “{term}”", with "Add “{term}” as someone new" as the option beneath it.
- "Two people found here. The down arrow reaches them." Write the count, "2
  people". The results are a listbox; its role, its options and the field's
  `aria-controls` tell a screen reader where they are.
- "Choosing one raises the pair on Findings, where you decide what the two are.
  Nothing is joined from here." The options say what they are; at most one
  line says what choosing does: "Adds the pair to Findings."
- "No file is held for this, so there is no page to turn to." Write "No file".
- "None are shown, because the audio is in English." Write the state beside the
  switch: "Off · audio in English".
- "This browser holds no enrolment, so there is nowhere to record what it
  plays." Write "Not enrolled", with Enrol beside it.

Text is written from inside its context, never by someone describing the
thing from outside. The row, the heading or the page already names the thing,
so the text does not name it again: no article, no subject, no "is".

- "An archive is empty." Write "Empty".
- "A recording is missing some of its sound." Write "Partial recording", or
  "Stops early" on the recording's own row.
- "Less sound than the file states." Write "Stops early".
- "Both kept apart." Write "Kept apart".
- "Two copies of one recording." Write "Kept as copies".
- "A whole copy filed in its place." Write "Needs a whole copy".

Also never written:

- Why the interface shows, hides, offers or refuses something, or what it does
  not do. "Nothing is joined from here."
- The page, "here" or the interface as the subject. "This cannot be gone
  through by language."
- How the system works inside. "A file name is not taken as a number on its
  own, so the episode joined its series without a place."
- Advice on using the interface. "Removing a facet from the rail will search
  more widely." "Type more to narrow them."
- A spec, a section number or a design rule.

The voice is the Homelab-in-a-box canvas,
https://claude.ai/artifact/HZmbL91C6ZG4eYoto1XfkX: "Never succeeded", "4 of 6
protected", "Timed out after 60 min", "/media/Homelab/backups wasn't mounted ·
plex running again at 04:07", "No backups of /config yet", "Needs a valid
certificate for homelab.kregel.dev first."

The Pluteus prototype canvas, https://claude.ai/artifact/JhYiEUSwmVZ7VHaKycA1VW,
is the reference for what each surface shows and where. It is not the
reference for wording: its boards narrate in places ("The down arrow reaches
them.", "Nothing is joined from here."), and its sticky notes and HTML comments
are design rationale. A page sentence copied from either is held to this rule
like any other.

Before finishing a template or a module that composes page text, read each
sentence a person will see. Where a fragment carries it, write the fragment.
Where the sentence describes the interface, delete it.

## 2. A command's output is never filtered before it is seen

Enforced by the stackmap plugin's `no-truncate.mjs`, which denies a pipeline
whose later stages include `grep`, `head`, `tail`, `sed`, `awk`, `cut`, `sort`,
`uniq`, `tr`, `column`, `less`, `more`, `fold`, `nl`, `rg`, `ag` or `ack` unless
`tee` is the stage immediately after the producer.

A filter on a live stream discards the part that mattered before anyone can see
it, and the command has to be run again to get it back. A filter on a file does
not, because the file can be read again. So:

- Run the command and read all of its output.
- Capture large output first: `<command> 2>&1 | tee /tmp/out.txt`, then filter or
  Read the file. Filtering the saved file is fine.
- Read part of a file with Read's `offset` and `limit`.

Two things the hook does not catch, which are still violations:

- A filter reached through another program, `docker compose run app grep …`
  among them. The guard reads the command, not what the command runs.
- A file read or edited by script — `node -e`, `python -c`, `sed -i` — rather
  than with Read, Edit and Write.

## 3. Everything runs in a container

`mix` is not run on the host. Dependencies and build artifacts live in named
Docker volumes compiled against the image's OTP, and the database is reachable
only on the compose network. A host-side `mix` command will fail to resolve the
hostname `db`, which is the intended behaviour.

    docker compose up -d                      # start db + app
    docker compose run --rm app mix test      # or any other mix task
    docker compose run --rm app mix precommit # the full gate
    docker compose logs -f app                # server output

The host publishes one port: **4100**, mapped to Phoenix's 4000 inside the
container. Postgres is not published at all. Both defaults were already taken
on this machine — 4000 by `homelab-iab`, 5432 by the homelab Postgres — and
nothing in that stack may be disturbed.

Source is bind-mounted, so edits on the host reload in the running container
without a restart.

## 4. Errors surface. Nothing is hidden from the user.

There are no other clients, servers, or consuming systems. Nothing depends on
this that must be kept from falling over. Errors are how the system is
understood, so they must reach the user intact.

Never write:

- A `rescue`, `catch`, or `try` that returns a default in place of the error.
- A catch-all clause that swallows an unmatched value.
- A retry that hides a persistent failure behind eventual success.
- A fallback path taken silently when the intended path fails.
- "For backwards compatibility" — there is nothing to be compatible with.
- A default value substituted for data that should have been present.

Let it raise. Let it crash. A loud failure in the right place is worth more
than a quiet success in the wrong one.

This is not a licence to skip error handling that the user asked for, and it
does not apply to conditions that are genuinely expected and specified — a
missing optional file, a deliberately nullable field. The distinction is
whether the condition is part of the design or a surprise. Surprises surface.

## 5. Do not assume. Verify, or say you did not.

- Do not state a fact about a package, a version, an API, or a file without
  having read it in this session. Read it.
- Do not report a claim as unverified when verifying it is available. Verify it.
- Do not report work as complete when part of it was skipped. Say what was
  skipped and why.
- Do not describe a result you have not seen, including from a subagent.
- When two sources disagree, resolve it directly rather than reporting the
  disagreement.

## 6. Scope

Do what was asked. Ask when a choice would materially change the work and the
answer is not inferable. Do not widen scope, and do not narrow it silently — if
part of the work is blocked, complete the rest and say plainly what was left.
