// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//
// If you have dependencies that try to import CSS, esbuild will generate a separate `app.css` file.
// To load it, simply add a second `<link>` to your `root.html.heex` file.

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/pluteus"
import topbar from "../vendor/topbar"

// spec-10 §17.7's focus obligations. LiveView protects only a focused form input from a
// patch, so the focused element's identity is recorded here and restored after a patch, a
// route change and a reconnection.
//
// Where the element is gone, focus moves to the nearest surviving sibling in document
// order, failing that its container, failing that the surface's first focusable, in the
// order §17.7 fixes.
const focusable = "a[href], button, input, select, textarea, [tabindex]:not([tabindex='-1'])"

// What the person was on, kept beside the hook rather than in it. A route change replaces
// the view and mounts the hook afresh on the new one, and what was focused has to outlive
// that to be restored there.
const held = {id: null, order: null}

// An element focus can actually land on. A control drawn for the other breakpoint is laid
// out as nothing and a disabled one refuses focus, and either chosen as the target would
// leave focus on the body exactly as if nothing had been restored.
const reachable = (element) =>
  !!element && !element.disabled && element.getClientRects().length > 0

const Focus = {
  mounted() {
    this.el.addEventListener("focusin", (event) => {
      held.id = event.target.id || null
      held.order = held.id ? [...this.el.querySelectorAll(focusable)].map((e) => e.id) : null
    })
    this.restore()
  },

  updated() {
    this.restore()
  },

  reconnected() {
    this.restore()
  },

  restore() {
    if (!held.id) return
    const same = this.el.querySelector(`#${CSS.escape(held.id)}`)
    if (reachable(same)) return same.focus()

    const order = held.order || []
    const survivor = order
      .slice(order.indexOf(held.id) + 1)
      .map((id) => id && this.el.querySelector(`#${CSS.escape(id)}`))
      .find(reachable)

    const target = survivor || [...this.el.querySelectorAll(focusable)].find(reachable)
    if (target) target.focus()
    else if (this.el.tabIndex >= 0) this.el.focus()
  }
}

// A field finding someone, and what it found as native buttons beneath it. Focus moves for
// real: the down arrow from the field reaches the first, the arrows move between them, the
// up arrow from the first and Escape go back to the field, and a printable key goes back
// to the field with the character it types. Enter in the field never submits the form,
// since what was typed is a search and a name is added only by the button that says so.
//
// The field carries what the list beneath it was found for. Until that is what the field
// holds — the field sends after a pause, and the answer takes a round trip — the list is
// answering earlier text, so it is made inert and the line beneath the field says it is
// looking: no key, pointer or tab reaches what was found for something else. The same four
// directions, confirm and back serve a remote, and the down arrow past the last offer
// leaves the list for whatever follows it.
const Finder = {
  mounted() {
    this.el.addEventListener("keydown", (event) => this.key(event))
    this.el.addEventListener("input", (event) => {
      if (event.target === this.field()) this.mark()
    })
    // A patch replaces the list and moves `data-found` without any input event, so the
    // fieldset is watched for both.
    this.observer = new MutationObserver(() => this.mark())
    this.observer.observe(this.el, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: ["data-found"]
    })
    this.mark()
    this.el.addEventListener("click", (event) => {
      if (!event.target.closest("[data-offer]")) return
      // The server empties the field it found from; a field with focus is not patched, so
      // it is emptied here to say the same, and focus returns to it for the next name.
      const field = this.field()
      field.value = ""
      field.focus()
    })
  },

  destroyed() { this.observer.disconnect() },

  field() { return this.el.querySelector("input[data-found]") },

  offers() { return [...this.el.querySelectorAll("[data-offer]")] },

  stale() {
    const field = this.field()
    return field.value.trim() !== field.dataset.found
  },

  mark() {
    const stale = this.stale()
    const list = this.el.querySelector("[data-offers]")
    if (list) {
      list.inert = stale
      list.toggleAttribute("aria-busy", stale)
    }
    this.el.querySelector("[data-found-words]").hidden = stale
    this.el.querySelector("[data-looking]").hidden = !stale
  },

  // The control after the list in the document's order, which is where the down arrow
  // goes from the last offer.
  after(last) {
    const all = [...document.querySelectorAll(focusable)].filter(reachable)
    return all[all.indexOf(last) + 1]
  },

  key(event) {
    const field = this.field()
    const offers = this.offers()
    const at = offers.indexOf(event.target)

    if (event.target === field) {
      if (event.key === "Enter") {
        event.preventDefault()
      } else if (event.key === "ArrowDown" && offers.length > 0 && !this.stale()) {
        event.preventDefault()
        offers[0].focus()
      } else if (event.key === "Escape" && field.value !== "") {
        event.preventDefault()
        field.value = ""
        field.dispatchEvent(new Event("input", {bubbles: true}))
      }
    } else if (at >= 0) {
      if (event.key === "ArrowDown") {
        event.preventDefault()
        const next = at < offers.length - 1 ? offers[at + 1] : this.after(offers[at])
        if (next) next.focus()
      } else if (event.key === "ArrowUp") {
        event.preventDefault()
        if (at === 0) field.focus()
        else offers[at - 1].focus()
      } else if (event.key === "Escape") {
        event.preventDefault()
        field.focus()
      } else if (event.key.length === 1 && !event.ctrlKey && !event.metaKey && !event.altKey && event.key !== " ") {
        field.focus()
      }
    }
  }
}

