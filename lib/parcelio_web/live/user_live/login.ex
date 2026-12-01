defmodule ParcelioWeb.UserLive.Login do
  use ParcelioWeb, :live_view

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
      {:ok, assign(socket, page_title: "Sign in", confirm?: false, form: to_form(%{}, as: :user))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <section class="login-panel">
        <div class="login-art" aria-hidden="true">
          <div class="art-grid"></div>
          <div class="art-orbit art-orbit-lg"></div>
          <div class="art-orbit art-orbit-sm"></div>
          <div class="art-box"><.icon name="hero-cube" class="size-32" /></div>
        </div>
        <div class="login-content">
          <Layouts.brand />
          <h1>{if @confirm?, do: "Confirm your password.", else: "Welcome back."}</h1>
          <p>
            {if @confirm?,
              do: "Confirm it to continue managing your household.",
              else: "Sign in to view your parcel tracker."}
          </p>
          <.form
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
              value="true"
            />
            <button class="button button-primary login-submit" type="submit">{if @confirm?,
              do: "Confirm password",
              else: "Sign in"}</button>
          </.form>
        </div>
      </section>
    </Layouts.app>
    """
  end
end
