const root = document.documentElement
const accentFormat = /^#[0-9a-f]{6}$/i

export const AccentPicker = {
  mounted() {
    const colorInput = this.el.querySelector("#accent-custom")
    const hexInput = this.el.querySelector("#accent-hex")
    const swatches = Array.from(this.el.querySelectorAll("[data-accent]"))
    const selection = this.el.querySelector("[data-accent-selection]")
    const reset = this.el.querySelector("#reset-accent")
    const feedback = this.el.querySelector("#appearance-feedback")
    const defaultAccent = reset.dataset.default
    let accent = root.style.getPropertyValue("--accent").trim() || defaultAccent

    const report = (message, error = false) => {
      feedback.textContent = message
      feedback.classList.toggle("settings-error", error)
    }

    const applyAccent = (color) => {
      if (color === defaultAccent) root.style.removeProperty("--accent")
      else root.style.setProperty("--accent", color)
    }

    const renderAccent = () => {
      applyAccent(accent)
      colorInput.value = accent
      hexInput.value = accent
      hexInput.removeAttribute("aria-invalid")
      for (const swatch of swatches) {
        swatch.setAttribute("aria-pressed", String(swatch.dataset.accent === accent))
      }
      const preset = swatches.find((swatch) => swatch.dataset.accent === accent)
      selection.textContent = preset?.getAttribute("aria-label") || "Custom " + accent.toUpperCase()
      reset.disabled = defaultAccent === accent
    }

    const saveAccent = (color) => {
      this.pushEvent("save-accent", { color }, ({ saved }) => {
        if (saved) {
          accent = color
          report("Accent saved.")
        } else {
          report("The color couldn’t be saved. Try again.", true)
        }
        renderAccent()
      })
    }

    const saveHex = () => {
      const input = hexInput.value.trim().toLowerCase()
      const value = input.startsWith("#") ? input : "#" + input
      if (accentFormat.test(value)) {
        saveAccent(value)
      } else {
        hexInput.setAttribute("aria-invalid", "true")
        report(`Enter a six-digit hex color, such as ${defaultAccent}.`, true)
        hexInput.focus()
      }
    }

    this.change = ({ target }) => {
      if (target === colorInput) saveAccent(target.value)
    }

    this.click = ({ target }) => {
      const preset = target.closest("[data-accent]")
      if (preset) saveAccent(preset.dataset.accent)
      if (target.closest("#reset-accent")) saveAccent(defaultAccent)
      if (target.closest("#apply-accent")) saveHex()
    }

    this.input = ({ target }) => {
      if (target === colorInput) {
        applyAccent(target.value)
        hexInput.value = target.value
      }
      if (target === hexInput || target === colorInput) {
        hexInput.removeAttribute("aria-invalid")
        report("")
      }
    }

    this.keydown = (event) => {
      if (event.target === hexInput && event.key === "Enter") {
        event.preventDefault()
        saveHex()
      }
    }

    renderAccent()
    this.el.addEventListener("change", this.change)
    this.el.addEventListener("click", this.click)
    this.el.addEventListener("input", this.input)
    this.el.addEventListener("keydown", this.keydown)
  },

  destroyed() {
    this.el.removeEventListener("change", this.change)
    this.el.removeEventListener("click", this.click)
    this.el.removeEventListener("input", this.input)
    this.el.removeEventListener("keydown", this.keydown)
  },
}
