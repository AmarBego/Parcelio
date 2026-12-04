const householdCode = /^[A-Za-z0-9_-]{43}$/

export async function exchangeHouseholdLink() {
  const form = document.getElementById("household-link-exchange")
  if (!form) return

  const message = document.getElementById("household-link-message")
  const entry = document.getElementById("household-code-entry")
  const input = document.getElementById("household-code-input")
  const invitation = form.dataset.kind === "invitation"
  entry.onsubmit = event => {
    event.preventDefault()
    const value = input.value.trim()
    return exchange(form, message, invitation ? pastedInvitation(value) : value)
  }

  const token = codeInLink(new URL(location.href), invitation)
  if (token === null) return
  history.replaceState(null, "", location.pathname)
  if (invitation && !householdCode.test(token)) {
    message.textContent = "Part of the invitation is missing. Paste the original link or enter your backup code."
    return
  }

  entry.hidden = true
  message.textContent = "Opening your secure link…"
  const submitted = await exchange(form, message, token)
  if (!submitted) entry.hidden = false
}

function pastedInvitation(value) {
  if (householdCode.test(value)) return value
  try {
    const url = new URL(value)
    if (url.origin === location.origin && url.pathname === location.pathname) return codeInLink(url, true)
  } catch {
    // Incomplete codes and links are handled by the form's validation message.
  }
  return ""
}

function codeInLink(url, invitation) {
  const fragment = url.hash.slice(1)
  const addressPart = invitation ? url.searchParams.get("code_part") : null
  // Older links carry the whole code in their fragment.
  if (addressPart === null) return fragment || null
  const half = /^[0-9a-f]{32}$/
  if (!half.test(addressPart) || !half.test(fragment)) return ""

  const bytes = (addressPart + fragment).match(/../g).map(pair => parseInt(pair, 16))
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "")
}

async function exchange(form, message, token) {
  if (!householdCode.test(token)) {
    message.textContent = form.dataset.kind === "invitation"
      ? "Paste the complete invitation link or enter the backup code."
      : "Enter the complete one-time code."
    return false
  }

  try {
    const bytes = Uint8Array.from(atob(form.dataset.publicKey), char => char.charCodeAt(0))
    const key = await crypto.subtle.importKey(
      "spki", bytes, { name: "RSA-OAEP", hash: "SHA-256" }, false, ["encrypt"]
    )
    const encoder = new TextEncoder()
    const sealed = await crypto.subtle.encrypt(
      { name: "RSA-OAEP", label: encoder.encode("parcelio/household-link/v1") },
      key, encoder.encode(token)
    )
    form.elements.namedItem("sealed_key").value = btoa(String.fromCharCode(...new Uint8Array(sealed)))
    form.submit()
    return true
  } catch {
    message.textContent = "Open this page in your browser using the Parcelio HTTPS address, then try again."
    return false
  }
}

document.addEventListener("click", async event => {
  const toggle = event.target.closest("[data-toggle-password]")
  if (toggle) {
    const password = document.getElementById(toggle.dataset.togglePassword)
    const reveal = password.type === "password"
    password.type = reveal ? "text" : "password"
    toggle.textContent = reveal ? "Hide password" : "Show password"
    toggle.setAttribute("aria-pressed", String(reveal))
    return
  }
  if (event.target.closest("#share-household-invitation")) {
    const link = document.getElementById("household-link-value")
    const feedback = document.getElementById("household-copy-feedback")
    feedback.textContent = ""
    if (navigator.share) {
      try {
        await navigator.share({ url: link.value })
        feedback.textContent = "Invitation link shared."
        return
      } catch (error) {
        if (error.name === "AbortError") return
      }
    }
    try {
      await navigator.clipboard.writeText(link.value)
      feedback.textContent = "Invitation link copied."
    } catch {
      link.focus()
      link.select()
      feedback.textContent = "Use your device’s Copy command to copy the selected invitation link."
    }
    return
  }
  const button = event.target.closest("[data-copy-from]")
  if (!button) return
  const source = document.getElementById(button.dataset.copyFrom)
  if (!source) return

  const label = button.querySelector("[data-copy-label]") || button
  const item = source.id === "household-code-value" ? "code" : "link"
  const feedback = button.closest("#household-new-link")?.querySelector("[role=status]")
  try {
    await navigator.clipboard.writeText(source.value || source.textContent.trim())
    label.textContent = "Copied"
    if (feedback) feedback.textContent = "Copied the " + item + " to the clipboard."
  } catch {
    if (source instanceof HTMLInputElement) {
      source.focus()
      source.select()
    } else {
      getSelection()?.selectAllChildren(source)
    }
    label.textContent = "Text selected"
    if (feedback) feedback.textContent = "Use your device’s Copy command to copy the " + item + "."
  }
})

