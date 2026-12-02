const legacyDestinations = {
  "#appearance": "/settings/appearance",
  "#polling": "/settings/tracking",
  "#delivery-intelligence": "/settings/delivery-intelligence",
  "#notifications": "/settings/notifications",
  "#account": "/settings/account",
}

function hasChanges(form) {
  if (form.dataset.dirty === "true") return true
  return Array.from(form.elements).some((field) => {
    if (field.disabled || !field.matches("input:not([type=hidden]), select, textarea")) return false
    if (field.type === "checkbox" || field.type === "radio") {
      return field.checked !== field.defaultChecked
    }
    if (field.tagName === "SELECT") {
      return Array.from(field.options).some((option) => option.selected !== option.defaultSelected)
    }
    return field.value !== field.defaultValue
  })
}

export const SettingsPage = {
  mounted() {
    if (this.el.dataset.legacy === "true") {
      window.location.replace(legacyDestinations[window.location.hash] || "/settings")
      return
    }
    this.page = this.el.dataset.page
    this.parent = this.el.dataset.parent

    this.hasUnsavedChanges = (leavingSettings) => {
      if (leavingSettings && this.el.dataset.hasDrafts === "true") return true
      return Array.from(this.el.querySelectorAll("form[data-dirty], form[data-sensitive-form]"))
        .some((form) => form.dataset.submitting !== "true" && hasChanges(form))
    }
    this.beforeNavigate = (event) => {
      if (event.detail.href === window.location.href && !event.detail.pop) return
      if (!this.hasUnsavedChanges(!event.detail.patch)) return
      if (!window.confirm("Leave this page with unsaved changes?")) event.preventDefault()
    }
    this.beforeUnload = (event) => {
      if (!this.hasUnsavedChanges(true)) return
      event.preventDefault()
      event.returnValue = true
    }
    this.submitPassword = (event) => {
      if (event.target.id === "password-form") event.target.dataset.submitting = "true"
    }
    this.el.addEventListener("submit", this.submitPassword)
    window.addEventListener("phx:before-navigate", this.beforeNavigate)
    window.addEventListener("beforeunload", this.beforeUnload)
  },

  updated() {
    if (this.el.dataset.page !== this.page) {
      const previous = this.page
      this.page = this.el.dataset.page
      const returnLink = this.page === this.parent && this.el.querySelector(`[data-settings-page="${previous}"]`)
      this.parent = this.el.dataset.parent
      if (returnLink) {
        returnLink.focus({ preventScroll: true })
        returnLink.scrollIntoView({ block: "nearest", behavior: "instant" })
      } else {
        this.el.querySelector("#settings-title").focus({ preventScroll: true })
        window.scrollTo({ top: 0, behavior: "instant" })
      }
    }
  },

  destroyed() {
    this.el.removeEventListener("submit", this.submitPassword)
    window.removeEventListener("phx:before-navigate", this.beforeNavigate)
    window.removeEventListener("beforeunload", this.beforeUnload)
  },
}
