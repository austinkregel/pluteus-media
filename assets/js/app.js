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

// A button that copies the field its `data-copies` names, and says so in the element its
// `data-says` names. Browsers give a page the clipboard only over HTTPS or on localhost, so
// on any other page the field's own selection is copied.
const Copy = {
  mounted() {
    this.el.addEventListener("click", () => {
      const field = document.getElementById(this.el.dataset.copies)
      const says = document.getElementById(this.el.dataset.says)

      field.select()
      this.copied(field).then(
        () => { says.textContent = "Copied" },
        (error) => { says.textContent = `Not copied: ${error.message}` }
      )
    })
  },

  async copied(field) {
    if (navigator.clipboard) return navigator.clipboard.writeText(field.value)
    if (!document.execCommand("copy")) throw new Error("this browser does not allow it here")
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

// A holding in several files is one sequence, and a position is against the whole of it.
// These convert between a position and a file with an offset within it, for an element that
// holds one file at a time.
const Sequence = {
  address: (part) => new URL(part.src, window.location.href).href,

  // Which of the parts the element holds, or -1 where it holds none of them. `currentSrc`
  // and not the `src` attribute, which a LiveView patch removes while the file plays on.
  holding: (medium, parts) =>
    parts.findIndex((part) => Sequence.address(part) === medium.currentSrc),

  part(medium, parts) {
    const index = Sequence.holding(medium, parts)
    if (index < 0) throw new Error(`the element holds ${medium.currentSrc}, which is no part of this holding`)

    return index
  },

  // How long the parts before one run. Only the part of a holding in one file may be
  // unmeasured, so each of these has a length.
  before: (parts, index) => parts.slice(0, index).reduce((sum, part) => sum + part.duration_ms, 0),

  // Where in the sequence the element is, in milliseconds.
  elapsed: (medium, parts) =>
    Sequence.before(parts, Sequence.part(medium, parts)) + medium.currentTime * 1000,

  // Which part holds a position in the sequence, and how far into it. The last part takes
  // whatever is left, as does a part with no length.
  within(parts, position) {
    let remaining = position

    for (let index = 0; index < parts.length; index++) {
      const length = parts[index].duration_ms

      if (length === null || index === parts.length - 1 || remaining < length) {
        return {part: parts[index], offset: remaining}
      }

      remaining -= length
    }

    throw new Error(`position ${position} is past every part of this holding`)
  },

  // Takes the element to a position in the sequence, loading another part where it has to,
  // and calls `settled` once it is there. Loading a part leaves the element paused.
  go(medium, parts, position, settled) {
    const {part, offset} = Sequence.within(parts, position)

    const place = () => {
      medium.currentTime = offset / 1000
      settled()
    }

    if (medium.currentSrc === Sequence.address(part) && medium.readyState > 0) return place()

    medium.src = part.src
    medium.addEventListener("loadedmetadata", place, {once: true})
  }
}

// Whether the system asks for less motion (spec-10 §17.8).
const still = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches

// How long full screen's controls stay over the picture once nobody is using them.
const IDLE_AFTER = 3000

// §12.3's controls for a surface holding its own medium. On the transport rather than
// the element, because the controls act on the element and the transport holds both.
//
// The element outlives the controls when the page moves to the next episode, so `gone`
// removes every listener when the controls are destroyed.
const Player = {
  mounted() {
    this.medium = document.getElementById(this.el.dataset.medium)
    if (!this.medium) throw new Error(`#${this.el.dataset.medium} is not on the page for the controls to act on`)

    this.stage = this.medium.closest("#player-stage")
    this.back = figure(this.el, "back")
    this.forward = figure(this.el, "forward")
    this.small = figure(this.el, "small")
    this.large = figure(this.el, "large")
    this.interval = figure(this.el, "interval")
    this.parts = JSON.parse(this.el.dataset.parts)

    // Both are absent where the holding is the whole of what carries it.
    this.from = Number(this.el.dataset.from || 0)
    this.to = this.el.dataset.to ? Number(this.el.dataset.to) : null

    this.asked = false
    this.reportedAt = null
    this.gone = new AbortController()

    this.position = this.el.querySelector("#player-position")
    this.reached = this.el.querySelector("#player-elapsed")
    this.length = this.el.querySelector("#player-remaining")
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

    const on = (target, event, handle) =>
      target.addEventListener(event, handle, {signal: this.gone.signal})

    on(this.el, "click", (event) => this.pressed(event))
    on(this.el, "player:go", (event) => this.seek(event.detail.to))
    on(this.position, "input", () => this.scrub())
    on(this.position, "keydown", (event) => this.stepped(event))
    on(this.position, "change", () => this.hidden())
    on(this.position, "blur", () => this.hidden())
    on(this.position, "pointerleave", () => this.hidden())
    on(this.volume, "input", () => this.louder())

    on(this.medium, "loadedmetadata", () => this.measured())
    on(this.medium, "timeupdate", () => this.advanced())
    on(this.medium, "seeked", () => this.landed())
    on(this.medium, "play", () => {
      this.asked = true
      this.drawn()
    })
    on(this.medium, "pause", () => this.paused())
    on(this.medium, "ended", () => this.ended())
    on(this.medium, "volumechange", () => this.drawn())
    on(this.medium, "click", () => this.toggle())

    // Whether the bytes play is the browser's answer and nothing else can establish it,
    // so the one that says they do not is told to the server rather than left in a
    // console: §16.1 puts a failure on the surface it happened on.
    on(this.medium, "error", () => this.refused())

    on(document, "fullscreenchange", () => this.staged())
    on(this.stage, "pointermove", () => this.used())
    on(this.stage, "keydown", () => this.used())
    on(this.stage, "focusin", () => this.used())

    this.drawn()
    this.staged()
    this.captioned()

    // Opening at a position is not a seek of the person's, so it is not reported.
    this.settling = true
    Sequence.go(this.medium, this.parts, this.from + figure(this.el, "at"), () => {
      this.moved()
      if (this.el.dataset.starting === "true") this.start()
    })
  },

  // The controls are drawn once, and the server moves only what it says of the subtitles.
  updated() { this.captioned() },

  destroyed() {
    this.gone.abort()
    clearTimeout(this.idling)
  },

  // The subtitles button says whether they are shown, and is unavailable where there are
  // none to show.
  captioned() {
    const toggle = this.el.querySelector("[data-act=subtitles]")
    const {subtitles} = this.el.dataset

    toggle.disabled = subtitles === "none"
    toggle.setAttribute("aria-pressed", String(subtitles === "shown"))
    toggle.setAttribute("aria-label", subtitles === "none" ? "Subtitles: none to show" : "Subtitles")
  },

  pressed(event) {
    const control = event.target.closest("[data-act]")
    if (!control) return

    const acts = {
      play: () => this.toggle(),
      back: () => this.seek(this.elapsed() - this.back),
      forward: () => this.seek(this.elapsed() + this.forward),
      mute: () => (this.medium.muted = !this.medium.muted),
      subtitles: () =>
        this.pushEvent("prefer", {
          key: "subtitle_visibility",
          value: this.el.dataset.subtitles === "shown" ? "off" : "on"
        }),
      fullscreen: () => this.fullscreen()
    }

    const act = acts[control.dataset.act]
    if (act) act()
  },

  toggle() {
    if (this.asked) {
      this.asked = false
      this.medium.pause()
    } else {
      this.start()
    }
  },

  // `asked` is whether the person wants it playing. The element itself is paused while the
  // next file loads.
  //
  // The browser reports a start overtaken by a pause or a seek as an AbortError, which is
  // not a failure.
  start() {
    this.asked = true
    this.medium.play().catch((cause) => {
      if (cause.name === "AbortError") return

      this.asked = false
      this.drawn()
      this.pushEvent("medium-not-started", {cause: cause.name, why: `${cause}`})
    })
  },

  // Safari on iPhone puts only a video element full screen, with its own controls.
  fullscreen() {
    if (!this.stage.requestFullscreen) return this.medium.webkitEnterFullscreen()

    const done = document.fullscreenElement
      ? document.exitFullscreen()
      : this.stage.requestFullscreen()

    done.catch((cause) => this.pushEvent("medium-not-staged", {why: `${cause}`}))
  },

  staged() {
    const on = document.fullscreenElement === this.stage

    this.el.querySelector("#player-fullscreen").textContent = on ? "Leave full screen" : "Full screen"
    this.used()
  },

  // Full screen hides the controls once nobody has used them for a while and the picture is
  // playing. The pointer, a key or focus brings them back.
  used() {
    clearTimeout(this.idling)
    this.idle(false)

    if (document.fullscreenElement !== this.stage) return
    this.idling = setTimeout(() => this.idle(!this.medium.paused), IDLE_AFTER)
  },

  idle(idle) {
    this.el.classList.toggle("opacity-0", idle)
    this.stage.style.cursor = idle ? "none" : ""
    this.stage.dispatchEvent(new Event("player:idle"))
  },

  // Where in the holding the element is, and how long the holding runs: the server's figure
  // where it has one, and the element's own for a holding in one file nothing measured.
  elapsed() {
    return Sequence.elapsed(this.medium, this.parts) - this.from
  },

  extent() {
    const held = Number(this.position.max)
    if (held > 0) return held

    return isFinite(this.medium.duration) ? Math.round(this.medium.duration * 1000) : null
  },

  // A person's own move, reported by `landed` when the element gets there.
  seek(position) {
    const extent = this.extent()
    const to = Math.max(extent === null ? position : Math.min(position, extent), 0)

    this.settling = false
    this.sought = true
    Sequence.go(this.medium, this.parts, this.from + to, () => this.asked && this.start())
    this.drawnAt(to)
  },

  scrub() {
    this.seek(Number(this.position.value))
    this.shown(Number(this.position.value))
  },

  // §12.3's small and large steps for the keys. The slider's own step is a second.
  stepped(event) {
    const steps = {
      ArrowLeft: -this.small,
      ArrowDown: -this.small,
      ArrowRight: this.small,
      ArrowUp: this.small,
      PageDown: -this.large,
      PageUp: this.large
    }

    if (!(event.key in steps)) return

    event.preventDefault()
    this.seek(Number(this.position.value) + steps[event.key])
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

  measured() {
    const extent = this.extent()
    if (extent === null) return

    this.position.max = extent
    this.length.textContent = clock(extent)
  },

  // Until the next file has loaded, the element reports the time of the one it is leaving.
  advanced() {
    if (Sequence.holding(this.medium, this.parts) < 0) return

    const at = this.elapsed()

    // A holding that is a region of a file ends before the file does.
    if (this.to !== null && at >= this.to - this.from) {
      this.medium.pause()
      return this.finished()
    }

    this.moved()

    if (this.medium.paused || Math.abs(at - (this.reportedAt ?? -Infinity)) < this.interval) return
    this.report(true)
  },

  moved() {
    this.drawnAt(this.elapsed())
  },

  drawnAt(position) {
    const at = Math.max(Math.round(position), 0)
    const extent = this.extent()

    this.position.value = at
    this.position.setAttribute(
      "aria-valuetext",
      extent ? `${spoken(at)} of ${spoken(extent)}` : `${spoken(at)}, of a length not recorded`
    )
    this.reached.textContent = clock(at)
  },

  // §13.1: reported at the server's interval, on a seek and on a pause.
  report(playing) {
    const at = Math.max(Math.floor(this.elapsed()), 0)

    this.reportedAt = at
    this.pushEvent("medium-position", {position_ms: at, playing: playing})
  },

  landed() {
    if (this.settling || !this.sought) return (this.settling = false)

    this.sought = false
    this.report(this.asked)
  },

  // Fired for a headphone's button, the system's controls and the end of a file alike. The
  // end of a file is handled by `ended`.
  paused() {
    this.used()

    if (this.medium.ended || Sequence.holding(this.medium, this.parts) < 0) return this.drawn()

    this.asked = false
    this.drawn()
    if (this.reportedAt !== null) this.report(false)
  },

  // The next file takes over when one ends, and the holding is finished when the last is.
  ended() {
    const index = Sequence.part(this.medium, this.parts)
    if (index === this.parts.length - 1) return this.finished()

    Sequence.go(this.medium, this.parts, Sequence.before(this.parts, index + 1), () => this.asked && this.start())
  },

  finished() {
    this.asked = false
    this.reportedAt = null
    this.drawn()
    this.pushEvent("medium-finished", {position_ms: Math.max(Math.floor(this.elapsed()), 0), still: still()})
  },

  // A control's name and its glyph say what pressing it will do, not what is happening.
  drawn() {
    const paused = !this.asked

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

// How long a change to how captions look is shown where nothing is being said.
const PREVIEW_FOR = 4000

// The cues of the subtitle track in use, drawn over the picture as the person asked for
// them (§17.4). The browser reads the track and says which cues are current; its own
// drawing of them is off, except on iPhone, whose full screen draws nothing but the
// element.
const Captions = {
  mounted() {
    this.medium = document.getElementById(this.el.dataset.medium)
    this.stage = this.medium.closest("#player-stage")
    this.room = this.el.querySelector("#player-captions-cues")
    this.looks = this.look()
    this.alone = false
    this.gone = new AbortController()

    const on = (target, event, handle) =>
      target.addEventListener(event, handle, {signal: this.gone.signal})

    on(this.medium, "loadedmetadata", () => this.draw())
    on(this.medium, "seeked", () => this.draw())
    on(this.medium, "webkitbeginfullscreen", () => this.native(true))
    on(this.medium, "webkitendfullscreen", () => this.native(false))
    on(this.stage, "player:idle", () => this.place())

    this.sizing = new ResizeObserver(() => this.place())
    this.sizing.observe(this.el)

    this.follow()
  },

  updated() {
    this.follow()

    const looks = this.look()
    if (looks === this.looks) return

    this.looks = looks
    this.preview()
  },

  destroyed() {
    this.gone.abort()
    this.track?.gone.abort()
    this.sizing.disconnect()
    clearTimeout(this.previewing)
  },

  look() {
    return `${this.el.dataset.ink} ${this.el.getAttribute("style")}`
  },

  // Takes up the track the server drew into the element, which is another element whenever
  // the track in use changes.
  follow() {
    const {track: id} = this.el.dataset
    const element = id ? document.getElementById(id) : null

    if (element !== (this.track?.element ?? null)) {
      this.track?.gone.abort()
      this.track = element && {element, text: element.track, gone: new AbortController()}

      if (element) {
        const {signal} = this.track.gone
        element.addEventListener("load", () => this.draw(), {signal})
        element.addEventListener("error", () => this.pushEvent("captions-not-loaded", {}), {signal})
        element.track.addEventListener("cuechange", () => this.draw(), {signal})
      }
    }

    this.mode()
    this.draw()
  },

  native(alone) {
    this.alone = alone
    this.mode()
  },

  mode() {
    if (this.track) this.track.text.mode = this.alone && this.shown() ? "showing" : "hidden"
  },

  shown() { return this.el.dataset.shown === "true" },

  // The cues current where the element is. A holding in several files has the subtitles of
  // its first, so while it plays another there are none.
  current() {
    if (!this.track?.text.cues) return []
    if (new URL(this.el.dataset.source, window.location.href).href !== this.medium.currentSrc) return []

    const at = this.medium.currentTime
    return [...this.track.text.cues].filter((cue) => cue.startTime <= at && at < cue.endTime)
  },

  // §17.4 has a setting previewed against real content: the line nearest to here, over the
  // picture. A holding with no subtitles is given a line that says what it is.
  preview() {
    clearTimeout(this.previewing)
    this.previewing = setTimeout(() => {
      this.previewing = null
      this.draw()
    }, PREVIEW_FOR)

    this.draw()
  },

  nearest() {
    const at = this.medium.currentTime
    const away = (cue) => Math.max(cue.startTime - at, at - cue.endTime, 0)

    return [...(this.track?.text.cues ?? [])].reduce(
      (near, cue) => (near && away(near) <= away(cue) ? near : cue),
      null
    )
  },

  draw() {
    const cues = this.shown() ? this.current() : []
    const at = {top: [], bottom: [], placed: []}

    if (cues.length === 0 && this.previewing) {
      const near = this.nearest()
      at.bottom.push(this.box(near ? near.getCueAsHTML() : "This is how captions look."))
    }

    cues.forEach((cue) => {
      const box = this.box(cue.getCueAsHTML())

      if (cue.line === "auto") at.bottom.push(this.aligned(box, cue))
      else if (cue.snapToLines) at.top.push(this.aligned(box, cue))
      else at.placed.push(this.pointed(box, cue))
    })

    Object.entries(at).forEach(([where, boxes]) => this.held(where).replaceChildren(...boxes))
    this.place()
  },

  held(where) { return this.room.querySelector(`[data-cues=${where}]`) },

  box(said) {
    const box = document.createElement("div")
    const ink = document.createElement("span")

    ink.className = this.el.dataset.ink
    ink.append(said)
    box.append(ink)

    return box
  },

  aligned(box, cue) {
    const sides = {left: "flex-start", right: "flex-end"}
    if (cue.align in sides) {
      box.style.alignSelf = sides[cue.align]
      box.style.textAlign = cue.align
    }

    return box
  },

  // A cue with a point of its own: its top edge, and the side of it that its alignment
  // names.
  pointed(box, cue) {
    const along = {left: 0, center: -50, right: -100}[cue.align]

    Object.assign(box.style, {
      position: "absolute",
      width: "max-content",
      maxWidth: "100%",
      top: `${cue.line}%`,
      left: `${cue.position}%`,
      textAlign: cue.align,
      transform: `translateX(${along}%)`
    })
    box.dataset.line = cue.line

    return box
  },

  // The cues are laid out over the picture itself, which full screen leaves bands around,
  // and clear of full screen's controls while those are over it.
  place() {
    const {clientWidth: across, clientHeight: down} = this.el
    const ratio = this.medium.videoWidth / this.medium.videoHeight || across / down
    const width = Math.min(across, down * ratio)
    const height = width / ratio
    const top = (down - height) / 2

    Object.assign(this.room.style, {
      width: `${width}px`,
      height: `${height}px`,
      left: `${(across - width) / 2}px`,
      top: `${top}px`
    })

    const room = this.room.getBoundingClientRect()
    const floor = Math.min(height * 0.96, this.controls() - room.top)

    this.held("bottom").style.bottom = `${height - floor}px`

    const taken = [...this.held("top").children, ...this.held("bottom").children]
      .map((box) => box.firstChild.getBoundingClientRect())

    for (const box of this.held("placed").children) this.settle(box, room, floor, taken)
  },

  // The top of full screen's controls, or nowhere while they are not over the picture.
  controls() {
    if (document.fullscreenElement !== this.stage) return Infinity

    const controls = this.stage.querySelector("[phx-hook=Player]")
    return controls.classList.contains("opacity-0") ? Infinity : controls.getBoundingClientRect().top
  },

  // Keeps a placed cue inside the picture, and above any cue it would cover. Captions are
  // drawn at the person's size rather than the size the place was written for.
  settle(box, room, floor, taken) {
    const {width, height} = box.getBoundingClientRect()
    const within = (at, most) => Math.max(Math.min(at, most), 0)
    const intended = within((Number(box.dataset.line) / 100) * room.height, floor - height)

    box.style.marginLeft = "0px"
    const left = box.getBoundingClientRect().left - room.left
    box.style.marginLeft = `${within(left, room.width - width) - left}px`

    const beside = box.getBoundingClientRect()
    let top = intended
    let over

    while ((over = taken.find((held) =>
      held.left < beside.right && held.right > beside.left &&
      held.top - room.top < top + height - 1 && held.bottom - room.top > top + 1
    ))) {
      top = over.top - room.top - height
      if (top < 0) break
    }

    box.style.top = `${top < 0 ? intended : top}px`
    taken.push(box.getBoundingClientRect())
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
  // twice. A patch removes any attribute the server did not render, so the hook keeps which
  // element it listens to.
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

    return Sequence.elapsed(this.medium(), parts) - from
  },

  holding(parts) {
    return Sequence.holding(this.medium(), parts)
  },

  // One file of a reading ending is not the reading ending: the next part takes over
  // where it left off, and the holding is finished only when the last part is. The
  // position moves with it, so the deployment is not left speaking of the part before.
  ended() {
    const {parts, res} = this.state()

    // A source the entry does not hold ending is the one it is leaving, not this one.
    if (this.holding(parts) < 0) return

    const medium = this.medium()
    const index = Sequence.part(medium, parts)

    if (index === parts.length - 1) return this.finished()

    const at = Sequence.before(parts, index + 1)

    medium.src = parts[index + 1].src
    medium.play().catch((cause) => this.pushEvent("transport-refused", {why: `${cause}`}))

    this.reportedAt = at
    this.reached = at
    this.pushEvent("transport-position", {res: res, position_ms: at})
  },

  seek(elapsed) {
    const {from, parts} = this.state()
    const {part, offset} = Sequence.within(parts, elapsed)
    const medium = this.medium()

    // Another part is another source, and loading one leaves the element paused. A seek
    // moves where the person is listening; it does not stop them listening.
    if (medium.currentSrc !== Sequence.address(part)) {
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
      const {part, offset} = Sequence.within(parts, position)

      if (medium.currentSrc !== Sequence.address(part)) medium.src = part.src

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
    this.pushEvent("transport-finished", {res: this.state().res, still: still()})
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
  hooks: {...colocatedHooks, Captions, Copy, Finder, Focus, Listbox, MediaSession, Player, Waveform},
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