// A listbox, whose options are values (Annex A A.9.3). It is one tab stop, which the
// server puts on the chosen option or else the first, and which follows focus here. The up
// and down arrows, Home and End move among the options; Enter or Space chooses the one
// focused, as a click does. Moving does not choose, since choosing a track changes what
// plays. A remote has no Tab, so the down arrow past the last option and the up arrow
// before the first leave the list for the control beside it in the document's order
// (spec-10 §17.5).
const Listbox = {
  mounted() {
    this.el.addEventListener("focusin", (event) => this.rove(event.target))
    this.el.addEventListener("keydown", (event) => this.key(event))
  },

  options() { return [...this.el.querySelectorAll("[role=option]")] },

  rove(option) {
    if (option.getAttribute("role") !== "option") return
    this.options().forEach((each) => { each.tabIndex = each === option ? 0 : -1 })
  },

  // The control before or after an option in the document's order. A patch can return the
  // stop to the chosen option while focus is on another, so the focused one is made the
  // stop first, or it would not be among the focusable controls counted from.
  beside(option, by) {
    this.rove(option)
    const all = [...document.querySelectorAll(focusable)].filter(reachable)
    return all[all.indexOf(option) + by]
  },

  key(event) {
    const options = this.options()
    const at = options.indexOf(event.target)
    if (at < 0) return

    const last = options.length - 1
    const to = {
      ArrowDown: () => (at < last ? options[at + 1] : this.beside(options[at], 1)),
      ArrowUp: () => (at > 0 ? options[at - 1] : this.beside(options[at], -1)),
      Home: () => options[0],
      End: () => options[last]
    }

    if (event.key in to) {
      event.preventDefault()
      const next = to[event.key]()
      if (next) next.focus()
    } else if (event.key === "Enter" || event.key === " ") {
      event.preventDefault()
      options[at].click()
    }
  }
}

