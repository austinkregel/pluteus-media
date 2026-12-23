import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/pluteus"
import topbar from "../vendor/topbar"

const focusable = "a[href], button, input, select, textarea, [tabindex]:not([tabindex='-1'])"

const held = {id: null, order: null}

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

const Finder = {
  mounted() {
    this.el.addEventListener("keydown", (event) => this.key(event))
    this.el.addEventListener("input", (event) => {
      if (event.target === this.field()) this.mark()
    })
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

const clock = (milliseconds) => {
  const total = Math.floor(milliseconds / 1000)
  const hours = Math.floor(total / 3600)
  const minutes = Math.floor(total / 60) % 60
  const seconds = String(total % 60).padStart(2, "0")

  if (hours === 0) return `${minutes}:${seconds}`

  return `${hours}:${String(minutes).padStart(2, "0")}:${seconds}`
}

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

const figure = (element, name) => {
  const value = element.dataset[name]
  if (value === undefined || value === "") throw new Error(`#${element.id} carries no data-${name}`)

  return Number(value)
}

const isolated = (name) => String.fromCodePoint(0x2068) + name + String.fromCodePoint(0x2069)

const Sequence = {
  address: (part) => new URL(part.src, window.location.href).href,

  holding: (medium, parts) =>
    parts.findIndex((part) => Sequence.address(part) === medium.currentSrc),

  part(medium, parts) {
    const index = Sequence.holding(medium, parts)
    if (index < 0) throw new Error(`the element holds ${medium.currentSrc}, which is no part of this holding`)

    return index
  },

  before: (parts, index) => parts.slice(0, index).reduce((sum, part) => sum + part.duration_ms, 0),

  elapsed: (medium, parts) =>
    Sequence.before(parts, Sequence.part(medium, parts)) + medium.currentTime * 1000,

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

const still = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches

const IDLE_AFTER = 3000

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

    on(this.medium, "error", () => this.refused())

    on(document, "fullscreenchange", () => this.staged())
    on(this.stage, "pointermove", () => this.used())
    on(this.stage, "keydown", () => this.used())
    on(this.stage, "focusin", () => this.used())

    this.drawn()
    this.staged()
    this.captioned()

    this.settling = true
    Sequence.go(this.medium, this.parts, this.from + figure(this.el, "at"), () => {
      this.moved()
      if (this.el.dataset.starting === "true") this.start()
    })
  },

  updated() { this.captioned() },

  destroyed() {
    this.gone.abort()
    clearTimeout(this.idling)
  },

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

  start() {
    this.asked = true
    this.medium.play().catch((cause) => {
      if (cause.name === "AbortError") return

      this.asked = false
      this.drawn()
      this.pushEvent("medium-not-started", {cause: cause.name, why: `${cause}`})
    })
  },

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

  elapsed() {
    return Sequence.elapsed(this.medium, this.parts) - this.from
  },

  extent() {
    const held = Number(this.position.max)
    if (held > 0) return held

    return isFinite(this.medium.duration) ? Math.round(this.medium.duration * 1000) : null
  },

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

  shown(milliseconds) {
    if (!this.frames) return

    const data = this.frames.dataset
    const width = Number(data.frameWidth)
    const height = Number(data.frameHeight)
    const columns = Number(data.columns)
    const at = Math.floor(milliseconds / Number(data.interval))

    if (at >= Number(data.frames)) return this.hidden()

    const scale = 160 / width
    const column = at % columns
    const row = Math.floor(at / columns)

    this.frames.style.width = `${Math.round(width * scale)}px`
    this.frames.style.height = `${Math.round(height * scale)}px`
    this.frames.style.backgroundImage = `url(${data.at})`
    this.frames.style.backgroundSize = `${columns * width * scale}px auto`
    this.frames.style.backgroundPosition =
      `-${Math.round(column * width * scale)}px -${Math.round(row * height * scale)}px`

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

  advanced() {
    if (Sequence.holding(this.medium, this.parts) < 0) return

    const at = this.elapsed()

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

  paused() {
    this.used()

    if (this.medium.ended || Sequence.holding(this.medium, this.parts) < 0) return this.drawn()

    this.asked = false
    this.drawn()
    if (this.reportedAt !== null) this.report(false)
  },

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

  refused() {
    const error = this.medium.error

    this.pushEvent("medium-refused", {
      code: error ? error.code : null,
      said: error && error.message ? error.message : ""
    })
  }
}

const PREVIEW_FOR = 4000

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

  current() {
    if (!this.track?.text.cues) return []
    if (new URL(this.el.dataset.source, window.location.href).href !== this.medium.currentSrc) return []

    const at = this.medium.currentTime
    return [...this.track.text.cues].filter((cue) => cue.startTime <= at && at < cue.endTime)
  },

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

  controls() {
    if (document.fullscreenElement !== this.stage) return Infinity

    const controls = this.stage.querySelector("[phx-hook=Player]")
    return controls.classList.contains("opacity-0") ? Infinity : controls.getBoundingClientRect().top
  },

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

const MediaSession = {
  mounted() {
    this.reportedAt = 0

    this.bind()
    this.follow()
  },

  updated() {
    this.bind()
    this.follow()

    if (!this.medium()) return

    const {parts} = this.state()
    if (parts.length && this.holding(parts) >= 0) this.drawn(this.elapsed())
  },

  medium() {
    return this.el.querySelector("#transport-medium")
  },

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

  chapterAt(chapters, position) {
    let at = 0
    chapters.forEach((chapter, index) => {
      if (chapter.start_ms <= position) at = index
    })
    return at
  },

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

  elapsed() {
    const {from, parts} = this.state()

    return Sequence.elapsed(this.medium(), parts) - from
  },

  holding(parts) {
    return Sequence.holding(this.medium(), parts)
  },

  ended() {
    const {parts, res} = this.state()

    if (this.holding(parts) < 0) return

    const medium = this.medium()
    const index = Sequence.part(medium, parts)

    if (index === parts.length - 1) return this.finished()

    const at = Sequence.before(parts, index + 1)

    medium.src = parts[index + 1].src
    medium.play().catch((cause) => this.pushEvent("transport-refused", {cause: cause.name, why: `${cause}`}))

    this.reportedAt = at
    this.reached = at
    this.pushEvent("transport-position", {res: res, position_ms: at})
  },

  seek(elapsed) {
    const {from, parts} = this.state()
    const {part, offset} = Sequence.within(parts, elapsed)
    const medium = this.medium()

    if (medium.currentSrc !== Sequence.address(part)) {
      const playing = !medium.paused

      medium.src = part.src
      medium.addEventListener(
        "loadedmetadata",
        () => {
          medium.currentTime = (from + offset) / 1000
          if (playing) medium.play().catch((cause) => this.pushEvent("transport-refused", {cause: cause.name, why: `${cause}`}))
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

  follow() {
    if (!this.medium()) return

    const {parts, from, position, playing, moved, speed} = this.state()
    if (!parts.length) return

    const medium = this.medium()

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

    if (playing) medium.play().catch((cause) => this.pushEvent("transport-refused", {cause: cause.name, why: `${cause}`}))
    else medium.pause()
  },

  advanced() {
    const {to, interval, res, parts} = this.state()
    const at = this.medium().currentTime * 1000

    if (this.holding(parts) < 0) return

    if (to !== null && at >= to) {
      this.medium().pause()
      return this.finished()
    }

    const elapsed = this.elapsed()
    this.drawn(elapsed)

    if (!this.measured()) return

    if (elapsed - this.reportedAt < interval) return

    this.reportedAt = elapsed
    this.reached = Math.floor(elapsed)
    this.pushEvent("transport-position", {res: res, position_ms: this.reached})
  },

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

const ring = () =>
  getComputedStyle(document.documentElement).getPropertyValue("--sys-color-focus-ring").trim()

window.addEventListener("phx:page-loading-start", _info => {
  topbar.config({barColors: {0: ring()}})
  topbar.show(300)
})
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

liveSocket.connect()

window.liveSocket = liveSocket

if (process.env.NODE_ENV === "development") {
  window.addEventListener("phx:live_reload:attached", ({detail: reloader}) => {
    reloader.enableServerLogs()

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