export const HouseholdControls = {
  mounted() {
    this.dialog = this.el.querySelector("#household-dialog")
    this.menuToggle = ({ target, newState }) => {
      if (!target.matches("[data-household-menu]")) return
      if (newState === "open") this.positionMenu(target)
    }
    this.adjustMenus = () => {
      const menu = this.el.querySelector("[data-household-menu]:popover-open")
      if (menu) this.positionMenu(menu)
    }
    this.dismissMenu = event => {
      if (event.target.closest("[data-household-menu-action]")) {
        event.target.closest("[data-household-menu]").hidePopover()
      }
    }
    this.cancel = event => {
      event.preventDefault()
      this.pushEvent("close-management", {})
    }
    this.dialogClick = event => {
      if (event.target !== this.dialog) return
      const bounds = this.dialog.getBoundingClientRect()
      const { clientX: x, clientY: y } = event
      if (x < bounds.left || x > bounds.right || y < bounds.top || y > bounds.bottom) {
        this.pushEvent("close-management", {})
      }
    }

    this.el.addEventListener("toggle", this.menuToggle, true)
    this.el.addEventListener("click", this.dismissMenu)
    this.dialog.addEventListener("cancel", this.cancel)
    this.dialog.addEventListener("click", this.dialogClick)
    window.addEventListener("scroll", this.adjustMenus, true)
    window.addEventListener("resize", this.adjustMenus)
    this.syncDialog()
  },

  updated() {
    this.syncDialog()
  },

  destroyed() {
    this.el.removeEventListener("toggle", this.menuToggle, true)
    this.el.removeEventListener("click", this.dismissMenu)
    this.dialog.removeEventListener("cancel", this.cancel)
    this.dialog.removeEventListener("click", this.dialogClick)
    window.removeEventListener("scroll", this.adjustMenus, true)
    window.removeEventListener("resize", this.adjustMenus)
  },

  positionMenu(menu) {
    const anchor = document.getElementById(menu.dataset.householdMenu)
    if (!anchor) return

    const margin = 8
    const { clientWidth, clientHeight } = document.documentElement
    const { bottom, top, right } = anchor.getBoundingClientRect()
    const { offsetWidth: width, offsetHeight: height } = menu
    const left = Math.max(margin, Math.min(right - width, clientWidth - width - margin))
    const preferredTop = bottom + height + margin <= clientHeight ? bottom + 4 : top - height - 4
    menu.style.left = left + "px"
    menu.style.top = Math.max(margin, Math.min(preferredTop, clientHeight - height - margin)) + "px"
  },

  syncDialog() {
    const label = this.dialog.querySelector("[data-invitation-label]")
    if (label && navigator.share) label.textContent = "Share invitation"
    const state = this.dialog.dataset.householdDialog
    if (!state) {
      if (this.dialog.open) {
        this.dialog.close()
        const trigger = document.getElementById(this.returnFocus) || document.getElementById("invite-member")
        trigger?.focus({ preventScroll: true })
      }
      this.focusTarget = null
      return
    }

    this.returnFocus = this.dialog.dataset.returnFocus
    if (!this.dialog.open) this.dialog.showModal()
    const target = this.dialog.querySelector("[data-household-focus]")
    if (target && this.focusTarget !== target) {
      target.focus({ preventScroll: true })
      this.focusTarget = target
    }
  },
}