// A waveform artefact is a peak array rather than a picture, so band 3 draws it. The ink
// comes from the computed colour, which follows the theme and survives forced colours.
const Waveform = {
  mounted() { this.draw() },
  updated() { this.draw() },

  draw() {
    fetch(this.el.dataset.src)
      .then((response) => {
        if (!response.ok) throw new Error(`the waveform was not served: ${response.status}`)
        return response.json()
      })
      .then(({peaks}) => {
        const canvas = this.el
        const width = canvas.clientWidth
        if (!width || !peaks.length) return

        canvas.width = width
        const context = canvas.getContext("2d")
        const middle = canvas.height / 2
        const step = Math.max(width / peaks.length, 1)

        context.clearRect(0, 0, width, canvas.height)

        // spec-10 §10.2: where a link named a region, the region is shown on the medium.
        // The band is drawn under the peaks so it reads as the ground they stand on.
        const {from, to} = canvas.dataset
        if (from !== undefined && to !== undefined) {
          const left = parseFloat(from) * width
          const span = Math.max((parseFloat(to) - parseFloat(from)) * width, 2)
          context.fillStyle = getComputedStyle(canvas).getPropertyValue("--sys-color-fill-subtle-strong")
          context.fillRect(left, 0, span, canvas.height)
        }

        context.fillStyle = getComputedStyle(canvas).color

        peaks.forEach((peak, index) => {
          const half = (peak / 255) * middle
          context.fillRect((index / peaks.length) * width, middle - half, step, half * 2)
        })
      })
  }
}

// Said the way the bar says it, so the client's drawing and the server's rendering agree.
// Hours where there are hours, as PluteusWeb.Surfaces.Medium.clock/1 says them: the two
// drawings are of one position and have to read alike.
const clock = (milliseconds) => {
  const total = Math.floor(milliseconds / 1000)
  const hours = Math.floor(total / 3600)
  const minutes = Math.floor(total / 60) % 60
  const seconds = String(total % 60).padStart(2, "0")

  if (hours === 0) return `${minutes}:${seconds}`

  return `${hours}:${String(minutes).padStart(2, "0")}:${seconds}`
}

// A length in words, for where it is heard rather than read, as
// PluteusWeb.Surfaces.Medium.in_words/1 says it: "1 hour 12 minutes 40 seconds".
const spoken = (milliseconds) => {
  const total = Math.floor(milliseconds / 1000)
  const parts = [
    [Math.floor(total / 3600), "hour"],
    [Math.floor(total / 60) % 60, "minute"],
    [total % 60, "second"]
  ].filter(([figure]) => figure !== 0)

  if (!parts.length) return "0 seconds"

  return parts.map(([figure, unit]) => `${figure} ${figure === 1 ? unit : unit + "s"}`).join(" ")
}

// A figure the server renders onto an element. One missing is a render that left it off,
// and is said rather than replaced by a figure nothing here chose.
const figure = (element, name) => {
  const value = element.dataset[name]
  if (value === undefined || value === "") throw new Error(`#${element.id} carries no data-${name}`)

  return Number(value)
}

// A name set among the interface's words, isolated as PluteusWeb.Words.isolated/1 isolates
// it, so its direction is its own script's (spec-10 §7) and a patch reads as the render.
const isolated = (name) => String.fromCodePoint(0x2068) + name + String.fromCodePoint(0x2069)

