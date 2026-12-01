export const DeliveryCredential = {
  mounted() {
    const input = this.el.querySelector("#delivery-api-key")
    const button = this.el.querySelector("button[type=submit]")
    const error = this.el.querySelector("#delivery-credential-error")
    const status = document.getElementById("delivery-credential-status")

    this.seal = async (event) => {
      event.preventDefault()
      if (button.disabled) return
      status.textContent = ""
      const { publicKey: encodedKey, keyLabel, provider, endpointReady, compatibleUrl, model: checkedModel } = this.el.dataset
      if (provider === "compatible") {
        const url = document.getElementById("connection_compatible_url").value
        const model = document.getElementById("connection_model").value
        if (endpointReady !== "true" || url !== compatibleUrl || model !== checkedModel) {
          error.textContent = "Enter a valid API base URL and model before saving the key."
          error.hidden = false
          return
        }
        this.el.querySelector("#credential_compatible_url").value = url
        this.el.querySelector("#credential_model").value = model
      }
      button.disabled = true
      input.readOnly = true
      error.hidden = true

      try {
        const publicKey = Uint8Array.from(atob(encodedKey), (byte) => byte.charCodeAt(0))
        const algorithm = { name: "RSA-OAEP", hash: "SHA-256" }
        const key = await crypto.subtle.importKey("spki", publicKey, algorithm, false, ["encrypt"])
        const encoder = new TextEncoder()
        const label = encoder.encode(keyLabel)
        const bytes = encoder.encode(input.value.trim())
        const cipher = await crypto.subtle.encrypt({ name: "RSA-OAEP", label }, key, bytes)
          .finally(() => bytes.fill(0))

        const body = new URLSearchParams(new FormData(this.el))
        body.set("credential[sealed_key]", btoa(String.fromCharCode(...new Uint8Array(cipher))))
        const response = await fetch(this.el.action, {
          method: "POST",
          headers: { "X-Requested-With": "XMLHttpRequest" },
          body,
          redirect: "manual",
        })

        if (response.type === "opaqueredirect") {
          error.textContent = "Your session expired. Sign in again and retry."
          error.hidden = false
          return
        }

        const { message } = await response.json()
        if (response.ok) {
          input.value = ""
          status.textContent = message
        } else {
          error.textContent = message
          error.hidden = false
        }
      } catch {
        error.textContent = window.isSecureContext
          ? "The key save could not be confirmed. Try again."
          : "Open Parcelio over HTTPS to save an API key."
        error.hidden = false
      } finally {
        input.readOnly = false
        button.disabled = false
      }
    }

    this.el.addEventListener("submit", this.seal)
  },

  destroyed() {
    this.el.removeEventListener("submit", this.seal)
  },
}
