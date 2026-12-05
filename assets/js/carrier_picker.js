import { cachedCarriers, findCarriers, loadCarriers } from "./carrier_search.mjs"

const automatic = { id: "", name: "Detect automatically" }
const pageSize = 8

export const CarrierPicker = {
  mounted() {
    this.input = this.el.querySelector("[role=combobox]")
    this.field = document.getElementById(this.input.id + "-value")
    this.popup = this.el.querySelector(".carrier-popup")
    this.list = this.el.querySelector("[role=listbox]")
    this.hint = this.el.querySelector(".carrier-hint")
    this.status = this.el.querySelector("[role=status]")
    this.clear = this.el.querySelector(".carrier-clear")
    this.retry = this.el.querySelector(".carrier-retry")
    this.pages = this.el.querySelector(".carrier-pages")
    this.range = this.pages.querySelector("[data-range]")
    this.previous = this.pages.querySelector("[data-previous]")
    this.next = this.pages.querySelector("[data-next]")
    this.sequence = 0
    this.updated()
    this.suggested = event => this.choose(event.detail)
    this.el.addEventListener("parcelio:pick-carrier", this.suggested)

    this.input.onfocus = () => {
      if (this.input.value === this.label) this.input.select()
      if (this.popup.hidden) this.search()
    }
    this.input.oninput = event => {
      // Only the hidden carrier ID participates in LiveView form changes.
      event.stopPropagation()
      const value = this.input.value.trim()
      this.input.setCustomValidity(value && value !== this.label ? "Choose a carrier or use automatic detection." : "")
      this.clear.hidden = !this.id && !this.input.value
      this.search()
    }
    this.input.onchange = event => event.stopPropagation()
    this.el.onkeydown = event => {
      if (event.target === this.input || event.key === "Escape") this.keydown(event)
    }
    this.input.onclick = () => { if (this.popup.hidden) this.search() }
    this.el.onfocusout = event => {
      if (this.el.contains(event.relatedTarget)) return
      if (!this.input.value.trim() && this.id) this.choose(automatic)
      else this.close()
    }
    this.el.onmousedown = event => {
      if (event.target.closest("[role=option], button")) event.preventDefault()
    }
    this.list.onclick = event => {
      const option = event.target.closest("[role=option]")
      if (option) this.choose(this.items[Number(option.dataset.index)])
    }
    this.clear.onclick = () => {
      this.input.focus()
      this.choose(automatic)
    }
    this.retry.onclick = () => {
      this.input.focus()
      this.search()
    }
    this.previous.onclick = () => this.turnPage(-1)
    this.next.onclick = () => this.turnPage(1)
    if (document.activeElement === this.input) this.search()
  },

  updated() {
    const { value, label, invalid } = this.el.dataset
    if (value !== this.serverId || label !== this.serverLabel) {
      this.serverId = value
      this.serverLabel = label
      if (this.id !== value || this.label !== label) {
        this.id = value
        this.label = label
        this.restore()
      }
    }
    if (invalid === "true") {
      this.input.setAttribute("aria-invalid", "true")
      this.input.setAttribute("aria-describedby", this.input.id + "-errors")
    } else {
      this.input.removeAttribute("aria-invalid")
      this.input.removeAttribute("aria-describedby")
    }
  },

  search() {
    clearTimeout(this.timer)
    const sequence = ++this.sequence
    const query = this.input.value.trim()
    this.popup.hidden = false
    this.input.setAttribute("aria-expanded", "true")
    const url = this.el.dataset.directory
    const cached = cachedCarriers(url)
    if (cached) {
      this.showResults(cached, query)
      return
    }
    this.results = []
    this.pages.hidden = true
    const initial = query ? [] : [automatic]
    this.renderMatches(initial, "Loading carriers…")
    this.timer = setTimeout(async () => {
      try {
        const directory = await loadCarriers(url)
        if (sequence !== this.sequence) return
        this.showResults(directory, query)
      } catch {
        if (sequence === this.sequence) this.renderMatches(initial, "Couldn’t load the carrier directory.", true)
      }
    }, 90)
  },

  showResults(directory, query) {
    this.results = findCarriers(directory, query)
    this.showAutomatic = !query
    this.renderPage(0)
  },

  turnPage(step) {
    const page = this.page + step
    if (!this.results.length || page < 0 || page * pageSize >= this.results.length) return
    this.input.focus()
    this.renderPage(page)
  },

  renderPage(page) {
    this.page = page
    const start = page * pageSize
    const total = this.results.length
    const end = Math.min(start + pageSize, total)
    const items = this.results.slice(start, end)
    if (this.showAutomatic && page === 0) items.unshift(automatic)
    this.renderMatches(items, items.length ? "" : "No matching carriers.")
    this.pages.hidden = total <= pageSize
    if (!this.pages.hidden) {
      const range = `${start + 1}–${end} of ${total.toLocaleString()} carriers`
      this.range.textContent = range
      this.status.textContent = range
      this.previous.disabled = page === 0
      this.next.disabled = end === total
    }
  },

  renderMatches(items, hint, failed = false) {
    this.items = items
    this.active = -1
    this.input.removeAttribute("aria-activedescendant")
    const options = items.map((item, index) => {
      const option = document.createElement("li")
      option.id = this.list.id + "-" + index
      option.dataset.index = index
      option.setAttribute("role", "option")
      option.setAttribute("aria-selected", "false")
      option.textContent = item.name
      if (items.some(other => other !== item && other.name === item.name)) {
        const code = document.createElement("small")
        code.textContent = item.id
        option.append(code)
      }
      return option
    })
    this.list.replaceChildren(...options)
    this.list.scrollTop = 0
    this.hint.textContent = hint
    this.hint.hidden = !hint
    this.retry.hidden = !failed
    this.status.textContent = hint || (items.length === 1 ? "1 match shown." : items.length + " matches shown.")
  },

  keydown(event) {
    if (event.isComposing) return
    if (event.key === "Escape" && !this.popup.hidden) {
      event.preventDefault()
      event.stopPropagation()
      if (event.target !== this.input) this.input.focus()
      this.restore()
    } else if (!this.popup.hidden && (event.key === "PageDown" || event.key === "PageUp")) {
      event.preventDefault()
      this.turnPage(event.key === "PageDown" ? 1 : -1)
    } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault()
      if (this.popup.hidden) this.search()
      const count = this.items.length
      if (!count) return
      const up = event.key === "ArrowUp"
      const index = this.active < 0 ? (up ? count - 1 : 0) : (this.active + (up ? -1 : 1) + count) % count
      this.list.children[this.active]?.setAttribute("aria-selected", "false")
      this.active = index
      const option = this.list.children[index]
      option.setAttribute("aria-selected", "true")
      this.input.setAttribute("aria-activedescendant", option.id)
      option.scrollIntoView({ block: "nearest" })
    } else if (event.key === "Enter" && !this.popup.hidden) {
      event.preventDefault()
      const item = this.items[Math.max(this.active, 0)]
      if (item) this.choose(item)
    }
  },

  choose(item) {
    const changed = this.field.value !== item.id
    this.id = item.id
    this.label = item.id ? item.name : ""
    this.field.value = item.id
    this.restore()
    if (changed) this.field.dispatchEvent(new Event("input", { bubbles: true }))
  },

  restore() {
    this.input.value = this.label
    this.input.setCustomValidity("")
    this.clear.hidden = !this.id
    this.close()
  },

  close() {
    clearTimeout(this.timer)
    this.sequence++
    this.popup.hidden = true
    this.input.setAttribute("aria-expanded", "false")
    this.input.removeAttribute("aria-activedescendant")
    this.status.textContent = ""
  },

  destroyed() {
    this.el.removeEventListener("parcelio:pick-carrier", this.suggested)
    this.close()
  },
}