// §12.3's controls for a surface holding its own medium. On the transport rather than
// the element, because the controls act on the element and the transport holds both.
const Player = {
  mounted() {
    this.medium = document.getElementById(this.el.dataset.medium)
    if (!this.medium) return

    this.back = figure(this.el, "back")
    this.forward = figure(this.el, "forward")

    this.position = this.el.querySelector("#player-position")
    this.elapsed = this.el.querySelector("#player-elapsed")
    this.remaining = this.el.querySelector("#player-remaining")
    this.play = this.el.querySelector("[data-act=play]")
    this.playGlyph = this.el.querySelector("[data-glyph=play]")
    this.pauseGlyph = this.el.querySelector("[data-glyph=pause]")
    this.volume = this.el.querySelector("#player-volume")
    this.mute = this.el.querySelector("[data-act=mute]")
    this.frames = this.el.querySelector("#player-trickplay")

    // Until this runs the controls reach nothing, and one that is available and does
    // nothing is a lie (§17.3).
    this.el.querySelectorAll("[data-act], input[type=range]").forEach((control) => {
      control.disabled = false
    })

    this.el.addEventListener("click", (event) => this.pressed(event))
    this.position.addEventListener("input", () => this.scrub())
    this.position.addEventListener("change", () => this.hidden())
    this.position.addEventListener("blur", () => this.hidden())
    this.position.addEventListener("pointerleave", () => this.hidden())
    this.volume.addEventListener("input", () => this.louder())

    this.medium.addEventListener("loadedmetadata", () => this.measured())
    this.medium.addEventListener("timeupdate", () => this.moved())
    this.medium.addEventListener("play", () => this.drawn())
    this.medium.addEventListener("pause", () => this.drawn())
    this.medium.addEventListener("volumechange", () => this.drawn())

    // Whether the bytes play is the browser's answer and nothing else can establish it,
    // so the one that says they do not is told to the server rather than left in a
    // console: §16.1 puts a failure on the surface it happened on.
    this.medium.addEventListener("error", () => this.refused())

    this.measured()
    this.drawn()
  },

  pressed(event) {
    const control = event.target.closest("[data-act]")
    if (!control) return

    const acts = {
      play: () => (this.medium.paused ? this.medium.play() : this.medium.pause()),
      back: () => this.seek(this.medium.currentTime - this.back / 1000),
      forward: () => this.seek(this.medium.currentTime + this.forward / 1000),
      mute: () => (this.medium.muted = !this.medium.muted),
      fullscreen: () => this.fullscreen()
    }

    const act = acts[control.dataset.act]
    if (act) act()
  },

  // A browser that refuses leaves the page as it was rather than being told it worked.
  fullscreen() {
    const box = this.medium.parentElement || this.medium

    if (document.fullscreenElement) {
      document.exitFullscreen()
    } else if (box.requestFullscreen) {
      box.requestFullscreen().catch(() => {})
    }
  },

  seek(seconds) {
    const extent = this.medium.duration
    if (!isFinite(extent)) return

    this.medium.currentTime = Math.min(Math.max(seconds, 0), extent)
  },

  scrub() {
    this.seek(Number(this.position.value) / 1000)
    this.shown(Number(this.position.value))
  },

  // §11.3's frames, as a window onto the sprite: the position decides which frame, and
  // the frame's place in the sprite decides where the window looks. Nothing is drawn
  // past the last frame the sprite holds, because a frame that is not there would be
  // whatever the tiling left in that corner.
  shown(milliseconds) {
    if (!this.frames) return

    const data = this.frames.dataset
    const width = Number(data.frameWidth)
    const height = Number(data.frameHeight)
    const columns = Number(data.columns)
    const at = Math.floor(milliseconds / Number(data.interval))

    if (at >= Number(data.frames)) return this.hidden()

    // A sprite's frames are the medium's own, so the thumbnail is as wide as it is tall
    // in the same proportion; this is the width it is drawn at.
    const scale = 160 / width
    const column = at % columns
    const row = Math.floor(at / columns)

    this.frames.style.width = `${Math.round(width * scale)}px`
    this.frames.style.height = `${Math.round(height * scale)}px`
    this.frames.style.backgroundImage = `url(${data.at})`
    this.frames.style.backgroundSize = `${columns * width * scale}px auto`
    this.frames.style.backgroundPosition =
      `-${Math.round(column * width * scale)}px -${Math.round(row * height * scale)}px`

    // Over the thumb, kept inside the track at either end so the frame never hangs off
    // the surface.
    const along = (Number(this.position.value) - Number(this.position.min)) /
      Math.max(Number(this.position.max) - Number(this.position.min), 1)

    this.frames.style.left = `calc(${(along * 100).toFixed(2)}% - ${Math.round(width * scale / 2)}px)`
    this.frames.hidden = false
  },

  hidden() {
    if (this.frames) this.frames.hidden = true
  },

  louder() {
    this.medium.volume = Number(this.volume.value) / 100
    this.medium.muted = this.medium.volume === 0
  },

  // The length the element reads is the length the slider runs to, which the server
  // may have had none of to render.
  measured() {
    const extent = this.medium.duration

    if (isFinite(extent)) {
      this.position.max = Math.round(extent * 1000)
      this.remaining.textContent = clock(extent * 1000)
    }
  },

  moved() {
    const at = Math.round(this.medium.currentTime * 1000)
    const extent = isFinite(this.medium.duration) ? this.medium.duration * 1000 : null

    this.position.value = at
    this.position.setAttribute(
      "aria-valuetext",
      extent ? `${spoken(at)} of ${spoken(extent)}` : `${spoken(at)}, of a length not recorded`
    )
    this.elapsed.textContent = clock(at)
  },

  // A control's name and its glyph say what pressing it will do, not what is happening.
  drawn() {
    const paused = this.medium.paused

    this.play.setAttribute("aria-label", paused ? "Play" : "Pause")
    this.playGlyph.classList.toggle("hidden", !paused)
    this.pauseGlyph.classList.toggle("hidden", paused)
    this.mute.setAttribute("aria-pressed", String(this.medium.muted))
    this.mute.setAttribute("aria-label", this.medium.muted ? "Unmute" : "Mute")
    this.volume.value = Math.round((this.medium.muted ? 0 : this.medium.volume) * 100)
    this.volume.setAttribute("aria-valuetext", `${this.volume.value} per cent`)
  },

  // What the element itself says went wrong, which is the only account there is of it.
  // The codes are the media element's own and mean nothing to a person, so the server
  // words them; the message the browser supplies is sent with it because it is often the
  // only thing naming the codec.
  refused() {
    const error = this.medium.error

    this.pushEvent("medium-refused", {
      code: error ? error.code : null,
      said: error && error.message ? error.message : ""
    })
  }
}

