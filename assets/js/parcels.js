const inboxReturnKey = "parcelio:inbox-return"

export const ShipmentInbox = {
  mounted() {
    this.toggle = () => this.el.querySelector("#toggle-shipment-filters")
    this.panel = () => this.el.querySelector("#shipment-filter-panel")
    this.showFilters = (open) => {
      this.toggle().setAttribute("aria-expanded", String(open))
    }

    this.click = (event) => {
      if (event.target.closest("#toggle-shipment-filters")) {
        const open = this.toggle().getAttribute("aria-expanded") !== "true"
        this.showFilters(open)
        if (open) this.panel().querySelector("select")?.focus()
      }
      if (event.target.closest("#clear-shipment-filters")) {
        const query = this.el.querySelector("#filter_query")
        if (query) {
          query.value = ""
          query.focus()
        }
      }

      const link = event.target.closest("[data-shipment-link]")
      if (!link || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return

      const filter = Object.fromEntries(
        ["query", "stage", "carrier"].map((key) => [
          key,
          this.el.querySelector("#filter_" + key)?.value || "",
        ]),
      )

      try {
        // Keep tracking searches out of URLs, request logs and browser history.
        sessionStorage.setItem(inboxReturnKey, JSON.stringify({
          list: this.el.dataset.listKey,
          row: link.closest("li").id,
          filter,
          filtersOpen: this.toggle()?.getAttribute("aria-expanded") === "true",
          scroll: window.scrollY,
        }))
      } catch {
        // The list works when browser storage is unavailable.
      }
    }

    this.keydown = (event) => {
      if (event.key !== "Escape" || this.toggle()?.getAttribute("aria-expanded") !== "true") return
      if (!this.panel().contains(event.target) && event.target !== this.toggle()) return
      this.showFilters(false)
      this.toggle().focus()
    }

    this.el.addEventListener("click", this.click)
    this.el.addEventListener("keydown", this.keydown)
    this.restoreList()
  },

  restoreList() {
    let previous
    try {
      previous = JSON.parse(sessionStorage.getItem(inboxReturnKey))
      sessionStorage.removeItem(inboxReturnKey)
    } catch {
      return
    }

    if (previous?.list !== this.el.dataset.listKey) return

    const restore = () => requestAnimationFrame(() => {
      if (!this.el.isConnected) return
      if (this.toggle()) this.showFilters(previous.filtersOpen)
      window.scrollTo(0, previous.scroll)
      const rowLink = document.getElementById(previous.row)?.querySelector("a")
      const focusTarget = rowLink || this.el.querySelector("h1")
      focusTarget?.focus({ preventScroll: true })
    })

    if (Object.values(previous.filter).some(Boolean)) {
      this.pushEvent("filter", { filter: previous.filter }, restore)
    } else {
      restore()
    }
  },

  destroyed() {
    this.el.removeEventListener("click", this.click)
    this.el.removeEventListener("keydown", this.keydown)
  },
}

export const ParcelRecord = {
  mounted() {
    const menu = this.el.querySelector("#parcel-action-menu")
    const trigger = menu?.querySelector("summary")
    const copy = this.el.querySelector("#copy-tracking")
    const feedback = this.el.querySelector("#tracking-copy-feedback")
    const number = this.el.querySelector("#parcel-tracking-number")
    const closeMenu = (restoreFocus) => {
      menu.open = false
      if (restoreFocus) trigger.focus()
    }

    this.copy = async () => {
      clearTimeout(this.copyTimer)
      try {
        await navigator.clipboard.writeText(number.textContent.trim())
        feedback.textContent = "Tracking number copied."
      } catch {
        const selection = window.getSelection()
        const range = document.createRange()
        range.selectNodeContents(number)
        selection.removeAllRanges()
        selection.addRange(range)
        feedback.textContent = "Tracking number selected. Use your device’s Copy command."
      }
      this.copyTimer = setTimeout(() => { feedback.textContent = "" }, 4000)
    }

    this.click = (event) => {
      if (!menu?.open) return
      if (!menu.contains(event.target)) {
        closeMenu(menu.contains(document.activeElement))
      } else if (event.target.closest("a, button")) {
        requestAnimationFrame(() => {
          if (!event.defaultPrevented && menu.isConnected) closeMenu(menu.contains(document.activeElement))
        })
      }
    }

    this.keydown = (event) => {
      if (event.key === "Escape" && menu?.open) {
        event.preventDefault()
        closeMenu(menu.contains(document.activeElement))
      }
    }

    this.focusout = (event) => {
      if (menu.open && event.relatedTarget && !menu.contains(event.relatedTarget)) closeMenu(false)
    }

    copy.addEventListener("click", this.copy)
    document.addEventListener("click", this.click)
    document.addEventListener("keydown", this.keydown)
    menu?.addEventListener("focusout", this.focusout)
    this.cleanUp = () => {
      copy.removeEventListener("click", this.copy)
      document.removeEventListener("click", this.click)
      document.removeEventListener("keydown", this.keydown)
      menu?.removeEventListener("focusout", this.focusout)
      clearTimeout(this.copyTimer)
    }

    this.localizeCountry()
    this.labelShareAction()
    if (!this.el.closest("[inert]")) this.el.querySelector("h1")?.focus({ preventScroll: true })
  },

  updated() {
    this.localizeCountry()
    this.labelShareAction()
  },

  labelShareAction() {
    const label = this.el.querySelector("[data-share-label]")
    if (label) label.textContent = navigator.share ? "Share update" : "Copy update"
  },

  localizeCountry() {
    const cell = this.el.querySelector("[data-country-code]")
    const code = cell?.dataset.countryCode
    if (!code || !/^[a-z]{2}$/i.test(code) || !Intl.DisplayNames) return
    const regions = new Intl.DisplayNames([document.documentElement.lang], {
      type: "region",
      fallback: "none",
    })
    const name = regions.of(code.toUpperCase())
    if (name && cell.textContent !== name) cell.textContent = name
  },

  destroyed() {
    this.cleanUp()
  },
}

export const ParcelDialog = {
  updated() {
    for (const field of this.el.querySelectorAll('[aria-invalid="true"]')) {
      let disclosure = field.closest("details")
      while (disclosure && this.el.contains(disclosure)) {
        disclosure.open = true
        disclosure = disclosure.parentElement.closest("details")
      }
    }
  },

  destroyed() {
    requestAnimationFrame(() => document.querySelector(this.el.dataset.returnFocus)?.focus())
  },
}

document.addEventListener("click", async event => {
  const box = event.target.closest("[data-share-snapshot]")?.closest("details")
  if (!box) return
  const name = box.querySelector("[data-share-name]")
  const text = [
    name?.checked && box.querySelector("[data-snapshot-name]").textContent,
    box.querySelector("[data-snapshot]").textContent,
  ].filter(Boolean).join("\n")
  const feedback = box.querySelector("[data-share-feedback]")
  try {
    if (navigator.share) await navigator.share({ text })
    else await navigator.clipboard.writeText(text)
    feedback.textContent = navigator.share ? "Shared." : "Update copied."
  } catch (error) {
    if (error.name !== "AbortError") feedback.textContent = "Select the preview to copy the update."
  }
})
