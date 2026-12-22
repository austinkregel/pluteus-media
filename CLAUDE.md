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

A document states what is true. A comment states what the code does or why it
must do it. Neither narrates how it came to be written. If the history matters
to the reader, it is in version control.

Writing the rule is not the same as following it. Before finishing any file,
re-read it for sentences whose subject is the document, the code, or a previous
version of either.

### Page text

Every word a person reads in the interface — headings, labels, helper text,
empty states, flash messages, `aria-label`s, `title`s, error pages, and any
string built in code that reaches one of them — states a fact about the
person's things, or what a control does to them. It never explains the
interface.

Never write, on a page:

- Why the interface shows, hides, offers or refuses something. "No file is held
  for this, so there is no page to turn to." The fact is "No file is held for
  this." The rest is the interface defending itself.
- What the interface does not do. "Nothing is joined from here."
- The page or the interface as the subject. "This cannot be gone through by
  language." "This deployment serves no surface for it." ("Here" meaning the
  household's library is a fact: "Nobody here is known by that name yet.")
- How the system works inside, where the person does not act on it. "A file
  name is not taken as a number on its own, so the episode joined its series
  without a place." The fact is "The episode joined its series without a
  place."
- Advice on using the interface. "Removing a facet from the rail will search
  more widely." (Telling a screen reader where the results of what was typed
  are is not advice: "Two people found here. The down arrow reaches them.")
- A spec, a section number or a design rule.

Write:

- The fact, and stop. "Never succeeded." "Timed out after 60 min." "4 of 6
  protected."
- For an empty state, what is true and when or how it changes. "No backups of
  /config yet. The first one runs tonight at 04:00."
- For a control, what using it does to the person's things. "Changing it moves
  every route." "Synapse stops until the files have moved."
- For a control that cannot be used, what it needs. "Needs a valid certificate
  for homelab.kregel.dev first."
- "So" and "because" only for a consequence the person acts on. "Two of these
  recordings can't be told apart, and nobody has chosen, so the one on the album
  plays. Play that one from now on?"

Where spec-10 requires a surface to say why (§12.2's subtitles among them), the
why is a fact about the holding or the setting — "The audio is in English." —
and not a sentence about what the interface did.

The Pluteus prototype canvas, https://claude.ai/artifact/JhYiEUSwmVZ7VHaKycA1VW,
is the reference for page text where this rule leaves a choice open. Its
boards' visible text is the voice, except where a board sentence breaks this
rule: the Artist board's "Nothing is joined from here." is one, and the rule
wins. Its sticky notes and the HTML comments inside its boards are design
rationale: a page sentence that restates one is the violation above, however
accurate. The Homelab-in-a-box canvas,
https://claude.ai/artifact/HZmbL91C6ZG4eYoto1XfkX, is the model of the same
voice across a whole product.

Before finishing a template or a module that composes page text, read each
sentence a person will see and delete every clause whose subject is the
interface rather than the person's things.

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