// On the bar rather than the element, because §12.3's controls act on the element and
// the bar holds both. The server owns the queue, the entry and the position.
const MediaSession = {
  mounted() {
    this.reportedAt = 0

    this.bind()
    this.follow()
  },

  updated() {
    this.bind()
    this.follow()

    // A patch redraws the chapter line and the controls from the position the server last
    // rendered, which is behind the element while it plays. An entry that cannot be played
    // is drawn with no element at all.
    if (!this.medium()) return

    const {parts} = this.state()
    if (parts.length && this.holding(parts) >= 0) this.drawn(this.elapsed())
  },

  medium() {
    return this.el.querySelector("#transport-medium")
  },

  // Once per element: `updated` runs on every patch, and a listener added twice reports
  // twice. Which element is listened to is remembered here rather than marked on it, since
  // a patch takes away any attribute the server did not render.
  bind() {
    const medium = this.medium()

    if (medium && this.listening !== medium) {
      this.listening = medium
      medium.addEventListener("timeupdate", () => this.advanced())
      medium.addEventListener("ended", () => this.ended())
    }

    if (this.bound) return
    this.bound = true

    this.on("#transport-position", "input", (control) => this.seek(parseInt(control.value, 10)))
    this.on("#transport-back", "click", () => this.nudge(-figure(this.el, "back")))
    this.on("#transport-forward", "click", () => this.nudge(figure(this.el, "forward")))
    this.on("#transport-volume", "input", (control) => this.setVolume(control))
    this.on("#transport-mute", "click", (control) => this.toggleMute(control))

    this.roving()
    this.stepping()
  },

  // A reading's previous and next step by chapter. Which chapter is playing is known
  // here and nowhere else, so the stepping is the hook's: past the first or the last
  // chapter the press goes on to the entry beside it, which is the server's to move to.
  stepping() {
    this.el.addEventListener("click", (event) => {
      const control = event.target.closest("[data-chapter]")
      if (!control || control.disabled) return

      const {chapters} = this.state()
      const by = control.dataset.chapter === "next" ? 1 : -1
      const target = this.chapterAt(chapters, this.elapsed()) + by

      if (target >= 0 && target < chapters.length) {
        this.drawn(chapters[target].start_ms)
        this.seek(chapters[target].start_ms)
      } else if (control.dataset.entry === "true") {
        this.pushEvent(by > 0 ? "transport-next" : "transport-previous", {})
      }
    })
  },

  // The last chapter to begin at or before a position. A position before the first
  // begins is counted in the first, since there is no chapter before it to be in.
  chapterAt(chapters, position) {
    let at = 0
    chapters.forEach((chapter, index) => {
      if (chapter.start_ms <= position) at = index
    })
    return at
  },

  // What the controls and the line beneath the name say about the chapter a position is
  // in. Run as the reading plays and after every patch, which redraws both from the
  // position the server last rendered.
  chaptered(elapsed) {
    const {chapters} = this.state()
    if (!chapters.length) return null

    const at = this.chapterAt(chapters, elapsed)
    const previous = this.el.querySelector("#transport-previous")
    const next = this.el.querySelector("#transport-next")

    if (previous) previous.disabled = at === 0 && previous.dataset.entry !== "true"
    if (next) next.disabled = at === chapters.length - 1 && next.dataset.entry !== "true"

    return {chapter: chapters[at], at, of: chapters.length}
  },

  on(selector, event, handle) {
    const control = this.el.querySelector(selector)
    if (control) control.addEventListener(event, () => handle(control))
  },

  measured() {
    const slider = this.el.querySelector("#transport-position")

    return slider && parseInt(slider.max, 10) > 0
  },

  // Where in the sequence, which is what the slider and the server both speak in: every
  // part before the one the element holds, and how far into that one it is.
  elapsed() {
    const {from, parts} = this.state()

    return this.before(parts, this.part(parts)) + this.medium().currentTime * 1000 - from
  },

  // Which of the parts the element holds. Read from what it loaded rather than from its
  // `src` attribute: the server renders none, so a patch takes the attribute away while
  // the resource it named goes on playing. One it holds that is none of them is a state
  // nothing here produces, and is said rather than read as the first.
  part(parts) {
    const index = this.holding(parts)

    if (index < 0) throw new Error(`the element holds ${this.medium().currentSrc}, which is no part of this holding`)

    return index
  },

  holding(parts) {
    const loaded = this.medium().currentSrc

    return parts.findIndex((part) => this.address(part) === loaded)
  },

  address(part) {
    return new URL(part.src, window.location.href).href
  },

  // How long the parts before one run. A sequence is played only where every part but
  // the last is measured, so each of these has a length.
  before(parts, index) {
    return parts.slice(0, index).reduce((sum, part) => sum + part.duration_ms, 0)
  },

  // One file of a reading ending is not the reading ending: the next part takes over
  // where it left off, and the holding is finished only when the last part is. The
  // position moves with it, so the deployment is not left speaking of the part before.
  ended() {
    const {parts, res} = this.state()

    // A source the entry does not hold ending is the one it is leaving, not this one.
    if (this.holding(parts) < 0) return

    const index = this.part(parts)

    if (index === parts.length - 1) return this.finished()

    const medium = this.medium()
    const at = this.before(parts, index + 1)

    medium.src = parts[index + 1].src
    medium.play().catch((cause) => this.pushEvent("transport-refused", {why: `${cause}`}))

    this.reportedAt = at
    this.reached = at
    this.pushEvent("transport-position", {res: res, position_ms: at})
  },

  seek(elapsed) {
    const {from, parts} = this.state()
    const {part, offset} = this.within(parts, elapsed)
    const medium = this.medium()

    // Another part is another source, and loading one leaves the element paused. A seek
    // moves where the person is listening; it does not stop them listening.
    if (medium.currentSrc !== this.address(part)) {
      const playing = !medium.paused

      medium.src = part.src
      medium.addEventListener(
        "loadedmetadata",
        () => {
          medium.currentTime = (from + offset) / 1000
          if (playing) medium.play().catch((cause) => this.pushEvent("transport-refused", {why: `${cause}`}))
        },
        {once: true}
      )
    } else {
      medium.currentTime = (from + offset) / 1000
    }

    this.reportedAt = elapsed
    this.reached = Math.floor(elapsed)
    this.pushEvent("transport-position", {res: this.state().res, position_ms: this.reached})
  },

  nudge(by) {
    const control = this.el.querySelector("#transport-position")
    const bounded = Math.min(Math.max(this.elapsed() + by, 0), parseInt(control.max, 10))

    this.drawn(bounded)
    this.seek(bounded)
  },

  setVolume(control) {
    const per_cent = parseInt(control.value, 10)

    this.medium().volume = per_cent / 100
    control.setAttribute("aria-valuetext", `${per_cent} per cent`)

    this.el.querySelector("#transport-volume-level").textContent = `${per_cent}%`

    const mute = this.el.querySelector("#transport-mute")
    if (mute) mute.setAttribute("aria-pressed", per_cent === 0 ? "true" : "false")
  },

  // The name states the action it will perform (§12.3), so it reads Unmute while muted.
  toggleMute(control) {
    const medium = this.medium()
    medium.muted = !medium.muted

    control.setAttribute("aria-pressed", medium.muted ? "true" : "false")
    control.setAttribute("aria-label", medium.muted ? "Unmute" : "Mute")
  },

  roving() {
    const toolbar = this.el.querySelector("#transport-controls")
    if (!toolbar) return

    const stops = () => [...toolbar.querySelectorAll("button:not([disabled])")]

    toolbar.addEventListener("keydown", (event) => {
      const moves = {ArrowRight: 1, ArrowLeft: -1}
      if (!(event.key in moves)) return

      const here = stops().indexOf(document.activeElement)
      if (here < 0) return

      event.preventDefault()
      const all = stops()
      all[(here + moves[event.key] + all.length) % all.length].focus()
    })
  },

  // The parts, the bounds and where the server says the person is.
  state() {
    const {parts, from, to, position, moved, speed, interval, res} = this.medium().dataset

    return {
      parts: JSON.parse(parts),
      from: from === undefined || from === "" ? 0 : parseInt(from, 10),
      to: to === undefined || to === "" ? null : parseInt(to, 10),
      position: parseInt(position, 10),
      moved: parseInt(moved, 10),
      speed: parseFloat(speed),
      chapters: JSON.parse(this.medium().dataset.chapters),
      interval: parseInt(interval, 10),
      res,
      playing: this.medium().dataset.playing === "true"
    }
  },

  // Which part holds a position in the sequence, and how far into it. A position past
  // every part is refused rather than clamped.
  within(parts, position) {
    let remaining = position

    for (let index = 0; index < parts.length; index++) {
      const length = parts[index].duration_ms

      // The last part, or the only one, absorbs whatever is left: a holding in one file
      // knows its own length and the server did not have to state it.
      if (length === null || index === parts.length - 1 || remaining < length) {
        return {part: parts[index], offset: remaining}
      }

      remaining -= length
    }

    throw new Error(`position ${position} is past every part of this holding`)
  },

  // Every patch runs this, so it moves the element only where the server has moved it —
  // an entry taken up, a chapter pressed — or where the element holds no part to play
  // from. The position the server renders goes stale while something plays, so a patch
  // for any other reason leaves the element where it is, in whichever part it has
  // reached.
  follow() {
    if (!this.medium()) return

    const {parts, from, position, playing, moved, speed} = this.state()
    if (!parts.length) return

    const medium = this.medium()

    // §12.3's speed changes no rendition, so it is the element's to apply. The default rate
    // is set too, because loading another part resets the rate to it.
    medium.defaultPlaybackRate = speed
    medium.playbackRate = speed

    if (moved !== this.moved || this.holding(parts) < 0) {
      const {part, offset} = this.within(parts, position)

      if (medium.currentSrc !== this.address(part)) medium.src = part.src

      this.seekTo = from + offset
      this.reached = position
      this.moved = moved
    }

    if (this.seekTo !== undefined) {
      const target = this.seekTo
      this.seekTo = undefined

      const seek = () => {
        medium.currentTime = target / 1000
      }

      if (medium.readyState > 0) seek()
      else medium.addEventListener("loadedmetadata", seek, {once: true})
    }

    // The rejection says what went wrong — a gesture refused, a source unsupported, a
    // decode that failed — and guessing one of them for all of them would report a cause
    // nobody established.
    if (playing) medium.play().catch((cause) => this.pushEvent("transport-refused", {why: `${cause}`}))
    else medium.pause()
  },

  advanced() {
    const {to, interval, res, parts} = this.state()
    const at = this.medium().currentTime * 1000

    // Between another entry's parts arriving and its source loading, the element goes on
    // reporting the time of the source it is leaving, which is no position in this one.
    if (this.holding(parts) < 0) return

    // The end of the region is the end of this entry, which the element does not know:
    // the file goes on past it.
    if (to !== null && at >= to) {
      this.medium().pause()
      return this.finished()
    }

    const elapsed = this.elapsed()
    this.drawn(elapsed)

    // Nothing recorded how long this is, which §13.2's thresholds measure against.
    if (!this.measured()) return

    // §20's interval is how often the deployment is told, not how often the bar moves.
    if (elapsed - this.reportedAt < interval) return

    this.reportedAt = elapsed
    this.reached = Math.floor(elapsed)
    this.pushEvent("transport-position", {res: res, position_ms: this.reached})
  },

  // Drawn here rather than rendered: the bar moves with the element, not with a report.
  drawn(elapsed) {
    const slider = this.el.querySelector("#transport-position")
    const elapsedAt = this.el.querySelector("#transport-elapsed")
    if (!slider) return

    const whole = parseInt(slider.max, 10)
    const through = whole > 0 ? `${spoken(elapsed)} of ${spoken(whole)}` : `${spoken(elapsed)}, of a length not recorded`
    const chaptered = this.chaptered(elapsed)

    slider.value = Math.floor(elapsed)
    slider.setAttribute("aria-valuetext", chaptered ? `${through}, in chapter ${isolated(chaptered.chapter.name)}` : through)

    if (elapsedAt) elapsedAt.textContent = clock(elapsed)

    // Said as the server says it, so a render and a patch agree.
    const line = this.el.querySelector("#transport-chapter")
    if (line && chaptered) {
      const said = whole > 0 ? `${clock(elapsed)} of ${clock(whole)}` : clock(elapsed)
      line.textContent = `Chapter ${isolated(chaptered.chapter.name)}, ${chaptered.at + 1} of ${chaptered.of} · ${said}`
    }
  },

  finished() {
    this.reportedAt = 0
    this.pushEvent("transport-finished", {res: this.state().res})
  }
}

