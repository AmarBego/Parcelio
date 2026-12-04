defmodule ParcelioWeb.UserLive.Login do
  use ParcelioWeb, :live_view

  alias Parcelio.Accounts.OIDC

  @impl true
  def mount(
        %{"confirm" => "household"},
        _session,
        %{assigns: %{current_scope: %{user: user}}} = socket
      ) do
    {:ok,
     assign(socket,
       page_title: "Confirm your password",
       confirm?: true,
       oidc_label:
         if(Parcelio.Accounts.SignInPolicy.protected?(user.email), do: "your identity provider"),
       form: to_form(%{"email" => user.email}, as: :user)
     )}
  end

  def mount(_params, _session, %{assigns: %{current_scope: %{user: _user}}} = socket) do
    {:ok, redirect(socket, to: ~p"/")}
  end

  def mount(_params, _session, socket) do
    if Parcelio.Accounts.Household.setup_available?() do
      {:ok, redirect(socket, to: ~p"/setup")}
    else
      provider = OIDC.enabled_settings()

      {:ok,
       assign(socket,
         page_title: "Sign in",
         confirm?: false,
         oidc_label: provider && provider.label,
         form: to_form(%{}, as: :user)
       )}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <section class="login-panel">
        <div class="login-art" aria-hidden="true">
          <div class="art-grid"></div>
          <div class="art-orbit art-orbit-lg"></div>
          <div class="art-orbit art-orbit-sm"></div>
          <div class="art-box"><.icon name="hero-cube" class="size-32" /></div>
        </div>
        <div class="login-content">
          <Layouts.brand />
          <h1>{if @confirm?, do: "Confirm your sign-in.", else: "Welcome back."}</h1>
          <p>
            {if @confirm?,
              do: "Confirm it to continue managing your household.",
              else: "Sign in to view your parcel tracker."}
          </p>
          <.form
            :if={!@confirm? || !@oidc_label}
            for={@form}
            id="login-form"
            action={~p"/users/log-in"}
            phx-update="ignore"
            class="form-stack"
          >
            <.input :if={@confirm?} type="hidden" name="confirm" value="household" />
            <.input
              field={@form[:email]}
              label="Email address"
              type="email"
              autocomplete="username"
              readonly={@confirm?}
              required
            />
            <.input
              field={@form[:password]}
              label="Password"
              type="password"
              autocomplete="current-password"
              required
            />
            <.input
              :if={!@confirm?}
              field={@form[:remember_me]}
              type="checkbox"
              label="Keep me signed in"
            />
            <button class="button button-primary login-submit" type="submit">{if @confirm?,
              do: "Confirm password",
              else: "Sign in"}</button>
          </.form>
          <.form
            :if={!@confirm? && Parcelio.Accounts.Access.configuration()}
            for={%{}}
            id="access-login"
            action={~p"/auth/access"}
          >
            <button type="submit" class="button">Continue with Cloudflare Access</button>
          </.form>
          <details :if={!@confirm?} id="login-recovery">
            <summary>Can’t sign in?</summary>
            <p>
              Ask a household administrator for a password reset code. They can create one from your member menu in Settings.
            </p>
            <p>
              If you are the only administrator, run
              <code>/app/bin/parcelio eval 'Parcelio.Release.recover_admin("your@email.example")'</code>
              in the application container using your Parcelio email address.
            </p>
          </details>
          <.form :if={@oidc_label} for={%{}} id="oidc-login-form" action={~p"/auth/oidc"} class="mt-4">
            <.input :if={@confirm?} type="hidden" name="confirm" value="household" />
            <button type="submit" class="button button-secondary login-submit">
              Continue with {@oidc_label}
            </button>
          </.form>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