// A list shown further: focus goes to the first entry the step brought. The server names
// an entry it has just rendered, so one that is not there is said rather than passed over.
window.addEventListener("phx:focus-entry", ({detail: {id}}) => {
  const entry = document.getElementById(id)
  if (!entry) throw new Error(`#${id} was named to be focused and is not on the page`)
  entry.focus()
})

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, Finder, Focus, Listbox, MediaSession, Player, Waveform},
})

// Show progress bar on live navigation and form submits.
//
// topbar paints a canvas, so it needs a resolved colour rather than a variable, and
// the colour is read again on each show because a theme change between two
// navigations would otherwise leave the bar in the previous theme. No shadow: A.6
// makes a shadow decorative and it does not survive forced colours, so there is
// nothing to spend a hardcoded colour on.
const ring = () =>
  getComputedStyle(document.documentElement).getPropertyValue("--sys-color-focus-ring").trim()

window.addEventListener("phx:page-loading-start", _info => {
  topbar.config({barColors: {0: ring()}})
  topbar.show(300)
})
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// The lines below enable quality of life phoenix_live_reload
// development features:
//
//     1. stream server logs to the browser console
//     2. click on elements to jump to their definitions in your code editor
//
if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs()

    // Open configured PLUG_EDITOR at file:line of the clicked element's HEEx component
    //
    //   * click with "c" key pressed to open at caller location
    //   * click with "d" key pressed to open at function component definition location
    let keyDown
    window.addEventListener("keydown", e => keyDown = e.key)
    window.addEventListener("keyup", _e => keyDown = null)
    window.addEventListener("click", e => {
      if(keyDown === "c"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtCaller(e.target)
      } else if(keyDown === "d"){
        e.preventDefault()
        e.stopImmediatePropagation()
        reloader.openEditorAtDef(e.target)
      }
    }, true)

    window.liveReloader = reloader
  })
}

